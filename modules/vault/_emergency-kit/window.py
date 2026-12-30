"""The window: two answers, then progress, then "The kit is ready"."""

import sys
import threading

import gi

gi.require_version("Gdk", "4.0")
gi.require_version("Gtk", "4.0")
from gi.repository import Gdk, Gio, GLib, Gtk  # noqa: E402

import kit  # noqa: E402
from sources import KitError  # noqa: E402
from vault import NeedsCode, WrongPassword  # noqa: E402

STYLE = """
window { background: #fff; color: #15211b; font-size: 17px; }
.sign { background: #0b5d3b; color: #fff; padding: 26px 36px; }
.sign .title, .ready { font-size: 30px; font-weight: 700; }
.body { padding: 28px 36px 34px; }
.name { font-weight: 700; font-size: 19px; }
.why { color: #4d5c54; }
.bad { color: #9b1c1c; font-weight: 700; }
.now { font-weight: 700; }
.later { color: #6b7a72; }
entry, passwordentry { min-height: 46px; padding: 0 14px; background: #fff; color: #15211b; border: 2px solid #4d5c54; border-radius: 6px; box-shadow: none; outline: none; }
entry:focus-within, passwordentry:focus-within { border-color: #e0a100; }
button { min-height: 46px; padding: 0 22px; background: #fff; color: #0b5d3b; border: 2px solid #0b5d3b; border-radius: 6px; font-weight: 700; box-shadow: none; text-shadow: none; }
button:hover { background: #e8f1ec; }
button.small { min-height: 36px; padding: 0 16px; }
button.main { background: #0b5d3b; color: #fff; }
button.main:hover { background: #084a2f; }
passwordentry image { color: #4d5c54; }
"""


def label(text, *classes):
    return Gtk.Label(label=text, xalign=0, wrap=True, max_width_chars=58, css_classes=list(classes))


def column(*children, spacing=6, **more):
    box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=spacing, **more)
    for child in children:
        box.append(child)
    return box


class Problem(Gtk.Label):
    """Takes no room until there is something to say."""

    def __init__(self):
        super().__init__(xalign=0, wrap=True, max_width_chars=58, css_classes=["bad"], visible=False)

    def say(self, text):
        self.set_label(text)
        self.set_visible(bool(text))


