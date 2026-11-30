#!/bin/sh
# Local gate before rebasing or packaging: host tests + both iOS builds.
#
# Usage: scripts/verify.sh            # tests + LaunchAppExtension + LiveContainer
#        SKIP_BUILD=1 scripts/verify.sh   # tests only

set -eu

cd "$(git rev-parse --show-toplevel)"

echo "== host tests =="
bash Tests/run-tests.sh

if [ "${SKIP_BUILD:-0}" = "1" ]; then
    echo "skip builds (SKIP_BUILD=1)"
    exit 0
fi

build() {
    scheme="$1"
    echo
    echo "== $scheme (device, no signing) =="
    xcodebuild -project LiveContainer.xcodeproj \
        -scheme "$scheme" \
        -configuration Debug \
        -destination 'generic/platform=iOS' \
        CODE_SIGNING_ALLOWED=NO \
        build >/tmp/lc-verify-"$scheme".log 2>&1 \
        && echo "ok: $scheme" \
        || { echo "failed: $scheme (see /tmp/lc-verify-$scheme.log)"; tail -n 40 /tmp/lc-verify-"$scheme".log; exit 1; }
}

build LaunchAppExtension
build LiveContainer

echo
echo "all green"
