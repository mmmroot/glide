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
# The README states how many protocol methods there are; it must be the number in the code.
[[ $(sed -n '/^enum Method/,/^}/p' mac/Session.swift | grep -c '^    case ') == 23 ]] && grep -q 'only the twenty-three methods in `Method`' mac/README.md \
    || { echo 'The method count in mac/README.md and scripts/precheck.sh must match `Method` in mac/Session.swift' >&2; exit 1; }
[[ $(uname -sm) == 'Darwin arm64' ]] || { echo 'Requires Apple silicon macOS' >&2; exit 1; }
python3 -B examples/twetris/test_play.py
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
options=(-swift-version 5 -target arm64-apple-macosx14.0 -warnings-as-errors)
swiftc "${options[@]}" mac/Policy.swift mac/Session.swift mac/Serve.swift mac/GlideChrome.swift -o "$tmp/glide-chrome"
swiftc "${options[@]}" mac/Policy.swift mac/Session.swift mac/Serve.swift mac/Phone.swift mac/GlideIOS.swift -o "$tmp/glide-ios"
swiftc "${options[@]}" mac/Policy.swift mac/Session.swift mac/Serve.swift mac/tests/PolicyTests.swift mac/tests/SessionTests.swift mac/tests/ServeTests.swift -o "$tmp/tests"
"$tmp/tests"
swiftc "${options[@]}" mac/Policy.swift mac/Session.swift mac/Serve.swift mac/Phone.swift mac/tests/PhoneTests.swift -o "$tmp/phone-tests"
"$tmp/phone-tests"
