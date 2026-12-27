#!/bin/sh
set -e

# Persist CloudPanel-managed state in /data so sites survive container recreates:
# site homes, site/SSH accounts, nginx vhosts/certs and PHP-FPM pools.
STATE=/data/state
mkdir -p "$STATE/home" "$STATE/etc" \
  "$STATE/nginx/sites-available" "$STATE/nginx/sites-enabled" \
  "$STATE/nginx/ssl-certificates" "$STATE/nginx/basic-auth" "$STATE/nginx/cloudflare"

# Restore site/SSH accounts saved on a previous run.
if [ -f "$STATE/etc/passwd" ]; then
  for f in passwd group shadow gshadow; do
    [ -f "$STATE/etc/$f" ] || continue
    while IFS= read -r line; do
      [ -n "$line" ] || continue
      name=$(printf '%s' "$line" | cut -d: -f1)
      grep -q "^${name}:" "/etc/$f" 2>/dev/null || printf '%s\n' "$line" >> "/etc/$f"
    done < "$STATE/etc/$f"
  done
fi

# /home -> persistent storage (seed existing contents once).
if [ ! -L /home ]; then
  cp -a /home/. "$STATE/home/" 2>/dev/null || true
  rm -rf /home
  ln -s "$STATE/home" /home
fi

# nginx config dirs -> persistent storage (seed existing contents once).
for d in sites-available sites-enabled ssl-certificates basic-auth cloudflare; do
  mkdir -p "/etc/nginx/$d"
  if [ ! -L "/etc/nginx/$d" ]; then
    cp -a "/etc/nginx/$d/." "$STATE/nginx/$d/" 2>/dev/null || true
    rm -rf "/etc/nginx/$d"
    ln -s "$STATE/nginx/$d" "/etc/nginx/$d"
  fi
done

