# mac-fan-runner

`fan-run` — a tiny command-line tool to set your Mac's fan speed by percentage.

Built for **Apple Silicon** (developed on an M2 Pro). It talks to the SMC through
IOKit — no kernel extension, no background daemon, no Apple Developer account.

## Requirements

- An **Apple Silicon Mac with fans** (e.g. MacBook Pro, Mac mini, Studio). Fanless
  Macs like the MacBook Air have nothing to control; `fan-run` exits with a clear
  message there.
- The **Swift toolchain** (full Xcode or just the Command Line Tools) to build.
- **Root** (`sudo`) to change fan speed. Reading state needs no privileges.

## Compatibility

| Hardware | Status |
|----------|--------|
| **M2 Pro** (`Mac14,x`) | ✅ Developed and tested on this machine, including the full fan-spinning e2e suite. |
| **M1 / M2** (incl. Pro/Max) | ✅ Expected to work — same direct mode-write path that was tested. |
| **M3 / M4** | ⚠️ Supported via a diagnostic unlock (`Ftst`): on these chips `thermalmonitord` blocks manual control until the unlock is applied, which `fan-run` does automatically before engaging manual mode and releases on `auto`. Implemented but **not verified on real M3/M4 hardware.** |
| **M5** | ⚠️ Untested. `fan-run` probes the lowercase `F0md` mode key these may use, but the path is unverified and may need additional work. |
| **Intel Macs** | ❌ Not supported — the SMC key layout and fixed-point encodings differ and are not implemented. |
| **Fanless (MacBook Air)** | ❌ Nothing to control; exits with a clear message. |

Reading fan state (`status`) works on any Mac the SMC exposes fans on. Only the
*write* path has the M3/M4 unlock caveat above.

## Usage

```
fan-run <percent> [--fan N]   Set fan(s) to <percent>% (0–100). Requires sudo.
fan-run auto [--fan N]        Return fan(s) to automatic control. Requires sudo.
fan-run status                Show per-fan mode, min/max, actual and target RPM.
fan-run --help                Show help.
```

Percentage scales linearly between each fan's hardware minimum and maximum RPM,
so `100` is full blast and `0` is the fan's lowest supported speed.

`--fan N` (or `-f N`) targets a single fan by 0-indexed number; omit it to apply
to all fans. On a two-fan MacBook, fan 0 is the Left Fan and fan 1 is the Right Fan.

### Examples

```sh
sudo fan-run 100            # full blast, all fans
sudo fan-run 80             # 80% of the RPM range, all fans
sudo fan-run 100 --fan 0    # full blast on fan 0 only
sudo fan-run auto --fan 1   # return fan 1 to automatic control
sudo fan-run auto           # hand all fans back to macOS
fan-run status              # just look (no sudo needed)
fan-run                     # no arguments prints usage
```

## Why sudo?

Reading fan state is unprivileged. **Writing** fan speed is enforced by the SMC
firmware to require root, so any command that changes the fans must run under `sudo`.

## Install

Requires the Swift toolchain (Xcode or Command Line Tools). From the repo root:

```sh
./install.sh            # build and install the fan-run binary to /usr/local/bin
./install.sh --all      # also install the man page and zsh completion
./install.sh uninstall  # remove everything it installed
```

`install.sh` builds a release binary and copies it into place with `sudo` (writing
to `/usr/local/bin` needs root). Use `--man` or `--completion` to install just one
of the extras. After installing, `fan-run status`, `sudo fan-run 100`, etc. work
from anywhere.

> If `sudo` reports you are "not in the sudoers file" (common on managed Macs),
> grant yourself admin — e.g. via Privileges.app — and re-run.

### Manual install (alternative)

If you'd rather not use the script:

```sh
swift build -c release
sudo cp .build/release/fan-run /usr/local/bin/fan-run
sudo cp man/fan-run.1 /usr/share/man/man1/fan-run.1            # optional: man fan-run
sudo cp completions/_fan-run /usr/share/zsh/site-functions/    # optional: zsh completion
```

The zsh completion completes the `status`/`auto` commands, the `--fan`/`-f` flag,
and hints the fan indices (restart your shell after installing it).

## Tests

The suite covers the pure logic (argument parsing, RPM scaling and encoding, SMC
value decoding) as unit tests, plus read-only end-to-end tests that talk to the
real SMC. These run with no privileges:

```sh
swift test
```

A second tier of e2e tests actually spins the fans — including a per-fan spin-up
check that both fans physically ramp — and therefore needs root. They are skipped
unless `FANRUN_E2E=1` is set **and** the process is root. Give them their own
build directory so root-owned artifacts never clash with your normal `swift test`
runs:

```sh
sudo FANRUN_E2E=1 swift test --scratch-path .build-sudo
```

Using `--scratch-path .build-sudo` keeps the root-owned build output separate from
`.build/`. Without it, alternating between `swift test` and `sudo swift test` leaves
root-owned files in `.build/` that your normal runs can't overwrite. Both build
directories are gitignored.

## Returning to automatic control

A manual setting stays in effect until you run `sudo fan-run auto`, the machine
sleeps/wakes, or you reboot. When you're done holding a manual speed, run:

```sh
sudo fan-run auto
```

## Safety

This tool only ever raises or holds airflow — it will not drive a fan below its
hardware minimum, so the thermal risk is low. Still, manual fan control overrides
macOS's own thermal management; monitor temperatures and return to `auto` when done.
Use at your own risk.
