#!/usr/bin/env bash

# Global associative arrays require declare -g (introduced in Bash 4.2).
if ((BASH_VERSINFO[0] < 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] < 2))); then
	printf 'Error: logshuru requires Bash 4.2 or later\n' >&2
	if [[ "${BASH_SOURCE[0]}" != "$0" ]]; then
		return 1
	else
		exit 1
	fi
fi

# Internal state and helpers use a reserved project namespace.
_logshuru_version="2.3.0-dev"
_logshuru_default_log_level="PROCESS"

# The ordered level names are the single source for the valid-level list and
# the severity table, so the two can never drift apart. Building both in one
# explicit loop also keeps the list independent of the caller's IFS.
declare -ga _logshuru_level_order
_logshuru_level_order=(TRACE DEBUG PROCESS INFO SUCCESS WARNING ERROR CRITICAL)
declare -gA _logshuru_levels
_logshuru_levels=()
_logshuru_valid_levels=''
_logshuru_severity=0
for _logshuru_entry in "${_logshuru_level_order[@]}"; do
	_logshuru_levels[$_logshuru_entry]=$_logshuru_severity
	_logshuru_valid_levels+="$_logshuru_entry "
	_logshuru_severity=$((_logshuru_severity + 1))
done
_logshuru_valid_levels=${_logshuru_valid_levels% }
unset _logshuru_entry _logshuru_severity

# Check-reporting statuses (public: report and report_summary). The ordered
# array is the single source for the valid-status list, mirroring the level
# table above. Per-status severity, tag, and color resolve at emission; the
# counters are runtime tallies, deliberately outside the settings transaction,
# and a fresh source starts them at zero.
declare -ga _logshuru_report_order
_logshuru_report_order=(ok info warn fail fixed skip section)
declare -gA _logshuru_report_counts
_logshuru_report_counts=()
_logshuru_valid_report_statuses=''
for _logshuru_entry in "${_logshuru_report_order[@]}"; do
	_logshuru_valid_report_statuses+="$_logshuru_entry "
done
_logshuru_valid_report_statuses=${_logshuru_valid_report_statuses% }
unset _logshuru_entry

# ANSI color definitions
# Separate declaration from assignment for Bash 4.2's function-sourcing behavior.
declare -gA _logshuru_colors
_logshuru_colors=(
	["RED_B"]='\e[1;31m'    # Bold Red
	["BLUE_B"]='\e[1;34m'   # Bold Blue
	["CYAN"]='\e[0;36m'     # Cyan (normal weight)
	["CYAN_B"]='\e[1;36m'   # Bold Cyan
	["GREEN"]='\e[0;32m'    # Green (normal weight)
	["GREEN_B"]='\e[1;32m'  # Bold Green
	["WHITE_B"]='\e[1;37m'  # Bold White
	["YELLOW_B"]='\e[1;33m' # Bold Yellow
	["PURPLE"]='\e[1;35m'   # Bold Purple/Magenta
	["RBWT"]='\e[1;41m'     # Bold text with Red background (White text)
	["END"]='\e[0m'         # Reset/End formatting
)

# Public entry points skip their own wrapper frame when capturing context.
_logshuru_public_frame=2

# True once settings have validated and committed. Preserved across a
# re-source, so a failed re-source keeps earlier committed state usable.
_logshuru_ready=${_logshuru_ready:-false}

# Locale-independent case conversion. Folding with the caller's locale can
# reject valid level names (e.g. tr_TR maps lowercase i to a dotted capital I).
_logshuru_upper() {
	local LC_ALL=C
	printf '%s' "${1^^}"
}
_logshuru_lower() {
	local LC_ALL=C
	printf '%s' "${1,,}"
}

# Uniform configuration-failure diagnostic: error-first, then the valid
# choices, matching the shape of the runtime call diagnostics.
_logshuru_setting_error() {
	if [[ -n "${2:-}" ]]; then
		printf 'Error: %s\n%s\n' "$1" "$2" >&2
	else
		printf 'Error: %s\n' "$1" >&2
	fi
}

