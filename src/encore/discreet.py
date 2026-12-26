"""Keeps what Encore typed out of the logs, unless the user's own request, which is in the log anyway, already says it."""
from __future__ import annotations

from typing import Any

from skydive_agent.types import ActionCommand

_REMEMBERED = 50
_TOO_SHORT = 4  # replacing "a" everywhere would only garble the log


def _plain(text: str) -> str:
    return " ".join(text.split()).casefold()


class Veil:
    def __init__(self) -> None:
        self._asked = ""
        self._hidden: list[str] = []

    def asked(self, request: str) -> None:
        self._asked = _plain(request)

    def typed(self, text: str) -> str:
        """The text itself if the user asked for exactly that, otherwise only how long it was."""
        if _plain(text) in self._asked:
            return text
        if len(text.strip()) >= _TOO_SHORT and text not in self._hidden:
            self._hidden = [*self._hidden, text][-_REMEMBERED:]
        return f"({len(text)} characters)"

    def command(self, verb: str, args: dict[str, Any], raw: str) -> str:
        if verb.lower() != "type":
            return raw
        text = str(args.get("text", ""))
        shown = self.typed(text)
        return raw if shown == text else f'type "{shown}"'

    def result(self, done: dict[str, Any]) -> dict[str, Any]:
        """One finished action, as the log keeps it."""
        args = done["args"]
        raw = self.command(done["verb"], args, done["raw"])
        if raw == done["raw"]:
            return done
        return {**done, "raw": raw, "args": {**args, "text": self.typed(str(args.get("text", "")))}}

    def answer(self, raw: str, commands: list[ActionCommand]) -> str:
        """The model's whole answer. It can hold typing that was never carried out."""
        from skydive_agent.actions.parser import parse_action_line

        if "DSML" in raw:  # typed text can sit on a line of its own there
            return "\n".join(self.command(c.verb, c.args, c.raw) for c in commands)
        out, after_typing = [], False
        for line in raw.splitlines():
            cmd = parse_action_line(line)
            if cmd is not None:
                after_typing = cmd.verb == "type"
                out.append(self.command(cmd.verb, cmd.args, line))
            elif not after_typing or line.lstrip().startswith("#"):  # otherwise it may be the rest of what was typed
                out.append(line)
        return "\n".join(out)

    def text(self, words: str) -> str:
        """Free text, such as the plan of the checking model, without what is known to have been typed."""
        for hidden in sorted(self._hidden, key=len, reverse=True):
            words = words.replace(hidden, f"({len(hidden)} characters)")
        return words
