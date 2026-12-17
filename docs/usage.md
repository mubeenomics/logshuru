# Usage guide

[Quick start](../README.md) · [Installation](installation.md) · [Configuration](configuration.md)

Examples assume the installed script is named `logshuru` on PATH. To use a
checkout directly, invoke `bash ./logshuru.sh` or source its absolute path.

## CLI

```bash
logshuru INFO "Application started"
logshuru ERROR "Connection failed"
logshuru SUCCESS "Operation completed"
logshuru --help
logshuru --version
```

Logging requires a level and at least one message argument. Missing arguments
return `1` with usage information on stderr, including under `set -u`. An empty
message (`logshuru INFO ""`) is valid; a missing message is invalid even when
its level would be filtered.

## Library functions

The public functions are `log`, `set_log_level`, `get_log_level`, `report`,
and `report_summary`. Source before
calling them, and handle initialization failure: an invalid setting prints
`Error: Invalid <setting>: <value>` plus the valid choices and returns `1`, and if
that failure is ignored, the functions report that initialization failed rather
than emitting with unset settings.

```bash
source "$HOME/.local/bin/logshuru" || exit 1
log INFO "Starting processing"
set_log_level DEBUG
log DEBUG "Processing an item"
printf 'Current level: %s\n' "$(get_log_level)"
```

`_logshuru_*` helpers/state are reserved private names. Generic caller names such
as `VERSION`, `COLORS`, and `main` are preserved. Sourcing is silent on success
and also works inside a loader function; state remains available after it returns:

```bash
load_logger() { source "$HOME/.local/bin/logshuru"; }
load_logger || exit 1
log INFO "Logger ready"
```

### Changing levels

Severity increases in this order:

| Level | Color | Purpose |
| --- | --- | --- |
| TRACE | Bold cyan | Detailed tracing |
| DEBUG | Bold blue | Debugging |
| PROCESS | Bold purple | Processing stages (default threshold) |
| INFO | Bold white | General information |
| SUCCESS | Bold green | Successful operations |
| WARNING | Bold yellow | Warning conditions |
| ERROR | Bold red | Errors |
| CRITICAL | Bold text on red | Critical conditions |

Set `LOG_LEVEL` before starting the CLI or sourcing. Changing it after sourcing
does not update active filtering; use `set_log_level` instead.

The setter requires exactly one nonempty level, normalizes it to uppercase,
updates the active threshold, and exports `LOG_LEVEL`. Invalid, empty, missing,
or extra arguments return `1` with stderr diagnostics and leave both settings
unchanged. Its INFO notification follows the new threshold and configured routing.
If that notification fails, the setter returns nonzero but the new level remains
active/exported. A filtered notification succeeds. The notification's context
identifies the application's setter call.

