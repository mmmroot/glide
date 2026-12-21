#!/bin/bash
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
git diff --check HEAD
flags=(-swift-version 5 -target arm64-apple-macosx14.0 -module-cache-path "$tmp/cache")
swiftc "${flags[@]}" guest/Policy.swift guest/Observe.swift -o "$tmp/observe"
swiftc "${flags[@]}" guest/Policy.swift guest/tests/PolicyTests.swift -o "$tmp/check"
"$tmp/check"
cd guest
python3 -B -m unittest discover -s tests -v
