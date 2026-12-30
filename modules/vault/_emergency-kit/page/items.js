// The items of the vault: which come first, what a search finds, and how one looks when it is open.
import { codeAt, readSeed } from "./code.js";
import { copyButton, hiddenRow, make, row, textRow } from "./dom.js";

const AT_ONCE = 50;
const KINDS = { 1: "Sign-in", 2: "Note", 3: "Card", 4: "Person", 5: "SSH key" };
const SECRET = /^(number|code|ssn|passportNumber|licenseNumber|privateKey|accountNumber|pin|routingNumber)$/;
const MAIL = /(^|\.)(gmail\.com|google\.com|outlook\.com|live\.com|hotmail\.com|office\.com|microsoftonline\.com|icloud\.com|apple\.com|proton\.me|protonmail\.com|fastmail\.com|yahoo\.com|hey\.com|zoho\.com|mailbox\.org|tutanota\.com|migadu\.com)$|(^|\.)(web)?mail\./;

const plain = (text) => text.toLowerCase().normalize("NFD").replace(/\p{M}/gu, "");
const words = (name) => name.replace(/([a-z])([A-Z0-9])/g, "$1 $2").toLowerCase().replace(/^./, (c) => c.toUpperCase()).replace(/^Ssn$/, "Social security number");
const addresses = (item) => (item.login?.uris ?? []).map((u) => u.uri).filter(Boolean);

