"""The two installers, with stand-ins for Apple's tools, the network and the iPhone. Nothing real is built, installed or signed in."""
import json
import os
import plistlib
import shutil
import signal
import subprocess
from pathlib import Path
from types import SimpleNamespace

import pytest

ROOT = Path(__file__).resolve().parents[1]
PHONE = {
    "hardwareProperties": {"deviceType": "iPhone", "reality": "physical", "udid": "PHONE-1"},
    "deviceProperties": {"osVersionNumber": "27.2.1", "developerModeStatus": "enabled", "name": "Test phone"},
    "connectionProperties": {"pairingState": "paired", "tunnelState": "disconnected"},
}
FREE = {"isFreeProvisioningTeam": True, "teamID": "FREE123456", "teamName": "Someone"}
PAID = {"isFreeProvisioningTeam": False, "teamID": "PAID123456", "teamName": "Someone Ltd"}

# Answers for every outside program the scripts call. Each call is noted, so a test can ask what happened.
FAKE = r"""#!/bin/bash
me="$(basename "$0")"
printf '%s %s\n' "$me" "$*" >>"$FAKES/calls"
after() { while [ $# -gt 1 ]; do [ "$1" = "$want" ] && { printf '%s' "$2"; return; }; shift; done; }
case "$me" in
    xcodebuild)
        case "$*" in
            -version) [ -e "$FAKES/no-xcode" ] && exit 1; printf 'Xcode 27.3\nBuild version 27C47\n' ;;
            *Encore.xcodeproj*) [ -e "$FAKES/build-fails" ] && { echo "error: No profiles found"; exit 65; }; exit 0 ;;
        esac ;;
    xcrun)
        want=--json-output; file="$(after "$@")"
        case "$*" in
            *"list devices"*)
                # The next answer each time, and the last one from then on.
                n=$(( $(cat "$FAKES/asked" 2>/dev/null || echo 0) + 1 )); echo $n >"$FAKES/asked"
                while [ ! -e "$FAKES/phones-$n.json" ]; do n=$((n - 1)); done
                cp "$FAKES/phones-$n.json" "$file" ;;
            *"info apps"*) [ -e "$FAKES/unreachable" ] && { rm "$FAKES/unreachable"; exit 1; }; cp "$FAKES/apps.json" "$file" ;;
            *"install app"*) [ -e "$FAKES/install-hangs" ] && { rm "$FAKES/install-hangs"; exit 1; }; exit 0 ;;
            *com.apple.AppStore*) echo '{"result": {"apps": [{"bundleIdentifier": "com.nebula.clashmi"}]}}' >"$FAKES/apps.json" ;;
            *install-config*) [ -e "$FAKES/no-wifi" ] && exit 1
                url="$(printf '%s' "$*" | sed 's/.*url=\([^ ]*\).*/\1/; s/%3A/:/g; s/%2F/\//g; s/this-mac.local/127.0.0.1/')"
                /usr/bin/curl -fsS "$url" >"$FAKES/profile" ;;
        esac ;;
    defaults) cat "$FAKES/xcode.plist" ;;
    scutil) echo this-mac ;;
    pgrep) exit 1 ;;
    curl)
        want=-o; file="$(after "$@")"
        case "$*" in *archive/refs/heads/main.tar.gz*) cp "$FAKES/code.tar.gz" "$file" ;; esac ;;
    uv) mkdir -p .venv/bin; printf '#!/bin/bash\n' >.venv/bin/python; chmod +x .venv/bin/python ;;
    codesign) echo "Signature=adhoc" ;;
esac
exit 0
"""
TOOLS = "xcodebuild xcrun defaults scutil open pgrep curl uv codesign tccutil rustup xcodegen xcode-select".split()


