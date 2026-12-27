#!/bin/bash
# Builds Encore for your own iPhone and installs it. Run it again to update, or when a free Apple account's 7 days are over.
# Usually started by ../install.sh iphone. What needs you comes first, then it builds without you.
set -euo pipefail

ios="$(cd "$(dirname "$0")" && pwd)"
home="${ENCORE_HOME:-$HOME/.encore}"
tty="${ENCORE_TTY:-/dev/tty}"
beat="${ENCORE_WAIT:-3}"
mark="$ios/build/vpn-ready"           # Holds the iPhone that already has the VPN profile.
clash=com.nebula.clashmi
work="$(mktemp -d)"
served=""
trap 'rm -rf "$work"; [ -z "$served" ] || kill "$served" 2>/dev/null || true' EXIT

say() { printf '\n%s\n' "$*"; }
stop() { printf '\n%s\n' "$*" >&2; exit 1; }
answer() { printf '\n%s ' "$*" >&2; read -r reply <"$tty" || stop "Encore needs an answer here. Run this in a Terminal window."; }

# MARK: This Mac

need_xcode() {
    local found
    # Xcode can be installed while the Mac still uses the smaller command line tools.
    if ! xcodebuild -version >/dev/null 2>&1 && [ -d /Applications/Xcode.app ]; then
        export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
    fi
    found="$(xcodebuild -version 2>/dev/null | sed -n 's/^Xcode \([0-9]*\).*/\1/p')" || true
    if [ "${found:-0}" -lt 27 ]; then
        open "macappstore://apps.apple.com/app/id497799835" || true
        stop "Encore for iPhone needs Xcode 27 or later, which is free. Install it from the App Store, open it once, then run this again."
    fi
    until xcodebuild -checkFirstLaunchStatus >/dev/null 2>&1; do
        open -a Xcode || true
        answer "Xcode has to finish setting up. Agree to its terms in the window that opens, wait until it is done, then press Return."
    done
}

# Rust builds the part that talks to the iPhone, XcodeGen makes the Xcode project. Copies of our own if they are missing.
need_builders() {
    local version
    PATH="$PATH:$HOME/.cargo/bin"
    if ! command -v rustup >/dev/null 2>&1; then
        export RUSTUP_HOME="$home/rustup" CARGO_HOME="$home/cargo"
        PATH="$home/cargo/bin:$PATH"
        if ! command -v rustup >/dev/null 2>&1; then
            say "Getting Rust, about 1 GB on disk."
            curl -fsSL --proto '=https' https://sh.rustup.rs | sh -s -- -y --quiet --no-modify-path --profile minimal --default-toolchain none
        fi
    fi
    version="$(sed -n 's/^channel = "\(.*\)"/\1/p' "$ios/Native/RoamRunDevice/rust-toolchain.toml")"
    rustup toolchain install "$version" --profile minimal --target aarch64-apple-ios --no-self-update >/dev/null 2>"$work/rust" \
        || { cat "$work/rust" >&2; stop "Rust $version couldn't be installed. Check the internet connection and run this again."; }

    if ! command -v xcodegen >/dev/null 2>&1; then
        if [ ! -x "$home/xcodegen/bin/xcodegen" ]; then
            say "Getting XcodeGen."
            curl -fsSL --proto '=https' -o "$work/xcodegen.zip" https://github.com/yonaskolb/XcodeGen/releases/download/2.49.1/xcodegen.zip
            echo "85a9fc411a8d0c1679093b9cd56f6cc4d6b360758eb8a0819cc730e10730f63b  $work/xcodegen.zip" | shasum -a 256 -c - >/dev/null 2>&1 \
                || stop "The XcodeGen download isn't the expected file, so it wasn't used."
            unzip -q "$work/xcodegen.zip" -d "$work/xcodegen"
            mkdir -p "$home"; rm -rf "$home/xcodegen"
            mv "$(dirname "$(dirname "$(find "$work/xcodegen" -type f -path '*/bin/xcodegen' | head -1)")")" "$home/xcodegen"
        fi
        PATH="$home/xcodegen/bin:$PATH"
    fi
    export PATH
}

# MARK: The iPhone

# One line for each real iPhone within reach: id, iOS version, paired or not, Developer Mode, name.
phones() {
    xcrun devicectl list devices --quiet --timeout 10 --json-output "$work/phones.json" >/dev/null 2>&1 || return 0
    python3 -I - "$work/phones.json" <<'PY'
import json, sys
for one in json.load(open(sys.argv[1]))["result"]["devices"]:
    hard, soft, link = (one.get(k, {}) for k in ("hardwareProperties", "deviceProperties", "connectionProperties"))
    if hard.get("deviceType") != "iPhone" or hard.get("reality") != "physical" or link.get("tunnelState") == "unavailable":
        continue
    print(hard.get("udid", ""), soft.get("osVersionNumber") or "0", link.get("pairingState") or "no",
          soft.get("developerModeStatus") or "unknown", soft.get("name") or "iPhone", sep="\t")
PY
}
hint() { [ "$1" = "${told:-}" ] || { told="$1"; say "$1"; }; }

