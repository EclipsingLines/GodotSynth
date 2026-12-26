"""Reads the reports of rt_watch.c (see its top) for tools/rt_check.sh.

rt_report.py [--suppressions <file>] [--all-used] <report>...
rt_report.py --selftest <report>

Prints each distinct stack of a violation once, with its count and the scripts
that reached it. Exit 1 when there is one that no suppression covers.
"""

import os
import subprocess
import sys

SELFTEST = "synth_rt_selftest_violation"
MAX_STACKS = 4096  # As in rt_watch.c


def read(path, violations, entries):
    """Adds the stacks of one report to violations: (kind, frames) -> [count, scripts]."""
    script = os.path.basename(path)[: -len(".report")]
    found = {}
    counts = {}
    current = None
    if not os.path.exists(path):
        return
    with open(path, errors="replace") as report:
        for line in report:
            field = line.rstrip("\n").split("\t")
            if field[0] == "V":
                current = (field[1], field[2])
                found[current] = (field[3], [])
            elif field[0] == "F" and current:
                found[current][1].append((field[1], int(field[2], 16), field[3]))
            elif field[0] == "C":
                counts[(field[1], field[2])] = int(field[3])
            elif field[0] == "D":
                print(f"FAIL {script}: stacks were dropped ({field[2]} calls): more than {MAX_STACKS} distinct ones in one process")
                entries[2] += int(field[2])
            elif field[0] == "E":
                entries[0] += int(field[2])
                entries[1] += int(field[3])
    for key, (kind, frames) in found.items():
        # A process that did not end has no counts.
        entry = violations.setdefault((kind, tuple(frames)), [0, set()])
        entry[0] += counts.get(key, 1)
        entry[1].add(script)


def symbolise(violations):
    """(module, offset) -> readable frame, with addr2line for the extension."""
    wanted = {}
    for _, frames in violations:
        for module, offset, symbol in frames:
            wanted.setdefault(module, {})[offset] = symbol
    names = {}
    # A test may run Godot on a copy of the project that is gone by now.
    found = {os.path.basename(module): module for module in wanted if os.path.exists(module)}
    for module, offsets in wanted.items():
        base = os.path.basename(module)
        for offset, symbol in offsets.items():
            names[(module, offset)] = [f"{symbol or '?'} ({base}+{offset:#x})"]
        if "godot_synth" not in base or base not in found:
            continue
        order = sorted(offsets)
        # The address of the call is one before the return address.
        command = ["addr2line", "-e", module if os.path.exists(module) else found[base], "-f", "-C", "-i", "-a"] + [hex(offset - 1) for offset in order]
        lines = subprocess.run(command, capture_output=True, text=True, check=True).stdout.splitlines()
        index = -1
        position = 0
        while position < len(lines):
            if lines[position].startswith("0x"):
                index += 1
                names[(module, order[index])] = []
                position += 1
                continue
            where = lines[position + 1].split(" (discriminator")[0]
            at = -1 if "godot-cpp" in where else where.rfind("src/")
            where = where[at:] if at >= 0 else os.path.basename(where)
            names[(module, order[index])].append(f"{lines[position]}  {where}")
            position += 2
    return names


def is_refcount(kind, lines):
    """The lock that the engine takes to count a reference of one of the extension's objects."""
    return kind == "pthread_mutex_lock" and any("RefCounted::reference(" in line or "RefCounted::unreference(" in line for line in lines)


def site(lines):
    """The innermost frame in our sources."""
    return next((line for line in lines if "  src/" in line), "")


def main(arguments):
    selftest = all_used = False
    suppressions_path = None
    reports = []
    while arguments:
        argument = arguments.pop(0)
        if argument == "--selftest":
            selftest = True
        elif argument == "--all-used":
            all_used = True
        elif argument == "--suppressions":
            suppressions_path = arguments.pop(0)
        else:
            reports.append(argument)

    violations = {}
    entries = [0, 0, 0]  # On the main thread, on others; calls with a dropped stack
    for report in reports:
        read(report, violations, entries)
    names = symbolise(violations)
    stacks = []
    for (kind, frames), (count, scripts) in violations.items():
        lines = [name for module, offset, _ in frames for name in names[(module, offset)]]
        stacks.append((kind, lines, count, sorted(scripts)))
    stacks = [("refcount" if is_refcount(kind, lines) else kind, lines, count, scripts) for kind, lines, count, scripts in stacks]
    # One report per place in the source, not one per address.
    merged = {}
    for kind, lines, count, scripts in stacks:
        ours = tuple(line for line in lines if "  src/" in line)
        entry = merged.setdefault((kind, ours or tuple(lines)), [lines, 0, set()])
        entry[1] += count
        entry[2].update(scripts)

    if selftest:
        kinds = sorted(kind for (kind, _), (lines, _, _) in merged.items() if any(SELFTEST in line for line in lines))
        others = [1 for (_, _), (lines, _, _) in merged.items() if not any(SELFTEST in line for line in lines)]
        if entries[0] == 0 or entries[1] == 0:
            print(f"FAIL self-test: the mix was marked {entries[0]} times on the main thread and {entries[1]} times on others")
            return 1
        if kinds != ["free", "malloc"]:
            print(f"FAIL self-test: the deliberate allocation in the mix was not found (found: {kinds})")
            return 1
        print(f"ok: self-test (the deliberate allocation was found{'; the run below reports the rest' if others else ''})")
        return 0

    suppressions = []
    if suppressions_path:
        with open(suppressions_path) as file:
            for line in file:
                line = line.strip()
                if line and not line.startswith("#"):
                    kind, function, reason = (part.strip() for part in line.split("|", 2))
                    suppressions.append([kind, function, reason, 0])

    left = []
    for (kind, _), (lines, count, scripts) in merged.items():
        for rule in suppressions:
            # A counted reference is judged by the line that counts it, not by a caller.
            where = [site(lines)] if kind == "refcount" else lines
            if rule[0] in ("*", kind) and any(rule[1] in line for line in where):
                rule[3] += count
                break
        else:
            left.append((count, kind, lines, sorted(scripts)))

    for count, kind, lines, scripts in sorted(left, key=lambda item: (-item[0], item[1])):
        more = f" and {len(scripts) - 6} more" if len(scripts) > 6 else ""
        print(f"FAIL {kind} in the mix, {count} times, in {', '.join(scripts[:6])}{more}")
        for line in lines[:30]:
            print(f"    {line}")
    failed = bool(left) or entries[2] > 0
    for kind, function, reason, count in suppressions:
        if count:
            print(f"suppressed: {kind} in {function}, {count} times: {reason}")
        elif all_used:
            print(f"FAIL suppression matches nothing: {kind} | {function}")
            failed = True
    if entries[0] + entries[1] == 0:
        print("FAIL the mix was never entered: nothing was checked")
        failed = True
    print(f"the mix was entered {entries[0]} times on main threads and {entries[1]} times on others")
    print(f"rt_check: {len(left)} violations (distinct stacks)")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
