#!/bin/bash -x

VERBOSE=0
OS_NAME=
OS_VERSION=
OS_CODE_NAME=
ARCH=
DEB_ARCH=
export IP=
export DEBIAN_FRONTEND=noninteractive
[[ -z "$CREATE_AMI" ]] && export CREATE_AMI
[[ -z "$DB_ENGINE" ]] && export DB_ENGINE="MYSQL_8.0"

# CloudPanel repo mirror / fallback configuration.
# CLOUDPANEL_REPO_ORIGIN    - primary repo, replaces the default CloudFront origin (host or full URL)
# CLOUDPANEL_REPO_FALLBACKS - extra mirrors tried/failed over to, comma or space separated
# CLOUDPANEL_REPO_KEY_URL   - optional explicit GPG key URL (otherwise taken from a working mirror)
# CLOUDPANEL_PUBLIC_IP      - optional public IP override (skips the IP lookup service)
# CLOUDPANEL_IP_SERVICE     - optional alternate IP lookup URL
# Mirrors may be hostnames, https://, http:// or file:// URLs (e.g. a local mirror of the repo).
CLOUDPANEL_REPO_ORIGIN="${CLOUDPANEL_REPO_ORIGIN:-}"
CLOUDPANEL_REPO_FALLBACKS="${CLOUDPANEL_REPO_FALLBACKS:-${CLOUDPANEL_REPO_MIRROR:-}}"
CLOUDPANEL_REPO_KEY_URL="${CLOUDPANEL_REPO_KEY_URL:-}"
CLOUDPANEL_REPO_REQUIRED_COMPONENTS="${CLOUDPANEL_REPO_REQUIRED_COMPONENTS:-main nginx php-8.1 proftpd varnish-7}"
CLOUDPANEL_REPO_COMPONENTS="${CLOUDPANEL_REPO_COMPONENTS:-main nginx php-7.1 php-7.2 php-7.3 php-7.4 php-8.0 php-8.1 php-8.2 php-8.3 php-8.4 proftpd varnish-7}"
PRIMARY_REPO_URL=

export IS_LXC=0
if grep -q container=lxc "/proc/1/environ"; then
  export IS_LXC=1
fi

RED_TEXT_COLOR=`tput setaf 1`
GREEN_TEXT_COLOR=`tput setaf 2`
YELLOW_TEXT_COLOR=`tput setaf 3`
RESET_TEXT_COLOR=`tput sgr0`

if [ -z "${SWAP}" ]; then
  SWAP=true
fi

die()
{
  /bin/echo -e "ERROR: $*" >&2
  exit 1
}

verbose()
{
  if [ "$VERBOSE" -eq "1" ]; then
    echo "$@" >&2
  fi
}

setOSInfo()
{
  [ -e '/bin/uname' ] && uname='/bin/uname' || uname='/usr/bin/uname'
  ARCH=`uname -m`
  case "$ARCH" in
    x86_64) DEB_ARCH="amd64" ;;
    aarch64|arm64) DEB_ARCH="arm64" ;;
    *) DEB_ARCH="$ARCH" ;;
  esac
  OPERATING_SYSTEM=`uname -s`
  if [ "$OPERATING_SYSTEM" = 'Linux' ]; then
    if [ -e '/etc/debian_version' ]; then
      if [ -e '/etc/lsb-release' ]; then
        . /etc/lsb-release
        OS_NAME=$DISTRIB_ID
        OS_CODE_NAME=$(awk -F'=' '/VERSION_CODENAME/ {print $2}' /etc/os-release)
        OS_VERSION=$DISTRIB_RELEASE
      else
        OS_NAME='Debian'
        OS_CODE_NAME=$(awk -F= '/VERSION_CODENAME/{print $2}' /etc/os-release)
        DEBIAN_VERSION=$(cat /etc/debian_version)
        OS_VERSION=`echo $DEBIAN_VERSION | cut -d "." -f -1`
      fi
    else
      die "Unable to detect Debian or Ubuntu."
    fi
  else
    die "Operating System needs to be Linux."
  fi

  verbose "Architecture: $ARCH ($DEB_ARCH)"
  verbose "OS Name: $OS_NAME"
  verbose "OS Version: $OS_VERSION"
}

