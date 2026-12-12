#!/bin/sh
# Run daily on the database host. Keep this directory on protected storage.
set -eu
umask 077
: "${SCENTLY_DB:?Set SCENTLY_DB to the active SQLite file}"
: "${SCENTLY_BACKUP_DIR:?Set SCENTLY_BACKUP_DIR to the protected backup directory}"
backend_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
mkdir -p "$SCENTLY_BACKUP_DIR"
snapshot="$SCENTLY_BACKUP_DIR/scently-$(date -u +%Y%m%dT%H%M%SZ).sqlite3"
trial_dir=$(mktemp -d)
trap 'rm -r -- "$trial_dir"' EXIT
python3 "$backend_dir/server.py" backup "$snapshot"
python3 "$backend_dir/server.py" restore-check "$snapshot" "$trial_dir/restore.sqlite3"