class Questions(Gtk.Box):
    def __init__(self, start):
        super().__init__(orientation=Gtk.Orientation.VERTICAL, spacing=30, css_classes=["body"])
        self.start = start
        self.password = Gtk.PasswordEntry(show_peek_icon=True, hexpand=True)
        self.password_problem = Problem()
        self.passphrase = Gtk.PasswordEntry(show_peek_icon=True, hexpand=True)
        self.again = Gtk.PasswordEntry(show_peek_icon=True, placeholder_text="The same passphrase again")
        self.passphrase_problem = Problem()
        self.paper = label("Write it on paper now, then type it here once more.", "now")
        self.paper.set_visible(False)
        suggest = Gtk.Button(label="Suggest one", css_classes=["small"])
        suggest.connect("clicked", self.suggest)
        self.keep = kit.has_kit()  # then the passphrase on the paper can stay
        self.passphrase_name = label("A new passphrase for the kit", "name")
        self.why = label("You or Laure type this to open the stick.", "why")
        self.why.set_hexpand(True)
        self.suggest_row = Gtk.Box(spacing=10)
        self.suggest_row.append(self.why)
        self.suggest_row.append(suggest)
        self.other = Gtk.Button(label="Use a new one", css_classes=["small"], halign=Gtk.Align.START, visible=False)
        self.other.connect("clicked", self.use_new)
        if self.keep:
            self.passphrase_name.set_label("The passphrase on your paper")
            self.why.set_label("The one that opens the kit you have now. The paper then stays valid.")
            suggest.set_visible(False)
            self.again.set_visible(False)
            self.other.set_visible(True)
        self.suggest_button = suggest
        go = Gtk.Button(label="Make the kit", css_classes=["main"], halign=Gtk.Align.START)
        go.connect("clicked", self.submit)
        self.password.connect("activate", lambda _: self.passphrase.grab_focus())
        self.passphrase.connect("activate", lambda _: self.submit(_) if self.keep else self.again.grab_focus())
        self.again.connect("activate", self.submit)
        self.append(column(
            label("Your Bitwarden master password", "name"),
            label(f"Only you type this, only now. The tool signs in with it as {kit.EMAIL} and fetches your passwords.", "why"),
            self.password, self.password_problem, spacing=8))
        self.append(column(
            self.passphrase_name,
            self.suggest_row, self.passphrase, self.paper, self.again, self.passphrase_problem, self.other, spacing=8))
        self.append(go)

    def use_new(self, _):
        self.keep = False
        self.passphrase_name.set_label("A new passphrase for the kit")
        self.why.set_label("You or Laure type this to open the stick. The old paper opens only the old kit.")
        self.suggest_button.set_visible(True)
        self.again.set_visible(True)
        self.other.set_visible(False)
        self.passphrase.set_text("")
        self.passphrase_problem.say("")
        self.passphrase.grab_focus()

    def suggest(self, _):
        self.passphrase.set_text(kit.suggest_passphrase())
        self.passphrase.get_delegate().set_visibility(True)  # to copy it onto paper
        self.again.set_text("")
        self.paper.set_visible(True)
        self.again.grab_focus()

    def submit(self, _):
        password = self.password.get_text()
        passphrase = kit.tidy_passphrase(self.passphrase.get_text())
        self.password_problem.say("" if password else "Type your master password.")
        wrong = ""
        if self.keep:
            wrong = "" if passphrase else "Type the passphrase from your paper."
        elif len(passphrase) < kit.SHORTEST_PASSPHRASE:
            wrong = "Use at least four or five words, so that nobody who finds the stick can guess it."
        elif kit.tidy_passphrase(self.again.get_text()) != passphrase:
            wrong = "The two passphrases are not the same. Type the second one again."
        self.passphrase_problem.say(wrong)
        if not password:
            self.password.grab_focus()
        elif wrong:
            (self.passphrase if self.keep or len(passphrase) < kit.SHORTEST_PASSPHRASE else self.again).grab_focus()
        else:
            self.start(password, passphrase, self.keep)

    def wrong_password(self):
        self.password_problem.say("Bitwarden did not accept this master password. Type it again.")
        self.password.grab_focus()

    def wrong_passphrase(self):
        self.passphrase_problem.say("This does not open the kit you have now. Look for a missing word or a typing mistake.")
        self.passphrase.grab_focus()


class Code(Gtk.Box):
    def __init__(self, start):
        super().__init__(orientation=Gtk.Orientation.VERTICAL, spacing=24, css_classes=["body"])
        self.code = Gtk.Entry(input_purpose=Gtk.InputPurpose.DIGITS)
        self.problem = Problem()
        go = Gtk.Button(label="Go on", css_classes=["main"], halign=Gtk.Align.START)
        submit = lambda _: start("".join(self.code.get_text().split())) if self.code.get_text().strip() else None
        go.connect("clicked", submit)
        self.code.connect("activate", submit)
        self.append(column(
            label("Your Bitwarden code", "name"),
            label("Two-step login is on. Type the code that your authenticator app shows for Bitwarden now.", "why"),
            self.code, self.problem, spacing=8))
        self.append(go)

    def ask(self, again):
        self.problem.say("That code did not work. Wait for the next one and type it." if again else "")
        self.code.set_text("")
        self.code.grab_focus()


class Progress(Gtk.Box):
    def __init__(self):
        super().__init__(orientation=Gtk.Orientation.VERTICAL, spacing=14, css_classes=["body"])
        self.lines = [(Gtk.Label(width_chars=2), label(step)) for step in kit.STEPS]
        for mark, text in self.lines:
            row = Gtk.Box(spacing=8)
            row.append(mark)
            row.append(text)
            self.append(row)

    def reach(self, step):
        for number, (mark, text) in enumerate(self.lines):
            mark.set_label("✓" if number < step else "•" if number == step else "")
            text.set_css_classes(["now"] if number == step else [] if number < step else ["later"])