find_phone() {
    local all count pick="" line system paired mode
    while true; do
        all="$(phones)"
        count="$(printf '%s' "$all" | grep -c . || true)"
        if [ "$count" = 0 ]; then
            hint "Connect your iPhone to this Mac with a cable and unlock it."
            sleep "$beat"; continue
        fi
        if [ -n "$pick" ]; then line="$(printf '%s\n' "$all" | grep "^$pick	" || true)"
        elif [ "$count" = 1 ]; then line="$all"
        else
            say "Which iPhone?"
            printf '%s\n' "$all" | cut -f5 | nl -w1 -s'  '
            answer "Number:"
            case "$reply" in ''|*[!0-9]*) continue ;; esac
            line="$(printf '%s\n' "$all" | sed -n "${reply}p")"
        fi
        [ -n "$line" ] || { sleep "$beat"; continue; }
        IFS='	' read -r phone system paired mode name <<<"$line"
        pick="$phone"
        if [ "$paired" != paired ]; then
            hint "Unlock $name and tap Trust."
        elif [ "${system%%.*}" -lt 27 ]; then
            stop "$name has iOS $system. Encore needs iOS 27. Update it in Settings, General, Software Update."
        elif [ "$mode" != enabled ]; then
            hint "On $name, open Settings, Privacy & Security, Developer Mode, turn it on and let the iPhone restart. Then unlock it and tap Turn On."
        else
            say "$name is ready."
            return
        fi
        sleep "$beat"
    done
}
# The first contact often fails, above all over Wi-Fi, and works a moment later.
reach() {
    local tries
    for tries in 1 2 3; do "$@" >"$work/reach" 2>&1 && return; sleep "$beat"; done
    return 1
}
# Never takes "couldn't ask" for "isn't there": Encore would then be started in the middle of a task.
has_app() {
    until reach xcrun devicectl device info apps --device "$phone" --include-all-apps --quiet --timeout 30 --json-output "$work/apps.json"; do
        hint "This Mac can't reach $name. Unlock it and connect it with a cable."
    done
    python3 -I -c 'import json, sys; sys.exit(sys.argv[2] not in [a.get("bundleIdentifier") for a in json.load(open(sys.argv[1]))["result"]["apps"]])' "$work/apps.json" "$1"
}

# MARK: Your Apple account

# Teams Xcode knows: id, free or paid, name.
teams() {
    defaults export com.apple.dt.Xcode - 2>/dev/null | python3 -I -c '
import plistlib, sys
seen = {}
try: known = plistlib.loads(sys.stdin.buffer.read()).get("IDEProvisioningTeamByIdentifier", {})
except Exception: known = {}
for account in known.values():
    for team in account: seen[team["teamID"]] = ("free" if team.get("isFreeProvisioningTeam") else "paid", team.get("teamName", ""))
for team, (kind, name) in seen.items(): print(team, kind, name, sep="\t")'
}
find_team() {
    local all count
    # Kept once chosen. Another team or id would be another app to iOS, without its pairing, key and notes.
    grep -q '^DEVELOPMENT_TEAM *= *[A-Z0-9]' "$ios/Local.xcconfig" 2>/dev/null && return
    while true; do
        all="$(teams)"
        count="$(printf '%s' "$all" | grep -c . || true)"
        [ "$count" = 0 ] || break
        open -a Xcode || true
        answer "Sign in to Xcode with your Apple account: menu Xcode, Settings, Apple Accounts. A free account is enough. Then press Return."
    done
    team="$all"
    while [ "$count" -gt 1 ]; do
        say "Which Apple team should sign Encore?"
        printf '%s\n' "$all" | awk -F'\t' '{ print NR "  " $3 " (" $2 ")" }'
        answer "Number:"
        case "$reply" in ''|*[!0-9]*) continue ;; esac
        team="$(printf '%s\n' "$all" | sed -n "${reply}p")"
        [ -z "$team" ] || break
    done
    team="$(printf '%s' "$team" | cut -f1)"
    # An id can belong to one team only, so everyone gets their own.
    printf 'DEVELOPMENT_TEAM = %s\nENCORE_BUNDLE_ID = dev.encoreagent.phone.%s\n' "$team" "$(printf '%s' "$team" | tr '[:upper:]' '[:lower:]')" >"$ios/Local.xcconfig"
}

# MARK: Build and install

build() {
    local log="$ios/build/install.log" tries
    say "Building Encore. The first time takes several minutes. Keep the iPhone connected."
    mkdir -p "$ios/build"
    ENCORE_FETCH=1 "$ios/Tools/prepare.sh" free >"$log" 2>&1 || { tail -15 "$log" >&2; stop "Encore couldn't be built. The whole log is $log"; }
    for tries in 1 2; do
        if ( cd "$ios" && xcodebuild -project Encore.xcodeproj -scheme Encore -configuration Debug -destination "id=$phone" \
                -derivedDataPath build/signed -allowProvisioningUpdates -allowProvisioningDeviceRegistration build ) >"$log" 2>&1; then return; fi
        if [ "$tries" = 1 ] && grep -qE 'iOS [0-9.]+ (is not installed|Platform Not Installed)' "$log"; then
            say "Xcode still needs its iOS part. This is a large download."
            xcodebuild -downloadPlatform iOS || break
        else break; fi
    done
    grep -E 'error:' "$log" | sort -u | head -8 >&2 || tail -15 "$log" >&2
    stop "Encore couldn't be built. The whole log is $log"
}
install_app() {
    local tries
    say "Installing Encore on $name. Keep it unlocked."
    # This sometimes hangs, and works the next time.
    for tries in 1 2 3; do
        xcrun devicectl device install app --device "$phone" --timeout 120 --quiet \
            "$ios/build/signed/Build/Products/Debug-iphoneos/Encore.app" >"$work/install" 2>&1 && return
    done
    cat "$work/install" >&2
    stop "The iPhone didn't take the app. Unlock it, check the cable and run this again."
}

