#!/bin/bash
# Create a local mirror of the CloudPanel apt repository so installs/updates
# still work when the public CloudFront repo is down.
#
# Usage:
#   ./mirror-repo.sh [DEST_DIR] [ORIGIN] [CODENAME]
#
# Examples:
#   ./mirror-repo.sh /srv/cloudpanel-repo d17k9fuiwb52nc.cloudfront.net bookworm
#   ./mirror-repo.sh /srv/cloudpanel-repo d2xpdm4jldf31f.cloudfront.net bookworm
#
# Then run install.sh with:
#   CLOUDPANEL_REPO_ORIGIN="file:///srv/cloudpanel-repo" ./install.sh
# or serve DEST_DIR over HTTP and pass its URL via CLOUDPANEL_REPO_FALLBACKS.

set -e

DEST_DIR="${1:-/srv/cloudpanel-repo}"
ORIGIN="${2:-d17k9fuiwb52nc.cloudfront.net}"
CODENAME="${3:-$(. /etc/os-release; echo "$VERSION_CODENAME")}"

for CMD in wget curl; do
  command -v "$CMD" >/dev/null 2>&1 || { echo "ERROR: $CMD is required" >&2; exit 1; }
done

case "$(uname -m)" in
  aarch64|arm64) DEFAULT_ORIGIN="d2xpdm4jldf31f.cloudfront.net" ;;
  *) DEFAULT_ORIGIN="d17k9fuiwb52nc.cloudfront.net" ;;
esac
[ "$ORIGIN" = "auto" ] && ORIGIN="$DEFAULT_ORIGIN"

BASE_URL="https://${ORIGIN}"
[ -n "${CLOUDPANEL_REPO_URL:-}" ] && BASE_URL="${CLOUDPANEL_REPO_URL%/}"

mkdir -p "$DEST_DIR"

echo "Mirroring $BASE_URL ($CODENAME) into $DEST_DIR"
curl -fsSL "$BASE_URL/key.gpg" -o "$DEST_DIR/key.gpg"
wget --mirror --no-parent --continue --tries=3 --timeout=20 --no-verbose \
  --directory-prefix="$DEST_DIR" \
  "$BASE_URL/dists/$CODENAME/" \
  "$BASE_URL/pool/"

echo "Done. Use CLOUDPANEL_REPO_ORIGIN=\"file://$DEST_DIR\" with install.sh,"
echo "or serve $DEST_DIR via nginx/http and pass it in CLOUDPANEL_REPO_FALLBACKS."
