#!/usr/bin/env python3
"""Print which of the given packages changed their public API since a commit.

Usage: scripts/changed-api.py <base commit> <package>...

scripts/test.sh tests the dependents of only these packages. Each changed source file is parsed
by the compiler, as it is now and as it was at the base, and the two sets of public declarations
are compared. Nothing is built.

- Counted: signatures with their attributes and default arguments, the cases of public enums,
  members of `public extension`s, conformances, a property's type and whether it can be set, C
  headers, and the manifest except its test targets (platforms, versions of dependencies, …).
- Not counted: bodies, the initial value of a property with a written type, comments and
  formatting, and moving a declaration to another file of the package.

When in doubt (a file or a compiler output this script cannot read) the API counts as changed.
That includes files where the compiler writes invalid JSON, as it does for some casts to
`@convention(c)` function types (four files of SimulatorFeature).

Missed: a type inferred from a non-public helper whose type changed, and a non-public property
that lowers the access of an initializer a macro generates.
"""

import json
import re
import subprocess
import sys
import tempfile
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

# Sources are decoded as Latin-1, so an index into the text is the byte offset the compiler reports.
TOKEN = re.compile(
    r"""(?P<comment>//[^\n]*|/\*.*?\*/)
      | \#+"(?:"").*?"""
    r"""(?:"")"\#+ | \#+".*?"\#+
      | \"\"\".*?\"\"\" | "(?:\\.|[^"\\\n])*"
      | \d\w*(?:\.\d\w*)? | [\w$\x80-\xff]+ | \S""",
    re.S | re.X,
)

# Declarations the compiler's output leaves out or this script does not compare.
NOT_COMPARED = {"_exported", "_modify", "operator", "precedencegroup"}

NOMINAL = {"struct_decl", "class_decl", "enum_decl", "protocol"}


class Unreadable(Exception):
    pass


def tokens(text, start=0, last=None, before=None, stop=""):
    """The code tokens from `start`: up to the one at `last`, those before `before`, or up to a
    `stop` character outside parentheses and brackets."""
    found, depth = [], 0
    for match in TOKEN.finditer(text, start):
        if (last is not None and match.start() > last) or (before is not None and match.start() >= before):
            break
        if match["comment"]:
            continue
        token = match[0]
        if depth == 0 and token in stop:
            break
        depth += (token in "([") - (token in ")]")
        found.append(token)
    return found


def kind(node):
    return node.get("_kind", "")


def attributes(node):
    return node.get("attrs", [])


def access(node):
    return next((a["access_level"] for a in attributes(node) if kind(a) == "access_control_attr"), None)


def is_public(node, by_default):
    level = access(node)
    return by_default if level is None else level in ("public", "open")


def start_of(node, declaration=None):
    """Where a declaration begins, its attributes and modifiers included."""
    ranges = [(declaration or node)["range"]] + [a["range"] for a in attributes(node) if "range" in a]
    return min(r["start"] for r in ranges)


def accessors(text, node, keyword):
    """What a property or subscript offers: `get`, `set` and their effects."""
    offered = []
    for accessor in node.get("accessors", []):
        if accessor.get("get") or accessor.get("set"):
            name = "get" if accessor.get("get") else "set"
            # A protocol's accessors have no body.
            end = accessor["body"]["range"]["start"] if "body" in accessor else accessor["range"]["end"] + 1
            effects = tokens(text, start_of(accessor), before=end)
            offered.append(" ".join([name] + [t for t in effects if t != name]))
    if not offered:
        offered = ["get"] if keyword == "let" else ["get", "set"]
    return "{ " + ", ".join(sorted(offered)) + " }"


def property_line(text, binding, node):
    start = start_of(node, binding)
    entries = binding["pattern_entries"]
    if len(entries) == 1 and kind(entries[0]["pattern"]) == "pattern_typed":
        words = tokens(text, start, last=binding["range"]["end"], stop="={")
    else:
        # The type comes from the initial value, or several properties share the line.
        words = tokens(text, start, last=binding["range"]["end"])
    keyword = next(w for w in words if w in ("let", "var"))
    words[words.index(keyword)] = "var"
    return " ".join(words) + " " + accessors(text, node, keyword)


