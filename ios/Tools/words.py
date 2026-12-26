"""Writes Brain/Words.swift from the Mac agent's src/encore/words.py, so both follow the same lists.

python3 Tools/words.py          writes the file
python3 Tools/words.py --check  fails when it is out of date
"""
import importlib.util
import pathlib
import sys

ios = pathlib.Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location("words", ios.parent / "src/encore/words.py")
words = importlib.util.module_from_spec(spec)
spec.loader.exec_module(words)
names = {"pay": "PAY", "forGood": "FOR_GOOD", "security": "SECURITY", "send": "SEND", "unsure": "UNSURE", "sending": "SENDING"}
lines = ["// Made by Tools/words.py from src/encore/words.py. Don't edit: change the Mac's list and run it again.", "enum Words {"]
lines += [f'    static let {swift} = Pattern(#"{getattr(words, python).pattern}"#)' for swift, python in names.items()]
text = "\n".join(lines + ["}", ""])
out = ios / "Brain/Words.swift"
if "--check" in sys.argv:
    sys.exit(0 if out.is_file() and out.read_text() == text else "Brain/Words.swift is out of date: run python3 Tools/words.py")
out.write_text(text)
