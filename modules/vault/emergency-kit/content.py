"""What the kit says and which sign-ins it holds. The page and the text files both come from here."""

from dataclasses import dataclass

CODES, SECRET, TEXT = "codes", "secret", "text"


@dataclass(frozen=True)
class Field:
    id: str
    label: str
    kind: str
    prompt: str
    only_if_used: bool = False


@dataclass(frozen=True)
class Group:
    id: str
    title: str
    note: str
    fields: tuple


def _vault(person, note):
    return Group(f"vault-{person.lower()}", f"Password vault: {person}", note, (
        Field("email", "Email", TEXT, f"{person}'s email address for the vault"),
        Field("password", "Master password", SECRET, f"{person}'s master password"),
        Field("two-step", "Recovery code for two-step login", SECRET,
              f"{person}'s recovery code for the vault's two-step login, if it is on", only_if_used=True)))


def _account(id, title, name, note, sign_in):
    return Group(id, title, note, (
        Field("sign-in", "Sign-in", TEXT, sign_in),
        Field("password", "Password", SECRET, f"The password of {name}"),
        Field("codes", "Recovery codes", CODES, f"The recovery codes of {name}")))


HELPER = Group("helper", "Who helps", "", (
    Field("name", "Name", TEXT, "Who can help with the technical part? Their name"),
    Field("contact", "Phone or email", TEXT, "Their phone number or email address")))

SHOWN = (
    _vault("Simon", "This opens the Bitwarden app now, and the vault’s website once the helper has brought it back."),
    _vault("Laure", "The same, for Laure’s own passwords."),
    _account("email", "Email", "your email", "With the email, most websites can send you a new password.",
             "The address you sign in to your email with"),
    _account("tailscale", "Tailscale", "Tailscale", "The private network between the computers at home. The helper may need it.",
             "How you sign in to Tailscale (for example: with Google, and which address)"),
    _account("oracle", "Oracle Cloud", "Oracle", "A server there keeps one more copy of the vault. The helper may need it.",
             "How you sign in to Oracle: the cloud account name, and the user"),
)
GROUPS = (*SHOWN, HELPER)


def empty_answers():
    return {g.id: {f.id: [] if f.kind == CODES else "" for f in g.fields} for g in GROUPS}


def with_kept(kept):
    """Answers from an older kit, in today's shape."""
    answers = empty_answers()
    for group, fields in answers.items():
        fields.update({k: v for k, v in kept.get(group, {}).items() if k in fields})
    return answers


def missing(answers, group):
    return [f for f in group.fields if not answers[group.id][f.id]]


def first_page(answers):
    helper = answers["helper"]
    who = helper["name"] or "somebody who works with computers"
    contact = f" You reach them here: {helper['contact']}." if helper["contact"] else ""
    return {
        "title": "Start here",
        "intro": "This kit gets you back into your passwords when the computers at home are gone. "
                 "Take your time. Nothing you do on this page can break the kit.",
        "steps": [
            {"title": "Look for a phone or computer that still works",
             "text": "If the Bitwarden app is on it, open the app with the email and master password "
                     "under “Password vault”. It can keep its own copy of your passwords. Do not log out of it."},
            {"title": "Get into the email",
             "text": "Use the sign-in under “Email”. If it asks for a code, use one of the recovery codes. "
                     "Each code works once."},
            {"title": f"Ask {who} to bring the vault back",
             "text": "Give them this stick and the passphrase, only if you trust them with everything on it. "
                     f"The part “For the helper” at the end is for them.{contact}"},
        ],
    }


HELPER_TEXT = """\
The password vault is a Vaultwarden server that ran at home. This kit holds a
full copy of it. You need nothing from the old home, Oracle or Tailscale.

You need a computer with Docker or Nix, and the internet to fetch the programs.

1. Save the whole kit: choose kit.age on the page, or run
       age -d -o emergency-kit.tar kit.age
2. Unpack it and go into the folder:
       tar -xf emergency-kit.tar
       cd emergency-kit
3. Open vault-guide.md. Skip its steps 1 and 2: they fetch the copy, and you
   have it already, as the folder "repo". Start at
       3. Restore it and start it
   When restic asks for a password, it is the line in vault-copy-password.txt.
4. Do its step 4, once for each person, with their email and master password.
5. Delete the unpacked files when you are done. They are not locked.

zao-master-key.age is Simon's main key. It has a passphrase of its own. It opens
the other secrets of the machines at home (the project mountainous on GitHub).
You do not need it to read the passwords.
"""


def display_groups(answers):
    return [{"title": g.title, "note": g.note,
             "fields": [{"label": f.label, "kind": f.kind, "value": answers[g.id][f.id]} for f in g.fields]}
            for g in SHOWN]


def first_page_text(first):
    steps = "\n\n".join(f"{n}. {s['title']}\n   {s['text']}" for n, s in enumerate(first["steps"], 1))
    return f"{first['title']}\n\n{first['intro']}\n\n{steps}\n\nThe sign-ins are in sign-ins.txt. The helper reads for-the-helper.txt.\n"


def sign_ins_text(groups):
    lines = []
    for group in groups:
        lines += [group["title"], group["note"]]
        for field in group["fields"]:
            value = field["value"]
            value = "\n    ".join(["", *value]) if isinstance(value, list) and value else value or "(not filled in)"
            lines.append(f"  {field['label']}: {value}")
        lines.append("")
    return "\n".join(lines)


def read_me(made):
    return f"""\
EMERGENCY KIT, made on {made}

Double-click OPEN-ME.html. It opens in your web browser and asks for the
passphrase. It works without the internet.

Keep the three files together in this folder.


When the page does not work

kit.age holds everything, locked in the public "age" format.

1. Get the program age: https://github.com/FiloSottile/age/releases
2. In a terminal, in this folder:
       age -d -o emergency-kit.tar kit.age
       tar -xf emergency-kit.tar
3. Open the new folder emergency-kit and read first-page.txt.
""".replace("\n", "\r\n")