function host(address) {
  try {
    return new URL(/^[a-z][a-z0-9+.-]*:\/\//i.test(address) ? address : `https://${address}`).hostname;
  } catch {
    return "";
  }
}

/** Everything but the note, sign-in and own fields: card, person, SSH key, and kinds that come later. */
function otherParts(item) {
  const known = new Set(["login", "secureNote", "fields", "files", "attachments", "permissions"]);
  return Object.entries(item).filter(([name, part]) => part && typeof part === "object" && !Array.isArray(part) && !known.has(name))
    .flatMap(([, part]) => Object.entries(part)).filter(([, value]) => ["string", "number"].includes(typeof value) && value !== "");
}

export function indexItems(items) {
  const order = new Intl.Collator("en", { sensitivity: "base", numeric: true });
  return items.map((item) => {
    const visible = [...addresses(item), item.notes, ...(item.fields ?? []).flatMap((f) => [f.name, f.type === 0 ? f.value : ""]),
      ...otherParts(item).filter(([name]) => !SECRET.test(name)).map(([, value]) => String(value))];
    return { item, name: plain(item.name ?? ""), user: plain(item.login?.username ?? ""),
      hosts: plain(addresses(item).map(host).join(" ")), rest: plain(visible.filter(Boolean).join(" ")) };
  }).sort((a, b) => order.compare(a.item.name ?? "", b.item.name ?? ""));
}

/** Each word must be somewhere. A hit in the name counts most, then the website, then the username. */
export function search(index, typed) {
  const wanted = plain(typed).split(/\s+/).filter(Boolean);
  const found = [];
  for (const entry of index) {
    let score = 0;
    for (const word of wanted) {
      const points = entry.name.startsWith(word) ? 5 : entry.name.includes(word) ? 4 : entry.hosts.includes(word) ? 3
        : entry.user.includes(word) ? 2 : entry.rest.includes(word) ? 1 : 0;
      if (!points) { score = 0; break; }
      score += points;
    }
    if (score) found.push({ entry, score });
  }
  return found.sort((a, b) => b.score - a.score).map((hit) => hit.entry);
}

/** Sign-ins of a mail website. Only a clear answer is shown: Simon's own address, or at most three. */
export function emailFirst(index, ownAddress) {
  const mail = index.filter(({ item }) => item.login?.password && item.login.username && addresses(item).some((a) => MAIL.test(host(a))));
  const own = mail.filter(({ item }) => item.login.username.toLowerCase() === ownAddress.toLowerCase());
  const pick = own.length ? own : mail.filter(({ user }) => user.includes("@"));
  return pick.length <= 3 ? pick : [];
}

function codeRow(stored) {
  const seed = readSeed(stored);
  if (!seed) return hiddenRow("One-time code: this page cannot read its seed", stored);
  const code = make("span"), left = make("span", { className: "left" });
  const tell = () => {
    const now = codeAt(seed, Date.now());
    code.textContent = seed.steam ? now.code : now.code.replace(/^(\d{3,4})(?=\d{3,4}$)/, "$1 ");
    left.textContent = `new one in ${now.left} s`;
  };
  tell();
  const line = row("One-time code", make("dd", { className: "exact code" }, code, left), copyButton("One-time code", () => codeAt(seed, Date.now()).code));
  const timer = setInterval(() => (line.isConnected ? tell() : clearInterval(timer)), 1000);
  line.firstChild.append(make("p", { className: "small", textContent: "If a website refuses it, check that this device shows the right time." }));
  return line;
}

function addressRow(address) {
  const value = make("dd", { className: "exact" });
  // Opening the website is the one thing here that uses the internet, and only on a tap.
  value.append(/^https?:\/\//i.test(address) ? make("a", { href: address, target: "_blank", rel: "noopener noreferrer", textContent: address }) : address);
  return row("Website", value, copyButton("Website", () => address));
}

function fieldRow(field) {
  const label = field.name || "Extra field";
  if (field.type === 2) return textRow(label, field.value === "true" ? "Yes" : "No");
  if (field.type === 3) return row(label, make("dd", { textContent: "The same as above" }));
  return field.type === 1 ? hiddenRow(label, field.value) : textRow(label, field.value);
}

function details(item) {
  const { login } = item;
  const rows = [];
  if (login?.username) rows.push(textRow("Username", login.username));
  if (login?.password) rows.push(hiddenRow("Password", login.password));
  if (login?.totp) rows.push(codeRow(login.totp));
  if (login?.fido2Credentials?.length) rows.push(row("Passkey", make("dd", { textContent: login.password
    ? "This sign-in also has a passkey. It works only in a Bitwarden app. Use the password here."
    : "This sign-in has no password, only a passkey, and that works only in a Bitwarden app. The last part of this page says how to bring it there." })));
  rows.push(...addresses(item).map(addressRow));
  rows.push(...otherParts(item).map(([name, value]) => (SECRET.test(name) ? hiddenRow : textRow)(words(name), String(value))));
  rows.push(...(item.fields ?? []).filter((f) => f.value || f.type === 3).map(fieldRow));
  if (item.notes) rows.push(textRow("Notes", item.notes));
  if (item.files?.length) rows.push(row("Files", make("dd", { textContent: `${item.files.join(", ")}: only in the copy of the server` })));
  if (!rows.length) rows.push(row("Nothing is saved in this item", make("dd")));
  return make("dl", {}, ...rows);
}

function itemLine({ item }) {
  const under = item.login?.username || KINDS[item.type] || "Other";
  const button = make("button", { type: "button", className: "item" },
    make("span", { className: "name", textContent: item.name || "(no name)" }), make("span", { className: "under", textContent: under }));
  button.setAttribute("aria-expanded", "false");
  const line = make("li", {}, button);
  button.onclick = () => {
    const open = button.getAttribute("aria-expanded") === "true";
    button.setAttribute("aria-expanded", String(!open));
    if (open) line.lastChild.remove();
    else line.append(details(item));
  };
  return line;
}

/** A long list comes in parts, so that a phone stays quick; all of it can be reached. */
export function itemList(entries) {
  const list = make("ul", { className: "items" });
  const more = make("button", { type: "button", className: "quiet" });
  let shown = 0;
  more.onclick = () => {
    const next = entries.slice(shown, shown + AT_ONCE).map(itemLine);
    list.append(...next);
    shown += next.length;
    more.hidden = shown >= entries.length;
    more.textContent = `Show more (${(entries.length - shown).toLocaleString("en-US")} left)`;
  };
  more.onclick();
  return make("div", {}, list, more);
}
