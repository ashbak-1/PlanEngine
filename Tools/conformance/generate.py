#!/usr/bin/env python3
# PlanEngine: Microsoft Project XML plans in Swift
# Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.
"""Writes the conformance test plans (docs/CONFORMANCE.md, section 3).

    python3 Tools/conformance/generate.py            # writes Conformance/inputs/
    python3 Tools/conformance/generate.py --check    # fails if the files would change

Each plan is a small Microsoft Project XML file. manifest.csv lists, for each
case, the edits both engines apply after opening it. Output is deterministic:
the same script always writes the same files.
"""

import argparse
import csv
import io
import itertools
import os
import random
import re
import sys
from xml.sax.saxutils import escape

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
OUT = os.path.join(ROOT, "Conformance", "inputs")
SCHEMA_SWIFT = os.path.join(ROOT, "Sources", "PlanEngine", "MSPDISchema.swift")

# ---------------------------------------------------------------- schema order

def load_orders():
    text = open(SCHEMA_SWIFT, encoding="utf-8").read()
    orders = {}
    for name, body in re.findall(r"static let (\w+)Order: SchemaSequence = \[(.*?)\]", text, re.S):
        orders[name] = re.findall(r'"([^"]+)"', body)
    return orders

ORDERS = load_orders()
# Which order applies to the children of each element.
ORDER_OF = {
    "Project": "project", "Calendar": "calendar", "WeekDay": "weekDay", "Exception": "exception",
    "Task": "task", "PredecessorLink": "predecessorLink", "Resource": "resource",
    "Assignment": "assignment",
}
# Not in Microsoft's published schema pages; placed after Name as Project 16 writes them:
# Name, Active, Manual (Project run 1).
AFTER = {("Task", "Active"): ("Name", 0.3), ("Task", "Manual"): ("Name", 0.6), ("Task", "ManualStart"): ("Duration", 0.3),
         ("Task", "ManualFinish"): ("Duration", 0.4), ("Task", "ManualDuration"): ("Duration", 0.5)}


class E:
    """An XML element whose children are put in schema order when written."""

    def __init__(self, name, text=None, children=None):
        self.name, self.text, self.children = name, text, list(children or [])

    def add(self, *items):
        for item in items:
            if item is not None:
                self.children.append(item)
        return self

    def ordered(self):
        key = ORDER_OF.get(self.name)
        if not key:
            return self.children
        order = ORDERS[key]

        def rank(child):
            anchor = AFTER.get((self.name, child.name))
            if anchor:
                return order.index(anchor[0]) + anchor[1]
            if child.name not in order:
                raise ValueError(f"{child.name} is not a child of {self.name} in the schema")
            return order.index(child.name)

        return sorted(self.children, key=rank)  # stable: repeated elements keep their order

    def write(self, out, depth=0):
        pad = "  " * depth
        if self.text is not None:
            out.write(f"{pad}<{self.name}>{escape(str(self.text))}</{self.name}>\n")
            return
        out.write(f"{pad}<{self.name}>\n")
        for child in self.ordered():
            child.write(out, depth + 1)
        out.write(f"{pad}</{self.name}>\n")


def leaf(name, value):
    if isinstance(value, bool):
        value = 1 if value else 0
    return E(name, value)


# ---------------------------------------------------------------- units

MIN_PER_DAY, MIN_PER_WEEK = 480, 2400
FMT = {"m": 3, "em": 4, "h": 5, "eh": 6, "d": 7, "ed": 8, "w": 9, "ew": 10}


def pt(minutes):
    sign = "-" if minutes < 0 else ""
    m = abs(int(round(minutes)))
    return f"{sign}PT{m // 60}H{m % 60}M0S"


def duration(text):
    """'2.5d', '3ed', '2w', '4h', '0d' -> (minutes as stored, format code). Elapsed units are real time."""
    number, unit = re.fullmatch(r"(-?[\d.]+)(e?[mhdw])", text).groups()
    n = float(number)
    per = {"m": 1, "h": 60, "d": MIN_PER_DAY, "w": MIN_PER_WEEK,
           "em": 1, "eh": 60, "ed": 1440, "ew": 10080}[unit]
    return n * per, FMT[unit]


def iso(day, hour=8, minute=0, month=3):
    return f"2026-{month:02d}-{day:02d}T{hour:02d}:{minute:02d}:00"


def money(value):
    """Project XML holds money in cents (SPEC 4.7; confirmed by Project run 1)."""
    return f"{value * 100:.2f}"

# ---------------------------------------------------------------- calendars

STD_TIMES = [("08:00:00", "12:00:00"), ("13:00:00", "17:00:00")]


def week_day(day_type, times):
    day = E("WeekDay").add(leaf("DayType", day_type), leaf("DayWorking", bool(times)))
    if times:
        wt = E("WorkingTimes")
        for a, b in times:
            wt.add(E("WorkingTime", children=[leaf("FromTime", a), leaf("ToTime", b)]))
        day.add(wt)
    return day


def exception(name, first, last):
    """A non-working period from day `first` to day `last` (ISO dates)."""
    return E("Exception").add(
        leaf("EnteredByOccurrences", False),
        E("TimePeriod", children=[leaf("FromDate", first + "T00:00:00"), leaf("ToDate", last + "T23:59:00")]),
        leaf("Occurrences", 1), leaf("Name", name), leaf("Type", 1), leaf("Period", 1),
        leaf("DayWorking", False))


def base_calendar(uid, name, days, exceptions=()):
    """days: {DayType (1 = Sunday .. 7 = Saturday): [(from, to), ...] or []}."""
    cal = E("Calendar").add(leaf("UID", uid), leaf("Name", name), leaf("IsBaseCalendar", True))
    wd = E("WeekDays")
    for day_type in range(1, 8):
        wd.add(week_day(day_type, days.get(day_type, [])))
    cal.add(wd)
    if exceptions:
        cal.add(E("Exceptions", children=list(exceptions)))
    return cal


def standard(holiday=False):
    exc = [exception("Site holiday", "2026-03-11", "2026-03-11")] if holiday else []
    return base_calendar(1, "Standard", {d: STD_TIMES for d in range(2, 7)}, exc)


def twenty_four_hours(uid):
    return base_calendar(uid, "24 Hours", {d: [("00:00:00", "00:00:00")] for d in range(1, 8)})


def four_day_week(uid):
    times = [("07:00:00", "11:00:00"), ("11:30:00", "15:30:00")]
    return base_calendar(uid, "Four-day week", {d: times for d in range(2, 6)})


def resource_calendar(uid, name, kind):
    """A resource's own calendar on Standard: 'base', 'leave' or 'part-time'."""
    cal = E("Calendar").add(leaf("UID", uid), leaf("Name", name), leaf("IsBaseCalendar", False),
                            leaf("BaseCalendarUID", 1))
    if kind == "part-time":  # Thursday and Friday off
        cal.add(E("WeekDays", children=[week_day(5, []), week_day(6, [])]))
    if kind == "leave":
        cal.add(E("Exceptions", children=[exception("Leave", "2026-03-04", "2026-03-05")]))
    return cal

# ---------------------------------------------------------------- plans


