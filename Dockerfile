# CloudPanel v2 Symfony app (cloned from /home/clp/htdocs/app)
# Single-container image: nginx + PHP-FPM + SQLite app DB.
# Installs all PHP versions and nginx 1.30 (with QUIC/HTTP3 support for
# CloudPanel vhost templates) from the official CloudPanel repository.
# Build: docker build -t clp-app:local .
# Run:   docker compose up -d   (UI on http://localhost:3080, sites on 80/443)

FROM php:8.1-fpm-bookworm

ARG CLOUDPANEL_PHP_VERSIONS="7.1 7.2 7.3 7.4 8.0 8.1 8.2 8.3 8.4 8.5"
ARG SURY_PHP_VERSION="5.6"
ARG SURY_REPO_URL="https://packages.sury.org/php"

RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
      ca-certificates curl git unzip sqlite3 gnupg procps netcat-openbsd redis-server \
      libicu-dev libzip-dev libpng-dev libjpeg62-turbo-dev libfreetype6-dev \
      libxml2-dev libxslt1-dev libonig-dev libsqlite3-dev; \
    docker-php-ext-configure gd --with-freetype --with-jpeg; \
    docker-php-ext-install -j"$(nproc)" \
        mysqli pdo_mysql pdo_sqlite intl zip bcmath gd exif pcntl soap xsl opcache; \
    if [ "$(dpkg --print-architecture)" = "arm64" ]; then \
      ORIGIN="d2xpdm4jldf31f.cloudfront.net"; \
    else \
      ORIGIN="d17k9fuiwb52nc.cloudfront.net"; \
    fi; \
    rm -f /etc/apt/preferences.d/no-debian-php; \
    curl -fsSL "https://${ORIGIN}/key.gpg" | gpg --yes --dearmor -o /etc/apt/trusted.gpg.d/cloudpanel-keyring.gpg; \
    { \
      echo "deb https://${ORIGIN}/ bookworm main"; \
      echo "deb https://${ORIGIN}/ bookworm nginx"; \
      for v in $CLOUDPANEL_PHP_VERSIONS; do echo "deb https://${ORIGIN}/ bookworm php-${v}"; done; \
      echo "deb https://${ORIGIN}/ bookworm varnish-7"; \
    } > /etc/apt/sources.list.d/cloudpanel.list; \
    printf 'Package: *\nPin: origin %s\nPin-Priority: 1000\n' "$ORIGIN" > /etc/apt/preferences.d/00packages.cloudpanel.io.pref; \
    SURY_BASE="${SURY_REPO_URL%/}"; \
    curl -fsSL "$SURY_BASE/apt.gpg" -o /etc/apt/trusted.gpg.d/sury-php.gpg; \
    echo "deb $SURY_BASE bookworm main" > /etc/apt/sources.list.d/sury-php.list; \
    printf 'Package: php-common\nPin: release o=deb.sury.org\nPin-Priority: 1100\n' > /etc/apt/preferences.d/01-php-common.pref; \
    apt-get update; \
    apt-get install -y --no-install-recommends nginx; \
    for v in $CLOUDPANEL_PHP_VERSIONS; do \
      PKGS="php${v}-cli php${v}-fpm php${v}-common php${v}-curl php${v}-mbstring php${v}-xml php${v}-zip php${v}-intl php${v}-gd php${v}-mysql php${v}-bcmath php${v}-soap php${v}-xsl php${v}-sqlite3"; \
      if [ "$v" != "8.5" ]; then PKGS="$PKGS php${v}-opcache"; fi; \
      apt-get install -y --no-install-recommends $PKGS; \
    done; \
    apt-get install -y --no-install-recommends \
      php${SURY_PHP_VERSION}-cli php${SURY_PHP_VERSION}-fpm php${SURY_PHP_VERSION}-common \
      php${SURY_PHP_VERSION}-curl php${SURY_PHP_VERSION}-mbstring php${SURY_PHP_VERSION}-xml \
      php${SURY_PHP_VERSION}-zip php${SURY_PHP_VERSION}-intl php${SURY_PHP_VERSION}-gd \
      php${SURY_PHP_VERSION}-mysql php${SURY_PHP_VERSION}-bcmath php${SURY_PHP_VERSION}-soap \
      php${SURY_PHP_VERSION}-xsl php${SURY_PHP_VERSION}-sqlite3 php${SURY_PHP_VERSION}-opcache; \
    rm -f /etc/php/${SURY_PHP_VERSION}/fpm/pool.d/www.conf; \
    printf '[default]\nlisten = 127.0.0.1:10000\nuser = www-data\ngroup = www-data\nlisten.allowed_clients = 127.0.0.1\npm = ondemand\npm.max_children = 250\npm.process_idle_timeout = 10s\npm.max_requests = 200\nlisten.backlog = 65535\npm.status_path = /status\nrequest_terminate_timeout = 7200s\nrlimit_files = 131072\nrlimit_core = unlimited\ncatch_workers_output = yes\n' > /etc/php/${SURY_PHP_VERSION}/fpm/pool.d/default.conf; \
    printf '[global]\nemergency_restart_threshold = 10\nemergency_restart_interval = 1m\nprocess_control_timeout = 10s\nrlimit_files = 131072\nrlimit_core = 0\n' > /etc/php/${SURY_PHP_VERSION}/fpm/pool.d/global.conf; \
    apt-get install -y --no-install-recommends varnish; \
    rm -rf /var/lib/apt/lists/*

COPY --from=composer:2 /usr/bin/composer /usr/bin/composer

COPY docker/nginx.conf /etc/nginx/sites-available/clp
COPY docker/php.ini /usr/local/etc/php/conf.d/99-clp.ini
COPY docker/entrypoint.sh /usr/local/bin/clp-entrypoint
COPY docker/sudo-shim.sh /usr/bin/sudo
COPY docker/systemctl-shim.sh /usr/bin/systemctl
COPY docker/sync-users.sh /usr/local/bin/clp-sync-users
COPY docker/patch-file-manager.php /tmp/patch-file-manager.php
COPY docker/patch-log-paths.php /tmp/patch-log-paths.php
COPY docker/patch-phpmyadmin.php /tmp/patch-phpmyadmin.php

# Bake official CloudPanel vhost templates (used by site creation: Generic, WordPress, etc.)
ARG VHOST_TEMPLATES_REPO=https://github.com/cloudpanel-io/vhost-templates.git
ARG VHOST_TEMPLATES_REF=master
RUN git clone --depth 1 --branch "$VHOST_TEMPLATES_REF" "$VHOST_TEMPLATES_REPO" /opt/vhost-templates \
    && rm -rf /opt/vhost-templates/.git

# Site directories are owned by their site user (mode 770/750), so nginx
# workers must run as root (php-fpm already runs as root in this image).
RUN rm -f /etc/nginx/sites-enabled/default /etc/nginx/sites-enabled/clp /etc/nginx/sites-enabled/clp.conf \
    && ln -s /etc/nginx/sites-available/clp /etc/nginx/sites-enabled/clp.conf \
    && sed -i 's/\r$//' /usr/local/bin/clp-entrypoint /usr/bin/sudo /usr/bin/systemctl \
    && chmod +x /usr/local/bin/clp-entrypoint /usr/bin/sudo /usr/bin/systemctl /usr/local/bin/clp-sync-users \
    && sed -i 's/^user www-data;/user root;/' /etc/nginx/nginx.conf \
    && { echo '[global]'; echo 'daemonize = no'; echo ''; echo '[www]'; echo 'user = root'; echo 'group = root'; echo 'clear_env = no'; } > /usr/local/etc/php-fpm.d/zz-clp.conf \
    && sed -i '/^;clear_env = no/s/^;//' /usr/local/etc/php-fpm.d/www.conf

WORKDIR /var/www/html
COPY files/ /var/www/html/

RUN php /tmp/patch-file-manager.php /var/www/html/public/file-manager/index.php \
    && php /tmp/patch-file-manager.php /var/www/html/public/file-manager/backend.php \
    && php /tmp/patch-file-manager.php /var/www/html/public/file-manager/src/File/Manager.php \
    && php /tmp/patch-log-paths.php \
      /var/www/html/src/Site/Nginx/Vhost/Processor/NginxAccessLog.php \
      /var/www/html/src/Site/Nginx/Vhost/Processor/NginxErrorLog.php \
      /var/www/html/src/Site/Nginx/Vhost/Processor/PhpErrorLog.php \
    && php /tmp/patch-phpmyadmin.php /var/www/html/src/Controller/Frontend/SitesController.php \
    && rm -f /tmp/patch-file-manager.php /tmp/patch-log-paths.php /tmp/patch-phpmyadmin.php \
    && mkdir -p /var/www/html/public/phpmyadmin/tmp \
    && chown www-data:www-data /var/www/html/public/phpmyadmin/tmp \
    && chown root:root /var/www/html/public/phpmyadmin/config.inc.php \
    && chmod 644 /var/www/html/public/phpmyadmin/config.inc.php \
    && chmod -R a+rX /var/www/html \
    && mkdir -p var/cache var/log var/sessions /data /run/php \
      /etc/nginx/ssl-certificates /etc/nginx/basic-auth /etc/nginx/cloudflare \
      /home/clp/htdocs/app/files/public/.well-known/acme-challenge \
      /home/clp/htdocs/app/files/var \
    && ln -sfn /var/www/html/var/sessions /home/clp/htdocs/app/files/var/sessions \
    && COMPOSER_ALLOW_SUPERUSER=1 composer dump-autoload --optimize --no-dev --no-scripts --no-plugins \
    && chmod +x bin/console bin/clpctl \
    && chown -R www-data:www-data var /data /run/php

ENV APP_ENV=prod \
    APP_DEBUG=false \
    APP_VERSION='2.5.4' \
    DATABASE_URL=sqlite:////data/db.sq3 \
    CLP_LISTEN_PORT=3080

# 3080 = CloudPanel UI, 80/443 = hosted sites
EXPOSE 3080 80 443
VOLUME ["/data"]
ENTRYPOINT ["/usr/local/bin/clp-entrypoint"]
