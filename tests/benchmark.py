"""Run 1 vs run 3 of five tasks on the pretend Mac.

The model and app delays below are ASSUMPTIONS, not measurements. This shows how much
waiting the learning removes, not how fast a real Mac will be.
"""
import asyncio
import sys
import tempfile
from pathlib import Path

sys.path[:0] = [str(Path(__file__).parent), str(Path(__file__).parents[1] / "src")]
from sim import SimMac, ask, make  # noqa: E402

STEP_S, CHECK_S, OPEN_S, SETTLE_MS = 0.8, 1.5, 0.6, 180
TASKS = {
    "Finder": ["show my downloads in finder"] * 3,
    "Notes": [f"make a note that says {t}" for t in ("buy milk", "call the bank", "water plants")],
    "System Settings": ["turn on dark mode"] * 3,
    "Music": [f"play {t} in Music" for t in ("Chill Mix", "Focus", "Jazz Classics")],
    "TV": [f"play {t} in TV" for t in ("Pluribus", "Ted Lasso", "Severance")],
}


async def one(app: str, goals: list[str]) -> tuple:
    with tempfile.TemporaryDirectory() as tmp:
        rt, mac, llm = make(Path(tmp), mac=SimMac(app_open_s=OPEN_S), step_s=STEP_S, check_s=CHECK_S, settle_ms=SETTLE_MS)
        rows = []
        for goal in goals:
            mac.reset()
            mac.app, mac.dark = "Desktop", False
            result, calls, seconds = await ask(rt, llm, goal)
            rows.append((result["status"] == "completed", calls, seconds))
        return app, rows


async def main() -> None:
    print(f"Assumed: {STEP_S}s per model step, {CHECK_S}s per model check, {OPEN_S}s to open an app\n")
    print(f"{'task':16} {'run 1':>16} {'run 2':>16} {'run 3':>16} {'speed-up':>9}")
    for app, rows in await asyncio.gather(*(one(a, g) for a, g in TASKS.items())):
        cells = [f"{s:5.1f}s {c} calls{'' if ok else ' FAIL'}" for ok, c, s in rows]
        print(f"{app:16} {cells[0]:>16} {cells[1]:>16} {cells[2]:>16} {rows[0][2] / rows[2][2]:8.1f}x")


if __name__ == "__main__":
    asyncio.run(main())
