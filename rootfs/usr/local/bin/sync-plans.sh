#!/bin/bash
# Keeps one Backrest plan per container having a <prefix>.path label (plan id =
# container name), through the Backrest API: plans are created, updated, and
# deleted when their container disappears or loses its <prefix>.path label.
# Managed plans are recognized by their backup-paths.sh hook, other plans are
# left untouched. Snapshots of deleted plans stay in the repo.
#
#   sync-plans.sh        sync once
#   sync-plans.sh loop   wait for the API, then sync every $BACKUP_SYNC_INTERVAL seconds
#
# Settings (environment of the Backrest container):
#   BACKUP_REPO                 id of the Backrest repo of the plans
#   BACKUP_SCHEDULE             default cron expression (default "0 4 * * *")
#   BACKUP_KEEP_<UNIT>          default retention, UNIT in HOURLY DAILY WEEKLY
#                               MONTHLY YEARLY (defaults 0 7 4 6 0)
#   BACKUP_API_USER / _PASSWORD Backrest UI credentials (unless auth is disabled)
#   BACKUP_SYNC_INTERVAL        seconds between syncs (default 300)
#   BACKUP_LABEL_PREFIX         label prefix (default "backup")
# Per-container labels <prefix>.repo, <prefix>.schedule and
# <prefix>.keep.<unit> (lower case) override the defaults.
set -euo pipefail

# shellcheck source=rootfs/usr/local/lib/backrest-autodiscovery.sh
. /usr/local/lib/backrest-autodiscovery.sh

port=${BACKREST_PORT:-9898}
API=http://127.0.0.1:${port##*:}/v1.Backrest

api() {
  local -a auth=()
  [ -z "${BACKUP_API_USER:-}" ] || auth=(-u "$BACKUP_API_USER:${BACKUP_API_PASSWORD:-}")
  curl -sS --fail-with-body "${auth[@]}" -H 'Content-Type: application/json' -d "$2" "$API/$1"
}

# Prints the JSON array of the plans wanted for the labelled containers. A
# misconfigured container gives {id, error} instead of a plan.
desired_plans() {
  local -a names
  mapfile -t names < <(docker ps -a --filter "label=$LABEL_PREFIX.path" --format '{{.Names}}')
  if [ ${#names[@]} -eq 0 ]; then
    echo '[]'
    return
  fi

  # A container may disappear between `docker ps` and `docker inspect`: the
  # others are still printed.
  { docker inspect "${names[@]}" 2>/dev/null || true; } | jq -s \
    --arg p "$LABEL_PREFIX." \
    --arg repo "${BACKUP_REPO:-}" \
    --arg cron "${BACKUP_SCHEDULE:-0 4 * * *}" \
    --arg hook "$HOOK" \
    --arg files_from "$FILES_FROM_DIR" \
    --arg excludes "$EXCLUDES_DIR" '
    {hourly: "0", daily: "7", weekly: "4", monthly: "6", yearly: "0"} as $defaults
    | add // []
    | map(
        (.Name | ltrimstr("/")) as $id
        | (.Config.Labels // {}) as $l
        | select(($l[$p + "path"] // "") != "")
        | ($defaults | with_entries(
            .value = ($l[$p + "keep." + .key] // $ENV["BACKUP_KEEP_" + (.key | ascii_upcase)] // .value)
          )) as $keep
        | ($l[$p + "repo"] // $repo) as $plan_repo
        | if $plan_repo == "" then
            {id: $id, error: "no repo, set BACKUP_REPO or the \($p)repo label"}
          elif ($keep | all(.[]; test("^[0-9]+$")) | not) then
            {id: $id, error: "invalid retention \($keep | tojson)"}
          else
            ($keep | map_values(tonumber) | with_entries(select(.value > 0))) as $counts
            | {
                id: $id,
                repo: $plan_repo,
                backup_flags: ["--files-from \($files_from)/\($id)", "--exclude-file \($excludes)/\($id)"],
                schedule: {cron: ($l[$p + "schedule"] // $cron), clock: "CLOCK_LOCAL"},
                retention: (if $counts == {} then {policyKeepAll: true} else {policyTimeBucketed: $counts} end),
                hooks: [
                  {
                    conditions: ["CONDITION_SNAPSHOT_START"],
                    onError: "ON_ERROR_FATAL",
                    actionCommand: {command: "\($hook) collect \($id)"}
                  },
                  {
                    conditions: ["CONDITION_SNAPSHOT_END"],
                    onError: "ON_ERROR_FATAL",
                    actionCommand: {command: "\($hook) cleanup \($id)"}
                  }
                ]
              }
          end
      )
    | sort_by(.id)'
}

sync_plans() {
  local config desired new
  config=$(api GetConfig '{}')
  desired=$(desired_plans)

  # Plans kept: manual ones, and managed ones whose container is misconfigured
  # (left unchanged until it is fixed).
  new=$(jq --argjson desired "$desired" --arg hook "$HOOK " '
    def managed: any(.hooks[]?; (.actionCommand.command // "") | startswith($hook));
    ($desired | map(select(.error | not))) as $ok
    | ($desired | map(select(.error) | .id)) as $failed
    | [.plans[]? | select(managed | not)] as $manual
    | ($manual | map(.id)) as $manual_ids
    | [.plans[]? | select(managed and (.id | IN($failed[])))] as $kept
    | .plans = ($manual + $kept + [$ok[] | select(.id | IN($manual_ids[]) | not)] | sort_by(.id))
  ' <<<"$config")

  jq -rn --argjson old "$config" --argjson new "$new" --argjson desired "$desired" '
    ($old.plans // [] | map({(.id): .}) | add // {}) as $o
    | ($new.plans | map({(.id): .}) | add // {}) as $n
    | ($n | keys[] | select($o[.] == null) | "sync-plans: + \(.)"),
      ($n | keys[] | select($o[.] != null and $o[.] != $n[.]) | "sync-plans: ~ \(.)"),
      ($o | keys[] | select($n[.] == null) | "sync-plans: - \(.)"),
      ($desired[] | select(.error) | "sync-plans: \(.id): \(.error), plan left unchanged"),
      ($desired[] | select((.error | not) and $n[.id] != .) | "sync-plans: \(.id) is a manual plan, container skipped")
  '

  if ! jq -en --argjson old "$config" --argjson new "$new" '($old.plans // [] | sort_by(.id)) == $new.plans' >/dev/null; then
    api SetConfig "$new" >/dev/null
  fi
}

wait_api() {
  local out tries=0
  until out=$(api GetConfig '{}' 2>&1); do
    tries=$((tries + 1))
    # Reported once, after a minute: Backrest may just be starting.
    if [ $tries -eq 12 ]; then
      echo "sync-plans: Backrest API not reachable yet (check BACKUP_API_USER / BACKUP_API_PASSWORD): $out" >&2
    fi
    sleep 5
  done
}

case "${1:-}" in
  "") sync_plans ;;
  loop)
    wait_api
    while true; do
      sync_plans || echo "sync-plans: sync failed" >&2
      sleep "${BACKUP_SYNC_INTERVAL:-300}"
    done
    ;;
  *) echo "usage: $0 [loop]" >&2; exit 2 ;;
esac
