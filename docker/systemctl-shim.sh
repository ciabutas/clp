#!/bin/sh
# Minimal systemctl replacement for the container image.
# CloudPanel checks and controls services with /usr/bin/systemctl.
# This shim maps service names to processes running in this container.

action="${1:-}"
service="${2:-}"

is_running() {
  case "$1" in
    nginx)
      pidof nginx >/dev/null 2>&1
      ;;
    redis-server|redis)
      pidof redis-server >/dev/null 2>&1
      ;;
    varnish|varnishd)
      pidof varnishd >/dev/null 2>&1
      ;;
    mysql|mariadb)
      nc -z -w 1 "${CLP_MYSQL_HOST:-clp-mariadb}" "${CLP_MYSQL_PORT:-3306}" >/dev/null 2>&1
      ;;
    php*-fpm)
      ver="${1#php}"
      ver="${ver%-fpm}"
      [ -x "/usr/sbin/php-fpm${ver}" ] || return 1
      pidof "php-fpm${ver}" >/dev/null 2>&1
      ;;
    *)
      return 1
      ;;
  esac
}

start_service() {
  case "$1" in
    nginx)
      if ! is_running nginx; then nginx; fi
      ;;
    redis-server|redis)
      if ! is_running redis-server; then redis-server --daemonize yes >/dev/null 2>&1; fi
      ;;
    varnish|varnishd)
      if ! is_running varnish; then
        mkdir -p /var/lib/varnish /etc/varnish
        if [ ! -f /etc/varnish/secret ]; then
          head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n' > /etc/varnish/secret
        fi
        varnishd -a 127.0.0.1:6081 -T 127.0.0.1:6082 -f /etc/varnish/default.vcl \
          -S /etc/varnish/secret -s malloc,64m >/dev/null 2>&1 || true
      fi
      ;;
    php*-fpm)
      ver="${1#php}"
      ver="${ver%-fpm}"
      bin="/usr/sbin/php-fpm${ver}"
      [ -x "$bin" ] || return 1
      if ! is_running "php${ver}-fpm"; then
        mkdir -p /run/php
        "$bin" --daemonize --fpm-config "/etc/php/${ver}/fpm/php-fpm.conf" \
          --pid "/run/php/php${ver}-fpm.pid" >/dev/null 2>&1
      fi
      ;;
    mysql|mariadb)
      # MariaDB runs in its own container (clp-mariadb) managed by the compose file.
      ;;
  esac
}

stop_service() {
  case "$1" in
    redis-server|redis)
      redis-cli shutdown nosave >/dev/null 2>&1 || true
      ;;
    varnish|varnishd)
      pkill -x varnishd >/dev/null 2>&1 || true
      ;;
    php*-fpm)
      ver="${1#php}"
      ver="${ver%-fpm}"
      pidfile="/run/php/php${ver}-fpm.pid"
      if [ -f "$pidfile" ]; then
        kill -TERM "$(cat "$pidfile")" 2>/dev/null || true
        rm -f "$pidfile"
      fi
      ;;
    nginx)
      # nginx is PID 1 in this container; never stop it, only reload.
      ;;
  esac
}

reload_service() {
  case "$1" in
    nginx)
      if is_running nginx; then nginx -s reload >/dev/null 2>&1 || true; else nginx; fi
      ;;
    php*-fpm)
      ver="${1#php}"
      ver="${ver%-fpm}"
      pidfile="/run/php/php${ver}-fpm.pid"
      if [ -f "$pidfile" ] && is_running "php${ver}-fpm"; then
        kill -USR2 "$(cat "$pidfile")" 2>/dev/null || true
      else
        start_service "$1"
      fi
      ;;
    *)
      start_service "$1"
      ;;
  esac
}

case "$action" in
  is-active)
    if is_running "$service"; then
      echo "active"
      exit 0
    fi
    echo "inactive"
    exit 3
    ;;
  is-enabled)
    echo "enabled"
    exit 0
    ;;
  start)
    start_service "$service"
    ;;
  stop)
    stop_service "$service"
    ;;
  restart|try-restart)
    if [ "$service" = "nginx" ]; then
      reload_service nginx
    else
      stop_service "$service"
      sleep 1
      start_service "$service"
    fi
    ;;
  reload|reload-or-restart)
    reload_service "$service"
    ;;
  status|show|is-failed)
    if is_running "$service"; then
      echo "active"
      exit 0
    fi
    echo "inactive"
    exit 3
    ;;
  *)
    exit 0
    ;;
esac