class Message(Gtk.Box):
    """The end: ready, or what went wrong and what to do."""

    def __init__(self, title, texts, button, action):
        super().__init__(orientation=Gtk.Orientation.VERTICAL, spacing=16, css_classes=["body"])
        self.append(label(title, "ready"))
        for text in texts:
            self.append(label(text))
        self.button = Gtk.Button(label=button, css_classes=["main"], halign=Gtk.Align.START, margin_top=10)
        self.button.connect("clicked", lambda _: action())
        self.append(self.button)


class Window(Gtk.ApplicationWindow):
    def __init__(self, app):
        super().__init__(application=app, title="Emergency kit", default_width=660)
        self.answers = None
        self.questions, self.code, self.progress = Questions(self.start), Code(self.start_with_code), Progress()
        self.place = Gtk.Box()
        self.set_child(column(
            column(label("Emergency kit", "title"),
                   label("A folder for a USB stick. It opens all your passwords, also when everything at home is gone."),
                   css_classes=["sign"]),
            self.place, spacing=0))
        self.show(self.questions)
        self.questions.password.grab_focus()

    def show(self, screen):
        while child := self.place.get_first_child():
            self.place.remove(child)
        screen.set_hexpand(True)
        self.place.append(screen)
        self.set_default_size(660, -1)

    def start(self, password, passphrase, keep):
        self.answers = (password, passphrase, keep)
        self.start_with_code("")

    def start_with_code(self, code):
        self.progress.reach(0)
        self.show(self.progress)
        threading.Thread(target=self.work, args=(*self.answers, code), daemon=True).start()

    def work(self, password, passphrase, keep, code):
        """Runs beside the window; only `later` touches it."""
        later = lambda act, *args: GLib.idle_add(lambda: act(*args) and False)
        try:
            count, newest = kit.make_kit(password, passphrase, code, lambda step: later(self.progress.reach, step), keep)
            later(self.ready, count, newest, keep)
        except WrongPassword:
            later(self.back, self.questions.wrong_password)
        except kit.WrongPassphrase:
            later(self.back, self.questions.wrong_passphrase)
        except NeedsCode as needed:
            later(self.ask_code, needed.again)
        except KitError as error:
            later(self.failed, str(error))
        except Exception as error:  # its text could hold a secret; its name cannot
            later(self.failed, f"Something broke. Try again; if it happens twice, tell the chat “{type(error).__name__}”.")

    def back(self, say):
        self.show(self.questions)
        say()

    def ask_code(self, again):
        self.show(self.code)
        self.code.ask(again)

    def failed(self, text):
        message = Message("That did not work", [text], "Try again", lambda: self.show(self.questions))
        self.show(message)
        message.button.grab_focus()

    def ready(self, count, newest, keep):
        self.answers = None
        copy = newest.astimezone().strftime("%B %-d, %-I:%M %p")
        message = Message("The kit is ready", [
            f"It holds {count:,} items from your Bitwarden, and I opened it once to check. The copy of the server in it is from {copy}.",
            "Your paper stays valid." if keep else "Write the new passphrase on the paper. The old one opens only the old kit.",
            "It is the folder “kit” on aka, not on the stick yet. The chat puts it there now."],
            "Close", self.close)
        self.show(message)
        message.button.grab_focus()


def activate(app):
    style = Gtk.CssProvider()
    style.load_from_string(STYLE)
    Gtk.StyleContext.add_provider_for_display(Gdk.Display.get_default(), style, Gtk.STYLE_PROVIDER_PRIORITY_USER)
    Gtk.Settings.get_default().set_property("gtk-application-prefer-dark-theme", False)
    try:
        kit.guard_memory()
        Window(app).present()
    except KitError as error:
        window = Gtk.ApplicationWindow(application=app, title="Emergency kit", child=Message("That did not work", [str(error)], "Close", app.quit))
        window.present()


def main():
    app = Gtk.Application(application_id="net.simonwjackson.EmergencyKit", flags=Gio.ApplicationFlags.NON_UNIQUE)
    app.connect("activate", activate)
    return app.run([])


if __name__ == "__main__":
    sys.exit(main())
