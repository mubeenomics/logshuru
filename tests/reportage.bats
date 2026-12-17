#!/usr/bin/env bats

# Check-reporting tests: the report/report_summary layer — aligned status
# tags, counters, summary status, count-before-filter, routing, the JSON
# status field, file copies, caller context, strict-mode exit policy, and
# the documented subshell limitation.

# Variables in child Bash command strings expand in that child, not in Bats.
# shellcheck disable=SC2016

bats_require_minimum_version 1.5.0

# shellcheck source=test_helper.bash
source "$BATS_TEST_DIRNAME/test_helper.bash"

setup() {
	LOGSHURU="$BATS_TEST_DIRNAME/../logshuru.sh"
	export LOG_LEVEL=PROCESS
	export LOGSHURU_COLOR=never
	export LOGSHURU_OUTPUT=stdout
	unset LOGSHURU_TIMESTAMP_FORMAT LOGSHURU_TZ TZDIR
	unset LOGSHURU_FILE LOGSHURU_SPLIT_LEVEL LOGSHURU_SANITIZE LOGSHURU_FILE_LOCK
	export LOGSHURU_FORMAT=text
}

@test "report renders fixed-width aligned tags and section headers" {
	run --separate-stderr bash -c '
		source "$1"
		report section "1. System"
		report ok "passing check"
		report info "advisory line"
		report warn "missing tool"
		report fail "broken requirement"
		report fixed "applied fix"
		report skip "deferred action"
	' bash "$LOGSHURU"
	[ "$status" -eq 0 ]
	local -a lines
	mapfile -t lines <<<"$output"
	[ "${#lines[@]}" -eq 8 ]
	[ "${lines[0]}" = "" ]
	[ "${lines[1]}" = "== 1. System ==" ]
	[ "${lines[2]}" = "  [ OK ] passing check" ]
	[ "${lines[3]}" = "  [INFO] advisory line" ]
	[ "${lines[4]}" = "  [WARN] missing tool" ]
	[ "${lines[5]}" = "  [FAIL] broken requirement" ]
	[ "${lines[6]}" = "  [FIX ] applied fix" ]
	[ "${lines[7]}" = "  [SKIP] deferred action" ]
}

@test "report argument handling mirrors the log contract" {
	run --separate-stderr bash -c 'source "$1"; report ok ""' bash "$LOGSHURU"
	[ "$status" -eq 0 ]
	[[ "$output" == "  [ OK ] "* ]]

	run --separate-stderr bash -c 'source "$1"; report ok' bash "$LOGSHURU"
	[ "$status" -eq 1 ]
	[ -z "$output" ]
	[[ "$stderr" == *"Error: Missing required arguments"* ]]
	[[ "$stderr" == *"Usage: report <status> <message>"* ]]

	run --separate-stderr bash -c 'source "$1"; report' bash "$LOGSHURU"
	[ "$status" -eq 1 ]
	[[ "$stderr" == *"Error: Missing required arguments"* ]]

	run --separate-stderr bash -c 'source "$1"; report BOGUS "message"' bash "$LOGSHURU"
	[ "$status" -eq 1 ]
	[ -z "$output" ]
	[[ "$stderr" == *"Error: Invalid report status: BOGUS"* ]]
	[[ "$stderr" == *"Valid statuses: ok info warn fail fixed skip section"* ]]

	run --separate-stderr bash -c 'source "$1"; report OK "case-insensitive status"' bash "$LOGSHURU"
	[ "$status" -eq 0 ]
	[[ "$output" == "  [ OK ] case-insensitive status" ]]
}

@test "report_summary prints tallies and returns 1 exactly when a check failed" {
	run --separate-stderr bash -c '
		source "$1"
		report ok "one"
		report ok "two"
		report warn "one"
		report fixed "one"
		report skip "one"
		report_summary
	' bash "$LOGSHURU"
	[ "$status" -eq 0 ]
	[[ "$output" == *"checks: 2 ok, 1 warnings, 0 failed; fixes applied: 1, skipped: 1"* ]]

	run --separate-stderr bash -c '
		source "$1"
		report ok "one"
		report fail "one"
		report_summary preflight
	' bash "$LOGSHURU"
	[ "$status" -eq 1 ]
	[[ "$output" == *"preflight: 1 ok, 0 warnings, 1 failed; fixes applied: 0, skipped: 0"* ]]
}

