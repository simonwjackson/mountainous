// In fullscreen an MCP App has to be a flex box, whatever its renderer sets: an
// inline display:block of the chat won over the stylesheet, and the App stayed a
// thin strip (openclaw/openclaw#199843). Upstream took that inline style away in
// #193069 (2026.12.20 has it); whether some renderer still sets one, in a tag, in
// another order or from code, cannot be read off a bundle. So the stylesheet alone
// decides: its rule for fullscreen gets !important when it has none. That does no
// harm where nothing contradicts it.
import assert from 'node:assert/strict';
import { existsSync, readFileSync, readdirSync, writeFileSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { brotliCompressSync, brotliDecompressSync, gzipSync, gunzipSync } from 'node:zlib';

const RULE = /mcp-app-view\[display-mode=fullscreen\]\{([^{}]*)\}/g;
const see = 'upstream changed it, see openclaw/openclaw#199843';
const encodings = [['.gz', gzipSync, gunzipSync], ['.br', brotliCompressSync, brotliDecompressSync]];

// The stylesheet with the rule, by what is in it: names change with each release.
function find(root) {
  const assets = join(root, 'dist/control-ui/assets');
  const files = readdirSync(assets).filter(name => name.endsWith('.css')).map(name => join(assets, name));
  const found = files.map(file => ({ file, css: readFileSync(file, 'utf8') })).filter(({ css }) => css.match(RULE));
  assert.equal(found.length, 1, `expected exactly one MCP App stylesheet, found ${found.length}: ${see}`);
  const rules = [...found[0].css.matchAll(RULE)];
  assert.equal(rules.length, 1, `expected exactly one rule for fullscreen, found ${rules.length}: ${see}`);
  const display = rules[0][1].split(';').map(part => part.trim()).filter(part => /^display\s*:/.test(part));
  assert.equal(display.length, 1, `the rule for fullscreen sets display ${display.length} times: ${see}`);
  assert.match(display[0], /^display\s*:\s*flex\s*(!\s*important)?$/, `fullscreen is no flex box any more: ${see}`);
  return { ...found[0], rule: rules[0][0], display: display[0], done: display[0].includes('!') };
}
export function apply(root) {
  const { file, css, rule, display, done } = find(root);
  if (done) return;
  const data = Buffer.from(css.replace(rule, () => rule.replace(display, 'display:flex!important')));
  writeFileSync(file, data);
  // Only the encodings that the release brings.
  for (const [ending, encode] of encodings) if (existsSync(file + ending)) writeFileSync(file + ending, encode(data));
}
export function check(root) {
  const { file, css, done } = find(root);
  assert.ok(done, 'the rule for fullscreen has no !important');
  for (const [ending, , decode] of encodings) {
    if (existsSync(file + ending)) assert.equal(decode(readFileSync(file + ending)).toString('utf8'), css, `stale ${ending} asset`);
  }
}
if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  const [mode, root] = process.argv.slice(2);
  assert.ok(['apply', 'check'].includes(mode) && root, 'usage: openclaw-fullscreen.mjs apply|check ROOT');
  (mode === 'apply' ? apply : check)(root);
}
