# Part of the Encore project (2026-12-26): the iris helper, and that it never runs with a network.
import importlib.util
import subprocess
import sys
from pathlib import Path

import pytest

EYES = Path(__file__).parents[1] / "eyes"
PYTHON, MODEL = EYES / ".venv/bin/python", EYES / "models/face_landmarker.task"
installed = pytest.mark.skipif(not (PYTHON.exists() and MODEL.exists() and sys.platform == "darwin"), reason="iris model not installed")

spec = importlib.util.spec_from_file_location("iris", EYES / "iris.py")
iris = importlib.util.module_from_spec(spec)
spec.loader.exec_module(iris)


def points(x: float, y: float) -> dict:
    found = {}
    for n, (a, b, upper, lower, middle) in enumerate(iris.EYES):
        at = 100 + 200 * n
        found |= {a: (at - 20, 50), b: (at + 20, 50), upper: (at, 43), lower: (at, 57), middle: (at + x * 40, 50 - y * 40)}
    return found


def test_measures_in_eye_widths_with_up_positive():
    assert iris.measure(points(0.1, 0.05), {}) == pytest.approx([0.1, 0.05, 0, 0, 0.35])


def test_a_closed_or_strange_eye_gives_numbers_not_an_error():
    same = dict.fromkeys([i for eye in iris.EYES for i in eye], (5, 5))
    assert len(iris.measure(same, {})) == 5


def test_marks_are_both_eyes_then_the_way_the_face_points():
    pose = [[1, 0, 0.1, 5], [0, 1, 0.2, 6], [0, 0, 0.9, 7], [0, 0, 0, 1]]
    got = iris.marks(points(0, 0), pose)
    assert got[:6] == [80, 50, 120, 50, 100, 50] and got[12:] == [0.1, 0.2, 0.9] and len(got) == 15


def test_refuses_to_run_while_the_network_is_open():
    done = subprocess.run([sys.executable, "-I", EYES / "iris.py", MODEL], capture_output=True, stdin=subprocess.DEVNULL, timeout=20)
    assert done.returncode == 3 and done.stdout == b""


def run_blocked(*args) -> subprocess.CompletedProcess:
    swift = (EYES.parent / "app/Sources/MiniSkydiveKit/Capture/IrisReader.swift").read_text()
    rules = swift.split('static let rules = "')[1].split('"')[0]  # the very rules the app uses
    return subprocess.run(["/usr/bin/sandbox-exec", "-p", rules, PYTHON, "-I", *args], capture_output=True, stdin=subprocess.DEVNULL, timeout=30)


@installed
def test_starts_under_the_rules_the_app_uses():
    assert run_blocked(EYES / "iris.py", MODEL).stdout == b"ready\n"


@installed
def test_those_rules_allow_no_network_and_no_files(tmp_path):
    code = f"""
import socket
for step in (lambda: socket.create_connection(('1.1.1.1', 443), 5), lambda: open({str(tmp_path / 'x')!r}, 'w')):
    try: step(); print('allowed')
    except PermissionError: print('blocked')
"""
    assert run_blocked("-c", code).stdout == b"blocked\nblocked\n"


@installed
def test_a_changed_model_is_refused(tmp_path):
    other = tmp_path / "face_landmarker.task"
    other.write_bytes(MODEL.read_bytes()[:-1] + b"x")
    assert run_blocked(EYES / "iris.py", other).returncode == 4
