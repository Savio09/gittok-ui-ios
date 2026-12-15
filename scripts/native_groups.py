"""Disjoint simulator groups. New test suites stay in the general browse run."""
from collections import defaultdict
from pathlib import Path
import re
import sys


# Keep each XCTestCase together so its fixture setup and teardown stay local.
# A December CI run spent ~19 min in preview accessibility alone and ~19 min
# in walkthrough composition. Balance by measured time, not number of cases.
SUITES = {
    "preview": ("PreviewProvenanceAccessibilityUITests", "NativePolishUITests", "GitTokUITests"),
    "library": ("ProfilePersonalizationUITests", "StoryboardUITests",
                "SourceOverviewAccessibilityUITests", "SourceTraceUITests"),
    "composition": ("WalkthroughCompositionUITests",),
    "actions": ("WalkthroughCheckUITests", "WalkthroughCreateUITests", "WalkthroughResumeUITests"),
}


def selectors(group):
    if group == "all":
        return []
    if group == "browse":
        # Negative selection keeps the iOS core target and unassigned suites.
        return [f"-skip-testing:GitTokUITests/{suite}" for suites in SUITES.values() for suite in suites]
    if group in ("discovery", "walkthrough"):
        # Preserve the two original local commands for whole-group reproduction.
        mode = "skip" if group == "discovery" else "only"
        return [f"-{mode}-testing:GitTokUITests/{suite}"
                for suite in SUITES["composition"] + SUITES["actions"]]
    if group not in SUITES:
        raise ValueError(f"Unknown GITTOK_NATIVE_GROUP: {group}")
    return [f"-only-testing:GitTokUITests/{suite}" for suite in SUITES[group]]


def timing(log):
    durations = defaultdict(list)
    cases = []
    pattern = re.compile(r"Test Case '-\[(\w+\.\w+) (\w+)\]' (?:passed|failed) \(([0-9.]+) seconds")
    # Some hosted launches spend over a minute here before XCTest even
    # attaches. Surface that delay separately from the full test duration.
    launch = re.compile(r"^\s*t =\s*([0-9.]+)s\s+(Launch dev\.gittok\.ios|Setting up automation session)\s*$")
    started = first_launch = None
    with Path(log).open(errors="replace") as lines:
        for line in lines:
            if match := pattern.search(line):
                suite, method, seconds = match.groups()
                durations[suite].append(float(seconds))
                cases.append((float(seconds), suite, method))
            if first_launch is None:
                if "Test Case '" in line:
                    started = None
                elif event := launch.match(line):
                    when, label = event.groups()
                    if label.startswith("Launch"):
                        started = float(when)
                    elif started is not None:
                        first_launch = float(when) - started
    print("### Simulator test time\n\nSuite | Cases | Seconds\n---|---:|---:")
    for suite, times in sorted(durations.items(), key=lambda row: -sum(row[1])):
        print(f"{suite} | {len(times)} | {sum(times):.1f}")
    if first_launch is not None:
        print(f"\nFirst app launch to automation setup took {first_launch:.1f} seconds.")
    if cases:
        print("\nSlowest tests | Seconds\n---|---:")
        for seconds, suite, method in sorted(cases, reverse=True)[:5]:
            print(f"`{suite}.{method}` | {seconds:.1f}")


if __name__ == "__main__":
    if sys.argv[1] == "--timing":
        timing(sys.argv[2])
    else:
        for selector in selectors(sys.argv[1]):
            print(selector)
