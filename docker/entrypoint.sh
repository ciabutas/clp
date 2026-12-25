#!/bin/sh
set -e

mkdir -p /data /var/www/html/var/cache /var/www/html/var/log /run/php

# Persist APP_SECRET so sessions/tokens are not invalidated by container recreates.
SECRET_FILE=/data/app.secret
if [ -z "${APP_SECRET:-}" ] || [ "${APP_SECRET}" = "change-me-to-a-random-secret" ] || [ "${APP_SECRET}" = "a9cb07f5fe00bde78b322609c57533ae" ]; then
  if [ -f "$SECRET_FILE" ]; then
    APP_SECRET="$(cat "$SECRET_FILE")"
  else
    APP_SECRET="$(php -r 'echo bin2hex(random_bytes(16));')"
    printf '%s' "$APP_SECRET" > "$SECRET_FILE"
    echo "[clp] Generated APP_SECRET and stored in $SECRET_FILE"
  fi
fi
export APP_SECRET

DB_URL="${DATABASE_URL:-sqlite:////data/db.sq3}"

# Generate .env.local pointing to the container's DB (env vars can override).
cat > /var/www/html/.env.local <<EOF
APP_ENV=${APP_ENV:-prod}
APP_DEBUG=${APP_DEBUG:-false}
APP_SECRET=${APP_SECRET}
DATABASE_URL="${DB_URL}"
TRUSTED_PROXIES=${TRUSTED_PROXIES:-127.0.0.1,REMOTE_ADDR}
TRUSTED_HEADERS=${TRUSTED_HEADERS:-x-forwarded-for,x-forwarded-host,x-forwarded-proto,x-forwarded-port,x-forwarded-prefix}
EOF
chown www-data:www-data /var/www/html/.env.local

# First start / missing DB: create a clean schema (never ship a pre-populated DB).
DB_NEEDS_INIT=0
case "$DB_URL" in
  sqlite:*|sqlite3:*)
    DB_PATH="$(printf '%s' "$DB_URL" | sed -E 's#^sqlite(3)?:(//)?/*#/#')"
    if [ ! -f "$DB_PATH" ]; then
      DB_NEEDS_INIT=1
      echo "[clp] Initializing clean database at ${DB_PATH}..."
      mkdir -p "$(dirname "$DB_PATH")"
      : > "$DB_PATH"
      chown www-data:www-data "$DB_PATH"
    fi
    ;;
esac

if [ "$DB_NEEDS_INIT" = "1" ]; then
  # Fresh install: create schema from entities, then mark migrations as executed.
  su -s /bin/sh www-data -c "cd /var/www/html && php bin/console doctrine:schema:create --no-interaction --env=${APP_ENV:-prod}"
  su -s /bin/sh www-data -c "cd /var/www/html && php bin/console doctrine:migrations:sync-metadata-storage --no-interaction --env=${APP_ENV:-prod}" >/dev/null 2>&1 || true
  su -s /bin/sh www-data -c "cd /var/www/html && php bin/console doctrine:migrations:version --add --all --no-interaction --env=${APP_ENV:-prod}" >/dev/null 2>&1 || true
  echo "[clp] Database schema created."
else
  # Best-effort migrations for existing DBs (safe when up-to-date).
  su -s /bin/sh www-data -c "cd /var/www/html && php bin/console doctrine:migrations:migrate --no-interaction --env=${APP_ENV:-prod}" >/dev/null 2>&1 || true
fi

# Optional: bootstrap an admin user from environment variables (useful for CasaOS).
# Only runs when the DB was just initialized to avoid touching existing installs unexpectedly.
if [ "$DB_NEEDS_INIT" = "1" ] && [ -n "${CLP_ADMIN_USER:-}" ] && [ -n "${CLP_ADMIN_EMAIL:-}" ] && [ -n "${CLP_ADMIN_PASSWORD:-}" ]; then
  echo "[clp] Creating initial admin user '${CLP_ADMIN_USER}'..."
  # Pass values via environment to avoid shell-quoting issues.
  CLP_ADMIN_USER="$CLP_ADMIN_USER" \
  CLP_ADMIN_EMAIL="$CLP_ADMIN_EMAIL" \
  CLP_ADMIN_PASSWORD="$CLP_ADMIN_PASSWORD" \
  CLP_ADMIN_FIRST_NAME="${CLP_ADMIN_FIRST_NAME:-Admin}" \
  CLP_ADMIN_LAST_NAME="${CLP_ADMIN_LAST_NAME:-User}" \
  CLP_ADMIN_TIMEZONE="${CLP_ADMIN_TIMEZONE:-UTC}" \
  su -s /bin/sh www-data -c 'cd /var/www/html && php bin/console user:add \
    --userName="$CLP_ADMIN_USER" \
    --email="$CLP_ADMIN_EMAIL" \
    --firstName="$CLP_ADMIN_FIRST_NAME" \
    --lastName="$CLP_ADMIN_LAST_NAME" \
    --password="$CLP_ADMIN_PASSWORD" \
    --role=admin \
    --timezone="$CLP_ADMIN_TIMEZONE" \
    --status=1' && echo "[clp] Admin user '${CLP_ADMIN_USER}' created." || echo "[clp] WARNING: failed to create admin user."
fi

# Console commands may have warmed cache; ensure ownership for php-fpm (www-data).
chown -R www-data:www-data /var/www/html/var /data /run/php 2>/dev/null || true

# Allow host port customization for the container's nginx listener.
sed -i "s/listen 80 default_server;/listen ${CLP_LISTEN_PORT:-80} default_server;/" \
  /etc/nginx/sites-available/clp

echo "[clp] Starting php-fpm and nginx..."
php-fpm -D
exec nginx -g 'daemon off;'
