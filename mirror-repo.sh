#!/bin/bash
# Create a local apt mirror of the CloudPanel repository for one or more
# architectures, so installs/updates still work when the public repo is down.
#
# Usage:
#   ./mirror-repo.sh [DEST_DIR] [ORIGIN] [CODENAME] [DEB_ARCH]
#
# DEB_ARCH is one or more architectures, comma or space separated
# (e.g. amd64, arm64, or "amd64 arm64"). When omitted, both amd64 and arm64
# are mirrored automatically, each into its own self-contained subdirectory:
#   DEST_DIR/<arch>/key.gpg
#   DEST_DIR/<arch>/dists/<codename>/...
#   DEST_DIR/<arch>/pool/...   (.deb filenames already include the arch)
#
# Examples:
#   ./mirror-repo.sh cloudpanel-repo auto trixie          # amd64 + arm64
#   ./mirror-repo.sh /srv/cloudpanel-repo d17k... bookworm amd64
#   ./mirror-repo.sh cloudpanel-repo auto bookworm amd64,arm64
#
# With CloudPanel's public origins the archs are split:
#   d17k9fuiwb52nc.cloudfront.net -> amd64 only
#   d2xpdm4jldf31f.cloudfront.net -> arm64 only
# so ORIGIN=auto picks the matching origin per arch automatically.
#
# Then run install.sh with one mirror per arch (apt picks the arch it needs):
#   CLOUDPANEL_REPO_ORIGIN="file://$PWD/cloudpanel-repo/amd64,file://$PWD/cloudpanel-repo/arm64" ./install.sh
# or serve each DEST_DIR/<arch> over HTTP and pass both URLs as fallbacks.
#
# Environment:
#   CLOUDPANEL_REPO_URL        - override base URL (used for every arch)
#   CLOUDPANEL_REPO_COMPONENTS - components to mirror (default: stable CloudPanel components)
#   MIRROR_INCLUDE_DBGSYM=1    - also download -dbgsym/-dbg debug packages
#   SURY_REPO_URL              - Sury PHP repo base URL (default https://packages.sury.org/php)
#   SURY_PACKAGE_PATTERN       - regex of Sury packages to mirror (default php-common + php5.6-*)
#   MIRROR_SURY=0              - skip mirroring the Sury PHP repo
#
# The Sury PHP repo (used for PHP 5.6 in the Docker image) is mirrored into
# DEST_DIR/sury/<arch>/ with the same layout (dists/, pool/, apt.gpg):
#   ./mirror-repo.sh cloudpanel-repo auto bookworm
#   docker build --build-arg SURY_REPO_URL=http://<mirror>/sury/amd64 .

set -e

DEST_DIR="${1:-/srv/cloudpanel-repo}"
ORIGIN="${2:-auto}"
CODENAME="${3:-$(. /etc/os-release; echo "$VERSION_CODENAME")}"

# Default: mirror both amd64 and arm64 automatically.
RAW_ARCHS="${4:-amd64 arm64}"
DEB_ARCHS=()
for A in $(echo "$RAW_ARCHS" | tr ',' ' '); do
  [ -n "$A" ] && DEB_ARCHS+=("$A")
done
[ ${#DEB_ARCHS[@]} -gt 0 ] || { echo "ERROR: no architecture specified" >&2; exit 1; }

CLOUDPANEL_REPO_COMPONENTS="${CLOUDPANEL_REPO_COMPONENTS:-main nginx php-7.1 php-7.2 php-7.3 php-7.4 php-8.0 php-8.1 php-8.2 php-8.3 php-8.4 php-8.5 proftpd varnish-7}"

# Sury PHP repo (PHP 5.6 for the Docker image). Only the PHP 5.6 packages and
# php-common are mirrored; the other Sury PHP versions are not needed.
SURY_REPO_URL="${SURY_REPO_URL:-https://packages.sury.org/php}"
SURY_CODENAME="${SURY_CODENAME:-$CODENAME}"
SURY_PACKAGE_PATTERN="${SURY_PACKAGE_PATTERN:-^(php-common|php5[.]6-.*)$}"
MIRROR_SURY="${MIRROR_SURY:-1}"

for CMD in curl gzip awk; do
  command -v "$CMD" >/dev/null 2>&1 || { echo "ERROR: $CMD is required" >&2; exit 1; }
done

# Host-based default origin (fallback for unknown/unspecified archs).
case "$(uname -m)" in
  aarch64|arm64) DEFAULT_ORIGIN="d2xpdm4jldf31f.cloudfront.net" ;;
  *) DEFAULT_ORIGIN="d17k9fuiwb52nc.cloudfront.net" ;;
