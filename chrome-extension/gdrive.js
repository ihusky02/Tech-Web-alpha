// SPDX-License-Identifier: GPL-3.0-or-later
// Google Drive v3 appDataFolder transport for the Tech-Web Chrome companion extension.
// Handles Chrome identity OAuth tokens and encrypted sync envelope lookup, download, and upload.

// === OAuth Token & Remote File Discovery ===
// Acquires Google access tokens via chrome.identity and locates techweb-sync-v1.enc in appDataFolder.
const SYNC_FILENAME = "techweb-sync-v1.enc";

export function getGoogleToken(interactive = true) {
  return new Promise((resolve, reject) => {
    chrome.identity.getAuthToken({ interactive }, (token) => {
      if (chrome.runtime.lastError || !token) {
        reject(new Error(chrome.runtime.lastError?.message || "Google auth failed"));
      } else {
        resolve(token);
      }
    });
  });
}

async function findSyncFileId(token) {
  const q = encodeURIComponent(`name='${SYNC_FILENAME}' and trashed=false`);
  const resp = await fetch(
    `https://www.googleapis.com/drive/v3/files?spaces=appDataFolder&q=${q}&fields=files(id,modifiedTime)`,
    { headers: { Authorization: `Bearer ${token}` } }
  );
  if (!resp.ok) throw new Error(`Drive list HTTP ${resp.status}`);
  const data = await resp.json();
  return data.files && data.files.length > 0 ? data.files[0].id : "";
}

// === Encrypted Envelope Download & Multipart Upload ===
// Fetches the stored JSON ciphertext or creates/patches the file in Google Drive's appDataFolder.
export async function downloadRemoteEnvelope(token) {
  const fileId = await findSyncFileId(token);
  if (!fileId) return { fileId: "", envelope: null };
  const resp = await fetch(
    `https://www.googleapis.com/drive/v3/files/${fileId}?alt=media`,
    { headers: { Authorization: `Bearer ${token}` } }
  );
  if (!resp.ok) throw new Error(`Drive download HTTP ${resp.status}`);
  return { fileId, envelope: await resp.json() };
}

export async function uploadRemoteEnvelope(token, fileId, envelope) {
  const bodyStr = JSON.stringify(envelope);
  if (fileId) {
    const resp = await fetch(
      `https://www.googleapis.com/upload/drive/v3/files/${fileId}?uploadType=media`,
      {
        method: "PATCH",
        headers: {
          Authorization: `Bearer ${token}`,
          "Content-Type": "application/json"
        },
        body: bodyStr
      }
    );
    if (!resp.ok) throw new Error(`Drive update HTTP ${resp.status}`);
    return fileId;
  }

  const boundary = "techweb_" + Math.random().toString(16).slice(2);
  const meta = JSON.stringify({ name: SYNC_FILENAME, parents: ["appDataFolder"] });
  const multipart =
    `--${boundary}\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n${meta}\r\n` +
    `--${boundary}\r\nContent-Type: application/json\r\n\r\n${bodyStr}\r\n` +
    `--${boundary}--\r\n`;

  const resp = await fetch(
    "https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart",
    {
      method: "POST",
      headers: {
        Authorization: `Bearer ${token}`,
        "Content-Type": `multipart/related; boundary=${boundary}`
      },
      body: multipart
    }
  );
  if (!resp.ok) throw new Error(`Drive create HTTP ${resp.status}`);
  const created = await resp.json();
  return created.id || "";
}