# MARK: The VPN that brings Encore back to its own phone. Until Encore has its own, Clash Mi does this.

send_profile() {
    local port="" address
    cat >"$work/Encore.yaml" <<'YAML'
# Lets Encore reach the iPhone it runs on, at 10.7.0.1. Everything else goes out directly, as without a VPN.
mode: rule
tun:
  enable: true
  loopback-address:
    - 10.7.0.1
proxies:
  - name: Direct
    type: direct
rules:
  - MATCH,DIRECT
YAML
    # Offers this one file to the iPhone over Wi-Fi, until it is fetched or 3 minutes have passed.
    python3 -I - "$work/Encore.yaml" "$work/port" "$work/sent" <<'PY' >/dev/null 2>&1 &
import http.server, pathlib, sys, time
profile, port, sent = map(pathlib.Path, sys.argv[1:])
class One(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path != "/Encore.yaml": return self.send_error(404)
        body = profile.read_bytes()
        self.send_response(200)
        self.send_header("Content-Type", "text/yaml")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
        sent.touch()
server = http.server.HTTPServer(("", 0), One)
server.timeout = 1
port.with_suffix(".new").write_text(str(server.server_port))
port.with_suffix(".new").rename(port)
end = time.monotonic() + 180
while time.monotonic() < end: server.handle_request()
PY
    served=$!
    while [ ! -s "$work/port" ]; do kill -0 "$served" 2>/dev/null || return 1; sleep 0.1; done
    port="$(cat "$work/port")"
    address="http%3A%2F%2F$(scutil --get LocalHostName).local%3A$port%2FEncore.yaml"
    reach xcrun devicectl device process launch --device "$phone" --timeout 30 --quiet --terminate-existing \
        --payload-url "clash://install-config?name=Encore&url=$address" "$clash" || return 1
    say "Clash Mi opens on the iPhone with a profile called Encore. Add it. If your Mac asks about incoming connections, allow them."
    answer "Press Return when the profile is there."
    [ -e "$work/sent" ]
}
set_up_vpn() {
    [ "$(cat "$mark" 2>/dev/null)" != "$phone" ] || return 0
    if has_app "$clash"; then
        answer "Is Clash Mi already set up for Encore? (y/n)"
        case "$reply" in [yY]*) printf '%s' "$phone" >"$mark"; return ;; esac
    else
        reach xcrun devicectl device process launch --device "$phone" --timeout 30 --quiet \
            --payload-url "https://apps.apple.com/app/id6744321968" com.apple.AppStore || true
        say "Encore needs a VPN app that connects the iPhone to itself. Install Clash Mi from the App Store on your iPhone, where its page should be open. It is free."
        until has_app "$clash"; do sleep "$beat"; done
    fi
    if ! send_profile; then
        cp "$work/Encore.yaml" "$ios/build/Encore.yaml"
        open -R "$ios/build/Encore.yaml" || true
        answer "The profile didn't reach Clash Mi. Send Encore.yaml, now shown in Finder, to the iPhone with AirDrop and add it in Clash Mi. Then press Return."
    fi
    answer "In Clash Mi, choose Encore and turn the VPN on. Allow it when iOS asks. Then press Return."
    printf '%s' "$phone" >"$mark"
}

first_start() {
    until reach xcrun devicectl device process launch --device "$phone" --timeout 30 --quiet "$id"; do
        answer "On the iPhone, open Settings, General, VPN & Device Management, tap your Apple account and trust it. Unlock the iPhone and press Return."
    done
    say "Encore is open on $name. It shows the last steps: pair the iPhone once and enter your OpenRouter key."
}

need_xcode
find_phone
find_team
id="$(cat "$ios/Config.xcconfig" "$ios/Local.xcconfig" | sed -n 's/^ENCORE_BUNDLE_ID *= *//p' | tail -1)"
known=0; if has_app "$id"; then known=1; fi
[ "$known" = 0 ] || answer "Encore is replaced on $name, which ends what it is doing. Press Return when it is idle."
need_builders
build
install_app
set_up_vpn
# Starting Encore from here a second time could cut a task off, so after an update it is yours to open.
if [ "$known" = 0 ]; then first_start; else say "Encore is updated on $name."; fi
say "With a free Apple account Encore stops opening after 7 days, with a paid one after a year. Run this again before then. Your notes and key stay."