checkRequirements()
{
  apt update
  apt -y install lsof
  checkOperatingSystem
  checkPortConflicts
  checkDatabaseEngine
  checkIfHostnameResolves
  checkRootPartitionSize
}

checkOperatingSystem()
{
  if [ "$OS_NAME" = "Debian" ] || [ "$OS_NAME" = "Ubuntu" ]; then
    if [ "$OS_NAME" = "Debian" ]; then
      if [ "$OS_VERSION" != "11" ] && [ "$OS_VERSION" != "12" ]; then
        die "Only Debian 11 (Bullseye) or Debian 12 (Bookworm) are supported."
      fi
    else
      if [ "$OS_VERSION" != "22.04" ] && [ "$OS_VERSION" != "24.04" ]; then
        die "Only Ubuntu 22.04 LTS or Ubuntu 24.04 LTS are supported."
      fi
    fi
  else
    die "Operating System needs to be Debian or Ubuntu."
  fi
}

checkPortConflicts()
{
  local OPEN_PORTS=$(lsof -i:80 -i:443 -i:3306 -P -n -sTCP:LISTEN)
  if [ -n "${OPEN_PORTS}" ]; then
    die "Your system already has services running on port 80, 443 or 3306."
  fi
}

checkDatabaseEngine() {
  if [ "$OS_NAME" = "Debian" ]; then
    case $OS_VERSION in
      "11")
        case $DB_ENGINE in
          "MYSQL_5.7" | "MYSQL_8.0" | "MARIADB_10.6" | "MARIADB_10.11" | "MARIADB_11.4")
            echo "Database Engine: $DB_ENGINE"
          ;;
          *)
            die "Database Engine $DB_ENGINE not supported."
          ;;
        esac
      ;;
      "12")
        case $DB_ENGINE in
          "MYSQL_8.0" | "MARIADB_10.11" | "MARIADB_11.4")
            echo "Database Engine: $DB_ENGINE"
          ;;
          *)
            die "Database Engine $DB_ENGINE not supported."
          ;;
        esac
      ;;
      *)
        die "Unsupported Debian version: $OS_VERSION"
      ;;
    esac
  elif [ "$OS_NAME" = "Ubuntu" ]; then
    case $OS_VERSION in
      "22.04")
        case $DB_ENGINE in
          "MYSQL_8.0" | "MARIADB_10.6" | "MARIADB_10.11" | "MARIADB_11.4")
            echo "Database Engine: $DB_ENGINE"
          ;;
          *)
            die "Database Engine $DB_ENGINE not supported."
          ;;
        esac
      ;;
      "24.04")
        case $DB_ENGINE in
          "MYSQL_8.0" | "MARIADB_10.11" | "MARIADB_11.4")
            echo "Database Engine: $DB_ENGINE"
          ;;
          *)
            die "Database Engine $DB_ENGINE not supported."
          ;;
        esac
      ;;
      *)
        die "Unsupported Ubuntu version: $OS_VERSION"
      ;;
    esac
  else
    die "Unsupported OS: $OS_NAME"
  fi
}

checkIfHostnameResolves()
{
  local LOCAL_IP=$(getent hosts "$HOSTNAME" | awk '{print $1}')
  if [ -z "${LOCAL_IP}" ]; then
    die "Hostname $HOSTNAME does not resolve. Set a hosts entry in: /etc/hosts"
  fi
}

checkRootPartitionSize()
{
  # In KB
  local ROOT_PARTITION=$(df --output=avail / | sed '1d')
  if [ $ROOT_PARTITION -lt 6000000 ]; then
    die "At least 6GB of free hard disk space is required"
  fi
}

removeUnnecessaryPackages()
{
  apt -y --purge remove mysql* &> /dev/null
}

