# Installation and platform requirements
7b88618b7e9d933d102a2f4c0d9b5715eb7f6c0a64d897ecdb489cc53bfcc2

[Quick start](../README.md) · [Usage](usage.md) · [Configuration](configuration.md)

## Runtime requirements

- **Bash 4.2 or later.** Global associative arrays (`declare -gA`) allow sourcing
  inside loader functions. Older Bash versions fail initialization with a
  diagnostic. POSIX sh, Dash, and Zsh are not supported interpreters for the
  library; the CLI runs under Bash from any interactive shell, including Zsh.
- **GNU-compatible `date` on PATH.** The default `date +"%F %T.%3N"` must support
  `%F`, `%T`, and `%3N` for millisecond timestamps. GNU coreutils provides it.
  When `date` runs but lacks `%N` support (BSD date on macOS), logshuru uses GNU
  `gdate` instead if it is on PATH.
- **Installed timezone data for named overrides.** For example,
  `LOGSHURU_TZ=Asia/Kolkata` requires that zone under `/usr/share/zoneinfo` or the
  directory selected by `TZDIR`. Linux distributions normally provide `tzdata`.
  The explicit `UTC` override needs no timezone database.

ANSI-compatible terminals display colors, but a terminal is not required. The
default `auto` color mode omits logger colors when output is redirected.

To inspect your environment:

```bash
bash --version
command -v date
date +"%F %T.%3N"
```

The last command should print `YYYY-MM-DD HH:MM:SS.mmm`, with three numeric
fractional-second digits. Timestamps default to local time, honoring inherited
`TZ`; see [timestamp configuration](configuration.md#timestamps).

## Platform compatibility

CI targets **Ubuntu 22.04 on x86_64** with GNU coreutils. The full suite runs on
system Bash 5.1 and source-built Bash 4.2, 4.4, and 5.2. Local verification also
covers those source-built versions and Bash 5.1.16. A **macOS** job on the
latest GitHub-hosted runner runs the suite with Homebrew Bash, the system BSD
`date`, and Homebrew `gdate`.

Source builds deliberately use the original, unpatched **4.2.0, 4.4.0, and 5.2.0**
tarballs to exercise language-feature baselines; distribution builds generally
include later patches. Other platforms are not covered by CI.

The script uses `#!/usr/bin/env bash`, so it runs under the first `bash` on PATH.

### macOS

macOS ships Bash 3.2 and BSD `date`, which do not meet the requirements. Install
a current Bash and GNU coreutils with [Homebrew](https://brew.sh):

```bash
brew install bash coreutils
bash --version          # 4.2 or later; Homebrew's bin must precede /bin on PATH
gdate +"%F %T.%3N"      # YYYY-MM-DD HH:MM:SS.mmm
```

logshuru then uses `gdate` automatically; no PATH changes to coreutils are
needed. The CLI works from the default Zsh shell. Scripts that `source` the
library must run under Bash (`#!/usr/bin/env bash`), not Zsh.

macOS support requires logshuru v2.1.0 or later. macOS has no `sha256sum`; in
the installation commands, use `shasum -a 256 --check --strict` instead.

## Version-pinned download

The following installs **v2.1.1**, pinned to its full release commit and published
SHA-256. It stops on download or checksum failure. To choose another reviewed
revision, set both `LOGSHURU_REVISION` and `LOGSHURU_SHA256` beforehand using
values from its trusted checkout or release notes.

```bash
(
    set -euo pipefail
    LOGSHURU_REVISION=${LOGSHURU_REVISION:-2760e2a6f28dad29389876834da681d80eb14ab6}
    LOGSHURU_SHA256=${LOGSHURU_SHA256:-885d0dd517880e109c72c99856cde0aacad1d8d9906dd5aa3737271a153bad58}
    [[ "$LOGSHURU_REVISION" =~ ^[0-9a-f]{40}$ ]]
    [[ "$LOGSHURU_SHA256" =~ ^[0-9a-f]{64}$ ]]
    download_dir=$(mktemp -d)
    trap 'rm -rf -- "$download_dir"' EXIT
    curl --fail --silent --show-error --location \
        "https://raw.githubusercontent.com/mubeenomics/logshuru/${LOGSHURU_REVISION}/logshuru.sh" \
        --output "$download_dir/logshuru.sh"
    printf '%s  %s\n' "$LOGSHURU_SHA256" "$download_dir/logshuru.sh" | sha256sum --check --strict
    bash -n "$download_dir/logshuru.sh"
    mkdir -p "$HOME/.local/bin"
    install -m 755 "$download_dir/logshuru.sh" "$HOME/.local/bin/logshuru"
)
```

Add `$HOME/.local/bin` to PATH if needed. For library use, source
`"$HOME/.local/bin/logshuru"` directly.

## Install from a checkout

From a reviewed checkout:

```bash
mkdir -p "$HOME/.local/bin"
install -m 755 logshuru.sh "$HOME/.local/bin/logshuru"
```

For system-wide installation, use an appropriate writable directory on PATH, or
run `sudo install -m 755 logshuru.sh /usr/local/bin/logshuru`.

## Release assets and integrity

The [v2.1.1 release](https://github.com/mubeenomics/logshuru/releases/tag/v2.1.1)
provides `logshuru.sh` and `SHA256SUMS`. The assets and commit-pinned installation
have been verified against the same hash:

```text
885d0dd517880e109c72c99856cde0aacad1d8d9906dd5aa3737271a153bad58
```

When downloading both assets into one directory, verify them with
`sha256sum --check --strict SHA256SUMS` before installation. Maintainer procedures
are in [RELEASING.md](../RELEASING.md).

Download/installation tools such as curl, sha256sum, mktemp, mkdir, rm, and install
are not logging dependencies. Bats, jq, ShellCheck, and shfmt are development tools;
see [Contributing](../CONTRIBUTING.md).
