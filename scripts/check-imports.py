#!/usr/bin/env python3
"""Find imports of modules a package's manifest does not reach, directly or through the
packages it depends on.

The app and the test plan build every package into one folder, where such an import
compiles as long as something else built the module. Building the package alone fails.
Prints one line per problem and exits non-zero if there is any.
"""

import re
import sys
from pathlib import Path

# What the Composable Architecture package brings along for those who import it directly.
TCA_MODULES = {"Dependencies", "DependenciesMacros", "IdentifiedCollections", "Sharing"}

IMPORT = re.compile(
    r"^\s*(?:@\w+(?:\([^)]*\))?\s+)*"
    r"(?:(?:public|package|internal|fileprivate|private)\s+)?"
    r"import\s+(?:(?:struct|class|enum|protocol|func|var|let|typealias)\s+)?(\w+)",
    re.MULTILINE,
)


def main():
    packages = Path(__file__).resolve().parent.parent / "Packages"
    manifests = {path.parent.name: path.read_text() for path in packages.glob("*/Package.swift")}
    products = {
        name: set(re.findall(r'\.product\(\s*name:\s*"([^"]+)"', text))
        for name, text in manifests.items()
    }
    # Only modules that come from a package: a system framework needs no declaration.
    checked = set(manifests) | TCA_MODULES | set().union(*products.values())

    def reachable(package, seen):
        if package in seen:
            return set()
        seen.add(package)
        found = {package} | products[package]
        if "ComposableArchitecture" in found:
            found |= TCA_MODULES
        for dependency in re.findall(r'path:\s*"\.\./([^"]+)"', manifests[package]):
            if dependency in manifests:
                found |= reachable(dependency, seen)
        return found

    problems = 0
    for package in sorted(manifests):
        allowed = reachable(package, set())
        for folder in ("Sources", "Tests"):
            for path in sorted((packages / package / folder).rglob("*.swift")):
                for module in sorted(set(IMPORT.findall(path.read_text()))):
                    if module in checked and module not in allowed:
                        print(f"{package}: {path.relative_to(packages.parent)} imports {module}, which {package}'s Package.swift does not depend on")
                        problems += 1
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