setIp()
{
  if [ -n "${CLOUDPANEL_PUBLIC_IP}" ]; then
    IP="${CLOUDPANEL_PUBLIC_IP}"
    return 0
  fi

  IP=$(curl -sk --connect-timeout 10 --retry 3 --retry-delay 0 "${CLOUDPANEL_IP_SERVICE:-https://d3qnd54q8gb3je.cloudfront.net/}")
  IP=$(echo "$IP" | cut -d"," -f1)
  if [ -z "$IP" ]; then
    IP=$(curl -4 -sk --connect-timeout 10 --max-time 15 https://api.ipify.org 2>/dev/null || true)
  fi
  if [ -z "$IP" ]; then
    IP=$(curl -4 -sk --connect-timeout 10 --max-time 15 https://ipecho.net/plain 2>/dev/null || true)
  fi
}

setupRequiredPackages()
{
  apt -y upgrade
  apt -y install gnupg apt-transport-https debsums chrony redis-server ca-certificates curl
  DEBIAN_FRONTEND=noninteractive apt-get install -y postfix
  if [ "$SWAP" != false ] ; then
    echo "CONF_SWAPFILE=/home/.swap" > /etc/dphys-swapfile
    echo "CONF_SWAPSIZE=2048" >> /etc/dphys-swapfile
    echo "CONF_MAXSWAP=2048" >> /etc/dphys-swapfile
    DEBIAN_FRONTEND=noninteractive apt-get -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confnew install dphys-swapfile
  fi
}

generateLocales()
{
  apt -y install locales locales-all
  /usr/sbin/locale-gen en_US && /usr/sbin/locale-gen en_US.UTF-8
}

# --- Repository mirror / fallback helpers ---

normalizeRepoUrl()
{
  local VALUE="$1"
  VALUE="${VALUE#"${VALUE%%[![:space:]]*}"}"
  VALUE="${VALUE%"${VALUE##*[![:space:]]}"}"
  VALUE="${VALUE%/}"
  case "$VALUE" in
    http://*|https://*|file://*) echo "$VALUE" ;;
    *) [ -n "$VALUE" ] && echo "https://$VALUE" ;;
  esac
}

repoUrlExists()
{
  local URL="$1"
  case "$URL" in
    file://*) [ -f "${URL#file://}" ] ;;
    *) curl -fsIL --connect-timeout 10 --max-time 20 "$URL" >/dev/null 2>&1 ;;
  esac
}

repoReadFile()
{
  local URL="$1"
  case "$URL" in
    file://*) cat "${URL#file://}" 2>/dev/null ;;
    *) curl -fsSL --connect-timeout 10 --max-time 20 "$URL" 2>/dev/null ;;
  esac
}