# PHP-FPM pool dirs -> persistent storage (seed existing contents once).
for pool in /etc/php/*/fpm/pool.d; do
  [ -d "$pool" ] || continue
  ver=$(basename "$(dirname "$(dirname "$pool")")")
  mkdir -p "$STATE/php-pools/$ver"
  if [ ! -L "$pool" ]; then
    cp -a "$pool/." "$STATE/php-pools/$ver/" 2>/dev/null || true
    rm -rf "$pool"
    ln -s "$STATE/php-pools/$ver" "$pool"
  fi
done

mkdir -p /data /var/www/html/var/cache /var/www/html/var/log /var/www/html/var/sessions /run/php \
  /etc/nginx/ssl-certificates /etc/nginx/basic-auth /etc/nginx/cloudflare \
  /etc/logrotate.d /home/clp/htdocs/app/files/public/.well-known/acme-challenge \
  /home/clp/htdocs/app/files/var

# The File Manager reads Symfony sessions from the native host path.
ln -sfn /var/www/html/var/sessions /home/clp/htdocs/app/files/var/sessions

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
TRUSTED_HEADERS=${TRUSTED_HEADERS:-x-forwarded-for,x-forwarded-proto}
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

# Seed vhost templates so site creation works (e.g. "Generic" template).
# Uses the official https://github.com/cloudpanel-io/vhost-templates repo baked into
# the image at /opt/vhost-templates, selecting the directory matching APP_VHOST_DIRECTORY
# from .env (e.g. v2-http3). Idempotent; replaces outdated system templates on upgrade.
cat > /tmp/clp-seed-vhost-templates.php <<'PHP'
<?php
require 'vendor/autoload.php';
$k = new App\Kernel($_SERVER['APP_ENV'] ?? $_ENV['APP_ENV'] ?? 'prod', (bool) ($_SERVER['APP_DEBUG'] ?? $_ENV['APP_DEBUG'] ?? false));
$k->boot();
$em = $k->getContainer()->get('doctrine')->getManager();
$repo = $em->getRepository(App\Entity\VhostTemplate::class);

function parseTemplateFile(string $path): array {
    $raw = file_get_contents($path);
    $meta = [];
    $content = $raw;
    $lines = preg_split("/\r?\n/", $raw);
    if (isset($lines[0]) && str_starts_with(trim($lines[0]), '#{')) {
        $meta = json_decode(trim(substr(trim($lines[0]), 1)), true) ?: [];
        array_shift($lines);
        $content = ltrim(implode("\n", $lines), "\n");
    } elseif (preg_match('/^#\s*(\{.*\})\s*$/m', $raw, $m)) {
        $meta = json_decode($m[1], true) ?: [];
        $content = ltrim(preg_replace('/^#\s*\{.*\}\s*$/m', '', $raw, 1), "\n");
    }
    return [$meta, $content];
}

function upsertTemplate($em, $repo, string $name, string $content, array $meta): bool {
    $tpl = $repo->findOneBy(['name' => $name]);
    if (!$tpl) {
        $tpl = new App\Entity\VhostTemplate();
        $tpl->setName($name);
    }
    $tpl->setTemplate($content);
    $tpl->setRootDirectory($meta['rootDirectory'] ?? null);
    $tpl->setPhpVersion($meta['phpVersion'] ?? null);
    $tpl->setType(App\Entity\VhostTemplate::TYPE_SYSTEM);
    if (isset($meta['varnishCacheSettings']) && !empty($meta['varnishCacheSettings'])) {
        $tpl->setVarnishCacheSettings(json_encode($meta['varnishCacheSettings']));
    }
    $em->persist($tpl);
    return true;
}

// Determine which directory of the vhost-templates repo the app expects.
$dirName = $_SERVER['APP_VHOST_DIRECTORY'] ?? $_ENV['APP_VHOST_DIRECTORY'] ?? getenv('APP_VHOST_DIRECTORY') ?: '';
if (!$dirName && is_file('/var/www/html/.env')) {
    if (preg_match("/^APP_VHOST_DIRECTORY\s*=\s*'?([^'\r\n]+)'?/m", file_get_contents('/var/www/html/.env'), $m)) {
        $dirName = trim($m[1]);
    }
}
$candidates = [];
if ($dirName !== '') {
    $candidates[] = '/opt/vhost-templates/v' . ltrim($dirName, 'v');
}
$candidates[] = '/opt/vhost-templates/v2-http3';
$candidates[] = '/opt/vhost-templates/v2';
$bundled = null;
foreach ($candidates as $c) {
    if (is_dir($c)) { $bundled = $c; break; }
}

$seeded = 0;
if ($bundled) {
    $templates = [];
    foreach (scandir($bundled) as $app) {
        if ($app === '.' || $app === '..') continue;
        $appDir = $bundled . '/' . $app;
        if (!is_dir($appDir)) continue;
        foreach (scandir($appDir) as $file) {
            if ($file === '.' || $file === '..') continue;
            $path = $appDir . '/' . $file;
            if (!is_file($path)) continue;
            $templates[$file] = parseTemplateFile($path);
        }
    }
    if ($templates) {
        // If existing system templates came from a different repo directory, replace them.
        $existingSystem = $em->createQuery(
            'SELECT t FROM App\Entity\VhostTemplate t WHERE t.type = :type'
        )->setParameter('type', App\Entity\VhostTemplate::TYPE_SYSTEM)->getResult();
        $existingNames = array_map(fn($t) => $t->getName(), $existingSystem);
        $missing = array_diff(array_keys($templates), $existingNames);
        if (count($missing) >= 5 || count($existingSystem) === 0) {
            foreach ($existingSystem as $t) {
                $em->remove($t);
            }
            $em->flush();
            $missing = array_keys($templates);
        }
        foreach ($missing as $name) {
            [$meta, $content] = $templates[$name];
            upsertTemplate($em, $repo, $name, $content, $meta);
            $seeded++;
            echo "seeded:$name\n";
        }
    }
}

// Fallback: flat local templates (resources/nginx/vhost_template/ with JSON metadata header)
$flat = '/var/www/html/resources/nginx/vhost_template';
if ($seeded === 0 && is_dir($flat)) {
    foreach (scandir($flat) as $file) {
        if ($file === '.' || $file === '..') continue;
        $path = $flat . '/' . $file;
        if (!is_file($path)) continue;
        [$meta, $content] = parseTemplateFile($path);
        $name = $meta['name'] ?? ucfirst($file);
        if (!in_array($name, ['Generic', 'Static', 'Nodejs', 'Python', 'ReverseProxy', 'WordPress'], true)) {
            continue;
        }
        if (upsertTemplate($em, $repo, $name, $content, $meta)) {
            $seeded++;
            echo "seeded:$name\n";
        }
    }
}

$em->flush();
echo "done:$seeded\n";
PHP
chown www-data:www-data /tmp/clp-seed-vhost-templates.php
if ! su -s /bin/sh www-data -c "cd /var/www/html && DATABASE_URL='$DB_URL' php /tmp/clp-seed-vhost-templates.php" >/tmp/clp-vt.out 2>/tmp/clp-vt.err; then
  echo "[clp] WARNING: vhost template seed failed (non-fatal)."
  cat /tmp/clp-vt.err 2>/dev/null | head -10
fi
if grep -q '^seeded:' /tmp/clp-vt.out 2>/dev/null; then
  echo "[clp] Seeded vhost templates."
  grep '^seeded:' /tmp/clp-vt.out | sed 's/^/[clp]   /' | head -10
fi
rm -f /tmp/clp-vt.out /tmp/clp-vt.err /tmp/clp-seed-vhost-templates.php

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

# Point CloudPanel's active database server at the MariaDB container.
# On a native host this row is 127.0.0.1; in Docker MariaDB runs in clp-mariadb.
cat > /tmp/clp-sync-db-server.php <<'PHP'
<?php
require 'vendor/autoload.php';
$secret = getenv('APP_SECRET') ?: '';
$_ENV['APP_SECRET'] = $secret;
putenv('APP_SECRET=' . $secret);
$host = getenv('CLP_MYSQL_HOST') ?: 'clp-mariadb';
$port = (int) (getenv('CLP_MYSQL_PORT') ?: 3306);
$user = getenv('CLP_MYSQL_USER') ?: 'root';
$pass = getenv('CLP_MYSQL_PASSWORD');
if ($pass === false || $pass === '') { $pass = 'clp_root_change_me'; }
$k = new App\Kernel($_SERVER['APP_ENV'] ?? $_ENV['APP_ENV'] ?? 'prod', (bool) ($_SERVER['APP_DEBUG'] ?? $_ENV['APP_DEBUG'] ?? false));
$k->boot();
$em = $k->getContainer()->get('doctrine')->getManager();
$repo = $em->getRepository(App\Entity\DatabaseServer::class);
$server = $repo->findOneBy(['isActive' => true]) ?: $repo->findOneBy([], ['id' => 'ASC']);
if ($server) {
    $changed = $server->getHost() !== $host || (int) $server->getPort() !== $port || $server->getUserName() !== $user;
    $server->setHost($host);
    $server->setPort($port);
    $server->setUserName($user);
    $server->setPassword(App\Service\Crypto::encrypt($pass));
    $server->setEngine('MariaDB');
    $server->setVersion('10.11');
    $server->setIsActive(true);
    $server->setIsDefault(true);
    $em->flush();
    if ($changed) { echo "updated:$host:$port:$user\n"; }
}
PHP
if ! runuser -u www-data -- env DATABASE_URL="$DB_URL" APP_ENV="${APP_ENV:-prod}" APP_DEBUG="${APP_DEBUG:-false}" APP_SECRET="$APP_SECRET" \
    CLP_MYSQL_HOST="${CLP_MYSQL_HOST:-clp-mariadb}" CLP_MYSQL_PORT="${CLP_MYSQL_PORT:-3306}" \
    CLP_MYSQL_USER="${CLP_MYSQL_USER:-root}" CLP_MYSQL_PASSWORD="${CLP_MYSQL_PASSWORD:-clp_root_change_me}" \
    php /tmp/clp-sync-db-server.php >/tmp/clp-dbs.out 2>/tmp/clp-dbs.err; then
  echo "[clp] WARNING: database server sync failed (non-fatal)."
  head -5 /tmp/clp-dbs.err 2>/dev/null
fi
grep -q '^updated:' /tmp/clp-dbs.out 2>/dev/null && echo "[clp] Database server set to ${CLP_MYSQL_HOST:-clp-mariadb}."
rm -f /tmp/clp-dbs.out /tmp/clp-dbs.err /tmp/clp-sync-db-server.php

# Console commands may have warmed cache; ensure ownership for php-fpm (www-data).
# Do not chown /data/state: it holds site homes with their own owners.
chown -R www-data:www-data /var/www/html/var /run/php 2>/dev/null || true
chown www-data:www-data /data/db.sq3 /data/app.secret 2>/dev/null || true

# Panel vhost listens on its own port inside the container (3080 by default),
# leaving container ports 80/443 free for CloudPanel-generated site vhosts.
# CloudPanel's nginx.conf includes /etc/nginx/sites-enabled/*.conf, so the
# panel symlink must end in .conf or nginx will not load it.
sed -i -E "s/listen [0-9]+ default_server;/listen ${CLP_LISTEN_PORT:-3080} default_server;/" \
  /etc/nginx/sites-available/clp
rm -f /etc/nginx/sites-enabled/clp
ln -sf /etc/nginx/sites-available/clp /etc/nginx/sites-enabled/clp.conf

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
