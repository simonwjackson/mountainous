// Builds ../page.html: one file, everything inside, with a policy that forbids the network.
import { createHash } from "node:crypto";
import { readFileSync, writeFileSync } from "node:fs";
import { build } from "esbuild";
import { wordlist } from "@scure/bip39/wordlists/english.js";

const hash = (text) => `'sha256-${createHash("sha256").update(text).digest("base64")}'`;
const out = await build({ entryPoints: ["page.js"], bundle: true, minify: true, format: "esm", target: "es2020", write: false, legalComments: "none" });
const script = out.outputFiles[0].text.trim().replaceAll("</script", "<\\/script");
const style = readFileSync("page.css", "utf8");
const policy = `default-src 'none'; script-src ${hash(script)}; style-src ${hash(style)}; base-uri 'none'; form-action 'none'`;
const page = readFileSync("page.html", "utf8")
  .replace("{{CSP}}", () => policy).replace("{{STYLE}}", () => style).replace("{{SCRIPT}}", () => script);
writeFileSync("../page.html", page);
writeFileSync("../words.txt", wordlist.join("\n") + "\n");
console.log(`page.html ${page.length} bytes, words.txt ${wordlist.length} words`);
