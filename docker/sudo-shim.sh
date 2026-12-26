#!/bin/sh
# Minimal sudo replacement for the container image.
# CloudPanel commands are hard-coded to call /usr/bin/sudo.
# This shim accepts the common sudo options and runs the command directly.
set -e

user=""
while [ $# -gt 0 ]; do
  case "$1" in
    -u|--user)
      user="${2:-}"
      shift 2
      ;;
    --user=*)
      user="${1#*=}"
      shift
      ;;
    -g|-C|-p|-h|-r|-t|-T|-U)
      shift 2
      ;;
    --)
      shift
      break
      ;;
    -*)
      shift
      ;;
    *)
      break
      ;;
  esac
done

if [ $# -eq 0 ]; then
  exit 1
fi

if [ -n "$user" ] && [ "$user" != "root" ] && [ "$(id -u)" = "0" ] && command -v runuser >/dev/null 2>&1; then
  exec runuser -u "$user" -- "$@"
fi

# Persist site/SSH accounts after account management commands.
case "$(basename "$1")" in
  useradd|userdel|usermod|groupadd|groupdel|groupmod|gpasswd|chpasswd)
    set +e
    "$@"
    rc=$?
    if [ -x /usr/local/bin/clp-sync-users ]; then
      /usr/local/bin/clp-sync-users >/dev/null 2>&1 || true
    fi
    exit $rc
    ;;
esac

exec "$@"
