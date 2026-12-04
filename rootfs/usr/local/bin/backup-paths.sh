#!/bin/bash
# Backrest hooks of the per-container plans created by sync-plans.sh.
#
#   backup-paths.sh collect <container>  (CONDITION_SNAPSHOT_START)
#   backup-paths.sh cleanup <container>  (CONDITION_SNAPSHOT_END)
#
# collect:
#  1. runs the <prefix>.command label in the container (`sh -c`, so the image
#     needs a shell), typically to dump a database into <prefix>.path,
#  2. stops the container if its <prefix>.stop label is "true",
#  3. writes the paths to back up (restic --files-from) to $FILES_FROM_DIR/<container>.
#     The <prefix>.path label holds one or more (space separated) absolute
#     paths inside the container:
#      - paths living in a volume or bind mount are read directly from the host
#        filesystem, mounted read-only on $HOST_ROOT,
#      - other paths (container writable layer) are copied with `docker cp` to
#        $STAGING_DIR/<container>.
#  4. writes the restic exclude patterns (--exclude-file) of the <prefix>.exclude
#     label to $EXCLUDES_DIR/<container>. Absolute patterns are paths inside the
#     container, translated like <prefix>.path; others (e.g. a directory name)
#     are passed as is.
# cleanup restarts the container if collect stopped it and removes the copies.
set -uo pipefail

# shellcheck source=rootfs/usr/local/lib/backrest-autodiscovery.sh
. /usr/local/lib/backrest-autodiscovery.sh

# Prints the host path of $2 inside container $1, if it lives in a mount.
# The mount with the longest matching destination wins.
host_path() {
  local container=$1 path=$2 best_dst="" best_src="" dst src
  while IFS=$'\t' read -r dst src; do
    [ -n "$dst" ] || continue
    if [ "$path" = "$dst" ] || [[ "$path" == "${dst%/}/"* ]]; then
      if [ ${#dst} -gt ${#best_dst} ]; then
        best_dst=$dst
        best_src=$src
      fi
    fi
  done < <(docker inspect --format '{{range .Mounts}}{{.Destination}}{{"\t"}}{{.Source}}{{"\n"}}{{end}}' "$container")

  [ -n "$best_dst" ] || return 1
  echo "${best_src%/}${path#"${best_dst%/}"}"
}

# Prints where path $2 of container $1 is read from during the snapshot:
# on the host if it lives in a mount, in the staging directory otherwise.
snapshot_path() {
  local src
  if src=$(host_path "$1" "$2"); then
    echo "$HOST_ROOT$src"
  else
    echo "$STAGING_DIR/$1$2"
  fi
}

# Restarts container $1 if collect stopped it.
restart() {
  [ -f "$STOPPED_DIR/$1" ] || return 0
  docker start "$1" && rm -f "$STOPPED_DIR/$1"
}

collect() {
  local name=$1 status=0 backup_path backup_command running path src pattern
  local files_from=$FILES_FROM_DIR/$name manifest=$MANIFEST_DIR/$name excludes=$EXCLUDES_DIR/$name
  local -a paths patterns
  mkdir -p "$FILES_FROM_DIR" "$MANIFEST_DIR" "$EXCLUDES_DIR" "$STOPPED_DIR"
  rm -rf "${STAGING_DIR:?}/$name"
  : > "$files_from"
  : > "$manifest"
  : > "$excludes"

  if ! backup_path=$(container_label "$name" path) || [ -z "$backup_path" ]; then
    echo "$name: no such container or $LABEL_PREFIX.path label not set" >&2
    return 1
  fi
  running=$(docker inspect --format '{{.State.Running}}' "$name")

  backup_command=$(container_label "$name" command)
  if [ -n "$backup_command" ]; then
    if [ "$running" != true ]; then
      echo "$name: not running, $LABEL_PREFIX.command skipped"
    elif docker exec "$name" sh -c "$backup_command"; then
      echo "$name: $LABEL_PREFIX.command succeeded"
    else
      echo "$name: $LABEL_PREFIX.command failed" >&2
      return 1
    fi
  fi

  if [ "$(container_label "$name" stop)" = true ] && [ "$running" = true ]; then
    docker stop "$name" || return 1
    touch "$STOPPED_DIR/$name"
  fi

  # read -a rather than an unquoted expansion: no glob expansion of the patterns
  read -ra paths <<<"$backup_path"
  for path in "${paths[@]}"; do
    if [[ "$path" != /* ]]; then
      echo "$name: $LABEL_PREFIX.path '$path' is not absolute" >&2
      status=1
      continue
    fi

    src=$(snapshot_path "$name" "$path")
    if [[ "$src" == "$HOST_ROOT"/* ]]; then
      if [ ! -e "$src" ]; then
        echo "$name: $path not found on host ($src)" >&2
        status=1
        continue
      fi
    else
      mkdir -p "$(dirname "$src")"
      if ! docker cp "$name:$path" "$src"; then
        echo "$name: docker cp of $path failed" >&2
        status=1
        continue
      fi
    fi

    echo "$src" >> "$files_from"
    printf '%s\t%s\n' "$path" "$src" >> "$manifest"
    echo "$name: $path -> $src"
  done

  read -ra patterns <<<"$(container_label "$name" exclude)"
  for pattern in "${patterns[@]}"; do
    [[ "$pattern" == /* ]] && pattern=$(snapshot_path "$name" "$pattern")
    echo "$pattern" >> "$excludes"
    echo "$name: exclude $pattern"
  done

  # The manifest (path inside the container, path in the snapshot) is useful
  # at restore time.
  echo "$manifest" >> "$files_from"

  [ $status -eq 0 ] || restart "$name"
  return $status
}

cleanup() {
  rm -rf "${STAGING_DIR:?}/$1"
  restart "$1"
}

case "${1:-}:${2:-}" in
  collect:?*) collect "$2" ;;
  cleanup:?*) cleanup "$2" ;;
  *) echo "usage: $0 collect|cleanup <container>" >&2; exit 2 ;;
esac
