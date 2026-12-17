#!/usr/bin/env bats

# Feature tests: CLI option flags, split threshold, sanitize mode, file
# locking, and the environment doctor.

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

@test "CLI flags override the environment for one invocation" {
	LOG_LEVEL=CRITICAL run --separate-stderr bash "$LOGSHURU" --level TRACE INFO visible
	[ "$status" -eq 0 ]
	[[ "$output" == *"visible"* ]]

	LOG_LEVEL=TRACE run --separate-stderr bash "$LOGSHURU" --level CRITICAL INFO filtered
	[ "$status" -eq 0 ]
	[[ "$output" != *"filtered"* ]]

	run --separate-stderr bash "$LOGSHURU" --format json INFO json-flag
	[ "$status" -eq 0 ]
	printf '%s\n' "$output" | jq -e '.level == "INFO" and .message == "json-flag"' >/dev/null

	run --separate-stderr bash "$LOGSHURU" --color always INFO colored
	[ "$status" -eq 0 ]
	[[ "$output" == *$'\e[1;37mINFO'* ]]

	run --separate-stderr bash "$LOGSHURU" --tz UTC --format json INFO utc-flag
	[ "$status" -eq 0 ]
	printf '%s\n' "$output" | jq -e '.timestamp | test("\\+0000$|^\\d{4}-")' >/dev/null
}

@test "CLI --file appends a plain-text copy for the invocation" {
	local log_file="$BATS_TEST_TMPDIR/flag-copy.log"
	run --separate-stderr bash "$LOGSHURU" --file "$log_file" INFO flag-file-message
	[ "$status" -eq 0 ]
	[[ "$output" == *"flag-file-message"* ]]
	[[ -f "$log_file" ]]
	grep -q 'flag-file-message' "$log_file"
}

@test "CLI flags validate values with the uniform diagnostics" {
	run --separate-stderr bash "$LOGSHURU" --level BOGUS INFO message
	[ "$status" -eq 1 ]
	[ -z "$output" ]
	[[ "$stderr" == *"Error: Invalid LOG_LEVEL: BOGUS"* ]]
	[[ "$stderr" == *"Valid levels:"* ]]

	run --separate-stderr bash "$LOGSHURU" --format YAML INFO message
	[ "$status" -eq 1 ]
	[[ "$stderr" == *"Error: Invalid LOGSHURU_FORMAT: YAML"* ]]

	run --separate-stderr bash "$LOGSHURU" --color purple INFO message
	[ "$status" -eq 1 ]
	[[ "$stderr" == *"Error: Invalid LOGSHURU_COLOR: purple"* ]]
}

@test "unknown options and missing flag values fail with usage hints" {
	run --separate-stderr bash "$LOGSHURU" --bogus INFO message
	[ "$status" -eq 1 ]
	[ -z "$output" ]
	[[ "$stderr" == *"Error: Unknown option: --bogus"* ]]
	[[ "$stderr" == *"Try 'logshuru.sh --help'"* ]]

	run --separate-stderr bash "$LOGSHURU" --level
	[ "$status" -eq 1 ]
	[[ "$stderr" == *"Error: --level requires a value"* ]]
}

@test "double dash ends option parsing" {
	run --separate-stderr bash "$LOGSHURU" --level TRACE -- INFO message
	[ "$status" -eq 0 ]
	[[ "$output" == *"message"* ]]
}

@test "LOGSHURU_SPLIT_LEVEL moves the stderr cutoff" {
	export LOGSHURU_OUTPUT=split
	LOGSHURU_SPLIT_LEVEL=ERROR run --separate-stderr bash "$LOGSHURU" WARNING soft
	[ "$status" -eq 0 ]
	[[ "$output" == *"soft"* ]]
	[ -z "$stderr" ]

	LOGSHURU_SPLIT_LEVEL=ERROR run --separate-stderr bash "$LOGSHURU" ERROR hard
	[ "$status" -eq 0 ]
	[ -z "$output" ]
	[[ "$stderr" == *"hard"* ]]

	LOGSHURU_SPLIT_LEVEL=BOGUS run --separate-stderr bash "$LOGSHURU" INFO message
	[ "$status" -eq 1 ]
	[[ "$stderr" == *"Error: Invalid LOGSHURU_SPLIT_LEVEL: BOGUS"* ]]
}

@test "LOGSHURU_SANITIZE renders newlines and escapes visibly in text mode" {
	forged=$'line1\nline2\x1b[31mred\x1b[0m'
	LOGSHURU_SANITIZE=1 run --separate-stderr bash "$LOGSHURU" INFO "$forged"
	[ "$status" -eq 0 ]
	[[ "$output" == *'line1\nline2\e[31mred\e[0m'* ]]
	[[ "$output" != *$'\n'* ]]

	run --separate-stderr bash "$LOGSHURU" INFO "$forged"
	[ "$status" -eq 0 ]
	[[ "$output" == *$'\n'* ]]

	LOGSHURU_SANITIZE=1 run --separate-stderr bash "$LOGSHURU" --format json INFO "$forged"
	[ "$status" -eq 0 ]
	printf '%s\n' "$output" | jq -e '.message | test("line1\nline2.*red")' >/dev/null
}

@test "LOGSHURU_FILE_LOCK serializes concurrent appends without losing records" {
	command -v flock >/dev/null 2>&1 || skip "flock unavailable"
	local log_file="$BATS_TEST_TMPDIR/locked.log"
	for i in {1..20}; do
		LOGSHURU_FILE_LOCK=1 LOGSHURU_FILE="$log_file" bash "$LOGSHURU" INFO "writer-1 record $i" &
	done
	wait
	[ "$(grep -c 'record' "$log_file")" -eq 20 ]
}

@test "--doctor reports the environment and active settings" {
	run --separate-stderr bash "$LOGSHURU" --doctor
	[ "$status" -eq 0 ]
	[[ "$output" == *"logshuru"*"doctor"* ]]
	[[ "$output" == *"bash:"* ]]
	[[ "$output" == *"[ OK ] meets the Bash 4.2+ requirement"* ]]
	[[ "$output" == *"settings: level=PROCESS output=stdout split=WARNING format=text sanitize=0"* ]]
	[[ "$output" == *"doctor: "*" ok, "*" warnings, "*" failed; fixes applied: "*" skipped: "* ]]

	run --separate-stderr env LOGSHURU_FILE="$BATS_TEST_TMPDIR/missing-dir/log" bash "$LOGSHURU" --doctor
	[ "$status" -eq 1 ]
	[[ "$output" == *"[FAIL] log file directory is missing or unwritable"* ]]
	[[ "$output" == *"doctor: "*" failed"* ]]
}