esac

# Pick the CloudPanel origin that publishes a given architecture.
arch_origin() {
  case "$1" in
    amd64) echo "d17k9fuiwb52nc.cloudfront.net" ;;
    aarch64|arm64) echo "d2xpdm4jldf31f.cloudfront.net" ;;
    *) echo "$DEFAULT_ORIGIN" ;;
  esac
}

if [ -n "${CLOUDPANEL_REPO_URL:-}" ]; then
  BASE_URL="${CLOUDPANEL_REPO_URL%/}"
  URL_OVERRIDE=1
else
  URL_OVERRIDE=0
fi

if ! mkdir -p "$DEST_DIR"; then
  echo "ERROR: Cannot create destination directory: $DEST_DIR" >&2
  exit 1
fi
if [ ! -w "$DEST_DIR" ]; then
  echo "ERROR: $DEST_DIR is not writable by $(id -un)." >&2
  echo "Fix permissions (e.g. sudo chown -R $(id -un):$(id -gn) \"$DEST_DIR\") or choose another directory." >&2
  exit 1
fi
DEST_DIR=$(cd "$DEST_DIR" && pwd)

# MIRROR_DIR and BASE_URL are set per-arch below; fetch() uses them.
fetch()
{
  local REL="$1"
  local OUT="$MIRROR_DIR/$REL"
  mkdir -p "$(dirname "$OUT")"
  if [ -s "$OUT" ]; then
    return 0
  fi
  curl -fsSL --connect-timeout 15 --retry 3 --output "$OUT.tmp" "$BASE_URL/$REL" \
    || { rm -f "$OUT.tmp"; echo "ERROR: Failed to download $BASE_URL/$REL" >&2; return 1; }
  mv "$OUT.tmp" "$OUT"
}

