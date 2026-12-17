# Design decisions

[Quick start](../README.md) · [Usage contract](usage.md) · [Configuration reference](configuration.md)

This document explains why logshuru behaves as it does. The usage and
configuration guides own the detailed user-facing contract; examples and tests
should agree with those references.

## A small general-purpose logger

Applications own command execution, domain logic, retries, and workflow status.
logshuru supplies records and reports logging failures. Severity is not an exit
policy: an application can recover from an ERROR event, while a failed log write
can still matter operationally. The [command example](../examples/README.md)
explicitly chooses best-effort lifecycle logging after successful initialization.

Only `log`, `set_log_level`, `get_log_level`, `report`, and `report_summary` are
public functions. Private
`_logshuru_*` state/helpers avoid collisions with common caller names. Their
implementation may change without becoming another supported API.

## Check reporting

`report`/`report_summary` are a second contract on the same single-file
artifact, not a second file: distribution stays one download with one
checksum, and child shells initialize both layers with one source. The layer
exists because applications kept hand-rolling it — the environment doctor
counted failures privately, and consumer preflights tallied with plain
printf lines that no JSON mode or file copy ever saw.

The logger's boundary is unchanged. Severity still never terminates; the
only status-carrying call is `report_summary`, which the application invokes
and handles explicitly, mirroring how the setter carries its own notification
failures. Counting precedes threshold filtering: a suppressed line still
counts, so a summary's status cannot depend on the display level. Each
status maps onto a severity so routing, filtering, and failure semantics
reuse the record machinery instead of growing a parallel one.

Counters are plain shell globals: a fresh source resets them, and subshell
increments are lost. That limitation is documented rather than solved with
file-backed state — consistent with the command example's cancellation
limitation, honesty over machinery. There is no CLI form for the same
reason there is no caller-context form: a separate process cannot tally a
parent shell's counters.

## Explicit initialization

Configuration is captured when starting/sourcing so accidental later environment
assignments do not silently reconfigure a running script. The setter provides an
explicit level update and exports the choice for future child initialization.
Ambient terminal state remains dynamic because per-call redirections matter.
See [initialization rules](configuration.md#initialization).

Each new Bash process sources the library rather than inheriting incomplete
exported functions without their helpers/arrays. Global associative arrays allow
loader-function sourcing. Declaration and assignment are separate because Bash
4.2's combined form initializes empty global arrays in that context. This is the
reason for the Bash 4.2 floor; verified baselines live in the
[installation guide](installation.md#platform-compatibility).

Initialization validates every setting before committing any of it. A failed
(re-)source leaves previously initialized state untouched; if the failure is
ignored, the public functions stay defined and report that initialization failed
instead of emitting with unset settings. Callers still decide how to handle a
failed source. Sourcing does not change
caller shell options; strict-mode recovery remains the application's choice.

## Truthful context and literal data

A private emitter receives an explicit local frame offset so public log/setter
calls identify the application without mutable global offsets. Application
wrappers are not skipped. CLI records use explicit unavailable-location markers
rather than suggesting the logger's internals identify the invoking script.
See [source context](usage.md#source-context).

Fixed printf formats keep message/context data separate from color escapes.
Space joining uses local IFS rather than depending on caller state. Text retains
literal multiline content; JSON provides single-line framing for untrusted data.

The JSON serializer stays in Bash to avoid a language-package/runtime dependency.
Byte-wise UTF-8 validation gives explicit malformed-input failure, at the cost of
CPU time for long strings. jq is an independent test/consumer oracle. See the
[JSON reference](configuration.md#json-lines) for schema and encoding details.

## Predictable destinations

stdout remains the default for compatibility; explicit stderr/split routing
supports scripts whose stdout is application data. Automatic colors inspect the
actual selected descriptor at emission time. File copies and JSON suppress
logger colors rather than contaminating machine-consumed output.

One date result is reused across stream/file copies so metadata agrees. GNU date
retains format/timezone functionality across the supported Bash versions.
Overrides apply to date without mutating the caller's timezone environment.
The date command is resolved once per shell, on the first emitted record: when
`date` succeeds without `%N` support (BSD date), `gdate` is used if present. A
failing probe keeps `date`, so genuine date failures still surface as errors.

File logging duplicates records and attempts destinations independently: a failed
stream should not prevent a useful file copy, or vice versa. No rollback can undo
bytes already written. Per-event append keeps file handling small; rotation and
retention stay external. Interprocess serialization is opt-in via
`LOGSHURU_FILE_LOCK=1` and degrades to unlocked appends without `flock`.
Detailed failure semantics live in the [file reference](configuration.md#file-logging).

## Documentation and maintenance

Durable decisions belong in repository documentation, reviewed alongside code
and available at release tags. The README is a quick-start page, not the complete
manual. Keep each detailed contract in its owning guide and link to it elsewhere.
Local plans may keep checklists/history, but are not the only record of decisions.

Changes to public behavior or the interpreter minimum follow the compatibility
rules in [RELEASING.md](../RELEASING.md). Keep tests and
[local/CI checks](../CONTRIBUTING.md#running-all-checks) aligned, including new
example files and runtime-matrix syntax checks.
