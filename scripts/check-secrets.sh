#!/usr/bin/env bash
# Scan every commit reachable from the given revisions for secrets with Betterleaks
# (https://github.com/betterleaks/betterleaks). The pre-push hook and the "Secrets"
# workflow both run this. The workflow pins a Betterleaks version and Homebrew installs the
# latest, so their rules can differ until the workflow's version is updated.
#
# The whole history is scanned (it takes well under a second), not only the new
# commits: it needs no base revision, and a secret removed by a later commit is still
# found. Detection is offline; no credential is sent anywhere to be validated.
#
# Usage: scripts/check-secrets.sh [revision...]   (default: HEAD)
# Exit:  0 clean, 1 secrets found, 2 the scan could not run or did not finish

set -uo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 2

if ! command -v betterleaks >/dev/null 2>&1; then
  echo "error: betterleaks not found. Install it with: brew install betterleaks" >&2
  exit 2
fi

[[ $# -gt 0 ]] || set -- HEAD

# The defaults and this repository's ignore file, whatever the caller's shell configures.
unset BETTERLEAKS_CONFIG BETTERLEAKS_CONFIG_TOML BETTERLEAKS_IGNORE_FILE
unset BETTERLEAKS_FINGERPRINT_HMAC_KEY BETTERLEAKS_VALIDATE BETTERLEAKS_ANALYZE

# Betterleaks 2.0.3 exits 1 for some errors too (an unknown revision), so findings get a
# code of their own.
found_code=3
found=0
failed=0
for revision in "$@"; do
  # merges: a secret typed into a conflict resolution is in no other commit's patch.
  include=merges,commit-messages
  # This reads every local tag's message, so only when a tag itself is being pushed.
  [[ $(git cat-file -t "$revision" 2>/dev/null) != tag ]] || include+=,tag-messages
  # 100 MiB is GitHub's file size limit. Betterleaks skips larger files with only a warning.
  betterleaks git . \
    --revision="$revision" \
    --include="$include" \
    --git-max-blob-mib=100 \
    --exit-code="$found_code" \
    --ignore-file=.betterleaksignore \
    --redact --no-banner --log-level=warn
  case $? in
    0) ;;
    "$found_code") found=1 ;;
    *) failed=1 ;;
  esac
done

if [[ $found -eq 1 ]]; then
  cat >&2 <<'MESSAGE'

Secrets: found (listed above, redacted).
  A real secret: revoke it if it was ever pushed, then take it out of the commit that
  added it (amend or rebase). Deleting it in a new commit leaves it in the history.
  For a tag's message, delete the tag and create it again.
  A false positive: add `betterleaks:allow` in a comment on that line before committing,
  or add the value's fingerprint to .betterleaksignore (see the comment there).
MESSAGE
fi
if [[ $failed -eq 1 ]]; then
  echo "Secrets: the scan failed or did not finish (see the error above)" >&2
  exit 2
fi
[[ $found -eq 0 ]] || exit 1
echo "Secrets: ok"
