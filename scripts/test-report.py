#!/usr/bin/env python3
"""Print one line per package, and every failure, from an xcodebuild result bundle.

Usage: scripts/test-report.py <bundle.xcresult> <Package>/<TestTarget>...

Exits non-zero if a test failed, or if a target that was asked for ran no tests:
xcodebuild itself can succeed without running one.
"""

import json
import subprocess
import sys


def bundles(nodes):
    """Every test bundle in the tree, by name."""
    found = {}
    for node in nodes:
        if node.get("nodeType") == "Unit test bundle":
            found[node["name"]] = node
        else:
            found.update(bundles(node.get("children", [])))
    return found


def cases(node):
    if node.get("nodeType") == "Test Case":
        return [node]
    return [case for child in node.get("children", []) for case in cases(child)]


def messages(node):
    """The failure messages under a test, also those of a parameterized test's arguments."""
    found = []
    if node.get("nodeType") == "Failure Message":
        location = node.get("sourceLocation")
        place = f"{location['filePath']}:{location['lineNumber']}: " if location else ""
        found.append(place + node["name"].replace("\n", "\n         "))
    for child in node.get("children", []):
        found += messages(child)
    return found


def main():
    path, *targets = sys.argv[1:]
    result = subprocess.run(
        ["xcrun", "xcresulttool", "get", "test-results", "tests", "--path", path],
        capture_output=True,
        text=True,
    )
    try:
        ran = bundles(json.loads(result.stdout)["testNodes"])
    except (ValueError, KeyError):
        print("FAIL no test results: the tests did not build or start")
        return 1

    failed = False
    for target in targets:
        package, name = target.split("/")
        tests = cases(ran.get(name, {}))
        failures = [test for test in tests if test.get("result") == "Failed"]
        if not tests:
            print(f"FAIL {package} — {name} ran no tests")
        elif failures or ran[name].get("result") == "Failed":
            print(f"FAIL {package} — {len(failures)} of {len(tests)} tests failed")
        else:
            print(f"ok   {package} — {len(tests)} tests")
            continue
        failed = True
        for test in failures:
            print(f"     {test.get('nodeIdentifier', test['name'])}")
            for message in messages(test):
                print(f"       {message}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