class Plan:
    LINK = {"FF": 0, "FS": 1, "SF": 2, "SS": 3}
    CONSTRAINT = {"ASAP": 0, "ALAP": 1, "MSO": 2, "MFO": 3, "SNET": 4, "SNLT": 5, "FNET": 6, "FNLT": 7}

    def __init__(self, name, start=iso(2), finish=None, honor=True, holiday=False):
        self.name = name
        self.start, self.finish, self.honor = start, finish, honor
        self.calendars = [standard(holiday)]
        self.tasks, self.resources, self.assignments = [], [], []
        self.task_uid, self.resource_uid, self.assignment_uid, self.calendar_uid = 1, 1, 1, 2
        self.project_extra = []  # extra project-level elements (later phases)
        self.critical_slack = 0

    def extra(self, kind, uid, *items):
        """Adds elements to the task, resource or assignment with this UID (later phases)."""
        rows = {"task": self.tasks, "resource": self.resources, "assignment": self.assignments}[kind]
        rows[uid - 1].add(*items)

    def calendar(self, make):
        uid = self.calendar_uid
        self.calendar_uid += 1
        self.calendars.append(make(uid))
        return uid

    def task(self, name, dur="1d", level=1, type_=0, effort=False, constraint="ASAP", cdate=None,
             calendar=None, deadline=None, fixed_cost=0.0, accrual=3, ignore_res_cal=False,
             priority=500, manual_start=None):
        uid = self.task_uid
        self.task_uid += 1
        minutes, fmt = duration(dur)
        t = E("Task").add(
            leaf("UID", uid), leaf("ID", uid), leaf("Name", name), leaf("Type", type_), leaf("IsNull", False),
            leaf("OutlineLevel", level), leaf("Priority", priority),
            leaf("Start", manual_start or self.start),
            leaf("Duration", pt(minutes)), leaf("DurationFormat", fmt),
            leaf("EffortDriven", effort), leaf("ConstraintType", self.CONSTRAINT[constraint]),
            leaf("CalendarUID", calendar if calendar else -1),
            leaf("FixedCost", money(fixed_cost)), leaf("FixedCostAccrual", accrual))
        if minutes == 0:
            t.add(leaf("Milestone", True))
        if cdate and constraint not in ("ASAP", "ALAP"):
            t.add(leaf("ConstraintDate", cdate))
        if deadline:
            t.add(leaf("Deadline", deadline))
        if ignore_res_cal:
            t.add(leaf("IgnoreResourceCalendar", True))
        if manual_start:
            t.add(leaf("Manual", True))
        self.tasks.append(t)
        return uid

    def link(self, successor, predecessor, kind="FS", lag="0d"):
        minutes, fmt = duration(lag)
        t = self.tasks[successor - 1]
        t.add(E("PredecessorLink", children=[
            leaf("PredecessorUID", predecessor), leaf("Type", self.LINK[kind]),
            leaf("LinkLag", int(round(minutes * 10))), leaf("LagFormat", fmt)]))

    def resource(self, name, kind="work", rate=0.0, rate_format=2, cost_per_use=0.0, calendar="base",
                 label=None, accrue=None):
        uid = self.resource_uid
        self.resource_uid += 1
        # Project writes a cost resource as Type 0 with IsCostResource 1 and opens that
        # as a cost resource (run 2e probe). Given Type 1 or 2 it opens a work resource:
        # a cost assignment then gets work instead of an amount (runs 2c and 2e).
        r = E("Resource").add(leaf("UID", uid), leaf("ID", uid), leaf("Name", name),
                              leaf("Type", {"material": 0, "work": 1, "cost": 0}[kind]), leaf("IsNull", False))
        if kind == "work":
            r.add(leaf("MaxUnits", "1.00"))
            r.add(leaf("CalendarUID", self.calendar(lambda u: resource_calendar(u, name, calendar))))
        if kind == "material" and label:
            r.add(leaf("MaterialLabel", label))
        if kind == "cost":
            r.add(leaf("IsCostResource", True))
        else:
            # Rates are written per hour whatever the format shows (SPEC 4.7) [verify].
            if accrue is not None:  # 1 start, 2 end, 3 prorated
                r.add(leaf("AccrueAt", accrue))
            r.add(leaf("StandardRate", rate), leaf("StandardRateFormat", rate_format),
                  leaf("CostPerUse", money(cost_per_use)))
        self.resources.append(r)
        return uid

    def assign(self, task, resource, units=1.0, work_minutes=None, cost=None):
        uid = self.assignment_uid
        self.assignment_uid += 1
        a = E("Assignment").add(leaf("UID", uid), leaf("TaskUID", task), leaf("ResourceUID", resource))
        # A cost assignment is an amount: Project writes no Units for it.
        if units is not None:
            a.add(leaf("Units", units))
        if work_minutes is not None:
            a.add(leaf("Work", pt(work_minutes)))
        if cost is not None:
            a.add(leaf("Cost", money(cost)))
        self.assignments.append(a)
        return uid

    def xml(self):
        p = E("Project").add(
            leaf("SaveVersion", 14), leaf("Name", self.name), leaf("Title", self.name),
            leaf("ScheduleFromStart", self.finish is None), leaf("StartDate", self.start),
            leaf("CriticalSlackLimit", self.critical_slack), leaf("CurrencySymbol", "$"), leaf("CalendarUID", 1),
            leaf("DefaultStartTime", "08:00:00"), leaf("DefaultFinishTime", "17:00:00"),
            leaf("MinutesPerDay", MIN_PER_DAY), leaf("MinutesPerWeek", MIN_PER_WEEK), leaf("DaysPerMonth", 20),
            leaf("HonorConstraints", self.honor), leaf("CurrentDate", iso(2)))
        if self.finish:
            p.add(leaf("FinishDate", self.finish))
        p.add(*self.project_extra)
        p.add(E("Calendars", children=self.calendars), E("Tasks", children=self.tasks))
        if self.resources:
            p.add(E("Resources", children=self.resources))
        if self.assignments:
            p.add(E("Assignments", children=self.assignments))
        out = io.StringIO()
        out.write('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n')
        out.write('<Project xmlns="http://schemas.microsoft.com/project">\n')
        for child in p.ordered():
            child.write(out, 1)
        out.write("</Project>\n")
        return out.getvalue()

# ---------------------------------------------------------------- pairwise


def pairwise(factors, seed, allowed=lambda row: True, candidates=60, existing=()):
    """Rows (dicts) that cover every allowed pair of values of any two factors
    that the existing rows do not cover already."""
    names = list(factors)
    rng = random.Random(seed)

    def pair_ok(i, a, j, b):
        return allowed({names[i]: a, names[j]: b})

    uncovered = set()
    for i, j in itertools.combinations(range(len(names)), 2):
        for a in factors[names[i]]:
            for b in factors[names[j]]:
                if pair_ok(i, a, j, b) and not any(r[names[i]] == a and r[names[j]] == b for r in existing):
                    uncovered.add((i, a, j, b))
    rows = []
    while uncovered:
        best, best_new = None, -1
        pool = sorted(uncovered, key=repr)
        for _ in range(candidates):
            i, a, j, b = rng.choice(pool)
            row = {i: a, j: b}
            rest = [k for k in range(len(names)) if k not in row]
            rng.shuffle(rest)
            for k in rest:
                scored = []
                for v in factors[names[k]]:
                    trial = {names[x]: row[x] for x in row}
                    trial[names[k]] = v
                    if not allowed(trial):
                        continue
                    gain = sum(1 for x in row if (min(x, k), row[x] if x < k else v,
                                                  max(x, k), v if x < k else row[x]) in uncovered)
                    scored.append((gain, rng.random(), v))
                if not scored:
                    break
                row[k] = max(scored, key=lambda s: (s[0], s[1]))[2]
            if len(row) < len(names):
                continue
            new = sum(1 for x, y in itertools.combinations(range(len(names)), 2)
                      if (x, row[x], y, row[y]) in uncovered)
            if new > best_new:
                best, best_new = row, new
        if best is None or best_new <= 0:
            raise RuntimeError("could not cover the remaining pairs: " + repr(sorted(uncovered, key=repr)[:5]))
        for x, y in itertools.combinations(range(len(names)), 2):
            uncovered.discard((x, best[x], y, best[y]))
        rows.append({names[k]: best[k] for k in range(len(names))})
    return rows


def coverage(factors, rows, allowed=lambda row: True):
    names = list(factors)
    want = have = 0
    for x, y in itertools.combinations(names, 2):
        for a in factors[x]:
            for b in factors[y]:
                if not allowed({x: a, y: b}):
                    continue
                want += 1
                have += any(r[x] == a and r[y] == b for r in rows)
    return have, want

# ---------------------------------------------------------------- S: scheduling

S_FACTORS = {
    "link": ["FS", "SS", "FF", "SF"],
    "lag": ["0d", "2d", "-1d", "3ed", "4h"],
    "pred": ["0d", "1d", "2.5d", "2w", "3ed"],
    "constraint": ["ASAP", "ALAP", "SNET", "SNLT", "FNET", "FNLT", "MSO", "MFO"],
    "cdate": ["early", "late"],
    "calendar": ["none", "24 Hours", "Four-day week"],
    "projectCalendar": ["standard", "holiday"],
    "honor": ["on", "off"],
    "from": ["start", "finish"],
    "deadline": ["none", "before", "after"],
    "progress": ["0", "50", "100"],
    "summary": ["no", "yes"],
}


