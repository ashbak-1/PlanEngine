#!/usr/bin/env python3
# PlanEngine: Microsoft Project XML plans in Swift
# Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.
"""Finds results Microsoft Project changed on opening (docs/CONFORMANCE.md, 3.7).

    python3 Tools/conformance/check_results.py [results folder] [--list]

A result is a valid answer only if Project calculated the plan the input file
describes. Project's XML import changes some values the file sets (durations,
constraints, assignment units, cost amounts). The macro puts them back before
the case's edits; this checks that it worked, comparing each value the input
sets with the value Project saved, apart from changes the case's own edits or
Project's documented rules explain. Where the plan was also saved as Project opened it
(Conformance/opened, 3.18), PlanEngine starts from that, so the result is compared with it. Exits 1 if any result shows import damage.
--list prints only the damaged case names, comma separated, ready to paste
into the macro's "which cases" prompt.
"""

import collections
import csv
import os
import sys
from xml.etree import ElementTree as ET

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
INPUTS = os.path.join(ROOT, "Conformance", "inputs")
OPENED = os.path.join(ROOT, "Conformance", "opened")
NS = "{http://schemas.microsoft.com/project}"


def children(root, section, kind):
    found = root.find(NS + section)
    return [] if found is None else found.findall(NS + kind)


def number(text, default=0.0):
    try:
        return float(text)
    except (TypeError, ValueError):
        return default


def minutes(text):
    """Minutes in an XML duration such as PT80H0M0S; 0 for none."""
    if not text:
        return 0.0
    sign = -1.0 if text.startswith("-") else 1.0
    total, num, in_time = 0.0, "", False
    for ch in text.lstrip("-").upper():
        if ch == "T":
            in_time = True
        elif ch.isdigit() or ch == ".":
            num += ch
        else:
            value = float(num or 0)
            num = ""
            total += {"D": 1440.0, "H": 60.0, "S": 1 / 60.0}.get(ch, 1.0 if in_time else 43200.0) * value \
                if ch in "DHMS" else 0.0
    return sign * total


def actions():
    out = collections.defaultdict(list)
    with open(os.path.join(INPUTS, "manifest.csv"), encoding="utf-8") as f:
        for row in csv.DictReader(f):
            out[row["case"]].append((row["action"], row["arg1"], row["arg2"], row["arg3"]))
    return out


