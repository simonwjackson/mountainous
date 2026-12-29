// The kit's page. It holds a small locked part (sign-ins, guide, main key) and
// can open kit.age, which also holds the copy of the vault. It never asks the network.
import { Decrypter } from "age-encryption";

const $ = (id) => document.getElementById(id);
const make = (tag, props = {}, ...children) => {
  const node = Object.assign(document.createElement(tag), props);
  node.append(...children);
  return node;
};
const day = (iso) => new Date(iso).toLocaleDateString("en-US", { year: "numeric", month: "long", day: "numeric" });
const dayAndTime = (iso) => new Date(iso).toLocaleString("en-US", { dateStyle: "long", timeStyle: "short" });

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

async function copy(text) {
  try {
    await navigator.clipboard.writeText(text);
  } catch {
    const area = make("textarea", { value: text });
    document.body.append(area);
    area.select();
    document.execCommand("copy");
    area.remove();
  }
}

function copyButton(label, text) {
  const button = make("button", { type: "button", className: "quiet", textContent: "Copy" });
  button.setAttribute("aria-label", `Copy ${label}`);
  button.onclick = async () => {
    await copy(text);
    button.textContent = "Copied";
    setTimeout(() => (button.textContent = "Copy"), 2000);
  };
  return button;
}

function fieldRow(group, field) {
  const empty = field.value.length === 0;
  const dd = make("dd");
  if (empty) {
    dd.className = "none";
    dd.textContent = "Not filled in";
  } else if (field.kind === "codes") {
    dd.className = "exact codes";
    dd.append(...field.value.map((code) => make("span", { textContent: code })));
  } else {
    dd.className = "exact";
    dd.textContent = field.value;
  }
  const row = make("div", { className: "row" }, make("div", {}, make("dt", { textContent: field.label }), dd));
  if (!empty) row.append(copyButton(`${group.title}: ${field.label}`, [].concat(field.value).join("\n")));
  return row;
}

function groupSection(group) {
  return make("section", {},
    make("h2", { textContent: group.title }),
    make("p", { className: "note", textContent: group.note }),
    make("dl", {}, ...group.fields.map((field) => fieldRow(group, field))));
}

function firstSection(first) {
  const steps = first.steps.map((step) =>
    make("li", {}, make("h3", { textContent: step.title }), make("p", { textContent: step.text })));
  return make("section", {},
    make("h2", { textContent: first.title }),
    make("p", { className: "note", textContent: first.intro }),
    make("ol", { className: "steps" }, ...steps));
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

function helperSection(kit, passphrase) {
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
  const saves = Object.entries(kit.files).map(([name, file]) => {
    const button = make("button", { type: "button", className: "quiet", textContent: `Save ${file.label}` });
    button.onclick = () => save(name, new Blob([file.text ?? bytes(file.base64)], { type: "application/octet-stream" }));
    return button;
  });
  return make("section", {},
    make("h2", { textContent: "For the helper" }),
    make("p", { className: "note", textContent: "This part is for the person who brings the vault back." }),
    make("details", {}, make("summary", { textContent: "Read what to do" }), make("pre", { textContent: kit.helperText })),
    make("details", {}, make("summary", { textContent: "Read the restore guide" }), make("pre", { textContent: kit.files["vault-guide.md"].text })),
    make("h3", { textContent: "Save the whole kit, with the copy of the vault" }),
    make("p", { className: "note", textContent: `Choose the file kit.age on the stick. The newest copy in it is from ${dayAndTime(kit.vaultCopy)}.` }),
    make("div", { className: "actions" }, make("label", { className: "pick" }, "Choose kit.age", input)),
    status,
    make("h3", { textContent: "Save one file" }),
    make("div", { className: "actions" }, ...saves));
}

function showLocked(text, bad) {
  $("message").textContent = text;
  $("message").className = bad ? "bad" : "";
}

function showOpen({ kit, passphrase }) {
  $("made").textContent = day(kit.made);
  $("passphrase").value = "";
  $("locked").hidden = true;
  $("kit").replaceChildren(firstSection(kit.first), ...kit.groups.map(groupSection), helperSection(kit, passphrase));
  $("kit").hidden = false;
  $("close").hidden = false;
  $("title").focus();
  scrollTo(0, 0);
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
