import assert from 'node:assert/strict';
import { existsSync, mkdtempSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { brotliCompressSync, brotliDecompressSync, gunzipSync, gzipSync } from 'node:zlib';
import { apply, check } from '../_lib/openclaw-fullscreen.mjs';

// As 2026.11.3 and 2026.12.20 have it.
const old = 'mcp-app-view[display-mode=fullscreen]{z-index:1000;background:var(--bg);box-sizing:border-box;border:0;flex-direction:column;height:100dvh;margin:0;padding-top:40px;display:flex;position:fixed;inset:0}';
const now = old.replace('box-sizing:border-box;', '');
const rest = 'mcp-app-view{width:100%;display:block}mcp-app-view[display-mode=fullscreen] .mount{flex:1;min-height:0}mcp-app-view[fill-container]{display:flex}';
function fixture(t, content, name = 'mcp-app-view-DVdCBS-Z.css') {
  const root = mkdtempSync(join(tmpdir(), 'openclaw-fullscreen-'));
  t.after(() => rmSync(root, { recursive: true }));
  const assets = join(root, 'dist/control-ui/assets');
  mkdirSync(assets, { recursive: true });
  const css = join(assets, name);
  writeFileSync(css, content);
  writeFileSync(join(assets, 'other.css'), 'a{display:block}');
  return { root, assets, css };
}

for (const [label, rule] of [['2026.11.3', old], ['2026.12.20', now]]) {
  test(`${label}: only the fullscreen rule changes, and the encodings with it`, t => {
    const { root, css } = fixture(t, rest + rule);
    writeFileSync(css + '.gz', gzipSync(rest + rule));
    writeFileSync(css + '.br', brotliCompressSync(rest + rule));
    assert.throws(() => check(root), /no !important/);
    apply(root);
    const after = rest + rule.replace('display:flex;', 'display:flex!important;');
    assert.equal(readFileSync(css, 'utf8'), after);
    assert.equal(gunzipSync(readFileSync(css + '.gz')).toString(), after);
    assert.equal(brotliDecompressSync(readFileSync(css + '.br')).toString(), after);
    check(root);
    writeFileSync(css + '.gz', gzipSync('outdated'));
    assert.throws(() => check(root), /stale .gz/);
  });
}

test('an encoding that the release does not bring is not made', t => {
  const { root, css } = fixture(t, now);
  apply(root);
  check(root);
  assert.ok(!existsSync(css + '.gz') && !existsSync(css + '.br'));
});

test('with !important already: nothing is written', t => {
  const { root, css } = fixture(t, now.replace('display:flex;', 'display:flex !important;'));
  const before = readFileSync(css, 'utf8');
  apply(root);
  check(root);
  assert.equal(readFileSync(css, 'utf8'), before);
});

for (const [label, content, words] of [
  ['no rule', rest, /found 0/],
  ['two rules', now + now, /exactly one rule/],
  ['no display', now.replace('display:flex;', ''), /sets display 0 times/],
  ['two displays', now.replace('display:flex;', 'display:flex;display:grid;'), /sets display 2 times/],
  ['another box', now.replace('display:flex;', 'display:grid;'), /no flex box/],
]) {
  test(`${label}: fails with a sentence, before anything is written`, t => {
    const { root, css } = fixture(t, content);
    assert.throws(() => apply(root), words);
    assert.equal(readFileSync(css, 'utf8'), content);
  });
}

test('two stylesheets with the rule: fails before anything is written', t => {
  const { root, assets, css } = fixture(t, now);
  writeFileSync(join(assets, 'twin.css'), now);
  assert.throws(() => apply(root), /found 2/);
  assert.equal(readFileSync(css, 'utf8'), now);
});
