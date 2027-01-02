// SPDX-License-Identifier: GPL-3.0-or-later
// Manifest V3 service worker for the Tech-Web Chrome companion extension.
// Performs two-way E2EE synchronization of bookmarks and imported passwords via Google Drive.

import { encryptEnvelope, decryptEnvelope } from "./crypto.js";
import { getGoogleToken, downloadRemoteEnvelope, uploadRemoteEnvelope } from "./gdrive.js";

// === Bookmark Collection & Conflict-Free Merge ===
// Walks Chrome's bookmark tree and merges local/remote bookmarks and vault items by timestamp.
async function collectChromeBookmarks() {
  const tree = await chrome.bookmarks.getTree();
  const out = [];
  function walk(nodes, folderName) {
    for (const n of nodes || []) {
      if (n.url && /^https?:\/\//i.test(n.url)) {
        out.push({
          id: "chrome_" + n.id,
          title: n.title || n.url,
          url: n.url,
          folder: folderName || "Bookmarks",
          updatedAt: Math.floor((n.dateAdded || Date.now()) / 1000)
        });
      }
      if (n.children) walk(n.children, n.title || folderName);
    }
  }
  walk(tree, "Bookmarks");
  return out;
}

function mergeByUrlAndId(localBms, remoteBms) {
  const byUrl = new Map();
  for (const b of [...(remoteBms || []), ...(localBms || [])]) {
    if (!b || !b.url) continue;
    const prev = byUrl.get(b.url);
    if (!prev || (b.updatedAt || 0) >= (prev.updatedAt || 0)) {
      byUrl.set(b.url, b);
    }
  }
  return Array.from(byUrl.values());
}

function mergeById(localItems, remoteItems) {
  const byId = new Map();
  for (const item of [...(remoteItems || []), ...(localItems || [])]) {
    if (!item || !item.id) continue;
    const prev = byId.get(item.id);
    if (!prev || (item.updatedAt || 0) >= (prev.updatedAt || 0)) {
      byId.set(item.id, item);
    }
  }
  return Array.from(byId.values());
}

// Purge any legacy plaintext importedPasswords key from chrome.storage.local on startup (SEC-004).
chrome.storage.local.remove("importedPasswords").catch(() => {});

// === End-to-End Encrypted Google Drive Sync Pipeline ===
// Downloads and decrypts the remote envelope, merges Chrome bookmarks/vault entries,
// uploads the new ciphertext, and stores any local cache ONLY as an AES-256-GCM encrypted envelope.
export async function runSync(interactive = false) {
  const session = await chrome.storage.session.get(["masterPassword", "pendingImportedPasswords"]);
  const masterPassword = session.masterPassword || "";
  if (!masterPassword) {
    return { ok: false, error: "Unlock with your master password in the popup first." };
  }

  let cachedPws = [];
  const localData = await chrome.storage.local.get(["encryptedVaultCache"]);
  if (localData.encryptedVaultCache) {
    try {
      const dec = await decryptEnvelope(localData.encryptedVaultCache, masterPassword);
      if (Array.isArray(dec)) cachedPws = dec;
      else if (dec && Array.isArray(dec.passwords)) cachedPws = dec.passwords;
    } catch (e) {
      cachedPws = [];
    }
  }
  const pendingPws = Array.isArray(session.pendingImportedPasswords) ? session.pendingImportedPasswords : [];
  const localPws = mergeById(pendingPws, cachedPws);

  const token = await getGoogleToken(interactive);
  const { fileId, envelope } = await downloadRemoteEnvelope(token);

  let remoteBms = [];
  let remotePws = [];
  if (envelope) {
    const plain = await decryptEnvelope(envelope, masterPassword);
    remoteBms = plain.bookmarks || [];
    remotePws = plain.passwords || [];
  }

  const chromeBms = await collectChromeBookmarks();
  const mergedBms = mergeByUrlAndId(chromeBms, remoteBms);
  const mergedPws = mergeById(localPws, remotePws);

  // Add any remote-only Sailfish bookmarks into a "Tech-Web (Sailfish)" folder in Chrome
  const chromeUrls = new Set(chromeBms.map((b) => b.url));
  const toImport = mergedBms.filter((b) => {
    if (!b || b.deleted) return false;
    const u = String(b.url || "").replace(/[\x00-\x1f\x7f]+/g, "").trim();
    return /^https?:\/\//i.test(u) && !chromeUrls.has(u);
  });
  if (toImport.length > 0) {
    const existing = await chrome.bookmarks.search({ title: "Tech-Web (Sailfish)" });
    let folder = existing.find((x) => !x.url);
    if (!folder) {
      folder = await chrome.bookmarks.create({ title: "Tech-Web (Sailfish)" });
    }
    for (const bm of toImport) {
      const cleanUrl = String(bm.url || "").replace(/[\x00-\x1f\x7f]+/g, "").trim();
      if (!/^https?:\/\//i.test(cleanUrl)) continue;
      await chrome.bookmarks.create({ parentId: folder.id, title: bm.title, url: cleanUrl });
    }
  }

  const payload = {
    schema: 1,
    updatedAt: Math.floor(Date.now() / 1000),
    bookmarks: mergedBms,
    passwords: mergedPws
  };
  const newEnv = await encryptEnvelope(payload, masterPassword);
  await uploadRemoteEnvelope(token, fileId, newEnv);

  const encryptedCache = await encryptEnvelope({ schema: 1, passwords: mergedPws }, masterPassword);
  const nowStr = new Date().toLocaleString();
  await chrome.storage.local.remove("importedPasswords");
  await chrome.storage.local.set({
    encryptedVaultCache: encryptedCache,
    lastSyncText: nowStr
  });
  await chrome.storage.session.remove("pendingImportedPasswords");

  return {
    ok: true,
    bookmarksCount: mergedBms.filter((b) => !b.deleted).length,
    passwordsCount: mergedPws.filter((p) => !p.deleted).length,
    lastSyncText: nowStr
  };
}

// === Extension Event Triggers & Periodic Sync ===
// Handles manual popup sync requests, 15-minute alarms, and Chrome bookmark mutation events.
chrome.runtime.onMessage.addListener((msg, _sender, sendResponse) => {
  if (msg?.type === "SYNC_NOW") {
    runSync(!!msg.interactive)
      .then((res) => sendResponse(res))
      .catch((err) => sendResponse({ ok: false, error: String(err.message || err) }));
    return true;
  }
});

chrome.alarms.create("techwebAutoSync", { periodInMinutes: 15 });
chrome.alarms.onAlarm.addListener((alarm) => {
  if (alarm.name === "techwebAutoSync") {
    runSync(false).catch(() => {});
  }
});

chrome.bookmarks.onCreated.addListener(() => runSync(false).catch(() => {}));
chrome.bookmarks.onRemoved.addListener(() => runSync(false).catch(() => {}));
chrome.bookmarks.onChanged.addListener(() => runSync(false).catch(() => {}));
