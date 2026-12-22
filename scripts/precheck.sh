#!/bin/bash
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
bash -n scripts/precheck.sh
git diff --check HEAD
if base=$(git merge-base origin/main HEAD 2>/dev/null); then
    git diff --check "$base" HEAD
else
    git show --check --format= HEAD
fi
[[ $(uname -sm) == 'Darwin arm64' ]] || { echo 'Requires Apple silicon macOS' >&2; exit 1; }
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
options=(-swift-version 5 -target arm64-apple-macosx14.0 -warnings-as-errors)
swiftc "${options[@]}" mac/Policy.swift mac/Session.swift mac/Serve.swift mac/GlideChrome.swift -o "$tmp/glide-chrome"
swiftc "${options[@]}" mac/Policy.swift mac/Session.swift mac/Serve.swift mac/tests/PolicyTests.swift mac/tests/SessionTests.swift mac/tests/ServeTests.swift -o "$tmp/tests"
"$tmp/tests"
