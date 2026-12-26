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
export DATABASE_URL="$DB_URL"

# Preserve app defaults required by Symfony container params.
APP_VERSION_EFFECTIVE="${APP_VERSION:-}"
if [ -z "$APP_VERSION_EFFECTIVE" ] && [ -f /var/www/html/.env ]; then
  APP_VERSION_EFFECTIVE="$(grep '^APP_VERSION=' /var/www/html/.env | head -n1 | cut -d= -f2- | sed "s/^['\"]//;s/['\"]$//")"
fi
APP_VERSION_EFFECTIVE="${APP_VERSION_EFFECTIVE:-2.5.4}"

# Generate .env.local pointing to the container's DB (env vars can override).
cat > /var/www/html/.env.local <<EOF
APP_ENV=${APP_ENV:-prod}
APP_DEBUG=${APP_DEBUG:-false}
APP_SECRET=${APP_SECRET}
APP_VERSION='${APP_VERSION_EFFECTIVE}'
APP_VHOST_GIT_REPOSITORY='${APP_VHOST_GIT_REPOSITORY:-https://github.com/cloudpanel-io/vhost-templates.git}'
APP_VHOST_DIRECTORY='${APP_VHOST_DIRECTORY:-2-http3}'
APP_HTTP3=${APP_HTTP3:-true}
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
  su -s /bin/sh www-data -c "cd /var/www/html && DATABASE_URL='$DB_URL' php bin/console doctrine:schema:create --no-interaction --env=${APP_ENV:-prod}"
  su -s /bin/sh www-data -c "cd /var/www/html && DATABASE_URL='$DB_URL' php bin/console doctrine:migrations:sync-metadata-storage --no-interaction --env=${APP_ENV:-prod}" >/dev/null 2>&1 || true
  su -s /bin/sh www-data -c "cd /var/www/html && DATABASE_URL='$DB_URL' php bin/console doctrine:migrations:version --add --all --no-interaction --env=${APP_ENV:-prod}" >/dev/null 2>&1 || true
  echo "[clp] Database schema created."
else
  # Best-effort migrations for existing DBs (safe when up-to-date).
  su -s /bin/sh www-data -c "cd /var/www/html && DATABASE_URL='$DB_URL' php bin/console doctrine:migrations:migrate --no-interaction --env=${APP_ENV:-prod}" >/dev/null 2>&1 || true
fi

# Ensure timezones exist (fixtures bundle is dev/test only; admin creation form needs them).
cat > /tmp/clp-seed-timezones.php <<'PHP'
<?php
require 'vendor/autoload.php';
$k = new App\Kernel($_SERVER['APP_ENV'] ?? $_ENV['APP_ENV'] ?? 'prod', (bool) ($_SERVER['APP_DEBUG'] ?? $_ENV['APP_DEBUG'] ?? false));
$k->boot();
$container = $k->getContainer();
$em = $container->get('doctrine')->getManager();
$c = (int) $em->getRepository(App\Entity\Timezone::class)->count([]);
if ($c > 0) { exit(0); }
foreach (timezone_identifiers_list() as $name) {
    $tz = new App\Entity\Timezone();
    $tz->setName($name);
    $em->persist($tz);
}
$em->flush();
echo 'seeded';
PHP
chown www-data:www-data /tmp/clp-seed-timezones.php
if ! su -s /bin/sh www-data -c "cd /var/www/html && DATABASE_URL='$DB_URL' php /tmp/clp-seed-timezones.php" >/tmp/clp-tz.out 2>/tmp/clp-tz.err; then
  echo "[clp] WARNING: timezone seed/check failed (non-fatal)."
fi
if grep -q seeded /tmp/clp-tz.out 2>/dev/null; then
  echo "[clp] Seeded timezones."
fi
rm -f /tmp/clp-tz.out /tmp/clp-tz.err /tmp/clp-seed-timezones.php