def s_case(n, f):
    from_finish = f["from"] == "finish"
    plan = Plan(f"S-{n:03d}", finish=iso(24, 17, month=4) if from_finish else None,
                honor=f["honor"] == "on", holiday=f["projectCalendar"] == "holiday")
    cal = None
    if f["calendar"] == "24 Hours":
        cal = plan.calendar(twenty_four_hours)
    elif f["calendar"] == "Four-day week":
        cal = plan.calendar(four_day_week)
    start_constraint = f["constraint"] in ("SNET", "SNLT", "MSO")
    if f["cdate"] == "early":
        cdate = iso(3, 8) if start_constraint else iso(5, 17)
    else:
        cdate = iso(16, 8) if start_constraint else iso(18, 17)
    deadline = {"none": None, "before": iso(4, 17), "after": iso(10, 17, month=4)}[f["deadline"]]

    a = plan.task("A", f["pred"])
    if f["summary"] == "yes":
        s = plan.task("Group", "1d")
        b = plan.task("B", "3d", level=2, constraint=f["constraint"], cdate=cdate, calendar=cal, deadline=deadline)
        c = plan.task("C", "2d", level=2)
        plan.link(s, a, f["link"], f["lag"])
    else:
        b = plan.task("B", "3d", constraint=f["constraint"], cdate=cdate, calendar=cal, deadline=deadline)
        c = plan.task("C", "2d")
        plan.link(b, a, f["link"], f["lag"])
    d = plan.task("Done", "0d")
    plan.link(d, b)
    plan.link(d, c)
    actions = [("percent", "A", f["progress"])] if f["progress"] != "0" else []
    return plan, actions

# ---------------------------------------------------------------- R: resources and costs

R_FACTORS = {
    "dur": ["1d", "3d", "2w"],
    "type": ["fixed units", "fixed duration", "fixed work"],
    "effort": ["off", "on"],
    "resources": ["person", "two people", "material", "cost"],
    "units": ["low", "mid", "high"],
    "personCalendar": ["base", "leave", "part-time"],
    "rate": ["0", "85/h", "600/d"],
    "perUse": ["0", "50"],
    "fixedCost": ["0", "1234.56"],
    "accrual": ["start", "prorated", "end"],
    "progress": ["0", "40", "100"],
    "ignoreCalendars": ["off", "on"],
    "edit": ["none", "duration", "add person"],
}


# Project's FixedCostAccrual codes are 1 start, 2 end, 3 prorated (Project run 2,
# family E), not 1 start, 2 prorated, 3 end as these design labels assumed. The
# labels stay as they are, since the pairwise design depends on them and the
# answer key on the files; the manifest shows what each file's code means.
SHOWN = {
    ("accrual", "prorated"): "end", ("accrual", "end"): "prorated",
    ("costs", "fixed prorated"): "fixed end", ("costs", "fixed end"): "fixed prorated",
}


def r_allowed(row):
    # Adding a person only makes sense where people are assigned.
    if row.get("edit") == "add person" and row.get("resources") in ("material", "cost"):
        return False
    return True


def r_case(n, f):
    plan = Plan(f"R-{n:03d}")
    task_type = {"fixed units": 0, "fixed duration": 1, "fixed work": 2}[f["type"]]
    accrual = {"start": 1, "prorated": 2, "end": 3}[f["accrual"]]
    rate, rate_format = {"0": (0.0, 2), "85/h": (85.0, 2), "600/d": (75.0, 3)}[f["rate"]]
    per_use = float(f["perUse"])
    work_units = {"low": 0.5, "mid": 1.0, "high": 2.0}[f["units"]]
    quantity = {"low": 10, "mid": 40, "high": 120}[f["units"]]

    t = plan.task("Job", f["dur"], type_=task_type, effort=f["effort"] == "on",
                  fixed_cost=float(f["fixedCost"]), accrual=accrual, ignore_res_cal=f["ignoreCalendars"] == "on")
    other = plan.task("Other job", "2d")
    minutes, _ = duration(f["dur"])

    first = plan.resource("Pat", rate=rate, rate_format=rate_format, cost_per_use=per_use,
                          calendar=f["personCalendar"])
    plan.assign(other, first, 1.0, 2 * MIN_PER_DAY)
    if f["resources"] in ("person", "two people"):
        plan.assign(t, first, work_units, minutes * work_units)
    if f["resources"] == "two people":
        second = plan.resource("Sam", rate=rate, rate_format=rate_format, cost_per_use=per_use)
        plan.assign(t, second, work_units, minutes * work_units)
    if f["resources"] == "material":
        boxes = plan.resource("Boxes", kind="material", rate=2.5, rate_format=2, cost_per_use=per_use, label="box")
        plan.assign(t, boxes, quantity, quantity * 60)
    if f["resources"] == "cost":
        travel = plan.resource("Travel", kind="cost")
        plan.assign(t, travel, None, cost=quantity * 10.0)
    if f["edit"] == "add person":
        plan.resource("Extra", rate=rate, rate_format=rate_format)

    actions = []
    if f["edit"] == "duration":
        actions.append(("duration", "Job", str(int(minutes + 2 * MIN_PER_DAY))))
    if f["edit"] == "add person":
        actions.append(("assign", "Job", "Extra"))
    if f["progress"] != "0":
        actions.append(("percent", "Job", f["progress"]))
    return plan, actions

# ---------------------------------------------------------------- L: levelling

L_FACTORS = {
    "tasks": ["2", "3", "4"],
    "priorities": ["equal", "one higher", "one 1000"],
    "units": ["all 100%", "one 50%"],
    "links": ["none", "one FS"],
    "slack": ["equal", "one has slack"],
    "people": ["one shared", "two, one shared"],
}


def l_case(n, f):
    plan = Plan(f"L-{n:03d}")
    count = int(f["tasks"])
    pri = [500] * count
    if f["priorities"] == "one higher":
        pri[-1] = 800
    if f["priorities"] == "one 1000":
        pri[0] = 1000
    durations = ["3d", "2d", "4d", "1d"]
    tasks = [plan.task(f"Work {i + 1}", durations[i], priority=pri[i]) for i in range(count)]
    end = plan.task("End", "0d")
    for i, t in enumerate(tasks):
        if f["slack"] == "one has slack" and i == count - 1:
            continue  # the last task does not drive the end milestone, so it has slack
        plan.link(end, t)
    if f["slack"] == "one has slack":
        long = plan.task("Long path", "15d")
        plan.link(end, long)
    if f["links"] == "one FS":
        plan.link(tasks[1], tasks[0])
    pat = plan.resource("Pat", rate=60.0)
    lee = plan.resource("Lee", rate=70.0) if f["people"] == "two, one shared" else None
    for i, t in enumerate(tasks):
        units = 0.5 if f["units"] == "one 50%" and i == 0 else 1.0
        minutes, _ = duration(durations[i])
        plan.assign(t, pat, units, minutes * units)
        if lee and i % 2 == 1:
            plan.assign(t, lee, 1.0, minutes)
    return plan, [("level", "priority", "0", "0")]

# ---------------------------------------------------------------- M: manual tasks

M_FACTORS = {
    "position": ["first", "middle", "last"],
    "start": ["earlier", "later"],
    "successor": ["auto", "none"],
}


def m_case(n, f):
    plan = Plan(f"M-{n:03d}")
    manual_start = iso(2, 8) if f["start"] == "earlier" else iso(16, 8)
    names = ["One", "Two", "Three"]
    pos = {"first": 0, "middle": 1, "last": 2}[f["position"]]
    uids = []
    for i, name in enumerate(names):
        uids.append(plan.task(name, "2d", manual_start=manual_start if i == pos else None))
        if i > 0:
            plan.link(uids[i], uids[i - 1])
    if f["successor"] == "auto":
        after = plan.task("After", "1d")
        plan.link(after, uids[pos])
    return plan, []

# ---------------------------------------------------------------- X: random plans


