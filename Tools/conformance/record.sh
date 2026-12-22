#!/bin/sh
# Records how many values each case still differs from Microsoft Project in.
# Run it after a change brings cases closer; the diff must only show lower numbers.
set -e
cd "$(dirname "$0")/../.."
CONFORMANCE_RECORD="$PWD/Conformance/open-differences.txt" swift test --filter ConformanceTests/testAgainstMicrosoftProject 2>&1 | grep "Conformance:"
git diff --stat -- Conformance/open-differences.txt
