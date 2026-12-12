#!/bin/sh
set -e
DB="${SCENTLY_DB:-/data/scently.sqlite3}"
mkdir -p "$(dirname "$DB")"
if [ "${SCENTLY_ENV:-development}" != production ] && [ ! -f "$DB" ]; then
  python3 server.py --db "$DB" import demo_catalog.json
fi
exec python3 server.py --db "$DB" serve \
  --host 0.0.0.0 --port 8787 \
  --origin "${SCENTLY_ORIGIN:-http://localhost:8080}"
