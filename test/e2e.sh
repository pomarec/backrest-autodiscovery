#!/usr/bin/env bash
# End-to-end test of the image $IMAGE against the current Docker daemon:
# a labelled container gets a plan, its backup holds the expected files, and
# the plan is deleted with the container. Everything created is removed on exit.
#
#   IMAGE=backrest-autodiscovery:test test/e2e.sh
set -euo pipefail

IMAGE=${IMAGE:-backrest-autodiscovery:test}
ID=bad-e2e-$$
BACKREST=$ID-backrest
TARGET=$ID-target
PASSWORD=e2e-password

cleanup() {
  docker rm -f "$BACKREST" "$TARGET" >/dev/null 2>&1 || true
  docker volume rm -f "$ID-config" "$ID-repo" "$ID-data" >/dev/null 2>&1 || true
}
trap cleanup EXIT

fail() {
  echo "FAIL: $*" >&2
  echo "--- backrest logs:" >&2
  docker logs --tail 60 "$BACKREST" >&2 2>&1 || true
  exit 1
}

api() {
  docker exec "$BACKREST" curl -sS --fail-with-body -H 'Content-Type: application/json' \
    -d "$2" "http://127.0.0.1:9898/v1.Backrest/$1"
}

restic_ls() {
  docker exec -e RESTIC_REPOSITORY=/repos/e2e -e RESTIC_PASSWORD=$PASSWORD "$BACKREST" restic ls --no-lock latest
}

# Retries command "$@" every second, $TIMEOUT times.
retry() {
  local i
  for ((i = 0; i < ${TIMEOUT:-60}; i++)); do
    "$@" >/dev/null 2>&1 && return 0
    sleep 1
  done
  return 1
}

plan() {
  api GetConfig '{}' | jq -e --arg id "$TARGET" '.plans[]? | select(.id == $id)'
}

no_plan() {
  api GetConfig '{}' | jq -e --arg id "$TARGET" 'all(.plans[]?; .id != $id)'
}

running() {
  [ "$(docker inspect --format '{{.State.Running}}' "$TARGET")" = true ]
}

echo "== seeding the Backrest config (auth disabled, local repo)"
docker run -i --rm -v "$ID-config:/config" --entrypoint sh "$IMAGE" -c 'cat > /config/config.json' <<EOF
{
  "modno": 1,
  "version": 6,
  "instance": "e2e",
  "repos": [{"id": "e2e", "uri": "/repos/e2e", "env": ["RESTIC_PASSWORD=$PASSWORD"], "autoInitialize": true}],
  "auth": {"disabled": true}
}
EOF

echo "== starting the labelled container"
docker run -d --init --name "$TARGET" -v "$ID-data:/data" \
  --label backup.path="/data /root/note.txt" \
  --label backup.command="echo dumped > /data/dump.txt" \
  --label backup.exclude="/data/skip" \
  --label backup.stop=true \
  --label backup.schedule="30 2 * * *" \
  --label backup.keep.daily=3 \
  alpine:3.20 sh -c 'echo note > /root/note.txt; mkdir -p /data/skip; echo x > /data/skip/x; echo keep > /data/keep.txt; exec sleep infinity' >/dev/null

echo "== starting Backrest"
volumes=$(docker info --format '{{.DockerRootDir}}')/volumes
docker run -d --name "$BACKREST" \
  -v /var/run/docker.sock:/var/run/docker.sock \
  -v "$volumes:/host$volumes:ro" \
  -v "$ID-config:/config" \
  -v "$ID-repo:/repos" \
  -e BACKUP_REPO=e2e \
  -e BACKUP_SYNC_INTERVAL=2 \
  -e BACKUP_KEEP_WEEKLY=0 \
  "$IMAGE" >/dev/null

echo "== waiting for the plan"
retry plan || fail "no plan created for $TARGET"
plan | jq -e '
  .repo == "e2e"
  and .schedule.cron == "30 2 * * *"
  and .retention.policyTimeBucketed == {daily: 3, monthly: 6}
' >/dev/null || fail "unexpected plan: $(plan)"

echo "== checking that an unchanged plan is not rewritten"
modno=$(api GetConfig '{}' | jq .modno)
sleep 5
[ "$(api GetConfig '{}' | jq .modno)" = "$modno" ] || fail "config rewritten without changes"

echo "== backing up"
started=$(docker inspect --format '{{.State.StartedAt}}' "$TARGET")
api Backup "{\"value\": \"$TARGET\"}" >/dev/null || fail "backup failed"
TIMEOUT=120 retry restic_ls || fail "no snapshot"
files=$(restic_ls)

expect() {
  grep -qE "$1" <<<"$files" || fail "$2 not in the snapshot: $files"
}
expect "/_data/keep\.txt$" "volume file"
expect "/_data/dump\.txt$" "backup.command output"
expect "/autodiscovery/staging/$TARGET/root/note\.txt$" "writable layer file"
expect "/autodiscovery/manifests/$TARGET$" "manifest"
if grep -q "/_data/skip" <<<"$files"; then
  fail "excluded directory in the snapshot"
fi

echo "== checking that the container was stopped and restarted"
TIMEOUT=30 retry running || fail "container not restarted"
[ "$(docker inspect --format '{{.State.StartedAt}}' "$TARGET")" != "$started" ] || fail "container not stopped"

echo "== removing the container"
docker rm -f "$TARGET" >/dev/null
retry no_plan || fail "plan not deleted"

echo "OK"
