"""An MCP App's view is read by access facts only (openclaw/openclaw#199765).

Usage: openclaw-app-access-only.py apply|check ROOT      ROOT: .../lib/openclaw of a built gateway

Without this, a person who is no admin gets "Session ... was not found" while some other fact of the session is being written.
The two calls that read the session for an App lack an option that other calls have. Upstream closed the report for its age
alone; its open fix is openclaw/openclaw#200000. When a release has it, `apply` says so, and this file can go.

A bundle's name and the names inside it change with each release, and since 2026.12 the code is on few long lines. So both calls
are found by what they do: the file has one read for the view that the caller names (`...view.agentId`), and one other in the
handler of `mcp.app.view`. A read in another handler is none of this file's business.
"""

from pathlib import Path
import re
import sys

NAME = r"[\w$]+"
SPACE = r"\s*"
OPTION = "{ allowMetadataChanges: true }"
DONE = rf"(?P<done>,{SPACE}\{{{SPACE}allowMetadataChanges{SPACE}:{SPACE}(?:true|!0){SPACE}\}})?"
CALL = rf"\bawait\s+retainSessionScopedRead\({SPACE}"
# The view that the caller names, and the session of a view that is made.
VIEW = re.compile(
    rf"{CALL}{NAME}{SPACE},{SPACE}requireString\({SPACE}{NAME}{SPACE},{SPACE}(?P<q>[\"'`])sessionKey(?P=q){SPACE}\){SPACE},"
    rf"{SPACE}{NAME}\.view\.agentId{DONE}{SPACE}\)"
)
MADE = re.compile(rf"{CALL}{NAME}{SPACE},{SPACE}{NAME}{SPACE},{SPACE}{NAME}{DONE}{SPACE}\)")
HANDLER = re.compile(rf"[\"'`]mcp\.app\.(?P<name>\w+)[\"'`]{SPACE}:")
# What gives the option its meaning, in the function itself.
MEANING = re.compile(rf"\bfunction\s+retainSessionScopedRead\(.*?\.allowMetadataChanges\s*\?.*?!hasSessionReadAccessChanged\(", re.S)


def find(root):
    """(the file, its text, the two calls). Ends with a sentence when they are not there exactly once."""
    texts = {p: p.read_text() for p in sorted(Path(root, "dist").glob("*.*js"))}
    files = [p for p, text in texts.items() if VIEW.search(text)]
    if len(files) != 1:
        raise SystemExit(
            f"OpenClaw's session read for the view of an MCP App is in {len(files)} files, not in one"
            f"{': ' + ', '.join(p.name for p in files) if files else ''}. Upstream changed it: see openclaw/openclaw#199765."
        )
    text = texts[files[0]]
    calls = [list(VIEW.finditer(text)), []]
    handlers = [*HANDLER.finditer(text)]
    for i, handler in enumerate(handlers):
        if handler["name"] == "view":
            end = handlers[i + 1].start() if i + 1 < len(handlers) else len(text)
            calls[1] += MADE.finditer(text, handler.end(), end)
    if [len(c) for c in calls] != [1, 1]:
        raise SystemExit(
            f"{files[0].name} has {len(calls[0])} reads for a named view and {len(calls[1])} in the handler of mcp.app.view, not one of each. "
            "Upstream changed it: see openclaw/openclaw#199765."
        )
    if sum(1 for t in texts.values() if MEANING.search(t)) != 1:
        raise SystemExit("OpenClaw's session read does not know allowMetadataChanges as access facts any more. See openclaw/openclaw#199765.")
    return files[0], text, [calls[0][0], calls[1][0]]


def main():
    mode, root = sys.argv[1:]
    file, text, calls = find(root)
    open_calls = [c for c in calls if not c["done"]]
    if mode == "check":
        if open_calls:
            raise SystemExit(f"{file.name}: {len(open_calls)} of 2 session reads for MCP Apps are not by access facts only")
    elif mode == "apply":
        if not open_calls:
            print(f"{file.name}: upstream reads by access facts only now; openclaw-app-access-only.py can go")
        elif len(open_calls) == 1:
            raise SystemExit(f"{file.name}: one of the two session reads has the option and one has not. See openclaw/openclaw#199765.")
        # From the end, so that the first place stays where it is.
        for call in sorted(open_calls, key=lambda c: -c.end()):
            text = f"{text[: call.end() - 1]}, {OPTION}{text[call.end() - 1 :]}"
        file.write_text(text)
    else:
        raise SystemExit(__doc__)
    print(f"{mode}: both session reads for MCP Apps in {file.name}")


if __name__ == "__main__":
    main()
