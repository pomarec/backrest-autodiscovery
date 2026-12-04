#!/bin/sh
# Keeps the per-container plans in sync in the background, then starts Backrest.
/usr/local/bin/sync-plans.sh loop &
exec /docker-entrypoint "$@"
