// SPDX-License-Identifier: GPL-3.0-or-later
// Popup UI controller for the Tech-Web Chrome companion extension; handles master-password
// session unlocking, manual E2EE Drive sync, and Chrome Passwords CSV import.

// === DOM References & Chrome CSV Parser ===
// Updates popup status messages and parses RFC-style quoted CSV exports from Chrome Password Manager.
const statusEl = document.getElementById("status");
const masterInput = document.getElementById("masterPw");
const csvInput = document.getElementById("csvFile");

function setStatus(msg, isError = false) {
  statusEl.style.color = isError ? "#ff6b6b" : "#1de9b6";
  statusEl.textContent = msg;
}

function parseCsvLine(line) {
  const out = [];
  let cur = "";
  let inQuotes = false;
  for (let i = 0; i < line.length; i++) {
    const ch = line[i];
    if (inQuotes) {
      if (ch === '"' && line[i + 1] === '"') { cur += '"'; i++; }
      else if (ch === '"') inQuotes = false;
      else cur += ch;
    } else {
      if (ch === '"') inQuotes = true;
      else if (ch === ",") { out.push(cur); cur = ""; }
      else cur += ch;
    }
  }
  out.push(cur);
  return out;
}

function parseChromePasswordsCsv(text) {
  const lines = text.replace(/\r/g, "").split("\n").filter((l) => l.trim().length > 0);
  if (lines.length < 2) return [];
  const header = parseCsvLine(lines[0]).map((h) => h.trim().toLowerCase());
  const idx = (k) => header.indexOf(k);
  const now = Math.floor(Date.now() / 1000);
  const entries = [];
  for (let i = 1; i < lines.length; i++) {
    const cols = parseCsvLine(lines[i]);
    const url = (cols[idx("url")] || "").trim();
    const username = (cols[idx("username")] || "").trim();
    const password = (cols[idx("password")] || "").trim();
    const name = (cols[idx("name")] || url || "Login").trim();
    const note = (cols[idx("note")] || "").trim();
    if (!password && !username) continue;
    const uid = (typeof crypto !== "undefined" && typeof crypto.randomUUID === "function")
      ? crypto.randomUUID().replace(/-/g, "").slice(0, 16)
      : Array.from(crypto.getRandomValues(new Uint8Array(8))).map((b) => b.toString(16).padStart(2, "0")).join("");
    entries.push({
      id: "pw_" + uid + "_" + i,
      name,
      url,
      username,
      password,
      note,
      updatedAt: now
    });
  }
  return entries;
}

// === Session Unlock, Sync & CSV Import Handlers ===
// Restores last-sync status and wires the unlock, sync-now, and CSV import buttons to the service worker.
chrome.storage.local.get(["lastSyncText"], (res) => {
  if (res.lastSyncText) setStatus(`Last sync: ${res.lastSyncText}`);
});

document.getElementById("unlockBtn").addEventListener("click", async () => {
  const pw = masterInput.value || "";
  if (pw.length < 4) {
    setStatus("Master password must be at least 4 characters.", true);
    return;
  }
  await chrome.storage.session.set({ masterPassword: pw });
  masterInput.value = "";
  setStatus("Session unlocked. Ready to sync.");
});

document.getElementById("syncBtn").addEventListener("click", async () => {
  if ((masterInput.value || "").length >= 4) {
    await chrome.storage.session.set({ masterPassword: masterInput.value });
    masterInput.value = "";
  }
  setStatus("Syncing with Google Drive...");
  chrome.runtime.sendMessage({ type: "SYNC_NOW", interactive: true }, (res) => {
    if (res && res.ok) {
      setStatus(`Synced ${res.bookmarksCount} bookmarks & ${res.passwordsCount} logins (${res.lastSyncText})`);
    } else {
      setStatus(res?.error || "Sync failed", true);
    }
  });
});

document.getElementById("importBtn").addEventListener("click", async () => {
  const file = csvInput.files?.[0];
  if (!file) {
    setStatus("Choose a Chrome Passwords CSV file first.", true);
    return;
  }
  const text = await file.text();
  const parsed = parseChromePasswordsCsv(text);
  if (parsed.length === 0) {
    setStatus("No password rows found in CSV.", true);
    return;
  }
  // Require unlocked session and hold imported logins in RAM-only chrome.storage.session
  // (never write plaintext passwords to chrome.storage.local on disk — SEC-004).
  if ((masterInput.value || "").length >= 4) {
    await chrome.storage.session.set({ masterPassword: masterInput.value });
    masterInput.value = "";
  }
  const sess = await chrome.storage.session.get(["masterPassword", "pendingImportedPasswords"]);
  if (!sess.masterPassword) {
    setStatus("Unlock with your master password first so imported logins stay encrypted.", true);
    return;
  }
  const prev = Array.isArray(sess.pendingImportedPasswords) ? sess.pendingImportedPasswords : [];
  await chrome.storage.session.set({ pendingImportedPasswords: [...prev, ...parsed] });
  await chrome.storage.local.remove("importedPasswords");
  setStatus(`Imported ${parsed.length} logins into encrypted session. Syncing...`);
  chrome.runtime.sendMessage({ type: "SYNC_NOW", interactive: true }, (res) => {
    if (res && res.ok) {
      setStatus(`Imported ${parsed.length} & encrypted/synced (${res.passwordsCount} total logins).`);
    } else {
      setStatus(`Held ${parsed.length} in RAM session only. ${res?.error || "Retry sync to upload."}`, true);
    }
  });
});
