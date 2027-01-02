#!/usr/bin/env bash
# Run package tests through the app scheme's test plan (AllPackages.xctestplan) and
# print only failures and a one-line result per package. The full log and the result
# bundle (open it in Xcode) are kept.
#
# Usage:
#   scripts/test.sh                 packages changed since origin/main (committed,
#                                   staged, unstaged or untracked), and the
#                                   packages that depend on one whose public API
#                                   changed (scripts/changed-api.py)
#   scripts/test.sh all             every package
#   scripts/test.sh GitCore AppUI   just these
#
# One xcodebuild run in the app's DerivedData rather than a `swift test` per package:
# that way the dependencies are built once, and the app build's products are reused.

set -uo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

# A folder per worktree: checks often run in several at once.
log_dir="${TMPDIR:-/tmp}/bridge-commander-check/$(basename "$PWD")"
mkdir -p "$log_dir"

missing_dependency="^error: '[^']+' is missing a dependency on "
diagnostic="^/[^:]+:[0-9]+:([0-9]+:)? (error|warning): |$missing_dependency"

all_packages() {
  for manifest in Packages/*/Package.swift; do
    basename "$(dirname "$manifest")"
  done
}

# Without rename detection, which would hide the package a file moved out of.
changed_packages() {
  {
    git diff --name-only --no-renames "$base"
    git ls-files --others --exclude-standard
  } | sed -n -E 's#^Packages/([^/]+)/.*#\1#p' | sort -u
}

# Adds every package whose manifest depends on one already in the list, until
# nothing more is added.
with_dependents() {
  local selected="$1" added=1 name
  while [[ $added -eq 1 ]]; do
    added=0
    for name in $(all_packages); do
      case " $selected " in *" $name "*) continue ;; esac
      for dep in $selected; do
        if grep -q "path: \"../$dep\"" "Packages/$name/Package.swift"; then
          selected="$selected $name"
          added=1
          break
        fi
      done
    done
  done
  echo "$selected"
}

# The packages whose tests reach into the internals of one in the list
# (`@testable import`), so any change there can break them.
with_internals_users() {
  local selected="$1" name dep
  for name in $(all_packages); do
    for dep in $1; do
      if grep -rqsE "^@testable import $dep\$" "Packages/$name/Tests"; then
        selected="$selected $name"
        break
      fi
    done
  done
  echo "$selected"
}

if [[ $# -eq 0 ]]; then
  base=$(git merge-base origin/main HEAD 2>/dev/null || echo HEAD)
  changed=$(changed_packages | tr '\n' ' ')
  # Keep only names that are still packages (a removed package has no manifest).
  existing=""
  for name in $changed; do
    [[ -f "Packages/$name/Package.swift" ]] && existing="$existing $name"
  done
  if [[ -z "${existing// /}" ]]; then
    echo "No package changed since origin/main; nothing to test (scripts/test.sh all runs every package)."
    exit 0
  fi
  # Without an answer, every changed package counts as having changed its API.
  api_changed=$(python3 scripts/changed-api.py "$base" $existing 2>"$log_dir/changed-api.log" | tr '\n' ' ') ||
    api_changed="$existing"
  echo "Public API changed: $(echo ${api_changed:-none}) (details: $log_dir/changed-api.log)"
  packages=$(echo "$(with_internals_users "$existing") $(with_dependents "$api_changed")" |
    tr ' ' '\n' | grep -v '^$' | sort -u | tr '\n' ' ')
elif [[ "$1" == "all" ]]; then
  packages=$(all_packages | tr '\n' ' ')
else
  packages="$*"
fi

only_testing=()
targets=()
for name in $packages; do
  manifest="Packages/$name/Package.swift"
  if [[ ! -f "$manifest" ]]; then
    echo "No package named $name"
    exit 1
  fi
  package_targets=$(perl -0777 -ne 'print "$1\n" while /\.testTarget\(\s*name:\s*"([^"]+)"/g' "$manifest")
  if [[ -z "$package_targets" ]]; then
    echo "skip $name (no tests)"
  fi
  for target in $package_targets; do
    only_testing+=("-only-testing:$target")
    targets+=("$name/$target")
  done
done
[[ ${#targets[@]} -eq 0 ]] && exit 0

echo "Testing:$(echo " $packages" | tr -s ' ')"
log="$log_dir/test.log"
results="$log_dir/test.xcresult"
rm -rf "$results"

# The skip flags and the build setting are explained in scripts/build.sh.
xcodebuild test \
  -project BridgeCommander.xcodeproj \
  -scheme BridgeCommander \
  -testPlan AllPackages \
  -destination 'platform=macOS' \
  -skipMacroValidation \
  -skipPackagePluginValidation \
  -resultBundlePath "$results" \
  DIAGNOSE_MISSING_TARGET_DEPENDENCIES=YES_ERROR \
  "${only_testing[@]}" >"$log" 2>&1
status=$?
# swift colours its diagnostics even into a file; strip the colours and links.
perl -pi -e 's/\e\[[0-9;]*m//g; s/\e\]8;;.*?\e\\//g' "$log"

grep -E "$diagnostic" "$log" | sort -u | head -40
python3 scripts/test-report.py "$results" "${targets[@]}"
report=$?

if [[ $status -ne 0 ]] && ! grep -qE "^/[^:]+:[0-9]+:([0-9]+:)? error: |$missing_dependency|^Test case .* failed" "$log"; then
  # Failed without a compiler error or a failed test (package resolution, a locked
  # build database, a runner that died): show the end of the log, where xcodebuild
  # says why.
  echo "--- last lines of $log"
  grep -v '^\s*$' "$log" | tail -15
fi

echo "Full log: $log"
[[ $status -eq 0 && $report -eq 0 ]]