# Optional: bootstrap an admin user from environment variables (useful for CasaOS).
# Runs on fresh DB init, or when no users exist yet (helps recovery after bad first boot).
SHOULD_BOOTSTRAP_ADMIN=0
if [ "$DB_NEEDS_INIT" = "1" ]; then
  SHOULD_BOOTSTRAP_ADMIN=1
else
  cat > /tmp/clp-user-count.php <<'PHP'
<?php
require 'vendor/autoload.php';
$k = new App\Kernel($_SERVER['APP_ENV'] ?? $_ENV['APP_ENV'] ?? 'prod', (bool) ($_SERVER['APP_DEBUG'] ?? $_ENV['APP_DEBUG'] ?? false));
$k->boot();
$em = $k->getContainer()->get('doctrine')->getManager();
echo (int) $em->getRepository(App\Entity\User::class)->count([]);
PHP
  chown www-data:www-data /tmp/clp-user-count.php
  USER_COUNT=$(su -s /bin/sh www-data -c "cd /var/www/html && DATABASE_URL='$DB_URL' php /tmp/clp-user-count.php" 2>/dev/null || echo "")
  rm -f /tmp/clp-user-count.php
  if [ "$USER_COUNT" = "0" ]; then
    SHOULD_BOOTSTRAP_ADMIN=1
  fi
fi
if [ "$SHOULD_BOOTSTRAP_ADMIN" = "1" ] && [ -n "${CLP_ADMIN_USER:-}" ] && [ -n "${CLP_ADMIN_EMAIL:-}" ] && [ -n "${CLP_ADMIN_PASSWORD:-}" ]; then
  echo "[clp] Creating initial admin user '${CLP_ADMIN_USER}'..."
  # Pass args as positional params (expanded by root) to avoid su/env quoting issues.
  if runuser -u www-data -- sh -c 'cd /var/www/html && exec php bin/console user:add \
    --userName="$1" --email="$2" --firstName="$3" --lastName="$4" \
    --password="$5" --role=admin --timezone="$6" --status=1' sh \
    "$CLP_ADMIN_USER" "$CLP_ADMIN_EMAIL" "${CLP_ADMIN_FIRST_NAME:-Admin}" \
    "${CLP_ADMIN_LAST_NAME:-User}" "$CLP_ADMIN_PASSWORD" "${CLP_ADMIN_TIMEZONE:-UTC}"; then
    echo "[clp] Admin user '${CLP_ADMIN_USER}' created."
  else
    echo "[clp] WARNING: failed to create admin user (it may already exist, or DB is not ready)."
  fi
fi

# Console commands may have warmed cache; ensure ownership for php-fpm (www-data).
chown -R www-data:www-data /var/www/html/var /data /run/php 2>/dev/null || true

# Allow host port customization for the container's nginx listener.
sed -i "s/listen 80 default_server;/listen ${CLP_LISTEN_PORT:-80} default_server;/" \
  /etc/nginx/sites-available/clp

echo "[clp] Starting php-fpm and nginx..."
# The panel runs as root in the container (same privilege as CloudPanel's sudo commands on a host).
php-fpm -R -D

# Start every PHP-FPM version installed from the CloudPanel repository.
for php_conf in /etc/php/*/fpm/php-fpm.conf; do
  [ -f "$php_conf" ] || continue
  ver="$(basename "$(dirname "$(dirname "$php_conf")")")"
  bin="/usr/sbin/php-fpm${ver}"
  if [ -x "$bin" ]; then
    "$bin" --daemonize --fpm-config "$php_conf" --pid "/run/php/php${ver}-fpm.pid" \
      || echo "[clp] WARNING: could not start php-fpm${ver}"
  fi
done

# Optional helper services shown on the Services page.
redis-server --daemonize yes >/dev/null 2>&1 || echo "[clp] WARNING: could not start redis-server"
/usr/bin/systemctl start varnish >/dev/null 2>&1 || echo "[clp] WARNING: could not start varnish"

exec nginx -g 'daemon off;'
