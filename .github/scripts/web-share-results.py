"""Strict method receipts for the isolated website sharing/focus instrumentation."""
from collections import Counter
import re


def parse_results(output, expected):
    started, completed = Counter(), Counter()
    observed, current, counts = {}, {}, set()
    problems = []
    ended = False
    status = {"0": "passed", "-1": "error", "-2": "failed", "-3": "skipped", "-4": "assumption failed"}
    for line in output.splitlines():
        field = re.fullmatch(r"INSTRUMENTATION_STATUS: (class|test|numtests)=(.*)", line)
        if field:
            key, value = field.groups()
            if ended:
                problems.append("Status fields after terminal result")
            if key in current:
                problems.append("Duplicate status field: " + key)
            current[key] = value
            if key == "numtests":
                if value.isdigit():
                    counts.add(int(value))
                else:
                    problems.append("Invalid numtests")
        code = re.fullmatch(r"INSTRUMENTATION_STATUS_CODE: (-?\d+)", line)
        if code:
            if ended:
                problems.append("Status code after terminal result")
            if "class" in current and "test" in current:
                method = current["class"] + "#" + current["test"]
                if code[1] == "1":
                    if completed[method]:
                        problems.append("Start after completion: " + method)
                    started[method] += 1
                elif code[1] != "2":
                    if started[method] != 1 or completed[method]:
                        problems.append("Completion without one preceding start: " + method)
                    completed[method] += 1
                    result = status.get(code[1], "unknown status " + code[1])
                    if observed.get(method, "passed") == "passed":
                        observed[method] = result
            elif code[1] != "2":
                problems.append("Unpaired test status code: " + code[1])
            elif "class" in current or "test" in current:
                problems.append("Incomplete test fields in diagnostic status")
            current = {}
        if line.startswith("INSTRUMENTATION_CODE:"):
            if current:
                problems.append("Unfinished status record before terminal result")
            ended = True
    if current:
        problems.append("Unfinished status record at EOF")
    for name, actual in (("starts", started), ("completions", completed)):
        if set(actual) != set(expected) or any(count != 1 for count in actual.values()):
            problems.append(f"Expected exactly one {name} per selected method: {dict(actual)}")
    if counts != {len(expected)}:
        problems.append(f"Unexpected numtests: {sorted(counts)}")
    codes = re.findall(r"^INSTRUMENTATION_CODE: (-?\d+)$", output, re.MULTILINE)
    if codes != ["-1"]:
        problems.append("Instrumentation terminal result invalid")
    if "FAILURES!!!" in output:
        problems.append("JUnit reported assertion failures")
    if "INSTRUMENTATION_FAILED:" in output:
        problems.append("Instrumentation infrastructure failure")
    problems.extend(f"{method}: {result}" for method, result in observed.items() if result != "passed")
    return observed, problems