class Mac:
    """A Mac with its own home folder, where only the scripts are real."""

    def __init__(self, tmp):
        self.home, self.fakes, self.project = tmp / "home", tmp / "fakes", tmp / "project"
        self.apps = tmp / "Applications"
        for folder in (self.home, self.fakes, self.apps):
            folder.mkdir()
        bin = tmp / "bin"
        bin.mkdir()
        for tool in TOOLS:
            (bin / tool).write_text(FAKE)
            (bin / tool).chmod(0o755)
        self.env = {
            "PATH": f"{bin}:/usr/bin:/bin:/usr/sbin:/sbin", "HOME": str(self.home), "FAKES": str(self.fakes), "TMPDIR": str(tmp),
            "ENCORE_WAIT": "0", "ENCORE_APPS": str(self.apps), "ENCORE_TTY": str(tmp / "answers"), "ENCORE_REPO": "https://example.test/encore",
        }
        self.answers()
        self.phones([PHONE])
        self.installed()
        self.teams(FREE)
        self.make_project(self.project)

    def make_project(self, folder):
        for name in ("install.sh", "ios/install.sh", "ios/Config.xcconfig", "ios/Native/RoamRunDevice/rust-toolchain.toml"):
            (folder / name).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy(ROOT / name, folder / name)
        for name, text in {
            "ios/Tools/prepare.sh": 'echo "prepare $*" >>"$FAKES/calls"\n',
            "app/scripts/bundle.sh": '[ ! -e "$FAKES/bundle-fails" ] || { echo "x.swift:1: error: broken"; exit 1; }\necho "bundle ${SKYDIVE_BUNDLE_OUT:-app/build}" >>"$FAKES/calls"\n[ -z "${SKYDIVE_BUNDLE_OUT:-}" ] || mkdir -p "$SKYDIVE_BUNDLE_OUT/Encore.app"\n',
        }.items():
            (folder / name).parent.mkdir(parents=True, exist_ok=True)
            (folder / name).write_text("#!/bin/bash\n" + text)
            (folder / name).chmod(0o755)

    def answers(self, *lines):
        """One line for each question. Read one after the other through a pipe, like a keyboard."""
        self.lines = lines

    def phones(self, *looks):
        for i, look in enumerate(looks, 1):
            (self.fakes / f"phones-{i}.json").write_text(json.dumps({"result": {"devices": look}}))

    def installed(self, *ids):
        (self.fakes / "apps.json").write_text(json.dumps({"result": {"apps": [{"bundleIdentifier": i} for i in ids]}}))

    def teams(self, *teams):
        (self.fakes / "xcode.plist").write_bytes(plistlib.dumps({"IDEProvisioningTeamByIdentifier": {"account": list(teams)}}))

    def run(self, *command, stdin=None):
        # A pipe that stays open hands each question the next line, as a keyboard does.
        read, write = os.pipe()
        os.write(write, "".join(line + "\n" for line in self.lines).encode())
        os.close(write)
        try:
            script = subprocess.Popen(command, env=self.env | {"ENCORE_TTY": f"/dev/fd/{read}"}, pass_fds=[read], cwd=self.home, text=True,
                                      stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, start_new_session=True)
            said, _ = script.communicate(stdin, timeout=60)
        except subprocess.TimeoutExpired:
            os.killpg(script.pid, signal.SIGKILL)   # Its children too, or one that waits for an iPhone would wait forever.
            raise
        finally:
            os.close(read)
        return SimpleNamespace(returncode=script.returncode, said=said)

    @property
    def calls(self):
        file = self.fakes / "calls"
        return file.read_text() if file.exists() else ""

    def iphone(self):
        return self.run(str(self.project / "ios/install.sh"))

    def web(self, *args):
        """As from the website: only the script, on standard input."""
        code = self.fakes / "encore-main"
        shutil.rmtree(code, ignore_errors=True)
        self.make_project(code)
        subprocess.run(["tar", "-czf", self.fakes / "code.tar.gz", "-C", self.fakes, "encore-main"], check=True)
        return self.run("/bin/bash", "-s", *args, stdin=(ROOT / "install.sh").read_text())


@pytest.fixture
def mac(tmp_path):
    return Mac(tmp_path)


def test_from_the_web_the_mac_app_goes_into_applications(mac):
    done = mac.web()
    assert done.returncode == 0, done.said
    assert f"bundle {mac.apps}" in mac.calls and f"open {mac.apps}/Encore.app" in mac.calls
    assert (mac.home / ".encore/code/install.sh").exists()
    assert "tccutil" not in mac.calls   # Nothing to ask again the first time.


