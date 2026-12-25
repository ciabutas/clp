#!/bin/sh
set -e

# First start: seed the persistent SQLite database from the image.
if [ ! -f /data/db.sq3 ]; then
  echo "[clp] Initializing /data/db.sq3 from seed..."
  cp /opt/clp-seed/db.sq3 /data/db.sq3
  chown www-data:www-data /data/db.sq3
fi
chown www-data:www-data /data /data/db.sq3

# Generate .env.local pointing to the container's DB (env vars can override).
cat > /var/www/html/.env.local <<EOF
APP_ENV=${APP_ENV:-prod}
APP_DEBUG=${APP_DEBUG:-false}
APP_SECRET=${APP_SECRET:-a9cb07f5fe00bde78b322609c57533ae}
DATABASE_URL="${DATABASE_URL:-sqlite:////data/db.sq3}"
EOF
chown www-data:www-data /var/www/html/.env.local

mkdir -p /var/www/html/var/cache /var/www/html/var/log /run/php
chown -R www-data:www-data /var/www/html/var /run/php

# Optional: bootstrap an admin user from environment variables (useful for CasaOS).
if [ -n "${CLP_ADMIN_USER:-}" ] && [ -n "${CLP_ADMIN_EMAIL:-}" ] && [ -n "${CLP_ADMIN_PASSWORD:-}" ]; then
  echo "[clp] Ensuring admin user '${CLP_ADMIN_USER}' exists..."
  if php /var/www/html/bin/console user:list 2>/dev/null | grep -Fq "| ${CLP_ADMIN_USER} "; then
    echo "[clp] User '${CLP_ADMIN_USER}' already exists, skipping creation."
  else
    php /var/www/html/bin/console user:add \
      --userName="${CLP_ADMIN_USER}" \
      --email="${CLP_ADMIN_EMAIL}" \
      --firstName="${CLP_ADMIN_FIRST_NAME:-Admin}" \
      --lastName="${CLP_ADMIN_LAST_NAME:-User}" \
      --password="${CLP_ADMIN_PASSWORD}" \
      --role='admin' \
      --timezone="${CLP_ADMIN_TIMEZONE:-UTC}" \
      --status='1' && echo "[clp] Admin user '${CLP_ADMIN_USER}' created." || echo "[clp] WARNING: failed to create admin user."
  fi
  chown www-data:www-data /data/db.sq3 2>/dev/null || true
fi

# Console commands above may have warmed cache as root; fix ownership for php-fpm (www-data).
chown -R www-data:www-data /var/www/html/var /data /run/php

# Allow host port customization for the container's nginx listener.
sed -i "s/listen 80 default_server;/listen ${CLP_LISTEN_PORT:-80} default_server;/" \
  /etc/nginx/sites-available/clp

echo "[clp] Starting php-fpm and nginx..."
php-fpm -D
exec nginx -g 'daemon off;'