def check(name, edits, input_path, result_path, opened):
    """The import changes in one result, as readable lines. `opened`: the input is the plan as Project
    opened it, so a duration that differs is one Project's own rules changed after the edits."""
    a = ET.parse(input_path).getroot()
    b = ET.parse(result_path).getroot()
    from_finish = a.findtext(NS + "ScheduleFromStart") == "0"
    tasks_in = {t.findtext(NS + "UID"): t for t in children(a, "Tasks", "Task")}
    tasks_out = {t.findtext(NS + "UID"): t for t in children(b, "Tasks", "Task")}

    def key(x):
        return x.findtext(NS + "TaskUID"), x.findtext(NS + "ResourceUID")

    assignments_in = {key(x): x for x in children(a, "Assignments", "Assignment")}
    assignments_out = {key(x): x for x in children(b, "Assignments", "Assignment")}
    cost_resources = {r.findtext(NS + "UID") for r in children(a, "Resources", "Resource")
                      if r.findtext(NS + "IsCostResource") == "1" or r.findtext(NS + "Type") == "2"}
    contoured = {k[0] for k, x in assignments_in.items() if (x.findtext(NS + "WorkContour") or "0") != "0"}
    kinds = {e[0] for e in edits}

    def effort_driven(t):
        # Project treats every fixed-work task as effort-driven (SPEC 5.5).
        return t.findtext(NS + "EffortDriven") == "1" or t.findtext(NS + "Type") == "2"

    by_name = {t.findtext(NS + "Name"): t for t in tasks_in.values()}
    # Edits that change a task's duration or units by Project's own rules. Adding a
    # person changes them only on an effort-driven task: the duration of a fixed-units
    # or fixed-work task, the units of a fixed-duration one (SPEC 5.5).
    duration_edited = {e[1] for e in edits if e[0] in ("duration", "split", "overtime")}
    # A fixed-duration task under way gets longer when what is left of it has to wait (SPEC 6.5; G-007, G-009).
    duration_edited |= {e[1] for e in edits if e[0] == "percent" and 0 < number(e[2]) < 100
                        and e[1] in by_name and by_name[e[1]].findtext(NS + "Type") == "1"}
    units_edited = set()
    for e in edits:
        t = by_name.get(e[1])
        if e[0] == "assign" and t is not None and effort_driven(t):
            (units_edited if t.findtext(NS + "Type") == "1" else duration_edited).add(e[1])
    resources_in = {r.findtext(NS + "UID"): r for r in children(a, "Resources", "Resource")}

    def work_resource(uid):
        r = resources_in.get(uid)
        return r is not None and uid not in cost_resources and r.findtext(NS + "Type") != "0"

    people = {k[0] for k in assignments_in if work_resource(k[1])}
    issues = []
    # A duration the case sets must stay, on a task no person works on (with people
    # the case's own rules apply). Project dropped them on cost-only tasks (run 2b).
    # Only the last one counts when the case sets a task's duration twice (T-002).
    for e in {x[1]: x for x in edits if x[0] == "duration"}.values():
        t = by_name.get(e[1])
        if t is None or t.findtext(NS + "UID") in people or "level" in kinds:
            continue
        u = tasks_out.get(t.findtext(NS + "UID"))
        if u is not None and abs(minutes(u.findtext(NS + "Duration")) - number(e[2])) > 0.5:
            issues.append(f"{e[1]}: the case sets duration {e[2]} minutes; Project saved {u.findtext(NS + 'Duration')}")
    # A baseline the case saves before any other edit records the plan as the input
    # file describes it: run 2's E-011, E-017 and E-020 recorded the 1-hour duration
    # Project's import gave a material-only task, then the edit hid it.
    before = []
    for e in [] if opened else edits:
        if e[0] in ("duration", "assign", "split", "overtime", "level", "link", "consolidate", "recurring"):
            break
        if e[0] == "baseline":
            before.append(e[1])
    for number_text in before:
        for uid, t in tasks_in.items():
            u = tasks_out.get(uid)
            if u is None or u.findtext(NS + "Summary") == "1" or uid in contoured or t.findtext(NS + "Duration") is None:
                continue
            for bl in u.findall(NS + "Baseline"):
                if (bl.findtext(NS + "Number") or "0") == number_text and bl.findtext(NS + "Duration") is not None \
                        and abs(minutes(bl.findtext(NS + "Duration")) - minutes(t.findtext(NS + "Duration"))) > 0.5:
                    issues.append(f"{t.findtext(NS + 'Name')}: baseline {number_text} duration "
                                  f"{bl.findtext(NS + 'Duration')}, the input says {t.findtext(NS + 'Duration')}")
    for uid, t in tasks_in.items():
        u = tasks_out.get(uid)
        task = t.findtext(NS + "Name")
        if u is None:
            issues.append(f"{task}: missing")
            continue
        summary = u.findtext(NS + "Summary") == "1"
        if (not opened and not summary and task not in duration_edited and uid not in contoured and "level" not in kinds
                and t.findtext(NS + "Duration") is not None
                and t.findtext(NS + "Duration") != u.findtext(NS + "Duration")):
            issues.append(f"{task}: duration {t.findtext(NS + 'Duration')} became {u.findtext(NS + 'Duration')}")
        kind_in, kind_out = t.findtext(NS + "ConstraintType") or "0", u.findtext(NS + "ConstraintType") or "0"
        date_in, date_out = t.findtext(NS + "ConstraintDate"), u.findtext(NS + "ConstraintDate")
        if summary and from_finish and kind_in == "0" and kind_out == "1":
            continue  # Project's default for summaries in a plan scheduled from its finish
        if kind_in != kind_out or (kind_in not in ("0", "1") and date_in != date_out):
            issues.append(f"{task}: constraint {kind_in} {date_in or ''} became {kind_out} {date_out or ''}".replace("  ", " "))
    for k, x in assignments_in.items():
        y = assignments_out.get(k)
        task = tasks_in[k[0]].findtext(NS + "Name") if k[0] in tasks_in else k[0]
        if y is None:
            issues.append(f"{task}: assignment of resource {k[1]} missing")
            continue
        if k[1] in cost_resources:
            amount_in, amount_out = number(x.findtext(NS + "Cost")), number(y.findtext(NS + "Cost"))
            if abs(amount_in - amount_out) > 0.5:
                issues.append(f"{task}: cost amount {x.findtext(NS + 'Cost')} became {y.findtext(NS + 'Cost')} (cents)")
            # Project keeps an internal Work on a cost assignment: 0.6 minutes per $100 of
            # the amount first entered (probe in run 2e; CONFORMANCE 3.13). Real hours
            # mean the import made it a work assignment (R-019 in run 2b).
            if abs(minutes(y.findtext(NS + "Work")) - amount_in * 0.00006) > 0.02:
                issues.append(f"{task}: cost resource {k[1]} given work {y.findtext(NS + 'Work')}")
            continue
        if task in units_edited or k[0] in contoured or x.findtext(NS + "Units") is None:
            continue
        if abs(number(x.findtext(NS + "Units"), 1) - number(y.findtext(NS + "Units"))) > 1e-6:
            issues.append(f"{task}: units {x.findtext(NS + 'Units')} became {y.findtext(NS + 'Units')}")
    return issues


def main():
    args = [x for x in sys.argv[1:] if not x.startswith("--")]
    folder = args[0] if args else os.path.join(ROOT, "Conformance", "project")
    only_list = "--list" in sys.argv
    edits = actions()
    damaged = {}
    checked = 0
    for name in sorted(os.listdir(folder)):
        case = name[:-4]
        if not name.endswith(".xml") or case not in edits or case.startswith("P-"):
            continue  # P cases: the inserted plans are checked in their own files
        # PlanEngine starts from the plan as Project opened it, where that was kept (3.18).
        input_path = os.path.join(OPENED, name)
        opened = os.path.exists(input_path)
        if not opened:
            input_path = os.path.join(INPUTS, name)
        if not os.path.exists(input_path):
            continue
        checked += 1
        issues = check(case, edits[case], input_path, os.path.join(folder, name), opened)
        if issues:
            damaged[case] = issues
    if only_list:
        print(",".join(damaged))
    else:
        print(f"{checked} results checked; {len(damaged)} show values Project changed on opening.")
        for case, issues in damaged.items():
            print(f"  {case}: " + "; ".join(issues[:4]) + (f"; and {len(issues) - 4} more" if len(issues) > 4 else ""))
    sys.exit(1 if damaged else 0)


if __name__ == "__main__":
    main()
