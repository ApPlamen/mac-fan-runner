#!/usr/bin/env bash
#
# install.sh — build and install fan-run.
#
# Usage:
#   ./install.sh                build + install the binary to /usr/local/bin
#   ./install.sh --man          also install the man page
#   ./install.sh --completion   also install the zsh completion
#   ./install.sh --all          binary + man page + completion
#   ./install.sh uninstall      remove binary, man page, and completion
#   ./install.sh --help         show this help
#
# Writing to /usr/local/bin and /usr/share needs root, so the install/uninstall
# steps use sudo. Reading fan state with `fan-run status` never needs root.

set -euo pipefail

# Always operate from the repo root (the directory this script lives in).
cd "$(dirname "$0")"

readonly BIN_SRC=".build-release/release/fan-run"
readonly BIN_DST="/usr/local/bin/fan-run"
readonly MAN_SRC="man/fan-run.1"
readonly MAN_DST="/usr/share/man/man1/fan-run.1"
readonly COMP_SRC="completions/_fan-run"
readonly COMP_DST="/usr/share/zsh/site-functions/_fan-run"

usage() {
    sed -n '3,15p' "$0" | sed 's/^# \{0,1\}//'
}

info() { printf '%s\n' "$*"; }
err()  { printf 'install.sh: %s\n' "$*" >&2; }

# Run a command under sudo, explaining why, with a friendly message if the
# user's account cannot sudo (e.g. a managed Mac — elevate via Privileges.app).
run_sudo() {
    info "→ sudo $*"
    if ! sudo "$@"; then
        err "that step needs administrator rights."
        err "if sudo reports you are 'not in the sudoers file', grant yourself"
        err "admin (e.g. via Privileges.app) and re-run this script."
        exit 1
    fi
}

preflight() {
    if [ "$(uname -m)" != "arm64" ]; then
        err "fan-run supports Apple Silicon (arm64) only; this machine is $(uname -m)."
        exit 1
    fi
    if ! command -v swift >/dev/null 2>&1; then
        err "the Swift toolchain was not found. Install Xcode or the Command Line"
        err "Tools:  xcode-select --install"
        exit 1
    fi
}

build() {
    info "Building fan-run (release)…"
    # Build into a dedicated scratch path so a root-owned .build/ (left by sudo
    # test runs) can't break the build.
    swift build -c release --scratch-path .build-release
    if [ ! -x "$BIN_SRC" ]; then
        err "build did not produce $BIN_SRC"
        exit 1
    fi
}

install_binary() {
    run_sudo install -m 755 "$BIN_SRC" "$BIN_DST"
    info "Installed binary → $BIN_DST"
}

install_man() {
    run_sudo install -m 644 "$MAN_SRC" "$MAN_DST"
    info "Installed man page → $MAN_DST  (try: man fan-run)"
}

install_completion() {
    run_sudo install -m 644 "$COMP_SRC" "$COMP_DST"
    info "Installed zsh completion → $COMP_DST  (restart your shell)"
}

verify() {
    if "$BIN_DST" --help >/dev/null 2>&1; then
        info "Done. Try:  fan-run status"
    else
        err "installed binary did not run cleanly — check $BIN_DST"
        exit 1
    fi
}

uninstall() {
    local removed=0
    for path in "$BIN_DST" "$MAN_DST" "$COMP_DST"; do
        if [ -e "$path" ]; then
            run_sudo rm -f "$path"
            info "Removed $path"
            removed=1
        fi
    done
    if [ "$removed" -eq 0 ]; then
        info "Nothing to remove — fan-run was not installed in the standard paths."
    fi
}

main() {
    local do_man=0 do_completion=0

    for arg in "$@"; do
        case "$arg" in
            -h|--help|help) usage; exit 0 ;;
            uninstall)      uninstall; exit 0 ;;
            --man)          do_man=1 ;;
            --completion)   do_completion=1 ;;
            --all)          do_man=1; do_completion=1 ;;
            *)
                err "unknown argument: '$arg'"
                echo
                usage
                exit 1
                ;;
        esac
    done

    preflight
    build
    install_binary
    [ "$do_man" -eq 1 ] && install_man
    [ "$do_completion" -eq 1 ] && install_completion
    verify
}

main "$@"
