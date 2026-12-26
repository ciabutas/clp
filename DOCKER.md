# Running the CloudPanel app in Docker

Containerizes the cloned Symfony app (`files/`) with nginx + PHP 8.1-FPM and a persistent SQLite database volume. No host-level CloudPanel services, MySQL, or system users are required to view/log in to the panel.

## Requirements
- Docker Engine + Docker Compose plugin (or `docker compose` v2)

## Build and start
```sh
cd /home/c4-yt/htdocs/yt.c4.lt/clp
docker compose up -d --build
```
Open `http://localhost:3080/` (redirects to `/login`). CloudPanel's nginx listens on container port `3080` for the UI; container ports `80`/`443` are left free for CloudPanel-generated site vhosts (including ACME HTTP-01 challenges).

On **first boot with an empty data volume**, the container creates a clean DB (no pre-seeded users/data). Set admin env vars before first start so you can log in:

```sh
CLP_ADMIN_USER=admin CLP_ADMIN_EMAIL=admin@example.com CLP_ADMIN_PASSWORD='StrongPass!' docker compose up -d --build
```

Or manage users manually:
```sh
docker compose exec cloudpanel php bin/console user:list
docker compose exec cloudpanel php bin/console user:add \
  --userName='admin' --email='admin@example.com' --firstName='Admin' --lastName='User' \
  --password='StrongPass!' --role='admin' --timezone='UTC' --status='1'
docker compose exec cloudpanel php bin/console user:reset:password --userName='admin' --password='NewPass!'
```

## Configuration
Environment variables (set in `docker-compose.yml` or passed before `docker compose up`):
| Variable | Default | Purpose |
|---|---|---|
| `CLP_HTTP_PORT` | `3080` | Host port mapped to container port 3080 (CloudPanel UI) |
| `CLP_SITE_HTTP_PORT` | `80` | Host port mapped to container port 80 (sites / ACME HTTP-01) |
| `CLP_SITE_HTTPS_PORT` | `443` | Host port mapped to container port 443 (sites HTTPS) |
| `CLP_LISTEN_PORT` | `3080` | Port CloudPanel's UI vhost listens on inside the container |
| `APP_ENV` | `prod` | Symfony environment |
| `APP_DEBUG` | `false` | Symfony debug |
| `APP_SECRET` | auto-generate on first boot if default/empty | Symfony secret (persisted to `/data/app.secret`) |
| `DATABASE_URL` | `sqlite:////data/db.sq3` | DB DSN (SQLite default; can point to MariaDB/MySQL) |
| `TRUSTED_PROXIES` | `127.0.0.1,REMOTE_ADDR` | Trust proxy/port-mapped ingress so redirects keep external port/scheme |
| `CLP_ADMIN_USER/EMAIL/PASSWORD` | empty | Create initial admin only on first DB initialization |

The entrypoint writes `/var/www/html/.env.local` on every start from these variables, so host paths from the original `.env` are never used.

On first boot (when `/data/db.sq3` does not exist), the container creates a **clean** DB schema and optionally the initial admin user. No pre-populated DB is shipped in the image. Data persists in the `clp-data` Docker volume across restarts/rebuilds.

## Useful commands
```sh
docker compose logs -f cloudpanel
docker compose exec cloudpanel sh
docker compose exec cloudpanel php bin/console about
docker compose exec cloudpanel php bin/console cache:clear
docker compose down            # stop; volume is kept
docker compose down -v         # stop AND delete the database volume
```

Backup the database:
```sh
docker compose exec -T cloudpanel cat /data/db.sq3 > clp-db-backup.sq3
# or: docker run --rm -v clp_data:/data -v "$PWD":/backup alpine cp /data/db.sq3 /backup/clp-db-backup.sq3
```

## CasaOS / ZimaOS install
`casaos-compose.yml` includes the `x-casaos` metadata (icon, category, architectures, port map, volume/env descriptions). In CasaOS choose **Apps → + → Install Custom App** and import this file (or set `image:` to your registry's built image). It uses the same `clp-data` volume and maps `3080` (UI), `80` and `443` (sites).

## Building images via CI
- `.github/workflows/docker-build.yml`: builds `linux/amd64,linux/arm64` on push/PR and pushes to `ghcr.io/<owner>/<repo>` (uses `GITHUB_TOKEN`, no extra secrets needed). Set repo variable `DOCKER_PLATFORMS` to limit architectures.
- `.gitea/workflows/docker-build.yml`: builds on push/tag and pushes to the Gitea container registry. Set repository variables `REGISTRY` (default `192.168.0.5:3000`) and `IMAGE_NAME` (default `admin/clp`), plus secrets `REGISTRY_USERNAME` and `REGISTRY_PASSWORD` (a Gitea token with package write permission). Without the secrets the workflow still builds locally without pushing.

Push a `v*` tag (e.g. `v2.5.4`) to produce versioned image tags; every push also updates `latest`.

## Notes
- Site creation, nginx vhost generation, system users and Let's Encrypt work inside the container (nginx 1.30 from CloudPanel's repo + shims for `sudo`/`systemctl`), provided host ports 80/443 are published to the container and not occupied by a native CloudPanel install. Security → Firewall (UFW) is native-host only and has no effect in Docker — open/publish ports at the Docker/CasaOS level instead.
- If you rebuild after changing `files/`, run `docker compose up -d --build`; the DB volume is preserved.
- To run the UI on a different host port: `CLP_HTTP_PORT=3081 docker compose up -d`.
- CLI commands need `SUDO_USER=root` to load the full command set: `docker compose exec -e SUDO_USER=root cloudpanel /var/www/html/bin/clpctl user:reset:password --userName=admin --password='NewPass!'`.
