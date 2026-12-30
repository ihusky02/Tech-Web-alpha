// SPDX-License-Identifier: GPL-3.0-or-later
// Web Crypto AES-256-GCM + PBKDF2-SHA256 envelope codec for the Chrome companion extension,
// wire-compatible with Tech-Web's Python OpenSSL libcrypto implementation.

// === Key Derivation Parameters & Base64 Helpers ===
// Enforces PBKDF2 iteration bounds and converts byte arrays to/from Base64 for JSON envelopes.
const PBKDF2_ITERATIONS = 600000;
const PBKDF2_MIN_ITERATIONS = 100000;
const PBKDF2_MAX_ITERATIONS = 5000000;

function toBase64(bytes) {
  let bin = "";
  for (let i = 0; i < bytes.length; i++) bin += String.fromCharCode(bytes[i]);
  return btoa(bin);
}

function fromBase64(b64) {
  const bin = atob(b64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

async function deriveKey(password, saltBytes, iterations = PBKDF2_ITERATIONS) {
  const enc = new TextEncoder();
  const baseKey = await crypto.subtle.importKey(
    "raw",
    enc.encode(password),
    { name: "PBKDF2" },
    false,
    ["deriveKey"]
  );
  return crypto.subtle.deriveKey(
    { name: "PBKDF2", salt: saltBytes, iterations, hash: "SHA-256" },
    baseKey,
    { name: "AES-GCM", length: 256 },
    false,
    ["encrypt", "decrypt"]
  );
}

// === AES-256-GCM Envelope Encryption & Decryption ===
// Derives a 256-bit key per envelope and splits/recombines ciphertext and 128-bit GCM authentication tag.
export async function encryptEnvelope(obj, masterPassword) {
  const salt = crypto.getRandomValues(new Uint8Array(16));
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const key = await deriveKey(masterPassword, salt, PBKDF2_ITERATIONS);
  const plaintext = new TextEncoder().encode(JSON.stringify(obj));

  const combined = new Uint8Array(
    await crypto.subtle.encrypt({ name: "AES-GCM", iv, tagLength: 128 }, key, plaintext)
  );
  const ct = combined.slice(0, combined.length - 16);
  const tag = combined.slice(combined.length - 16);

  return {
    v: 1,
    alg: "PBKDF2-SHA256+AES-256-GCM",
    iter: PBKDF2_ITERATIONS,
    salt: toBase64(salt),
    iv: toBase64(iv),
    ct: toBase64(ct),
    tag: toBase64(tag)
  };
}

export async function decryptEnvelope(env, masterPassword) {
  if (!env || env.v !== 1) throw new Error("Unsupported envelope version");
  const salt = fromBase64(env.salt);
  const iv = fromBase64(env.iv);
  const ct = fromBase64(env.ct);
  const tag = fromBase64(env.tag);
  const combined = new Uint8Array(ct.length + tag.length);
  combined.set(ct, 0);
  combined.set(tag, ct.length);

  const iterations = Number(env.iter || PBKDF2_ITERATIONS);
  if (!Number.isInteger(iterations) || iterations < PBKDF2_MIN_ITERATIONS || iterations > PBKDF2_MAX_ITERATIONS) {
    throw new Error(`Unsupported PBKDF2 iteration count: ${iterations}`);
  }
  const key = await deriveKey(masterPassword, salt, iterations);
  const plainBuf = await crypto.subtle.decrypt(
    { name: "AES-GCM", iv, tagLength: 128 },
    key,
    combined
  );
  return JSON.parse(new TextDecoder().decode(plainBuf));
}