def x_case(seed):
    rng = random.Random(seed)
    plan = Plan(f"X-{seed:03d}", honor=rng.random() < 0.8, holiday=rng.random() < 0.5)
    cals = [None, None, None, plan.calendar(four_day_week)]
    people = [plan.resource(n, rate=float(rng.choice([0, 55, 85, 120])),
                            calendar=rng.choice(["base", "base", "leave", "part-time"]))
              for n in ["Ann", "Ben", "Cai", "Dee"]]
    tiles = plan.resource("Tiles", kind="material", rate=4.0, label="m2")
    count = rng.randint(20, 60)

    # The outline first: a row followed by a deeper row is a summary.
    levels, level = [], 1
    for i in range(count):
        if i and rng.random() < 0.15 and level < 3:
            level += 1
        elif level > 1 and rng.random() < 0.2:
            level -= 1
        levels.append(level)
    summaries = {i for i in range(count - 1) if levels[i + 1] > levels[i]}
    leaves = [i for i in range(count) if i not in summaries]

    def parent(i):
        for j in range(i - 1, -1, -1):
            if levels[j] < levels[i]:
                return j
        return None

    def ancestors(i):
        out, p = set(), parent(i)
        while p is not None:
            out.add(p)
            p = parent(p)
        return out

    uids, durations = [], []
    for i in range(count):
        if i in summaries:
            uids.append(plan.task(f"Task {i + 1}", "1d", level=levels[i]))
            durations.append("1d")
            continue
        dur = rng.choice(["0d", "1d", "2d", "3d", "5d", "2.5d", "1w", "6h", "2ed"])
        constraint = rng.choice(["ASAP"] * 6 + ["ALAP", "SNET", "FNLT", "MSO"])
        uids.append(plan.task(f"Task {i + 1}", dur, level=levels[i], constraint=constraint,
                              cdate=iso(rng.randint(2, 27), 8 if constraint in ("SNET", "MSO") else 17),
                              calendar=rng.choice(cals),
                              fixed_cost=rng.choice([0, 0, 0, 250, 1000]), accrual=rng.choice([1, 2, 3]),
                              priority=rng.choice([500, 500, 300, 700])))
        durations.append(dur)

    for i in range(1, count):
        if rng.random() >= 0.6:
            continue
        j = rng.randrange(0, i)
        # No links between a summary and its own subtasks.
        if j in ancestors(i) or i in ancestors(j):
            continue
        plan.link(uids[i], uids[j], rng.choice(["FS"] * 5 + ["SS", "FF", "SF"]),
                  rng.choice(["0d"] * 4 + ["1d", "-1d", "4h", "2ed"]))

    for i in leaves:
        minutes, fmt = duration(durations[i])
        if minutes == 0 or fmt in (FMT["ed"], FMT["eh"]):
            continue  # no resources on milestones or elapsed tasks
        if rng.random() < 0.5:
            units = rng.choice([0.5, 1.0, 1.0])
            plan.assign(uids[i], rng.choice(people), units, minutes * units)
        if rng.random() < 0.1:
            quantity = rng.choice([5, 20, 50])
            plan.assign(uids[i], tiles, quantity, quantity * 60)

    actions = []
    for i in sorted(rng.sample(leaves, k=min(3, len(leaves)))):
        actions.append(("percent", f"Task {i + 1}", str(rng.choice([25, 50, 100]))))
    return plan, actions


# ================================================================ later phases (CONFORMANCE 3.2)
# Each family is one phase's factors, pairwise, built on a small plan. The
# phase's engine work may come after the Project run: until then PlanEngine reports
# its differences for these cases (ConformanceTests.pendingFamilies).

def status_iso(day, month=3):
    return iso(day, 17, month=month)

# ---------------------------------------------------------------- E: earned value (phase 1)

E_FACTORS = {
    "status": ["before", "during", "after"],
    "method": ["percent", "physical"],
    "evBaseline": ["0", "1"],
    "progress": ["0", "30", "100"],
    "physical": ["0", "60"],
    "costs": ["rate", "rate+perUse", "fixed start", "fixed prorated", "fixed end", "material"],
    "change": ["none", "longer", "shorter"],
    "summary": ["no", "yes"],
}


def e_case(n, f):
    plan = Plan(f"E-{n:03d}")
    number = f["evBaseline"]
    plan.project_extra.append(leaf("BaselineForEarnedValue", int(number)))
    method = 1 if f["method"] == "physical" else 0
    accrual = {"fixed start": 1, "fixed prorated": 2, "fixed end": 3}.get(f["costs"], 2)
    fixed = 1000.0 if f["costs"].startswith("fixed") else 0.0
    if f["summary"] == "yes":
        plan.task("Phase", "1d")
    level = 2 if f["summary"] == "yes" else 1
    a = plan.task("A", "5d", level=level, fixed_cost=fixed, accrual=accrual)
    b = plan.task("B", "3d", level=level)
    c = plan.task("C", "2d", fixed_cost=500.0, accrual=2)  # charged at the end
    plan.link(b, a)
    for uid in (a, b, c):
        plan.extra("task", uid, leaf("EarnedValueMethod", method))
    plan.extra("task", a, leaf("PhysicalPercentComplete", int(f["physical"])))
    per_use = 20.0 if f["costs"] == "rate+perUse" else 0.0
    pat = plan.resource("Pat", rate=100.0, cost_per_use=per_use)
    if f["costs"] in ("rate", "rate+perUse"):
        plan.assign(a, pat, 1.0, 5 * MIN_PER_DAY)
    if f["costs"] == "material":
        boxes = plan.resource("Boxes", kind="material", rate=4.0, label="box")
        plan.assign(a, boxes, 50, 50 * 60)
    plan.assign(b, pat, 1.0, 3 * MIN_PER_DAY)

    actions = [("baseline", number)]
    if f["change"] != "none":
        days = 7 if f["change"] == "longer" else 3
        actions.append(("duration", "A", str(days * MIN_PER_DAY)))
    if f["progress"] != "0":
        actions.append(("percent", "A", f["progress"]))
        actions.append(("percent", "C", f["progress"]))
    status = {"before": iso(27, 17, month=2), "during": status_iso(4), "after": status_iso(31)}[f["status"]]
    actions.append(("statusdate", status))
    return plan, actions

# ---------------------------------------------------------------- K: scheduling extras (phase 2)

K_FACTORS = {
    "pctLag": ["none", "FS+50%", "SS+25%", "FF+100%", "FS-25%"],
    "inactive": ["none", "middle", "first"],
    "multiCritical": ["off", "on"],
    "slackLimit": ["0", "1", "2"],
    "progress": ["0", "50", "100"],
    "summaryConstraint": ["none", "SNET", "FNLT"],
    "paths": ["one", "two"],
}


def k_allowed(row):
    """Project refuses progress on an inactive task ("The argument value is not
    valid", run 2: K-005, K-011, K-013), so that pair of values cannot be covered."""
    return not (row.get("inactive") == "first" and row.get("progress", "0") != "0")


def k_effective(row):
    """The values that take effect: a refused progress edit leaves the task at 0%."""
    return row if k_allowed(row) else dict(row, progress="0")


def k_case(n, f):
    plan = Plan(f"K-{n:03d}")
    plan.project_extra.append(leaf("MultipleCriticalPaths", f["multiCritical"] == "on"))
    # CriticalSlackLimit is written by Plan as 0; the factor replaces it.
    plan.critical_slack = int(f["slackLimit"])
    a = plan.task("A", "3d")
    grouped = f["summaryConstraint"] != "none"
    if grouped:
        cdate = iso(5, 8) if f["summaryConstraint"] == "SNET" else iso(13, 17)
        plan.task("Work", "1d", constraint=f["summaryConstraint"], cdate=cdate)
    level = 2 if grouped else 1
    b = plan.task("B", "4d", level=level)
    c = plan.task("C", "2d", level=level)
    d = plan.task("Done", "0d")
    kind, pct = "FS", 0
    if f["pctLag"] != "none":
        kind, pct = f["pctLag"][:2], int(f["pctLag"][2:-1])
    plan.link(b, a, kind)
    plan.link(d, b)
    if f["paths"] == "two":
        plan.link(c, a)
        plan.link(d, c)
    if f["inactive"] != "none":
        plan.extra("task", {"middle": b, "first": a}[f["inactive"]], leaf("Active", False))
    actions = []
    if pct:
        actions.append(("lag", "B", "A", f"{pct}%"))
    if f["progress"] != "0":
        # On an inactive task the edit must be refused, by Project and by PlanEngine.
        actions.append(("percent", "A", f["progress"]) + (() if k_allowed(f) else ("reject",)))
    return plan, actions