# Checks that a mirror serves this distro's release file, required components and
# architecture. Prints the space-separated list of usable components on success.
repoInspect()
{
  local URL="$1"
  local RELEASE_TEXT="" COMPONENTS="" ARCHS="" COMP ARCH FOUND

  RELEASE_TEXT=$(repoReadFile "$URL/dists/$OS_CODE_NAME/InRelease" || repoReadFile "$URL/dists/$OS_CODE_NAME/Release")
  [ -n "$RELEASE_TEXT" ] || return 1

  COMPONENTS=$(echo "$RELEASE_TEXT" | awk -F': *' '$1=="Components"{print $2; exit}')
  ARCHS=$(echo "$RELEASE_TEXT" | awk -F': *' '$1=="Architectures"{print $2; exit}')

  if [ -n "$COMPONENTS" ] && [ -n "$ARCHS" ]; then
    echo "$ARCHS" | tr ' ' '\n' | grep -qx "$DEB_ARCH" || return 1
    for COMP in $CLOUDPANEL_REPO_REQUIRED_COMPONENTS; do
      echo "$COMPONENTS" | tr ' ' '\n' | grep -qx "$COMP" || return 1
    done
    for COMP in $CLOUDPANEL_REPO_COMPONENTS; do
      if echo "$COMPONENTS" | tr ' ' '\n' | grep -qx "$COMP"; then
        FOUND="$FOUND $COMP"
      fi
    done
    echo "${FOUND# }"
    return 0
  fi

  # Minimal/local mirrors without InRelease metadata: probe index files directly.
  for COMP in $CLOUDPANEL_REPO_REQUIRED_COMPONENTS; do
    if repoUrlExists "$URL/dists/$OS_CODE_NAME/$COMP/binary-$DEB_ARCH/Packages.gz" \
      || repoUrlExists "$URL/dists/$OS_CODE_NAME/$COMP/binary-$DEB_ARCH/Packages" \
      || repoUrlExists "$URL/dists/$OS_CODE_NAME/$COMP/binary-$DEB_ARCH/Release"; then
      FOUND="$FOUND $COMP"
    else
      return 1
    fi
  done
  for COMP in $CLOUDPANEL_REPO_COMPONENTS; do
    case " $FOUND " in
      *" $COMP "*) continue ;;
    esac
    if repoUrlExists "$URL/dists/$OS_CODE_NAME/$COMP/binary-$DEB_ARCH/Packages.gz" \
      || repoUrlExists "$URL/dists/$OS_CODE_NAME/$COMP/binary-$DEB_ARCH/Packages" \
      || repoUrlExists "$URL/dists/$OS_CODE_NAME/$COMP/binary-$DEB_ARCH/Release"; then
      FOUND="$FOUND $COMP"
    fi
  done
  echo "${FOUND# }"
}

inArray()
{
  local NEEDLE="$1"
  shift
  local ITEM
  for ITEM in "$@"; do
    [ "$ITEM" = "$NEEDLE" ] && return 0
  done
  return 1
}

repoEntryOrigin()
{
  echo "${1#*://}"
}