# Validate and commit every setting as one transaction. A failed (re-)source
# must not leave half-updated state: every value is checked before anything
# is committed, so previously committed settings stay exactly as they were.
# NAME=value arguments override the environment; the CLI uses them for its
# option flags.
_logshuru_apply_settings() {
	local -A overrides
	overrides=()
	local override
	for override in "$@"; do
		overrides[${override%%=*}]=${override#*=}
	done

	local level=${overrides[LOG_LEVEL]:-${LOG_LEVEL:-$_logshuru_default_log_level}}
	local level_input=$level
	level=$(_logshuru_upper "$level")
	if [[ -z "${_logshuru_levels[$level]:-}" ]]; then
		_logshuru_setting_error "Invalid LOG_LEVEL: $level_input" "Valid levels: $_logshuru_valid_levels"
		return 1
	fi

	local color_mode=${overrides[LOGSHURU_COLOR]:-${LOGSHURU_COLOR:-auto}}
	local color_mode_input=$color_mode
	color_mode=$(_logshuru_lower "$color_mode")
	case "$color_mode" in
	auto | always | never) ;;
	*)
		_logshuru_setting_error "Invalid LOGSHURU_COLOR: $color_mode_input" "Valid modes: auto always never"
		return 1
		;;
	esac

	local output_mode=${overrides[LOGSHURU_OUTPUT]:-${LOGSHURU_OUTPUT:-stdout}}
	local output_mode_input=$output_mode
	output_mode=$(_logshuru_lower "$output_mode")
	case "$output_mode" in
	stdout | stderr | split) ;;
	*)
		_logshuru_setting_error "Invalid LOGSHURU_OUTPUT: $output_mode_input" "Valid modes: stdout stderr split"
		return 1
		;;
	esac

	local split_level=${overrides[LOGSHURU_SPLIT_LEVEL]:-${LOGSHURU_SPLIT_LEVEL:-WARNING}}
	local split_level_input=$split_level
	split_level=$(_logshuru_upper "$split_level")
	if [[ -z "${_logshuru_levels[$split_level]:-}" ]]; then
		_logshuru_setting_error "Invalid LOGSHURU_SPLIT_LEVEL: $split_level_input" "Valid levels: $_logshuru_valid_levels"
		return 1
	fi

	local timezone=${overrides[LOGSHURU_TZ]:-${LOGSHURU_TZ:-}}
	local timezone_input=$timezone
	# Anchor a relative zoneinfo directory at initialization, mirroring the
	# LOGSHURU_FILE anchoring below: a later cd would otherwise make the
	# resolver silently fall back to UTC at emission time.
	local zoneinfo_dir=${TZDIR:-/usr/share/zoneinfo}
	case "$zoneinfo_dir" in
	"") zoneinfo_dir=/usr/share/zoneinfo ;;
	/*) ;;
	*) zoneinfo_dir="$PWD/$zoneinfo_dir" ;;
	esac
	if [[ -n "$timezone" && "$timezone" != UTC ]] &&
		[[ ! "$timezone" =~ ^[A-Za-z0-9_+-]+(/[A-Za-z0-9_+-]+)*$ ||
			! -f "$zoneinfo_dir/$timezone" ]]; then
		_logshuru_setting_error "Invalid LOGSHURU_TZ: $timezone_input" "Use UTC or an installed IANA timezone name."
		return 1
	fi

	local file=${overrides[LOGSHURU_FILE]:-${LOGSHURU_FILE:-}}
	case "$file" in
	"" | /*) ;;
	*) file="$PWD/$file" ;;
	esac

	local file_lock=${overrides[LOGSHURU_FILE_LOCK]:-${LOGSHURU_FILE_LOCK:-0}}
	case "$file_lock" in
	1 | true) file_lock=1 ;;
	"" | 0 | false) file_lock=0 ;;
	*)
		_logshuru_setting_error "Invalid LOGSHURU_FILE_LOCK: $file_lock" "Valid values: 0 1"
		return 1
		;;
	esac

	local format=${overrides[LOGSHURU_FORMAT]:-${LOGSHURU_FORMAT:-text}}
	local format_input=$format
	format=$(_logshuru_lower "$format")
	case "$format" in
	text | json) ;;
	*)
		_logshuru_setting_error "Invalid LOGSHURU_FORMAT: $format_input" "Valid formats: text json"
		return 1
		;;
	esac

	local sanitize=${overrides[LOGSHURU_SANITIZE]:-${LOGSHURU_SANITIZE:-0}}
	case "$sanitize" in
	1 | true) sanitize=1 ;;
	"" | 0 | false) sanitize=0 ;;
	*)
		_logshuru_setting_error "Invalid LOGSHURU_SANITIZE: $sanitize" "Valid values: 0 1"
		return 1
		;;
	esac

	# Commit only after every check has passed.
	_logshuru_current_log_level=$level
	_logshuru_color_mode=$color_mode
	_logshuru_output_mode=$output_mode
	_logshuru_split_level=$split_level
	_logshuru_timestamp_format=${LOGSHURU_TIMESTAMP_FORMAT:-'%F %T.%3N'}
	_logshuru_timezone=$timezone
	_logshuru_zoneinfo_dir=$zoneinfo_dir
	_logshuru_file=$file
	_logshuru_file_lock=$file_lock
	_logshuru_format=$format
	_logshuru_sanitize=$sanitize
	_logshuru_ready=true
	return 0
}

# Resolved lazily on the first emitted record, so sourcing never runs date.
_logshuru_date_cmd=''

# BSD date (macOS) lacks %N; prefer GNU gdate when date works without it.
# A failing probe never switches commands, so real date failures still surface.
_logshuru_resolve_date_cmd() {
	[[ -n "$_logshuru_date_cmd" ]] && return 0
	local probe
	if probe=$(date +%3N 2>/dev/null); then
		if [[ "$probe" =~ ^[0-9]{3}$ ]]; then
			_logshuru_date_cmd='date'
		elif command -v gdate >/dev/null 2>&1; then
			_logshuru_date_cmd='gdate'
		else
			_logshuru_date_cmd='date'
		fi
	fi
	return 0
}

# Explicit overrides apply only to date, leaving the caller's TZ unchanged.
_logshuru_timestamp() {
	local date_cmd=${_logshuru_date_cmd:-date}
	case "$_logshuru_timezone" in
	UTC) TZ=UTC0 "$date_cmd" +"$_logshuru_timestamp_format" ;;
	"") "$date_cmd" +"$_logshuru_timestamp_format" ;;
	*) TZDIR="$_logshuru_zoneinfo_dir" TZ=":$_logshuru_timezone" "$date_cmd" +"$_logshuru_timestamp_format" ;;
	esac
}

# Detect the actual destination at emission time, including per-call redirection.
_logshuru_color_enabled() {
	case "$_logshuru_color_mode" in
	always) return 0 ;;
	never) return 1 ;;
	auto) [[ -t "${1:-1}" && -z "${NO_COLOR:-}" && "${TERM:-}" != dumb ]] ;;
	esac
}

# Escape a UTF-8 string into a caller-local destination variable (Bash 4 compatible).
# Byte iteration preserves Unicode and lets us reject malformed UTF-8 explicitly.
_logshuru_json_string() {
	local LC_ALL=C
	local _json_input="$1" _json_result="" _json_character _json_code _json_escape _json_index
	local _json_remaining=0 _json_min=128 _json_max=191
	for ((_json_index = 0; _json_index < ${#_json_input}; _json_index++)); do
		_json_character=${_json_input:_json_index:1}
		printf -v _json_code '%d' "'$_json_character"
		if ((_json_remaining > 0)); then
			((_json_code >= _json_min && _json_code <= _json_max)) || return 1
			_json_remaining=$((_json_remaining - 1))
			_json_min=128
			_json_max=191
		elif ((_json_code >= 128)); then
			_json_min=128
			_json_max=191
			if ((_json_code >= 194 && _json_code <= 223)); then
				_json_remaining=1
			elif ((_json_code >= 224 && _json_code <= 239)); then
				_json_remaining=2
				if ((_json_code == 224)); then _json_min=160; fi
				if ((_json_code == 237)); then _json_max=159; fi
			elif ((_json_code >= 240 && _json_code <= 244)); then
				_json_remaining=3
				if ((_json_code == 240)); then _json_min=144; fi
				if ((_json_code == 244)); then _json_max=143; fi
			else
				return 1
			fi
		fi
		case "$_json_code" in
		34) _json_result+='\"' ;;
		92) _json_result+="\\\\" ;;
		*)
			if ((_json_code < 32)); then
				printf -v _json_escape '\\u%04x' "$_json_code"
				_json_result+="$_json_escape"
			else
				_json_result+="$_json_character"
			fi
			;;
		esac
	done
	((_json_remaining == 0)) || return 1
	printf -v "$2" '"%s"' "$_json_result"
}

# Render control bytes visible in text mode, so untrusted messages cannot
# forge extra log records or inject terminal escapes. Common whitespace gets
# named escapes; other control bytes and DEL become hexadecimal. Bytes at or
# above 0x80 pass through unchanged, and JSON already frames control bytes.
_logshuru_sanitize_text() {
	local LC_ALL=C
	local _input="$1" _result="" _index _code
	for ((_index = 0; _index < ${#_input}; _index++)); do
		printf -v _code '%d' "'${_input:_index:1}"
		case "$_code" in
		9) _result+='\t' ;;
		10) _result+='\n' ;;
		13) _result+='\r' ;;
		27) _result+='\e' ;;
		*)
			if ((_code < 32 || _code == 127)); then
				printf -v _result '%s\\x%02x' "$_result" "$_code"
			else
				_result+="${_input:_index:1}"
			fi
			;;
		esac
	done
	printf '%s' "$_result"
}

# Serialize file appends across processes with flock when requested. Where
# flock is unavailable, fall back to an unlocked append after one warning.
_logshuru_append_locked() {
	local _record="$1" _fd
	if ! command -v flock >/dev/null 2>&1; then
		if [[ -z "${_logshuru_file_lock_warned:-}" ]]; then
			_logshuru_file_lock_warned=1
			printf 'Warning: flock is unavailable; LOGSHURU_FILE_LOCK=1 appends without a lock\n' >&2
		fi
		if printf '%s' "$_record" >>"$_logshuru_file"; then
			return 0
		fi
		printf 'Error: Failed to append log file: %s\n' "$_logshuru_file" >&2
		return 1
	fi
	if ! exec {_fd}>>"$_logshuru_file"; then
		printf 'Error: Failed to append log file: %s\n' "$_logshuru_file" >&2
		return 1
	fi
	if ! flock -x "$_fd"; then
		exec {_fd}>&-
		printf 'Error: Failed to lock log file: %s\n' "$_logshuru_file" >&2
		return 1
	fi
	printf '%s' "$_record" >&"$_fd"
	local _write_status=$?
	exec {_fd}>&-
	if ((_write_status != 0)); then
		printf 'Error: Failed to append log file: %s\n' "$_logshuru_file" >&2
		return 1
	fi
	return 0
}

# Environment doctor: verify the capabilities logshuru depends on and report
# the active settings. Every line is a report record, so JSON mode and file
# copies capture the checks like any other event, and the exit status comes
# from the failure tally. Returns 1 when a required check fails; capability
# downgrades are reported as warnings.
_logshuru_doctor() {
	local _probe _stdout_state _stderr_state

	report info "logshuru $_logshuru_version doctor"
	report info "bash: $BASH_VERSION"
	if ((BASH_VERSINFO[0] > 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] >= 2))); then
		report ok "meets the Bash 4.2+ requirement"
	else
		report fail "Bash 4.2 or later is required"
	fi

	_logshuru_resolve_date_cmd
	if _probe=$(date +%3N 2>/dev/null) && [[ "$_probe" =~ ^[0-9]{3}$ ]]; then
		report ok "date provides millisecond timestamps ($_logshuru_date_cmd)"
	elif command -v gdate >/dev/null 2>&1; then
		report ok "gdate provides millisecond timestamps ($_logshuru_date_cmd)"
	else
		report warn "no date/gdate with %N support; timestamps lose milliseconds ($_logshuru_date_cmd)"
	fi

	case "$_logshuru_timezone" in
	"") report ok "timezone inherited from the environment" ;;
	UTC) report ok "timezone fixed to UTC" ;;
	*)
		if [[ -f "$_logshuru_zoneinfo_dir/$_logshuru_timezone" ]]; then
			report ok "zone $_logshuru_timezone resolves under $_logshuru_zoneinfo_dir"
		else
			report fail "zone $_logshuru_timezone is missing under $_logshuru_zoneinfo_dir"
		fi
		;;
	esac

	if [[ -t 1 ]]; then _stdout_state=terminal; else _stdout_state=redirected; fi
	if [[ -t 2 ]]; then _stderr_state=terminal; else _stderr_state=redirected; fi
	report info "color mode: $_logshuru_color_mode (stdout $_stdout_state, stderr $_stderr_state, TERM=${TERM:-unset}, NO_COLOR=${NO_COLOR:-unset})"

	if [[ -n "$_logshuru_file" ]]; then
		local _file_dir=${_logshuru_file%/*}
		if [[ -d "$_file_dir" && -w "$_file_dir" ]]; then
			report ok "log file directory is writable: $_file_dir"
		else
			report fail "log file directory is missing or unwritable: $_file_dir"
		fi
		if ((_logshuru_file_lock)); then
			if command -v flock >/dev/null 2>&1; then
				report ok "flock is available for locked appends"
			else
				report warn "flock is unavailable; LOGSHURU_FILE_LOCK appends unlocked"
			fi
		fi
	else
		report ok "file logging disabled (LOGSHURU_FILE is unset)"
	fi

	report info "settings: level=$_logshuru_current_log_level output=$_logshuru_output_mode split=$_logshuru_split_level format=$_logshuru_format sanitize=$_logshuru_sanitize"

	report_summary doctor || return 1
	return 0
}

# Display help. printf formats interpret backslash escapes only in their own
# literal text, so caller-controlled values (like the script basename) always
# travel through %s and can never inject terminal escapes.
_logshuru_show_help() {
	local -A help_colors=()
	local name
	for name in "${!_logshuru_colors[@]}"; do help_colors[$name]=""; done
	if _logshuru_color_enabled 1; then
		for name in "${!_logshuru_colors[@]}"; do help_colors[$name]="${_logshuru_colors[$name]}"; done
	fi

	printf '%b%s%b - A Bash logger for color-coded logging with multiple log levels and context info.\n' \
		"${help_colors["WHITE_B"]}" "${0##*/}" "${help_colors["END"]}"
	printf '\n'
	printf '%bUsage:%b\n' "${help_colors["WHITE_B"]}" "${help_colors["END"]}"
	printf '  As CLI:\t%s [options] <log_level> <message>\n' "${0##*/}"
	printf '  As library:\tsource %s\n' "${0##*/}"
	printf '             \tlog <log_level> <message>\n'
	printf '\n'
	printf '%bOptions (CLI only; applied for this invocation):%b\n' "${help_colors["WHITE_B"]}" "${help_colors["END"]}"
	printf '  --level L      Minimum level: TRACE through CRITICAL\n'
	printf '  --format F     text or json\n'
	printf '  --file PATH    Also append plain-text copies to PATH\n'
	printf '  --tz ZONE      UTC or an installed IANA zone\n'
	printf '  --color M      auto, always, or never\n'
	printf '  --             End of options\n'
	printf '  --doctor       Check the environment and settings, then exit\n'
	printf '\n'
	printf '%bExamples:%b\n' "${help_colors["WHITE_B"]}" "${help_colors["END"]}"
	printf '  %s INFO "Application started"\n' "${0##*/}"
	printf '  %s ERROR "Failed to connect to database"\n' "${0##*/}"
	printf '  source %s && log DEBUG "Debug message"\n' "${0##*/}"
	printf '\n'
	printf '%bAvailable log levels:%b\n' "${help_colors["WHITE_B"]}" "${help_colors["END"]}"
	printf '  %bTRACE%b     - Detailed tracing information\n' "${help_colors["CYAN_B"]}" "${help_colors["END"]}"
	printf '  %bDEBUG%b     - Debugging messages\n' "${help_colors["BLUE_B"]}" "${help_colors["END"]}"
	printf '  %bPROCESS%b   - Process-level messages (Default)\n' "${help_colors["PURPLE"]}" "${help_colors["END"]}"
	printf '  %bINFO%b      - General information\n' "${help_colors["WHITE_B"]}" "${help_colors["END"]}"
	printf '  %bSUCCESS%b   - Successful operation\n' "${help_colors["GREEN_B"]}" "${help_colors["END"]}"
	printf '  %bWARNING%b   - Warning conditions\n' "${help_colors["YELLOW_B"]}" "${help_colors["END"]}"
	printf '  %bERROR%b     - Error messages\n' "${help_colors["RED_B"]}" "${help_colors["END"]}"
	printf '  %bCRITICAL%b  - Critical conditions\n' "${help_colors["RBWT"]}" "${help_colors["END"]}"
	printf '\n'
	printf '%bLog Level Filtering:%b\n' "${help_colors["WHITE_B"]}" "${help_colors["END"]}"
	printf '  export LOG_LEVEL=DEBUG\n'
	printf '  set_log_level DEBUG\n'
	printf '\n'
	printf '%bColors:%b\n' "${help_colors["WHITE_B"]}" "${help_colors["END"]}"
	printf '  LOGSHURU_COLOR=auto|always|never (default: auto)\n'
	printf '  Auto colors terminal output only; always/never override detection.\n'
	printf '  In auto mode, nonempty NO_COLOR or TERM=dumb disables colors.\n'
	printf '\n'
	printf '%bOutput:%b\n' "${help_colors["WHITE_B"]}" "${help_colors["END"]}"
	printf '  LOGSHURU_OUTPUT=stdout|stderr|split (default: stdout)\n'
	printf '  Split sends LOGSHURU_SPLIT_LEVEL and above to stderr; lower to stdout.\n'
	printf '  LOGSHURU_SPLIT_LEVEL: any level, default WARNING.\n'
	printf '  Usage errors use stderr; help, version, and get_log_level use stdout.\n'
	printf '\n'
	printf '%bTimestamps:%b\n' "${help_colors["WHITE_B"]}" "${help_colors["END"]}"
	printf '  LOGSHURU_TIMESTAMP_FORMAT: GNU date format (default: %%F %%T.%%3N)\n'
	printf '  On macOS, GNU gdate is used automatically when date lacks %%N support.\n'
	printf '  LOGSHURU_TZ: UTC or installed IANA name (default: inherited TZ/local time)\n'
	printf '\n'
	printf '%bFile logging:%b\n' "${help_colors["WHITE_B"]}" "${help_colors["END"]}"
	printf '  LOGSHURU_FILE: append plain-text copies alongside stream output (default: off)\n'
	printf '  Relative paths are anchored at startup/sourcing; parent directories must exist.\n'
	printf '  LOGSHURU_FILE_LOCK=1 serializes appends across processes with flock.\n'
	printf '\n'
	printf '%bFormat:%b\n' "${help_colors["WHITE_B"]}" "${help_colors["END"]}"
	printf '  LOGSHURU_FORMAT=text|json (default: text)\n'
	printf '  JSON emits one UTF-8 object per event, without logger colors.\n'
	printf '  LOGSHURU_SANITIZE=1 renders control bytes visibly in text messages.\n'
	printf '\n'
	printf '%bAuthor:%b Mohammed Mubeen Shaikh\n' "${help_colors["WHITE_B"]}" "${help_colors["END"]}"
	printf '%bContact:%b mubeenomics@gmail.com\n' "${help_colors["WHITE_B"]}" "${help_colors["END"]}"
}