# ---------------------------------------------------------------- V: levelling options (phase 3)

V_FACTORS = {
    "order": ["id", "standard", "priority"],
    "withinSlack": ["0", "1"],
    "canSplit": ["0", "1"],
    "individual": ["0", "1"],
    "tasks": ["3", "4"],
    "priorities": ["equal", "one higher", "one 1000"],
    "links": ["none", "one FS"],
    "units": ["all 100%", "one 50%"],
}


def v_case(n, f):
    plan, _ = l_case(n, {"tasks": f["tasks"], "priorities": f["priorities"], "units": f["units"],
                         "links": f["links"], "slack": "one has slack", "people": "two, one shared"})
    plan.name = f"V-{n:03d}"
    return plan, [("level", f["order"], f["withinSlack"], f["canSplit"] + f["individual"])]

# ---------------------------------------------------------------- O: overtime and rates (phase 4)

O_FACTORS = {
    "table": ["A", "B", "C", "D", "E"],
    "rateChange": ["none", "mid-task"],
    "overtime": ["0", "4h", "8h"],
    "otRate": ["0", "150/h"],
    "perUse": ["0", "25"],
    "material": ["no", "yes"],
    "progress": ["0", "50"],
    "dur": ["2d", "5d"],
}
RATE_START, RATE_END = "1984-01-01T00:00:00", "2049-12-31T23:59:00"


def rate_entry(start, end, table, standard, overtime, per_use):
    return E("Rate", children=[leaf("RatesFrom", start), leaf("RatesTo", end), leaf("RateTable", table),
                               leaf("StandardRate", standard), leaf("StandardRateFormat", 2),
                               leaf("OvertimeRate", overtime), leaf("OvertimeRateFormat", 2),
                               leaf("CostPerUse", money(per_use))])


def o_case(n, f):
    plan = Plan(f"O-{n:03d}")
    table = "ABCDE".index(f["table"])
    minutes, _ = duration(f["dur"])
    job = plan.task("Job", f["dur"])
    other = plan.task("Other job", "1d")
    per_use = float(f["perUse"])
    ot = 150.0 if f["otRate"] == "150/h" else 0.0
    pat = plan.resource("Pat", rate=80.0, cost_per_use=per_use)
    rates = E("Rates")
    for t in range(5):
        standard, overtime = 80.0 + 10 * t, (ot + 10 * t if ot else 0.0)
        if f["rateChange"] == "mid-task" and t == table:
            change = iso(4, 8)
            rates.add(rate_entry(RATE_START, change, t, standard, overtime, per_use),
                      rate_entry(change, RATE_END, t, standard + 50, overtime + 50 if ot else 0.0, per_use))
        else:
            rates.add(rate_entry(RATE_START, RATE_END, t, standard, overtime, per_use))
    plan.extra("resource", pat, leaf("OvertimeRate", ot), leaf("OvertimeRateFormat", 2), rates)
    a = plan.assign(job, pat, 1.0, minutes)
    plan.extra("assignment", a, leaf("CostRateTable", table))
    plan.assign(other, pat, 1.0, MIN_PER_DAY)
    if f["material"] == "yes":
        boxes = plan.resource("Boxes", kind="material", rate=4.0, label="box")
        plan.extra("resource", boxes, E("Rates", children=[
            rate_entry(RATE_START, iso(4, 8), 0, 4.0, 0.0, 0.0), rate_entry(iso(4, 8), RATE_END, 0, 6.0, 0.0, 0.0)]))
        plan.assign(job, boxes, 30, 30 * 60)
    actions = []
    if f["overtime"] != "0":
        actions.append(("overtime", "Job", "Pat", str(int(duration(f["overtime"])[0]))))
    if f["progress"] != "0":
        actions.append(("percent", "Job", f["progress"]))
    return plan, actions

# ---------------------------------------------------------------- C: load, splits and contours (phase 5)

C_FACTORS = {
    "contour": ["flat", "back", "front", "double", "early", "late", "bell", "turtle"],
    "split": ["none", "1 day", "2 days"],
    "availability": ["full", "50% week 2", "none on day 3"],
    "units": ["100%", "50%"],
    "dur": ["5d", "10d"],
    "type": ["fixed units", "fixed work"],
}
CONTOUR = {"flat": 0, "back": 1, "front": 2, "double": 3, "early": 4, "late": 5, "bell": 6, "turtle": 7}


def c_case(n, f):
    plan = Plan(f"C-{n:03d}")
    minutes, _ = duration(f["dur"])
    units = 1.0 if f["units"] == "100%" else 0.5
    job = plan.task("Job", f["dur"], type_={"fixed units": 0, "fixed work": 2}[f["type"]])
    side = plan.task("Side job", "3d")
    pat = plan.resource("Pat", rate=60.0)
    periods = {"full": [], "50% week 2": [(iso(9, 0), iso(13, 23, 59), 0.5)],
               "none on day 3": [(iso(4, 0), iso(4, 23, 59), 0.0)]}[f["availability"]]
    if periods:
        (start, end, amount), = periods
        plan.extra("resource", pat, E("AvailabilityPeriods", children=[
            E("AvailabilityPeriod", children=[leaf("AvailableFrom", RATE_START), leaf("AvailableTo", start),
                                              leaf("AvailableUnits", "1.00")]),
            E("AvailabilityPeriod", children=[leaf("AvailableFrom", start), leaf("AvailableTo", end),
                                              leaf("AvailableUnits", f"{amount:.2f}")]),
            E("AvailabilityPeriod", children=[leaf("AvailableFrom", end), leaf("AvailableTo", RATE_END),
                                              leaf("AvailableUnits", "1.00")])]))
    a = plan.assign(job, pat, units, minutes * units)
    plan.extra("assignment", a, leaf("WorkContour", CONTOUR[f["contour"]]))
    plan.assign(side, pat, 1.0, 3 * MIN_PER_DAY)
    actions = []
    if f["split"] != "none":
        actions.append(("split", "Job", iso(4, 8), iso(5 if f["split"] == "1 day" else 6, 8)))
    return plan, actions or [("open",)]

# ---------------------------------------------------------------- F: custom field formulas (phase 7)

FIELD = {"Text1": 188743731, "Number1": 188743767, "Flag1": 188743752, "Duration1": 188743783,
         "Cost1": 188743786, "Date1": 188743945}
FORMULAS = [
    ("Number1", "Days", "[Duration]/480"),
    ("Number1", "Cost plus ten percent", "[Cost]*1.1"),
    ("Text1", "State", 'IIf([% Complete]=100,"Done",IIf([% Complete]>0,"Started","Not started"))'),
    ("Flag1", "No slack", "[Total Slack]<=0"),
    ("Duration1", "Double", "[Duration]*2"),
    ("Date1", "Five days on", "ProjDateAdd([Start],2400)"),
    ("Number1", "Working days", "ProjDateDiff([Start],[Finish])/480"),
    ("Text1", "Label", '[Name] & " (" & Format([Duration]/480,"0.0") & "d)"'),
    ("Number1", "Calendar days", 'DateDiff("d",[Start],[Finish])'),
    ("Number1", "Band", "Switch([Priority]>=700,3,[Priority]>=500,2,True,1)"),
    ("Text1", "Code", "UCase(Left([Name],3))"),
    ("Cost1", "Per day", "IIf([Duration]>0,[Cost]/([Duration]/480),0)"),
]


def f_case(n, formula):
    field, alias, text = formula
    plan = Plan(f"F-{n:03d}")
    plan.project_extra.append(E("ExtendedAttributes", children=[E("ExtendedAttribute", children=[
        leaf("FieldID", FIELD[field]), leaf("FieldName", field), leaf("Alias", alias), leaf("Formula", text)])]))
    plan.task("Stage", "1d")
    a = plan.task("Alpha", "3d", level=2, fixed_cost=300.0, priority=800)
    b = plan.task("Beta", "2.5d", level=2, priority=500)
    c = plan.task("Gamma", "0d", priority=200)
    plan.link(b, a)
    plan.link(c, b)
    pat = plan.resource("Pat", rate=50.0)
    plan.assign(b, pat, 1.0, 2.5 * MIN_PER_DAY)
    return plan, [("percent", "Alpha", "100"), ("percent", "Beta", "40")]