def test_a_failed_mac_build_shows_why_and_opens_nothing(mac):
    (mac.fakes / "bundle-fails").touch()
    done = mac.web()
    assert done.returncode == 1 and "error: broken" in done.said and "open " not in mac.calls


def test_an_update_keeps_what_belongs_to_this_mac(mac):
    mac.web()
    code = mac.home / ".encore/code"
    for name in (".env.local", "runs/log", "ios/Local.xcconfig", "ios/build/vpn-ready", "eyes/models/iris"):
        (code / name).parent.mkdir(parents=True, exist_ok=True)
        (code / name).write_text("mine")
    (code / "removed-since.py").write_text("old")
    done = mac.web()
    assert done.returncode == 0, done.said
    for name in (".env.local", "runs/log", "ios/Local.xcconfig", "ios/build/vpn-ready", "eyes/models/iris"):
        assert (code / name).read_text() == "mine"
    assert not (code / "removed-since.py").exists()
    # Without a certificate macOS has to be asked again, or it shows a permission it no longer honours.
    assert "tccutil reset ScreenCapture ai.miniskydive.app" in mac.calls


def test_an_encore_installed_from_a_folder_is_left_alone(mac):
    record = mac.home / "Library/Application Support/Skydive-Agent/brain.json"
    record.parent.mkdir(parents=True)
    record.write_text(json.dumps({"python": "x", "root": str(mac.project)}))
    done = mac.web()
    assert done.returncode == 1 and "already installed" in done.said and str(mac.project) in done.said
    assert not (mac.home / ".encore").exists() and "bundle" not in mac.calls


def test_in_the_project_folder_nothing_is_downloaded(mac):
    done = mac.run(str(mac.project / "install.sh"))
    assert done.returncode == 0, done.said
    assert "bundle app/build" in mac.calls and "curl" not in mac.calls and "open" not in mac.calls


def test_a_download_that_breaks_off_does_nothing(mac):
    script = (ROOT / "install.sh").read_text()
    for part in (0.3, 0.6, 0.9):
        mac.run("/bin/bash", "-s", stdin=script[: int(len(script) * part)])
    assert mac.calls == "" and not (mac.home / ".encore").exists()


def test_without_an_address_it_says_so(mac):
    mac.env["ENCORE_REPO"] = ""
    done = mac.run("/bin/bash", "-s", stdin=(ROOT / "install.sh").read_text())
    assert done.returncode == 1 and "doesn't know where" in done.said


def test_the_iphone_installer_from_the_web(mac):
    mac.answers("", "", "")
    done = mac.web("iphone")
    assert done.returncode == 0, done.said
    assert "prepare free" in mac.calls and "install app --device PHONE-1" in mac.calls and "bundle " not in mac.calls
    assert "Install Clash Mi" in done.said and "10.7.0.1" in (mac.fakes / "profile").read_text()


def test_a_first_install_sets_up_everything(mac):
    mac.installed("com.nebula.clashmi")
    mac.answers("n", "", "")   # Clash Mi isn't set up; the profile is there; the VPN is on.
    done = mac.iphone()
    assert done.returncode == 0, done.said
    assert (mac.project / "ios/Local.xcconfig").read_text() == \
        "DEVELOPMENT_TEAM = FREE123456\nENCORE_BUNDLE_ID = dev.encoreagent.phone.free123456\n"
    assert "-destination id=PHONE-1" in mac.calls and "-allowProvisioningDeviceRegistration" in mac.calls
    assert "10.7.0.1" in (mac.fakes / "profile").read_text()   # Clash Mi really could fetch it.
    assert "process launch --device PHONE-1 --timeout 30 --quiet dev.encoreagent.phone.free123456" in mac.calls