# Check if log level should be printed
_logshuru_should_log() {
	local message_level=$1
	local current_level_num=${_logshuru_levels[$_logshuru_current_log_level]}
	local message_level_num=${_logshuru_levels[$message_level]}

	[[ -z "$current_level_num" ]] && current_level_num=${_logshuru_levels[$_logshuru_default_log_level]}
	[[ -z "$message_level_num" ]] && message_level_num=${_logshuru_levels["PROCESS"]}

	[[ $message_level_num -ge $current_level_num ]]
}

# Write the assembled stream and file records to their destinations
# independently: a failed stream must not prevent the file copy, and vice
# versa; no rollback can undo bytes already written. Shared by the log and
# report emitters so the failure statuses cannot drift apart.
_logshuru_deliver() {
	local output_fd=$1 stream_record=$2 file_record=$3
	local output_status=0
	if ! printf '%s' "$stream_record" >&"$output_fd"; then
		output_status=1
		# Name the failing destination explicitly. Skip the diagnostic when
		# stderr itself is the failing target, since it cannot receive it.
		if [[ $output_fd != 2 ]]; then
			printf 'Error: Failed to write log record to stdout\n' >&2 || :
		fi
	fi

	# Attempt both destinations independently, even if the stream write failed.
	if [[ -n "$_logshuru_file" ]]; then
		if [[ -e "$_logshuru_file" && ! -f "$_logshuru_file" ]]; then
			printf 'Error: Log file is not a regular file: %s\n' "$_logshuru_file" >&2
			output_status=1
		elif ((_logshuru_file_lock)); then
			if ! _logshuru_append_locked "$file_record"; then
				output_status=1
			fi
		elif ! printf '%s' "$file_record" >>"$_logshuru_file"; then
			printf 'Error: Failed to append log file: %s\n' "$_logshuru_file" >&2
			output_status=1
		fi
	fi
	return "$output_status"
}

