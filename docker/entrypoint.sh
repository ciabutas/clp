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

# Allow host port customization for the container's nginx listener.
sed -i "s/listen 80 default_server;/listen ${CLP_LISTEN_PORT:-80} default_server;/" \
  /etc/nginx/sites-available/clp

echo "[clp] Starting php-fpm and nginx..."
php-fpm -D
exec nginx -g 'daemon off;'
