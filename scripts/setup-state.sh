#!/usr/bin/env bash
# Open Shuttle Dev as someone whose agents aren't set up, without touching the real sign-ins.
# See docs/notes/implementation-notes.md#seeing-the-setup-states
set -euo pipefail

usage() {
    cat >&2 <<'USAGE'
Usage: scripts/setup-state.sh none|signed-out|both [--keep]   No agent, Claude Code signed out, or both signed out.
       scripts/setup-state.sh install claude|codex            Add an agent while the app runs.
       scripts/setup-state.sh clean                           Remove the folder and its keychain entry.

Everything is in build/setup-state. --keep opens it as it was left, sign-ins included.
USAGE
    exit 2
}

cd "$(dirname "$0")/.."
root=$(pwd -P)
folder="$root/build/setup-state"
app="$root/build/Shuttle Dev.app"
brew=/opt/homebrew
[ -d "$brew/Caskroom" ] || brew=/usr/local

install() {
    local cask link target
    case "$1" in claude) cask=claude-code@latest ;; codex) cask=codex ;; *) usage ;; esac
    [ -d "$folder/brew" ] || { echo "Open a state first." >&2; exit 1; }
    link=$(readlink "$brew/bin/$1") || { echo "Homebrew has no $1." >&2; exit 1; }
    case "$link" in "$brew/Caskroom/$cask/"*) ;; *) echo "$1 isn't from the cask $cask: $link" >&2; exit 1 ;; esac
    target="$folder/brew/Caskroom/$cask"
    if [ ! -d "$target" ]; then
        mkdir -p "$folder/brew/Caskroom"
        cp -cR "$brew/Caskroom/$cask" "$target"
    fi
    ln -sfn "$folder/brew/${link#"$brew"/}" "$folder/brew/bin/$1"
}

# Claude Code names its keychain entry after its config folder. The real one has no suffix.
forget_sign_in() {
    local suffix entry
    suffix=$(printf '%s' "$folder/claude" | shasum -a 256 | cut -c1-8)
    [[ "$suffix" =~ ^[0-9a-f]{8}$ ]] || { echo "No name for the keychain entry." >&2; exit 1; }
    entry="Claude Code-credentials-$suffix"
    if security find-generic-password -s "$entry" > /dev/null 2>&1; then
        security delete-generic-password -s "$entry" > /dev/null
        echo "Removed the keychain entry $entry."
    fi
}

remove() {
    forget_sign_in
    [ -e "$folder" ] || return 0
    [ -f "$folder/.shuttle-setup-state" ] || { echo "$folder isn't this script's, so it stays." >&2; exit 1; }
    rm -rf "$folder"
}

refuse_while_open() {
    if pgrep -x "Shuttle Dev" > /dev/null; then echo "Quit Shuttle Dev first." >&2; exit 1; fi
}

keep=
case "${1:-}" in
    install) [ $# -eq 2 ] || usage; install "$2"; exit ;;
    clean) [ $# -eq 1 ] || usage; refuse_while_open; remove; exit ;;
    none|signed-out|both) ;;
    *) usage ;;
esac
case "${2:-}" in "") ;; --keep) keep=1 ;; *) usage ;; esac

[ -d "$app" ] || { echo "Build Shuttle Dev first: scripts/build.sh" >&2; exit 1; }
refuse_while_open
if [ -z "$keep" ] || [ ! -f "$folder/.shuttle-setup-state" ]; then
    remove
    mkdir -p "$folder"/{brew/bin,claude,codex,home,storage}
    touch "$folder/.shuttle-setup-state"
    case "$1" in
        signed-out) install claude ;;
        both) install claude; install codex ;;
    esac
fi
# As from Finder: open hands the shell's variables on, and a gateway among them counts as an agent that works.
env -i HOME="$HOME" USER="$USER" PATH=/usr/bin:/bin:/usr/sbin:/sbin open --env SHUTTLE_SETUP_FOLDER="$folder" "$app"
