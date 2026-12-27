#!/bin/bash
# Modified by the Encore project (2026-12-27): installs from the web too, gets what is missing, and hands over to the iPhone installer.
#
# Installs Encore on this Mac, or on your iPhone. In the project folder:
#   ./install.sh            the Mac app, built into app/build
#   ./install.sh iphone     the iPhone app, for your own iPhone
# From the website, without the project folder:
#   curl -fsSL <website>/install.sh | bash
#   curl -fsSL <website>/install.sh | bash -s iphone
# That way the code goes into ~/.encore and the Mac app into Applications. Run it again to update.
# It never asks for an administrator password itself. Installing Apple's tools can.
set -euo pipefail

# Where the code can be downloaded. The website fills this in from site/src/site.ts.
repo=""
repo="${ENCORE_REPO:-$repo}"

home="${ENCORE_HOME:-$HOME/.encore}"
apps="${ENCORE_APPS:-/Applications}"
tty="${ENCORE_TTY:-/dev/tty}"   # The script itself arrives on standard input, so answers come from the keyboard.
record="$HOME/Library/Application Support/Skydive-Agent/brain.json"

say() { printf '\n%s\n' "$*"; }
stop() { printf '\n%s\n' "$*" >&2; exit 1; }
pause() { printf '\n%s ' "$*"; read -r _ <"$tty" || stop "Encore needs an answer here. Run this in a Terminal window."; }

# Apple's command line tools: the Swift compiler, git and Python.
need_tools() {
    if ! xcrun --find swift >/dev/null 2>&1; then
        say "Encore needs Apple's command line tools. Click Install in the window that opens. This goes on by itself afterwards."
        xcode-select --install >/dev/null 2>&1 || true
        until xcrun --find swift >/dev/null 2>&1; do sleep "${ENCORE_WAIT:-5}"; done
    fi
}

# uv gets Python and the packages. A copy of our own, if there is none, so nothing else on the Mac changes.
need_uv() {
    PATH="$PATH:$HOME/.local/bin:$home/bin"
    command -v uv >/dev/null 2>&1 && return
    say "Getting uv, which installs Python and the packages."
    curl -fsSL --proto '=https' https://astral.sh/uv/install.sh | UV_UNMANAGED_INSTALL="$home/bin" sh >/dev/null
}

# The newest code. What belongs to this Mac stays: settings, logs, your Apple team and finished builds.
fetch() {
    [ -n "$repo" ] || stop "This copy of the installer doesn't know where Encore's code is. Get it from the website."
    say "Getting Encore's code."
    new="$(mktemp -d)"
    trap 'rm -rf "$new"' EXIT
    curl -fsSL --proto '=https' "$repo/archive/refs/heads/main.tar.gz" -o "$new/code.tar.gz"
    mkdir "$new/code"
    tar -xzf "$new/code.tar.gz" -C "$new/code" --strip-components 1
    [ -f "$new/code/app/scripts/bundle.sh" ] || stop "The download isn't Encore's code. Nothing was changed."
    mkdir -p "$home/code"
    rsync -a --delete --exclude=/.venv --exclude=/runs --exclude=/.env.local --exclude=/eyes/models --exclude=/app/.build \
        --exclude=/ios/build --exclude=/ios/Encore.xcodeproj --exclude=/ios/Local.xcconfig "$new/code/" "$home/code/"
}

quit_encore() {
    while pgrep -x Encore >/dev/null 2>&1; do pause "Encore is open. Quit it, then press Return."; done
}

mac() {
    local root="$1" web="$2" out="" before=0 log="$HOME/Library/Logs/Encore-install.log"
    quit_encore
    need_uv
    say "Getting Python and the packages."
    ( cd "$root" && uv sync --locked --no-dev )
    ( cd "$root" && .venv/bin/python -c "
from skydive_agent.audio.vad import make_vad
from skydive_agent.config import load_config
make_vad(load_config('config.toml').vad)" ) || stop "The packages are there, but Encore's voice detector doesn't start."

    say "Building Encore. The first time takes a few minutes."
    if [ "$web" = 1 ]; then
        [ -w "$apps" ] || { apps="$HOME/Applications"; mkdir -p "$apps"; }
        out="$apps"
        [ -d "$out/Encore.app" ] && before=1
        mkdir -p "$(dirname "$log")"
        SKYDIVE_BUNDLE_OUT="$out" "$root/app/scripts/bundle.sh" >"$log" 2>&1 \
            || { grep -E 'error:' "$log" | head -8 >&2 || tail -15 "$log" >&2; stop "Encore couldn't be built. The whole log is $log"; }
        # Built without a certificate, every version is a new app to macOS. It would go on showing the old permission
        # as given while refusing it, so take it back and let macOS ask again.
        if [ "$before" = 1 ] && codesign -dv "$out/Encore.app" 2>&1 | grep -q '^Signature=adhoc'; then
            for what in ScreenCapture Accessibility; do tccutil reset "$what" ai.miniskydive.app >/dev/null 2>&1 || true; done
        fi
        open "$out/Encore.app"
        say "Encore is in $out and open."
    else
        "$root/app/scripts/bundle.sh"
        say "Encore is installed. Open it with ./start_app.sh"
    fi
    cat <<'TXT'

1  Allow Screen Recording and Accessibility when macOS asks, then reopen Encore.
2  In Settings, Model, paste your key. An OpenRouter key works with the settings Encore comes with.
3  Type a request in the bar and press Return.
TXT
}

# Everything runs from here, on the last line, so a download that breaks off does nothing.
main() {
    local what="${1:-mac}" here="" root web=0 other
    case "$what" in mac|iphone) ;; *) stop "Use ./install.sh for the Mac app, or ./install.sh iphone for the iPhone app." ;; esac
    [ "$(uname -s)" = Darwin ] || stop "Encore can only be installed from a Mac."
    [ "$(id -u)" != 0 ] || stop "Run this without sudo."
    [ "$(sw_vers -productVersion | cut -d. -f1)" -ge 14 ] || stop "Encore needs macOS 14 or later."

    # A file on disk has a folder. Piped into bash, there is none.
    [ -f "${BASH_SOURCE[0]:-}" ] && here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    if [ -n "$here" ] && [ -f "$here/app/scripts/bundle.sh" ]; then
        root="$here"
    else
        root="$home/code" web=1
        # Two copies would fight over the same permissions and settings.
        if [ "$what" = mac ] && [ -f "$record" ]; then
            other="$(plutil -extract root raw -o - "$record" 2>/dev/null || true)"
            if [ -n "$other" ] && [ "$other" != "$root" ] && [ -f "$other/install.sh" ]; then
                stop "Encore is already installed from $other. Nothing was changed. To update it, run install.sh there."
            fi
        fi
    fi
    [ "$what" = iphone ] || need_tools
    [ "$web" = 0 ] || fetch
    if [ "$what" = iphone ]; then
        "$root/ios/install.sh"
    else
        mac "$root" "$web"
    fi
}
main "$@"
