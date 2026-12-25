#!/bin/sh
# Records how many values each case still differs from Microsoft Project in: calculated from
# its input (open-differences.txt), opened as Project saved it and recalculated (open-recalculations.txt), and
# as Project opened it, before any edit (open-as-opened.txt).
# Run it after a change brings cases closer; the diff should only show lower numbers.
set -e
cd "$(dirname "$0")/../.."
python3 Tools/conformance/results.py pack
CONFORMANCE_RECORD=1 swift test --filter "testAgainstMicrosoftProject|testRecalculatesFilesProjectWrote|testRecalculatesPlansAsProjectOpenedThem" 2>&1 | grep -E "error:|Conformance:|Files Project|Plans as"
git diff --stat -- Conformance/open-differences.txt Conformance/open-recalculations.txt Conformance/open-as-opened.txt
