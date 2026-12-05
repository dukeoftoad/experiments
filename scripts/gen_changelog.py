#!/usr/bin/env python3
"""The changelog git-cliff used to build, from plain git.

git-cliff reads repositories through libgit2, which cannot open the
SHA-256 object format this repository uses, so the release pipeline
builds the same grouped list straight from `git log` instead: the same
conventional-commit parsing, the same groups in the same order, the
same skips, as cliff.toml had them.
"""

import argparse
import re
import subprocess
import sys
from pathlib import Path

# cliff.toml's commit_parsers, in their order. Group names keep the
# numbered prefix cliff.toml sorts them with, stripped on output.
SKIP_PATTERNS = [
    re.compile(r"^New translations"),
    re.compile(r"^Update source file"),
    re.compile(r"^Merge"),
    re.compile(r"^v\d+"),
    re.compile(r"^chore: update VirusTotal"),
]

GROUPS = [
    (re.compile(r"^feat"), "New Features"),
    (re.compile(r"^fix"), "Bug Fixes"),
    (re.compile(r"^perf"), "Performance"),
    (re.compile(r"^refactor"), "Refactoring"),
    (re.compile(r"^doc"), "Documentation"),
    (re.compile(r"^style"), "Styling"),
    (re.compile(r"^test"), "Testing"),
    (re.compile(r"^chore\(deps\)"), "Dependencies"),
    (re.compile(r"^chore\(l10n\)"), None),
    (re.compile(r"^chore|^ci"), "Chores"),
]

# git-conventional's types; anything else is not conventional and
# filter_unconventional dropped it.
CONVENTIONAL = re.compile(
    r"^(feat|fix|perf|refactor|docs|style|test|build|ci|chore|revert)"
    r"(\([^)]*\))?(!)?: (.+)$"
)

CHORE_DEPS = re.compile(r"^chore\(deps\)")
CHORE_L10N = re.compile(r"^chore\(l10n\)")


def run(*args: str) -> str:
    result = subprocess.run(
        args,
        capture_output=True,
        text=True,
        check=False,
    )
    if result.returncode != 0:
        return ""
    return result.stdout.strip()


def resolve_ref(tag: str) -> str:
    """The tag's commit when it exists, else where the checkout stands."""
    if tag:
        sha = run("git", "rev-parse", "-q", "--verify", f"refs/tags/{tag}")
        if sha:
            return sha
    return run("git", "rev-parse", "HEAD")


def previous_tag_of(ref: str) -> str:
    """The tag before [ref], as the release body's own lookup finds it."""
    describe = run("git", "describe", "--tags", "--abbrev=0", f"{ref}^")
    return describe if describe else ""


def group_of(subject: str) -> "str | None":
    """The group cliff.toml's parsers put [subject] in, or None to skip.

    A subject that skips leaves the list entirely; one that matches no
    group parser was kept by cliff but rendered under no group, so it
    never showed up either.
    """
    for pattern in SKIP_PATTERNS:
        if pattern.match(subject):
            return None
    match = CONVENTIONAL.match(subject)
    if match is None:
        return None
    if CHORE_DEPS.match(subject):
        return "Dependencies"
    if CHORE_L10N.match(subject):
        return None
    for pattern, group in GROUPS:
        if pattern.match(subject):
            return group
    return None


def lines_for(ref: str, previous: str) -> "dict[str, list[str]]":
    subjects = run(
        "git",
        "log",
        "--format=%s",
        f"{previous}..{ref}" if previous else ref,
    )
    grouped: dict[str, list[str]] = {}
    for subject in subjects.splitlines():
        subject = subject.strip()
        if not subject:
            continue
        group = group_of(subject)
        if group is None:
            continue
        match = CONVENTIONAL.match(subject)
        scope = match.group(2)
        scope = scope[1:-1] if scope else ""
        message = match.group(4)
        message = message[:1].upper() + message[1:]
        item = f"- **{scope}**: {message}" if scope else f"- {message}"
        grouped.setdefault(group, []).append(item)
    return grouped


GROUP_ORDER = [
    "New Features",
    "Bug Fixes",
    "Performance",
    "Refactoring",
    "Documentation",
    "Styling",
    "Testing",
    "Dependencies",
    "Chores",
]


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--tag",
        default="",
        help="the release tag; where the checkout stands when unknown",
    )
    parser.add_argument("--output", required=True)
    args = parser.parse_args()

    ref = resolve_ref(args.tag)
    if not ref:
        print("gen_changelog: no commit to read", file=sys.stderr)
        return 1
    previous = previous_tag_of(ref)
    grouped = lines_for(ref, previous)

    parts = []
    for group in GROUP_ORDER:
        items = grouped.get(group)
        if not items:
            continue
        parts.append(f"### {group}")
        parts.extend(items)
    Path(args.output).write_text("\n".join(parts) + "\n", encoding="utf-8")
    return 0


if __name__ == "__main__":
    sys.exit(main())