# ---------------------------------------------------------------- Y: recurring tasks (phase 6)
# Project's VBA cannot create a recurring task without its dialog, so these
# cases are interactive: the macro shows what to enter and opens the dialog.

# (name, duration, pattern for both engines, what the person running Project enters)
RECURRING = [
    ("Daily check", "60", "daily/2/count=5", "Daily every 2 days; 5 occurrences; start 2 March 2026"),
    ("Standup", "60", "weekly/1/Mon+Wed/count=6", "Weekly every 1 week on Monday and Wednesday; 6 occurrences; start 2 March 2026"),
    ("Friday report", "120", "weekly/1/Fri/until=2026-04-03", "Weekly every 1 week on Friday; start 2 March 2026; end by 3 April 2026"),
    ("Mid-month review", "240", "monthly/1/day=15/count=4", "Monthly on day 15 of every 1 month; 4 occurrences; start 2 March 2026"),
    ("First Monday", "480", "monthly/1/first=Mon/count=3", "Monthly on the First Monday of every 1 month; 3 occurrences; start 2 March 2026"),
    ("Holiday clash", "60", "weekly/1/Wed/count=4", "Weekly every 1 week on Wednesday; 4 occurrences; start 2 March 2026 (11 March is a holiday: keep Project's default)"),
]


def y_case(n, item):
    name, dur, pattern, instructions = item
    plan = Plan(f"Y-{n:03d}", holiday=n == 6)
    plan.task("Setup", "2d")
    return plan, [("recurring", name, dur, pattern)]

# ---------------------------------------------------------------- P: inserted projects (phase 8)

def p_case(n):
    """Returns the master and its two inserted plans."""
    master = Plan(f"P-{n:03d}")
    master.task("Kickoff", "1d")
    subs = []
    for part, (first, second) in zip("ab", [("Design", "Build"), ("Test", "Release")]):
        sub = Plan(f"P-{n:03d}-{part}")
        t1 = sub.task(first, "3d" if part == "a" else "2d")
        t2 = sub.task(second, "4d" if part == "a" else "1d")
        sub.link(t2, t1)
        person = sub.resource("Pat" if n != 2 else f"Pat {part.upper()}", rate=70.0)
        sub.assign(t1, person, 1.0, (3 if part == "a" else 2) * MIN_PER_DAY)
        subs.append(sub)
    actions = [("consolidate", f"P-{n:03d}-a", f"P-{n:03d}-b")]
    if n >= 2:
        actions.append(("link", "Test", "Build"))
    if n == 3:
        actions.append(("percent", "Design", "50"))
    return master, subs, actions

# ---------------------------------------------------------------- T: progress ahead of its predecessors

# (what it is, link, lag, percent, durations the predecessor is given afterwards, option)
OUT_OF_SEQUENCE = [
    ("half done; predecessor longer", "FS", "0d", "50", ["8d"], "link"),
    ("half done; predecessor longer; then shorter", "FS", "0d", "50", ["8d", "6d"], "link"),
    ("a tenth done; lag", "FS", "1d", "10", ["7d"], "link"),
    ("start-to-start; what comes before both longer", "SS", "0d", "50", ["8d"], "chain"),
    ("finish-to-finish", "FF", "0d", "50", ["9d"], "link"),
    ("split in-progress tasks off", "FS", "0d", "50", ["8d"], "off"),
    ("a person on both", "FS", "0d", "25", ["8d"], "people"),
    ("the link is on the summary above", "FS", "0d", "50", ["8d"], "summary"),
    ("when costs count as spent; a person on a summary", "FS", "0d", "50", ["8d"], "costs"),
]


def t_case(n, item):
    """A task under way whose predecessor then moves: where does what is left of it go?"""
    _, kind, lag, percent, durations, option = item
    plan = Plan(f"T-{n:03d}")
    if option == "off":
        plan.project_extra.append(leaf("SplitsInProgressTasks", False))
    survey = plan.task("Survey", "5d")
    before = plan.task("Permit", "3d") if option == "chain" else survey
    if option == "chain":
        plan.link(before, survey)
    if option == "summary":
        stage = plan.task("Stage", "1d")
        plan.link(stage, before, kind, lag)
        build = plan.task("Build", "4d", level=2)
    else:
        build = plan.task("Build", "4d")
        plan.link(build, before, kind, lag)
    last = plan.task("Handover", "1d")
    plan.link(last, build)
    if option == "people":
        ann = plan.resource("Ann", rate=60.0)
        plan.assign(survey, ann, 1.0, 5 * MIN_PER_DAY)
        plan.assign(build, ann, 1.0, 4 * MIN_PER_DAY)
    if option == "costs":
        # The same work under each accrual, half done, and someone on the summary above.
        stage = plan.task("Stage", "1d")
        for name, accrue in [("Start", 1), ("End", 2), ("Prorated", 3)]:
            task = plan.task(f"Paid {name}", "2d", level=2)
            plan.assign(task, plan.resource(name, rate=100.0, cost_per_use=20.0, accrue=accrue), 1.0, 2 * MIN_PER_DAY)
        plan.assign(stage, plan.resource("Manager", rate=90.0), 0.5, 1 * MIN_PER_DAY)
        return plan, [("percent", "Build", percent)] + [("percent", f"Paid {name}", "50") for name in ["Start", "End", "Prorated"]]
    return plan, [("percent", "Build", percent)] + [("duration", "Survey", str(int(duration(d)[0]))) for d in durations]

# ---------------------------------------------------------------- G: rules seen in real plans

# Rules found by comparing PlanEngine with plans people had saved with Project. Those plans
# are private, so these made-up ones ask Project the same questions.

def manual_dates(plan, uid, start, finish, days):
    """Gives a manually scheduled task its own dates."""
    plan.extra("task", uid, leaf("Finish", finish), leaf("ManualStart", start), leaf("ManualFinish", finish),
               leaf("ManualDuration", pt(days * MIN_PER_DAY)))


def g_manual_summary(plan, days, last_day):
    """A manually scheduled stage with subtasks of every kind, beside a longer task."""
    stage = plan.task("Stage", f"{days}d", manual_start=iso(2))
    manual_dates(plan, stage, iso(2), iso(last_day, 17), days)
    draft = plan.task("Draft", "2d", level=2)
    review = plan.task("Review", "2d", level=2)
    plan.link(review, draft)
    plan.task("Print", "1d", level=2, constraint="SNET", cdate=iso(4))
    visit = plan.task("Visit", "2d", level=2, manual_start=iso(3))
    manual_dates(plan, visit, iso(3), iso(4, 17), 2)
    notes = plan.task("Notes", "1d", level=2)
    outside = plan.task("Outside", "15d")
    follow = plan.task("Follow-up", "1d")
    plan.link(follow, notes)
    plan.link(follow, outside)


