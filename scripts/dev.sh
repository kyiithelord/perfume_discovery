#!/usr/bin/env bash
# Start the backend API for local development (imports the demo catalog
# on first run). Then run the app with:
#   flutter run -d chrome --web-port=8080 --dart-define=SCENTLY_API_URL=http://127.0.0.1:8787
set -euo pipefail
cd "$(dirname "$0")/.."

if [ ! -f backend/scently.sqlite3 ]; then
  python3 backend/server.py import backend/demo_catalog.json
fi
echo "Tip: create a shop key with: python3 backend/server.py shop-key \"Demo Sample Shop\""
exec python3 backend/server.py serve "$@"
