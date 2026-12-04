# backrest-autodiscovery

Back up your Docker containers by adding labels to them.

<p align="center">
  <img src="docs/overview.svg" alt="backrest-autodiscovery backs up the labelled containers of the Docker host to an S3 bucket">
</p>

backrest-autodiscovery is a [Backrest](https://github.com/garethgeorge/backrest) image that watches your containers and creates a backup plan for each container having a `backup.path` label. Labels also tell what to back up, how to get a consistent copy (dump a database, stop the container during the snapshot), when and for how long to keep it. Backups stay regular restic snapshots, managed and restored from the Backrest web UI.

## Installation

Add the Backrest container to your Docker host:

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

Then open the web UI on port 9898 and create:

1. the user `BACKUP_API_USER` / `BACKUP_API_PASSWORD`,
2. the repo `BACKUP_REPO`, where the snapshots are stored (S3, SFTP, local disk... anything restic supports).

## Usage

Add `backup.*` labels to the containers to back up, then recreate them (`docker compose up -d`):

```yaml
services:
  db:
    image: postgres:17-alpine
    labels:
      backup.command: pg_dumpall -U postgres -f /tmp/db.sql
      backup.path: /tmp/db.sql
```

Within 5 minutes, the container has its plan in the web UI, named after the container. From there, backups run on schedule and you can run one, browse snapshots and restore files as with any Backrest plan.

When a container is removed or loses its `backup.path` label, its plan is deleted. Its snapshots stay in the repo.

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

The volumes of the installation:

- `/var/run/docker.sock`: to read the labels, run the commands and stop containers.
- The host's Docker volumes directory, read-only: volumes are backed up directly from it. If Docker's root directory is not `/var/lib/docker`, mount `<root>/volumes` on `/host<root>/volumes`.
- `/data`, `/config`, `/cache`: Backrest's data, configuration and cache.

## How it works

The image is the regular Backrest image plus two scripts:

- `sync-plans.sh` runs in the background and, every `BACKUP_SYNC_INTERVAL`, keeps one Backrest plan per labelled container (plan id = container name) through the Backrest API: plans are created, updated and deleted to match the labels.
- `backup-paths.sh` is the hook of these plans: before each snapshot it runs `backup.command`, stops the container if `backup.stop` is set, and lists the files to back up; afterwards it restarts the container.

What ends up in the snapshots:

- Paths in a volume or bind mount are read from the host: they appear as `/host/var/lib/docker/volumes/<volume>/_data/...`. Bind mounts are only readable if their host directory is mounted in the Backrest container the same way (`/srv/app:/host/srv/app:ro`).
- Other paths (the container's writable layer) are copied with `docker cp` to `/cache/autodiscovery/staging/<container>/<path>`.
- Every snapshot also holds `/data/autodiscovery/manifests/<container>`, which maps each path inside the container to its path in the snapshot: handy at restore time.

Restoring only needs the restic repo and its password, not the Backrest container's data: restore the snapshot (web UI or `restic restore`), then copy the files back into the volumes.

## Good to know

- Plans created from labels are managed by the sync: edits made to them in the web UI are overwritten. Plans you create in the UI are left untouched; if one has the same id as a container, it takes precedence and the container is skipped.
- A container whose labels are invalid keeps its current plan unchanged, the error is logged (`docker logs`).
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