# Public entry points. The readiness gate makes a failed initialization
# explicit: callers get a clear diagnostic instead of emitting with unset
# settings or hitting the shell's "command not found".
log() {
	if [[ "${_logshuru_ready}" != true ]]; then
		printf 'Error: logshuru initialization failed; logging is unavailable\n' >&2
		return 1
	fi
	_logshuru_emit "$_logshuru_public_frame" "$@"
}

# The frame offset is explicit and local to this emission, including setter calls.
_logshuru_emit() {
	local caller_frame=$1
	shift
	if [[ $# -lt 2 ]]; then
		printf 'Error: Missing required arguments\nUsage: log <log_level> <message>\n' >&2
		return 1
	fi

	# Fold and compare the level under the C locale, so exotic caller locales
	# cannot reject valid level names. The numeric date specifiers and the
	# UTF-8 validator are locale-independent.
	local LC_ALL=C
	local IFS=' '
	local level="${1^^}"
	local message="${*:2}"

	# Colors stay explicit per level; padding derives from the level name.
	local color=""
	local level_padded=""
	case "$level" in
	"TRACE")
		color="${_logshuru_colors["CYAN_B"]}"
		;;
	"DEBUG")
		color="${_logshuru_colors["BLUE_B"]}"
		;;
	"PROCESS")
		color="${_logshuru_colors["PURPLE"]}"
		;;
	"INFO")
		color="${_logshuru_colors["WHITE_B"]}"
		;;
	"SUCCESS")
		color="${_logshuru_colors["GREEN_B"]}"
		;;
	"WARNING")
		color="${_logshuru_colors["YELLOW_B"]}"
		;;
	"ERROR")
		color="${_logshuru_colors["RED_B"]}"
		;;
	"CRITICAL")
		color="${_logshuru_colors["RBWT"]}"
		;;
	*)
		local error_color="" error_reset=""
		if _logshuru_color_enabled 2; then
			error_color="${_logshuru_colors["RED_B"]}"
			error_reset="${_logshuru_colors["END"]}"
		fi
		printf '%bError: Invalid log level:%b %s\nValid levels: %s\n' \
			"$error_color" "$error_reset" "$level" "$_logshuru_valid_levels" >&2
		return 1
		;;
	esac
	printf -v level_padded '%-8s' "$level"

	if ! _logshuru_should_log "$level"; then return 0; fi

	local output_fd=1
	case "$_logshuru_output_mode" in
	stderr) output_fd=2 ;;
	split)
		if ((${_logshuru_levels[$level]} >= ${_logshuru_levels[$_logshuru_split_level]})); then
			output_fd=2
		fi
		;;
	esac

	local date file_path
	_logshuru_resolve_date_cmd
	if ! date=$(_logshuru_timestamp); then
		printf 'Error: Failed to generate log timestamp\n' >&2
		return 1
	fi
	local func_name line_no
	if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
		# A separate CLI process cannot inspect its invoking shell's call stack.
		file_path=cli
		func_name=cli
		line_no=0
	else
		file_path="${BASH_SOURCE[$caller_frame]:-unknown}"
		file_path="${file_path##*/}"
		func_name="${FUNCNAME[$caller_frame]:-main}"
		line_no="${BASH_LINENO[$((caller_frame - 1))]:-0}"
	fi

	local stream_record file_record
	if [[ "$_logshuru_format" == json ]]; then
		local json_timestamp json_level json_file json_function json_message
		if ! _logshuru_json_string "$date" json_timestamp ||
			! _logshuru_json_string "$level" json_level ||
			! _logshuru_json_string "$file_path" json_file ||
			! _logshuru_json_string "$func_name" json_function ||
			! _logshuru_json_string "$message" json_message; then
			printf 'Error: JSON fields must contain valid UTF-8\n' >&2
			return 1
		fi
		printf -v stream_record '{"timestamp":%s,"level":%s,"file":%s,"function":%s,"line":%s,"message":%s}\n' \
			"$json_timestamp" "$json_level" "$json_file" "$json_function" "$line_no" "$json_message"
		file_record="$stream_record"
	else
		# Optional text-mode anti-forgery: render control bytes visibly so
		# untrusted messages cannot forge records or inject escapes.
		if ((_logshuru_sanitize)); then
			message=$(_logshuru_sanitize_text "$message")
		fi
		local timestamp_color="${_logshuru_colors["GREEN"]}" context_color="${_logshuru_colors["CYAN"]}" reset="${_logshuru_colors["END"]}"
		if ! _logshuru_color_enabled "$output_fd"; then
			color=""
			timestamp_color=""
			context_color=""
			reset=""
		fi
		# Interpret escapes only in colors; render message and context literally.
		printf -v stream_record '%b%s%b | %b%s%b | %b%s%b:%b%s%b:%b%s%b - %b%s%b\n' \
			"$timestamp_color" "$date" "$reset" \
			"$color" "$level_padded" "$reset" \
			"$context_color" "$file_path" "$reset" \
			"$context_color" "$func_name" "$reset" \
			"$context_color" "$line_no" "$reset" \
			"$color" "$message" "$reset"
		printf -v file_record '%s | %s | %s:%s:%s - %s\n' \
			"$date" "$level_padded" "$file_path" "$func_name" "$line_no" "$message"
	fi

	_logshuru_deliver "$output_fd" "$stream_record" "$file_record"
}

