// RFC 6238 TOTP (SHA-1, 6 digits, 30-second steps): the defaults Authy / Google Authenticator use.

const STEP = 30;

function base32Decode(s: string): Uint8Array {
  const alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";
  const clean = s.toUpperCase().replace(/[\s=]/g, "");
  const out: number[] = [];
  let bits = 0, value = 0;
  for (const ch of clean) {
    const i = alphabet.indexOf(ch);
    if (i < 0) throw new Error("Invalid base32 secret");
    value = (value << 5) | i;
    bits += 5;
    if (bits >= 8) {
      out.push((value >>> (bits - 8)) & 0xff);
      bits -= 8;
    }
  }
  return new Uint8Array(out);
}

async function codeAt(key: CryptoKey, step: number): Promise<string> {
  const msg = new ArrayBuffer(8);
  const view = new DataView(msg);
  view.setUint32(0, Math.floor(step / 2 ** 32));
  view.setUint32(4, step >>> 0);
  const mac = new Uint8Array(await crypto.subtle.sign("HMAC", key, msg));
  const o = mac[mac.length - 1] & 0x0f;
  const n = ((mac[o] & 0x7f) << 24) | (mac[o + 1] << 16) | (mac[o + 2] << 8) | mac[o + 3];
  return String(n % 1_000_000).padStart(6, "0");
}

/**
 * Returns the 30-second step the code belongs to (now, or one step either side for clock drift),
 * or null if it doesn't match. The caller must reject steps it has already accepted.
 */
export async function matchTotp(secret: string, code: string, nowSec = Date.now() / 1000): Promise<number | null> {
  if (!/^\d{6}$/.test(code)) return null;
  const key = await crypto.subtle.importKey("raw", base32Decode(secret), { name: "HMAC", hash: "SHA-1" }, false, ["sign"]);
  const now = Math.floor(nowSec / STEP);
  const enc = new TextEncoder();
  let found: number | null = null;
  for (const step of [now - 1, now, now + 1]) {
    // Check every candidate (no early exit) and compare in constant time.
    if (crypto.subtle.timingSafeEqual(enc.encode(await codeAt(key, step)), enc.encode(code))) found = step;
  }
  return found;
}
