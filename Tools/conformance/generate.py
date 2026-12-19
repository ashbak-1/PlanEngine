#!/usr/bin/env python3
# PlanKit: Microsoft Project XML plans in Swift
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
SCHEMA_SWIFT = os.path.join(ROOT, "Sources", "PlanKit", "MSPDISchema.swift")

# ---------------------------------------------------------------- schema order

def load_orders():
    text = open(SCHEMA_SWIFT, encoding="utf-8").read()
    orders = {}
    for name, body in re.findall(r"static let (\w+)Order: \[String\] = \[(.*?)\]", text, re.S):
        orders[name] = re.findall(r'"([^"]+)"', body)
    return orders

ORDERS = load_orders()
# Which order applies to the children of each element.
ORDER_OF = {
    "Project": "project", "Calendar": "calendar", "WeekDay": "weekDay", "Exception": "exception",
    "Task": "task", "PredecessorLink": "predecessorLink", "Resource": "resource",
    "Assignment": "assignment",
}
# Not in Microsoft's published schema pages; placed right after Name, as PlanKit writes it (SPEC 4.4).
AFTER = {("Task", "Manual"): "Name"}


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
                return order.index(anchor) + 0.5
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
                 label=None):
        uid = self.resource_uid
        self.resource_uid += 1
        r = E("Resource").add(leaf("UID", uid), leaf("ID", uid), leaf("Name", name),
                              leaf("Type", {"material": 0, "work": 1, "cost": 2}[kind]), leaf("IsNull", False))
        if kind == "work":
            r.add(leaf("MaxUnits", "1.00"))
            r.add(leaf("CalendarUID", self.calendar(lambda u: resource_calendar(u, name, calendar))))
        if kind == "material" and label:
            r.add(leaf("MaterialLabel", label))
        if kind == "cost":
            r.add(leaf("IsCostResource", True))
        else:
            # Rates are written per hour whatever the format shows (SPEC 4.7) [verify].
            r.add(leaf("StandardRate", rate), leaf("StandardRateFormat", rate_format),
                  leaf("CostPerUse", money(cost_per_use)))
        self.resources.append(r)
        return uid

    def assign(self, task, resource, units=1.0, work_minutes=None, cost=None):
        uid = self.assignment_uid
        self.assignment_uid += 1
        a = E("Assignment").add(leaf("UID", uid), leaf("TaskUID", task), leaf("ResourceUID", resource),
                                leaf("Units", units))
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
            leaf("CriticalSlackLimit", 0), leaf("CurrencySymbol", "$"), leaf("CalendarUID", 1),
            leaf("DefaultStartTime", "08:00:00"), leaf("DefaultFinishTime", "17:00:00"),
            leaf("MinutesPerDay", MIN_PER_DAY), leaf("MinutesPerWeek", MIN_PER_WEEK), leaf("DaysPerMonth", 20),
            leaf("HonorConstraints", self.honor), leaf("CurrentDate", iso(2)))
        if self.finish:
            p.add(leaf("FinishDate", self.finish))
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


def pairwise(factors, seed, allowed=lambda row: True, candidates=60):
    """Rows (dicts) that cover every allowed pair of values of any two factors."""
    names = list(factors)
    rng = random.Random(seed)

    def pair_ok(i, a, j, b):
        return allowed({names[i]: a, names[j]: b})

    uncovered = set()
    for i, j in itertools.combinations(range(len(names)), 2):
        for a in factors[names[i]]:
            for b in factors[names[j]]:
                if pair_ok(i, a, j, b):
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
        plan.assign(t, travel, 1.0, cost=quantity * 10.0)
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

# ---------------------------------------------------------------- main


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
    ]:
        if name == "M":  # small enough to take every combination
            keys = list(factors)
            rows = [dict(zip(keys, values)) for values in itertools.product(*factors.values())]
        else:
            rows = pairwise(factors, seed, allowed)
        have, want = coverage(factors, rows, allowed)
        if have != want:
            raise RuntimeError(f"{name}: {want - have} pairs uncovered")
        for n, row in enumerate(rows, 1):
            plan, actions = make(n, row)
            add(plan, actions, "; ".join(f"{k}={v}" for k, v in row.items()))
        summary.append((name, len(rows), want))

    for seed in range(1, 31):
        plan, actions = x_case(seed)
        add(plan, actions, f"random plan, seed {seed}, {len(plan.tasks)} tasks")
    summary.append(("X", 30, 0))

    out = io.StringIO()
    writer = csv.writer(out, lineterminator="\n")
    writer.writerow(["case", "action", "arg1", "arg2", "arg3", "description"])
    writer.writerows(manifest)
    files["manifest.csv"] = out.getvalue()

    lines = ["# Conformance cases", "", "Written by `Tools/conformance/generate.py`; do not edit.", "",
             "| Area | Cases | Value pairs covered |", "|---|---|---|"]
    for name, cases, pairs in summary:
        lines.append(f"| {name} | {cases} | {'all ' + str(pairs) if pairs else 'random plans'} |")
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
