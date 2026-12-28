#!/usr/bin/env bash
# Scan every commit reachable from the given revisions for secrets with Betterleaks
# (https://github.com/betterleaks/betterleaks). The pre-push hook and the "Secrets"
# workflow both run this, so a push the hook lets through also passes on GitHub.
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

result=0
for revision in "$@"; do
  # merges: a secret typed into a conflict resolution is in no other commit's patch.
  betterleaks git . \
    --revision="$revision" \
    --include=merges,commit-messages \
    --ignore-file=.betterleaksignore \
    --redact --no-banner --log-level=warn
  status=$?
  [[ $status -le $result ]] || result=$status
done

case $result in
  0) echo "Secrets: ok" ;;
  1)
    cat >&2 <<'MESSAGE'

Secrets: found (listed above, redacted).
  A real secret: revoke it if it was ever pushed, then take it out of the commit that
  added it (amend or rebase). Deleting it in a new commit leaves it in the history.
  A false positive: add `betterleaks:allow` in a comment on that line before committing,
  or add the value's fingerprint to .betterleaksignore (see the comment there).
MESSAGE
    ;;
  *) echo "Secrets: the scan failed or did not finish (exit $result)" >&2 ;;
esac
exit "$result"
