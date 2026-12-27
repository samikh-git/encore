"""The ./dev script: which checks a change needs, and what a commit must not contain."""
import argparse
import importlib.machinery
import importlib.util
import pathlib
import shutil
import subprocess

import pytest

SCRIPT = pathlib.Path(__file__).resolve().parent.parent / "dev"


def load():
    loader = importlib.machinery.SourceFileLoader("dev", str(SCRIPT))
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader("dev", loader))
    loader.exec_module(module)
    return module


@pytest.fixture
def dev(tmp_path, monkeypatch):
    """The script, pointed at an empty repository of its own."""
    module = load()
    monkeypatch.setattr(module, "ROOT", tmp_path)
    monkeypatch.setenv("GIT_CONFIG_GLOBAL", "/dev/null")
    monkeypatch.setenv("GIT_CONFIG_SYSTEM", "/dev/null")
    for args in (["init", "-q", "-b", "main"], ["config", "user.name", "t"], ["config", "user.email", "t@example.com"],
                 ["commit", "-q", "--allow-empty", "-m", "start"]):
        subprocess.run(["git", *args], cwd=tmp_path, check=True)
    return module


def put(root, name, text="x\n", stage=True):
    path = root / name
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)
    if stage:
        subprocess.run(["git", "add", "-f", name], cwd=root, check=True)


@pytest.mark.parametrize("path, parts", [
    ("src/encore/memory.py", ["python"]),
    ("src/encore/words.py", ["python", "ios"]),
    ("src/encore/safety.py", ["python", "ios"]),
    ("app/Sources/MiniSkydiveKit/Core/KeyTransfer.swift", ["swift", "ios"]),
    ("app/Sources/MiniSkydiveApp/Main.swift", ["swift"]),
    ("ios/Brain/Mind.swift", ["ios"]),
    ("site/src/pages/index.astro", ["site"]),
    ("dev", ["python"]),
    ("install.sh", ["python", "site"]),
    ("ios/install.sh", ["python", "ios"]),
    ("ios/README.md", []),
    ("README.md", []),
])
def test_each_change_runs_the_checks_that_cover_it(path, parts):
    assert load().parts_for([path]) == parts


def test_changes_since_main_include_commits_edits_and_new_files(dev):
    root = dev.ROOT
    subprocess.run(["git", "checkout", "-q", "-b", "work"], cwd=root, check=True)
    put(root, "app/a.swift")
    subprocess.run(["git", "commit", "-qm", "a"], cwd=root, check=True)
    put(root, "site/b.astro")
    put(root, "src/c.py", stage=False)
    assert dev.changed_files() == ["app/a.swift", "site/b.astro", "src/c.py"]


def test_a_swift_run_without_tests_does_not_count():
    dev = load()
    assert dev.ran_tests("✔ Test run with 71 tests in 6 suites passed after 14.9 seconds.")
    assert not dev.ran_tests("Build complete!")
    assert not dev.ran_tests("✔ Test run with 0 tests passed after 0.001 seconds.")


def test_an_everyday_commit_goes_through(dev):
    put(dev.ROOT, "src/encore/memory.py", "key = 'sk-test'\n")
    put(dev.ROOT, ".env.example", "SKYDIVE_API_TOKEN=\n")
    assert dev.staged_problems() == []
    assert dev.main(["precommit"]) == 0


@pytest.mark.parametrize("name", ["runs/today.jsonl", "next/old.py", ".env.local", "site/.env", "app/build/x"])
def test_private_files_stay_out(dev, name):
    put(dev.ROOT, name)
    assert dev.staged_problems() == [f"{name}: private, keep it out of git"]


def test_a_key_is_stopped_and_not_repeated(dev, capsys):
    key = "sk-or-v1-" + "0123456789abcdef" * 4  # made up, and split so this file passes its own check
    put(dev.ROOT, "config.toml", f'token = "{key}"\n')
    assert dev.main(["precommit"]) == 1
    printed = capsys.readouterr().out
    assert "config.toml: looks like it has a key" in printed
    assert key not in printed


def test_stale_iphone_word_lists_are_stopped(dev):
    repo = SCRIPT.parent
    (dev.ROOT / "ios/Tools").mkdir(parents=True)
    shutil.copy(repo / "ios/Tools/words.py", dev.ROOT / "ios/Tools/words.py")
    put(dev.ROOT, "src/encore/words.py", (repo / "src/encore/words.py").read_text())
    put(dev.ROOT, "ios/Brain/Words.swift", "old\n")
    assert dev.staged_problems() == ["ios/Brain/Words.swift: run python3 ios/Tools/words.py and stage it"]


def test_hooks_turn_on_and_off_and_leave_other_hooks_alone(dev):
    def path():
        return dev.git("config", "core.hooksPath").stdout.strip()

    assert dev.hooks(argparse.Namespace(off=False)) and path() == ".githooks"
    assert dev.hooks(argparse.Namespace(off=True)) and path() == ""
    dev.git("config", "core.hooksPath", "mine")
    assert not dev.hooks(argparse.Namespace(off=False)) and path() == "mine"


def test_a_missing_tool_fails_the_check(dev, monkeypatch):
    monkeypatch.setenv("PATH", "")
    assert not dev.run(["pnpm", "check"])


def test_an_unknown_part_is_refused():
    with pytest.raises(SystemExit):
        load().main(["check", "android"])


def test_the_hook_runs_the_script():
    hook = SCRIPT.parent / ".githooks/pre-commit"
    assert '/dev" precommit' in hook.read_text()
    assert hook.stat().st_mode & 0o111 and SCRIPT.stat().st_mode & 0o111
