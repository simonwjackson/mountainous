"""Asks one thing at a time in a terminal. What is hidden never reaches the screen."""

import contextlib
import sys
import termios
import textwrap
import unicodedata

WIDTH = 72


def _fold(text):
    return "\n".join(textwrap.fill(line, WIDTH, subsequent_indent=" " * (len(line) - len(line.lstrip())),
                                   break_on_hyphens=False, break_long_words=False) for line in text.split("\n"))


def say(text=""):
    print(_fold(text), flush=True)


def heading(text):
    print(f"\n\033[1m{text}\033[0m", flush=True)


def ask(prompt):
    """A visible answer. Left-over pasted text is dropped, so that it is never shown."""
    termios.tcflush(sys.stdin, termios.TCIFLUSH)
    return input(f"\n{_fold(prompt)}\n> ").strip()


@contextlib.contextmanager
def _no_echo():
    before = termios.tcgetattr(sys.stdin)
    quiet = termios.tcgetattr(sys.stdin)
    quiet[3] &= ~termios.ECHO
    termios.tcsetattr(sys.stdin, termios.TCSAFLUSH, quiet)
    try:
        yield
    finally:
        termios.tcsetattr(sys.stdin, termios.TCSAFLUSH, before)


def hidden(prompt):
    print(f"\n{_fold(prompt)}\n(nothing shows while you type)\n> ", end="", flush=True)
    with _no_echo():
        line = sys.stdin.readline()
    print(flush=True)
    if not line:
        raise EOFError
    return line.strip("\r\n")


def hidden_twice(prompt):
    """An answer nobody can see is typed twice. Empty is an answer too."""
    while True:
        first = hidden(prompt)
        if not first or hidden("Once more, the same") == first:
            return first
        say("Those two were not the same. Try again.")


def hidden_lines(prompt):
    print(f"\n{_fold(prompt)}\nOne on each line, or paste them all. An empty line ends it.\n(nothing shows while you type)\n> ", end="", flush=True)
    lines = []
    with _no_echo():
        while line := sys.stdin.readline().strip():
            lines.append(line)
            print(f"\r{len(lines)} so far ", end="", flush=True)
    print(flush=True)
    return lines


def tidy_passphrase(typed):
    """The page does the same, so that a stray space does not lock anybody out."""
    return " ".join(unicodedata.normalize("NFC", typed).split())


def show_once(secret):
    """The one secret that is ever shown: a new passphrase, to copy onto paper."""
    print(f"\n    \033[1m{secret}\033[0m\n", flush=True)
    ask("Write it on paper now. Press Enter when you have it; then this window wipes it.")
    print("\033[H\033[2J\033[3J", end="", flush=True)
