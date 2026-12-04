# Settings and helpers shared by sync-plans.sh and backup-paths.sh (sourced).
# shellcheck shell=bash disable=SC2034  # variables used by the sourcing scripts

# Containers are configured with labels "<prefix>.path", "<prefix>.command", ...
LABEL_PREFIX=${BACKUP_LABEL_PREFIX:-backup}

# Hook command of the managed plans. Plans are recognized as managed by it:
# don't rename this script.
HOOK=/usr/local/bin/backup-paths.sh

# Where the host's Docker volumes directory is mounted (read-only):
# <docker root>/volumes must be mounted on $HOST_ROOT<docker root>/volumes.
HOST_ROOT=/host

STATE_DIR=${BACKREST_DATA:-/data}/autodiscovery
FILES_FROM_DIR=$STATE_DIR/files-from
EXCLUDES_DIR=$STATE_DIR/excludes
MANIFEST_DIR=$STATE_DIR/manifests
STOPPED_DIR=$STATE_DIR/stopped
STAGING_DIR=${XDG_CACHE_HOME:-/cache}/autodiscovery/staging

# Prints label <prefix>.$2 of container $1 (empty if not set).
container_label() {
  docker inspect --format "{{index .Config.Labels \"$LABEL_PREFIX.$2\"}}" "$1"
}