addAptSourceList()
{
  local DEFAULT_ORIGIN="$1"
  local -a CANDIDATES=() WORKING_URLS=() WORKING_COMPS=() WORKING_KEYS=() WORKING_ORIGINS=()
  local URL COMPS CANDIDATE KEY_URL PRIORITY COMP ARCHIT

  if [ -n "${CLOUDPANEL_REPO_ORIGIN}" ]; then
    for CANDIDATE in $(echo "${CLOUDPANEL_REPO_ORIGIN}" | tr ',' ' '); do
      CANDIDATES+=("$CANDIDATE")
    done
  else
    CANDIDATES+=("$DEFAULT_ORIGIN")
    # The other CloudFront origin is the arch-specific one; it will be used
    # automatically if it supports this host's architecture and components.
    if [ "$DEFAULT_ORIGIN" = "d17k9fuiwb52nc.cloudfront.net" ]; then
      CANDIDATES+=("d2xpdm4jldf31f.cloudfront.net")
    else
      CANDIDATES+=("d17k9fuiwb52nc.cloudfront.net")
    fi
  fi

  if [ -n "${CLOUDPANEL_REPO_FALLBACKS}" ]; then
    for CANDIDATE in $(echo "${CLOUDPANEL_REPO_FALLBACKS}" | tr ',' ' '); do
      CANDIDATES+=("$CANDIDATE")
    done
  fi

  for CANDIDATE in "${CANDIDATES[@]}"; do
    [ -n "$CANDIDATE" ] || continue
    URL=$(normalizeRepoUrl "$CANDIDATE")
    [ -n "$URL" ] || continue
    inArray "$URL" "${WORKING_URLS[@]}" && continue
    inArray "$(repoEntryOrigin "$URL")" "${WORKING_ORIGINS[@]}" && continue

    echo "Checking CloudPanel repo: $URL" >&2
    if COMPS=$(repoInspect "$URL"); then
      echo "CloudPanel repo usable: $URL" >&2
      WORKING_URLS+=("$URL")
      WORKING_COMPS+=("$COMPS")
      WORKING_ORIGINS+=("$(repoEntryOrigin "$URL")")
      if repoUrlExists "$URL/key.gpg"; then
        WORKING_KEYS+=("$URL/key.gpg")
      else
        WORKING_KEYS+=("")
      fi
    else
      echo "CloudPanel repo unavailable/incomplete: $URL" >&2
    fi
  done

  [ ${#WORKING_URLS[@]} -gt 0 ] || die "No usable CloudPanel repository found. Tried: ${CANDIDATES[*]}. Set CLOUDPANEL_REPO_FALLBACKS to a reachable mirror."

  PRIMARY_REPO_URL="${WORKING_URLS[0]}"
  ORIGIN=$(repoEntryOrigin "$PRIMARY_REPO_URL")
  export ORIGIN

  if [ -n "$CLOUDPANEL_REPO_KEY_URL" ]; then
    KEY_URL="$CLOUDPANEL_REPO_KEY_URL"
  else
    KEY_URL=""
    for URL in "${WORKING_KEYS[@]}"; do
      if [ -n "$URL" ]; then
        KEY_URL="$URL"
        break
      fi
    done
  fi
  if [ -n "$KEY_URL" ]; then
    echo "Installing CloudPanel apt key from: $KEY_URL" >&2
    if [ "$(id -u)" -eq 0 ]; then
      repoReadFile "$KEY_URL" | gpg --yes --dearmor -o /etc/apt/trusted.gpg.d/cloudpanel-keyring.gpg
    else
      repoReadFile "$KEY_URL" | sudo gpg --yes --dearmor -o /etc/apt/trusted.gpg.d/cloudpanel-keyring.gpg
    fi
  else
    echo "WARNING: No key.gpg found on any working mirror; apt signature verification may fail." >&2
  fi

  if [ "$ARCH" = "aarch64" ]; then
    ARCHIT="[arch=arm64]"
  else
    ARCHIT=""
  fi

  CLOUDPANEL_SOURCE_LIST="# Generated by install.sh; primary: $PRIMARY_REPO_URL"
  CLOUDPANEL_APT_PREFERENCES="# Generated by install.sh; primary: $ORIGIN"
  for ((i=0; i<${#WORKING_URLS[@]}; i++)); do
    URL="${WORKING_URLS[$i]}"
    COMPS="${WORKING_COMPS[$i]}"
    if [ "$i" -eq 0 ]; then
      PRIORITY=1000
    else
      PRIORITY=900
    fi
    for COMP in $COMPS; do
      CLOUDPANEL_SOURCE_LIST="${CLOUDPANEL_SOURCE_LIST}"$'\n'"deb $ARCHIT $URL $OS_CODE_NAME $COMP"
    done
    CLOUDPANEL_APT_PREFERENCES="${CLOUDPANEL_APT_PREFERENCES}"$'\n'"Package: *"$'\n'"Pin: origin $(repoEntryOrigin "$URL")"$'\n'"Pin-Priority: $PRIORITY"
  done

  echo -e "$CLOUDPANEL_SOURCE_LIST" > /etc/apt/sources.list.d/packages.cloudpanel.io.list
  echo -e "$CLOUDPANEL_APT_PREFERENCES" > /etc/apt/preferences.d/00packages.cloudpanel.io.pref
  apt -y update
}

installMySQL() {
  addAptSourceList "$@"

  if [ "$OS_NAME" = "Debian" ]; then
    case $OS_VERSION in
      "11")
        case $DB_ENGINE in
          "MYSQL_5.7")
            echo "deb $PRIMARY_REPO_URL $OS_CODE_NAME percona-server-server-5.7" > /etc/apt/sources.list.d/percona-mysql.list
            apt -y update
            DEBIAN_FRONTEND=noninteractive apt -y install percona-server-client-5.7 percona-server-server-5.7
            ;;
          "MYSQL_8.0")
            echo "deb $PRIMARY_REPO_URL $OS_CODE_NAME percona-server-server-8.0" > /etc/apt/sources.list.d/percona-mysql.list
            apt -y update
            DEBIAN_FRONTEND=noninteractive apt -y install percona-server-client percona-server-server
            ;;
          "MARIADB_10.6")
            wget -qO- https://mariadb.org/mariadb_release_signing_key.asc | gpg --dearmor > /etc/apt/trusted.gpg.d/mariadb.gpg
            echo "deb [arch=amd64,arm64] https://mirror.mariadb.org/repo/10.6/debian bullseye main" > /etc/apt/sources.list.d/mariadb.list
            apt -y update
            apt -y install mariadb-server
            ;;
          "MARIADB_10.11")
            wget -qO- https://mariadb.org/mariadb_release_signing_key.asc | gpg --dearmor > /etc/apt/trusted.gpg.d/mariadb.gpg
            echo "deb [arch=amd64,arm64] https://mirror.mariadb.org/repo/10.11/debian bullseye main" > /etc/apt/sources.list.d/mariadb.list
            apt -y update
            apt -y install mariadb-server
            ;;
          "MARIADB_11.4")
            wget -qO- https://mariadb.org/mariadb_release_signing_key.asc | gpg --dearmor > /etc/apt/trusted.gpg.d/mariadb.gpg
            echo "deb [arch=amd64,arm64] https://mirror.mariadb.org/repo/11.4/debian bullseye main" > /etc/apt/sources.list.d/mariadb.list
            apt -y update
            apt -y install mariadb-server
            ln -sf /usr/bin/mariadb /usr/bin/mysql
            ln -sf /usr/bin/mariadb-access /usr/bin/mysqlaccess
            ln -sf /usr/bin/mariadb-admin /usr/bin/mysqladmin
            ln -sf /usr/bin/mariadb-check /usr/bin/mysqlanalyze
            ln -sf /usr/bin/mariadb-binlog /usr/bin/mysqlbinlog
            ln -sf /usr/bin/mariadb-check /usr/bin/mysqlcheck
            ln -sf /usr/bin/mariadb-convert-table-format /usr/bin/mysql_convert_table_format
            ln -sf /usr/bin/mariadbd-multi /usr/bin/mysqld_multi
            ln -sf /usr/bin/mariadbd-safe /usr/bin/mysqld_safe
            ln -sf /usr/bin/mariadbd-safe-helper /usr/bin/mysqld_safe_helper
            ln -sf /usr/bin/mariadb-dump /usr/bin/mysqldump
            ln -sf /usr/bin/mariadb-dumpslow /usr/bin/mysqldumpslow
            ln -sf /usr/bin/mariadb-find-rows /usr/bin/mysql_find_rows
            ln -sf /usr/bin/mariadb-fix-extensions /usr/bin/mysql_fix_extensions
            ln -sf /usr/bin/mariadb-hotcopy /usr/bin/mysqlhotcopy
            ln -sf /usr/bin/mariadb-import /usr/bin/mysqlimport
            ln -sf /usr/bin/mariadb-install-db /usr/bin/mysql_install_db
            ln -sf /usr/bin/mariadb-check /usr/bin/mysqloptimize
            ln -sf /usr/bin/mariadb-plugin /usr/bin/mysql_plugin
            ln -sf /usr/bin/mariadb-check /usr/bin/mysqlrepair
            ln -sf /usr/bin/mariadb-report /usr/bin/mysqlreport
            ln -sf /usr/bin/mariadb-secure-installation /usr/bin/mysql_secure_installation
            ln -sf /usr/bin/mariadb-setpermission /usr/bin/mysql_setpermission
            ln -sf /usr/bin/mariadb-show /usr/bin/mysqlshow
            ln -sf /usr/bin/mariadb-slap /usr/bin/mysqlslap
            ln -sf /usr/bin/mariadb-tzinfo-to-sql /usr/bin/mysql_tzinfo_to_sql
            ln -sf /usr/bin/mariadb-upgrade /usr/bin/mysql_upgrade
            ln -sf /usr/bin/mariadb-waitpid /usr/bin/mysql_waitpid
          ;;
          *)
            die "Database Engine $DB_ENGINE not supported."
            ;;
        esac
      ;;
      "12")
        case $DB_ENGINE in
          "MYSQL_8.0")
            echo "deb $PRIMARY_REPO_URL $OS_CODE_NAME percona-server-server-8.0" > /etc/apt/sources.list.d/percona-mysql.list
            apt -y update
            DEBIAN_FRONTEND=noninteractive apt -y install percona-server-client percona-server-server
            ;;
          "MARIADB_10.11")
            apt -y update
            apt -y install mariadb-server
            ;;
          "MARIADB_11.4")
            wget -qO- https://mariadb.org/mariadb_release_signing_key.asc | gpg --dearmor > /etc/apt/trusted.gpg.d/mariadb.gpg
            echo "deb [arch=amd64,arm64] https://mirror.mariadb.org/repo/11.4/debian bookworm main" > /etc/apt/sources.list.d/mariadb.list
            apt -y update
            apt -y install mariadb-server
            ln -sf /usr/bin/mariadb /usr/bin/mysql
            ln -sf /usr/bin/mariadb-access /usr/bin/mysqlaccess
            ln -sf /usr/bin/mariadb-admin /usr/bin/mysqladmin
            ln -sf /usr/bin/mariadb-check /usr/bin/mysqlanalyze
            ln -sf /usr/bin/mariadb-binlog /usr/bin/mysqlbinlog
            ln -sf /usr/bin/mariadb-check /usr/bin/mysqlcheck
            ln -sf /usr/bin/mariadb-convert-table-format /usr/bin/mysql_convert_table_format
            ln -sf /usr/bin/mariadbd-multi /usr/bin/mysqld_multi
            ln -sf /usr/bin/mariadbd-safe /usr/bin/mysqld_safe
            ln -sf /usr/bin/mariadbd-safe-helper /usr/bin/mysqld_safe_helper
            ln -sf /usr/bin/mariadb-dump /usr/bin/mysqldump
            ln -sf /usr/bin/mariadb-dumpslow /usr/bin/mysqldumpslow
            ln -sf /usr/bin/mariadb-find-rows /usr/bin/mysql_find_rows
            ln -sf /usr/bin/mariadb-fix-extensions /usr/bin/mysql_fix_extensions
            ln -sf /usr/bin/mariadb-hotcopy /usr/bin/mysqlhotcopy
            ln -sf /usr/bin/mariadb-import /usr/bin/mysqlimport
            ln -sf /usr/bin/mariadb-install-db /usr/bin/mysql_install_db
            ln -sf /usr/bin/mariadb-check /usr/bin/mysqloptimize
            ln -sf /usr/bin/mariadb-plugin /usr/bin/mysql_plugin
            ln -sf /usr/bin/mariadb-check /usr/bin/mysqlrepair
            ln -sf /usr/bin/mariadb-report /usr/bin/mysqlreport
            ln -sf /usr/bin/mariadb-secure-installation /usr/bin/mysql_secure_installation
            ln -sf /usr/bin/mariadb-setpermission /usr/bin/mysql_setpermission
            ln -sf /usr/bin/mariadb-show /usr/bin/mysqlshow
            ln -sf /usr/bin/mariadb-slap /usr/bin/mysqlslap
            ln -sf /usr/bin/mariadb-tzinfo-to-sql /usr/bin/mysql_tzinfo_to_sql
            ln -sf /usr/bin/mariadb-upgrade /usr/bin/mysql_upgrade
            ln -sf /usr/bin/mariadb-waitpid /usr/bin/mysql_waitpid
          ;;
          *)
            die "Database Engine $DB_ENGINE not supported."
            ;;
        esac
      ;;
      *)
        die "Unsupported Debian version: $OS_VERSION."
        ;;
    esac
  elif [ "$OS_NAME" = "Ubuntu" ]; then
    case $OS_VERSION in
      "22.04")
        case $DB_ENGINE in
          "MYSQL_8.0")
            apt -y update
            DEBIAN_FRONTEND=noninteractive apt -y install mysql-client-8.0 mysql-server-8.0
            ;;
          "MARIADB_10.6")
            apt -y update
            apt -y install mariadb-server
            ;;
          "MARIADB_10.11")
            wget -qO- https://mariadb.org/mariadb_release_signing_key.asc | gpg --dearmor > /etc/apt/trusted.gpg.d/mariadb.gpg
            echo "deb [arch=amd64,arm64] https://mirror.mariadb.org/repo/10.11/ubuntu/ jammy main" > /etc/apt/sources.list.d/mariadb.list
            apt -y update
            apt -y install mariadb-server
            ;;
          "MARIADB_11.4")
            wget -qO- https://mariadb.org/mariadb_release_signing_key.asc | gpg --dearmor > /etc/apt/trusted.gpg.d/mariadb.gpg
            echo "deb [arch=amd64,arm64] https://mirror.mariadb.org/repo/11.4/ubuntu jammy main" > /etc/apt/sources.list.d/mariadb.list
            apt -y update
            apt -y install mariadb-server
            ;;
          *)
            die "Database Engine $DB_ENGINE not supported."
            ;;
        esac
      ;;
      "24.04")
        case $DB_ENGINE in
          "MYSQL_8.0")
            echo "deb $PRIMARY_REPO_URL $OS_CODE_NAME percona-server-server-8.0" > /etc/apt/sources.list.d/percona-mysql.list
            apt -y update
            DEBIAN_FRONTEND=noninteractive apt -y install percona-server-client percona-server-server
            ;;
          "MARIADB_10.11")
            apt -y update
            apt -y install mariadb-server
            ;;
          "MARIADB_11.4")
            wget -qO- https://mariadb.org/mariadb_release_signing_key.asc | gpg --dearmor > /etc/apt/trusted.gpg.d/mariadb.gpg
            echo "deb [arch=amd64,arm64] https://mirror.mariadb.org/repo/11.4/ubuntu noble main" > /etc/apt/sources.list.d/mariadb.list
            apt -y update
            apt -y install mariadb-server
            ;;
          *)
            die "Database Engine $DB_ENGINE not supported."
            ;;
        esac
      ;;
      *)
        die "Unsupported Ubuntu version: $OS_VERSION"
      ;;
    esac
  else
    die "Unsupported OS: $OS_NAME."
  fi
}

