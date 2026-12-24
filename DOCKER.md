# Running the CloudPanel app in Docker

Containerizes the cloned Symfony app (`files/`) with nginx + PHP 8.1-FPM and a persistent SQLite database volume. No host-level CloudPanel services, MySQL, or system users are required to view/log in to the panel.

## Requirements
- Docker Engine + Docker Compose plugin (or `docker compose` v2)

## Build and start
```sh
cd /home/c4-yt/htdocs/yt.c4.lt/clp
docker compose up -d --build
```
Open `http://localhost:8080/` (redirects to `/login`). Use an existing user from the cloned DB (`data/db.sq3`), or create one inside the container:
```sh
docker compose exec cloudpanel php bin/console user:add \
  --userName='admin' --email='admin@example.com' --firstName='Admin' --lastName='User' \
  --password='YourPassword!' --role='admin' --timezone='UTC' --status='1'
```

## Configuration
Environment variables (set in `docker-compose.yml` or passed before `docker compose up`):
| Variable | Default | Purpose |
|---|---|---|
| `CLP_HTTP_PORT` | `8080` | Host port mapped to container port 80 |
| `APP_ENV` | `prod` | Symfony environment |
| `APP_DEBUG` | `false` | Symfony debug |
| `APP_SECRET` | value from `.env` | Change for a real deployment |
| `DATABASE_URL` | `sqlite:////data/db.sq3` | SQLite path inside container |

The entrypoint writes `/var/www/html/.env.local` on every start from these variables, so host paths from the original `.env` are never used.

On first boot, `/data/db.sq3` is seeded from the image (`/opt/clp-seed/db.sq3`, copied from `data/db.sq3`). Data persists in the `clp-data` Docker volume across restarts/rebuilds.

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
`casaos-compose.yml` includes the `x-casaos` metadata (icon, category, architectures, port map, volume/env descriptions). In CasaOS choose **Apps → + → Install Custom App** and import this file (or set `image:` to your registry's built image). It uses the same `clp-data` volume and exposes port `8080`.

## Building images via CI
- `.github/workflows/docker-build.yml`: builds `linux/amd64,linux/arm64` on push/PR and pushes to `ghcr.io/<owner>/<repo>` (uses `GITHUB_TOKEN`, no extra secrets needed). Set repo variable `DOCKER_PLATFORMS` to limit architectures.
- `.gitea/workflows/docker-build.yml`: builds on push/tag and pushes to the Gitea container registry. Set repository variables `REGISTRY` (default `192.168.0.5:3000`) and `IMAGE_NAME` (default `admin/clp`), plus secrets `REGISTRY_USERNAME` and `REGISTRY_PASSWORD` (a Gitea token with package write permission). Without the secrets the workflow still builds locally without pushing.

Push a `v*` tag (e.g. `v2.5.4`) to produce versioned image tags; every push also updates `latest`.

## Notes
- This runs the web application/UI only; CloudPanel's host-management features (nginx vhost generation, system users, MySQL management, firewall, Let's Encrypt, etc.) call system binaries and are meant for the native install (`install.sh`).
- If you rebuild after changing `files/`, run `docker compose up -d --build`; the DB volume is preserved.
- To run on a different host port: `CLP_HTTP_PORT=8081 docker compose up -d`.