@test "report_summary labels must be a single nonempty argument" {
	run --separate-stderr bash -c 'source "$1"; report_summary ""' bash "$LOGSHURU"
	[ "$status" -eq 1 ]
	[ -z "$output" ]
	[[ "$stderr" == *"Error: Expected at most one nonempty label"* ]]
	[[ "$stderr" == *"Usage: report_summary [label]"* ]]

	run --separate-stderr bash -c 'source "$1"; report_summary a b' bash "$LOGSHURU"
	[ "$status" -eq 1 ]
	[[ "$stderr" == *"Error: Expected at most one nonempty label"* ]]
}

@test "counting happens before threshold filtering" {
	run --separate-stderr bash -c '
		source "$1"
		set_log_level ERROR
		report ok "hidden but counted"
		report warn "hidden but counted"
		report fail "visible and counted"
		report_summary
		echo "summary-status:$?"
	' bash "$LOGSHURU"
	[ "$status" -eq 0 ]
	[[ "$output" == *"[FAIL] visible and counted"* ]]
	[[ "$output" != *"[ OK ] hidden but counted"* ]]
	[[ "$output" != *"checks:"* ]]
	[[ "$output" == *"summary-status:1"* ]]

	run --separate-stderr bash -c '
		source "$1"
		set_log_level CRITICAL
		report fail "hidden but counted"
		echo "done"
	' bash "$LOGSHURU"
	[ "$status" -eq 0 ]
	[ "$output" = "done" ]
}

@test "split routing sends report failures to stderr and passes to stdout" {
	run --separate-stderr env LOGSHURU_OUTPUT=split bash -c '
		source "$1"
		report ok "stdout check"
		report warn "stderr check"
		report fail "stderr failure"
		report_summary
	' bash "$LOGSHURU"
	[ "$status" -eq 1 ]
	[[ "$output" == *"[ OK ] stdout check"* ]]
	[[ "$output" == *"checks: 1 ok, 1 warnings, 1 failed; fixes applied: 0, skipped: 0"* ]]
	[[ "$output" != *"failure"* ]]
	[[ "$output" != *"stderr check"* ]]
	[[ "$stderr" == *"[WARN] stderr check"* ]]
	[[ "$stderr" == *"[FAIL] stderr failure"* ]]
}

@test "LOGSHURU_OUTPUT=stderr keeps report records off application stdout" {
	run --separate-stderr env LOGSHURU_OUTPUT=stderr bash -c '
		source "$1"
		report ok "stderr record"
		report_summary
	' bash "$LOGSHURU"
	[ "$status" -eq 0 ]
	[ -z "$output" ]
	[[ "$stderr" == *"[ OK ] stderr record"* ]]
	[[ "$stderr" == *"checks: 1 ok"* ]]
}

@test "JSON report records add the status field with mapped severity" {
	run --separate-stderr env LOGSHURU_FORMAT=json bash -c '
		source "$1"
		report section "1. System"
		report ok "architecture ok"
		report fixed "converted"
		report warn "advisory"
		report fail "missing binary"
		report skip "deferred"
		report_summary
	' bash "$LOGSHURU"
	[ "$status" -eq 1 ]
	printf '%s\n' "$output" | jq -s -e '
		length == 7 and
		(.[0].status == "section" and .[0].level == "INFO") and
		(.[1].status == "ok" and .[1].level == "SUCCESS") and
		(.[2].status == "fixed" and .[2].level == "SUCCESS") and
		(.[3].status == "warn" and .[3].level == "WARNING") and
		(.[4].status == "fail" and .[4].level == "ERROR") and
		(.[5].status == "skip" and .[5].level == "INFO") and
		(.[6].status == "summary" and .[6].level == "INFO") and
		(.[6].message == "checks: 1 ok, 1 warnings, 1 failed; fixes applied: 1, skipped: 1")
	' >/dev/null
}

@test "report records carry the application caller context like log records" {
	local script="$BATS_TEST_TMPDIR/report-caller.sh"
	cat >"$script" <<'SCRIPT'
#!/usr/bin/env bash
set -euo pipefail
source "$1"
run_checks() {
	report ok "context check"
}
run_checks
SCRIPT
	run --separate-stderr env LOGSHURU_FORMAT=json bash "$script" "$LOGSHURU"
	[ "$status" -eq 0 ]
	printf '%s\n' "$output" | jq -e '.file == "report-caller.sh" and .function == "run_checks" and .line == 5' >/dev/null
}

