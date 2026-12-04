# backrest-autodiscovery

[Backrest](https://github.com/garethgeorge/backrest) image that creates its backup plans from **Docker labels**, the way Traefik creates its routes: add a `backup.path` label to a container and it gets backed up.

```yaml
services:
  db:
    image: postgres:17-alpine
    labels:
      backup.command: pg_dumpall -U postgres -f /tmp/db.sql
      backup.path: /tmp/db.sql
```

Under the hood it is the regular Backrest image (web UI, restic, scheduling, retention, notifications) plus two scripts:

- `sync-plans.sh` runs in the background and keeps **one Backrest plan per labelled container** (plan id = container name) through the Backrest API: plans are created, updated, and deleted when their container disappears or loses its `backup.path` label. Plans you create in the UI are left untouched.
- `backup-paths.sh` is the plans' hook: before each snapshot it runs the container's dump command, stops it if asked, and lists the files to back up; afterwards it restarts the container.

## Quick start

```yaml
services:
  backrest:
    image: ghcr.io/pomarec/backrest-autodiscovery:0.1
    container_name: backrest
    hostname: myhost # restic snapshots are tagged with the hostname
    restart: unless-stopped
    ports:
      - "9898:9898"
    environment:
      TZ: Europe/Paris
      BACKUP_REPO: my-repo # id of the Backrest repo of the plans
      BACKUP_API_USER: admin # Backrest UI credentials
      BACKUP_API_PASSWORD: ${BACKUP_API_PASSWORD}
    volumes:
      - /var/run/docker.sock:/var/run/docker.sock
      - /var/lib/docker/volumes:/host/var/lib/docker/volumes:ro
      - backrest-data:/data
      - backrest-config:/config
      - backrest-cache:/cache

volumes:
  backrest-data:
  backrest-config:
  backrest-cache:
```

1. Start it, open the UI, create the user (`BACKUP_API_USER` / `BACKUP_API_PASSWORD`) and the repo (`BACKUP_REPO`).
2. Add labels to your containers and recreate them (`docker compose up -d`): their plans appear within `BACKUP_SYNC_INTERVAL` (5 minutes).

The Docker socket is needed to read the labels, run the commands and stop containers. The host's volumes directory is mounted read-only to read the volumes' content directly. If Docker's root directory is not `/var/lib/docker`, mount `<root>/volumes` on `/host<root>/volumes`.

## Container labels

| Label | | |
|---|---|---|
| `backup.path` | required | One or more (space separated) absolute paths inside the container. |
| `backup.command` | optional | Run with `docker exec <container> sh -c` before the snapshot, typically to dump a database into `backup.path`. Skipped if the container is stopped; a failure fails the backup. |
| `backup.exclude` | optional | restic exclude patterns. Absolute ones are paths inside the container; others (e.g. `cache`) are passed as is. |
| `backup.stop` | optional | `"true"`: the container is stopped during the snapshot (e.g. databases that can't be copied while running). |
| `backup.schedule` | optional | Cron expression, default `BACKUP_SCHEDULE`. |
| `backup.repo` | optional | Backrest repo id, default `BACKUP_REPO`. |
| `backup.keep.hourly` `.daily` `.weekly` `.monthly` `.yearly` | optional | Retention, default `BACKUP_KEEP_*`. |

Labels are only read from the container's configuration: recreate the container after changing them.

## Settings

Environment variables of the Backrest container:

| Variable | Default | |
|---|---|---|
| `BACKUP_REPO` | | Backrest repo id of the plans. |
| `BACKUP_API_USER` / `BACKUP_API_PASSWORD` | | Backrest UI credentials, not needed if authentication is disabled. |
| `BACKUP_SCHEDULE` | `0 4 * * *` | Default cron expression. |
| `BACKUP_KEEP_HOURLY` `_DAILY` `_WEEKLY` `_MONTHLY` `_YEARLY` | `0` `7` `4` `6` `0` | Default retention (time buckets). All zero: keep everything. |
| `BACKUP_SYNC_INTERVAL` | `300` | Seconds between two syncs of the plans. |
| `BACKUP_LABEL_PREFIX` | `backup` | Prefix of the labels, e.g. `backrest` for `backrest.path`. |

Plus Backrest's own settings (`BACKREST_PORT`, ...). The image sets `BACKREST_DATA=/data`, `BACKREST_CONFIG=/config/config.json` and `XDG_CACHE_HOME=/cache`.

## What ends up in the snapshots

- Paths in a volume or bind mount are read from the host: they appear as `/host/var/lib/docker/volumes/<volume>/_data/...`. Bind mounts are only readable if their host directory is mounted in the Backrest container the same way (`/srv/app:/host/srv/app:ro`).
- Other paths (the container's writable layer) are copied with `docker cp` to `/cache/autodiscovery/staging/<container>/<path>`.
- Every snapshot also holds `/data/autodiscovery/manifests/<container>`, which maps each path inside the container to its path in the snapshot: handy at restore time.

Restoring is plain Backrest/restic: restore the snapshot (UI or `restic restore`), then copy the files back into the volumes. Only the restic repo and its password are needed, not this container's data.

## Good to know

- Plans are managed by the sync: edits made in the UI to a managed plan are overwritten. A plan created in the UI with the same id as a container takes precedence, the container is skipped.
- A container whose labels are invalid keeps its current plan unchanged, the error is logged (`docker logs`).
- Snapshots of deleted plans stay in the repo.
- Don't set `backup.stop` on the Backrest container itself.
- The Docker socket gives root access to the host: keep the Backrest UI behind authentication.

## Development

```sh
docker build -t backrest-autodiscovery:test .
IMAGE=backrest-autodiscovery:test test/e2e.sh  # needs a local Docker daemon
```

Pushes to `main` publish `ghcr.io/pomarec/backrest-autodiscovery:edge`; tags `vX.Y.Z` publish `X.Y.Z`, `X.Y`, `latest` and create the GitHub release. The Backrest version is set by `BACKREST_VERSION` in the `Dockerfile`.

## License

GPL-3.0, like Backrest. Not affiliated with the Backrest project.