# Check-reporting public entry points, for scripts that run checks and
# must both display a readable status table and keep a machine-readable
# tally: each report line is a first-class record (routing, JSON, file
# copies) rendered compactly, and report_summary returns 1 when any check
# failed. The application still owns every exit decision, exactly as with
# severity: calling report_summary and acting on its status is explicit.
report() {
	if [[ "${_logshuru_ready}" != true ]]; then
		printf 'Error: logshuru initialization failed; logging is unavailable\n' >&2
		return 1
	fi
	_logshuru_report_emit "$_logshuru_public_frame" check "$@"
}

report_summary() {
	if [[ "${_logshuru_ready}" != true ]]; then
		printf 'Error: logshuru initialization failed; logging is unavailable\n' >&2
		return 1
	fi
	if [[ $# -gt 1 || ($# -eq 1 && -z "$1") ]]; then
		printf 'Error: Expected at most one nonempty label\nUsage: report_summary [label]\n' >&2
		return 1
	fi
	local label=${1:-checks}
	local summary
	printf -v summary '%s: %d ok, %d warnings, %d failed; fixes applied: %d, skipped: %d' \
		"$label" \
		"${_logshuru_report_counts[ok]:-0}" \
		"${_logshuru_report_counts[warn]:-0}" \
		"${_logshuru_report_counts[fail]:-0}" \
		"${_logshuru_report_counts[fixed]:-0}" \
		"${_logshuru_report_counts[skip]:-0}"
	local write_status=0
	_logshuru_report_emit "$_logshuru_public_frame" summary "$summary" || write_status=1
	if ((write_status || ${_logshuru_report_counts[fail]:-0} > 0)); then
		return 1
	fi
	return 0
}

# The report emitter validates the status, counts it, and renders one line.
# Routing, filtering, timestamps, caller context, JSON serialization, file
# duplication, and failure statuses intentionally parallel _logshuru_emit;
# only the rendering differs, so check tables stay readable in text mode
# while JSON mode and file copies retain the full record schema plus a
# status field. kind "check" is the public status surface; kind "summary"
# is report_summary's internal tallies line.
_logshuru_report_emit() {
	local caller_frame=$1 kind=$2
	shift 2
	local status message status_input=""
	# Fold and compare the status under the C locale, as with log levels.
	local LC_ALL=C
	local IFS=' '
	if [[ "$kind" == check ]]; then
		if [[ $# -lt 2 ]]; then
			printf 'Error: Missing required arguments\nUsage: report <status> <message>\n' >&2
			return 1
		fi
		# Keep the raw input for diagnostics, as configuration errors do.
		status_input=$1
		status="${1,,}"
		message="${*:2}"
	elif [[ "$kind" == summary ]]; then
		if [[ $# -ne 1 ]]; then
			printf 'Error: Missing summary line\n' >&2
			return 1
		fi
		status=summary
		message="$1"
	else
		printf 'Error: Invalid report kind: %s\n' "$kind" >&2
		return 1
	fi

	# Each status maps onto a severity level for threshold filtering and
	# stream routing, keeping its own tag and color for the compact line.
	local level tag color_key counted=1
	case "$status" in
	ok)
		level=SUCCESS
		tag=' OK '
		color_key=GREEN_B
		;;
	info)
		level=INFO
		tag=INFO
		color_key=WHITE_B
		counted=0
		;;
	warn)
		level=WARNING
		tag=WARN
		color_key=YELLOW_B
		;;
	fail)
		level=ERROR
		tag=FAIL
		color_key=RED_B
		;;
	fixed)
		level=SUCCESS
		tag='FIX '
		color_key=GREEN_B
		;;
	skip)
		level=INFO
		tag=SKIP
		color_key=CYAN_B
		;;
	section)
		level=INFO
		tag=''
		color_key=WHITE_B
		counted=0
		;;
	summary)
		level=INFO
		tag=''
		color_key=WHITE_B
		counted=0
		;;
	*)
		local error_color="" error_reset=""
		if _logshuru_color_enabled 2; then
			error_color="${_logshuru_colors["RED_B"]}"
			error_reset="${_logshuru_colors["END"]}"
		fi
		printf '%bError: Invalid report status:%b %s\nValid statuses: %s\n' \
			"$error_color" "$error_reset" "$status_input" "$_logshuru_valid_report_statuses" >&2
		return 1
		;;
	esac

	# Count before filtering: the tally records findings even when the
	# threshold suppresses the line, and report_summary's failure status
	# must not depend on the display level.
	if ((counted)); then
		_logshuru_report_counts[$status]=$((${_logshuru_report_counts[$status]:-0} + 1))
	fi

	if ! _logshuru_should_log "$level"; then return 0; fi

	local output_fd=1
	case "$_logshuru_output_mode" in
	stderr) output_fd=2 ;;
	split)
		if ((${_logshuru_levels[$level]} >= ${_logshuru_levels[$_logshuru_split_level]})); then
			output_fd=2
		fi
		;;
	esac

	local date file_path
	_logshuru_resolve_date_cmd
	if ! date=$(_logshuru_timestamp); then
		printf 'Error: Failed to generate log timestamp\n' >&2
		return 1
	fi
	local func_name line_no
	if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
		file_path=cli
		func_name=cli
		line_no=0
	else
		file_path="${BASH_SOURCE[$caller_frame]:-unknown}"
		file_path="${file_path##*/}"
		func_name="${FUNCNAME[$caller_frame]:-main}"
		line_no="${BASH_LINENO[$((caller_frame - 1))]:-0}"
	fi

	local stream_record file_record
	if [[ "$_logshuru_format" == json ]]; then
		local json_timestamp json_level json_file json_function json_status json_message
		if ! _logshuru_json_string "$date" json_timestamp ||
			! _logshuru_json_string "$level" json_level ||
			! _logshuru_json_string "$file_path" json_file ||
			! _logshuru_json_string "$func_name" json_function ||
			! _logshuru_json_string "$status" json_status ||
			! _logshuru_json_string "$message" json_message; then
			printf 'Error: JSON fields must contain valid UTF-8\n' >&2
			return 1
		fi
		printf -v stream_record '{"timestamp":%s,"level":%s,"file":%s,"function":%s,"line":%s,"status":%s,"message":%s}\n' \
			"$json_timestamp" "$json_level" "$json_file" "$json_function" "$line_no" "$json_status" "$json_message"
		file_record="$stream_record"
	else
		# Optional text-mode anti-forgery, as in log records.
		if ((_logshuru_sanitize)); then
			message=$(_logshuru_sanitize_text "$message")
		fi
		local color="${_logshuru_colors[$color_key]}" reset="${_logshuru_colors["END"]}"
		if ! _logshuru_color_enabled "$output_fd"; then
			color=""
			reset=""
		fi
		if [[ "$status" == section ]]; then
			# Interpret escapes only in colors; render the message literally.
			printf -v stream_record '\n%b== %s ==%b\n' "$color" "$message" "$reset"
			printf -v file_record '\n== %s ==\n' "$message"
		elif [[ -n "$tag" ]]; then
			printf -v stream_record '  [%b%s%b] %s\n' "$color" "$tag" "$reset" "$message"
			printf -v file_record '  [%s] %s\n' "$tag" "$message"
		else
			printf -v stream_record '%s\n' "$message"
			file_record="$stream_record"
		fi
	fi

	_logshuru_deliver "$output_fd" "$stream_record" "$file_record"
}

