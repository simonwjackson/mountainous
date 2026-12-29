// The kit's page. It holds everything a person needs, locked, and can open kit.age, which
// also holds the copy of the server. It never asks the network.
import { Decrypter } from "age-encryption";
import { hiddenRow, make, textRow } from "./dom.js";
import { emailFirst, indexItems, itemList, search } from "./items.js";

const $ = (id) => document.getElementById(id);
const day = (iso) => new Date(iso).toLocaleDateString("en-US", { year: "numeric", month: "long", day: "numeric" });
const dayAndTime = (iso) => new Date(iso).toLocaleString("en-US", { dateStyle: "long", timeStyle: "short" });
const count = (number) => number.toLocaleString("en-US");
const bytes = (base64) => Uint8Array.from(atob(base64), (c) => c.charCodeAt(0));
const tidy = (typed) => typed.normalize("NFC").trim().replace(/\s+/g, " ");

function decrypter(passphrase) {
  const d = new Decrypter();
  d.addPassphrase(passphrase);
  return d;
}

// A phone likes to put a capital first, so small letters get a second try.
async function openSealed(typed) {
  const sealed = bytes($("sealed").textContent.trim());
  const tries = [...new Set([tidy(typed), tidy(typed).toLowerCase()])];
  for (const passphrase of tries) {
    try {
      return { passphrase, kit: JSON.parse(await decrypter(passphrase).decrypt(sealed, "text")) };
    } catch (error) {
      if (!/no identity matched/.test(error.message)) throw error;
    }
  }
  return null;
}

function save(name, blob) {
  const link = make("a", { href: URL.createObjectURL(blob), download: name });
  document.body.append(link);
  link.click();
  link.remove();
  setTimeout(() => URL.revokeObjectURL(link.href), 60_000);
}

async function unlockWholeKit(file, passphrase, report) {
  const plain = await decrypter(passphrase).decrypt(file.stream());
  const reader = plain.getReader();
  const parts = [];
  let waiting = [], waitingSize = 0, size = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (value) {
      waiting.push(value);
      waitingSize += value.length;
      size += value.length;
    }
    // A Blob may live on the disk of the browser; loose pieces fill the memory.
    if (waitingSize > 16_000_000 || (done && waitingSize)) {
      parts.push(new Blob(waiting));
      waiting = [];
      waitingSize = 0;
      report(`Opening… ${Math.round((100 * size) / file.size)}%`);
      await new Promise((go) => setTimeout(go));
    }
    if (done) return new Blob(parts, { type: "application/x-tar" });
  }
}

function wholeKitPicker(passphrase) {
  const status = make("p", { className: "status" });
  status.setAttribute("role", "status");
  const input = make("input", { type: "file" });
  input.setAttribute("aria-label", "Choose kit.age and save the whole kit");
  input.onchange = async () => {
    const [file] = input.files;
    if (!file) return;
    status.textContent = "Opening…";
    try {
      save("emergency-kit.tar", await unlockWholeKit(file, passphrase, (text) => (status.textContent = text)));
      status.textContent = "Saved as emergency-kit.tar. It is not locked, so delete it when you are done.";
    } catch {
      status.textContent = `“${file.name}” did not open. Choose the file kit.age from this same stick.`;
    }
    input.value = "";
  };
  return [make("div", { className: "actions" }, make("label", { className: "pick" }, "Choose kit.age", input)), status];
}

function helperParts(kit, passphrase) {
  const { bitwarden } = kit;
  const saves = Object.entries(kit.files).map(([name, file]) => {
    const button = make("button", { type: "button", className: "quiet", textContent: `Save ${file.label}` });
    button.onclick = () => save(name, new Blob([file.text ?? bytes(file.base64)], { type: "application/octet-stream" }));
    return button;
  });
  return [
    make("pre", { textContent: kit.helperText }),
    make("h3", { textContent: "Simon’s sign-in for Bitwarden" }),
    make("dl", {}, textRow("Website", bitwarden.server), textRow("Email", bitwarden.email), hiddenRow("Master password", bitwarden.password)),
    make("h3", { textContent: "Save the whole kit, with the copy of the server" }),
    make("p", { className: "note", textContent: `Choose the file kit.age on the stick. The newest copy in it is from ${dayAndTime(kit.vaultCopy)}.` }),
    ...wholeKitPicker(passphrase),
    make("h3", { textContent: "Save one file" }),
    make("div", { className: "actions" }, ...saves),
    make("details", {}, make("summary", { textContent: "Read the restore guide" }), make("pre", { textContent: kit.files["vault-guide.md"].text })),
  ];
}

function section(title, note, entries) {
  return make("section", {}, make("h2", { textContent: title }),
    ...(note ? [make("p", { className: "note", textContent: note })] : []), itemList(entries));
}

function showResults(index, mail) {
  const typed = $("search").value.trim();
  if (!typed) {
    const first = mail.length ? [section("Email first", "Most websites send a new password to the email.", mail)] : [];
    $("results").replaceChildren(...first, section(`All ${count(index.length)} items`, "", index));
    return;
  }
  const found = search(index, typed);
  $("results").replaceChildren(found.length ? section(`${count(found.length)} found`, "", found)
    : make("p", { className: "nothing", textContent: "Nothing found. Try a shorter word, or only the name of the website." }));
}

function showLocked(text, bad) {
  $("message").textContent = text;
  $("message").className = bad ? "bad" : "";
}

function showOpen({ kit, passphrase }) {
  $("made").textContent = day(kit.made);
  $("passphrase").value = "";
  $("sealed").remove();
  $("locked").hidden = true;
  const index = indexItems(kit.items);
  const mail = emailFirst(index, kit.bitwarden.email);
  $("search").oninput = () => showResults(index, mail);
  showResults(index, mail);
  $("helper").append(...helperParts(kit, passphrase));
  $("kit").hidden = false;
  $("close").hidden = false;
  scrollTo(0, 0);
  // On a phone the keyboard would hide what is below, so there the title gets the focus.
  (matchMedia("(pointer: fine)").matches ? $("search") : $("title")).focus();
}

$("show").onchange = () => ($("passphrase").type = $("show").checked ? "text" : "password");
// Loading again throws away everything that was open.
$("close").onclick = () => location.reload();
addEventListener("pageshow", (event) => event.persisted && location.reload());
$("locked").onsubmit = async (event) => {
  event.preventDefault();
  const typed = $("passphrase").value;
  if (!typed.trim()) return showLocked("Type the passphrase first.", true);
  $("open").disabled = true;
  showLocked("Opening… this can take half a minute on a phone.", false);
  await new Promise((go) => setTimeout(go, 60)); // let the words appear first
  try {
    const opened = await openSealed(typed);
    if (opened) showOpen(opened);
    else showLocked("That passphrase did not open it. Look for a missing word or a typing mistake, then try again.", true);
  } catch {
    showLocked("This page is damaged. Read READ-ME.txt on the stick to open kit.age another way.", true);
  }
  $("open").disabled = false;
};