GRAND_TOTAL=0
for A in "${DEB_ARCHS[@]}"; do
  MIRROR_DIR="$DEST_DIR/$A"
  if [ "$URL_OVERRIDE" = "1" ]; then
    : # BASE_URL already set from CLOUDPANEL_REPO_URL
  else
    BASE_URL="https://$(arch_origin "$A")"
  fi

  mkdir -p "$MIRROR_DIR"
  if [ ! -w "$MIRROR_DIR" ]; then
    echo "ERROR: $MIRROR_DIR is not writable by $(id -un)." >&2
    exit 1
  fi

  echo "Mirroring $BASE_URL ($CODENAME/$A) into $MIRROR_DIR"
  DIST_DIR="$MIRROR_DIR/dists/$CODENAME"
  LIST_FILE="$MIRROR_DIR/.deb-list"
  mkdir -p "$DIST_DIR"
  : > "$LIST_FILE"

  fetch "key.gpg"

  RELEASE_FILE=""
  for CANDIDATE in "InRelease" "Release"; do
    if fetch "dists/$CODENAME/$CANDIDATE"; then
      RELEASE_FILE="$CANDIDATE"
      break
    fi
  done
  [ -n "$RELEASE_FILE" ] || { echo "ERROR: No InRelease/Release found at $BASE_URL/dists/$CODENAME/" >&2; exit 1; }

  REPO_COMPONENTS=$(awk -F': *' '$1=="Components"{print $2; exit}' "$DIST_DIR/$RELEASE_FILE")
  ARCHS=$(awk -F': *' '$1=="Architectures"{print $2; exit}' "$DIST_DIR/$RELEASE_FILE")
  [ -n "$REPO_COMPONENTS" ] || { echo "ERROR: Cannot read Components from $RELEASE_FILE" >&2; exit 1; }
  if [ -n "$ARCHS" ] && ! echo "$ARCHS" | tr ' ' '\n' | grep -qx "$A"; then
    echo "ERROR: $BASE_URL does not publish architecture $A (available: $ARCHS)" >&2
    exit 1
  fi

  [ "$RELEASE_FILE" = "InRelease" ] && fetch "dists/$CODENAME/Release.gpg" || true

  # Intersect requested stable components with what the repo publishes.
  COMPONENTS=""
  for COMP in $CLOUDPANEL_REPO_COMPONENTS; do
    if echo "$REPO_COMPONENTS" | tr ' ' '\n' | grep -qx "$COMP"; then
      COMPONENTS="$COMPONENTS $COMP"
    fi
  done
  COMPONENTS="${COMPONENTS# }"
  [ -z "$COMPONENTS" ] && COMPONENTS="$REPO_COMPONENTS"

  for COMP in $COMPONENTS; do
    BIN_DIR="dists/$CODENAME/$COMP/binary-$A"
    PACKAGES_FILE=""
    for CANDIDATE in "Packages.gz" "Packages"; do
      if fetch "$BIN_DIR/$CANDIDATE"; then
        PACKAGES_FILE="$CANDIDATE"
        break
      fi
    done
    [ -n "$PACKAGES_FILE" ] || { echo "WARNING: No Packages index for $COMP/$A" >&2; continue; }

    echo "  index: $COMP ($A) ($PACKAGES_FILE)"
    if [ "$PACKAGES_FILE" = "Packages.gz" ]; then
      gzip -dc "$DIST_DIR/$COMP/binary-$A/Packages.gz" \
        | awk '/^Filename: /{print $2}' >> "$LIST_FILE"
    else
      awk '/^Filename: /{print $2}' "$DIST_DIR/$COMP/binary-$A/Packages" >> "$LIST_FILE"
    fi
  done

  sort -u "$LIST_FILE" -o "$LIST_FILE"
  if [ "${MIRROR_INCLUDE_DBGSYM:-0}" != "1" ]; then
    grep -v -- '-dbgsym_\|-dbg_' "$LIST_FILE" > "$LIST_FILE.filtered" || true
    mv "$LIST_FILE.filtered" "$LIST_FILE"
  fi
  TOTAL=$(grep -c . "$LIST_FILE" || true)
  echo "Downloading $TOTAL package files for $A..."
  COUNT=0
  while IFS= read -r REL; do
    [ -n "$REL" ] || continue
    COUNT=$((COUNT + 1))
    printf "  [%d/%d] %s\n" "$COUNT" "$TOTAL" "$REL"
    fetch "$REL"
  done < "$LIST_FILE"

  chmod -R a+rX "$MIRROR_DIR"
  GRAND_TOTAL=$((GRAND_TOTAL + TOTAL))
  echo "Done arch $A: $TOTAL packages in $MIRROR_DIR"
done