# Set log level
set_log_level() {
	if [[ "${_logshuru_ready}" != true ]]; then
		printf 'Error: logshuru initialization failed; logging is unavailable\n' >&2
		return 1
	fi
	if [[ $# -ne 1 ]]; then
		printf 'Error: Expected exactly one log level\nUsage: set_log_level <log_level>\n' >&2
		return 1
	fi

	local new_level="$1"
	local new_level_input=$new_level
	new_level=$(_logshuru_upper "$new_level")
	if [[ -n "$new_level" && -n "${_logshuru_levels[$new_level]:-}" ]]; then
		export LOG_LEVEL="$new_level"
		_logshuru_current_log_level="$new_level"
		# Propagate notification failures even when the caller handles our status.
		_logshuru_emit "$_logshuru_public_frame" INFO "Current log level: $_logshuru_current_log_level"
	else
		printf 'Error: Invalid log level: %s\nValid levels: %s\n' \
			"$new_level_input" "$_logshuru_valid_levels" >&2
		return 1
	fi
}

# Get current log level
get_log_level() {
	if [[ "${_logshuru_ready}" != true ]]; then
		printf 'Error: logshuru initialization failed; logging is unavailable\n' >&2
		return 1
	fi
	printf '%s\n' "$_logshuru_current_log_level"
}

# Check if script is sourced
_logshuru_is_sourced() {
	[[ "${BASH_SOURCE[0]}" != "${0}" ]]
}

# CLI entrypoint
_logshuru_main() {
	if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
		_logshuru_show_help
		return
	fi

	if [[ "${1:-}" == "-v" || "${1:-}" == "--version" ]]; then
		printf '%s v%s\n' "${0##*/}" "$_logshuru_version"
		return
	fi

	if [[ "${1:-}" == "--doctor" ]]; then
		_logshuru_doctor
		return
	fi

	# Option flags mirror the environment settings for one-off CLI use; they
	# must precede the level and message, and -- ends option parsing.
	local -a settings_overrides
	settings_overrides=()
	local option
	while [[ "${1:-}" == -* && "${1:-}" != "-" ]]; do
		option="$1"
		case "$option" in
		--)
			shift
			break
			;;
		--level | --format | --file | --tz | --color)
			if [[ -z "${2:-}" ]]; then
				printf 'Error: %s requires a value\n' "$option" >&2
				printf "Try '%s --help' for more information.\n" "${0##*/}" >&2
				exit 1
			fi
			case "$option" in
			--level) settings_overrides+=("LOG_LEVEL=$2") ;;
			--format) settings_overrides+=("LOGSHURU_FORMAT=$2") ;;
			--file) settings_overrides+=("LOGSHURU_FILE=$2") ;;
			--tz) settings_overrides+=("LOGSHURU_TZ=$2") ;;
			--color) settings_overrides+=("LOGSHURU_COLOR=$2") ;;
			esac
			shift 2
			;;
		*)
			printf 'Error: Unknown option: %s\n' "$option" >&2
			printf "Try '%s --help' for more information.\n" "${0##*/}" >&2
			exit 1
			;;
		esac
	done

	if ((${#settings_overrides[@]})); then
		if ! _logshuru_apply_settings "${settings_overrides[@]}"; then
			exit 1
		fi
	fi

	if [[ $# -lt 2 ]]; then
		local error_color="" reset=""
		if _logshuru_color_enabled 2; then
			error_color="${_logshuru_colors["RED_B"]}"
			reset="${_logshuru_colors["END"]}"
		fi
		printf '%bError: Missing required arguments%b\n' "$error_color" "$reset" >&2
		printf 'Usage: %s <log_level> <message>\n' "${0##*/}" >&2
		printf "Try '%s --help' for more information.\n" "${0##*/}" >&2
		exit 1
	fi

	log "$@"
}

# Validate and commit configuration. A failed initialization prints the
# offending setting and returns failure to a sourcing caller (or exits when
# run as the CLI); it leaves any previously committed state untouched and the
# public API defined with a clear unavailable diagnostic.
if ! _logshuru_apply_settings; then
	if [[ "${BASH_SOURCE[0]}" != "$0" ]]; then
		return 1
	else
		exit 1
	fi
fi

# Child Bash processes must source the library to initialize functions and state.
if ! _logshuru_is_sourced; then
	_logshuru_main "$@"
fi