def g_case(n):
    plan, actions = Plan(f"G-{n:03d}"), []
    if n == 1:
        text = "a manual summary that covers its subtasks"
        g_manual_summary(plan, 10, 13)
    elif n == 2:
        text = "a manual summary its subtasks overrun"
        g_manual_summary(plan, 1, 2)
    elif n == 3:
        text = "a manual summary its subtasks overrun; one started"
        g_manual_summary(plan, 1, 2)
        actions = [("percent", "Draft", "50")]
    elif n == 4:
        text = "a manual summary inside an automatic one; and an automatic one with only manual subtasks"
        plan.task("Programme", "1d")
        stage = plan.task("Stage", "8d", level=2, manual_start=iso(2))
        manual_dates(plan, stage, iso(2), iso(11, 17), 8)
        plan.task("Draft", "3d", level=3)
        plan.task("Workshops", "1d", level=2)
        for name, day in [("First", 4), ("Second", 6)]:
            uid = plan.task(name, "1d", level=3, manual_start=iso(day))
            manual_dates(plan, uid, iso(day), iso(day, 17), 1)
        plan.task("Outside", "15d")
    elif n == 5:
        text = "earliest dates before the plan starts"
        plan.task("Finish early", "2d", constraint="FNET", cdate=iso(25, 17, month=2))
        plan.task("Start early", "2d", constraint="SNET", cdate=iso(24, month=2))
        plan.task("Finish on the first day", "4d", constraint="FNET", cdate=iso(3, 17))
        first = plan.task("First", "1d")
        after = plan.task("Linked", "4d", constraint="FNET", cdate=iso(3, 17))
        plan.link(after, first)
    elif n in (6, 7, 8):
        kinds = {6: ("fixed units", 0), 7: ("fixed duration", 1), 8: ("fixed work", 2)}
        name, type_ = kinds[n]
        text = f"finish dates and links asked of started tasks; {name}"
        survey = plan.task("Survey", "8d")
        report = plan.task("Report", "4d", type_=type_)
        plan.link(report, survey, "FF")
        plan.task("Watch", "4d", type_=type_, constraint="FNET", cdate=iso(12, 17))
        both = plan.task("Both", "4d", type_=type_)
        plan.link(both, survey, "FF", "1d")
        half = plan.task("Permit", "2d")
        plan.link(both, half)
        plan.task("Outside", "15d")
        actions = [("percent", name, "50") for name in ["Report", "Watch", "Both"]] + [("duration", "Survey", str(11 * MIN_PER_DAY))]
    elif n == 9:
        text = "a fixed-duration task under way whose predecessor slips"
        survey = plan.task("Survey", "3d")
        build = plan.task("Build", "5d", type_=1)
        plan.link(build, survey)
        plan.task("Outside", "15d")
        actions = [("percent", "Build", "40"), ("duration", "Survey", str(6 * MIN_PER_DAY))]
    else:
        text = "start links from a Finish No Earlier Than task; its slack"
        early = plan.task("Early", "3d", constraint="FNET", cdate=iso(5, 17))
        gate = plan.task("Gate", "0d", constraint="FNET", cdate=iso(5, 17))
        beside = plan.task("Beside", "10d")
        plan.link(beside, early, "SS")
        plan.link(beside, gate, "SS")
        plain = plan.task("Plain", "3d")
        plan.link(beside, plain, "SS")
        plan.task("Outside", "15d")
    return plan, actions, text


G_COUNT = 10

# ---------------------------------------------------------------- H: hold-out plans

# Of seeds 353 to 460 only these, all levelled, went through Project (CONFORMANCE 3.23). Project's answers to 770 and 1332 are of
# no use: a longer duration left a task without work or length (CONFORMANCE 3.26).
H_SEEDS = [*range(1, 353),
           357, 359, 361, 362, 373, 376, 379, 380, 384, 387, 392, 394, 396, 399, 400, 405, 406, 407, 415, 416,
           418, 419, 425, 431, 437, 443, 444, 447, 448, 452, 460,
           *range(461, 770), *range(771, 811)]

# Plans scheduled from their finish, without their levelling step (CONFORMANCE 3.26).
H_FINISH_SEEDS = [812, 814, 829, 831, 837, 843, 854, 859, 881, 893, 896, 910, 920, 926, 930, 932, 935, 937, 938, 939, 941, 943,
                  948, 960, 967, 972, 977, 986, 989, 991, 994, 995, 998, 1008, 1011, 1015, 1032, 1037, 1038, 1043, 1049, 1057,
                  1068, 1074, 1077, 1082, 1086, 1088, 1093, 1095, 1097, 1105, 1107, 1112, 1114, 1124, 1139, 1143, 1152, 1153,
                  1158, 1164, 1174, 1178, 1193, 1197, 1203, 1206, 1210, 1225, 1227, 1236, 1240, 1244, 1251, 1256, 1259, 1261,
                  1262, 1267, 1275, 1281, 1282, 1288, 1289, 1302, 1304, 1331, 1335, 1336, 1358, 1362, 1364, 1367, 1373,
                  1377, 1382, 1388, 1390]


def h_case(seed):
    """A random plan with a wider mix than family X. These are the hold-out: PlanEngine's
    rules must never be tuned on them before their first comparison (CONFORMANCE 3.15)."""
    rng = random.Random(9000 + seed)
    from_finish = rng.random() < 0.15
    finish = iso(26, 17, month=6) if from_finish else None
    # Some plans start in the middle of the day.
    start = iso(2) if from_finish or rng.random() < 0.85 else iso(2, rng.choice([10, 13, 15]))
    plan = Plan(f"H-{seed:03d}", start=start, finish=finish, honor=rng.random() < 0.6, holiday=rng.random() < 0.5)
    cals = [None] * 5 + [plan.calendar(four_day_week), plan.calendar(twenty_four_hours)]
    plan.critical_slack = rng.choice([0, 0, 0, 1, 2])
    if rng.random() < 0.2:
        plan.project_extra.append(leaf("MultipleCriticalPaths", True))
    people = [plan.resource(n, rate=float(rng.choice([0, 55, 85, 120])), cost_per_use=rng.choice([0, 0, 25.0]),
                            calendar=rng.choice(["base", "base", "leave", "part-time"]))
              for n in ["Ann", "Ben", "Cai", "Dee", "Eve"][:rng.randint(2, 5)]]
    tiles = plan.resource("Tiles", kind="material", rate=4.0, label="m2")
    count = rng.randint(12, 50)

    levels, level = [], 1
    for i in range(count):
        if i and rng.random() < 0.18 and level < 4:
            level += 1
        elif level > 1 and rng.random() < 0.25:
            level -= rng.randint(1, level - 1)
        levels.append(level)
    summaries = {i for i in range(count - 1) if levels[i + 1] > levels[i]}
    leaves = [i for i in range(count) if i not in summaries]

    def ancestors(i):
        out, want = set(), levels[i]
        for j in range(i - 1, -1, -1):
            if levels[j] < want:
                out.add(j)
                want = levels[j]
        return out

    names = [f"Task {i + 1}" for i in range(count)]
    uids, durations = [], []
    for i in range(count):
        if i in summaries:
            constraint = rng.choice(["ASAP"] * 9 + ["SNET"])
            uids.append(plan.task(names[i], "1d", level=levels[i], constraint=constraint,
                                  cdate=iso(rng.randint(3, 20), 8)))
            durations.append("1d")
            continue
        dur = rng.choice(["0d", "1d", "2d", "3d", "4d", "5d", "8d", "2.5d", "1w", "2w", "6h", "3h", "2ed", "36eh"])
        constraint = rng.choice(["ASAP"] * 9 + ["ALAP", "SNET", "SNET", "SNLT", "FNET", "FNLT", "MSO", "MFO"])
        at_start = constraint in ("SNET", "SNLT", "MSO")
        if from_finish:
            month, day = rng.choice([(5, rng.randint(4, 28)), (6, rng.randint(1, 24))])
        else:
            month, day = rng.choice([(3, rng.randint(2, 31)), (4, rng.randint(1, 17))])
        manual = None
        if constraint == "ASAP" and not from_finish and rng.random() < 0.05:
            manual, constraint = iso(rng.randint(3, 26), 8), "ASAP"
        uids.append(plan.task(names[i], dur, level=levels[i], constraint=constraint,
                              cdate=iso(day, 8 if at_start else 17, month=month), calendar=rng.choice(cals),
                              deadline=iso(rng.randint(6, 28), 17, month=6 if from_finish else 3)
                              if rng.random() < 0.08 else None,
                              type_=rng.choice([0, 0, 0, 1, 2]), effort=rng.random() < 0.2,
                              ignore_res_cal=rng.random() < 0.05,
                              fixed_cost=rng.choice([0, 0, 0, 250, 1000]), accrual=rng.choice([1, 2, 3]),
                              priority=rng.choice([500, 500, 500, 300, 700, 1000]), manual_start=manual))
        durations.append(dur)

    for i in range(1, count):
        before = [j for j in range(i) if j not in ancestors(i)]
        wanted = rng.choice([0, 1, 1, 1, 2, 2, 3])
        for j in rng.sample(before, k=min(wanted, len(before))):
            # Project gives a summary only finish-to-start and start-to-start links.
            kinds = ["FS"] * 4 + ["SS"] if i in summaries else ["FS"] * 5 + ["SS", "SS", "FF", "FF", "SF"]
            plan.link(uids[i], uids[j], rng.choice(kinds),
                      rng.choice(["0d"] * 5 + ["1d", "3d", "-1d", "-4h", "4h", "2ed", "1w"]))

    crewed = []
    for i in leaves:
        minutes, fmt = duration(durations[i])
        if minutes == 0 or fmt in (FMT["ed"], FMT["eh"]):
            continue
        chosen = rng.sample(people, k=min(len(people), rng.choice([0, 0, 1, 1, 2])))
        for person in chosen:
            units = rng.choice([0.5, 1.0, 1.0, 1.0])
            plan.assign(uids[i], person, units, minutes * units)
        if chosen:
            crewed.append(i)
        if rng.random() < 0.08:
            quantity = rng.choice([5, 20, 50])
            plan.assign(uids[i], tiles, quantity, quantity * 60)

    actions = []
    if rng.random() < 0.35:
        actions.append(("baseline", "0"))
    for i in sorted(rng.sample(leaves, k=min(rng.randint(0, 5), len(leaves)))):
        actions.append(("percent", names[i], str(rng.choice([10, 25, 50, 75, 100, 100]))))
    touched = {a[1] for a in actions}
    for i in sorted(rng.sample(leaves, k=min(rng.randint(0, 2), len(leaves)))):
        minutes, fmt = duration(durations[i])
        if minutes and fmt not in (FMT["ed"], FMT["eh"]) and names[i] not in touched:
            actions.append(("duration", names[i], str(int(minutes + rng.choice([-60, 240, 480, 960])))))
    if rng.random() < 0.35 and crewed:
        actions.append(("level", rng.choice(["id", "standard", "priority"]), rng.choice(["0", "0", "1"]),
                        rng.choice(["0", "0", "1"]) + "0"))
    return plan, actions