@test "report records duplicate to the log file in text and JSON formats" {
	local log_file="$BATS_TEST_TMPDIR/report-copy.log"
	LOGSHURU_FILE="$log_file" bash -c '
		source "$1"
		report section "1. System"
		report ok "architecture ok"
		report_summary preflight >/dev/null
	' bash "$LOGSHURU"
	grep -q '^== 1. System ==$' "$log_file"
	grep -q '^  \[ OK \] architecture ok$' "$log_file"
	grep -q '^preflight: 1 ok, 0 warnings, 0 failed; fixes applied: 0, skipped: 0$' "$log_file"

	local json_file="$BATS_TEST_TMPDIR/report-copy.jsonl"
	LOGSHURU_FORMAT=json LOGSHURU_FILE="$json_file" bash -c '
		source "$1"
		report fail "missing binary"
	' bash "$LOGSHURU"
	jq -e 'select(.status == "fail") | .level == "ERROR"' "$json_file" >/dev/null
}

@test "report lines color only the tag and keep file copies plain" {
	local log_file="$BATS_TEST_TMPDIR/color-copy.log"
	run --separate-stderr env LOGSHURU_COLOR=always LOGSHURU_FILE="$log_file" bash -c '
		source "$1"
		report ok "colored tag"
		report section "colored header"
	' bash "$LOGSHURU"
	[ "$status" -eq 0 ]
	[[ "$output" == *$'\e[1;32m OK \e[0m'* ]]
	[[ "$output" == *$'\n\e[1;37m== colored header ==\e[0m' ]]
	grep -q '^  \[ OK \] colored tag$' "$log_file"
	grep -q '^== colored header ==$' "$log_file"
}

@test "strict-mode scripts keep running after failed checks and drive their exit from report_summary" {
	run --separate-stderr bash -euo pipefail -c '
		source "$1"
		report fail "check failed"
		report_summary || exit 7
		echo "unreachable"
	' bash "$LOGSHURU"
	[ "$status" -eq 7 ]
	[[ "$output" == *"[FAIL] check failed"* ]]
	[[ "$output" != *"unreachable"* ]]

	run --separate-stderr bash -euo pipefail -c '
		source "$1"
		report ok "fine"
		report_summary && echo "ready"
	' bash "$LOGSHURU"
	[ "$status" -eq 0 ]
	[[ "$output" == *"ready"* ]]
}

@test "report calls after failed initialization report unavailability like the logger" {
	LOG_LEVEL=BOGUS run --separate-stderr bash -c '
		source "$1" || true
		report ok "must not emit"
		report_summary
	' bash "$LOGSHURU"
	[ "$status" -eq 1 ]
	[ -z "$output" ]
	[[ "$stderr" == *"Error: Invalid LOG_LEVEL: BOGUS"* ]]
	[[ "$stderr" == *"Error: logshuru initialization failed; logging is unavailable"* ]]
}

@test "report calls in command substitution do not change the parent tally" {
	run --separate-stderr bash -c '
		source "$1"
		result=$(report ok "counted only in the subshell")
		report_summary
	' bash "$LOGSHURU"
	[ "$status" -eq 0 ]
	[ "$output" = "checks: 0 ok, 0 warnings, 0 failed; fixes applied: 0, skipped: 0" ]
}

@test "a fresh source resets the counters" {
	run --separate-stderr bash -c '
		source "$1"
		report ok "counted"
		source "$1"
		report_summary
	' bash "$LOGSHURU"
	[ "$status" -eq 0 ]
	[[ "$output" == *"checks: 0 ok, 0 warnings, 0 failed; fixes applied: 0, skipped: 0"* ]]
}

@test "doctor output is report records with statuses and a summary" {
	run --separate-stderr env LOGSHURU_FORMAT=json bash "$LOGSHURU" --doctor
	[ "$status" -eq 0 ]
	printf '%s\n' "$output" | jq -s -e '
		length > 4 and
		([.[] | .status] | index("ok") != null) and
		([.[] | .status] | index("summary") != null) and
		([.[] | .file] | all(. == "cli")) and
		(all(.level == "INFO" or .level == "SUCCESS" or .level == "WARNING" or .level == "ERROR"))
	' >/dev/null
}
