# mac-fan-runner

`fan-run` — a tiny command-line tool to set your Mac's fan speed by percentage.

Built for **Apple Silicon** (developed on an M2 Pro). It talks to the SMC through
IOKit — no kernel extension, no background daemon, no Apple Developer account.

## Usage

```
fan-run <percent>   Set all fans to <percent>% (0–100). Requires sudo.
fan-run auto        Return all fans to automatic control. Requires sudo.
fan-run status      Show per-fan mode, min/max, actual and target RPM.
```

Percentage scales linearly between each fan's hardware minimum and maximum RPM,
so `100` is full blast and `0` is the fan's lowest supported speed.

### Examples

```sh
sudo fan-run 100     # full blast
sudo fan-run 80      # 80% of the RPM range
sudo fan-run auto    # hand control back to macOS
fan-run status       # just look (no sudo needed)
```

## Why sudo?

Reading fan state is unprivileged. **Writing** fan speed is enforced by the SMC
firmware to require root, so any command that changes the fans must run under `sudo`.

## Build & install

Requires the Swift toolchain (Xcode or Command Line Tools).

```sh
swift build -c release
sudo cp .build/release/fan-run /usr/local/bin/fan-run
```

Then `fan-run status`, `sudo fan-run 100`, etc. work from anywhere.

## Tests

Unit tests and safe read-only end-to-end tests run with no privileges:

```sh
swift test
```

A second tier of e2e tests actually spins the fans and therefore needs root. They
are skipped unless `FANRUN_E2E=1` is set **and** the process is root. Give them
their own build directory so root-owned artifacts never clash with your normal
`swift test` runs:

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
