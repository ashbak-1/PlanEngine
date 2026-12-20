#!/usr/bin/env python3
# PlanEngine: Microsoft Project XML plans in Swift
# Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.
"""Removes personal file properties from Project's saved results before they are committed.

    python3 Tools/conformance/clean_results.py Conformance/project

Project writes the author, company and manager into each XML file. The
calculated values are left exactly as Project saved them.
"""

import os
import re
import sys

PERSONAL = ["Author", "Company", "Manager", "LastAuthor"]


def clean(text):
    for name in PERSONAL:
        text = re.sub(rf"[ \t]*<{name}>[^<]*</{name}>\r?\n?", "", text)
        text = re.sub(rf"[ \t]*<{name}\s*/>\r?\n?", "", text)
    return text


def main():
    folder = sys.argv[1] if len(sys.argv) > 1 else os.path.join("Conformance", "project")
    changed = 0
    for name in sorted(os.listdir(folder)):
        if not name.lower().endswith(".xml"):
            continue
        path = os.path.join(folder, name)
        with open(path, encoding="utf-8-sig") as f:
            text = f.read()
        cleaned = clean(text)
        if cleaned != text:
            with open(path, "w", encoding="utf-8", newline="") as f:
                f.write(cleaned)
            changed += 1
    print(f"Removed personal properties from {changed} files in {folder}")


if __name__ == "__main__":
    main()
