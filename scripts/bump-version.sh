#!/usr/bin/env bash
# Set MARKETING_VERSION (Debug and Release) and commit "chore: bump version to X".
#
# Versions are YYYY.M.PATCH: the year, the month without a leading zero, and a patch number that
# starts at 0 each month.
#
# Usage: scripts/bump-version.sh [YYYY.M.PATCH]
#   Without a version, takes the next one for today: the first of a month is 2027.1.0, then 2027.1.1.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

pbxproj=BridgeCommander.xcodeproj/project.pbxproj

current=$(sed -n -E 's/^[[:space:]]*MARKETING_VERSION = ([0-9.]+);/\1/p' "$pbxproj" | sort -u)
if [[ $(echo "$current" | wc -l) -ne 1 ]]; then
  echo "Debug and Release disagree on MARKETING_VERSION:" $current >&2
  exit 1
fi

if [[ $# -ge 1 ]]; then
  version="$1"
else
  IFS=. read -r year month patch <<<"$current"
  read -r this_year this_month <<<"$(date '+%Y %-m')"
  # A version set ahead of its month keeps counting from there; going back to today would lower it.
  if (( year * 12 + month >= this_year * 12 + this_month )); then
    version="$year.$month.$((patch + 1))"
  else
    version="$this_year.$this_month.0"
  fi
fi

if [[ ! "$version" =~ ^20[0-9][0-9]\.([1-9]|1[0-2])\.(0|[1-9][0-9]*)$ ]]; then
  echo "Not a version: $version (expected YYYY.M.PATCH, such as 2027.1.0)" >&2
  exit 1
fi
if [[ "$version" == "$current" ]]; then
  echo "Already at $version" >&2
  exit 1
fi
# Sparkle offers an update only when its version is higher than the installed one.
if [[ $(printf '%s\n' "$current" "$version" | sort -V | tail -n 1) != "$version" ]]; then
  echo "$version is lower than the current $current; installed copies would never be offered it." >&2
  exit 1
fi
if [[ -n $(git status --porcelain --untracked-files=no) ]]; then
  echo "The working tree has changes; commit or stash them first, so the bump commit holds only the version." >&2
  exit 1
fi

branch=$(git rev-parse --abbrev-ref HEAD)
if [[ "$branch" != "main" ]]; then
  echo "warning: on $branch, not main; version bumps go straight to main" >&2
fi

sed -i '' -E "s/^([[:space:]]*MARKETING_VERSION = )$current;/\1$version;/" "$pbxproj"
if [[ $(grep -c "MARKETING_VERSION = $version;" "$pbxproj") -ne 2 ]]; then
  echo "Expected two MARKETING_VERSION lines set to $version; check $pbxproj" >&2
  exit 1
fi

git commit -q -m "chore: bump version to $version" -- "$pbxproj"
echo "$current -> $version, committed on $branch."
echo "Next: git push, then make release && make publish (RELEASE.md)."