def public_declarations(text, nodes, context="", by_default=False, hidden=frozenset()):
    """One line per public declaration, prefixed with the type it belongs to."""
    lines, binding = [], None
    for node in nodes:
        name = kind(node)
        if name == "pattern_binding_decl":
            binding = node
        elif name == "extension_decl":
            header = tokens(text, start_of(node), stop="{")
            at = header.index("extension")
            # `nonisolated` or `@MainActor` on an extension applies to its members.
            modifiers = [t for t in header[:at] if t != "public"]
            header = header[at + 1:]
            where = header[header.index("where"):] if "where" in header else []
            header = header[: len(header) - len(where)]
            extended = header[: header.index(":")] if ":" in header else header
            scope = " ".join(modifiers + ["".join(extended)] + where)
            if ":" in header and not (len(extended) == 1 and extended[0] in hidden):
                lines.append(f"extension {' '.join(header + where)}")
            lines += public_declarations(text, node.get("members", []), scope, is_public(node, False), hidden)
        elif name in ("enum_element_decl", "destructor_decl"):
            continue  # An element is part of its `enum_case_decl`.
        elif is_public(node, by_default):
            start = start_of(node)
            if name in NOMINAL:
                lines.append(f"{context} | {' '.join(tokens(text, start, stop='{'))}")
                inner = f"{context}.{node['name']['base_name']['name']}".lstrip(".")
                # Cases and requirements are as public as their type; other members are not.
                members = node.get("members", [])
                if name == "enum_decl":
                    cases = [m for m in members if kind(m) == "enum_case_decl"]
                    lines += public_declarations(text, cases, inner, True, hidden)
                    members = [m for m in members if kind(m) != "enum_case_decl"]
                lines += public_declarations(text, members, inner, name == "protocol", hidden)
            elif name == "var_decl":
                lines.append(f"{context} | {property_line(text, binding, node)}")
            elif name == "subscript_decl":
                lines.append(f"{context} | {' '.join(tokens(text, start, stop='{'))} {accessors(text, node, 'let')}")
            elif "body" in node:
                lines.append(f"{context} | {' '.join(tokens(text, start, before=node['body']['range']['start']))}")
            else:
                lines.append(f"{context} | {' '.join(tokens(text, start, last=node['range']['end']))}")
    return lines


def non_public_types(nodes):
    """Names of the types no other package sees, whose conformances do not matter."""
    names = set()
    for node in nodes:
        if kind(node) in NOMINAL and not is_public(node, False):
            names.add(node["name"]["base_name"]["name"])
    return names


def swift_api(source, scratch):
    if not source.strip():
        return []
    text = source.decode("latin-1")
    words = tokens(text)
    if NOT_COMPARED.intersection(words) or ("#", "if") in zip(words, words[1:]):
        raise Unreadable("it has `#if` or a declaration that is not compared")
    with tempfile.NamedTemporaryFile(suffix=".swift", dir=scratch) as file:
        file.write(source)
        file.flush()
        run = subprocess.run(
            ["xcrun", "swiftc", "-frontend", "-dump-parse", "-dump-ast-format", "json", "-swift-version", "6", "-parse-as-library", file.name],
            capture_output=True,
        )
    if run.returncode != 0:
        raise Unreadable("the compiler cannot parse it")
    nodes = json.loads(run.stdout)["items"]
    lines = public_declarations(text, nodes, hidden=non_public_types(nodes))
    # Guards against a compiler whose output no longer says what is public.
    if not lines and "public" in words:
        raise Unreadable("no public declaration recognized")
    return lines


def manifest(source):
    kept, depth = [], 0  # Parentheses open since a test target began.
    for token in tokens(source.decode("latin-1")):
        if depth:
            depth += (token == "(") - (token == ")")
        elif token == "(" and kept[-2:] == [".", "testTarget"]:
            del kept[-2:]
            depth = 1
        else:
            kept.append(token)
    return [" ".join(kept)]


def file_api(path, source, scratch):
    if source is None:
        return []
    if path.endswith("/Package.swift"):
        return manifest(source)
    if path.endswith(".h"):
        return [" ".join(tokens(source.decode("latin-1")))]
    return swift_api(source, scratch)


def git(*arguments):
    return subprocess.run(["git", *arguments], cwd=ROOT, capture_output=True, check=True).stdout


def changed_files(base, package):
    paths = [f"Packages/{package}/Sources", f"Packages/{package}/Package.swift"]
    # Without rename detection, so a file that moved is compared at both of its paths.
    listed = git("diff", "--name-only", "--no-renames", "-z", base, "--", *paths)
    listed += git("ls-files", "--others", "--exclude-standard", "-z", "--", *paths)
    return sorted({f for f in listed.decode().split("\0") if f.endswith((".swift", ".h"))})


def source_at(base, path):
    run = subprocess.run(["git", "show", f"{base}:{path}"], cwd=ROOT, capture_output=True)
    return run.stdout if run.returncode == 0 else None


def differences(base, package, scratch):
    """The declarations that were removed (-) and added (+)."""
    before, after = Counter(), Counter()
    jobs = []
    for path in changed_files(base, package):
        current = ROOT / path
        jobs.append((before, path, source_at(base, path)))
        jobs.append((after, path, current.read_bytes() if current.is_file() else None))

    def read(job):
        _, path, source = job
        try:
            return file_api(path, source, scratch)
        except Exception as error:
            raise Unreadable(f"{path}: {error or type(error).__name__}") from error

    with ThreadPoolExecutor() as pool:
        for (side, _, _), lines in zip(jobs, pool.map(read, jobs)):
            side.update(lines)
    return [f"- {line}" for line in (before - after)] + [f"+ {line}" for line in (after - before)]


def main():
    base, packages = sys.argv[1], sys.argv[2:]
    with tempfile.TemporaryDirectory() as scratch:
        for package in packages:
            try:
                changes = differences(base, package, scratch)
            except Unreadable as error:
                changes = [f"? {error}"]
            if changes:
                print(package)
                # For a person asking why; test.sh keeps it in a log.
                print(f"{package}:", *changes, sep="\n  ", file=sys.stderr)


if __name__ == "__main__":
    main()
