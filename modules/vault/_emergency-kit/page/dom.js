// Small pieces the page is made of. Text goes in as text, never as HTML.
export const make = (tag, props = {}, ...children) => {
  const node = Object.assign(document.createElement(tag), props);
  node.append(...children);
  return node;
};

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

/** `text` is a function, because a one-time code is another one later. */
function copyButton(label, text) {
  const button = make("button", { type: "button", className: "quiet", textContent: "Copy" });
  button.setAttribute("aria-label", `Copy ${label}`);
  button.onclick = async () => {
    await copy(text());
    button.textContent = "Copied";
    setTimeout(() => (button.textContent = "Copy"), 2000);
  };
  return button;
}

export function row(label, value, ...buttons) {
  return make("div", { className: "row" },
    make("div", {}, make("dt", { textContent: label }), value),
    make("div", { className: "buttons" }, ...buttons));
}

export const textRow = (label, text) =>
  row(label, make("dd", { className: "exact", textContent: text }), copyButton(label, () => text));

export function hiddenRow(label, text) {
  const value = make("dd", { className: "exact", textContent: "••••••••" });
  const show = make("button", { type: "button", className: "quiet", textContent: "Show" });
  show.setAttribute("aria-label", `Show ${label}`);
  show.onclick = () => {
    const showing = show.textContent === "Show";
    value.textContent = showing ? text : "••••••••";
    show.textContent = showing ? "Hide" : "Show";
  };
  return row(label, value, show, copyButton(label, () => text));
}

export { copyButton };
