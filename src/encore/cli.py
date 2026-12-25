"""`encore skills`: see what the agent has learned, and make it forget."""
from __future__ import annotations

import argparse

from skydive_agent.config import load_config

from .memory import MemoryFile
from .skill import SkillStore


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="encore")
    parser.add_argument("--config", default=None, help="path to config.toml")
    sub = parser.add_subparsers(dest="cmd", required=True)
    sub.add_parser("memory", help="show what Encore remembers, and where the file is")
    sub.add_parser("skills", help="list recorded tasks (only used with exact_replay)")
    sub.add_parser("forget", help="delete one learned task").add_argument("id")
    sub.add_parser("get-speech", help="download the on-device speech model (239 MB, from Hugging Face)")
    args = parser.parse_args(argv)
    if args.cmd == "get-speech":
        from skydive_agent.audio.asr import ensure_sensevoice_model, resolve_sensevoice_dir

        print("Speech model ready:", ensure_sensevoice_model(resolve_sensevoice_dir()))
        return 0
    learning = load_config(args.config).learning
    if args.cmd == "memory":
        memory = MemoryFile(learning.memory_path)
        print(memory.path, "\n")
        print("\n".join(f"{section or 'Notes'}: {note}" for section, note in memory.notes()) or "Nothing remembered yet.")
        return 0
    store = SkillStore(learning.skills_dir)
    if args.cmd == "forget":
        found = store.forget(args.id)
        print("Forgotten." if found else f"No learned task has the id {args.id}.")
        return 0 if found else 1
    if not store.all():
        print("Nothing learned yet.")
    for s in store.all():
        state = "" if s.usable else "  (paused: it failed twice, so the live model does this one)"
        speed = f", {s.first_run_s:.1f}s first, {s.last_run_s:.1f}s last replay" if s.replays else ""
        print(f'{s.id}  "{s.request}"  {len(s.steps)} steps, replayed {s.replays}x{speed}{state}')
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