`get_log_level` prints the uppercase active level on stdout. See
[configuration initialization](configuration.md#initialization) for environment
defaults and normalization.

## Check reporting

`report` and `report_summary` serve scripts that run checks — preflights,
validators, environment audits — and need both a readable status table and a
machine-readable tally:

```bash
source "$HOME/.local/bin/logshuru" || exit 1
report section "1. Requirements"
if [[ -x "$TOOL" ]]; then
    log INFO "probing $TOOL"
    report ok "tool is executable"
else
    report fail "tool is missing: $TOOL"
fi
report_summary || exit 1
```

Statuses fold case-insensitively like levels. Each maps onto a severity for
threshold filtering and stream routing, keeping its own tag and color:

| Status | Text line | Severity | Counted |
| --- | --- | --- | --- |
| `ok` | `  [ OK ] message` | SUCCESS | yes |
| `info` | `  [INFO] message` | INFO | no |
| `warn` | `  [WARN] message` | WARNING | yes |
| `fail` | `  [FAIL] message` | ERROR | yes |
| `fixed` | `  [FIX ] message` | SUCCESS | yes |
| `skip` | `  [SKIP] message` | INFO | yes |
| `section` | blank line, then `== message ==` | INFO | no |

Text mode renders these compact lines without timestamps or caller context so
check tables stay readable; colors apply to the tag (the whole line for
`section`). JSON mode emits the standard record schema plus a `"status"`
field; see the [configuration reference](configuration.md#json-lines). All
[settings](configuration.md) apply unchanged: in split mode `warn`/`fail`
reach stderr, and every record duplicates to `LOGSHURU_FILE`.

`report_summary [label]` prints
`<label>: N ok, N warnings, N failed; fixes applied: A, skipped: S`
(default label `checks`) and returns `1` when any check failed or when its own
write failed, `0` otherwise. Under strict mode, handle the call explicitly:

```bash
if ! report_summary; then
    log CRITICAL "preflight failed" || :
    exit 1
fi
```

Counting happens before threshold filtering: a line suppressed by `LOG_LEVEL`
still increments its tally, so the summary status never depends on the display
level. Counters are shell state with two consequences, both deliberate: a
fresh `source` resets them, and increments inside command substitution or
pipelines are lost with the subshell — structure checks to report from the
main shell. Invalid statuses return `1` with the valid list on stderr; empty
messages are valid. The argument contract otherwise mirrors `log`.

There is no CLI form: counters live in the calling shell, which a separate
process cannot tally. `logshuru --doctor` output is itself report records,
which is why JSON mode and file copies capture its checks like any other
event.

## Strict mode and exit statuses

logshuru supports `set -euo pipefail` and preserves caller shell options:

```bash
#!/usr/bin/env bash
set -euo pipefail
source "$HOME/.local/bin/logshuru"
set_log_level WARNING
log INFO "Filtered without interrupting this script"
log ERROR "An event; severity alone does not terminate the script"
```

| Operation | Status |
| --- | --- |
| Successfully emitted or filtered event, including ERROR/CRITICAL | `0` |
| Invalid call or initialization | Nonzero |
| Timestamp, serialization, or destination write failure | Nonzero |
| Help, version, or getter write failure | Nonzero |

Unhandled failures can terminate scripts under `set -e`. Use `if` or `||` when
recovery is intended. Filtered calls need no writable output and do not generate
timestamps or open files. With pipefail, a successful log call at a pipeline's
end does not hide an earlier command's failure.

The application decides how logging status relates to its own operation. For
example, preserve a failed tool's exit code even if error logging fails:

```bash
if some_command; then
    log SUCCESS "Command completed"
else
    status=$?
    log ERROR "Command failed exit=$status" || :
    exit "$status"
fi
```

## Messages and text output

Extra message arguments are joined with spaces independently of caller IFS:
`log INFO first 'second part' third` logs `first second part third`. The caller's
IFS is preserved. Percent signs and backslash sequences are rendered literally.
Actual tabs/newlines already in the message are preserved:

```bash
log INFO 'Literal backslash-n: \n'
log INFO $'First line\nSecond line'
```

A text record includes timestamp, padded level, and source context:

```text
2026-10-25 14:32:45.123 | INFO     | script.sh:main:42 - Your message here
```

**Untrusted messages:** preserved newlines/terminal escapes can imitate additional
records or formatting. Use [JSON mode](configuration.md#json-lines) for single-line
framing of untrusted messages or metadata, including source filenames/timestamps.
For text mode, `LOGSHURU_SANITIZE=1` renders control bytes visibly — newlines
become `\n`, escape bytes become `\e`/`\xHH` — so untrusted text cannot forge
records or inject formatting.

## CLI options

Option flags mirror the environment settings for one invocation and must precede
the level and message. Invalid values fail with the standard
`Error: Invalid <setting>` diagnostics; unknown options fail with a usage hint.
`--` ends option parsing.

```bash
logshuru --level TRACE INFO "Verbose threshold for this call"
logshuru --format json INFO "One JSON object"
logshuru --file run.log INFO "Also captured to run.log"
logshuru --tz UTC INFO "Timestamped in UTC"
logshuru --color always INFO "Colors even when redirected"
logshuru --level DEBUG -- ERROR "Level as a literal argument"
```

`logshuru --doctor` verifies the environment — Bash version, date millisecond
capability, zone resolution, color/terminal detection, file-sink directory
writability, and flock availability when locking is enabled — then prints the
active settings. It returns `1` when a required check fails; capability
downgrades are warnings.

### Source context

| Invocation | Context |
| --- | --- |
| Sourced `log` call | Caller basename, immediate caller function, and one-based call line |
| Top-level call | Caller basename, `main`, and call line |
| Setter INFO notification | Application file/function/line calling `set_log_level` |
| Standalone CLI | `cli:cli:0`; invoking shell source location is unavailable |
| Sourced `bash -c` command string | `unknown` without a source filename; available function/line information |

A wrapper's log call reports the wrapper, not its outer caller. Functions from
other sourced files report their defining file. Line `0` means unavailable;
older supported Bash versions can report it in command strings.

## Child shells

Each new Bash process must source logshuru. Functions are not automatically
exported because their helpers and arrays must be initialized together:

```bash
logger_path="$HOME/.local/bin/logshuru"
source "$logger_path" || exit 1
set_log_level ERROR
bash -c 'source "$1" || exit; log ERROR "Child message"' bash "$logger_path"
```

The child inherits exported `LOG_LEVEL`, including setter changes, when sourcing.
Changes in the child do not alter the parent. Parenthesized subshells, such as
`(log INFO "Subshell message")`, retain initialized state and need not source again.

## Recipes

### Keep command-substitution data separate

```bash
export LOGSHURU_OUTPUT=stderr
source "$HOME/.local/bin/logshuru" || exit 1
item_id=$(log INFO "Reading item ID"; printf '%s' 'item-42')
```

### Development and production levels

```bash
if [[ "${ENVIRONMENT:-development}" == production ]]; then
    set_log_level WARNING
else
    set_log_level DEBUG
fi
log DEBUG "Detailed diagnostics"
log INFO "Application initialized"
```

### Log progress in a loop

```bash
set_log_level DEBUG
for i in {1..3}; do
    log DEBUG "Processing item $i"
    if [[ "$i" -eq 2 ]]; then log WARNING "Check this item"; fi
done
log SUCCESS "Processing completed"
```

### Run a command with lifecycle logs

The checkout's [command-runner example](../examples/README.md) forwards arguments
directly and logs start, completion/failure, and elapsed seconds. Lifecycle logs
default to stderr; after initialization, they are best-effort and the command's
status is preserved. Arguments are omitted from records. Killing only the runner
may leave the command running; see the example's
[cancellation limitation](../examples/README.md#execution-and-status-policy).

```bash
bash examples/run_command.sh -- printf '%s\n' 'application data'
```
