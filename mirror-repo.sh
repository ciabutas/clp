#!/bin/bash
# Create a local apt mirror of the CloudPanel repository for a single OS release
# and architecture, so installs/updates still work when the public repo is down.
#
# Usage:
#   ./mirror-repo.sh [DEST_DIR] [ORIGIN] [CODENAME] [DEB_ARCH]
#
# DEB_ARCH is one or more architectures, comma or space separated
# (e.g. amd64, arm64, or "amd64 arm64"). Defaults to the host arch.
#
# Examples:
#   ./mirror-repo.sh cloudpanel-repo auto trixie
#   ./mirror-repo.sh /srv/cloudpanel-repo d17k9fuiwb52nc.cloudfront.net bookworm amd64
#   ./mirror-repo.sh cloudpanel-repo auto bookworm amd64,arm64
#
# Result layout (directly inside DEST_DIR, no hostname subfolder):
#   DEST_DIR/key.gpg
#   DEST_DIR/dists/<codename>/InRelease
#   DEST_DIR/dists/<codename>/<component>/binary-<arch>/Packages[.gz]
#   DEST_DIR/pool/...   (.deb files for all requested archs; filenames include the arch)
#
# Environment:
#   CLOUDPANEL_REPO_URL        - override base URL (e.g. http://mirror.local/cloudpanel)
#   CLOUDPANEL_REPO_COMPONENTS - components to mirror (default: stable CloudPanel components)
#   MIRROR_INCLUDE_DBGSYM=1    - also download -dbgsym/-dbg debug packages
#
# Then run install.sh with:
#   CLOUDPANEL_REPO_ORIGIN="file:///absolute/path/to/DEST_DIR" ./install.sh
# or serve DEST_DIR over HTTP and pass its URL via CLOUDPANEL_REPO_FALLBACKS.

set -e

DEST_DIR="${1:-/srv/cloudpanel-repo}"
ORIGIN="${2:-auto}"
CODENAME="${3:-$(. /etc/os-release; echo "$VERSION_CODENAME")}"
case "$(uname -m)" in
  x86_64) DEFAULT_ARCH="amd64" ;;
  aarch64|arm64) DEFAULT_ARCH="arm64" ;;
  *) DEFAULT_ARCH="$(uname -m)" ;;
esac
# One or more architectures, comma or space separated (default: host arch).
RAW_ARCHS="${4:-$DEFAULT_ARCH}"
DEB_ARCHS=()
for A in $(echo "$RAW_ARCHS" | tr ',' ' '); do
  [ -n "$A" ] && DEB_ARCHS+=("$A")
done
[ ${#DEB_ARCHS[@]} -gt 0 ] || { echo "ERROR: no architecture specified" >&2; exit 1; }
CLOUDPANEL_REPO_COMPONENTS="${CLOUDPANEL_REPO_COMPONENTS:-main nginx php-7.1 php-7.2 php-7.3 php-7.4 php-8.0 php-8.1 php-8.2 php-8.3 php-8.4 php-8.5 proftpd varnish-7}"

for CMD in curl gzip awk; do
  command -v "$CMD" >/dev/null 2>&1 || { echo "ERROR: $CMD is required" >&2; exit 1; }
done

case "$(uname -m)" in
  aarch64|arm64) DEFAULT_ORIGIN="d2xpdm4jldf31f.cloudfront.net" ;;
  *) DEFAULT_ORIGIN="d17k9fuiwb52nc.cloudfront.net" ;;
esac
[ "$ORIGIN" = "auto" ] && ORIGIN="$DEFAULT_ORIGIN"

BASE_URL="https://${ORIGIN}"
[ -n "${CLOUDPANEL_REPO_URL:-}" ] && BASE_URL="${CLOUDPANEL_REPO_URL%/}"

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
# Allow the web server user to traverse parent directories and read the mirror.
PARENT="$DEST_DIR"
while [ "$PARENT" != "/" ] && [ "$PARENT" != "/home" ]; do
  chmod o+x "$PARENT" 2>/dev/null || true
  PARENT=$(dirname "$PARENT")
done
DIST_DIR="$DEST_DIR/dists/$CODENAME"
LIST_FILE="$DEST_DIR/.deb-list"
mkdir -p "$DIST_DIR"
trap 'rm -f "$LIST_FILE" "$DEST_DIR"/*.tmp 2>/dev/null || true' EXIT

fetch()
{
  local REL="$1"
  local OUT="$DEST_DIR/$REL"
  mkdir -p "$(dirname "$OUT")"
  if [ -s "$OUT" ]; then
    return 0
  fi
  curl -fsSL --connect-timeout 15 --retry 3 --output "$OUT.tmp" "$BASE_URL/$REL" \
    || { rm -f "$OUT.tmp"; echo "ERROR: Failed to download $BASE_URL/$REL" >&2; return 1; }
  mv "$OUT.tmp" "$OUT"
}

echo "Mirroring $BASE_URL ($CODENAME/${DEB_ARCHS[*]}) into $DEST_DIR"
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
for A in "${DEB_ARCHS[@]}"; do
  if [ -n "$ARCHS" ] && ! echo "$ARCHS" | tr ' ' '\n' | grep -qx "$A"; then
    echo "ERROR: $BASE_URL does not publish architecture $A (available: $ARCHS)" >&2
    exit 1
  fi
done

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

: > "$LIST_FILE"
for COMP in $COMPONENTS; do
  fetch "dists/$CODENAME/$COMP/Release" || true
  for A in "${DEB_ARCHS[@]}"; do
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
done

sort -u "$LIST_FILE" -o "$LIST_FILE"
if [ "${MIRROR_INCLUDE_DBGSYM:-0}" != "1" ]; then
  grep -v -- '-dbgsym_\|-dbg_' "$LIST_FILE" > "$LIST_FILE.filtered" || true
  mv "$LIST_FILE.filtered" "$LIST_FILE"
fi
TOTAL=$(grep -c . "$LIST_FILE" || true)
echo "Downloading $TOTAL package files..."
COUNT=0
while IFS= read -r REL; do
  [ -n "$REL" ] || continue
  COUNT=$((COUNT + 1))
  printf "  [%d/%d] %s\n" "$COUNT" "$TOTAL" "$REL"
  fetch "$REL"
done < "$LIST_FILE"

chmod -R a+rX "$DEST_DIR"

echo "Done. Mirror contents:"
echo "  $DEST_DIR/key.gpg"
echo "  $DEST_DIR/dists/$CODENAME/"
echo "  $DEST_DIR/pool/ ($TOTAL .deb files)"
echo ""
echo "Use CLOUDPANEL_REPO_ORIGIN=\"file://$DEST_DIR\" with install.sh,"
echo "or serve $DEST_DIR via nginx/http and pass it in CLOUDPANEL_REPO_FALLBACKS."