# ---------------------------------------------------------------- main


# Families whose first cases included edits Project refuses: (allowed, effective).
REPAIRS = {"K": (k_allowed, k_effective)}


def build():
    files, manifest, summary = {}, [], []

    def add(plan, actions, description):
        files[plan.name + ".xml"] = plan.xml()
        if not actions:
            manifest.append((plan.name, "open", "", "", "", description))
        for i, action in enumerate(actions):
            row = list(action) + [""] * (4 - len(action))
            manifest.append((plan.name, *row, description if i == 0 else ""))

    for name, factors, make, seed, allowed in [
        ("S", S_FACTORS, s_case, 101, lambda r: True),
        ("R", R_FACTORS, r_case, 202, r_allowed),
        ("L", L_FACTORS, l_case, 303, lambda r: True),
        ("M", M_FACTORS, m_case, 404, lambda r: True),
        ("E", E_FACTORS, e_case, 505, lambda r: True),
        ("K", K_FACTORS, k_case, 606, lambda r: True),
        ("V", V_FACTORS, v_case, 707, lambda r: True),
        ("O", O_FACTORS, o_case, 808, lambda r: True),
        ("C", C_FACTORS, c_case, 909, lambda r: True),
    ]:
        if name == "M":  # small enough to take every combination
            keys = list(factors)
            rows = [dict(zip(keys, values)) for values in itertools.product(*factors.values())]
        else:
            rows = pairwise(factors, seed, allowed)
        valid, effective = REPAIRS.get(name, (allowed, lambda r: r))
        if name in REPAIRS:
            # Cases Project has already run keep their numbers; new cases at the end
            # cover the pairs that a refused edit left out.
            rows += pairwise(factors, seed + 1, valid, existing=[effective(r) for r in rows])
        have, want = coverage(factors, [effective(r) for r in rows], valid)
        if have != want:
            raise RuntimeError(f"{name}: {want - have} pairs uncovered")
        for n, row in enumerate(rows, 1):
            plan, actions = make(n, row)
            note = "" if effective(row) == row else "; Project refuses the edit"
            add(plan, actions, "; ".join(f"{k}={SHOWN.get((k, v), v)}" for k, v in row.items()) + note)
        summary.append((name, len(rows), want))

    for seed in range(1, 31):
        plan, actions = x_case(seed)
        add(plan, actions, f"random plan, seed {seed}, {len(plan.tasks)} tasks")
    summary.append(("X", 30, 0))

    for n, formula in enumerate(FORMULAS, 1):
        plan, actions = f_case(n, formula)
        add(plan, actions, f"formula {formula[0]} = {formula[2]}".replace(",", ";"))
    summary.append(("F", len(FORMULAS), 0))
    for n, item in enumerate(RECURRING, 1):
        plan, actions = y_case(n, item)
        add(plan, actions, f"Insert recurring task '{item[0]}' of {int(item[1]) // 60} hours: {item[3]}")
    summary.append(("Y", len(RECURRING), 0))
    for n in range(1, 4):
        master, subs, actions = p_case(n)
        for sub in subs:
            files[sub.name + ".xml"] = sub.xml()
        add(master, actions, "inserted projects" + ("; cross-project link" if n >= 2 else "")
            + ("; separate people" if n == 2 else "; same person in both") + ("; progress" if n == 3 else ""))
    summary.append(("P", 3, 0))
    for n, item in enumerate(OUT_OF_SEQUENCE, 1):
        plan, actions = t_case(n, item)
        add(plan, actions, "progress ahead of its predecessors: " + item[0])
    summary.append(("T", len(OUT_OF_SEQUENCE), 0))
    for n in range(1, G_COUNT + 1):
        plan, actions, text = g_case(n)
        add(plan, actions, text)
    summary.append(("G", G_COUNT, 0))
    for seed in H_SEEDS:
        plan, actions = h_case(seed)
        add(plan, actions, f"hold-out random plan, seed {seed}, {len(plan.tasks)} tasks")
    for seed in H_FINISH_SEEDS:
        plan, actions = h_case(seed)
        actions = [a for a in actions if a[0] != "level"]
        add(plan, actions, f"hold-out random plan from its finish, seed {seed}, {len(plan.tasks)} tasks")
    summary.append(("H", len(H_SEEDS) + len(H_FINISH_SEEDS), 0))

    out = io.StringIO()
    writer = csv.writer(out, lineterminator="\n")
    writer.writerow(["case", "action", "arg1", "arg2", "arg3", "description"])
    writer.writerows(manifest)
    files["manifest.csv"] = out.getvalue()

    lines = ["# Conformance cases", "", "Written by `Tools/conformance/generate.py`; do not edit.", "",
             "| Area | Cases | Value pairs covered |", "|---|---|---|"]
    kinds = {"X": "random plans", "F": "one formula each", "Y": "interactive (recurring task dialog)",
             "P": "two inserted plans each", "T": "progress ahead of its predecessors", "G": "rules seen in real plans",
             "H": "hold-out random plans"}
    for name, cases, pairs in summary:
        lines.append(f"| {name} | {cases} | {'all ' + str(pairs) if pairs else kinds[name]} |")
    lines += ["", f"Total: {sum(s[1] for s in summary)} cases.", ""]
    files["README.md"] = "\n".join(lines)
    return files, summary


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--check", action="store_true", help="fail if the committed files are out of date")
    args = parser.parse_args()
    files, summary = build()
    if args.check:
        stale = [n for n, text in files.items()
                 if not os.path.exists(os.path.join(OUT, n)) or open(os.path.join(OUT, n), encoding="utf-8").read() != text]
        if stale:
            sys.exit("Out of date; run Tools/conformance/generate.py: " + ", ".join(sorted(stale)[:10]))
        print("Conformance inputs are up to date.")
        return
    os.makedirs(OUT, exist_ok=True)
    for old in os.listdir(OUT):
        if old not in files:
            os.remove(os.path.join(OUT, old))
    for name, text in files.items():
        with open(os.path.join(OUT, name), "w", encoding="utf-8", newline="\n") as f:
            f.write(text)
    for name, cases, pairs in summary:
        print(f"{name}: {cases} cases" + (f", all {pairs} value pairs covered" if pairs else ""))
    print(f"Wrote {len(files)} files to {os.path.relpath(OUT, ROOT)}")


if __name__ == "__main__":
    main()
