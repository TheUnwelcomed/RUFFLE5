#!/usr/bin/env bash
# repo-audit.sh — what this build server holds that the repository does not: tools/repo-audit.py,
# started the way the build is (the build's environment read, lowest priority: the box is shared).
# It only looks; it writes ~/ruffle5-audit/ and ~/ruffle5-audit.zip. No root. 1.000.041.
# SPDX-License-Identifier: GPL-3.0-or-later
#
#   bash tools/repo-audit.sh          then send ~/ruffle5-audit.zip
#   R5_AUDIT_BRANCH=name              the branch to compare with (default: shockwave)
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
command -v python3 >/dev/null || { echo "error: python3 is needed" >&2; exit 1; }
python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 8) else 1)' || { echo "error: python3 is older than 3.8" >&2; exit 1; }
# shellcheck source=/dev/null
[[ -f "$HOME/.cargo/env" ]] && source "$HOME/.cargo/env" 2>/dev/null
# shellcheck source=/dev/null
[[ -f "$HOME/.ruffle-radv-env" ]] && source "$HOME/.ruffle-radv-env" 2>/dev/null
NICE=(nice -n 19); command -v ionice >/dev/null 2>&1 && NICE+=(ionice -c 2 -n 7)
echo "==> looking (a few minutes on a busy box: it reads, hashes and measures; nothing is changed)"
exec "${NICE[@]}" python3 "$HERE/repo-audit.py"
