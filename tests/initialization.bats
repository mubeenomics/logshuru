#!/usr/bin/env bats

# Regression tests for initialization semantics: transactional settings commit,
# TZDIR anchoring, locale-safe level matching, and failure diagnostics.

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
	unset LOGSHURU_FILE
	export LOGSHURU_FORMAT=text
}

@test "a failed re-source preserves previously committed settings and API" {
	run --separate-stderr bash -euo pipefail -c '
		LOG_LEVEL=DEBUG source "$1"
		[[ "$(get_log_level)" == DEBUG ]]
		if LOG_LEVEL=INVALID source "$1"; then exit 99; fi
		[[ "$(get_log_level)" == DEBUG ]]
		set_log_level ERROR
		[[ "$(get_log_level)" == ERROR ]]
		log ERROR still-working
	' bash "$LOGSHURU"
	[ "$status" -eq 0 ]
	[[ "$output" == *"still-working"* ]]
	[[ "$stderr" == *"Error: Invalid LOG_LEVEL: INVALID"* ]]
	[[ "$stderr" == *"Valid levels:"* ]]
}

@test "a failed first source keeps the public API defined with a clear diagnostic" {
	LOG_LEVEL=INVALID run --separate-stderr bash -euo pipefail -c '
		if source "$1"; then exit 99; fi
		if log INFO nope; then exit 99; fi
		if set_log_level DEBUG; then exit 99; fi
		if get_log_level; then exit 99; fi
		printf handled
	' bash "$LOGSHURU"
	[ "$status" -eq 0 ]
	[[ "$output" == "handled" ]]
	[[ "$stderr" == *"Error: Invalid LOG_LEVEL: INVALID"* ]]
	[[ "$stderr" == *"initialization failed"* ]]
}

@test "initialization failures use the uniform Error diagnostic shape" {
	for setting in LOGSHURU_COLOR LOGSHURU_OUTPUT LOGSHURU_FORMAT; do
		run --separate-stderr env "$setting=INVALID" bash -c \
			'source "$1" || exit; printf unreachable' bash "$LOGSHURU"
		[ "$status" -eq 1 ]
		[[ "$stderr" == *"Error: Invalid $setting: INVALID"* ]]
		[[ "$stderr" == *"Valid "* ]]
	done
}

@test "relative TZDIR is anchored so a later cd cannot switch timezones" {
	[[ -f /usr/share/zoneinfo/Asia/Kolkata ]] || skip "Asia/Kolkata zoneinfo unavailable"
	run --separate-stderr bash -euo pipefail -c '
		cd "$2" || exit 1
		mkdir -p zoneinfo/Asia sub
		cp /usr/share/zoneinfo/Asia/Kolkata zoneinfo/Asia/Kolkata
		TZDIR=zoneinfo LOGSHURU_TZ=Asia/Kolkata LOGSHURU_TIMESTAMP_FORMAT="%H:%M:%S %z" source "$1"
		log INFO in-zone
		cd sub
		log INFO after-cd
	' bash "$LOGSHURU" "$BATS_TEST_TMPDIR"
	[ "$status" -eq 0 ]
	[ -z "$stderr" ]
	[ "$(printf '%s\n' "$output" | grep -c '+0530')" -eq 2 ]
}

@test "level matching survives locales with special case mappings" {
	locale -a 2>/dev/null | grep -qiE '^tr_TR\.utf-?8$' || skip "tr_TR.UTF-8 locale unavailable"
	run --separate-stderr bash -c '
		export LC_ALL=tr_TR.UTF-8
		source "$1"
		log info lower
		set_log_level debug
		[[ "$(get_log_level)" == DEBUG ]]
	' bash "$LOGSHURU"
	[ "$status" -eq 0 ]
	[[ "$output" == *"DEBUG"* ]]
	[ -z "$stderr" ]
}

@test "help renders the script name literally without interpreting escapes" {
	local esc_dir="$BATS_TEST_TMPDIR/esc" esc_name='weird\e[31mname'
	mkdir -p "$esc_dir"
	cp "$LOGSHURU" "$esc_dir/$esc_name"
	run --separate-stderr bash "$esc_dir/$esc_name" --help
	[ "$status" -eq 0 ]
	[[ "$output" == *"${esc_name}"* ]]
	[[ "$output" != *$'\e[31m'* ]]
	[ -z "$stderr" ]
}

@test "stream write failures carry an explicit diagnostic naming stdout" {
	run --separate-stderr bash -euo pipefail -c '
		source "$1"
		if log INFO "cannot write" >&-; then exit 99; fi
		printf handled
	' bash "$LOGSHURU"
	[ "$status" -eq 0 ]
	[[ "$output" == "handled" ]]
	[[ "$stderr" == *"Error: Failed to write log record to stdout"* ]]
}

@test "file diagnostics keep their shape when the sink is a directory" {
	run --separate-stderr bash -c '
		LOGSHURU_FILE="$2" source "$1"
		if log INFO sink; then exit 99; fi
		printf handled
	' bash "$LOGSHURU" "$BATS_TEST_TMPDIR"
	[ "$status" -eq 0 ]
	[[ "$stderr" == *"Error: Log file is not a regular file: $BATS_TEST_TMPDIR"* ]]
}
