#!/bin/sh
# Records how many values each case still differs from Microsoft Project in: calculated from
# its input (open-differences.txt), and opened as Project saved it and recalculated (open-recalculations.txt).
# Run it after a change brings cases closer; the diff should only show lower numbers.
set -e
cd "$(dirname "$0")/../.."
python3 Tools/conformance/results.py pack
CONFORMANCE_RECORD=1 swift test --filter "testAgainstMicrosoftProject|testRecalculatesFilesProjectWrote" 2>&1 | grep -E "error:|Conformance:|Files Project"
git diff --stat -- Conformance/open-differences.txt Conformance/open-recalculations.txt
