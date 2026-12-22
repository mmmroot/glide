#!/bin/bash
# Serves the offline fixture on loopback only: http://127.0.0.1:<port>/fixture/
set -euo pipefail
cd "$(dirname "$0")/site"
exec python3 -m http.server "${1:-47613}" --bind 127.0.0.1