SURY_GRAND_TOTAL=0
if [ "$MIRROR_SURY" = "1" ]; then
  for A in "${DEB_ARCHS[@]}"; do
    MIRROR_DIR="$DEST_DIR/sury/$A"
    BASE_URL="${SURY_REPO_URL%/}"
    mkdir -p "$MIRROR_DIR"
    [ -w "$MIRROR_DIR" ] || { echo "ERROR: $MIRROR_DIR is not writable by $(id -un)." >&2; exit 1; }

    echo "Mirroring $BASE_URL ($SURY_CODENAME/$A) into $MIRROR_DIR"
    DIST_DIR="$MIRROR_DIR/dists/$SURY_CODENAME"
    LIST_FILE="$MIRROR_DIR/.deb-list"
    mkdir -p "$DIST_DIR"
    : > "$LIST_FILE"

    fetch "apt.gpg"

    RELEASE_FILE=""
    for CANDIDATE in "InRelease" "Release"; do
      if fetch "dists/$SURY_CODENAME/$CANDIDATE"; then
        RELEASE_FILE="$CANDIDATE"
        break
      fi
    done
    [ -n "$RELEASE_FILE" ] || { echo "ERROR: No InRelease/Release found at $BASE_URL/dists/$SURY_CODENAME/" >&2; exit 1; }
    [ "$RELEASE_FILE" = "InRelease" ] && fetch "dists/$SURY_CODENAME/Release.gpg" || true

    REPO_COMPONENTS=$(awk -F': *' '$1=="Components"{print $2; exit}' "$DIST_DIR/$RELEASE_FILE")
    ARCHS=$(awk -F': *' '$1=="Architectures"{print $2; exit}' "$DIST_DIR/$RELEASE_FILE")
    [ -n "$REPO_COMPONENTS" ] || REPO_COMPONENTS="main"
    if [ -n "$ARCHS" ] && ! echo "$ARCHS" | tr ' ' '\n' | grep -qx "$A"; then
      echo "ERROR: $BASE_URL does not publish architecture $A (available: $ARCHS)" >&2
      exit 1
    fi

    for COMP in $REPO_COMPONENTS; do
      BIN_DIR="dists/$SURY_CODENAME/$COMP/binary-$A"
      PACKAGES_FILE=""
      for CANDIDATE in "Packages.gz" "Packages"; do
        if fetch "$BIN_DIR/$CANDIDATE"; then
          PACKAGES_FILE="$CANDIDATE"
          break
        fi
      done
      [ -n "$PACKAGES_FILE" ] || { echo "WARNING: No Packages index for $COMP/$A" >&2; continue; }

      echo "  index: $COMP ($A) ($PACKAGES_FILE, filter: $SURY_PACKAGE_PATTERN)"
      if [ "$PACKAGES_FILE" = "Packages.gz" ]; then
        gzip -dc "$DIST_DIR/$COMP/binary-$A/Packages.gz"
      else
        cat "$DIST_DIR/$COMP/binary-$A/Packages"
      fi | awk -v pat="$SURY_PACKAGE_PATTERN" '
        BEGIN { RS = ""; FS = "\n" }
        {
          name = ""; file = "";
          for (i = 1; i <= NF; i++) {
            if ($i ~ /^Package: /) name = substr($i, 10);
            if ($i ~ /^Filename: /) file = substr($i, 11);
          }
          if (name ~ pat && file != "") print file;
        }' >> "$LIST_FILE"
    done

    sort -u "$LIST_FILE" -o "$LIST_FILE"
    if [ "${MIRROR_INCLUDE_DBGSYM:-0}" != "1" ]; then
      grep -v -- '-dbgsym_\|-dbg_' "$LIST_FILE" > "$LIST_FILE.filtered" || true
      mv "$LIST_FILE.filtered" "$LIST_FILE"
    fi
    TOTAL=$(grep -c . "$LIST_FILE" || true)
    echo "Downloading $TOTAL package files for $A..."
    COUNT=0
    while IFS= read -r REL; do
      [ -n "$REL" ] || continue
      COUNT=$((COUNT + 1))
      printf "  [%d/%d] %s\n" "$COUNT" "$TOTAL" "$REL"
      fetch "$REL"
    done < "$LIST_FILE"

    chmod -R a+rX "$MIRROR_DIR"
    SURY_GRAND_TOTAL=$((SURY_GRAND_TOTAL + TOTAL))
    echo "Done Sury arch $A: $TOTAL packages in $MIRROR_DIR"
  done
fi

chmod -R a+rX "$DEST_DIR"

echo "Done. Mirrors ($GRAND_TOTAL CloudPanel + $SURY_GRAND_TOTAL Sury PHP packages total):"
for A in "${DEB_ARCHS[@]}"; do
  echo "  $DEST_DIR/$A/"
  [ "$MIRROR_SURY" = "1" ] && echo "  $DEST_DIR/sury/$A/"
done
echo ""
echo "Use one mirror per arch with install.sh (apt picks the arch it needs):"
echo "  CLOUDPANEL_REPO_ORIGIN=\"file://$DEST_DIR/amd64,file://$DEST_DIR/arm64\" ./install.sh"
echo "or serve each DEST_DIR/<arch> over HTTP and pass both URLs as fallbacks."
echo ""
echo "For Docker builds, point SURY_REPO_URL at the Sury mirror for your arch:"
echo "  docker build --build-arg SURY_REPO_URL=http://<mirror>/sury/amd64 ."
