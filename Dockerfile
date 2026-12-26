# CloudPanel v2 Symfony app (cloned from /home/clp/htdocs/app)
# Single-container image: nginx + PHP 8.1-FPM + SQLite app DB.
# Build: docker build -t clp-app:local .
# Run:   docker compose up -d   (http://localhost:8080)

FROM php:8.1-fpm-bookworm

RUN apt-get update && apt-get install -y --no-install-recommends \
      nginx ca-certificates curl git unzip sqlite3 \
      libicu-dev libzip-dev libpng-dev libjpeg62-turbo-dev libfreetype6-dev \
      libxml2-dev libxslt1-dev libonig-dev libsqlite3-dev \
    && docker-php-ext-configure gd --with-freetype --with-jpeg \
    && docker-php-ext-install -j"$(nproc)" \
        pdo_mysql pdo_sqlite intl zip bcmath gd exif pcntl soap xsl opcache \
    && rm -rf /var/lib/apt/lists/*

COPY --from=composer:2 /usr/bin/composer /usr/bin/composer

COPY docker/nginx.conf /etc/nginx/sites-available/clp
COPY docker/php.ini /usr/local/etc/php/conf.d/99-clp.ini
COPY docker/entrypoint.sh /usr/local/bin/clp-entrypoint
COPY docker/sudo-shim.sh /usr/bin/sudo

RUN rm -f /etc/nginx/sites-enabled/default \
    && ln -s /etc/nginx/sites-available/clp /etc/nginx/sites-enabled/clp \
    && sed -i 's/\r$//' /usr/local/bin/clp-entrypoint /usr/bin/sudo \
    && chmod +x /usr/local/bin/clp-entrypoint /usr/bin/sudo \
    && { echo '[global]'; echo 'daemonize = no'; echo ''; echo '[www]'; echo 'clear_env = no'; } > /usr/local/etc/php-fpm.d/zz-clp.conf \
    && sed -i '/^;clear_env = no/s/^;//' /usr/local/etc/php-fpm.d/www.conf \
    && PHP_VER="$(php -r 'echo PHP_MAJOR_VERSION.".".PHP_MINOR_VERSION;')" \
    && mkdir -p "/etc/php/${PHP_VER}/fpm/pool.d" "/etc/php/${PHP_VER}/cli"

WORKDIR /var/www/html
COPY files/ /var/www/html/

RUN chmod -R a+rX /var/www/html \
    && mkdir -p var/cache var/log /data /run/php \
    && COMPOSER_ALLOW_SUPERUSER=1 composer dump-autoload --optimize --no-dev --no-scripts --no-plugins \
    && chmod +x bin/console bin/clpctl \
    && chown -R www-data:www-data var /data /run/php

ENV APP_ENV=prod \
    APP_DEBUG=false \
    APP_VERSION='2.5.4' \
    DATABASE_URL=sqlite:////data/db.sq3 \
    CLP_LISTEN_PORT=80

EXPOSE 80
VOLUME ["/data"]
ENTRYPOINT ["/usr/local/bin/clp-entrypoint"]
