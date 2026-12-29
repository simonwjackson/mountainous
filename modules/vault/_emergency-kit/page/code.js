// The current one-time code of a Bitwarden seed, worked out here (RFC 6238).
import { hmac } from "@noble/hashes/hmac.js";
import { sha1 } from "@noble/hashes/legacy.js";
import { sha256, sha512 } from "@noble/hashes/sha2.js";

const HASHES = { SHA1: sha1, SHA256: sha256, SHA512: sha512 };
const STEAM = "23456789BCDFGHJKMNPQRTVWXY";

function fromBase32(text) {
  const bytes = [];
  let bits = 0, held = 0;
  for (const letter of text.toUpperCase().replace(/[\s=-]/g, "")) {
    const value = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567".indexOf(letter);
    if (value < 0) return null;
    held = (held << 5) | value;
    bits += 5;
    if (bits >= 8) {
      bits -= 8;
      bytes.push((held >> bits) & 255);
      held &= (1 << bits) - 1;
    }
  }
  return bytes.length ? new Uint8Array(bytes) : null;
}

/** What Bitwarden stores: a bare seed, an otpauth:// address or steam://. Null when it is none of them. */
export function readSeed(stored) {
  const text = stored.trim();
  if (/^steam:\/\//i.test(text)) {
    const key = fromBase32(text.slice(8));
    return key && { key, hash: sha1, period: 30, digits: 5, steam: true };
  }
  if (!/^otpauth:\/\//i.test(text)) {
    const key = fromBase32(text);
    return key && { key, hash: sha1, period: 30, digits: 6 };
  }
  if (!/^otpauth:\/\/totp/i.test(text)) return null;
  const query = new URLSearchParams(text.slice(text.indexOf("?") + 1));
  const key = fromBase32(query.get("secret") ?? "");
  const hash = HASHES[(query.get("algorithm") ?? "SHA1").toUpperCase().replace("-", "")];
  return key && hash && { key, hash, period: Number(query.get("period")) || 30, digits: Number(query.get("digits")) || 6 };
}

export function codeAt(seed, milliseconds) {
  const seconds = Math.floor(milliseconds / 1000);
  const counter = new Uint8Array(8);
  new DataView(counter.buffer).setBigUint64(0, BigInt(Math.floor(seconds / seed.period)));
  const mac = hmac(seed.hash, seed.key, counter);
  const at = mac[mac.length - 1] & 15;
  let number = new DataView(mac.buffer, mac.byteOffset).getUint32(at) & 0x7fffffff;
  const left = seed.period - (seconds % seed.period);
  if (!seed.steam) return { code: String(number % 10 ** seed.digits).padStart(seed.digits, "0"), left };
  let code = "";
  for (let i = 0; i < seed.digits; i++) {
    code += STEAM[number % STEAM.length];
    number = Math.floor(number / STEAM.length);
  }
  return { code, left };
}