setupCloudPanel()
{
  DEBIAN_FRONTEND=noninteractive apt -o Dpkg::Options::="--force-overwrite" install -y cloudpanel
  local CLP_RUNNING=$(lsof -u^root -i:8443 -P -n -sTCP:LISTEN)
  if [ -z "${CLP_RUNNING}" ]; then
    die "${RED_TEXT_COLOR}CloudPanel couldn't be installed. Check the log above for errors that occurred in the install process.${RESET_TEXT_COLOR}"
  fi
  showSuccessMessage
}

showSuccessMessage()
{
  CLOUDPANEL_URL="https://$IP:8443"
  printf "\n\n"
  printf "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
  printf "${GREEN_TEXT_COLOR}The installation of CloudPanel is complete!${RESET_TEXT_COLOR}\n\n"
  printf "CloudPanel can be accessed now:${YELLOW_TEXT_COLOR} $CLOUDPANEL_URL ${RESET_TEXT_COLOR}\n"
  printf "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
}

cleanUp()
{
  history -c
  apt clean
}

if [ "${CLOUDPANEL_SKIP_MAIN:-0}" != "1" ]; then
  setOSInfo
  checkRequirements
  setIp
  setupRequiredPackages
  generateLocales
  removeUnnecessaryPackages
  installMySQL "$( [ "$ARCH" = "aarch64" ] && echo d2xpdm4jldf31f.cloudfront.net || echo d17k9fuiwb52nc.cloudfront.net )"
  setupCloudPanel
  cleanUp
fi
