#!/usr/bin/env bash
# Run every automated test: backend API + Flutter analyze/tests.
set -euo pipefail
cd "$(dirname "$0")/.."

python3 -m unittest discover -s backend/tests -t backend -v
flutter analyze
flutter test
