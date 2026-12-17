#!/usr/bin/env bash
set -euo pipefail

# Check-reporting example: a small environment preflight. Each outcome is
# reported through logshuru's check-reporting layer, the tally prints via
# report_summary, and the exit status comes from that explicit call.
#
# Usage: bash examples/checks_demo.sh [directory]
#
# The optional argument is the directory checked for writability (default:
# /tmp). Run it as a script rather than sourcing it.

usage() {
	printf 'Usage: bash %s [directory]\n' "${0##*/}" >&2
	exit 2
}
[[ $# -le 1 ]] || usage
target_dir=${1:-/tmp}

# Resolve the checkout's library without changing the working directory.
case "${BASH_SOURCE[0]}" in
*/*) script_dir=${BASH_SOURCE[0]%/*} ;;
*) script_dir=. ;;
esac
script_dir=$(CDPATH='' cd -- "$script_dir" && pwd -P)
# shellcheck source=../logshuru.sh
source "$script_dir/../logshuru.sh"

report section "Preflight demo"

if command -v jq >/dev/null 2>&1; then
	report ok "jq is available for JSON consumers" || :
else
	report warn "jq is missing; JSON consumers would fail" || :
fi

if [[ -d "$target_dir" && -w "$target_dir" ]]; then
	report ok "directory is writable: $target_dir" || :
else
	report fail "directory is missing or unwritable: $target_dir" || :
fi

if ((BASH_VERSINFO[0] > 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] >= 2))); then
	report ok "Bash ${BASH_VERSION%%(*} meets the 4.2 floor" || :
else
	report fail "Bash ${BASH_VERSINFO[0]}.${BASH_VERSINFO[1]} is older than 4.2" || :
fi

# The explicit summary call is the application's exit decision.
report_summary preflight || exit 1
