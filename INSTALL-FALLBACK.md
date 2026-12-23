# CloudPanel install with repo fallback

`install.sh` is the original CloudPanel installer with repository mirror/fallback support added.

## What changed vs. upstream installer

- Probes candidate CloudPanel apt mirrors before writing `/etc/apt/sources.list.d/packages.cloudpanel.io.list`, checking `dists/<codename>/InRelease`, required components and the host's Debian architecture (`amd64`/`arm64`).
- Uses both CloudFront origins (`d17k9fuiwb52nc.cloudfront.net` for amd64, `d2xpdm4jldf31f.cloudfront.net` for arm64) plus any mirrors you supply; the working mirrors are written to the sources list with pin priority `1000` for primary and `900` for backups, so apt can fail over if the primary drops mid-install.
- Only components actually present on a mirror are added, avoiding `apt update` errors on partial mirrors.
- GPG key is fetched from the first working mirror (`key.gpg`), overridable with `CLOUDPANEL_REPO_KEY_URL`.
- Accepts hostnames or full `https://`, `http://` and `file://` URLs (local self-hosted mirror).
- `setIp()` falls back to `https://api.ipify.org` / `https://ipecho.net/plain` if the CloudFront IP endpoint is unreachable, and accepts `CLOUDPANEL_PUBLIC_IP`.
- `CLOUDPANEL_SKIP_MAIN=1` sources the functions without running the install (useful for testing).

## Usage

Default (auto-selects working CloudFront origin):
```sh
./install.sh
```

Force a specific mirror and add fallbacks:
```sh
CLOUDPANEL_REPO_ORIGIN="https://mirror.example.com/cloudpanel" \
CLOUDPANEL_REPO_FALLBACKS="https://backup.example.com/cloudpanel, file:///srv/cloudpanel-repo" \
./install.sh
```

Build a local mirror first (works offline when the public repo is down):
```sh
./mirror-repo.sh cloudpanel-repo auto trixie
# Optional 4th arg forces arch: ./mirror-repo.sh cloudpanel-repo auto bookworm amd64
# Then either use it directly (absolute path):
CLOUDPANEL_REPO_ORIGIN="file:///home/c4-yt/htdocs/yt.c4.lt/clp/cloudpanel-repo" ./install.sh
# or serve cloudpanel-repo over HTTP on your LAN and add its URL to
# CLOUDPANEL_REPO_FALLBACKS on every host you install.
```
`mirror-repo.sh` places files directly in `DEST_DIR` (`key.gpg`, `dists/<codename>/`, `pool/`, no hostname subfolder) and only downloads metadata + `.deb` files for the chosen codename and architecture.

Other environment variables: `DB_ENGINE`, `SWAP`, `CREATE_AMI`, `CLOUDPANEL_REPO_KEY_URL`, `CLOUDPANEL_REPO_REQUIRED_COMPONENTS`, `CLOUDPANEL_REPO_COMPONENTS`, `CLOUDPANEL_PUBLIC_IP`, `CLOUDPANEL_IP_SERVICE`.