def test_an_update_keeps_the_team_and_never_starts_encore(mac):
    (mac.project / "ios/Local.xcconfig").write_text("DEVELOPMENT_TEAM = MINE123456\n")
    (mac.project / "ios/build").mkdir()
    (mac.project / "ios/build/vpn-ready").write_text("PHONE-1")
    mac.installed("dev.encoreagent.phone", "com.nebula.clashmi")
    mac.answers("")   # Only: Encore is idle.
    done = mac.iphone()
    assert done.returncode == 0, done.said
    assert (mac.project / "ios/Local.xcconfig").read_text() == "DEVELOPMENT_TEAM = MINE123456\n"
    assert "process launch" not in mac.calls and "is updated" in done.said


def test_an_iphone_that_doesnt_answer_at_once_isnt_taken_for_a_new_one(mac):
    # Seen on a real iPhone over Wi-Fi: the first two questions failed. Encore was then started as after a first install.
    (mac.fakes / "unreachable").touch()
    (mac.project / "ios/build").mkdir()
    (mac.project / "ios/build/vpn-ready").write_text("PHONE-1")
    mac.installed("dev.encoreagent.phone.free123456")
    mac.answers("")
    done = mac.iphone()
    assert done.returncode == 0, done.said
    assert "process launch" not in mac.calls and "is updated" in done.said


def test_it_waits_for_the_iphone_and_says_what_to_do(mac):
    def phone(**changes):
        return {k: v | {n: x for n, x in changes.items() if n in v} for k, v in PHONE.items()}

    mac.phones([], [phone(pairingState="unpaired")], [phone(developerModeStatus="disabled")], [PHONE])
    mac.installed("com.nebula.clashmi")
    mac.answers("y")
    done = mac.iphone()
    assert done.returncode == 0, done.said
    said = [done.said.index(words) for words in ("with a cable", "tap Trust", "Developer Mode", "is ready")]
    assert said == sorted(said)


def test_an_old_ios_stops_before_anything_is_built(mac):
    mac.phones([PHONE | {"deviceProperties": PHONE["deviceProperties"] | {"osVersionNumber": "26.5"}}])
    done = mac.iphone()
    assert done.returncode == 1 and "needs iOS 27" in done.said and "prepare" not in mac.calls


def test_with_two_teams_you_choose(mac):
    mac.teams(FREE, PAID)
    mac.installed("com.nebula.clashmi")
    mac.answers("2", "y")
    done = mac.iphone()
    assert done.returncode == 0, done.said
    assert "PAID123456" in (mac.project / "ios/Local.xcconfig").read_text()


def test_simulators_and_iphones_out_of_reach_dont_count(mac):
    simulated = PHONE | {"hardwareProperties": PHONE["hardwareProperties"] | {"reality": "simulated", "udid": "SIM"}}
    away = PHONE | {"hardwareProperties": PHONE["hardwareProperties"] | {"udid": "AWAY"},
                    "connectionProperties": {"pairingState": "paired", "tunnelState": "unavailable"}}
    mac.phones([simulated, away, PHONE])
    mac.installed("com.nebula.clashmi")
    mac.answers("y")
    done = mac.iphone()
    assert done.returncode == 0, done.said
    assert "Which iPhone" not in done.said


def test_an_install_that_hangs_is_tried_again(mac):
    (mac.fakes / "install-hangs").touch()
    mac.installed("com.nebula.clashmi")
    mac.answers("y")
    done = mac.iphone()
    assert done.returncode == 0, done.said
    assert mac.calls.count("install app") == 2


def test_a_failed_build_shows_why_and_installs_nothing(mac):
    (mac.fakes / "build-fails").touch()
    done = mac.iphone()
    assert done.returncode == 1 and "No profiles found" in done.said and "install app" not in mac.calls


def test_a_profile_that_doesnt_arrive_can_be_sent_by_hand(mac):
    (mac.fakes / "no-wifi").touch()
    mac.installed("com.nebula.clashmi")
    mac.answers("n", "", "")
    done = mac.iphone()
    assert done.returncode == 0, done.said
    assert "AirDrop" in done.said and "10.7.0.1" in (mac.project / "ios/build/Encore.yaml").read_text()


def test_without_xcode_it_opens_the_app_store(mac):
    (mac.fakes / "no-xcode").touch()
    done = mac.iphone()
    assert done.returncode == 1 and "needs Xcode 27" in done.said and "macappstore" in mac.calls
