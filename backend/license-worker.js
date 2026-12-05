/**
 * FapFeed License + Zero-Knowledge Backup + Encrypted Share Drop Worker
 * Deploy on Cloudflare Workers (free tier) with a bound KV namespace `LICENSES`.
 *
 * Required Wrangler Secrets (never commit secrets into source control!):
 *   wrangler secret put TELEGRAM_BOT_TOKEN
 *   wrangler secret put ADMIN_USER_ID
 *   wrangler secret put WEBHOOK_SECRET
 */

const DAY_SEC = 86400;

const CORS_HEADERS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "GET, POST, PUT, OPTIONS",
  "Access-Control-Allow-Headers": "Content-Type, X-License-Key, X-Device-Id, X-File-Name, X-Direct-Secret, X-Mime-Type, X-Nonce-B64",
};

function json(data, status = 200) {
  return new Response(JSON.stringify(data), {
    status,
    headers: {
      "Content-Type": "application/json",
      ...CORS_HEADERS,
    },
  });
}

function safeJsonParse(raw, fallback = null) {
  if (!raw) return fallback;
  try {
    return JSON.parse(raw);
  } catch {
    return fallback;
  }
}

function formatOsLabel(raw) {
  const s = String(raw || "?").trim();
  if (!s || s === "?") return "iOS ?";
  return s.toLowerCase().startsWith("android") ? s : `iOS ${s}`;
}

function nowSec() {
  return Math.floor(Date.now() / 1000);
}

function parseDuration(raw) {
  const token = String(raw || "").trim().toLowerCase();
  if (!token) return null;
  if (token === "lifetime" || token === "perm" || token === "forever") {
    return { lifetime: true, seconds: null, label: "Lifetime" };
  }
  const match = token.match(/^(\d+)(m|h|d|w|mo|y)$/);
  if (!match) return null;
  const n = parseInt(match[1], 10);
  const unit = match[2];
  if (n <= 0) return null;
  const mult = {
    m: 60,
    h: 3600,
    d: DAY_SEC,
    w: 7 * DAY_SEC,
    mo: 30 * DAY_SEC,
    y: 365 * DAY_SEC,
  }[unit];
  const labelMap = {
    m: `${n} Min`,
    h: `${n} Hour${n > 1 ? "s" : ""}`,
    d: `${n} Day${n > 1 ? "s" : ""}`,
    w: `${n} Week${n > 1 ? "s" : ""}`,
    mo: `${n} Month${n > 1 ? "s" : ""}`,
    y: `${n} Year${n > 1 ? "s" : ""}`,
  };
  return { lifetime: false, seconds: n * mult, label: labelMap[unit] };
}

function generateLicenseKey() {
  const alphabet = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789";
  const bytes = new Uint8Array(12);
  crypto.getRandomValues(bytes);
  const seg = (start, len) =>
    Array.from(bytes.slice(start, start + len), (b) => alphabet[b % alphabet.length]).join("");
  return `TT-${seg(0, 4)}-${seg(4, 4)}-${seg(8, 4)}`;
}

function randomId(len = 12) {
  const alphabet = "abcdefghjkmnpqrstuvwxyz23456789";
  const bytes = new Uint8Array(len);
  crypto.getRandomValues(bytes);
  return Array.from(bytes, (b) => alphabet[b % alphabet.length]).join("");
}

function formatRemaining(rec) {
  if (rec.revoked) return "REVOKED";
  if (rec.lifetime) return "Lifetime";
  if (!rec.activatedAt) return `${rec.durationLabel} (unused)`;
  const rem = (rec.expiresAt || 0) - nowSec();
  if (rem <= 0) return "EXPIRED";
  const d = Math.floor(rem / DAY_SEC);
  const h = Math.floor((rem % DAY_SEC) / 3600);
  if (d > 0) return `${d}d ${h}h left`;
  const m = Math.max(1, Math.floor((rem % 3600) / 60));
  return `${h}h ${m}m left`;
}

function canonicalizeLicenseKey(rawKey) {
  const cleaned = String(rawKey || "")
    .replace(/[\u200B-\u200F\u202A-\u202E\u2060\uFEFF\u00AD\u00A0]/g, "")
    .replace(/[\u2010-\u2015\u2212\uFE58\uFE63\uFF0D]/g, "-")
    .toUpperCase();
  const embedded = cleaned.match(/TT-[A-Z0-9]{4}-[A-Z0-9]{4}-[A-Z0-9]{4}/);
  if (embedded) return embedded[0];
  const alnum = cleaned.replace(/[^A-Z0-9]/g, "");
  if (/^TT[A-Z0-9]{12}$/.test(alnum)) {
    return `${alnum.slice(0, 2)}-${alnum.slice(2, 6)}-${alnum.slice(6, 10)}-${alnum.slice(10, 14)}`;
  }
  return cleaned.trim();
}

async function getLicense(env, rawKey) {
  const key = canonicalizeLicenseKey(rawKey);
  if (!key) return null;
  const raw = await env.LICENSES.get(`lic:${key}`);
  return safeJsonParse(raw, null);
}

async function deleteLicense(env, rawKey) {
  const key = canonicalizeLicenseKey(rawKey);
  if (!key) return { ok: false, key: "" };
  await Promise.all([
    env.LICENSES.delete(`lic:${key}`).catch(() => null),
    env.LICENSES.delete(`backup:${key}`).catch(() => null),
    env.LICENSES.delete(`backup_ver:${key}`).catch(() => null),
    env.LICENSES.delete(`backup_prev:${key}`).catch(() => null),
  ]);
  try {
    const idxRaw = await env.LICENSES.get("index:recent");
    const idx = safeJsonParse(idxRaw, []);
    if (Array.isArray(idx) && idx.includes(key)) {
      await env.LICENSES.put("index:recent", JSON.stringify(idx.filter((k) => k !== key)));
    }
  } catch {}
  return { ok: true, key };
}

function buildLicenseMetadata(rec) {
  const devs = rec.devices && typeof rec.devices === "object" ? Object.values(rec.devices) : [];
  const firstDev = devs[0] || null;
  return {
    key: rec.key,
    admin: Boolean(rec.admin),
    revoked: Boolean(rec.revoked),
    lifetime: Boolean(rec.lifetime),
    activatedAt: rec.activatedAt || null,
    expiresAt: rec.expiresAt || null,
    durationLabel: String(rec.durationLabel || "").slice(0, 32),
    maxDevices: rec.maxDevices || 1,
    deviceIds: Array.isArray(rec.deviceIds) ? rec.deviceIds.slice(0, 10) : [],
    createdAt: rec.createdAt || 0,
    note: String(rec.note || "").slice(0, 80),
    devices: firstDev ? { _0: { model: firstDev.model || "", ios: firstDev.ios || "", app: firstDev.app || "", lastSeenAt: firstDev.lastSeenAt || 0 } } : {},
  };
}

async function saveLicense(env, rec) {
  await env.LICENSES.put(`lic:${rec.key}`, JSON.stringify(rec), {
    metadata: buildLicenseMetadata(rec),
  });
}

function constantTimeEqual(aStr, bStr) {
  const a = new TextEncoder().encode(String(aStr || ""));
  const b = new TextEncoder().encode(String(bStr || ""));
  const len = Math.max(a.length, b.length);
  let diff = a.length ^ b.length;
  for (let i = 0; i < len; i++) {
    diff |= (a[i] || 0) ^ (b[i] || 0);
  }
  return diff === 0 && a.length > 0;
}

function validateRecordAccess(rec, deviceId, opts = {}) {
  if (!rec) return { ok: false, error: "License key not found." };
  if (rec.revoked) return { ok: false, error: "This license key has been revoked." };
  if (!rec.lifetime && rec.activatedAt && rec.expiresAt && nowSec() >= rec.expiresAt) {
    return { ok: false, error: "License key has expired." };
  }
  const dev = String(deviceId || "").trim();
  if ((opts.requireDeviceId || opts.requireBoundDevice) && !dev) {
    return { ok: false, error: "Missing deviceId." };
  }
  const devices = Array.isArray(rec.deviceIds) ? rec.deviceIds : [];
  if (opts.requireBoundDevice) {
    if (!devices.includes(dev)) {
      return { ok: false, error: "Device is not activated on this license key." };
    }
    return { ok: true };
  }
  if (dev && !devices.includes(dev)) {
    const cap = Math.max(1, rec.maxDevices || 1);
    if (devices.length >= cap) {
      return {
        ok: false,
        error: `Key already active on ${devices.length}/${cap} device(s). Ask admin for /unbind.`,
      };
    }
  }
  return { ok: true };
}

function stripHtmlTags(s) {
  return String(s || "").replace(/<[^>]*>/g, "");
}

function safeTruncateTelegram(text, maxLen = 3940) {
  const str = String(text || "");
  if (str.length <= maxLen) return str;
  const cut = str.slice(0, maxLen);
  const lastNl = cut.lastIndexOf("\n");
  const base = lastNl > maxLen - 600 ? cut.slice(0, lastNl) : cut;
  return base + "\n…(truncated)";
}

async function sendTelegram(env, chatId, text, replyMarkup = null) {
  if (!env.TELEGRAM_BOT_TOKEN) return false;
  const safeText = safeTruncateTelegram(text);
  const payload = {
    chat_id: chatId,
    text: safeText,
    parse_mode: "HTML",
    disable_web_page_preview: true,
  };
  if (replyMarkup) payload.reply_markup = replyMarkup;
  try {
    const r = await fetch(`https://api.telegram.org/bot${env.TELEGRAM_BOT_TOKEN}/sendMessage`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(payload),
    });
    if (r.ok) return true;
    // Fallback to plain text if truncated/malformed HTML caused HTTP 400
    if (r.status === 400) {
      const plainPayload = { ...payload, text: stripHtmlTags(safeText) };
      delete plainPayload.parse_mode;
      const r2 = await fetch(`https://api.telegram.org/bot${env.TELEGRAM_BOT_TOKEN}/sendMessage`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(plainPayload),
      });
      return r2.ok;
    }
    return false;
  } catch {
    return false;
  }
}

async function sendTelegramDocumentUrl(env, chatId, docUrl, caption = "", replyMarkup = null) {
  if (!env.TELEGRAM_BOT_TOKEN) return false;
  const payload = {
    chat_id: chatId,
    document: docUrl,
    caption: String(caption || "").slice(0, 1000),
    parse_mode: "HTML",
  };
  if (replyMarkup) payload.reply_markup = replyMarkup;
  try {
    const r = await fetch(`https://api.telegram.org/bot${env.TELEGRAM_BOT_TOKEN}/sendDocument`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(payload),
    });
    return r.ok;
  } catch {
    return false;
  }
}

async function sendTelegramBinaryFile(env, chatId, sourceUrl, filename, caption = "", replyMarkup = null) {
  if (!env.TELEGRAM_BOT_TOKEN) return { ok: false, error: "no_token" };
  try {
    const dl = await fetch(sourceUrl, {
      headers: { "User-Agent": "FapFeed-Worker" },
      redirect: "follow",
    });
    if (!dl.ok) return { ok: false, error: `download_${dl.status}` };
    const cl = Number(dl.headers.get("Content-Length") || 0);
    if (cl > 49 * 1024 * 1024) {
      return { ok: false, error: `too_large_${cl}` };
    }
    const buf = await dl.arrayBuffer();
    if (!buf || buf.byteLength < 100_000) {
      return { ok: false, error: `too_small_${buf?.byteLength || 0}` };
    }
    if (buf.byteLength > 49 * 1024 * 1024) {
      return { ok: false, error: `too_large_${buf.byteLength}` };
    }
    const form = new FormData();
    form.append("chat_id", String(chatId));
    form.append("document", new Blob([buf], { type: "application/octet-stream" }), filename);
    if (caption) {
      form.append("caption", String(caption).slice(0, 1000));
      form.append("parse_mode", "HTML");
    }
    if (replyMarkup) {
      form.append("reply_markup", JSON.stringify(replyMarkup));
    }
    const r = await fetch(`https://api.telegram.org/bot${env.TELEGRAM_BOT_TOKEN}/sendDocument`, {
      method: "POST",
      body: form,
    });
    if (!r.ok) {
      const txt = await r.text().catch(() => "");
      return { ok: false, error: `tg_${r.status}:${txt.slice(0, 160)}` };
    }
    return { ok: true, bytes: buf.byteLength };
  } catch (e) {
    return { ok: false, error: String(e?.message || e) };
  }
}

async function editTelegramMessage(env, chatId, messageId, text, replyMarkup = null) {
  if (!env.TELEGRAM_BOT_TOKEN) return;
  const safeText = safeTruncateTelegram(text);
  const payload = {
    chat_id: chatId,
    message_id: messageId,
    text: safeText,
    parse_mode: "HTML",
    disable_web_page_preview: true,
  };
  if (replyMarkup) payload.reply_markup = replyMarkup;
  try {
    const r = await fetch(`https://api.telegram.org/bot${env.TELEGRAM_BOT_TOKEN}/editMessageText`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(payload),
    });
    if (!r.ok && r.status === 400) {
      const plainPayload = { ...payload, text: stripHtmlTags(safeText) };
      delete plainPayload.parse_mode;
      await fetch(`https://api.telegram.org/bot${env.TELEGRAM_BOT_TOKEN}/editMessageText`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(plainPayload),
      }).catch(() => null);
    }
  } catch {}
}

async function answerCallbackQuery(env, callbackQueryId, text = "") {
  if (!env.TELEGRAM_BOT_TOKEN || !callbackQueryId) return;
  await fetch(`https://api.telegram.org/bot${env.TELEGRAM_BOT_TOKEN}/answerCallbackQuery`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ callback_query_id: callbackQueryId, text }),
  }).catch(() => null);
}

async function getRemoteConfig(env) {
  const raw = await env.LICENSES.get("config:app");
  if (!raw) return { announcement: null, announcementId: null, minVersion: null, maintenance: null };
  try {
    return JSON.parse(raw);
  } catch {
    return { announcement: null, announcementId: null, minVersion: null, maintenance: null };
  }
}

async function saveRemoteConfig(env, cfg) {
  await env.LICENSES.put("config:app", JSON.stringify(cfg));
}

async function listAllLicenses(env) {
  const entries = [];
  let cursor = undefined;
  do {
    const res = await env.LICENSES.list({ prefix: "lic:", cursor, limit: 1000 });
    for (const k of res.keys || []) entries.push(k);
    cursor = res.list_complete ? undefined : res.cursor;
  } while (cursor);

  const records = [];
  const missingMetaKeys = [];
  for (const entry of entries) {
    if (entry.metadata && entry.metadata.key) {
      records.push(entry.metadata);
    } else {
      missingMetaKeys.push(entry.name);
    }
  }
  // Fallback only for older keys saved before KV metadata optimization (capped to stay under subrequest limit)
  for (let i = 0; i < Math.min(missingMetaKeys.length, 40); i += 20) {
    const chunk = missingMetaKeys.slice(i, i + 20);
    const vals = await Promise.all(chunk.map((k) => env.LICENSES.get(k)));
    for (const raw of vals) {
      const rec = safeJsonParse(raw, null);
      if (rec) records.push(rec);
    }
  }
  records.sort((a, b) => (b.createdAt || 0) - (a.createdAt || 0));
  return records;
}

function recordDeviceTelemetry(rec, deviceId, deviceInfo) {
  const dev = String(deviceId || "").trim();
  if (!dev || !deviceInfo || typeof deviceInfo !== "object") return false;
  if (!rec.devices || typeof rec.devices !== "object") rec.devices = {};
  const prev = rec.devices[dev] || {};
  const model = String(deviceInfo.model || prev.model || "Unknown").slice(0, 48);
  const modelId = String(deviceInfo.modelId || prev.modelId || "").slice(0, 32);
  const ios = String(deviceInfo.ios || prev.ios || "?").slice(0, 20);
  const app = String(deviceInfo.app || prev.app || "1.0").slice(0, 20);
  const platform = String(
    deviceInfo.platform || prev.platform || (ios.toLowerCase().startsWith("android") ? "android" : "ios")
  ).slice(0, 16);
  const now = nowSec();
  // Debounce telemetry KV writes to 6h unless device/OS/app version changed (protects free-tier 1,000 KV writes/day)
  const changed =
    !prev.lastSeenAt ||
    prev.model !== model ||
    prev.ios !== ios ||
    prev.app !== app ||
    prev.platform !== platform ||
    now - prev.lastSeenAt >= 6 * 3600;
  rec.devices[dev] = {
    model,
    modelId,
    ios,
    app,
    platform,
    firstSeenAt: prev.firstSeenAt || now,
    lastSeenAt: now,
  };
  return changed;
}

function classifyLicenseState(rec) {
  if (rec.revoked) return "revoked";
  if (!rec.activatedAt) return "unused";
  if (!rec.lifetime && rec.expiresAt && nowSec() >= rec.expiresAt) return "expired";
  return "active";
}

function formatKeyDetails(rec) {
  const devs = rec.devices && typeof rec.devices === "object" ? Object.entries(rec.devices) : [];
  const devLines = devs.map(([, info]) => {
    const agoSec = Math.max(0, nowSec() - (info.lastSeenAt || 0));
    const agoMin = Math.floor(agoSec / 60);
    const agoStr =
      agoMin < 2
        ? "just now"
        : agoMin < 60
        ? `${agoMin}m ago`
        : agoMin < 1440
        ? `${Math.floor(agoMin / 60)}h ago`
        : `${Math.floor(agoMin / 1440)}d ago`;
    const statusDot = agoSec < 86400 ? "🟢" : agoSec < 7 * 86400 ? "🟡" : "⚪";
    const osRaw = String(info.ios || "?");
    const isAndroid = info.platform === "android" || osRaw.toLowerCase().startsWith("android");
    const platIcon = isAndroid ? "🤖" : "🍎";
    const osLabel = isAndroid ? osRaw : `iOS ${osRaw}`;
    return `  ${statusDot} ${platIcon} <b>${escapeHtmlTg(info.model || (isAndroid ? "Android" : "iPhone"))}</b> (${escapeHtmlTg(osLabel)}, v${escapeHtmlTg(info.app || "1.0")}) · <i>${agoStr}</i>`;
  });
  return [
    `<code>${rec.key}</code>`,
    rec.admin ? `Role: <b>ADMIN</b>` : `Role: Standard`,
    `Status: <b>${formatRemaining(rec)}</b>`,
    `Devices: ${(rec.deviceIds || []).length}/${rec.maxDevices || 1}`,
    ...devLines,
    rec.note ? `Note: ${escapeHtmlTg(rec.note)}` : null,
  ]
    .filter(Boolean)
    .join("\n");
}

function keyActionKeyboard(rec) {
  const noteRow = rec.note
    ? [
        { text: "📝 Set Note", callback_data: `k:note:${rec.key}` },
        { text: "🗑 Clear Note", callback_data: `k:clrnote:${rec.key}` },
        { text: "🔄 Refresh", callback_data: `k:ref:${rec.key}` },
      ]
    : [
        { text: "📝 Set Note", callback_data: `k:note:${rec.key}` },
        { text: "🔄 Refresh", callback_data: `k:ref:${rec.key}` },
      ];
  return {
    inline_keyboard: [
      [
        { text: "+7d", callback_data: `k:ext7:${rec.key}` },
        { text: "+30d", callback_data: `k:ext30:${rec.key}` },
        { text: "Lifetime", callback_data: `k:life:${rec.key}` },
        { text: "⏱ Custom", callback_data: `k:extc:${rec.key}` },
      ],
      [
        { text: "-1 Dev", callback_data: `k:devm1:${rec.key}` },
        { text: "+1 Dev", callback_data: `k:dev1:${rec.key}` },
        { text: "+5 Dev", callback_data: `k:dev5:${rec.key}` },
      ],
      [
        { text: "📱 Unbind Devices", callback_data: `k:unbmenu:${rec.key}` },
        rec.revoked
          ? { text: "✅ Unrevoke", callback_data: `k:unrev:${rec.key}` }
          : { text: "🚫 Revoke", callback_data: `k:rev:${rec.key}` },
      ],
      noteRow,
      [
        { text: "🗑 Delete Key", callback_data: `k:delask:${rec.key}` },
      ],
      [
        { text: "🔑 All Keys", callback_data: "keys:all:1" },
        { text: "🏠 Menu", callback_data: "menu:home" },
      ],
    ],
  };
}

function unbindDevicesKeyboard(rec) {
  const ids = Array.isArray(rec.deviceIds) ? rec.deviceIds : [];
  const devMap = rec.devices || {};
  const rows = ids.map((id, idx) => {
    const info = devMap[id] || {};
    const label = info.model || `Device ${idx + 1}`;
    const osRaw = String(info.ios || "");
    const tag = osRaw.toLowerCase().startsWith("android") ? "Android" : (osRaw ? `iOS ${osRaw}` : "");
    const btnText = `❌ Unbind ${label}${tag ? ` (${tag})` : ""}`.slice(0, 48);
    const idPrefix = String(id).replace(/[^a-zA-Z0-9_-]/g, "").slice(0, 12) || String(idx);
    return [{ text: btnText, callback_data: `k:unbd:${idPrefix}:${rec.key}` }];
  });
  if (ids.length > 0) {
    rows.push([{ text: `🗑 Unbind ALL (${ids.length})`, callback_data: `k:unball:${rec.key}` }]);
  }
  rows.push([{ text: "← Back to Key", callback_data: `k:open:${rec.key}` }]);
  return { inline_keyboard: rows };
}

async function buildHomeMenu(env) {
  const alertsOn = (await env.LICENSES.get("alerts:enabled")) === "1";
  const cfg = await getRemoteConfig(env);
  const statusBits = [];
  if (cfg.maintenance) statusBits.push("🛠 Maintenance: <b>ON</b>");
  if (cfg.minVersion) statusBits.push(`📱 Min Ver: <b>v${escapeHtmlTg(cfg.minVersion)}</b>`);
  if (cfg.announcement) statusBits.push(`📢 Banner: <i>${escapeHtmlTg(cfg.announcement)}</i>`);
  const text = [
    `<b>FapFeed Admin Panel</b>`,
    `Every command is a button — zero typing required.`,
    statusBits.length ? `\n${statusBits.join("\n")}` : null,
  ]
    .filter(Boolean)
    .join("\n");

  const keyboard = {
    inline_keyboard: [
      [
        { text: "📊 Fleet & Users", callback_data: "stats:ref" },
        { text: "🔑 All Keys", callback_data: "keys:all:1" },
      ],
      [
        { text: "➕ New Key", callback_data: "menu:new" },
        { text: "👑 New Admin Key", callback_data: "menu:newadmin" },
      ],
      [
        { text: "📦 Batch Keys", callback_data: "menu:batch" },
        { text: "🔍 Search Keys", callback_data: "menu:find" },
      ],
      [
        { text: "⚙️ Config & Gates", callback_data: "menu:config" },
        { text: "⚠️ Error Log", callback_data: "menu:errors" },
      ],
      [
        { text: alertsOn ? "🔔 Alerts: ON" : "🔕 Alerts: OFF", callback_data: "menu:alerts" },
        { text: "🎬 Watchit Links", callback_data: "wlist:page:1" },
      ],
      [
        { text: "📲 Latest APK & IPA", callback_data: "menu:builds" },
        { text: "📤 Direct IG Drop", callback_data: "menu:directig" },
      ],
      [
        { text: "🆔 My ID", callback_data: "menu:myid" },
        { text: "❓ All Commands", callback_data: "menu:help" },
      ],
    ],
  };
  return { text, keyboard };
}

function buildCreateKeyMenu(isAdmin, maxDev = 1) {
  const tag = isAdmin ? "adm" : "std";
  const label = isAdmin ? "👑 New ADMIN Key" : "➕ New Standard Key";
  const text = `<b>${label}</b>\nDevice Cap: <b>${maxDev}</b> · Choose a duration (starts on first activation):`;
  const devRow = [1, 3, 5, 10].map((d) => ({
    text: d === maxDev ? `• ${d} Dev •` : `${d} Dev`,
    callback_data: `menu:${isAdmin ? "newadmin" : "new"}:${d}`,
  }));
  const keyboard = {
    inline_keyboard: [
      devRow,
      [
        { text: "12 Hours", callback_data: `gen:${tag}:12h:${maxDev}` },
        { text: "7 Days", callback_data: `gen:${tag}:7d:${maxDev}` },
        { text: "30 Days", callback_data: `gen:${tag}:30d:${maxDev}` },
      ],
      [
        { text: "1 Year", callback_data: `gen:${tag}:1y:${maxDev}` },
        { text: "Lifetime", callback_data: `gen:${tag}:lifetime:${maxDev}` },
        { text: "⏱ Custom", callback_data: `gen:${tag}:custom:${maxDev}` },
      ],
      [{ text: "🏠 Back to Menu", callback_data: "menu:home" }],
    ],
  };
  return { text, keyboard };
}

function buildBatchMenu(count = 5, maxDev = 1) {
  const text = `<b>📦 Batch Generate Keys</b>\nCount: <b>${count} keys</b> · Device Cap: <b>${maxDev}</b>\nPick duration to generate immediately:`;
  const countRow = [5, 10, 25].map((c) => ({
    text: c === count ? `• ${c}× •` : `${c}×`,
    callback_data: `menu:batch:${c}:${maxDev}`,
  }));
  const devRow = [1, 3, 5].map((d) => ({
    text: d === maxDev ? `• ${d} Dev •` : `${d} Dev`,
    callback_data: `menu:batch:${count}:${d}`,
  }));
  const keyboard = {
    inline_keyboard: [
      countRow,
      devRow,
      [
        { text: `${count}× 7d`, callback_data: `gen:batch:7d:${count}:${maxDev}` },
        { text: `${count}× 30d`, callback_data: `gen:batch:30d:${count}:${maxDev}` },
      ],
      [
        { text: `${count}× 1y`, callback_data: `gen:batch:1y:${count}:${maxDev}` },
        { text: `${count}× Lifetime`, callback_data: `gen:batch:lifetime:${count}:${maxDev}` },
      ],
      [{ text: "🏠 Back to Menu", callback_data: "menu:home" }],
    ],
  };
  return { text, keyboard };
}

async function buildConfigMenu(env) {
  const cfg = await getRemoteConfig(env);
  const alertsOn = (await env.LICENSES.get("alerts:enabled")) === "1";
  const text = [
    `<b>⚙️ Remote App Config</b>`,
    `📢 Banner: ${cfg.announcement ? escapeHtmlTg(cfg.announcement) : "<i>None</i>"}`,
    `🛠 Maintenance: ${cfg.maintenance ? `<b>ON</b> (${escapeHtmlTg(cfg.maintenance)})` : "<i>OFF</i>"}`,
    `📱 Min Version: ${cfg.minVersion ? `<b>v${escapeHtmlTg(cfg.minVersion)}</b>` : "<i>OFF</i>"}`,
    `🔔 Alerts: <b>${alertsOn ? "ON" : "OFF"}</b>`,
  ].join("\n");
  const keyboard = {
    inline_keyboard: [
      [
        { text: "📢 Set Banner", callback_data: "cfg:ann" },
        { text: "🗑 Clear Banner", callback_data: "cfg:clearann" },
      ],
      [
        { text: "🛠 Maintenance ON", callback_data: "cfg:maint" },
        { text: "✅ Maintenance OFF", callback_data: "cfg:maint_off" },
      ],
      [
        { text: "📱 Set Min Ver", callback_data: "cfg:minver" },
        { text: "🔓 Clear Min Ver", callback_data: "cfg:minver_off" },
      ],
      [
        { text: alertsOn ? "🔔 Alerts: ON" : "🔕 Alerts: OFF", callback_data: "cfg:alerts" },
        { text: "🏠 Menu", callback_data: "menu:home" },
      ],
    ],
  };
  return { text, keyboard };
}

async function buildErrorsText(env) {
  const raw = await env.LICENSES.get("errors:recent");
  const list = safeJsonParse(raw, []);
  if (!list.length) return "<b>⚠️ Recent Error Reports</b>\nNo recent anonymous error reports.";
  const lines = list.slice(0, 15).map((e) => {
    const ago = Math.max(0, Math.floor((nowSec() - (e.at || 0)) / 60));
    return `• <b>${escapeHtmlTg(e.source)}</b> — ${escapeHtmlTg(e.model || "Device")} (${escapeHtmlTg(formatOsLabel(e.ios))}, v${escapeHtmlTg(e.app || "1.0")}) · ${ago}m ago\n  <i>${escapeHtmlTg(e.detail || "")}</i>`;
  });
  return `<b>⚠️ Recent Anonymous Error Reports</b>\n${lines.join("\n")}`;
}

async function sendLatestBuildsToTelegram(env, chatId) {
  const apkUrl = "https://github.com/aokifrlol-maker/TinyTiny/releases/download/latest/FapFeed.apk";
  const ipaUrl = "https://github.com/aokifrlol-maker/TinyTiny/releases/download/latest/FapFeed.ipa";
  const ghHeaders = { "User-Agent": "FapFeed-Worker" };
  if (env.GITHUB_TOKEN) ghHeaders["Authorization"] = `Bearer ${env.GITHUB_TOKEN}`;
  let commitShort = "main";
  try {
    const r = await fetch("https://api.github.com/repos/aokifrlol-maker/TinyTiny/actions/workflows/build.yml/runs?per_page=1", {
      headers: ghHeaders,
    });
    if (r.ok) {
      const data = await r.json();
      const run = data?.workflow_runs?.[0];
      if (run?.head_sha) commitShort = String(run.head_sha).slice(0, 7);
    }
  } catch {}

  const menuKb = {
    inline_keyboard: [[{ text: "🏠 Back to Menu", callback_data: "menu:home" }]],
  };

  const apkRes = await sendTelegramBinaryFile(
    env,
    chatId,
    apkUrl,
    "FapFeed.apk",
    `🤖 <b>FapFeed Android APK</b> (<code>${escapeHtmlTg(commitShort)}</code>)`
  );
  const ipaRes = await sendTelegramBinaryFile(
    env,
    chatId,
    ipaUrl,
    "FapFeed.ipa",
    `🍎 <b>FapFeed iOS IPA</b> (<code>${escapeHtmlTg(commitShort)}</code>)`,
    menuKb
  );
  if (!apkRes.ok || !ipaRes.ok) {
    const errs = [];
    if (!apkRes.ok) errs.push(`APK: ${escapeHtmlTg(apkRes.error || "failed")}`);
    if (!ipaRes.ok) errs.push(`IPA: ${escapeHtmlTg(ipaRes.error || "failed")}`);
    await sendTelegram(env, chatId, `⚠️ <b>Build delivery warning</b>\n${errs.join("\n")}`, menuKb);
  }
  return { commitShort, apk: apkRes, ipa: ipaRes };
}

async function createAndSaveKey(env, { isAdmin = false, durSpec, maxDevices = 1, note = "" }) {
  const key = generateLicenseKey();
  const rec = {
    key,
    admin: isAdmin,
    lifetime: durSpec.lifetime,
    durationSeconds: durSpec.seconds,
    durationLabel: durSpec.label,
    maxDevices,
    note,
    createdAt: nowSec(),
    activatedAt: null,
    expiresAt: null,
    deviceIds: [],
    revoked: false,
  };
  await saveLicense(env, rec);
  const idxRaw = await env.LICENSES.get("index:recent");
  const idx = idxRaw ? JSON.parse(idxRaw) : [];
  idx.unshift(key);
  await env.LICENSES.put("index:recent", JSON.stringify(idx.slice(0, 60)));
  return rec;
}

async function searchKeysResult(env, qRaw) {
  const q = qRaw.trim().toLowerCase();
  const all = await listAllLicenses(env);
  const hits = all.filter((rec) => {
    if ((rec.key || "").toLowerCase().includes(q)) return true;
    if ((rec.note || "").toLowerCase().includes(q)) return true;
    if (rec.devices) {
      for (const info of Object.values(rec.devices)) {
        const hay = `${info.model || ""} ${info.modelId || ""} ios ${info.ios || ""}`.toLowerCase();
        if (hay.includes(q)) return true;
      }
    }
    return false;
  });
  const top = hits.slice(0, 8);
  const lines = top.map((rec) => {
    const devs = rec.devices ? Object.values(rec.devices) : [];
    const devTag = devs.length ? ` · ${escapeHtmlTg(devs[0].model || "")} (${escapeHtmlTg(devs[0].ios || "?")})` : "";
    return `<code>${rec.key}</code> — ${formatRemaining(rec)}${devTag}${rec.note ? ` (${escapeHtmlTg(rec.note)})` : ""}`;
  });
  const keyButtons = top.map((rec) => [
    { text: `🔧 ${rec.key} (${formatRemaining(rec)})`, callback_data: `k:open:${rec.key}` },
  ]);
  keyButtons.push([{ text: "🏠 Menu", callback_data: "menu:home" }]);
  return {
    text: `<b>🔍 Search "${escapeHtmlTg(q)}" (${hits.length} match${hits.length === 1 ? "" : "es"})</b>\n` + (lines.length ? lines.join("\n") : "No matches."),
    keyboard: { inline_keyboard: keyButtons },
  };
}

async function buildUsersStatsMessage(env) {
  const all = await listAllLicenses(env);
  let active = 0, unused = 0, expired = 0, revoked = 0, admins = 0;
  let active24h = 0, active7d = 0;
  const now = nowSec();
  const modelCounts = {};
  const iosCounts = {};
  const appCounts = {};

  for (const rec of all) {
    if (rec.admin) admins++;
    const st = classifyLicenseState(rec);
    if (st === "active") active++;
    else if (st === "unused") unused++;
    else if (st === "expired") expired++;
    else if (st === "revoked") revoked++;

    if (rec.devices && typeof rec.devices === "object") {
      for (const [, info] of Object.entries(rec.devices)) {
        const last = info.lastSeenAt || 0;
        if (now - last <= DAY_SEC) active24h++;
        if (now - last <= 7 * DAY_SEC) active7d++;
        if (st === "active" || now - last <= 7 * DAY_SEC) {
          const m = info.model || "Unknown Device";
          const ios = formatOsLabel(info.ios);
          const app = `v${info.app || "1.0"}`;
          modelCounts[m] = (modelCounts[m] || 0) + 1;
          iosCounts[ios] = (iosCounts[ios] || 0) + 1;
          appCounts[app] = (appCounts[app] || 0) + 1;
        }
      }
    }
  }

  const fmtTop = (obj, limit = 10) =>
    Object.entries(obj)
      .sort((a, b) => b[1] - a[1])
      .slice(0, limit)
      .map(([k, v]) => `  • ${escapeHtmlTg(k)}: <b>${v}</b>`)
      .join("\n") || "  • No device telemetry yet";

  return [
    `<b>FapFeed Fleet &amp; Users</b>`,
    `Total Keys: <b>${all.length}</b> (${admins} admin)`,
    `Active: <b>${active}</b> · Unused: <b>${unused}</b> · Expired: <b>${expired}</b> · Revoked: <b>${revoked}</b>`,
    `Active Devices: <b>${active24h}</b> (24h) · <b>${active7d}</b> (7d)`,
    ``,
    `<b>iPhone Models (Active / 7d)</b>`,
    fmtTop(modelCounts, 12),
    ``,
    `<b>iOS Versions</b>`,
    fmtTop(iosCounts, 8),
    ``,
    `<b>App Builds</b>`,
    fmtTop(appCounts, 6),
  ].join("\n");
}

async function buildAllKeysPage(env, filter = "all", page = 1) {
  const all = await listAllLicenses(env);
  const filtered = all.filter((rec) => {
    if (filter === "all") return true;
    if (filter === "admin") return Boolean(rec.admin);
    return classifyLicenseState(rec) === filter;
  });
  const perPage = 6;
  const totalPages = Math.max(1, Math.ceil(filtered.length / perPage));
  const p = Math.min(totalPages, Math.max(1, page));
  const slice = filtered.slice((p - 1) * perPage, p * perPage);

  const lines = slice.map((rec) => {
    const devs = rec.devices ? Object.values(rec.devices) : [];
    const devTag = devs.length > 0 ? ` · ${escapeHtmlTg(devs[0].model || "")} (${escapeHtmlTg(devs[0].ios || "?")})` : "";
    return `<code>${rec.key}</code> — ${formatRemaining(rec)}${devTag}${rec.note ? ` (${escapeHtmlTg(rec.note)})` : ""}`;
  });

  const text = [
    `<b>🔑 All Keys (${filter.toUpperCase()})</b> · ${filtered.length} total · Page ${p}/${totalPages}`,
    lines.length ? lines.join("\n") : "No keys match this filter.",
    ``,
    `Tap a key button below to Extend, Unbind, or Revoke:`,
  ].join("\n");

  const keyRows = slice.map((rec) => [
    {
      text: `${rec.revoked ? "🚫 " : rec.admin ? "👑 " : "🔑 "}${rec.key} · ${formatRemaining(rec)}`,
      callback_data: `k:open:${rec.key}`,
    },
  ]);

  const navRow = [];
  if (p > 1) navRow.push({ text: "◀ Prev", callback_data: `keys:${filter}:${p - 1}` });
  if (p < totalPages) navRow.push({ text: "Next ▶", callback_data: `keys:${filter}:${p + 1}` });
  navRow.push({ text: "🏠 Menu", callback_data: "menu:home" });

  const filterRow = [
    { text: filter === "all" ? "• All •" : "All", callback_data: "keys:all:1" },
    { text: filter === "active" ? "• Active •" : "Active", callback_data: "keys:active:1" },
    { text: filter === "unused" ? "• Unused •" : "Unused", callback_data: "keys:unused:1" },
  ];
  const filterRow2 = [
    { text: filter === "expired" ? "• Expired •" : "Expired", callback_data: "keys:expired:1" },
    { text: filter === "revoked" ? "• Revoked •" : "Revoked", callback_data: "keys:revoked:1" },
    { text: filter === "admin" ? "• Admin •" : "Admin", callback_data: "keys:admin:1" },
  ];
  const keyboard = { inline_keyboard: [...keyRows, filterRow, filterRow2, navRow] };
  return { text, keyboard };
}

async function handleTelegramUpdate(env, update) {
  if (update?.callback_query) {
    const cq = update.callback_query;
    const senderId = String(cq.from?.id || "");
    if (!env.ADMIN_USER_ID || String(env.ADMIN_USER_ID) !== senderId) {
      await answerCallbackQuery(env, cq.id, "Unauthorized");
      return new Response("ok");
    }
    const chatId = cq.message?.chat?.id;
    const msgId = cq.message?.message_id;
    const data = String(cq.data || "");
    const parts = data.split(":");

    try {
    if (parts[0] === "wlist" && chatId && msgId) {
      const action = parts[1] || "page";
      if (action === "del" && parts[2]) {
        const delId = parts[2].replace(/[^a-z0-9]/gi, "");
        const backPage = parseInt(parts[3] || "1", 10) || 1;
        await deleteWatchitEntry(env, delId);
        const res = await buildWatchitListPage(env, backPage);
        await editTelegramMessage(env, chatId, msgId, res.text, res.keyboard);
        await answerCallbackQuery(env, cq.id, `Deleted ${delId}`);
        return new Response("ok");
      }
      const page = parseInt(parts[2] || "1", 10) || 1;
      const res = await buildWatchitListPage(env, page);
      await editTelegramMessage(env, chatId, msgId, res.text, res.keyboard);
      await answerCallbackQuery(env, cq.id);
      return new Response("ok");
    }

    if (parts[0] === "keys" && chatId && msgId) {
      const filter = parts[1] || "all";
      const page = parseInt(parts[2] || "1", 10) || 1;
      const res = await buildAllKeysPage(env, filter, page);
      await editTelegramMessage(env, chatId, msgId, res.text, res.keyboard);
      await answerCallbackQuery(env, cq.id);
      return new Response("ok");
    }

    if (parts[0] === "menu" && chatId && msgId) {
      const sub = parts[1];
      if (sub === "home") {
        const home = await buildHomeMenu(env);
        await editTelegramMessage(env, chatId, msgId, home.text, home.keyboard);
        await answerCallbackQuery(env, cq.id);
        return new Response("ok");
      }
      if (sub === "new" || sub === "newadmin") {
        const maxDev = Math.min(50, Math.max(1, parseInt(parts[2] || "1", 10) || 1));
        const m = buildCreateKeyMenu(sub === "newadmin", maxDev);
        await editTelegramMessage(env, chatId, msgId, m.text, m.keyboard);
        await answerCallbackQuery(env, cq.id);
        return new Response("ok");
      }
      if (sub === "batch") {
        const cnt = Math.min(25, Math.max(1, parseInt(parts[2] || "5", 10) || 5));
        const maxDev = Math.min(50, Math.max(1, parseInt(parts[3] || "1", 10) || 1));
        const b = buildBatchMenu(cnt, maxDev);
        await editTelegramMessage(env, chatId, msgId, b.text, b.keyboard);
        await answerCallbackQuery(env, cq.id);
        return new Response("ok");
      }
      if (sub === "config") {
        const c = await buildConfigMenu(env);
        await editTelegramMessage(env, chatId, msgId, c.text, c.keyboard);
        await answerCallbackQuery(env, cq.id);
        return new Response("ok");
      }
      if (sub === "errors") {
        const txt = await buildErrorsText(env);
        await editTelegramMessage(env, chatId, msgId, txt, {
          inline_keyboard: [
            [{ text: "🔄 Refresh", callback_data: "menu:errors" }, { text: "🗑 Clear Errors", callback_data: "menu:clearerrors" }],
            [{ text: "🏠 Menu", callback_data: "menu:home" }],
          ],
        });
        await answerCallbackQuery(env, cq.id);
        return new Response("ok");
      }
      if (sub === "clearerrors") {
        await env.LICENSES.put("errors:recent", "[]");
        const txt = await buildErrorsText(env);
        await editTelegramMessage(env, chatId, msgId, txt, {
          inline_keyboard: [[{ text: "🔄 Refresh", callback_data: "menu:errors" }, { text: "🏠 Menu", callback_data: "menu:home" }]],
        });
        await answerCallbackQuery(env, cq.id, "Error log cleared");
        return new Response("ok");
      }
      if (sub === "alerts") {
        const cur = (await env.LICENSES.get("alerts:enabled")) === "1";
        await env.LICENSES.put("alerts:enabled", cur ? "0" : "1");
        const home = await buildHomeMenu(env);
        await editTelegramMessage(env, chatId, msgId, home.text, home.keyboard);
        await answerCallbackQuery(env, cq.id, `Alerts ${cur ? "OFF" : "ON"}`);
        return new Response("ok");
      }
      if (sub === "find") {
        await sendTelegram(env, chatId, "🔍 <b>Search Keys</b>\nReply to this message with a key, note, or phone model (e.g. <code>iPhone 15</code>):", {
          force_reply: true,
          input_field_placeholder: "iPhone 15, Friend, TT-...",
        });
        await answerCallbackQuery(env, cq.id);
        return new Response("ok");
      }
      if (sub === "directig") {
        await sendTelegram(env, chatId, "📤 <b>Direct IG Drop</b>\nReply to this message with an XVideos or direct MP4 URL:", {
          force_reply: true,
          input_field_placeholder: "https://...",
        });
        await answerCallbackQuery(env, cq.id);
        return new Response("ok");
      }
      if (sub === "builds") {
        await answerCallbackQuery(env, cq.id, "Uploading latest APK & IPA...");
        await sendLatestBuildsToTelegram(env, chatId);
        return new Response("ok");
      }
      if (sub === "myid") {
        await answerCallbackQuery(env, cq.id, `ID: ${senderId}`);
        await editTelegramMessage(
          env,
          chatId,
          msgId,
          `🆔 <b>Your Telegram Admin ID</b>\n<code>${senderId}</code>`,
          { inline_keyboard: [[{ text: "🏠 Back to Menu", callback_data: "menu:home" }]] }
        );
        return new Response("ok");
      }
      if (sub === "watchit") {
        await answerCallbackQuery(env, cq.id, "Syncing Watchit...");
        const res = await syncWatchitFolder(env, getPublicBaseUrl(env), true);
        if (!res.ok) {
          await sendTelegram(env, chatId, `Watchit sync error: ${escapeHtmlTg(res.error || "Unknown")}`);
        } else if (res.sent === 0) {
          await sendTelegram(env, chatId, `Seedr <code>/Watchit/</code> is ready (${res.total} video${res.total === 1 ? "" : "s"} tracked, no new uploads).`);
        }
        return new Response("ok");
      }
      if (sub === "help") {
        const helpText = [
          "<b>FapFeed Commands (All available as Buttons!)</b>",
          "<code>/menu</code> · <code>/users</code> · <code>/allkeys</code> · <code>/myid</code>",
          "<code>/info KEY</code> · <code>/find query</code> · <code>/builds</code>",
          "<code>/gen 30d [maxDev] [note]</code> · <code>/genadmin ...</code>",
          "<code>/genbatch 5 30d [maxDev] [note]</code>",
          "<code>/extend KEY 30d</code> · <code>/setdevices KEY 5</code>",
          "<code>/unbind KEY</code> · <code>/revoke KEY</code> · <code>/unrevoke KEY</code>",
          "<code>/note KEY text</code> · <code>/config</code> · <code>/errors</code> · <code>/alerts</code>",
          "<code>/announce text</code> · <code>/clearannounce</code> · <code>/maintenance text|off</code> · <code>/minversion 1.2|off</code>",
          "<code>/watchitlist</code> · <code>/watchit</code> · <code>/directig URL</code>",
        ].join("\n");
        await editTelegramMessage(env, chatId, msgId, helpText, {
          inline_keyboard: [
            [{ text: "📊 Fleet", callback_data: "stats:ref" }, { text: "🔑 All Keys", callback_data: "keys:all:1" }, { text: "➕ New Key", callback_data: "menu:new" }],
            [{ text: "📦 Batch", callback_data: "menu:batch" }, { text: "⚙️ Config", callback_data: "menu:config" }, { text: "📲 Builds", callback_data: "menu:builds" }],
            [{ text: "🏠 Back to Menu", callback_data: "menu:home" }],
          ],
        });
        await answerCallbackQuery(env, cq.id);
        return new Response("ok");
      }
    }

    if (parts[0] === "gen" && chatId && msgId) {
      const kind = parts[1];
      const dur = parts[2] || "30d";
      if (dur === "custom") {
        const maxDev = Math.min(50, Math.max(1, parseInt(parts[3] || "1", 10) || 1));
        const roleLabel = kind === "adm" ? "ADMIN" : "STANDARD";
        await sendTelegram(
          env,
          chatId,
          `⏱ <b>Custom ${roleLabel} Key (${maxDev} dev)</b>\nReply with duration + optional note (e.g. <code>90d VIP Friend</code> or <code>48h Trial</code>):`,
          { force_reply: true, input_field_placeholder: "90d VIP Friend" }
        );
        await answerCallbackQuery(env, cq.id);
        return new Response("ok");
      }
      const durSpec = parseDuration(dur);
      if (!durSpec) {
        await answerCallbackQuery(env, cq.id, "Invalid duration");
        return new Response("ok");
      }
      if (kind === "batch") {
        const count = Math.min(25, Math.max(1, parseInt(parts[3] || "5", 10) || 5));
        const maxDev = Math.min(50, Math.max(1, parseInt(parts[4] || "1", 10) || 1));
        const recs = Array.from({ length: count }, () => ({
          key: generateLicenseKey(),
          admin: false,
          lifetime: durSpec.lifetime,
          durationSeconds: durSpec.seconds,
          durationLabel: durSpec.label,
          maxDevices: maxDev,
          note: "",
          createdAt: nowSec(),
          activatedAt: null,
          expiresAt: null,
          deviceIds: [],
          revoked: false,
        }));
        await Promise.all(recs.map((r) => saveLicense(env, r)));
        const idxRaw = await env.LICENSES.get("index:recent");
        const idx = safeJsonParse(idxRaw, []);
        const keys = recs.map((r) => r.key);
        await env.LICENSES.put("index:recent", JSON.stringify([...keys, ...idx].slice(0, 60)));
        await editTelegramMessage(
          env,
          chatId,
          msgId,
          `<b>📦 Generated ${count} Keys (${durSpec.label} · ${maxDev} dev)</b>\n` + keys.map((k) => `<code>${k}</code>`).join("\n"),
          { inline_keyboard: [[{ text: "📦 More Batch", callback_data: "menu:batch" }, { text: "🔑 All Keys", callback_data: "keys:all:1" }], [{ text: "🏠 Menu", callback_data: "menu:home" }]] }
        );
        await answerCallbackQuery(env, cq.id, `Created ${count} keys`);
        return new Response("ok");
      }
      const isAdmin = kind === "adm";
      const maxDev = Math.min(50, Math.max(1, parseInt(parts[3] || "1", 10) || 1));
      const rec = await createAndSaveKey(env, { isAdmin, durSpec, maxDevices: maxDev, note: "" });
      await editTelegramMessage(env, chatId, msgId, formatKeyDetails(rec), keyActionKeyboard(rec));
      await answerCallbackQuery(env, cq.id, `Created ${rec.key}`);
      return new Response("ok");
    }

    if (parts[0] === "cfg" && chatId && msgId) {
      const action = parts[1];
      if (action === "alerts") {
        const cur = (await env.LICENSES.get("alerts:enabled")) === "1";
        await env.LICENSES.put("alerts:enabled", cur ? "0" : "1");
        const c = await buildConfigMenu(env);
        await editTelegramMessage(env, chatId, msgId, c.text, c.keyboard);
        await answerCallbackQuery(env, cq.id, `Alerts ${cur ? "OFF" : "ON"}`);
        return new Response("ok");
      }
      const cfg = await getRemoteConfig(env);
      if (action === "clearann") {
        cfg.announcement = null;
        cfg.announcementId = null;
        await saveRemoteConfig(env, cfg);
        const c = await buildConfigMenu(env);
        await editTelegramMessage(env, chatId, msgId, c.text, c.keyboard);
        await answerCallbackQuery(env, cq.id, "Banner cleared");
        return new Response("ok");
      }
      if (action === "maint_off") {
        cfg.maintenance = null;
        await saveRemoteConfig(env, cfg);
        const c = await buildConfigMenu(env);
        await editTelegramMessage(env, chatId, msgId, c.text, c.keyboard);
        await answerCallbackQuery(env, cq.id, "Maintenance OFF");
        return new Response("ok");
      }
      if (action === "minver_off") {
        cfg.minVersion = null;
        await saveRemoteConfig(env, cfg);
        const c = await buildConfigMenu(env);
        await editTelegramMessage(env, chatId, msgId, c.text, c.keyboard);
        await answerCallbackQuery(env, cq.id, "Min Version cleared");
        return new Response("ok");
      }
      if (action === "ann") {
        await sendTelegram(env, chatId, "📢 <b>Set In-App Banner</b>\nReply to this message with the announcement text:", { force_reply: true });
        await answerCallbackQuery(env, cq.id);
        return new Response("ok");
      }
      if (action === "maint") {
        await sendTelegram(env, chatId, "🛠 <b>Enable Maintenance Gate</b>\nReply to this message with the maintenance notice:", { force_reply: true });
        await answerCallbackQuery(env, cq.id);
        return new Response("ok");
      }
      if (action === "minver") {
        await sendTelegram(env, chatId, "📱 <b>Set Minimum App Version</b>\nReply to this message with the version (e.g. <code>1.3</code>):", { force_reply: true });
        await answerCallbackQuery(env, cq.id);
        return new Response("ok");
      }
    }

    if (parts[0] === "stats" && chatId && msgId) {
      const text = await buildUsersStatsMessage(env);
      await editTelegramMessage(env, chatId, msgId, text, {
        inline_keyboard: [[{ text: "🔄 Refresh", callback_data: "stats:ref" }, { text: "🔑 All Keys", callback_data: "keys:all:1" }, { text: "🏠 Menu", callback_data: "menu:home" }]],
      });
      await answerCallbackQuery(env, cq.id, "Refreshed");
      return new Response("ok");
    }

    if (parts[0] === "k" && parts.length >= 3 && chatId && msgId) {
      const action = parts[1];
      if (action === "unbd" && parts.length >= 4) {
        const targetPrefix = parts[2];
        const key = parts.slice(3).join(":");
        const rec = await getLicense(env, key);
        if (!rec) {
          await answerCallbackQuery(env, cq.id, "Key not found");
          return new Response("ok");
        }
        const ids = Array.isArray(rec.deviceIds) ? rec.deviceIds : [];
        let removedId = ids.find((id) => String(id).replace(/[^a-zA-Z0-9_-]/g, "").startsWith(targetPrefix));
        if (!removedId && /^\d+$/.test(targetPrefix)) {
          const idx = parseInt(targetPrefix, 10);
          if (idx >= 0 && idx < ids.length) removedId = ids[idx];
        }
        if (removedId) {
          const label = rec.devices?.[removedId]?.model || "Device";
          rec.deviceIds = ids.filter((id) => id !== removedId);
          if (rec.devices && rec.devices[removedId]) {
            delete rec.devices[removedId];
          }
          await saveLicense(env, rec);
          await editTelegramMessage(
            env,
            chatId,
            msgId,
            `${formatKeyDetails(rec)}\n\n<i>Cloud backup untouched. Pick another device to unbind or go Back:</i>`,
            unbindDevicesKeyboard(rec)
          );
          await answerCallbackQuery(env, cq.id, `Unbound ${label}`);
          return new Response("ok");
        }
        await editTelegramMessage(env, chatId, msgId, formatKeyDetails(rec), unbindDevicesKeyboard(rec));
        await answerCallbackQuery(env, cq.id, "Device already unbound");
        return new Response("ok");
      }

      const key = parts.slice(2).join(":");
      const rec = await getLicense(env, key);
      if (!rec) {
        await answerCallbackQuery(env, cq.id, "Key not found");
        return new Response("ok");
      }
      if (action === "note") {
        await sendTelegram(env, chatId, `📝 <b>Set Note for ${rec.key}</b>\nReply to this message with the note:`, { force_reply: true });
        await answerCallbackQuery(env, cq.id);
        return new Response("ok");
      }
      if (action === "extc") {
        await sendTelegram(env, chatId, `⏱ <b>Custom Extend for ${rec.key}</b>\nReply with duration to add (e.g. <code>90d</code>, <code>1y</code>, <code>lifetime</code>):`, { force_reply: true, input_field_placeholder: "90d" });
        await answerCallbackQuery(env, cq.id);
        return new Response("ok");
      }
      if (action === "unbmenu") {
        const count = (rec.deviceIds || []).length;
        const hint = count === 0
          ? "\n\n<i>No devices currently bound to this key.</i>"
          : "\n\n<i>Pick a specific device to unbind (cloud saves are kept safe):</i>";
        await editTelegramMessage(env, chatId, msgId, formatKeyDetails(rec) + hint, unbindDevicesKeyboard(rec));
        await answerCallbackQuery(env, cq.id);
        return new Response("ok");
      }
      let toast = "Updated";
      if (action === "open") {
        toast = "";
      } else if (action === "ext7" || action === "ext30") {
        if (rec.lifetime) {
          toast = "Already Lifetime";
        } else {
          const days = action === "ext7" ? 7 : 30;
          const sec = days * DAY_SEC;
          if (rec.activatedAt) {
            const base = Math.max(nowSec(), rec.expiresAt || nowSec());
            rec.expiresAt = base + sec;
          } else {
            rec.durationSeconds = (rec.durationSeconds || 0) + sec;
          }
          rec.durationLabel = `Extended (+${days}d)`;
          await saveLicense(env, rec);
          toast = `Extended +${days}d`;
        }
      } else if (action === "life") {
        rec.lifetime = true;
        rec.expiresAt = null;
        rec.durationLabel = "Lifetime";
        await saveLicense(env, rec);
        toast = "Set to Lifetime";
      } else if (action === "devm1" || action === "dev1" || action === "dev5") {
        const delta = action === "devm1" ? -1 : (action === "dev1" ? 1 : 5);
        rec.maxDevices = Math.min(50, Math.max(1, (rec.maxDevices || 1) + delta));
        await saveLicense(env, rec);
        toast = `Max devices: ${rec.maxDevices}`;
      } else if (action === "clrnote") {
        rec.note = "";
        await saveLicense(env, rec);
        toast = "Note cleared";
      } else if (action === "unb" || action === "unball") {
        rec.deviceIds = [];
        rec.devices = {};
        await saveLicense(env, rec);
        toast = "All devices unbound (cloud backup safe)";
      } else if (action === "rev") {
        rec.revoked = true;
        await saveLicense(env, rec);
        toast = "Key revoked";
      } else if (action === "unrev") {
        rec.revoked = false;
        await saveLicense(env, rec);
        toast = "Key unrevoked";
      } else if (action === "delask") {
        await editTelegramMessage(
          env,
          chatId,
          msgId,
          `⚠️ <b>Permanently Delete Key?</b>\n\n<code>${rec.key}</code>${rec.note ? ` (${escapeHtmlTg(rec.note)})` : ""}\n\nThis deletes the key and its cloud backup permanently.`,
          {
            inline_keyboard: [
              [{ text: "🗑 Confirm Permanent Delete", callback_data: `k:delconfirm:${rec.key}` }],
              [{ text: "← Cancel", callback_data: `k:open:${rec.key}` }],
            ],
          }
        );
        await answerCallbackQuery(env, cq.id, "Confirm deletion");
        return new Response("ok");
      } else if (action === "delconfirm") {
        await deleteLicense(env, rec.key);
        await editTelegramMessage(
          env,
          chatId,
          msgId,
          `🗑 <b>Permanently Deleted</b>\n<code>${rec.key}</code>`,
          {
            inline_keyboard: [
              [
                { text: "🔑 All Keys", callback_data: "keys:all:1" },
                { text: "🏠 Menu", callback_data: "menu:home" },
              ],
            ],
          }
        );
        await answerCallbackQuery(env, cq.id, "Key deleted");
        return new Response("ok");
      } else if (action === "ref") {
        toast = "Refreshed";
      }
      await editTelegramMessage(env, chatId, msgId, formatKeyDetails(rec), keyActionKeyboard(rec));
      await answerCallbackQuery(env, cq.id, toast);
      return new Response("ok");
    }

    if (parts[0] === "igdrop" && chatId) {
      await answerCallbackQuery(env, cq.id, "Creating IG drop...");
      const saved = await env.LICENSES.get(`admin:last_mp4:${senderId}`);
      const mp4Info = safeJsonParse(saved, null);
      if (!mp4Info?.mp4Url) {
        await sendTelegram(env, chatId, "No recent MP4 found. Send an XVideos link first.");
        return new Response("ok");
      }
      const dropId = randomId(10);
      await env.LICENSES.put(`igdrop:${dropId}`, JSON.stringify({ mp4Url: mp4Info.mp4Url, title: mp4Info.title || "Video", createdAt: nowSec() }), { expirationTtl: DAY_SEC });
      const openUrl = `${getPublicBaseUrl(env)}/ig/${dropId}`;
      await sendTelegram(env, chatId, `<b>Send MP4 to Instagram DM / Group</b>\n<code>${escapeHtmlTg(mp4Info.title || "Video")}</code>\n\n${openUrl}`, {
        inline_keyboard: [[{ text: "📤 Open in FapFeed", url: openUrl }], [{ text: "🏠 Menu", callback_data: "menu:home" }]],
      });
      return new Response("ok");
    }

    await answerCallbackQuery(env, cq.id);
    return new Response("ok");
    } catch (err) {
      const msgStr = String(err?.message || err || "");
      const isKvLimit = msgStr.includes("10048") || msgStr.includes("limit") || msgStr.includes("429");
      await answerCallbackQuery(env, cq.id, isKvLimit ? "KV daily write limit hit (resets 6 PM CST)" : "Error — try again");
      if (isKvLimit && chatId) {
        await sendTelegram(
          env,
          chatId,
          "⚠️ <b>Cloudflare KV Daily Write Limit Reached</b>\nFree tier allows 1,000 KV writes/day and resets automatically at <b>00:00 UTC (6:00 PM CST)</b>. Existing keys keep working normally."
        );
      }
      return new Response("ok");
    }
  }

  const msg = update?.message;
  if (!msg || !msg.text) return new Response("ok");
  const chatId = msg.chat.id;
  const senderId = String(msg.from?.id || chatId);
  const text = msg.text.trim();
  const parts = text.split(/\s+/);
  const cmd = parts[0].split("@")[0].toLowerCase();

  if (cmd === "/myid") {
    const adminConfigured = Boolean(env.ADMIN_USER_ID);
    const isAdmin = adminConfigured && String(env.ADMIN_USER_ID) === senderId;
    await sendTelegram(
      env,
      chatId,
      `🆔 Your Telegram User ID is: <code>${senderId}</code>\n` +
        (isAdmin ? "Role: <b>ADMIN</b>" : adminConfigured ? "Unauthorized." : "Set via: <code>wrangler secret put ADMIN_USER_ID</code>"),
      isAdmin ? { inline_keyboard: [[{ text: "🏠 Open Button Panel", callback_data: "menu:home" }]] } : null
    );
    return new Response("ok");
  }

  if (cmd === "/start") {
    const adminConfigured = Boolean(env.ADMIN_USER_ID);
    const isAdmin = adminConfigured && String(env.ADMIN_USER_ID) === senderId;
    if (!adminConfigured || !isAdmin) {
      await sendTelegram(
        env,
        chatId,
        `Your Telegram User ID is: <code>${senderId}</code>\n` +
          (adminConfigured
            ? "Unauthorized: this bot only responds to its configured admin."
            : "Set this ID via: <code>wrangler secret put ADMIN_USER_ID</code>")
      );
      return new Response("ok");
    }
  }

  if (!env.ADMIN_USER_ID || String(env.ADMIN_USER_ID) !== senderId) {
    return new Response("ok");
  }

  // Handle Force-Reply prompts from inline buttons (no slash commands needed!)
  const replyPrompt = msg.reply_to_message?.text || "";
  if (replyPrompt) {
    if (replyPrompt.includes("Search Keys")) {
      const res = await searchKeysResult(env, text);
      await sendTelegram(env, chatId, res.text, res.keyboard);
      return new Response("ok");
    }
    if (replyPrompt.includes("Set In-App Banner")) {
      const cfg = await getRemoteConfig(env);
      cfg.announcement = text;
      cfg.announcementId = `ann_${nowSec()}`;
      await saveRemoteConfig(env, cfg);
      const c = await buildConfigMenu(env);
      await sendTelegram(env, chatId, c.text, c.keyboard);
      return new Response("ok");
    }
    if (replyPrompt.includes("Enable Maintenance Gate")) {
      const cfg = await getRemoteConfig(env);
      cfg.maintenance = text;
      await saveRemoteConfig(env, cfg);
      const c = await buildConfigMenu(env);
      await sendTelegram(env, chatId, c.text, c.keyboard);
      return new Response("ok");
    }
    if (replyPrompt.includes("Set Minimum App Version")) {
      if (!/^\d+(\.\d+){0,2}$/.test(text)) {
        await sendTelegram(env, chatId, "Invalid version format. Use numbers like <code>1.3</code> or <code>1.3.1</code>.");
        return new Response("ok");
      }
      const cfg = await getRemoteConfig(env);
      cfg.minVersion = text;
      await saveRemoteConfig(env, cfg);
      const c = await buildConfigMenu(env);
      await sendTelegram(env, chatId, c.text, c.keyboard);
      return new Response("ok");
    }
    if (replyPrompt.includes("Direct IG Drop")) {
      let mp4Info = null;
      if (text.toLowerCase().includes("xvideos.com")) {
        mp4Info = await extractXVideosMP4(text);
      } else if (/^https?:\/\//i.test(text)) {
        mp4Info = { mp4Url: text, title: "Direct Video", pageUrl: text };
      }
      if (!mp4Info?.mp4Url) {
        await sendTelegram(env, chatId, "Could not extract an MP4 from that link.");
        return new Response("ok");
      }
      const dropId = randomId(10);
      await env.LICENSES.put(`igdrop:${dropId}`, JSON.stringify({ mp4Url: mp4Info.mp4Url, title: mp4Info.title || "Video", createdAt: nowSec() }), { expirationTtl: DAY_SEC });
      const openUrl = `${getPublicBaseUrl(env)}/ig/${dropId}`;
      await sendTelegram(env, chatId, `<b>Send MP4 to Instagram DM / Group</b>\n<code>${escapeHtmlTg(mp4Info.title || "Video")}</code>\n\n${openUrl}`, {
        inline_keyboard: [[{ text: "📤 Open in FapFeed", url: openUrl }], [{ text: "🏠 Menu", callback_data: "menu:home" }]],
      });
      return new Response("ok");
    }
    const customGenMatch = replyPrompt.match(/Custom (ADMIN|STANDARD) Key \((\d+) dev\)/i);
    if (customGenMatch) {
      const isAdm = customGenMatch[1].toUpperCase() === "ADMIN";
      const maxDev = Math.min(50, Math.max(1, parseInt(customGenMatch[2], 10) || 1));
      const p = text.split(/\s+/);
      const durSpec = parseDuration(p[0]);
      if (!durSpec) {
        await sendTelegram(env, chatId, "Invalid duration. Examples: <code>90d VIP</code>, <code>48h Trial</code>, <code>lifetime</code>");
        return new Response("ok");
      }
      const note = p.slice(1).join(" ");
      const rec = await createAndSaveKey(env, { isAdmin: isAdm, durSpec, maxDevices: maxDev, note });
      await sendTelegram(env, chatId, formatKeyDetails(rec), keyActionKeyboard(rec));
      return new Response("ok");
    }
    const customExtMatch = replyPrompt.match(/Custom Extend for (TT-[A-Z0-9-]+)/i);
    if (customExtMatch) {
      const rec = await getLicense(env, customExtMatch[1]);
      const durSpec = parseDuration(text.split(/\s+/)[0]);
      if (!rec || !durSpec) {
        await sendTelegram(env, chatId, "Invalid duration or key not found.");
        return new Response("ok");
      }
      if (durSpec.lifetime) {
        rec.lifetime = true;
        rec.expiresAt = null;
        rec.durationLabel = "Lifetime";
      } else if (!rec.lifetime) {
        if (rec.activatedAt) {
          rec.expiresAt = Math.max(nowSec(), rec.expiresAt || nowSec()) + durSpec.seconds;
        } else {
          rec.durationSeconds = (rec.durationSeconds || 0) + durSpec.seconds;
        }
        rec.durationLabel = `Extended (+${durSpec.label})`;
      }
      await saveLicense(env, rec);
      await sendTelegram(env, chatId, formatKeyDetails(rec), keyActionKeyboard(rec));
      return new Response("ok");
    }
    const noteMatch = replyPrompt.match(/Set Note for (TT-[A-Z0-9-]+)/i);
    if (noteMatch) {
      const rec = await getLicense(env, noteMatch[1]);
      if (rec) {
        rec.note = text;
        await saveLicense(env, rec);
        await sendTelegram(env, chatId, formatKeyDetails(rec), keyActionKeyboard(rec));
      } else {
        await sendTelegram(env, chatId, "Key not found.");
      }
      return new Response("ok");
    }
  }

  if (cmd === "/builds") {
    await sendLatestBuildsToTelegram(env, chatId);
    return new Response("ok");
  }

  if (cmd === "/start" || cmd === "/menu") {
    const home = await buildHomeMenu(env);
    await sendTelegram(env, chatId, home.text, home.keyboard);
    return new Response("ok");
  }

  if (cmd === "/help") {
    await sendTelegram(
      env,
      chatId,
      [
        "<b>FapFeed Slash Commands</b>",
        "<code>/menu</code> — Open button panel",
        "<code>/users</code> — Fleet &amp; iPhone/iOS breakdown",
        "<code>/allkeys</code> — Browse all keys",
        "<code>/info KEY</code> · <code>/find query</code>",
        "<code>/gen 30d [maxDevices] [note]</code> · <code>/genadmin ...</code>",
        "<code>/genbatch 5 30d [maxDevices] [note]</code>",
        "<code>/extend KEY 30d</code> · <code>/unbind KEY</code> · <code>/revoke KEY</code> · <code>/unrevoke KEY</code>",
        "<code>/note KEY text</code> · <code>/announce text</code> · <code>/maintenance text|off</code> · <code>/minversion 1.2|off</code>",
      ].join("\n"),
      { inline_keyboard: [[{ text: "🏠 Open Button Panel", callback_data: "menu:home" }]] }
    );
    return new Response("ok");
  }

  if (cmd === "/users" || cmd === "/stats") {
    const statsText = await buildUsersStatsMessage(env);
    await sendTelegram(env, chatId, statsText, {
      inline_keyboard: [[{ text: "🔄 Refresh", callback_data: "stats:ref" }, { text: "🔑 All Keys", callback_data: "keys:all:1" }, { text: "🏠 Menu", callback_data: "menu:home" }]],
    });
    return new Response("ok");
  }

  if (cmd === "/allkeys") {
    const arg = (parts[1] || "all").toLowerCase();
    const validFilters = new Set(["all", "active", "unused", "expired", "revoked", "admin"]);
    const filter = validFilters.has(arg) ? arg : "all";
    const page = validFilters.has(arg) ? (parseInt(parts[2] || "1", 10) || 1) : (parseInt(arg, 10) || 1);
    const res = await buildAllKeysPage(env, filter, page);
    await sendTelegram(env, chatId, res.text, res.keyboard);
    return new Response("ok");
  }

  if (cmd === "/gen" || cmd === "/genadmin") {
    const isAdminKey = cmd === "/genadmin";
    const durSpec = parseDuration(parts[1] || "30d");
    if (!durSpec) {
      await sendTelegram(
        env,
        chatId,
        `Invalid duration. Examples: <code>${cmd} 24h</code>, <code>${cmd} 7d</code>, <code>${cmd} 30d 2 Friend</code>, <code>${cmd} lifetime</code>`
      );
      return new Response("ok");
    }
    let maxDevices = 1;
    let noteStart = 2;
    if (parts[2] && /^\d+$/.test(parts[2])) {
      maxDevices = Math.min(10, Math.max(1, parseInt(parts[2], 10)));
      noteStart = 3;
    }
    const note = parts.slice(noteStart).join(" ");
    try {
      const rec = await createAndSaveKey(env, { isAdmin: isAdminKey, durSpec, maxDevices, note });
      await sendTelegram(env, chatId, formatKeyDetails(rec), keyActionKeyboard(rec));
    } catch (err) {
      const msgStr = String(err?.message || err || "");
      const isKvLimit = msgStr.includes("10048") || msgStr.includes("limit") || msgStr.includes("429");
      await sendTelegram(
        env,
        chatId,
        isKvLimit
          ? "⚠️ <b>Cloudflare KV Daily Write Limit Reached</b>\nFree tier allows 1,000 KV writes/day and resets at <b>00:00 UTC (6:00 PM CST)</b>."
          : `Failed to generate key: ${escapeHtmlTg(msgStr.slice(0, 120))}`
      );
    }
    return new Response("ok");
  }

  if (cmd === "/info" || cmd === "/key") {
    const rec = await getLicense(env, parts[1]);
    if (!rec) {
      await sendTelegram(env, chatId, "Key not found.");
      return new Response("ok");
    }
    await sendTelegram(env, chatId, formatKeyDetails(rec), keyActionKeyboard(rec));
    return new Response("ok");
  }

  if (cmd === "/list") {
    const idxRaw = await env.LICENSES.get("index:recent");
    const idx = idxRaw ? JSON.parse(idxRaw) : [];
    if (idx.length === 0) {
      await sendTelegram(env, chatId, "No keys created yet. Send <code>/gen 30d</code>");
      return new Response("ok");
    }
    const lines = [];
    for (const k of idx.slice(0, 20)) {
      const rec = await getLicense(env, k);
      if (rec) {
        lines.push(`<code>${escapeHtmlTg(rec.key)}</code> — ${formatRemaining(rec)}${rec.note ? ` (${escapeHtmlTg(rec.note)})` : ""}`);
      }
    }
    await sendTelegram(env, chatId, `<b>Recent Keys</b>\n${lines.join("\n")}`);
    return new Response("ok");
  }

  if (cmd === "/extend") {
    const rec = await getLicense(env, parts[1]);
    const durSpec = parseDuration(parts[2]);
    if (!rec || !durSpec) {
      await sendTelegram(env, chatId, "Usage: <code>/extend TT-XXXX-XXXX-XXXX 30d</code>");
      return new Response("ok");
    }
    if (durSpec.lifetime) {
      rec.lifetime = true;
      rec.expiresAt = null;
      rec.durationLabel = "Lifetime";
    } else if (rec.lifetime) {
      await sendTelegram(env, chatId, `<code>${escapeHtmlTg(rec.key)}</code> is already a <b>Lifetime</b> key (no change).`);
      return new Response("ok");
    } else if (rec.activatedAt) {
      const base = Math.max(nowSec(), rec.expiresAt || nowSec());
      rec.lifetime = false;
      rec.expiresAt = base + durSpec.seconds;
      rec.durationLabel = `${rec.durationLabel} + ${durSpec.label}`;
    } else {
      rec.lifetime = false;
      rec.durationSeconds = (rec.durationSeconds || 0) + durSpec.seconds;
      rec.durationLabel = `${rec.durationLabel} + ${durSpec.label}`;
    }
    await saveLicense(env, rec);
    await sendTelegram(env, chatId, `Extended <code>${rec.key}</code> -> <b>${formatRemaining(rec)}</b>`);
    return new Response("ok");
  }

  if (cmd === "/unbind") {
    const rec = await getLicense(env, parts[1]);
    if (!rec) {
      await sendTelegram(env, chatId, "Key not found.");
      return new Response("ok");
    }
    await sendTelegram(
      env,
      chatId,
      `${formatKeyDetails(rec)}\n\n<i>Pick a specific device to unbind (cloud saves are kept safe):</i>`,
      unbindDevicesKeyboard(rec)
    );
    return new Response("ok");
  }

  if (cmd === "/setdevices") {
    const rec = await getLicense(env, parts[1]);
    const cap = parseInt(parts[2], 10);
    if (!rec || !Number.isFinite(cap) || cap < 1) {
      await sendTelegram(env, chatId, "Usage: <code>/setdevices TT-XXXX-XXXX-XXXX 5</code>");
      return new Response("ok");
    }
    rec.maxDevices = Math.min(50, Math.max(1, cap));
    await saveLicense(env, rec);
    await sendTelegram(env, chatId, formatKeyDetails(rec), keyActionKeyboard(rec));
    return new Response("ok");
  }

  if (cmd === "/del" || cmd === "/delete") {
    const rec = await getLicense(env, parts[1]);
    if (!rec) {
      await sendTelegram(env, chatId, "Key not found.");
      return new Response("ok");
    }
    await deleteLicense(env, rec.key);
    await sendTelegram(env, chatId, `🗑 Permanently deleted <code>${rec.key}</code>.`);
    return new Response("ok");
  }

  if (cmd === "/watchit") {
    const targetUrl = String(parts[1] || "").trim();
    if (!targetUrl.startsWith("http://") && !targetUrl.startsWith("https://")) {
      await sendTelegram(env, chatId, "Usage: <code>/watchit https://...</code>");
      return new Response("ok");
    }
    if (!env.VPS_ORIGIN || !env.VPS_SHARED_SECRET) {
      await sendTelegram(env, chatId, "VPS is not configured.");
      return new Response("ok");
    }
    try {
      const seedr = await getEffectiveSeedrCreds(env);
      const r = await vpsFetch(env, "/vps/watchit/create", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          url: targetUrl,
          title: parts.slice(2).join(" ").trim() || undefined,
          ttlDays: 7,
          quality: "best",
          seedrUser: seedr.user || undefined,
          seedrPass: seedr.pass || undefined,
        }),
      });
      const data = await r.json().catch(() => ({}));
      if (data.ok && data.jobId) {
        await sendTelegram(env, chatId, `🎬 Encrypted Watchit ingest started!\nJob: <code>${data.jobId}</code>\nCheck progress in /admin → Watchit Studio.`);
      } else {
        await sendTelegram(env, chatId, `❌ Watchit failed: ${data.error || r.status}`);
      }
    } catch (e) {
      await sendTelegram(env, chatId, `❌ Watchit error: ${String(e?.message || e).slice(0, 120)}`);
    }
    return new Response("ok");
  }

  if (cmd === "/revoke") {
    const rec = await getLicense(env, parts[1]);
    if (!rec) {
      await sendTelegram(env, chatId, "Key not found.");
      return new Response("ok");
    }
    rec.revoked = true;
    await saveLicense(env, rec);
    await sendTelegram(env, chatId, `Revoked <code>${rec.key}</code>.`, keyActionKeyboard(rec));
    return new Response("ok");
  }

  if (cmd === "/unrevoke") {
    const rec = await getLicense(env, parts[1]);
    if (!rec) {
      await sendTelegram(env, chatId, "Key not found.");
      return new Response("ok");
    }
    rec.revoked = false;
    await saveLicense(env, rec);
    await sendTelegram(env, chatId, `Restored <code>${rec.key}</code> -> <b>${formatRemaining(rec)}</b>`, keyActionKeyboard(rec));
    return new Response("ok");
  }

  if (cmd === "/genbatch") {
    const count = Math.min(25, Math.max(1, parseInt(parts[1] || "5", 10) || 5));
    const durSpec = parseDuration(parts[2] || "30d");
    if (!durSpec) {
      await sendTelegram(env, chatId, "Usage: <code>/genbatch 5 30d [maxDevices] [note]</code>");
      return new Response("ok");
    }
    let maxDevices = 1;
    let noteStart = 3;
    if (parts[3] && /^\d+$/.test(parts[3])) {
      maxDevices = Math.min(10, Math.max(1, parseInt(parts[3], 10)));
      noteStart = 4;
    }
    const note = parts.slice(noteStart).join(" ");
    const generated = [];
    for (let i = 0; i < count; i++) {
      const key = generateLicenseKey();
      const rec = {
        key,
        admin: false,
        lifetime: durSpec.lifetime,
        durationSeconds: durSpec.seconds,
        durationLabel: durSpec.label,
        maxDevices,
        note,
        createdAt: nowSec(),
        activatedAt: null,
        expiresAt: null,
        deviceIds: [],
        revoked: false,
      };
      await saveLicense(env, rec);
      generated.push(key);
    }
    const idxRaw = await env.LICENSES.get("index:recent");
    const idx = idxRaw ? JSON.parse(idxRaw) : [];
    await env.LICENSES.put("index:recent", JSON.stringify([...generated, ...idx].slice(0, 60)));
    await sendTelegram(
      env,
      chatId,
      `<b>Generated ${generated.length} Keys (${durSpec.label})</b>\n` +
        generated.map((k) => `<code>${k}</code>`).join("\n")
    );
    return new Response("ok");
  }

  if (cmd === "/note") {
    const rec = await getLicense(env, parts[1]);
    if (!rec) {
      await sendTelegram(env, chatId, "Usage: <code>/note TT-XXXX-XXXX-XXXX new note</code>");
      return new Response("ok");
    }
    rec.note = parts.slice(2).join(" ");
    await saveLicense(env, rec);
    await sendTelegram(env, chatId, formatKeyDetails(rec), keyActionKeyboard(rec));
    return new Response("ok");
  }

  if (cmd === "/find") {
    const q = parts.slice(1).join(" ").trim().toLowerCase();
    if (!q) {
      await sendTelegram(env, chatId, "Usage: <code>/find iPhone 15</code> or <code>/find note</code>");
      return new Response("ok");
    }
    const all = await listAllLicenses(env);
    const hits = all.filter((rec) => {
      if ((rec.key || "").toLowerCase().includes(q)) return true;
      if ((rec.note || "").toLowerCase().includes(q)) return true;
      if (rec.devices) {
        for (const info of Object.values(rec.devices)) {
          const hay = `${info.model || ""} ${info.modelId || ""} ios ${info.ios || ""}`.toLowerCase();
          if (hay.includes(q)) return true;
        }
      }
      return false;
    });
    const lines = hits.slice(0, 20).map((rec) => {
      const devs = rec.devices ? Object.values(rec.devices) : [];
      const devTag = devs.length ? ` · ${escapeHtmlTg(devs[0].model || "")} (${escapeHtmlTg(devs[0].ios || "?")})` : "";
      return `<code>${rec.key}</code> — ${formatRemaining(rec)}${devTag}${rec.note ? ` (${escapeHtmlTg(rec.note)})` : ""}`;
    });
    await sendTelegram(
      env,
      chatId,
      `<b>Search "${escapeHtmlTg(q)}" (${hits.length} match${hits.length === 1 ? "" : "es"})</b>\n` +
        (lines.length ? lines.join("\n") : "No matches.")
    );
    return new Response("ok");
  }

  if (cmd === "/announce") {
    const message = parts.slice(1).join(" ").trim();
    if (!message) {
      await sendTelegram(env, chatId, "Usage: <code>/announce New update available!</code>");
      return new Response("ok");
    }
    const cfg = await getRemoteConfig(env);
    cfg.announcement = message;
    cfg.announcementId = `ann_${nowSec()}`;
    await saveRemoteConfig(env, cfg);
    await sendTelegram(env, chatId, `In-app announcement set:\n<i>${escapeHtmlTg(message)}</i>`);
    return new Response("ok");
  }

  if (cmd === "/clearannounce") {
    const cfg = await getRemoteConfig(env);
    cfg.announcement = null;
    cfg.announcementId = null;
    await saveRemoteConfig(env, cfg);
    await sendTelegram(env, chatId, "In-app announcement cleared.");
    return new Response("ok");
  }

  if (cmd === "/maintenance") {
    const val = parts.slice(1).join(" ").trim();
    const cfg = await getRemoteConfig(env);
    if (!val || val.toLowerCase() === "off") {
      cfg.maintenance = null;
      await saveRemoteConfig(env, cfg);
      await sendTelegram(env, chatId, "Maintenance mode turned <b>OFF</b>.");
    } else {
      cfg.maintenance = val;
      await saveRemoteConfig(env, cfg);
      await sendTelegram(env, chatId, `Maintenance mode <b>ON</b>:\n<i>${escapeHtmlTg(val)}</i>`);
    }
    return new Response("ok");
  }

  if (cmd === "/minversion") {
    const val = (parts[1] || "").trim();
    const cfg = await getRemoteConfig(env);
    if (!val || val.toLowerCase() === "off") {
      cfg.minVersion = null;
      await saveRemoteConfig(env, cfg);
      await sendTelegram(env, chatId, "Minimum app version gate turned <b>OFF</b>.");
    } else {
      cfg.minVersion = val;
      await saveRemoteConfig(env, cfg);
      await sendTelegram(env, chatId, `Minimum app version set to <b>v${escapeHtmlTg(val)}</b>.`);
    }
    return new Response("ok");
  }

  if (cmd === "/alerts") {
    const mode = (parts[1] || "").toLowerCase();
    if (mode === "on" || mode === "off") {
      await env.LICENSES.put("alerts:enabled", mode === "on" ? "1" : "0");
      await sendTelegram(env, chatId, `Activation &amp; error alerts: <b>${mode.toUpperCase()}</b>`);
    } else {
      const cur = (await env.LICENSES.get("alerts:enabled")) === "1" ? "ON" : "OFF";
      await sendTelegram(env, chatId, `Alerts are currently <b>${cur}</b>. Use <code>/alerts on</code> or <code>/alerts off</code>.`);
    }
    return new Response("ok");
  }

  if (cmd === "/errors") {
    const raw = await env.LICENSES.get("errors:recent");
    const list = raw ? JSON.parse(raw) : [];
    if (!list.length) {
      await sendTelegram(env, chatId, "No recent anonymous error reports.");
      return new Response("ok");
    }
    const lines = list.slice(0, 15).map((e) => {
      const ago = Math.max(0, Math.floor((nowSec() - (e.at || 0)) / 60));
      return `• <b>${escapeHtmlTg(e.source)}</b> — ${escapeHtmlTg(e.model || "iPhone")} (iOS ${escapeHtmlTg(e.ios || "?")}, v${escapeHtmlTg(e.app || "1.0")}) · ${ago}m ago\n  <i>${escapeHtmlTg(e.detail || "")}</i>`;
    });
    await sendTelegram(env, chatId, `<b>Recent Anonymous Error Reports</b>\n${lines.join("\n")}`);
    return new Response("ok");
  }

  if (cmd === "/config") {
    const cfg = await getRemoteConfig(env);
    const alerts = (await env.LICENSES.get("alerts:enabled")) === "1" ? "ON" : "OFF";
    await sendTelegram(
      env,
      chatId,
      [
        `<b>Remote App Config</b>`,
        `Announcement: ${cfg.announcement ? escapeHtmlTg(cfg.announcement) : "<i>None</i>"}`,
        `Maintenance: ${cfg.maintenance ? escapeHtmlTg(cfg.maintenance) : "<i>OFF</i>"}`,
        `Min Version: ${cfg.minVersion ? `<b>v${escapeHtmlTg(cfg.minVersion)}</b>` : "<i>OFF</i>"}`,
        `Telegram Alerts: <b>${alerts}</b>`,
      ].join("\n")
    );
    return new Response("ok");
  }

  if (cmd === "/watchit") {
    const res = await syncWatchitFolder(env, getPublicBaseUrl(env), true);
    if (!res.ok) {
      await sendTelegram(env, chatId, `Watchit sync error: ${escapeHtmlTg(res.error)}`);
    } else if (res.sent === 0) {
      await sendTelegram(
        env,
        chatId,
        `Seedr <code>/Watchit/</code> is ready (${res.total} video${res.total === 1 ? "" : "s"} tracked, no new uploads).`
      );
    }
    return new Response("ok");
  }

  if (cmd === "/watchitlist") {
    const res = await buildWatchitListPage(env, 1);
    await sendTelegram(env, chatId, res.text, res.keyboard);
    return new Response("ok");
  }

  if (cmd === "/directig") {
    let mp4Info = null;
    if (parts[1] && /^https?:\/\//i.test(parts[1])) {
      if (parts[1].toLowerCase().includes("xvideos.com")) {
        mp4Info = await extractXVideosMP4(parts[1]);
      } else {
        mp4Info = { mp4Url: parts[1], title: "Direct Video", pageUrl: parts[1] };
      }
    } else {
      const saved = await env.LICENSES.get(`admin:last_mp4:${senderId}`);
      if (saved) mp4Info = JSON.parse(saved);
    }

    if (!mp4Info || !mp4Info.mp4Url) {
      await sendTelegram(
        env,
        chatId,
        "No recent MP4 found. Send an XVideos link first, or run <code>/directig https://...</code>"
      );
      return new Response("ok");
    }

    const dropId = randomId(10);
    await env.LICENSES.put(
      `igdrop:${dropId}`,
      JSON.stringify({ mp4Url: mp4Info.mp4Url, title: mp4Info.title || "Video", createdAt: nowSec() }),
      { expirationTtl: DAY_SEC }
    );
    const openUrl = `${getPublicBaseUrl(env)}/ig/${dropId}`;
    await sendTelegram(
      env,
      chatId,
      `<b>Send MP4 to Instagram DM / Group</b>\n<code>${escapeHtmlTg(mp4Info.title || "Video")}</code>\n\nTap below to list your IG DMs &amp; Group Chats in FapFeed:\n${openUrl}`
    );
    return new Response("ok");
  }

  // Auto-extract MP4 when Admin pastes an XVideos URL
  const xvMatch = text.match(/https?:\/\/(?:www\.)?xvideos\.com\/[^\s]+/i);
  if (xvMatch) {
    const info = await extractXVideosMP4(xvMatch[0]);
    if (!info || !info.mp4Url) {
      await sendTelegram(env, chatId, "Could not extract an MP4 from that XVideos link.");
      return new Response("ok");
    }
    const xvId = randomId(10);
    await env.LICENSES.put(`xv:${xvId}`, JSON.stringify(info), { expirationTtl: DAY_SEC });
    await env.LICENSES.put(`admin:last_mp4:${senderId}`, JSON.stringify(info), { expirationTtl: DAY_SEC });
    const proxyMp4 = `${getPublicBaseUrl(env)}/xv/${xvId}/video.mp4`;
    await sendTelegram(
      env,
      chatId,
      `<b>XVideos MP4 Ready</b>\n<code>${escapeHtmlTg(info.title)}</code>\n\nMP4 Link:\n${proxyMp4}`,
      { inline_keyboard: [[{ text: "📤 Send to Instagram DM / Group", callback_data: "igdrop:last" }], [{ text: "🏠 Menu", callback_data: "menu:home" }]] }
    );
    return new Response("ok");
  }

  return new Response("ok");
}

const SEEDR_DAV_BASE = "https://dav.seedr.cc";
const SEEDR_DAV_DIR = "tt_drops";

async function getSeedrCredentials(env) {
  try {
    const raw = await env.LICENSES.get("config:seedr");
    if (raw) {
      const cfg = safeJsonParse(raw, null);
      if (cfg && cfg.email && cfg.password) {
        return { email: String(cfg.email).trim(), password: String(cfg.password), source: "custom", updatedAt: cfg.updatedAt || null };
      }
    }
  } catch {}
  if (env.SEEDR_EMAIL && env.SEEDR_PASSWORD) {
    return { email: String(env.SEEDR_EMAIL).trim(), password: String(env.SEEDR_PASSWORD), source: "default", updatedAt: null };
  }
  return null;
}

async function getSeedrAuthHeader(env, overrideCreds = null) {
  const creds = overrideCreds || (await getSeedrCredentials(env));
  if (!creds || !creds.email || !creds.password) return null;
  return "Basic " + btoa(`${creds.email}:${creds.password}`);
}

async function fetchSeedrAccountInfo(env, overrideCreds = null) {
  const creds = overrideCreds || (await getSeedrCredentials(env));
  if (!creds) return { ok: false, linked: false, error: "No Seedr account configured." };
  const auth = await getSeedrAuthHeader(env, creds);
  // 1) Try Seedr REST API /api/folder (falls through to WebDAV PROPFIND if 401/unavailable)
  try {
    const r = await fetch("https://www.seedr.cc/api/folder", {
      headers: { Authorization: auth, Accept: "application/json", "User-Agent": "FapFeed-Worker/1.0" },
    });
    if (r.ok) {
      const data = await r.json().catch(() => null);
      if (data && (typeof data.space_max === "number" || typeof data.space_used === "number")) {
        const spaceMax = Number(data.space_max || 0);
        const spaceUsed = Number(data.space_used || 0);
        const folders = Array.isArray(data.folders) ? data.folders : [];
        const files = Array.isArray(data.files) ? data.files : [];
        return {
          ok: true,
          linked: true,
          email: creds.email,
          source: creds.source,
          updatedAt: creds.updatedAt || null,
          spaceUsed,
          spaceMax,
          spaceFree: Math.max(0, spaceMax - spaceUsed),
          folderCount: folders.length,
          fileCount: files.length,
          folders: folders.slice(0, 12).map((f) => ({ id: f.id, name: f.name, size: Number(f.size || 0) })),
        };
      }
    }
  } catch {}

  // 2) Fallback: WebDAV PROPFIND quota check on dav.seedr.cc
  try {
    const r = await fetch(`${SEEDR_DAV_BASE}/`, {
      method: "PROPFIND",
      headers: {
        Authorization: auth,
        Depth: "0",
        "Content-Type": "application/xml",
      },
      body: `<?xml version="1.0"?><d:propfind xmlns:d="DAV:"><d:prop><d:quota-used-bytes/><d:quota-available-bytes/></d:prop></d:propfind>`,
    });
    if (r.status === 401 || r.status === 403) {
      return { ok: false, linked: true, email: creds.email, source: creds.source, error: "Invalid Seedr email or password." };
    }
    if (r.status >= 200 && r.status < 300) {
      const xml = await r.text();
      const usedM = xml.match(/quota-used-bytes[^>]*>(\d+)</i);
      const availM = xml.match(/quota-available-bytes[^>]*>(\d+)</i);
      const spaceUsed = usedM ? Number(usedM[1]) : 0;
      const spaceFree = availM ? Number(availM[1]) : 0;
      return {
        ok: true,
        linked: true,
        email: creds.email,
        source: creds.source,
        updatedAt: creds.updatedAt || null,
        spaceUsed,
        spaceMax: spaceUsed + spaceFree,
        spaceFree,
        folderCount: 0,
        fileCount: 0,
        folders: [],
      };
    }
    return { ok: false, linked: true, email: creds.email, source: creds.source, error: `Seedr returned HTTP ${r.status}` };
  } catch (err) {
    return { ok: false, linked: true, email: creds.email, source: creds.source, error: String(err?.message || "Seedr unreachable") };
  }
}

async function seedrUploadEncryptedBlob(env, id, buf) {
  const auth = await getSeedrAuthHeader(env);
  if (!auth) return null;

  const dirUrl = `${SEEDR_DAV_BASE}/${SEEDR_DAV_DIR}/`;
  await fetch(dirUrl, { method: "MKCOL", headers: { Authorization: auth } }).catch(() => null);

  const relPath = `${SEEDR_DAV_DIR}/${id}.ttenc`;
  const fileUrl = `${SEEDR_DAV_BASE}/${relPath}`;
  const putResp = await fetch(fileUrl, {
    method: "PUT",
    headers: {
      Authorization: auth,
      "Content-Type": "application/octet-stream",
    },
    body: buf,
  });

  // SabreDAV on dav.seedr.cc can return 404 on PUT even when the object lands cleanly,
  // so verify object readability before accepting or falling back to KV.
  if (putResp.status >= 200 && putResp.status < 300) {
    return relPath;
  }
  const headResp = await fetch(fileUrl, { method: "HEAD", headers: { Authorization: auth } }).catch(() => null);
  if (headResp && headResp.status >= 200 && headResp.status < 300) {
    return relPath;
  }
  const probeResp = await fetch(fileUrl, {
    method: "GET",
    headers: { Authorization: auth, Range: "bytes=0-0" },
  }).catch(() => null);
  if (probeResp && (probeResp.status === 200 || probeResp.status === 206)) {
    return relPath;
  }
  return null;
}

async function seedrFetchEncryptedBlob(env, relPath) {
  const auth = await getSeedrAuthHeader(env);
  if (!auth || !relPath) return null;
  const resp = await fetch(`${SEEDR_DAV_BASE}/${relPath}`, {
    method: "GET",
    headers: { Authorization: auth },
  }).catch(() => null);
  if (!resp || resp.status < 200 || resp.status >= 300) return null;
  return resp;
}

function renderShareLandingHTML(shareId) {
  return `<!doctype html>
<html>
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width,initial-scale=1" />
<title>FapFeed Shared Collection</title>
<style>
  * { box-sizing: border-box; }
  body { margin:0; background:#09090d; color:#fff; font-family:-apple-system,BlinkMacSystemFont,Segoe UI,Roboto,sans-serif; min-height:100vh; padding:24px 16px 60px; }
  .wrap { max-width:960px; margin:0 auto; }
  .header { background:rgba(255,255,255,0.06); border:1px solid rgba(255,255,255,0.14); border-radius:22px; padding:20px 22px; margin-bottom:20px; display:flex; flex-wrap:wrap; align-items:center; justify-content:space-between; gap:14px; }
  h1 { font-size:20px; margin:0 0 4px; }
  .sub { font-size:13px; color:rgba(255,255,255,0.68); margin:0; }
  .actions { display:flex; flex-wrap:wrap; gap:10px; }
  a.btn, button.btn { display:inline-flex; align-items:center; justify-content:center; padding:11px 18px; border-radius:999px; border:none; background:#e93b78; color:#fff; font-weight:700; font-size:13.5px; text-decoration:none; cursor:pointer; }
  button.secondary { background:rgba(255,255,255,0.12); }
  #status { text-align:center; padding:36px 16px; color:rgba(255,255,255,0.72); font-size:14px; }
  .grid { display:grid; grid-template-columns:repeat(auto-fill,minmax(280px,1fr)); gap:16px; }
  .item { background:rgba(255,255,255,0.05); border:1px solid rgba(255,255,255,0.12); border-radius:18px; overflow:hidden; display:flex; flex-direction:column; }
  .media { width:100%; aspect-ratio:9/16; max-height:480px; background:#000; object-fit:contain; display:block; }
  .meta { padding:12px 14px; }
  .title { font-size:13.5px; font-weight:600; line-height:1.35; margin:0 0 6px; display:-webkit-box; -webkit-line-clamp:2; -webkit-box-orient:vertical; overflow:hidden; }
  .author { font-size:12px; color:rgba(255,255,255,0.6); }
</style>
</head>
<body>
  <div class="wrap">
    <div class="header">
      <div>
        <h1 id="dropTitle">FapFeed Shared Drop</h1>
        <p class="sub" id="dropSub">End-to-end encrypted with AES-256-GCM. Decrypted locally in your browser.</p>
      </div>
      <div class="actions">
        <a id="openBtn" class="btn" href="#">Open in FapFeed</a>
        <button id="copyBtn" class="btn secondary">Copy Drop Code</button>
      </div>
    </div>
    <div id="status">Decrypting shared videos...</div>
    <div id="gallery" class="grid"></div>
  </div>
  <script>
    const hash = location.hash || "";
    const deep = "tinytiny://drop/${shareId}" + hash;
    document.getElementById("openBtn").href = deep;
    const k = hash.startsWith("#k=") ? hash.slice(3) : (new URLSearchParams(location.search).get("k") || "");
    const code = k ? "TTDROP:${shareId}." + k : deep;
    document.getElementById("copyBtn").onclick = async () => {
      await navigator.clipboard.writeText(code);
      document.getElementById("copyBtn").textContent = "Copied!";
    };

    function b64UrlToBytes(token) {
      let b64 = token.replace(/-/g, "+").replace(/_/g, "/");
      while (b64.length % 4) b64 += "=";
      const bin = atob(b64);
      const out = new Uint8Array(bin.length);
      for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
      return out;
    }

    function b64ToBytes(b64) {
      const bin = atob(b64);
      const out = new Uint8Array(bin.length);
      for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
      return out;
    }

    async function openTTENC(cipherBytes, cryptoKey) {
      let offset = 0;
      if (
        cipherBytes.length > 6 &&
        cipherBytes[0] === 84 && cipherBytes[1] === 84 && cipherBytes[2] === 69 &&
        cipherBytes[3] === 78 && cipherBytes[4] === 67 && cipherBytes[5] === 49
      ) {
        offset = 6;
      }
      const iv = cipherBytes.slice(offset, offset + 12);
      const ct = cipherBytes.slice(offset + 12);
      const plain = await crypto.subtle.decrypt({ name: "AES-GCM", iv }, cryptoKey, ct);
      return new Uint8Array(plain);
    }

    function pickVideoUrl(post) {
      return post.muxedUrlHd || post.muxedUrl || post.mediaUrl || post.hlsUrl || "";
    }

    function renderPostCard(post) {
      const card = document.createElement("div");
      card.className = "item";
      const src = pickVideoUrl(post);
      const poster = post.posterUrl || post.thumbnailUrl || "";
      const isImg = (post.mediaType || "").toLowerCase() === "image" || /\\.(jpe?g|png|webp|gif)(\\?|$)/i.test(src);
      if (src) {
        if (isImg) {
          const img = document.createElement("img");
          img.className = "media";
          img.src = src;
          img.loading = "lazy";
          card.appendChild(img);
        } else {
          const vid = document.createElement("video");
          vid.className = "media";
          vid.src = src;
          if (poster) vid.poster = poster;
          vid.controls = true;
          vid.playsInline = true;
          vid.preload = "metadata";
          card.appendChild(vid);
        }
      }
      const meta = document.createElement("div");
      meta.className = "meta";
      const title = document.createElement("div");
      title.className = "title";
      title.textContent = post.title || "Shared Clip";
      const author = document.createElement("div");
      author.className = "author";
      author.textContent = [post.author ? "@" + post.author : "", post.subreddit || ""].filter(Boolean).join(" · ");
      meta.appendChild(title);
      if (author.textContent) meta.appendChild(author);
      card.appendChild(meta);
      return card;
    }

    (async () => {
      const statusEl = document.getElementById("status");
      const galleryEl = document.getElementById("gallery");
      if (!k) {
        statusEl.textContent = "Missing decryption key (#k=...) in URL.";
        return;
      }
      try {
        const resp = await fetch("/v1/share/${shareId}");
        if (!resp.ok) {
          statusEl.textContent = "This share link has expired or does not exist.";
          return;
        }
        const { cipher } = await resp.json();
        const keyBytes = b64UrlToBytes(k);
        const cryptoKey = await crypto.subtle.importKey("raw", keyBytes, "AES-GCM", false, ["decrypt"]);
        const plainBytes = await openTTENC(b64ToBytes(cipher), cryptoKey);
        const payload = JSON.parse(new TextDecoder().decode(plainBytes));

        if (payload.title) {
          document.getElementById("dropTitle").textContent = payload.title;
        }

        const list = Array.isArray(payload.posts) && payload.posts.length
          ? payload.posts
          : (payload.post ? [payload.post] : []);

        if (list.length > 0) {
          statusEl.style.display = "none";
          document.getElementById("dropSub").textContent = list.length + " shared video" + (list.length === 1 ? "" : "s") + " · Decrypted locally in your browser.";
          for (const p of list) {
            galleryEl.appendChild(renderPostCard(p));
          }
          return;
        }

        if (payload.encryptedBlobUrl) {
          statusEl.textContent = "Decrypting encrypted video file...";
          const bResp = await fetch(payload.encryptedBlobUrl);
          const encBuf = new Uint8Array(await bResp.arrayBuffer());
          const filePlain = await openTTENC(encBuf, cryptoKey);
          const ext = (payload.fileExtension || "mp4").toLowerCase();
          const isImg = ["jpg", "jpeg", "png", "webp", "gif"].includes(ext);
          const mime = isImg ? "image/" + (ext === "jpg" ? "jpeg" : ext) : "video/mp4";
          const blobUrl = URL.createObjectURL(new Blob([filePlain], { type: mime }));
          statusEl.style.display = "none";
          galleryEl.appendChild(renderPostCard({
            title: payload.title || payload.fileName || "Encrypted Video",
            author: "FapFeed Drop",
            mediaType: isImg ? "image" : "video",
            mediaUrl: blobUrl,
            muxedUrl: blobUrl
          }));
          return;
        }

        statusEl.textContent = "Tap Open in FapFeed to view this drop.";
      } catch (e) {
        statusEl.textContent = "Could not decrypt drop (" + (e && e.message ? e.message : "invalid key") + ").";
      }
    })();
  </script>
</body>
</html>`;
}

// MARK: - DirectStuff Encrypted R2 Video Streaming & Direct Download

function b64UrlToUint8(str) {
  const pad = "=".repeat((4 - (str.length % 4)) % 4);
  const b64 = (str + pad).replace(/-/g, "+").replace(/_/g, "/");
  const bin = atob(b64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

function b64ToUint8(str) {
  const bin = atob(str);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

function isDirectAuthorized(request, env) {
  const secret = env.DIRECT_UPLOAD_SECRET;
  if (!secret) return false;
  const provided = request.headers.get("X-Direct-Secret") || "";
  return constantTimeEqual(provided, secret);
}

function isAdminApiAuthorized(request, env) {
  const secret = env.ADMIN_API_SECRET || env.DIRECT_UPLOAD_SECRET || env.WEBHOOK_SECRET;
  if (!secret) return false;
  const provided = request.headers.get("X-Admin-Secret") || request.headers.get("X-Direct-Secret") || "";
  return constantTimeEqual(provided, secret);
}

function parseByteRange(rangeHeader, totalSize) {
  if (!rangeHeader || !rangeHeader.startsWith("bytes=")) return null;
  const spec = rangeHeader.slice(6).split(",")[0].trim();
  const [startStr, endStr] = spec.split("-");
  let start, end;
  if (startStr === "") {
    const suffix = Number(endStr);
    if (!Number.isFinite(suffix) || suffix <= 0) return { invalid: true };
    start = Math.max(0, totalSize - suffix);
    end = totalSize - 1;
  } else {
    start = Number(startStr);
    end = endStr ? Number(endStr) : totalSize - 1;
  }
  if (!Number.isFinite(start) || !Number.isFinite(end) || start < 0 || start >= totalSize || end < start) {
    return { invalid: true };
  }
  end = Math.min(end, totalSize - 1);
  return { start, end, invalid: false };
}

function counterForBlock(nonce16, blockIndex) {
  const counter = new Uint8Array(nonce16);
  const view = new DataView(counter.buffer, counter.byteOffset, counter.byteLength);
  const base = view.getBigUint64(8, false);
  view.setBigUint64(8, base + blockIndex, false);
  return counter;
}

async function createCtrDecryptStream(keyBytes, nonce16, byteOffset) {
  const cryptoKey = await crypto.subtle.importKey("raw", keyBytes, { name: "AES-CTR" }, false, ["decrypt"]);
  let blockIndex = BigInt(Math.floor(byteOffset / 16));
  let skipFirst = byteOffset % 16;
  let pending = new Uint8Array(0);
  const CHUNK_TARGET = 65536; // 64 KB (exact multiple of 16 bytes)

  async function decryptBlockAligned(bytes, controller) {
    const counter = counterForBlock(nonce16, blockIndex);
    const plainBuf = await crypto.subtle.decrypt({ name: "AES-CTR", counter, length: 64 }, cryptoKey, bytes);
    blockIndex += BigInt(Math.floor(bytes.byteLength / 16));
    let out = new Uint8Array(plainBuf);
    if (skipFirst > 0) {
      out = out.subarray(skipFirst);
      skipFirst = 0;
    }
    if (out.byteLength > 0) controller.enqueue(out);
  }

  return new TransformStream({
    async transform(chunk, controller) {
      const merged = new Uint8Array(pending.byteLength + chunk.byteLength);
      merged.set(pending, 0);
      merged.set(chunk, pending.byteLength);
      pending = merged;

      while (pending.byteLength >= CHUNK_TARGET) {
        const slice = pending.subarray(0, CHUNK_TARGET);
        pending = pending.subarray(CHUNK_TARGET);
        await decryptBlockAligned(slice, controller);
      }
    },
    async flush(controller) {
      if (pending.byteLength > 0) {
        await decryptBlockAligned(pending, controller);
        pending = new Uint8Array(0);
      }
    },
  });
}

function formatBytesHuman(bytes) {
  if (!bytes || bytes < 1024) return `${bytes || 0} B`;
  const units = ["KB", "MB", "GB"];
  let v = bytes / 1024;
  let u = 0;
  while (v >= 1024 && u < units.length - 1) {
    v /= 1024;
    u++;
  }
  return `${v.toFixed(1)} ${units[u]}`;
}

function sanitizeFilename(name) {
  return String(name || "video.mp4").replace(/["\\\r\n]/g, "_");
}

function renderDirectVideoHTML(id, meta) {
  const safeName = sanitizeFilename(meta.filename || "video.mp4")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;");
  const sizeLabel = formatBytesHuman(meta.size);
  return `<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width,initial-scale=1" />
<title>${safeName} · FapFeed Direct</title>
<style>
  :root { color-scheme: dark; }
  body { margin: 0; min-height: 100vh; font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif; background: radial-gradient(circle at top, #220b15, #090609 65%); color: #fff; display: flex; align-items: center; justify-content: center; padding: 20px; box-sizing: border-box; }
  .wrap { width: 100%; max-width: 780px; background: rgba(255,255,255,0.05); border: 1px solid rgba(255,255,255,0.12); border-radius: 22px; padding: 20px; box-shadow: 0 24px 70px rgba(0,0,0,0.55); }
  .top { display: flex; flex-wrap: wrap; align-items: center; justify-content: space-between; gap: 12px; margin-bottom: 14px; }
  .title { font-size: 16px; font-weight: 700; word-break: break-word; }
  .sub { font-size: 12px; color: #b5a9b0; margin-top: 2px; }
  video { width: 100%; max-height: 70vh; border-radius: 14px; background: #000; display: block; }
  .actions { display: flex; flex-wrap: wrap; gap: 10px; margin-top: 14px; }
  .btn { display: inline-flex; align-items: center; justify-content: center; gap: 8px; padding: 12px 18px; border-radius: 999px; font-size: 14px; font-weight: 700; text-decoration: none; cursor: pointer; border: none; }
  .btn-primary { background: linear-gradient(135deg, #ff3b7f, #d91b5c); color: #fff; }
  .btn-ghost { background: rgba(255,255,255,0.09); color: #fff; border: 1px solid rgba(255,255,255,0.15); }
  .err { color: #ff7a9f; font-size: 14px; padding: 18px 0; display: none; }
</style>
</head>
<body>
  <div class="wrap">
    <div class="top">
      <div>
        <div class="title">${safeName}</div>
        <div class="sub">${sizeLabel} · AES-256-CTR Encrypted R2 Stream</div>
      </div>
    </div>
    <div id="err" class="err">Missing decryption key (?k=...) in URL.</div>
    <video id="player" controls playsinline preload="metadata"></video>
    <div class="actions">
      <a id="dlBtn" class="btn btn-primary" href="#" download="${safeName}">Download Video</a>
      <button id="copyBtn" class="btn btn-ghost" type="button">Copy Direct Download URL</button>
    </div>
  </div>
  <script>
    const k = new URLSearchParams(location.search).get("k");
    const player = document.getElementById("player");
    const dlBtn = document.getElementById("dlBtn");
    const copyBtn = document.getElementById("copyBtn");
    const err = document.getElementById("err");
    if (!k) {
      player.style.display = "none";
      dlBtn.style.display = "none";
      err.style.display = "block";
    } else {
      const q = "?k=" + encodeURIComponent(k);
      player.src = "/d/${id}/video" + q;
      const dlUrl = location.origin + "/d/${id}/download" + q;
      dlBtn.href = dlUrl;
      copyBtn.onclick = async () => {
        await navigator.clipboard.writeText(dlUrl);
        copyBtn.textContent = "Copied!";
        setTimeout(() => (copyBtn.textContent = "Copy Direct Download URL"), 1800);
      };
    }
  </script>
</body>
</html>`;
}

const D1_CHUNK_BYTES = 524288; // 512 KiB (safely under D1's 2 MiB per-row limit)

function toUint8Array(v) {
  if (v instanceof Uint8Array) return v;
  if (v instanceof ArrayBuffer) return new Uint8Array(v);
  if (ArrayBuffer.isView(v)) return new Uint8Array(v.buffer, v.byteOffset, v.byteLength);
  if (Array.isArray(v)) return new Uint8Array(v);
  return new Uint8Array(0);
}

function createHybridStore(db, kv) {
  const getWithMetadata = async (key, typeOrOptions) => {
    const type = typeof typeOrOptions === "string"
      ? typeOrOptions
      : (typeOrOptions && typeOrOptions.type) || "text";
    const row = await db
      .prepare("SELECT value, is_blob, metadata, expires_at FROM kv_store WHERE key = ?")
      .bind(key)
      .first();

    if (row) {
      if (row.is_blob === -1) return { value: null, metadata: null };
      if (row.expires_at !== null && row.expires_at <= nowSec()) {
        return { value: null, metadata: null };
      }
      const metadata = row.metadata ? safeJsonParse(row.metadata, null) : null;
      if (row.is_blob === 0) {
        const str = row.value ?? "";
        if (type === "json") return { value: safeJsonParse(str, null), metadata };
        if (type === "arrayBuffer") return { value: new TextEncoder().encode(str).buffer, metadata };
        return { value: str, metadata };
      }
      // Chunked binary (is_blob === 1) or chunked UTF-8 text (is_blob === 2)
      const { results } = await db
        .prepare("SELECT data FROM kv_blob_chunks WHERE key = ? ORDER BY idx ASC")
        .bind(key)
        .all();
      const parts = (results || []).map((r) => toUint8Array(r.data));
      let total = 0;
      for (const p of parts) total += p.byteLength;
      const merged = new Uint8Array(total);
      let offset = 0;
      for (const p of parts) {
        merged.set(p, offset);
        offset += p.byteLength;
      }
      if (type === "arrayBuffer") return { value: merged.buffer, metadata };
      const decoded = new TextDecoder().decode(merged);
      if (type === "json") return { value: safeJsonParse(decoded, null), metadata };
      return { value: decoded, metadata };
    }

    // Fallback read from legacy KV so all existing keys/backups keep working seamlessly
    if (kv) {
      try {
        return await kv.getWithMetadata(key, typeOrOptions);
      } catch {
        return { value: null, metadata: null };
      }
    }
    return { value: null, metadata: null };
  };

  const get = async (key, typeOrOptions) => {
    const res = await getWithMetadata(key, typeOrOptions);
    return res ? res.value : null;
  };

  const put = async (key, value, options = {}) => {
    let expiresAt = null;
    if (options && typeof options.expiration === "number") {
      expiresAt = Math.floor(options.expiration);
    } else if (options && typeof options.expirationTtl === "number") {
      expiresAt = nowSec() + Math.floor(options.expirationTtl);
    }
    const metaJson = options && options.metadata !== undefined ? JSON.stringify(options.metadata) : null;

    if (typeof value === "string") {
      if (value.length <= 450000) {
        await db.batch([
          db.prepare("DELETE FROM kv_blob_chunks WHERE key = ?").bind(key),
          db.prepare(
            "INSERT OR REPLACE INTO kv_store (key, value, is_blob, metadata, expires_at) VALUES (?, ?, 0, ?, ?)"
          ).bind(key, value, metaJson, expiresAt),
        ]);
        return;
      }
      // Large UTF-8 string (>450 KB): chunk into kv_blob_chunks with is_blob = 2
      const bytes = new TextEncoder().encode(value);
      const stmts = [db.prepare("DELETE FROM kv_blob_chunks WHERE key = ?").bind(key)];
      let idx = 0;
      for (let off = 0; off < bytes.byteLength; off += D1_CHUNK_BYTES) {
        const slice = bytes.subarray(off, Math.min(off + D1_CHUNK_BYTES, bytes.byteLength));
        stmts.push(
          db.prepare("INSERT INTO kv_blob_chunks (key, idx, data) VALUES (?, ?, ?)").bind(key, idx++, slice)
        );
      }
      stmts.push(
        db.prepare(
          "INSERT OR REPLACE INTO kv_store (key, value, is_blob, metadata, expires_at) VALUES (?, ?, 2, ?, ?)"
        ).bind(key, String(bytes.byteLength), metaJson, expiresAt)
      );
      await db.batch(stmts);
      return;
    }

    // Binary value (ArrayBuffer / Uint8Array)
    const bytes = toUint8Array(value);
    const stmts = [db.prepare("DELETE FROM kv_blob_chunks WHERE key = ?").bind(key)];
    let idx = 0;
    for (let off = 0; off < bytes.byteLength; off += D1_CHUNK_BYTES) {
      const slice = bytes.subarray(off, Math.min(off + D1_CHUNK_BYTES, bytes.byteLength));
      stmts.push(
        db.prepare("INSERT INTO kv_blob_chunks (key, idx, data) VALUES (?, ?, ?)").bind(key, idx++, slice)
      );
    }
    stmts.push(
      db.prepare(
        "INSERT OR REPLACE INTO kv_store (key, value, is_blob, metadata, expires_at) VALUES (?, ?, 1, ?, ?)"
      ).bind(key, String(bytes.byteLength), metaJson, expiresAt)
    );
    await db.batch(stmts);
  };

  const del = async (key) => {
    await db.batch([
      db.prepare("DELETE FROM kv_blob_chunks WHERE key = ?").bind(key),
      db.prepare(
        "INSERT OR REPLACE INTO kv_store (key, value, is_blob, metadata, expires_at) VALUES (?, NULL, -1, NULL, NULL)"
      ).bind(key),
    ]);
  };

  const list = async (options = {}) => {
    const prefix = (options && options.prefix) || "";
    const now = nowSec();
    const { results } = prefix
      ? await db
          .prepare("SELECT key, is_blob, metadata, expires_at FROM kv_store WHERE key >= ? AND key < ?")
          .bind(prefix, prefix + "\uffff")
          .all()
      : await db
          .prepare("SELECT key, is_blob, metadata, expires_at FROM kv_store")
          .all();

    const tombstones = new Set();
    const d1Live = new Map();
    for (const r of results || []) {
      if (r.is_blob === -1 || (r.expires_at !== null && r.expires_at <= now)) {
        tombstones.add(r.key);
      } else {
        const entry = { name: r.key };
        if (r.expires_at !== null) entry.expiration = r.expires_at;
        if (r.metadata) {
          try { entry.metadata = JSON.parse(r.metadata); } catch {}
        }
        d1Live.set(r.key, entry);
      }
    }

    const merged = new Map();
    if (kv) {
      try {
        let cursor = undefined;
        do {
          const res = await kv.list({ prefix, cursor, limit: 1000 });
          for (const k of res.keys || []) {
            if (!tombstones.has(k.name)) {
              merged.set(k.name, k);
            }
          }
          cursor = res.list_complete ? undefined : res.cursor;
        } while (cursor);
      } catch {}
    }

    for (const [k, v] of d1Live.entries()) {
      merged.set(k, v);
    }

    const keys = Array.from(merged.values()).sort((a, b) => a.name.localeCompare(b.name));
    return { keys, list_complete: true };
  };

  return { get, getWithMetadata, put, delete: del, list };
}

function wrapEnvWithD1Store(rawEnv) {
  if (!rawEnv || !rawEnv.DB) return rawEnv;
  const hybrid = createHybridStore(rawEnv.DB, rawEnv.LICENSES);
  return new Proxy(rawEnv, {
    get(target, prop) {
      if (prop === "LICENSES") return hybrid;
      const v = Reflect.get(target, prop, target);
      return typeof v === "function" ? v.bind(target) : v;
    },
  });
}

async function cleanupExpiredD1Keys(rawEnv) {
  if (!rawEnv || !rawEnv.DB) return;
  try {
    const now = nowSec();
    await rawEnv.DB.batch([
      rawEnv.DB.prepare(
        "DELETE FROM kv_blob_chunks WHERE key IN (SELECT key FROM kv_store WHERE expires_at IS NOT NULL AND expires_at <= ?)"
      ).bind(now),
      rawEnv.DB.prepare(
        "DELETE FROM kv_store WHERE expires_at IS NOT NULL AND expires_at <= ?"
      ).bind(now),
    ]);
  } catch {}
}

export default {
  async fetch(request, rawEnv, ctx) {
    try {
    const env = wrapEnvWithD1Store(rawEnv);
    if (request.method === "OPTIONS") {
      return new Response(null, { status: 204, headers: CORS_HEADERS });
    }

    const url = new URL(request.url);
    const path = url.pathname;

    // 1. Telegram Admin Bot Webhook (constant-time path secret + optional header secret)
    if (request.method === "POST" && env.WEBHOOK_SECRET && path.startsWith("/telegram/")) {
      const providedPathSecret = path.slice("/telegram/".length);
      if (!constantTimeEqual(providedPathSecret, env.WEBHOOK_SECRET)) {
        return json({ error: "Forbidden" }, 403);
      }
      if (env.TELEGRAM_SECRET_TOKEN) {
        const hdrToken = request.headers.get("X-Telegram-Bot-Api-Secret-Token") || "";
        if (!constantTimeEqual(hdrToken, env.TELEGRAM_SECRET_TOKEN)) {
          return json({ error: "Forbidden" }, 403);
        }
      }
      const update = await request.json().catch(() => null);
      return await handleTelegramUpdate(env, update);
    }

    // 2. License Activation (countdown begins on first activation!)
    if (request.method === "POST" && path === "/v1/activate") {
      const body = await request.json().catch(() => ({}));
      const rec = await getLicense(env, body.key);
      const check = validateRecordAccess(rec, body.deviceId, { requireDeviceId: true });
      if (!check.ok) return json({ valid: false, error: check.error }, 403);

      const dev = String(body.deviceId || "").trim();
      let changed = false;
      let isFirstActivation = false;
      if (!rec.activatedAt) {
        rec.activatedAt = nowSec();
        rec.expiresAt = rec.lifetime ? null : rec.activatedAt + (rec.durationSeconds || 30 * DAY_SEC);
        changed = true;
        isFirstActivation = true;
      }
      if (dev && !(rec.deviceIds || []).includes(dev)) {
        rec.deviceIds = [...(rec.deviceIds || []), dev];
        changed = true;
      }
      if (recordDeviceTelemetry(rec, dev, body.deviceInfo)) {
        changed = true;
      }
      if (changed) await saveLicense(env, rec);

      if (isFirstActivation && env.ADMIN_USER_ID && (await env.LICENSES.get("alerts:enabled")) === "1") {
        const d = body.deviceInfo || {};
        const alertPromise = sendTelegram(
          env,
          env.ADMIN_USER_ID,
          `🔑 <b>Key Activated</b>\n<code>${rec.key}</code>${rec.note ? ` (${escapeHtmlTg(rec.note)})` : ""}\nDevice: ${escapeHtmlTg(d.model || "Device")} · ${escapeHtmlTg(formatOsLabel(d.ios))} · v${escapeHtmlTg(d.app || "1.0")}`
        ).catch(() => null);
        if (ctx?.waitUntil) ctx.waitUntil(alertPromise);
      }

      const config = await getRemoteConfig(env);
      return json({
        valid: true,
        key: rec.key,
        admin: Boolean(rec.admin),
        lifetime: Boolean(rec.lifetime),
        expiresAt: rec.expiresAt,
        durationLabel: rec.durationLabel,
        serverTime: nowSec(),
        config,
      });
    }

    // 3. Silent Verification
    if (request.method === "POST" && path === "/v1/verify") {
      const body = await request.json().catch(() => ({}));
      const rec = await getLicense(env, body.key);
      const check = validateRecordAccess(rec, body.deviceId, { requireDeviceId: true, requireBoundDevice: true });
      if (!check.ok) return json({ valid: false, error: check.error, serverTime: nowSec() }, 200);

      const dev = String(body.deviceId || "").trim();
      if (dev && (rec.deviceIds || []).includes(dev) && recordDeviceTelemetry(rec, dev, body.deviceInfo)) {
        await saveLicense(env, rec);
      }

      const config = await getRemoteConfig(env);
      return json({
        valid: true,
        key: rec.key,
        admin: Boolean(rec.admin),
        lifetime: Boolean(rec.lifetime),
        expiresAt: rec.expiresAt,
        durationLabel: rec.durationLabel,
        serverTime: nowSec(),
        config,
      });
    }

    // 3b. Remote Config & Anonymous Error Telemetry
    if (request.method === "GET" && path === "/v1/config") {
      return json(await getRemoteConfig(env));
    }

    if (request.method === "POST" && path === "/v1/report-error") {
      const body = await request.json().catch(() => ({}));
      const licKey = body.key || request.headers.get("X-License-Key") || "";
      const devId = String(body.deviceId || request.headers.get("X-Device-Id") || "").slice(0, 48);
      const rec = licKey ? await getLicense(env, licKey) : null;
      const check = validateRecordAccess(rec, devId, { requireDeviceId: true, requireBoundDevice: true });
      if (!check.ok) {
        return json({ ok: false, error: "Unauthorized" }, 403);
      }

      const source = String(body.source || "Unknown").slice(0, 40);
      const detail = String(body.detail || "").slice(0, 240);
      const d = body.deviceInfo || {};
      const rlKey = `err_rl:${rec.key}:${devId}:${source}`;
      if (await env.LICENSES.get(rlKey)) {
        return json({ ok: true, throttled: true });
      }
      await env.LICENSES.put(rlKey, "1", { expirationTtl: 600 });

      const raw = await env.LICENSES.get("errors:recent");
      const list = safeJsonParse(raw, []);
      list.unshift({
        source,
        detail,
        model: String(d.model || "Device").slice(0, 48),
        ios: String(d.ios || "?").slice(0, 20),
        app: String(d.app || "1.0").slice(0, 20),
        at: nowSec(),
      });
      await env.LICENSES.put("errors:recent", JSON.stringify(list.slice(0, 25)));

      if (env.ADMIN_USER_ID && (await env.LICENSES.get("alerts:enabled")) === "1") {
        const tgThrottle = await env.LICENSES.get("err_tg_rl");
        if (!tgThrottle) {
          await env.LICENSES.put("err_tg_rl", "1", { expirationTtl: 60 });
          const alertPromise = sendTelegram(
            env,
            env.ADMIN_USER_ID,
            `⚠️ <b>${escapeHtmlTg(source)} Error</b>\n${escapeHtmlTg(d.model || "Device")} (${escapeHtmlTg(formatOsLabel(d.ios))}, v${escapeHtmlTg(d.app || "1.0")})\n<i>${escapeHtmlTg(detail)}</i>`
          ).catch(() => null);
          if (ctx?.waitUntil) ctx.waitUntil(alertPromise);
        }
      }
      return json({ ok: true });
    }

    // 4. Zero-Knowledge Encrypted Profile Sync (Client-encrypted Likes/Follows/Seedr Key)
    if (request.method === "PUT" && path === "/v1/backup") {
      const body = await request.json().catch(() => ({}));
      const rec = await getLicense(env, body.key);
      const check = validateRecordAccess(rec, body.deviceId, { requireDeviceId: true, requireBoundDevice: true });
      if (!check.ok) return json({ error: check.error }, 403);
      if (!body.blob || typeof body.blob !== "string") return json({ error: "Missing blob" }, 400);
      if (body.blob.length > 12 * 1024 * 1024) return json({ error: "Backup exceeds 12MB cap" }, 413);

      const existing = await env.LICENSES.getWithMetadata(`backup:${rec.key}`);
      if (existing?.value && existing.value === body.blob) {
        return json({ ok: true, version: existing.metadata?.version || String(Date.now()), unchanged: true });
      }
      const version = String(Date.now());
      await env.LICENSES.put(`backup:${rec.key}`, body.blob, { metadata: { version } });
      return json({ ok: true, version });
    }

    if (request.method === "POST" && path === "/v1/backup/version") {
      const body = await request.json().catch(() => ({}));
      const rec = await getLicense(env, body.key);
      const check = validateRecordAccess(rec, body.deviceId, { requireDeviceId: true, requireBoundDevice: true });
      if (!check.ok) return json({ error: check.error }, 403);

      const { metadata } = await env.LICENSES.getWithMetadata(`backup:${rec.key}`);
      const version = metadata?.version || (await env.LICENSES.get(`backup_ver:${rec.key}`)) || null;
      return json({ version });
    }

    if (request.method === "POST" && path === "/v1/backup/get") {
      const body = await request.json().catch(() => ({}));
      const rec = await getLicense(env, body.key);
      const check = validateRecordAccess(rec, body.deviceId, { requireDeviceId: true, requireBoundDevice: true });
      if (!check.ok) return json({ error: check.error }, 403);

      const { value: blob, metadata } = await env.LICENSES.getWithMetadata(`backup:${rec.key}`);
      if (!blob) return json({ error: "No backup yet" }, 404);
      const version = metadata?.version || (await env.LICENSES.get(`backup_ver:${rec.key}`)) || null;
      return json({ blob, version });
    }

    // 5. E2EE Peer-to-Peer Share Drops (7-day TTL, stores strictly ciphertext)
    if (request.method === "POST" && path === "/v1/share") {
      const body = await request.json().catch(() => ({}));
      const rec = await getLicense(env, body.key);
      const devId = body.deviceId || request.headers.get("X-Device-Id");
      const check = validateRecordAccess(rec, devId, { requireDeviceId: true, requireBoundDevice: true });
      if (!check.ok) return json({ error: check.error }, 403);
      if (!body.cipher || typeof body.cipher !== "string") return json({ error: "Missing cipher" }, 400);
      if (body.cipher.length > 2 * 1024 * 1024) return json({ error: "Share payload exceeds 2MB cap" }, 413);

      const id = randomId(10);
      await env.LICENSES.put(`share:${id}`, body.cipher, { expirationTtl: 7 * DAY_SEC });
      return json({ id });
    }

    if (request.method === "GET" && path.startsWith("/v1/share/")) {
      const id = path.slice("/v1/share/".length).replace(/[^a-z0-9]/gi, "");
      const cipher = id ? await env.LICENSES.get(`share:${id}`) : null;
      if (!cipher) return json({ error: "Not found or expired" }, 404);
      return json({ cipher });
    }

    if (request.method === "GET" && path.startsWith("/s/")) {
      const id = path.slice("/s/".length).replace(/[^a-z0-9]/gi, "");
      return new Response(renderShareLandingHTML(id), {
        headers: { "Content-Type": "text/html; charset=utf-8" },
      });
    }

    // 6. Hidden Encrypted Binary File Blob Relay (AES-256-GCM ciphertext only; 7-day TTL via Seedr WebDAV up to 95MB, or <= 24MB KV fallback)
    if (request.method === "POST" && path === "/v1/blob") {
      const licKey = request.headers.get("X-License-Key");
      const devId = request.headers.get("X-Device-Id");
      const rec = await getLicense(env, licKey);
      const check = validateRecordAccess(rec, devId, { requireDeviceId: true, requireBoundDevice: true });
      if (!check.ok) return json({ error: check.error }, 403);

      const buf = await request.arrayBuffer();
      if (!buf || buf.byteLength === 0 || buf.byteLength > 95 * 1024 * 1024) {
        return json({ error: "Blob empty or exceeds 95MB relay cap" }, 400);
      }

      const id = randomId(14);
      const seedrPath = await seedrUploadEncryptedBlob(env, id, buf);
      if (seedrPath) {
        await env.LICENSES.put(
          `meta:blob:${id}`,
          JSON.stringify({ backend: "seedr", path: seedrPath, bytes: buf.byteLength }),
          { expirationTtl: 7 * DAY_SEC }
        );
        return json({ id, url: `${url.origin}/v1/blob/${id}` });
      }

      if (buf.byteLength > 24 * 1024 * 1024) {
        return json({ error: "Encrypted storage backend unavailable for >24MB blob" }, 503);
      }
      await env.LICENSES.put(`blob:${id}`, buf, { expirationTtl: 7 * DAY_SEC });
      return json({ id, url: `${url.origin}/v1/blob/${id}` });
    }

    if (request.method === "GET" && path.startsWith("/v1/blob/")) {
      const id = path.slice("/v1/blob/".length).replace(/[^a-z0-9]/gi, "");
      if (!id) return json({ error: "Not found or expired" }, 404);

      const metaRaw = await env.LICENSES.get(`meta:blob:${id}`);
      if (metaRaw) {
        const meta = safeJsonParse(metaRaw, null);
        if (meta?.backend === "seedr" && meta?.path) {
          const upstream = await seedrFetchEncryptedBlob(env, meta.path);
          if (upstream) {
            return new Response(upstream.body, {
              headers: {
                "Content-Type": "application/octet-stream",
                "Cache-Control": "public, max-age=3600",
                "Access-Control-Allow-Origin": "*",
              },
            });
          }
          return json({ error: "Encrypted storage backend temporarily unavailable" }, 502);
        }
      }

      const buf = await env.LICENSES.get(`blob:${id}`, "arrayBuffer");
      if (!buf) return json({ error: "Not found or expired" }, 404);
      return new Response(buf, {
        headers: {
          "Content-Type": "application/octet-stream",
          "Cache-Control": "public, max-age=3600",
          "Access-Control-Allow-Origin": "*",
        },
      });
    }

    // 7. DirectStuff Encrypted R2 Upload + On-the-Fly Decrypt Streaming + Direct Download
    if (request.method === "POST" && path === "/v1/direct/init") {
      if (!isDirectAuthorized(request, env)) return json({ error: "Unauthorized" }, 403);
      if (!env.DIRECT_R2) return json({ error: "R2 bucket DIRECT_R2 not bound" }, 500);

      const body = await request.json().catch(() => ({}));
      const filename = sanitizeFilename(body.filename || "video.mp4");
      const contentType = String(body.contentType || "video/mp4");
      const size = Number(body.size || 0);
      const nonceB64 = String(body.nonceB64 || "");
      if (!size || !nonceB64) return json({ error: "Missing size or nonceB64" }, 400);

      const id = randomId(12);
      const r2Key = `direct/${id}.enc`;
      const multipart = size > 90 * 1024 * 1024;
      let uploadId = null;
      if (multipart) {
        const mpu = await env.DIRECT_R2.createMultipartUpload(r2Key);
        uploadId = mpu.uploadId;
      }

      return json({ ok: true, id, r2Key, multipart, uploadId, filename, contentType, size });
    }

    if (request.method === "PUT" && path.startsWith("/v1/direct/upload/")) {
      if (!isDirectAuthorized(request, env)) return json({ error: "Unauthorized" }, 403);
      if (!env.DIRECT_R2) return json({ error: "R2 bucket DIRECT_R2 not bound" }, 500);

      const id = path.slice("/v1/direct/upload/".length).replace(/[^a-z0-9]/gi, "");
      if (!id) return json({ error: "Invalid id" }, 400);

      const filename = sanitizeFilename(request.headers.get("X-File-Name") || "video.mp4");
      const contentType = request.headers.get("X-Mime-Type") || "video/mp4";
      const nonceB64 = request.headers.get("X-Nonce-B64") || "";
      const size = Number(request.headers.get("Content-Length") || 0);
      if (!nonceB64) return json({ error: "Missing X-Nonce-B64" }, 400);

      const r2Key = `direct/${id}.enc`;
      if (!request.body) return json({ error: "Empty body" }, 400);
      const putObj = await env.DIRECT_R2.put(r2Key, request.body);

      const meta = {
        filename,
        contentType,
        size: putObj?.size || size || 0,
        nonceB64,
        r2Key,
        createdAt: nowSec(),
      };
      await env.LICENSES.put(`direct:${id}`, JSON.stringify(meta));
      return json({
        ok: true,
        id,
        watchPath: `/d/${id}`,
        videoPath: `/d/${id}/video`,
        downloadPath: `/d/${id}/download`,
      });
    }

    if (request.method === "PUT" && path.startsWith("/v1/direct/part/")) {
      if (!isDirectAuthorized(request, env)) return json({ error: "Unauthorized" }, 403);
      if (!env.DIRECT_R2) return json({ error: "R2 bucket DIRECT_R2 not bound" }, 500);

      const id = path.slice("/v1/direct/part/".length).replace(/[^a-z0-9]/gi, "");
      const uploadId = url.searchParams.get("uploadId") || "";
      const partNumber = Number(url.searchParams.get("partNumber") || 0);
      if (!id || !uploadId || partNumber < 1) return json({ error: "Invalid multipart params" }, 400);

      const mpu = env.DIRECT_R2.resumeMultipartUpload(`direct/${id}.enc`, uploadId);
      if (!request.body) return json({ error: "Empty part body" }, 400);
      const uploaded = await mpu.uploadPart(partNumber, request.body);
      return json({ ok: true, partNumber: uploaded.partNumber, etag: uploaded.etag });
    }

    if (request.method === "POST" && path.startsWith("/v1/direct/complete/")) {
      if (!isDirectAuthorized(request, env)) return json({ error: "Unauthorized" }, 403);
      if (!env.DIRECT_R2) return json({ error: "R2 bucket DIRECT_R2 not bound" }, 500);

      const id = path.slice("/v1/direct/complete/".length).replace(/[^a-z0-9]/gi, "");
      const body = await request.json().catch(() => ({}));
      const { uploadId, parts, filename, contentType, size, nonceB64 } = body;
      if (!id || !uploadId || !Array.isArray(parts) || !size || !nonceB64) {
        return json({ error: "Invalid complete payload" }, 400);
      }

      const r2Key = `direct/${id}.enc`;
      const mpu = env.DIRECT_R2.resumeMultipartUpload(r2Key, uploadId);
      await mpu.complete(parts);

      const meta = {
        filename: sanitizeFilename(filename || "video.mp4"),
        contentType: String(contentType || "video/mp4"),
        size: Number(size),
        nonceB64: String(nonceB64),
        r2Key,
        createdAt: nowSec(),
      };
      await env.LICENSES.put(`direct:${id}`, JSON.stringify(meta));
      return json({
        ok: true,
        id,
        watchPath: `/d/${id}`,
        videoPath: `/d/${id}/video`,
        downloadPath: `/d/${id}/download`,
      });
    }

    if ((request.method === "GET" || request.method === "HEAD") && path.startsWith("/d/")) {
      if (!env.DIRECT_R2) return new Response("R2 storage not configured", { status: 500 });
      const parts = path.slice(3).split("/").filter(Boolean);
      const id = (parts[0] || "").replace(/[^a-z0-9]/gi, "");
      const sub = parts[1] || "";
      if (!id) return new Response("Not found", { status: 404 });

      const metaRaw = await env.LICENSES.get(`direct:${id}`);
      if (!metaRaw) return new Response("Video not found or removed", { status: 404 });
      const meta = JSON.parse(metaRaw);

      if (!sub) {
        return new Response(renderDirectVideoHTML(id, meta), {
          headers: {
            "Content-Type": "text/html; charset=utf-8",
            "Cache-Control": "no-store",
          },
        });
      }

      if (sub !== "video" && sub !== "download") {
        return new Response("Not found", { status: 404 });
      }

      const kParam = url.searchParams.get("k") || "";
      if (!kParam) return new Response("Missing decryption key (?k=...)", { status: 403 });

      let keyBytes;
      let nonceBytes;
      try {
        keyBytes = b64UrlToUint8(kParam);
        nonceBytes = b64ToUint8(meta.nonceB64);
      } catch {
        return new Response("Invalid decryption key", { status: 400 });
      }
      if (keyBytes.byteLength !== 32 || nonceBytes.byteLength !== 16) {
        return new Response("Invalid key or nonce length", { status: 400 });
      }

      const totalSize = Number(meta.size);
      const rangeHeader = request.headers.get("Range");
      const parsedRange = parseByteRange(rangeHeader, totalSize);
      if (parsedRange?.invalid) {
        return new Response("Range Not Satisfiable", {
          status: 416,
          headers: { "Content-Range": `bytes */${totalSize}` },
        });
      }

      const isRange = Boolean(parsedRange);
      const start = isRange ? parsedRange.start : 0;
      const end = isRange ? parsedRange.end : totalSize - 1;
      const outLen = end - start + 1;
      const disp = sub === "download" ? "attachment" : "inline";
      const safeFile = sanitizeFilename(meta.filename);

      const headers = new Headers({
        "Content-Type": meta.contentType || "video/mp4",
        "Accept-Ranges": "bytes",
        "Content-Length": String(outLen),
        "Content-Disposition": `${disp}; filename="${safeFile}"`,
        "Cache-Control": "private, no-store",
        "Access-Control-Allow-Origin": "*",
      });
      if (isRange) {
        headers.set("Content-Range", `bytes ${start}-${end}/${totalSize}`);
      }

      if (request.method === "HEAD") {
        return new Response(null, { status: isRange ? 206 : 200, headers });
      }

      const alignedStart = start - (start % 16);
      const fetchLen = end - alignedStart + 1;
      const obj = await env.DIRECT_R2.get(meta.r2Key, {
        range: { offset: alignedStart, length: fetchLen },
      });
      if (!obj || !obj.body) {
        return new Response("Encrypted object missing from R2", { status: 404 });
      }

      const decryptStream = await createCtrDecryptStream(keyBytes, nonceBytes, start);
      const bodyStream = obj.body.pipeThrough(decryptStream);
      return new Response(bodyStream, { status: isRange ? 206 : 200, headers });
    }

    // 8. Seedr "Watchit" Folder & Admin Long-Video Watchit -> Public Watch + Direct Download URLs
    if (request.method === "POST" && path === "/v1/admin/watchit/init") {
      const body = await request.json().catch(() => ({}));
      const rec = await getLicense(env, body.key);
      const devId = body.deviceId || request.headers.get("X-Device-Id");
      const check = validateRecordAccess(rec, devId, { requireDeviceId: true, requireBoundDevice: true });
      if (!check.ok) return json({ ok: false, error: check.error }, 403);
      if (!rec.admin) return json({ ok: false, error: "Admin license required." }, 403);

      const id = randomId(10);
      const rawTitle = String(body.title || "FapFeed Video").trim().slice(0, 90);
      const baseName = rawTitle.replace(/[^a-zA-Z0-9._ -]/g, "").trim() || "video";
      const filename = baseName.toLowerCase().endsWith(".mp4") ? baseName : `${baseName}.mp4`;

      if (env.DIRECT_R2) {
        const r2Key = `watchit/${id}.mp4`;
        const mpu = await env.DIRECT_R2.createMultipartUpload(r2Key, {
          httpMetadata: { contentType: "video/mp4" },
        });
        const chunkSize = 10 * 1024 * 1024; // 10 MiB per R2 multipart chunk (multi-GB support!)
        await env.LICENSES.put(
          `watchit:pending:${id}`,
          JSON.stringify({ storage: "r2", r2Key, uploadId: mpu.uploadId, parts: [], filename, contentType: "video/mp4", chunkSize, createdAt: nowSec() }),
          { expirationTtl: 3600 }
        );
        return json({ ok: true, id, chunkSize, storage: "r2" });
      }

      const chunkSize = 8 * 1024 * 1024; // 8 MiB per KV chunk (safe under 25 MiB KV & 128 MiB Worker RAM)
      await env.LICENSES.put(
        `watchit:pending:${id}`,
        JSON.stringify({ storage: "kv", filename, contentType: "video/mp4", chunkSize, createdAt: nowSec() }),
        { expirationTtl: 3600 }
      );
      return json({ ok: true, id, chunkSize, storage: "kv" });
    }

    if (request.method === "PUT" && path.startsWith("/v1/admin/watchit/chunk/")) {
      const licKey = request.headers.get("X-License-Key");
      const devId = request.headers.get("X-Device-Id");
      const rec = await getLicense(env, licKey);
      const check = validateRecordAccess(rec, devId, { requireDeviceId: true, requireBoundDevice: true });
      if (!check.ok) return json({ ok: false, error: check.error }, 403);
      if (!rec.admin) return json({ ok: false, error: "Admin license required." }, 403);

      const segs = path.slice("/v1/admin/watchit/chunk/".length).split("/").filter(Boolean);
      const id = (segs[0] || "").replace(/[^a-z0-9]/gi, "");
      const idx = parseInt(segs[1] || "-1", 10);
      if (!id || !Number.isInteger(idx) || idx < 0 || idx > 200) {
        return json({ ok: false, error: "Invalid chunk params" }, 400);
      }
      const pendingRaw = await env.LICENSES.get(`watchit:pending:${id}`);
      const pending = safeJsonParse(pendingRaw, {});
      if (pending.storage === "r2" && pending.uploadId && pending.r2Key && env.DIRECT_R2) {
        if (!request.body) return json({ ok: false, error: "Empty body" }, 400);
        const mpu = env.DIRECT_R2.resumeMultipartUpload(pending.r2Key, pending.uploadId);
        const uploaded = await mpu.uploadPart(idx + 1, request.body);
        const partsList = Array.isArray(pending.parts) ? pending.parts.filter((p) => p.partNumber !== uploaded.partNumber) : [];
        partsList.push({ partNumber: uploaded.partNumber, etag: uploaded.etag });
        pending.parts = partsList;
        await env.LICENSES.put(`watchit:pending:${id}`, JSON.stringify(pending), { expirationTtl: 3600 });
        return json({ ok: true, idx, partNumber: uploaded.partNumber, storage: "r2" });
      }
      if (idx > 64) return json({ ok: false, error: "KV chunk limit exceeded" }, 400);
      const buf = await request.arrayBuffer();
      if (!buf || buf.byteLength === 0 || buf.byteLength > 16 * 1024 * 1024) {
        return json({ ok: false, error: "Invalid chunk size" }, 400);
      }
      await env.LICENSES.put(`watchit:chunk:${id}:${idx}`, buf, { expirationTtl: 7 * DAY_SEC });
      return json({ ok: true, idx, bytes: buf.byteLength, storage: "kv" });
    }

    if (request.method === "POST" && path.startsWith("/v1/admin/watchit/complete/")) {
      const body = await request.json().catch(() => ({}));
      const rec = await getLicense(env, body.key || request.headers.get("X-License-Key"));
      const devId = body.deviceId || request.headers.get("X-Device-Id");
      const check = validateRecordAccess(rec, devId, { requireDeviceId: true, requireBoundDevice: true });
      if (!check.ok) return json({ ok: false, error: check.error }, 403);
      if (!rec.admin) return json({ ok: false, error: "Admin license required." }, 403);

      const id = path.slice("/v1/admin/watchit/complete/".length).replace(/[^a-z0-9]/gi, "");
      const pendingRaw = id ? await env.LICENSES.get(`watchit:pending:${id}`) : null;
      const pending = safeJsonParse(pendingRaw, {});
      const size = Number(body.size || 0);
      const chunkCount = Number(body.chunkCount || 0);
      const chunkSize = Number(body.chunkSize || pending.chunkSize || 8 * 1024 * 1024);
      const rawTitle = String(body.title || pending.filename || "FapFeed Video").trim().slice(0, 90);
      const baseName = rawTitle.replace(/[^a-zA-Z0-9._ -]/g, "").trim() || "video";
      const filename = baseName.toLowerCase().endsWith(".mp4") ? baseName : `${baseName}.mp4`;

      if (pending.storage === "r2" && pending.uploadId && pending.r2Key && env.DIRECT_R2) {
        const sortedParts = (Array.isArray(pending.parts) ? pending.parts : []).sort((a, b) => a.partNumber - b.partNumber);
        if (sortedParts.length === 0) return json({ ok: false, error: "No uploaded parts" }, 400);
        const mpu = env.DIRECT_R2.resumeMultipartUpload(pending.r2Key, pending.uploadId);
        await mpu.complete(sortedParts);
        const meta = {
          mode: "r2",
          r2Key: pending.r2Key,
          size,
          filename,
          contentType: "video/mp4",
          isHls: false,
          createdAt: nowSec(),
        };
        await env.LICENSES.put(`watchit:${id}`, JSON.stringify(meta), { expirationTtl: 14 * DAY_SEC });
        await env.LICENSES.delete(`watchit:pending:${id}`).catch(() => null);
        const baseUrl = getPublicBaseUrl(env) || url.origin;
        return json({ ok: true, id, storage: "r2", watchUrl: `${baseUrl}/w/${id}`, downloadUrl: `${baseUrl}/w/${id}/download` });
      }

      if (!id || size <= 0 || chunkCount <= 0 || chunkCount > 65) {
        return json({ ok: false, error: "Invalid complete payload" }, 400);
      }
      const meta = {
        mode: "kv_chunks",
        size,
        chunkSize,
        chunkCount,
        filename,
        contentType: "video/mp4",
        isHls: false,
        createdAt: nowSec(),
      };
      await env.LICENSES.put(`watchit:${id}`, JSON.stringify(meta), { expirationTtl: 7 * DAY_SEC });
      await env.LICENSES.delete(`watchit:pending:${id}`).catch(() => null);
      const baseUrl = getPublicBaseUrl(env) || url.origin;
      return json({
        ok: true,
        id,
        storage: "kv",
        watchUrl: `${baseUrl}/w/${id}`,
        downloadUrl: `${baseUrl}/w/${id}/download`,
      });
    }

    if (request.method === "POST" && path === "/v1/admin/watchit") {
      const body = await request.json().catch(() => ({}));
      const rec = await getLicense(env, body.key);
      const devId = body.deviceId || request.headers.get("X-Device-Id");
      const check = validateRecordAccess(rec, devId, { requireDeviceId: true, requireBoundDevice: true });
      if (!check.ok) return json({ ok: false, error: check.error }, 403);
      if (!rec.admin) return json({ ok: false, error: "Admin license required." }, 403);

      const rawVideoUrl = String(body.videoUrl || "").trim();
      const rawPageUrl = String(body.pageUrl || "").trim().slice(0, 500);
      const rawSourceUrl = String(body.sourceUrl || "").trim().slice(0, 500);
      let parsedUrl = null;
      if (rawVideoUrl) {
        try {
          parsedUrl = new URL(rawVideoUrl);
        } catch {
          return json({ ok: false, error: "Invalid videoUrl" }, 400);
        }
        if (parsedUrl.protocol !== "https:") {
          return json({ ok: false, error: "Only https:// video URLs are supported" }, 400);
        }
        const host = parsedUrl.hostname.toLowerCase();
        if (
          host === "localhost" ||
          host.endsWith(".local") ||
          host.startsWith("127.") ||
          host.startsWith("10.") ||
          host.startsWith("192.168.") ||
          host.startsWith("169.254.") ||
          host === "::1"
        ) {
          return json({ ok: false, error: "Disallowed host" }, 400);
        }
      } else if (!rawPageUrl && !rawSourceUrl) {
        return json({ ok: false, error: "Missing videoUrl or pageUrl" }, 400);
      }

      const isHls = Boolean(parsedUrl && (parsedUrl.pathname.toLowerCase().endsWith(".m3u8") || rawVideoUrl.toLowerCase().includes(".m3u8")));
      const rawTitle = String(body.title || "FapFeed Video").trim().slice(0, 90);
      const baseName = rawTitle.replace(/[^a-zA-Z0-9._ -]/g, "").trim() || "video";
      const ext = isHls ? ".m3u8" : ".mp4";
      const filename = baseName.toLowerCase().endsWith(ext) ? baseName : `${baseName}${ext}`;
      const referer = String(body.referer || "").trim().slice(0, 300);

      const id = randomId(10);
      const baseUrl = getPublicBaseUrl(env) || url.origin;

      // Prefer VPS yt-dlp + ffmpeg download -> Seedr primary storage (with VPS backup fallback!)
      if (env.VPS_ORIGIN && env.VPS_SHARED_SECRET && (rawPageUrl || rawSourceUrl || rawVideoUrl)) {
        const vpsTarget = rawPageUrl || rawSourceUrl || rawVideoUrl;
        const seedrAuth = await getSeedrAuthHeader(env).catch(() => null);
        try {
          const vpsRes = await vpsFetch(env, "/vps/watchit/create", {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify({ id, url: vpsTarget, title: rawTitle, referer, quality: String(body.quality || "best"), seedrAuth }),
          });
          if (vpsRes.ok) {
            const vData = await vpsRes.json();
            if (vData?.ok) {
              const isSeedr = (vData.storage === "seedr" || vData.storage === "seedr_enc") && Boolean(vData.davPath);
              const vpsMeta = {
                mode: isSeedr ? "seedr_enc" : "vps_enc",
                ...(isSeedr ? { davPath: vData.davPath } : {}),
                ...(vData.encKey ? { encKey: vData.encKey, encIv: vData.encIv } : {}),
                title: vData.title || rawTitle,
                filename: vData.filename || filename,
                size: Number(vData.sizeBytes || 0),
                width: Number(vData.width || 0),
                height: Number(vData.height || 0),
                duration: Number(vData.duration || 0),
                contentType: "video/mp4",
                createdAt: nowSec(),
              };
              await env.LICENSES.put(`watchit:${id}`, JSON.stringify(vpsMeta), { expirationTtl: 7 * DAY_SEC });
              return json({
                ok: true,
                id,
                storage: vpsMeta.mode,
                sizeBytes: vpsMeta.size,
                width: vpsMeta.width,
                height: vpsMeta.height,
                duration: vpsMeta.duration,
                watchUrl: `${baseUrl}/w/${id}`,
                downloadUrl: `${baseUrl}/w/${id}/download`,
              });
            }
          }
        } catch {}
      }

      const meta = {
        mode: "remote",
        videoUrl: rawVideoUrl,
        pageUrl: rawPageUrl,
        sourceUrl: rawSourceUrl,
        referer,
        isHls,
        filename,
        contentType: isHls ? "application/vnd.apple.mpegurl" : "video/mp4",
        createdAt: nowSec(),
      };
      await env.LICENSES.put(`watchit:${id}`, JSON.stringify(meta), { expirationTtl: 7 * DAY_SEC });
      return json({
        ok: true,
        id,
        watchUrl: `${baseUrl}/w/${id}`,
        downloadUrl: `${baseUrl}/w/${id}/download`,
      });
    }

    if ((request.method === "GET" || request.method === "HEAD") && path.startsWith("/w/")) {
      const parts = path.slice(3).split("/").filter(Boolean);
      const id = (parts[0] || "").replace(/[^a-z0-9]/gi, "");
      const sub = parts[1] || "";
      if (!id) return new Response("Not found", { status: 404 });

      const metaRaw = await env.LICENSES.get(`watchit:${id}`);
      if (!metaRaw) return new Response("Video not found or removed", { status: 404 });
      const meta = JSON.parse(metaRaw);

      if (!sub) {
        if (meta.maxViews && Number(meta.views || 0) >= Number(meta.maxViews)) {
          await kvDelete(env, `watchit:${id}`);
          return new Response("<!doctype html><html><body style='background:#000;color:#f5f5f7;font-family:-apple-system,sans-serif;display:flex;align-items:center;justify-content:center;min-height:100vh;margin:0'><div><h2>Link Expired</h2><p style='color:#a1a1a6'>This Watchit link reached its maximum view limit.</p></div></body></html>", {
            status: 410,
            headers: { "Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store" },
          });
        }
        if (meta.passcode && String(url.searchParams.get("pin") || "") !== String(meta.passcode)) {
          return new Response(`<!doctype html><html><body style="background:#000;color:#f5f5f7;font-family:-apple-system,sans-serif;display:flex;align-items:center;justify-content:center;min-height:100vh;margin:0"><form method="GET" style="background:#111;border:1px solid rgba(255,255,255,0.1);padding:28px;border-radius:18px;width:300px;text-align:center"><h3 style="margin:0 0 12px">Protected Video</h3><input name="pin" type="password" placeholder="Enter PIN" autofocus style="width:100%;box-sizing:border-box;padding:12px;border-radius:10px;border:1px solid rgba(255,255,255,0.15);background:#000;color:#fff;margin-bottom:12px"/><button type="submit" style="width:100%;padding:12px;border-radius:10px;border:0;background:#ff2d55;color:#fff;font-weight:600;cursor:pointer">Unlock</button></form></body></html>`, {
            status: 200,
            headers: { "Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store" },
          });
        }
        if (meta.maxViews) {
          meta.views = Number(meta.views || 0) + 1;
          await kvPut(env, `watchit:${id}`, JSON.stringify(meta));
        }
        return new Response(renderWatchitHTML(id, meta), {
          headers: {
            "Content-Type": "text/html; charset=utf-8",
            "Cache-Control": "no-store",
          },
        });
      }

      if (sub === "seg") {
        const encodedU = url.searchParams.get("u") || "";
        let segUrl = "";
        try {
          segUrl = new TextDecoder().decode(b64UrlToUint8(encodedU));
        } catch {
          return new Response("Invalid segment", { status: 400 });
        }
        if (!segUrl.startsWith("https://")) return new Response("Invalid segment", { status: 400 });
        const segHeaders = {
          "User-Agent": WATCHIT_MOBILE_UA,
        };
        if (meta.referer) segHeaders["Referer"] = meta.referer;
        const segResp = await fetch(segUrl, { method: request.method, headers: segHeaders, redirect: "follow" });
        if (!segResp.ok && segResp.status !== 206) {
          return new Response("Segment unavailable", { status: 502 });
        }
        const sh = new Headers({
          "Content-Type": segResp.headers.get("Content-Type") || "video/mp2t",
          "Cache-Control": "private, max-age=300",
          "Access-Control-Allow-Origin": "*",
        });
        const scl = segResp.headers.get("Content-Length");
        if (scl) sh.set("Content-Length", scl);
        return new Response(request.method === "HEAD" ? null : segResp.body, { status: segResp.status, headers: sh });
      }

      if (sub !== "video" && sub !== "download") {
        return new Response("Not found", { status: 404 });
      }

      if ((meta.mode === "seedr_enc" || (meta.mode === "seedr" && meta.encKey)) && meta.davPath && env.VPS_ORIGIN && env.VPS_SHARED_SECRET) {
        const seedrAuth = await getSeedrAuthHeader(env).catch(() => null);
        if (!seedrAuth) return new Response("Seedr credentials not configured", { status: 500 });
        const fwdHeaders = {
          "X-Dav-Path": meta.davPath,
          "X-Seedr-Auth": seedrAuth,
          "X-Enc-Key": meta.encKey || "",
          "X-Enc-Iv": meta.encIv || "",
          "X-Filename": meta.filename || `${id}.mp4`,
          "X-Download": sub === "download" ? "1" : "0",
          "X-File-Size": String(meta.size || 0),
        };
        const rangeHeader = request.headers.get("Range");
        if (rangeHeader) fwdHeaders["Range"] = rangeHeader;
        const upstream = await vpsFetch(env, "/vps/watchit/seedr-stream", {
          method: request.method,
          headers: fwdHeaders,
        });
        const outHeaders = new Headers(upstream.headers);
        outHeaders.set("Access-Control-Allow-Origin", "*");
        return new Response(request.method === "HEAD" ? null : upstream.body, {
          status: upstream.status,
          headers: outHeaders,
        });
      }

      if ((meta.mode === "vps" || meta.mode === "vps_enc") && env.VPS_ORIGIN && env.VPS_SHARED_SECRET) {
        const vpsSub = sub === "download" ? "download" : "stream";
        const fwdHeaders = {};
        if (meta.encKey && meta.encIv) {
          fwdHeaders["X-Enc-Key"] = meta.encKey;
          fwdHeaders["X-Enc-Iv"] = meta.encIv;
        }
        const rangeHeader = request.headers.get("Range");
        if (rangeHeader) fwdHeaders["Range"] = rangeHeader;
        const upstream = await vpsFetch(env, `/vps/watchit/${encodeURIComponent(id)}/${vpsSub}`, {
          method: request.method,
          headers: fwdHeaders,
        });
        const outHeaders = new Headers(upstream.headers);
        outHeaders.set("Access-Control-Allow-Origin", "*");
        return new Response(request.method === "HEAD" ? null : upstream.body, {
          status: upstream.status,
          headers: outHeaders,
        });
      }

      if (meta.mode === "r2" && meta.r2Key && env.DIRECT_R2) {
        const totalSize = Number(meta.size || 0);
        const rangeHeader = request.headers.get("Range");
        const parsedRange = totalSize > 0 ? parseByteRange(rangeHeader, totalSize) : null;
        if (parsedRange?.invalid) {
          return new Response("Range Not Satisfiable", {
            status: 416,
            headers: { "Content-Range": `bytes */${totalSize}` },
          });
        }
        const isRange = Boolean(parsedRange);
        const start = isRange ? parsedRange.start : 0;
        const end = isRange ? parsedRange.end : Math.max(0, totalSize - 1);
        const outLen = totalSize > 0 ? end - start + 1 : 0;
        const disp = sub === "download" ? "attachment" : "inline";
        const safeFile = sanitizeFilename(meta.filename || "video.mp4");
        const outHeaders = new Headers({
          "Content-Type": meta.contentType || "video/mp4",
          "Accept-Ranges": "bytes",
          "Content-Disposition": `${disp}; filename="${safeFile}"`,
          "Cache-Control": "private, max-age=3600",
          "Access-Control-Allow-Origin": "*",
        });
        if (outLen > 0) outHeaders.set("Content-Length", String(outLen));
        if (isRange) outHeaders.set("Content-Range", `bytes ${start}-${end}/${totalSize}`);
        if (request.method === "HEAD") {
          return new Response(null, { status: isRange ? 206 : 200, headers: outHeaders });
        }
        const obj = await env.DIRECT_R2.get(
          meta.r2Key,
          isRange ? { range: { offset: start, length: outLen } } : undefined
        );
        if (!obj || !obj.body) return new Response("Video missing from R2", { status: 404 });
        return new Response(obj.body, { status: isRange ? 206 : 200, headers: outHeaders });
      }

      if (meta.mode === "kv_chunks" && meta.size > 0 && meta.chunkCount > 0) {
        const totalSize = Number(meta.size);
        const chunkSize = Number(meta.chunkSize || 8 * 1024 * 1024);
        const rangeHeader = request.headers.get("Range");
        const parsedRange = parseByteRange(rangeHeader, totalSize);
        if (parsedRange?.invalid) {
          return new Response("Range Not Satisfiable", {
            status: 416,
            headers: { "Content-Range": `bytes */${totalSize}` },
          });
        }
        const isRange = Boolean(parsedRange);
        const start = isRange ? parsedRange.start : 0;
        const end = isRange ? parsedRange.end : totalSize - 1;
        const outLen = end - start + 1;
        const disp = sub === "download" ? "attachment" : "inline";
        const safeFile = sanitizeFilename(meta.filename || "video.mp4");
        const outHeaders = new Headers({
          "Content-Type": meta.contentType || "video/mp4",
          "Accept-Ranges": "bytes",
          "Content-Length": String(outLen),
          "Content-Disposition": `${disp}; filename="${safeFile}"`,
          "Cache-Control": "private, max-age=3600",
          "Access-Control-Allow-Origin": "*",
        });
        if (isRange) {
          outHeaders.set("Content-Range", `bytes ${start}-${end}/${totalSize}`);
        }
        if (request.method === "HEAD") {
          return new Response(null, { status: isRange ? 206 : 200, headers: outHeaders });
        }

        const firstChunk = Math.floor(start / chunkSize);
        const lastChunk = Math.floor(end / chunkSize);
        let curChunk = firstChunk;
        const bodyStream = new ReadableStream({
          async pull(controller) {
            if (curChunk > lastChunk) {
              controller.close();
              return;
            }
            const idx = curChunk++;
            const rawBuf = await env.LICENSES.get(`watchit:chunk:${id}:${idx}`, "arrayBuffer");
            if (!rawBuf) {
              controller.error(new Error("Missing chunk " + idx));
              return;
            }
            const chunkOffset = idx * chunkSize;
            const sliceStart = Math.max(0, start - chunkOffset);
            const sliceEnd = Math.min(rawBuf.byteLength, end - chunkOffset + 1);
            if (sliceEnd > sliceStart) {
              controller.enqueue(new Uint8Array(rawBuf, sliceStart, sliceEnd - sliceStart));
            }
          },
        });
        return new Response(bodyStream, { status: isRange ? 206 : 200, headers: outHeaders });
      }

      let upstream;
      let resolvedTargetUrl = meta.videoUrl || "";
      let resolvedIsHls = Boolean(meta.isHls);
      if (meta.mode === "remote") {
        const rangeHeader = request.headers.get("Range");
        const fetchWithHeaders = async (targetUrl, ref) => {
          const reqHeaders = {
            "User-Agent": WATCHIT_MOBILE_UA,
            Accept: "*/*",
          };
          if (ref) reqHeaders["Referer"] = ref;
          if (rangeHeader) reqHeaders["Range"] = rangeHeader;
          return fetch(targetUrl, {
            method: request.method,
            headers: reqHeaders,
            redirect: "follow",
          });
        };

        const hasSourcePage = Boolean(meta.pageUrl || meta.sourceUrl);
        const likelyIpLocked =
          !resolvedTargetUrl ||
          /[?&]ip=/i.test(resolvedTargetUrl) ||
          /(phncdn\.com|xhcdn\.com|sb-cd\.com|eporner\.com|xvideos-cdn\.com)/i.test(resolvedTargetUrl);

        let cached = watchitResolveCache.get(id);
        if (cached && Date.now() - cached.at > 12 * 60 * 1000) {
          watchitResolveCache.delete(id);
          cached = null;
        }

        if (hasSourcePage && likelyIpLocked) {
          if (!cached) {
            const fresh = await resolveWatchitRemoteMedia(meta);
            if (fresh?.url) {
              cached = { ...fresh, at: Date.now() };
              watchitResolveCache.set(id, cached);
            }
          }
          if (cached?.url) {
            resolvedTargetUrl = cached.url;
            resolvedIsHls = Boolean(cached.isHls);
            upstream = await fetchWithHeaders(cached.url, cached.referer || meta.referer);
            if (!upstream.ok && upstream.status !== 206) {
              // PoP IP changed or token expired: re-resolve fresh on this isolate's IP and retry once
              watchitResolveCache.delete(id);
              const fresh = await resolveWatchitRemoteMedia(meta);
              if (fresh?.url) {
                watchitResolveCache.set(id, { ...fresh, at: Date.now() });
                resolvedTargetUrl = fresh.url;
                resolvedIsHls = Boolean(fresh.isHls);
                upstream = await fetchWithHeaders(fresh.url, fresh.referer || meta.referer);
              }
            }
          }
        }

        if (!upstream && resolvedTargetUrl) {
          upstream = await fetchWithHeaders(resolvedTargetUrl, meta.referer);
          if ((!upstream.ok && upstream.status !== 206) && hasSourcePage) {
            const fresh = await resolveWatchitRemoteMedia(meta);
            if (fresh?.url) {
              watchitResolveCache.set(id, { ...fresh, at: Date.now() });
              resolvedTargetUrl = fresh.url;
              resolvedIsHls = Boolean(fresh.isHls);
              upstream = await fetchWithHeaders(fresh.url, fresh.referer || meta.referer);
            }
          }
        }

        if (!upstream || (!upstream.ok && upstream.status !== 206)) {
          return new Response("Video link expired or unavailable", {
            status: upstream && (upstream.status === 404 || upstream.status === 410) ? 410 : 502,
          });
        }

        // If serving an HLS playlist (.m3u8), rewrite segment/variant URLs to proxy through /w/<id>/seg
        const ct = (upstream.headers.get("Content-Type") || "").toLowerCase();
        if (resolvedIsHls || ct.includes("mpegurl") || resolvedTargetUrl.toLowerCase().includes(".m3u8")) {
          const text = await upstream.text();
          const baseObj = new URL(resolvedTargetUrl);
          const rewritten = text
            .split(/\r?\n/)
            .map((line) => {
              const trimmed = line.trim();
              if (!trimmed || trimmed.startsWith("#")) return line;
              try {
                const abs = new URL(trimmed, baseObj).toString();
                const b64 = uint8ToB64Url(new TextEncoder().encode(abs));
                return `/w/${id}/seg?u=${b64}`;
              } catch {
                return line;
              }
            })
            .join("\n");
          return new Response(request.method === "HEAD" ? null : rewritten, {
            status: 200,
            headers: {
              "Content-Type": "application/vnd.apple.mpegurl",
              "Cache-Control": "private, no-store",
              "Access-Control-Allow-Origin": "*",
            },
          });
        }
      } else {
        const auth = await getSeedrAuthHeader(env);
        if (!auth) return new Response("Seedr credentials not configured", { status: 500 });

        const encodedPath = meta.davPath
          .split("/")
          .filter(Boolean)
          .map((s) => encodeURIComponent(s))
          .join("/");
        const seedrUrl = `${SEEDR_DAV_BASE}/${encodedPath}`;
        const reqHeaders = { Authorization: auth };
        const rangeHeader = request.headers.get("Range");
        if (rangeHeader) reqHeaders["Range"] = rangeHeader;

        upstream = await fetch(seedrUrl, {
          method: request.method,
          headers: reqHeaders,
        });
        if (!upstream.ok && upstream.status !== 206) {
          return new Response("Video unavailable on Seedr", { status: upstream.status === 404 ? 404 : 502 });
        }
      }

      const disp = sub === "download" ? "attachment" : "inline";
      const safeFile = sanitizeFilename(meta.filename);
      const outHeaders = new Headers({
        "Content-Type": meta.contentType || upstream.headers.get("Content-Type") || "video/mp4",
        "Accept-Ranges": "bytes",
        "Content-Disposition": `${disp}; filename="${safeFile}"`,
        "Cache-Control": "private, max-age=300",
        "Access-Control-Allow-Origin": "*",
      });
      const cl = upstream.headers.get("Content-Length");
      if (cl) outHeaders.set("Content-Length", cl);
      const cr = upstream.headers.get("Content-Range");
      if (cr) outHeaders.set("Content-Range", cr);

      return new Response(request.method === "HEAD" ? null : upstream.body, {
        status: upstream.status,
        headers: outHeaders,
      });
    }

    // 9. XVideos MP4 Proxy + DirectIG Drop Redirector
    if ((request.method === "GET" || request.method === "HEAD") && path.startsWith("/xv/")) {
      const id = (path.slice(4).split("/")[0] || "").replace(/[^a-z0-9]/gi, "");
      const raw = id ? await env.LICENSES.get(`xv:${id}`) : null;
      if (!raw) return new Response("Not found or expired", { status: 404 });
      const info = JSON.parse(raw);
      const reqHeaders = {
        "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1",
        Referer: "https://www.xvideos.com/",
      };
      const range = request.headers.get("Range");
      if (range) reqHeaders["Range"] = range;
      const upstream = await fetch(info.mp4Url, { method: request.method, headers: reqHeaders });
      if (!upstream.ok && upstream.status !== 206) {
        return new Response("Upstream video link expired or unavailable", { status: upstream.status === 404 || upstream.status === 410 ? 410 : 502 });
      }
      const outHeaders = new Headers({
        "Content-Type": "video/mp4",
        "Accept-Ranges": "bytes",
        "Content-Disposition": `inline; filename="xvideos_${id}.mp4"`,
        "Access-Control-Allow-Origin": "*",
      });
      for (const h of ["content-length", "content-range"]) {
        const v = upstream.headers.get(h);
        if (v) outHeaders.set(h, v);
      }
      return new Response(request.method === "HEAD" ? null : upstream.body, {
        status: upstream.status,
        headers: outHeaders,
      });
    }

    if (request.method === "GET" && path.startsWith("/v1/igdrop/")) {
      const id = path.slice("/v1/igdrop/".length).replace(/[^a-z0-9]/gi, "");
      const raw = id ? await env.LICENSES.get(`igdrop:${id}`) : null;
      if (!raw) return json({ error: "Not found or expired" }, 404);
      return json(JSON.parse(raw));
    }

    if (request.method === "GET" && path.startsWith("/ig/")) {
      const id = path.slice(4).replace(/[^a-z0-9]/gi, "");
      const deepLink = `tinytiny://directig/${id}`;
      return new Response(
        `<!DOCTYPE html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Open FapFeed</title><meta http-equiv="refresh" content="0;url=${deepLink}"><style>body{margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;background:#070306;color:#fff;font-family:-apple-system,sans-serif;text-align:center;padding:24px;}a{display:inline-block;margin-top:16px;padding:14px 24px;border-radius:999px;background:#f73677;color:#fff;font-weight:700;text-decoration:none;}</style></head><body><div><h2>Send MP4 to Instagram</h2><p>Opening FapFeed IG DM/Group Picker...</p><a href="${deepLink}">Open in FapFeed</a></div><script>location.href="${deepLink}";</script></body></html>`,
        { headers: { "Content-Type": "text/html; charset=utf-8" } }
      );
    }

    if (request.method === "GET" && path.startsWith("/g/")) {
      const id = path.slice(3).replace(/[^a-zA-Z0-9_-]/g, "");
      if (!id || !env.VPS_ORIGIN || !env.VPS_SHARED_SECRET) return new Response("Expired or not found", { status: 404 });
      const up = await vpsFetch(env, `/vps/gallery/${encodeURIComponent(id)}`);
      if (!up.ok) return new Response("Gallery expired or not found", { status: 404 });
      const data = await up.json().catch(() => null);
      const gal = data?.gallery;
      if (!gal) return new Response("Not found", { status: 404 });
      const esc = (s) => String(s || "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
      const cards = (gal.items || []).map((it) => {
        const media = it.mediaType === "video"
          ? `<video controls playsinline preload="metadata" poster="${esc(it.thumbUrl)}" src="${esc(it.url)}" style="width:100%;max-height:75vh;border-radius:14px;background:#000"></video>`
          : `<img src="${esc(it.url)}" loading="lazy" style="width:100%;border-radius:14px;display:block">`;
        return `<div style="background:#111;border:1px solid rgba(255,255,255,0.08);border-radius:18px;padding:12px;margin-bottom:16px">${media}<div style="margin-top:8px;font-size:12px;color:#a1a1a6">${esc(it.source?.toUpperCase())} · ${esc(it.title)}</div></div>`;
      }).join("");
      return new Response(
        `<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><meta name="robots" content="noindex,nofollow"><title>Private Drop</title></head><body style="margin:0;background:#000;color:#f5f5f7;font-family:-apple-system,BlinkMacSystemFont,sans-serif;padding:16px;max-width:560px;margin-inline:auto"><h2 style="font-size:18px;margin:4px 0 14px">${esc((gal.tags || []).map((t) => "#" + t).join(" "))}</h2>${cards}</body></html>`,
        { headers: { "Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store" } }
      );
    }

    if (path === "/v1/admin/ig-bot" || path === "/v1/admin/ig-bot/test") {
      const dashAdmin = await requireAdminDashboardKey(request, env);
      const licHeader = request.headers.get("X-License-Key") || "";
      const licRec = licHeader ? await getLicense(env, licHeader) : null;
      const isAuth = Boolean(dashAdmin) || isAdminApiAuthorized(request, env) || Boolean(licRec && licRec.isAdmin && !licRec.revoked);
      if (!isAuth) return json({ ok: false, error: "unauthorized" }, 403);

      const loadStored = async () => {
        const raw = await kvGet(env, "config:ig_bot");
        try { return raw ? JSON.parse(raw) : {}; } catch { return {}; }
      };
      const mask = (s) => (s && s.length > 4 ? `••••${s.slice(-4)}` : (s ? "••••" : ""));

      if (request.method === "GET" && path === "/v1/admin/ig-bot") {
        const cfg = await loadStored();
        let vpsStatus = { running: false, enabled: Boolean(cfg.enabled) };
        if (env.VPS_ORIGIN && env.VPS_SHARED_SECRET) {
          const sr = await vpsFetch(env, "/vps/ig-bot/status").catch(() => null);
          if (sr && sr.ok) {
            const sj = await sr.json().catch(() => null);
            if (sj?.status) vpsStatus = sj.status;
          }
        }
        return json({
          ok: true,
          config: {
            enabled: Boolean(cfg.enabled),
            deliveryMode: cfg.deliveryMode === "link" ? "link" : "direct",
            commandPrefix: cfg.commandPrefix || "!goon",
            resultsPerCommand: Number(cfg.resultsPerCommand || 5),
            cooldownSec: Number(cfg.cooldownSec || 30),
            pollIntervalSec: Number(cfg.pollIntervalSec || 12),
            sources: { x: cfg.sources?.x !== false, rule34: cfg.sources?.rule34 !== false },
            ig: { username: cfg.ig?.username || "", hasPassword: Boolean(cfg.ig?.password), passwordMasked: mask(cfg.ig?.password) },
            x: { hasAuth: Boolean(cfg.x?.authToken && cfg.x?.ct0), authMasked: mask(cfg.x?.authToken), ct0Masked: mask(cfg.x?.ct0) },
            rule34: { userId: cfg.rule34?.userId || "", hasApiKey: Boolean(cfg.rule34?.apiKey), apiKeyMasked: mask(cfg.rule34?.apiKey) },
          },
          status: vpsStatus,
        });
      }

      if (request.method === "POST" && path === "/v1/admin/ig-bot") {
        const body = await request.json().catch(() => ({}));
        const cur = await loadStored();
        const next = {
          enabled: body.enabled !== undefined ? Boolean(body.enabled) : Boolean(cur.enabled),
          deliveryMode: body.deliveryMode === "link" ? "link" : (body.deliveryMode === "direct" ? "direct" : (cur.deliveryMode || "direct")),
          commandPrefix: String(body.commandPrefix || cur.commandPrefix || "!goon").trim() || "!goon",
          resultsPerCommand: Math.min(Math.max(Number(body.resultsPerCommand ?? cur.resultsPerCommand ?? 5) || 5, 1), 8),
          cooldownSec: Math.min(Math.max(Number(body.cooldownSec ?? cur.cooldownSec ?? 30) || 30, 5), 300),
          pollIntervalSec: Math.min(Math.max(Number(body.pollIntervalSec ?? cur.pollIntervalSec ?? 12) || 12, 6), 60),
          sources: {
            x: body.sources?.x !== undefined ? Boolean(body.sources.x) : (cur.sources?.x !== false),
            rule34: body.sources?.rule34 !== undefined ? Boolean(body.sources.rule34) : (cur.sources?.rule34 !== false),
          },
          ig: {
            username: body.ig?.username !== undefined ? String(body.ig.username).replace(/^@/, "").trim() : (cur.ig?.username || ""),
            password: (body.ig?.password && String(body.ig.password).trim()) ? String(body.ig.password).trim() : (cur.ig?.password || ""),
          },
          x: {
            authToken: (body.x?.authToken && String(body.x.authToken).trim()) ? String(body.x.authToken).trim() : (cur.x?.authToken || ""),
            ct0: (body.x?.ct0 && String(body.x.ct0).trim()) ? String(body.x.ct0).trim() : (cur.x?.ct0 || ""),
          },
          rule34: {
            userId: body.rule34?.userId !== undefined ? String(body.rule34.userId).trim() : (cur.rule34?.userId || ""),
            apiKey: (body.rule34?.apiKey && String(body.rule34.apiKey).trim()) ? String(body.rule34.apiKey).trim() : (cur.rule34?.apiKey || ""),
          },
          updatedAt: Math.floor(Date.now() / 1000),
        };
        await kvPut(env, "config:ig_bot", JSON.stringify(next));
        let vpsStatus = null;
        if (env.VPS_ORIGIN && env.VPS_SHARED_SECRET) {
          const sr = await vpsFetch(env, "/vps/ig-bot/config", {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify(next),
          }).catch(() => null);
          if (sr && sr.ok) {
            const sj = await sr.json().catch(() => null);
            vpsStatus = sj?.status || null;
          }
        }
        return json({ ok: true, status: vpsStatus });
      }

      if (request.method === "POST" && path === "/v1/admin/ig-bot/test") {
        if (!env.VPS_ORIGIN || !env.VPS_SHARED_SECRET) return json({ ok: false, error: "vps_not_configured" }, 503);
        const body = await request.json().catch(() => ({}));
        const cur = await loadStored();
        // Ensure VPS has latest creds before dry-run test
        await vpsFetch(env, "/vps/ig-bot/config", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify(cur),
        }).catch(() => null);
        const up = await vpsFetch(env, "/vps/ig-bot/test", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ command: body.command || "!goon #nsfw", count: Number(cur.resultsPerCommand || 5) }),
        });
        return new Response(up.body, { status: up.status, headers: { "Content-Type": "application/json", "Access-Control-Allow-Origin": "*" } });
      }
    }

    if (request.method === "POST" && path === "/v1/admin/deliver-builds") {
      if (!isAdminApiAuthorized(request, env)) {
        return json({ ok: false, error: "unauthorized" }, 403);
      }
      if (!env.TELEGRAM_BOT_TOKEN || !env.ADMIN_USER_ID) {
        return json({ ok: false, error: "telegram_not_configured" }, 500);
      }
      const rl = await env.LICENSES.get("builds:deliver_rl");
      if (rl) return json({ ok: false, error: "rate_limited" }, 429);
      await env.LICENSES.put("builds:deliver_rl", "1", { expirationTtl: 60 });
      const res = await sendLatestBuildsToTelegram(env, env.ADMIN_USER_ID);
      return json({ ok: Boolean(res.apk?.ok && res.ipa?.ok), ...res });
    }

    // VPS Media & Cached Scraper Proxy Routes (HTTPS edge -> private VPS)
    if ((request.method === "GET" || request.method === "HEAD") && path === "/v1/media/webm2mp4") {
      if (!env.VPS_ORIGIN || !env.VPS_SHARED_SECRET) return json({ ok: false, error: "vps_not_configured" }, 503);
      const target = url.searchParams.get("url") || "";
      if (!target) return json({ ok: false, error: "missing_url" }, 400);
      const fwdHeaders = {};
      const rangeHeader = request.headers.get("Range");
      if (rangeHeader) fwdHeaders["Range"] = rangeHeader;
      const upstream = await vpsFetch(env, `/vps/transcode/webm?url=${encodeURIComponent(target)}`, {
        method: request.method,
        headers: fwdHeaders,
      });
      const outHeaders = new Headers(upstream.headers);
      outHeaders.set("Access-Control-Allow-Origin", "*");
      return new Response(request.method === "HEAD" ? null : upstream.body, { status: upstream.status, headers: outHeaders });
    }

    if (request.method === "GET" && path === "/v1/media/thumb") {
      if (!env.VPS_ORIGIN || !env.VPS_SHARED_SECRET) return json({ ok: false, error: "vps_not_configured" }, 503);
      const target = url.searchParams.get("url") || "";
      const w = url.searchParams.get("w") || "420";
      if (!target) return json({ ok: false, error: "missing_url" }, 400);
      const upstream = await vpsFetch(env, `/vps/thumb?url=${encodeURIComponent(target)}&w=${encodeURIComponent(w)}`);
      const outHeaders = new Headers(upstream.headers);
      outHeaders.set("Access-Control-Allow-Origin", "*");
      return new Response(upstream.body, { status: upstream.status, headers: outHeaders });
    }

    if (request.method === "GET" && path === "/v1/media/remux-hls") {
      if (!env.VPS_ORIGIN || !env.VPS_SHARED_SECRET) return json({ ok: false, error: "vps_not_configured" }, 503);
      const target = url.searchParams.get("url") || "";
      if (!target) return json({ ok: false, error: "missing_url" }, 400);
      const ref = url.searchParams.get("referer") || "";
      const upstream = await vpsFetch(env, `/vps/remux/hls?url=${encodeURIComponent(target)}${ref ? `&referer=${encodeURIComponent(ref)}` : ""}`);
      const outHeaders = new Headers(upstream.headers);
      outHeaders.set("Access-Control-Allow-Origin", "*");
      return new Response(upstream.body, { status: upstream.status, headers: outHeaders });
    }

    // AltStore / SideStore Auto-Update Source JSON + App Latest Metadata
    if (request.method === "GET" && path === "/apps.json") {
      const ver = "1.7.3";
      return json({
        name: "FapFeed Official",
        identifier: "com.bella.tinytiny.source",
        apps: [
          {
            name: "FapFeed",
            bundleIdentifier: "com.tinytiny.calc",
            developerName: "FapFeed",
            localizedDescription: "Private multi-source media feed with algorithm studio, Watchit, and encrypted vault.",
            iconURL: "https://raw.githubusercontent.com/aokifrlol-maker/TinyTiny/main/FapFeed/Assets.xcassets/AppIcon.appiconset/icon.png",
            tintColor: "F43F73",
            versions: [
              {
                version: ver,
                date: new Date().toISOString().slice(0, 10),
                localizedDescription: "Latest FapFeed iOS release.",
                downloadURL: "https://github.com/aokifrlol-maker/TinyTiny/releases/download/latest/FapFeed.ipa",
                size: 3200000,
              },
            ],
          },
        ],
      });
    }

    if (request.method === "GET" && path === "/v1/app/latest") {
      const cfg = await getRemoteConfig(env);
      return json({
        ok: true,
        latestVersion: "2.3.0",
        minVersion: cfg.minVersion || null,
        releaseNotes: "Pixiv & FANBOX fixed, instant <1s feed loading, R34Video WARP resolver, Following platform filter bar, Rule34 Follow button, & Instagram !goon Auto-Responder Bot.",
        apkUrl: "https://github.com/aokifrlol-maker/TinyTiny/releases/download/latest/FapFeed.apk",
        ipaUrl: "https://github.com/aokifrlol-maker/TinyTiny/releases/download/latest/FapFeed.ipa",
        altstoreSourceUrl: `${getPublicBaseUrl(env) || url.origin}/apps.json`,
      });
    }

    if (request.method === "GET" && path === "/v1/feed/reddit") {
      if (!env.VPS_ORIGIN || !env.VPS_SHARED_SECRET) return json({ ok: false, error: "vps_not_configured" }, 503);
      const upstream = await vpsFetch(env, `/vps/cache/reddit${url.search}`);
      const outHeaders = new Headers(upstream.headers);
      outHeaders.set("Access-Control-Allow-Origin", "*");
      return new Response(upstream.body, { status: upstream.status, headers: outHeaders });
    }

    if (request.method === "GET" && path === "/v1/feed/eporner") {
      if (!env.VPS_ORIGIN || !env.VPS_SHARED_SECRET) return json({ ok: false, error: "vps_not_configured" }, 503);
      const upstream = await vpsFetch(env, `/vps/cache/eporner${url.search}`);
      const outHeaders = new Headers(upstream.headers);
      outHeaders.set("Access-Control-Allow-Origin", "*");
      return new Response(upstream.body, { status: upstream.status, headers: outHeaders });
    }

    if (request.method === "POST" && path === "/v1/feed/x-user") {
      if (!env.VPS_ORIGIN || !env.VPS_SHARED_SECRET) return json({ ok: false, error: "vps_not_configured" }, 503);
      const rawBody = await request.text();
      const upstream = await vpsFetch(env, "/vps/x/user-media", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: rawBody,
      });
      const outHeaders = new Headers(upstream.headers);
      outHeaders.set("Access-Control-Allow-Origin", "*");
      return new Response(upstream.body, { status: upstream.status, headers: outHeaders });
    }

    if (request.method === "POST" && path === "/v1/feed/x") {
      if (!env.VPS_ORIGIN || !env.VPS_SHARED_SECRET) return json({ ok: false, error: "vps_not_configured" }, 503);
      const rawBody = await request.text();
      const upstream = await vpsFetch(env, "/vps/x/feed", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: rawBody,
      });
      const outHeaders = new Headers(upstream.headers);
      outHeaders.set("Access-Control-Allow-Origin", "*");
      return new Response(upstream.body, { status: upstream.status, headers: outHeaders });
    }

    if (request.method === "POST" && path === "/v1/feed/ig") {
      if (!env.VPS_ORIGIN || !env.VPS_SHARED_SECRET) return json({ ok: false, error: "vps_not_configured" }, 503);
      const rawBody = await request.text();
      const upstream = await vpsFetch(env, "/vps/ig/feed", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: rawBody,
      });
      const outHeaders = new Headers(upstream.headers);
      outHeaders.set("Access-Control-Allow-Origin", "*");
      return new Response(upstream.body, { status: upstream.status, headers: outHeaders });
    }

    if (request.method === "POST" && path === "/v1/feed/pixiv") {
      if (!env.VPS_ORIGIN || !env.VPS_SHARED_SECRET) return json({ ok: false, error: "vps_not_configured" }, 503);
      const rawBody = await request.text();
      const upstream = await vpsFetch(env, "/vps/pixiv/feed", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: rawBody,
      });
      const outHeaders = new Headers(upstream.headers);
      outHeaders.set("Access-Control-Allow-Origin", "*");
      return new Response(upstream.body, { status: upstream.status, headers: outHeaders });
    }

    if (request.method === "GET" && path === "/v1/pixiv/ugoira") {
      if (!env.VPS_ORIGIN || !env.VPS_SHARED_SECRET) return json({ ok: false, error: "vps_not_configured" }, 503);
      const fwd = {};
      if (request.headers.get("Range")) fwd["Range"] = request.headers.get("Range");
      if (request.headers.get("X-Pixiv-Session")) fwd["X-Pixiv-Session"] = request.headers.get("X-Pixiv-Session");
      const upstream = await vpsFetch(env, `/vps/pixiv/ugoira${url.search}`, { headers: fwd });
      const outHeaders = new Headers(upstream.headers);
      outHeaders.set("Access-Control-Allow-Origin", "*");
      return new Response(upstream.body, { status: upstream.status, headers: outHeaders });
    }

    if (request.method === "POST" && path === "/v1/feed/fanbox") {
      if (!env.VPS_ORIGIN || !env.VPS_SHARED_SECRET) return json({ ok: false, error: "vps_not_configured" }, 503);
      const rawBody = await request.text();
      const upstream = await vpsFetch(env, "/vps/fanbox/feed", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: rawBody,
      });
      const outHeaders = new Headers(upstream.headers);
      outHeaders.set("Access-Control-Allow-Origin", "*");
      return new Response(upstream.body, { status: upstream.status, headers: outHeaders });
    }

    if (request.method === "GET" && path === "/v1/media/reddit-mux") {
      if (!env.VPS_ORIGIN || !env.VPS_SHARED_SECRET) return json({ ok: false, error: "vps_not_configured" }, 503);
      const fwdHeaders = {};
      const range = request.headers.get("Range");
      if (range) fwdHeaders["Range"] = range;
      const upstream = await vpsFetch(env, `/vps/reddit/mux${url.search}`, { headers: fwdHeaders });
      const outHeaders = new Headers(upstream.headers);
      outHeaders.set("Access-Control-Allow-Origin", "*");
      return new Response(upstream.body, { status: upstream.status, headers: outHeaders });
    }

    if (request.method === "GET" && path === "/v1/ai/status") {
      if (!env.VPS_ORIGIN || !env.VPS_SHARED_SECRET) return json({ ok: false, error: "vps_not_configured" }, 503);
      const upstream = await vpsFetch(env, "/vps/ai/status");
      const outHeaders = new Headers(upstream.headers);
      outHeaders.set("Access-Control-Allow-Origin", "*");
      return new Response(upstream.body, { status: upstream.status, headers: outHeaders });
    }

    if (request.method === "POST" && path === "/v1/ai/rank") {
      if (!env.VPS_ORIGIN || !env.VPS_SHARED_SECRET) return json({ ok: false, error: "vps_not_configured" }, 503);
      const rawBody = await request.text();
      const upstream = await vpsFetch(env, "/vps/ai/rank", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: rawBody,
      });
      const outHeaders = new Headers(upstream.headers);
      outHeaders.set("Access-Control-Allow-Origin", "*");
      return new Response(upstream.body, { status: upstream.status, headers: outHeaders });
    }

    if (request.method === "POST" && path === "/v1/media/resolve") {
      if (!env.VPS_ORIGIN || !env.VPS_SHARED_SECRET) return json({ ok: false, error: "vps_not_configured" }, 503);
      const rawBody = await request.text();
      const upstream = await vpsFetch(env, "/vps/media/resolve", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: rawBody,
      });
      const outHeaders = new Headers(upstream.headers);
      outHeaders.set("Access-Control-Allow-Origin", "*");
      return new Response(upstream.body, { status: upstream.status, headers: outHeaders });
    }

    if (request.method === "GET" && path === "/v1/media/proxy-test") {
      if (!env.VPS_ORIGIN || !env.VPS_SHARED_SECRET) return json({ ok: false, error: "vps_not_configured" }, 503);
      const upstream = await vpsFetch(env, "/vps/media/proxy-test");
      const outHeaders = new Headers(upstream.headers);
      outHeaders.set("Access-Control-Allow-Origin", "*");
      return new Response(upstream.body, { status: upstream.status, headers: outHeaders });
    }

    // Phase 10: Encrypted Cloud Vault Sync (License-Authenticated, AES-256-CTR in Seedr/VPS, Keys in D1)
    if (path.startsWith("/v1/vault/")) {
      const licKey = String(request.headers.get("X-License-Key") || url.searchParams.get("key") || "").trim().toUpperCase();
      const licRec = licKey ? await getLicense(env, licKey) : null;
      if (!licRec || licRec.revoked) return json({ ok: false, error: "unauthorized_license" }, 401);
      const vaultKey = `vault:list:${licRec.key}`;
      const listRaw = await kvGet(env, vaultKey);
      const items = listRaw ? (JSON.parse(listRaw) || []) : [];

      if (request.method === "GET" && path === "/v1/vault/list") {
        return json({
          ok: true,
          items: items.map((it) => ({
            id: it.id,
            title: it.title || "Saved Video",
            sizeBytes: it.sizeBytes || 0,
            storage: it.storage || "vps",
            createdAt: it.createdAt || 0,
            streamUrl: `${getPublicBaseUrl(env) || url.origin}/v1/vault/stream/${encodeURIComponent(it.id)}?key=${encodeURIComponent(licRec.key)}`,
          })),
        });
      }

      if (request.method === "POST" && path === "/v1/vault/upload") {
        if (!env.VPS_ORIGIN || !env.VPS_SHARED_SECRET) return json({ ok: false, error: "vps_not_configured" }, 503);
        const seedr = await getEffectiveSeedrCreds(env);
        const title = String(request.headers.get("X-Vault-Title") || url.searchParams.get("title") || "Saved Video").slice(0, 120);
        const vaultId = String(request.headers.get("X-Vault-Id") || `v${Date.now().toString(36)}`).replace(/[^a-zA-Z0-9_-]/g, "");
        const hdrs = { "X-Vault-Id": vaultId, "Content-Type": "application/octet-stream" };
        if (seedr.user && seedr.pass) {
          hdrs["X-Seedr-User"] = seedr.user;
          hdrs["X-Seedr-Pass"] = seedr.pass;
        }
        const upstream = await vpsFetch(env, "/vps/vault/upload", { method: "POST", headers: hdrs, body: request.body });
        const out = await upstream.json().catch(() => ({ ok: false, error: "upload_failed" }));
        if (!out.ok) return json(out, upstream.status || 502);
        const filtered = items.filter((it) => it.id !== out.id);
        filtered.unshift({
          id: out.id,
          title,
          sizeBytes: out.sizeBytes,
          keyHex: out.keyHex,
          ivHex: out.ivHex,
          storage: out.storage,
          seedrPath: out.seedrPath,
          createdAt: Math.floor(Date.now() / 1000),
        });
        await kvPut(env, vaultKey, JSON.stringify(filtered.slice(0, 200)));
        return json({ ok: true, id: out.id, sizeBytes: out.sizeBytes, storage: out.storage });
      }

      if (request.method === "GET" && path.startsWith("/v1/vault/stream/")) {
        const id = path.slice("/v1/vault/stream/".length).replace(/[^a-zA-Z0-9_-]/g, "");
        const item = items.find((it) => it.id === id);
        if (!item) return json({ ok: false, error: "not_found" }, 404);
        const seedr = await getEffectiveSeedrCreds(env);
        const qs = new URLSearchParams({
          id: item.id,
          storage: item.storage || "vps",
          seedrPath: item.seedrPath || `/Vault/${item.id}.ttenc`,
          keyHex: item.keyHex,
          ivHex: item.ivHex,
          sizeBytes: String(item.sizeBytes || 0),
        });
        const fwd = {};
        if (request.headers.get("Range")) fwd["Range"] = request.headers.get("Range");
        if (seedr.user && seedr.pass) {
          fwd["X-Seedr-User"] = seedr.user;
          fwd["X-Seedr-Pass"] = seedr.pass;
        }
        const upstream = await vpsFetch(env, `/vps/vault/stream?${qs.toString()}`, { headers: fwd });
        const outHeaders = new Headers(upstream.headers);
        outHeaders.set("Access-Control-Allow-Origin", "*");
        return new Response(upstream.body, { status: upstream.status, headers: outHeaders });
      }

      if (request.method === "DELETE" && path.startsWith("/v1/vault/delete/")) {
        const id = path.slice("/v1/vault/delete/".length).replace(/[^a-zA-Z0-9_-]/g, "");
        const item = items.find((it) => it.id === id);
        const seedr = await getEffectiveSeedrCreds(env);
        const hdrs = {};
        if (seedr.user && seedr.pass) {
          hdrs["X-Seedr-User"] = seedr.user;
          hdrs["X-Seedr-Pass"] = seedr.pass;
        }
        await vpsFetch(env, `/vps/vault/${encodeURIComponent(id)}?seedrPath=${encodeURIComponent(item?.seedrPath || `/Vault/${id}.ttenc`)}`, { method: "DELETE", headers: hdrs }).catch(() => {});
        await kvPut(env, vaultKey, JSON.stringify(items.filter((it) => it.id !== id)));
        return json({ ok: true });
      }
    }

    if (request.method === "GET" && (path === "/v1/media/faststart" || path === "/v1/media/proxy")) {
      if (!env.VPS_ORIGIN || !env.VPS_SHARED_SECRET) return json({ ok: false, error: "vps_not_configured" }, 503);
      const fwdHeaders = {};
      const range = request.headers.get("Range");
      if (range) fwdHeaders["Range"] = range;
      const vpsPath = path === "/v1/media/faststart" ? "/vps/media/faststart" : "/vps/media/proxy";
      const upstream = await vpsFetch(env, `${vpsPath}${url.search}`, { headers: fwdHeaders });
      const outHeaders = new Headers(upstream.headers);
      outHeaders.set("Access-Control-Allow-Origin", "*");
      return new Response(upstream.body, { status: upstream.status, headers: outHeaders });
    }

    if (request.method === "GET" && (path === "/v1/media/sprite" || path === "/v1/media/cover")) {
      if (!env.VPS_ORIGIN || !env.VPS_SHARED_SECRET) return json({ ok: false, error: "vps_not_configured" }, 503);
      const vpsPath = path === "/v1/media/sprite" ? "/vps/media/sprite" : "/vps/media/cover";
      const upstream = await vpsFetch(env, `${vpsPath}${url.search}`);
      const outHeaders = new Headers(upstream.headers);
      outHeaders.set("Access-Control-Allow-Origin", "*");
      return new Response(upstream.body, { status: upstream.status, headers: outHeaders });
    }

    if (request.method === "GET" && path === "/v1/search/all") {
      if (!env.VPS_ORIGIN || !env.VPS_SHARED_SECRET) return json({ ok: false, error: "vps_not_configured" }, 503);
      const upstream = await vpsFetch(env, `/vps/search/all${url.search}`);
      const outHeaders = new Headers(upstream.headers);
      outHeaders.set("Access-Control-Allow-Origin", "*");
      return new Response(upstream.body, { status: upstream.status, headers: outHeaders });
    }

    if (request.method === "GET" && path === "/v1/health/sources") {
      if (!env.VPS_ORIGIN || !env.VPS_SHARED_SECRET) return json({ ok: false, error: "vps_not_configured" }, 503);
      const upstream = await vpsFetch(env, "/vps/health/sources");
      const outHeaders = new Headers(upstream.headers);
      outHeaders.set("Access-Control-Allow-Origin", "*");
      return new Response(upstream.body, { status: upstream.status, headers: outHeaders });
    }

    if (request.method === "GET" && path === "/v1/scrape/rule34video") {
      if (!env.VPS_ORIGIN || !env.VPS_SHARED_SECRET) return json({ ok: false, error: "vps_not_configured" }, 503);
      const upstream = await vpsFetch(env, `/vps/scrape/rule34video${url.search}`);
      const outHeaders = new Headers(upstream.headers);
      outHeaders.set("Access-Control-Allow-Origin", "*");
      return new Response(upstream.body, { status: upstream.status, headers: outHeaders });
    }

    if (request.method === "GET" && path === "/v1/scrape/rule34video/resolve") {
      if (!env.VPS_ORIGIN || !env.VPS_SHARED_SECRET) return json({ ok: false, error: "vps_not_configured" }, 503);
      const upstream = await vpsFetch(env, `/vps/scrape/rule34video/resolve${url.search}`);
      const outHeaders = new Headers(upstream.headers);
      outHeaders.set("Access-Control-Allow-Origin", "*");
      return new Response(upstream.body, { status: upstream.status, headers: outHeaders });
    }

    // Private Web Admin Dashboard (authenticated via Admin License Key)
    if (request.method === "GET" && (path === "/admin" || path === "/admin/")) {
      return new Response(renderAdminDashboardHTML(), {
        headers: {
          "Content-Type": "text/html; charset=utf-8",
          "Cache-Control": "no-store",
        },
      });
    }

    if (path.startsWith("/v1/admin/dashboard/")) {
      const adminRec = await requireAdminDashboardKey(request, env);
      if (!adminRec) return json({ ok: false, error: "Valid Admin License Key required." }, 403);
      const baseUrl = getPublicBaseUrl(env) || url.origin;

      if (request.method === "GET" && path === "/v1/admin/dashboard/overview") {
        let vpsStats = null;
        if (env.VPS_ORIGIN && env.VPS_SHARED_SECRET) {
          try {
            const vr = await vpsFetch(env, "/vps/stats");
            if (vr.ok) vpsStats = await vr.json();
          } catch {}
        }
        const allKeys = await listAllLicenses(env);
        const watchit = await listWatchitEntries(env);
        const errRaw = await env.LICENSES.get("errors:recent");
        const errors = safeJsonParse(errRaw, []);
        return json({
          ok: true,
          currentAdminKey: adminRec.key,
          vpsOnline: Boolean(vpsStats?.ok),
          vpsStats,
          keys: allKeys.slice(0, 100),
          watchit: watchit.map((w) => {
            const { encKey: _k, encIv: _i, ...safeW } = w;
            return {
              ...safeW,
              encrypted: Boolean(w.encKey || w.mode === "seedr_enc" || w.mode === "vps_enc"),
              watchUrl: `${baseUrl}/w/${w.id}`,
              downloadUrl: `${baseUrl}/w/${w.id}/download`,
            };
          }),
          errors: Array.isArray(errors) ? errors.slice(0, 25) : [],
        });
      }

      if (request.method === "POST" && path === "/v1/admin/dashboard/gen") {
        const body = await request.json().catch(() => ({}));
        const durSpec = parseDuration(String(body.duration || "30d")) || parseDuration("30d");
        const maxDevices = Math.min(Math.max(Number(body.maxDevices) || 1, 1), 10);
        const isAdmin = Boolean(body.admin);
        const note = String(body.note || "").trim().slice(0, 80);
        const rec = await createAndSaveKey(env, { isAdmin, durSpec, maxDevices, note });
        return json({ ok: true, key: rec });
      }

      if (request.method === "POST" && path === "/v1/admin/dashboard/key-action") {
        const body = await request.json().catch(() => ({}));
        const rec = await getLicense(env, body.key);
        if (!rec) return json({ ok: false, error: "Key not found" }, 404);
        const action = String(body.action || "");
        if ((action === "revoke" || action === "delete") && rec.key === adminRec.key) {
          return json({ ok: false, error: "Cannot revoke or delete the Admin key you are currently signed in with." }, 400);
        }
        if (action === "delete") {
          await deleteLicense(env, rec.key);
          return json({ ok: true, deleted: rec.key });
        }
        if (action === "revoke") rec.revoked = true;
        else if (action === "unrevoke") rec.revoked = false;
        else if (action === "unbind") { rec.deviceIds = []; rec.devices = {}; }
        else if (action === "extend7d" || action === "extend30d") {
          const addDays = action === "extend7d" ? 7 : 30;
          const addSec = addDays * DAY_SEC;
          rec.lifetime = false;
          if (rec.activatedAt) {
            const base = Math.max(nowSec(), rec.expiresAt || nowSec());
            rec.expiresAt = base + addSec;
            const totalDaysLeft = Math.max(1, Math.round((rec.expiresAt - nowSec()) / DAY_SEC));
            rec.durationLabel = `${totalDaysLeft}d left`;
          } else {
            rec.durationSeconds = (rec.durationSeconds || 0) + addSec;
            rec.durationLabel = `${Math.max(1, Math.round(rec.durationSeconds / DAY_SEC))}d`;
          }
        } else return json({ ok: false, error: "Unknown action" }, 400);
        await saveLicense(env, rec);
        return json({ ok: true, key: rec });
      }

      if (request.method === "POST" && path === "/v1/admin/dashboard/watchit-create") {
        const body = await request.json().catch(() => ({}));
        const targetUrl = String(body.url || "").trim();
        const title = String(body.title || "").trim().slice(0, 90);
        const quality = String(body.quality || "best");
        const ttlSec = Math.min(Math.max(Number(body.ttlSec) || 7 * DAY_SEC, 3600), 30 * DAY_SEC);
        if (!targetUrl.startsWith("https://") && !targetUrl.startsWith("http://")) {
          return json({ ok: false, error: "Valid http(s) URL required" }, 400);
        }
        if (!env.VPS_ORIGIN || !env.VPS_SHARED_SECRET) {
          return json({ ok: false, error: "VPS not configured" }, 503);
        }
        const id = randomId(10);
        const seedrAuth = await getSeedrAuthHeader(env).catch(() => null);
        const vr = await vpsFetch(env, "/vps/watchit/create", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ id, url: targetUrl, title, quality, ttlSec, seedrAuth, async: true }),
        });
        const vData = await vr.json().catch(() => ({ ok: false, error: "VPS error" }));
        if (!vr.ok || !vData.ok) return json({ ok: false, error: vData.error || `VPS HTTP ${vr.status}` }, 502);
        await env.LICENSES.put(`watchit:job:${id}`, JSON.stringify({ id, ttlSec }), { expirationTtl: 3600 });
        return json({ ok: true, async: true, jobId: id });
      }

      if (request.method === "POST" && path === "/v1/admin/dashboard/watchit-upload") {
        if (!env.VPS_ORIGIN || !env.VPS_SHARED_SECRET) {
          return json({ ok: false, error: "VPS not configured" }, 503);
        }
        const id = randomId(10);
        const filename = request.headers.get("X-Filename") || "upload.mp4";
        const title = request.headers.get("X-Title") || "";
        const ttlSec = Math.min(Math.max(Number(request.headers.get("X-Ttl-Sec")) || 7 * DAY_SEC, 3600), 30 * DAY_SEC);
        const seedrAuth = await getSeedrAuthHeader(env).catch(() => null);
        const fwdHeaders = {
          "Content-Type": request.headers.get("Content-Type") || "application/octet-stream",
          "X-Watchit-Id": id,
          "X-Filename": filename,
          "X-Title": title,
          "X-Ttl-Sec": String(ttlSec),
        };
        if (seedrAuth) fwdHeaders["X-Seedr-Auth"] = seedrAuth;
        const cl = request.headers.get("Content-Length");
        if (cl) fwdHeaders["Content-Length"] = cl;
        const vr = await vpsFetch(env, "/vps/watchit/upload", {
          method: "POST",
          headers: fwdHeaders,
          body: request.body,
        });
        const vData = await vr.json().catch(() => ({ ok: false, error: "VPS upload error" }));
        if (!vr.ok || !vData.ok) return json({ ok: false, error: vData.error || `VPS HTTP ${vr.status}` }, 502);
        await env.LICENSES.put(`watchit:job:${id}`, JSON.stringify({ id, ttlSec }), { expirationTtl: 3600 });
        return json({ ok: true, async: true, jobId: id });
      }

      if (request.method === "GET" && path.startsWith("/v1/admin/dashboard/watchit-job/")) {
        const jobId = path.slice("/v1/admin/dashboard/watchit-job/".length).replace(/[^a-z0-9_-]/gi, "");
        if (!jobId) return json({ ok: false, error: "Missing jobId" }, 400);
        if (!env.VPS_ORIGIN || !env.VPS_SHARED_SECRET) return json({ ok: false, error: "VPS not configured" }, 503);
        const vr = await vpsFetch(env, `/vps/watchit/job/${encodeURIComponent(jobId)}`);
        const jData = await vr.json().catch(() => ({ ok: false, error: "VPS error" }));
        if (!vr.ok || !jData.ok) return json({ ok: false, error: jData.error || `VPS HTTP ${vr.status}` }, 502);

        if (jData.status === "done" && jData.result) {
          const r = jData.result;
          const id = r.id || jobId;
          const existingRaw = await env.LICENSES.get(`watchit:${id}`);
          if (!existingRaw) {
            const jobMetaRaw = await env.LICENSES.get(`watchit:job:${id}`);
            const jobMeta = safeJsonParse(jobMetaRaw, {});
            const ttlSec = Math.min(Math.max(Number(jobMeta?.ttlSec) || 7 * DAY_SEC, 3600), 30 * DAY_SEC);
            const isSeedr = (r.storage === "seedr" || r.storage === "seedr_enc") && Boolean(r.davPath);
            const vpsMeta = {
              mode: isSeedr ? "seedr_enc" : "vps_enc",
              ...(isSeedr ? { davPath: r.davPath } : {}),
              ...(r.encKey ? { encKey: r.encKey, encIv: r.encIv } : {}),
              title: r.title || `Video ${id}`,
              filename: r.filename || `${id}.mp4`,
              size: Number(r.sizeBytes || 0),
              width: Number(r.width || 0),
              height: Number(r.height || 0),
              duration: Number(r.duration || 0),
              contentType: "video/mp4",
              createdAt: nowSec(),
            };
            await env.LICENSES.put(`watchit:${id}`, JSON.stringify(vpsMeta), { expirationTtl: ttlSec });
            await env.LICENSES.delete(`watchit:job:${id}`).catch(() => null);
          }
          return json({
            ok: true,
            status: "done",
            stage: "Ready",
            id,
            storage: r.storage,
            title: r.title,
            sizeBytes: r.sizeBytes,
            width: r.width,
            height: r.height,
            duration: r.duration,
            watchUrl: `${baseUrl}/w/${id}`,
            downloadUrl: `${baseUrl}/w/${id}/download`,
          });
        }
        return json({ ok: true, status: jData.status, stage: jData.stage || "Working...", error: jData.error || null });
      }

      if (request.method === "GET" && path === "/v1/admin/dashboard/sources") {
        if (!env.VPS_ORIGIN || !env.VPS_SHARED_SECRET) return json({ ok: false, error: "VPS not configured" }, 503);
        const vr = await vpsFetch(env, "/vps/health/sources");
        const data = await vr.json().catch(() => ({ ok: false, error: "VPS error" }));
        return json(data, vr.ok ? 200 : 502);
      }

      if (request.method === "GET" && path === "/v1/admin/dashboard/config") {
        return json({ ok: true, config: await getRemoteConfig(env) });
      }

      if (request.method === "POST" && path === "/v1/admin/dashboard/config") {
        const body = await request.json().catch(() => ({}));
        const cur = await getRemoteConfig(env);
        const next = {
          announcement: body.announcement ? String(body.announcement).trim().slice(0, 240) : null,
          announcementId: body.announcement ? `ann_${nowSec()}` : null,
          minVersion: body.minVersion ? String(body.minVersion).trim().slice(0, 24) : null,
          maintenance: body.maintenance ? String(body.maintenance).trim().slice(0, 240) : null,
        };
        if (next.announcement === cur.announcement && cur.announcementId) {
          next.announcementId = cur.announcementId;
        }
        await env.LICENSES.put("config:app", JSON.stringify(next));
        return json({ ok: true, config: next });
      }

      if (request.method === "POST" && path === "/v1/admin/dashboard/watchit-delete") {
        const body = await request.json().catch(() => ({}));
        const id = String(body.id || "").replace(/[^a-z0-9_-]/gi, "");
        if (!id) return json({ ok: false, error: "Missing id" }, 400);
        await deleteWatchitEntry(env, id);
        return json({ ok: true, id });
      }

      if (request.method === "GET" && path === "/v1/admin/dashboard/seedr") {
        return json(await fetchSeedrAccountInfo(env));
      }

      if (request.method === "POST" && path === "/v1/admin/dashboard/seedr") {
        const body = await request.json().catch(() => ({}));
        const email = String(body.email || "").trim();
        const password = String(body.password || "");
        if (!email || !password) {
          return json({ ok: false, error: "Both Seedr email and password are required." }, 400);
        }
        const check = await fetchSeedrAccountInfo(env, { email, password, source: "custom" });
        if (!check.ok) {
          return json({ ok: false, error: check.error || "Could not verify Seedr credentials." }, 400);
        }
        await env.LICENSES.put(
          "config:seedr",
          JSON.stringify({ email, password, updatedAt: nowSec() })
        );
        return json({ ...check, updatedAt: nowSec() });
      }

      if (request.method === "DELETE" && path === "/v1/admin/dashboard/seedr") {
        await env.LICENSES.delete("config:seedr").catch(() => null);
        const info = await fetchSeedrAccountInfo(env);
        return json({ ok: true, seedr: info });
      }

      if (request.method === "POST" && path === "/v1/admin/dashboard/seedr/purge-drops") {
        const auth = await getSeedrAuthHeader(env);
        if (!auth) return json({ ok: false, error: "No Seedr account configured." }, 400);
        const delResp = await fetch(`${SEEDR_DAV_BASE}/${SEEDR_DAV_DIR}/`, {
          method: "DELETE",
          headers: { Authorization: auth },
        }).catch(() => null);
        const info = await fetchSeedrAccountInfo(env);
        return json({ ok: true, status: delResp?.status || 0, seedr: info });
      }

      if (request.method === "POST" && path === "/v1/admin/dashboard/clear-errors") {
        await env.LICENSES.put("errors:recent", "[]");
        return json({ ok: true });
      }
      return json({ ok: false, error: "Not found" }, 404);
    }

    if (request.method === "GET" && (path === "/" || path === "/health")) {
      return json({ ok: true, service: "tinytiny-license" });
    }
    return json({ error: "Not found" }, 404);
    } catch (err) {
      return json({ valid: false, error: "Temporary server error. Please try again." }, 503);
    }
  },

  async scheduled(event, rawEnv, ctx) {
    const env = wrapEnvWithD1Store(rawEnv);
    ctx.waitUntil(
      Promise.all([
        syncWatchitFolder(env, getPublicBaseUrl(env), false),
        autoDeliverLatestBuildsToTelegram(env),
        cleanupExpiredD1Keys(rawEnv),
      ])
    );
  },
};

async function autoDeliverLatestBuildsToTelegram(env) {
  if (!env.TELEGRAM_BOT_TOKEN || !env.ADMIN_USER_ID) return;
  try {
    const ghHeaders = { "User-Agent": "FapFeed-Worker" };
    if (env.GITHUB_TOKEN) ghHeaders["Authorization"] = `Bearer ${env.GITHUB_TOKEN}`;
    const r = await fetch("https://api.github.com/repos/aokifrlol-maker/TinyTiny/actions/workflows/build.yml/runs?per_page=1", {
      headers: ghHeaders,
    });
    if (!r.ok) return;
    const data = await r.json();
    const run = data?.workflow_runs?.[0];
    if (!run || run.status !== "completed" || run.conclusion !== "success" || !run.head_sha) return;
    const lastSha = await env.LICENSES.get("builds:last_notified_sha");
    if (lastSha === run.head_sha) return;
    const res = await sendLatestBuildsToTelegram(env, env.ADMIN_USER_ID);
    if (res?.apk?.ok && res?.ipa?.ok) {
      await env.LICENSES.put("builds:last_notified_sha", run.head_sha);
    }
  } catch {}
}

function escapeHtmlTg(s) {
  return String(s || "").replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
}

async function extractXVideosMP4(pageUrl) {
  try {
    const resp = await fetch(pageUrl, {
      headers: {
        "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/128.0.0.0 Safari/537.36",
        Accept: "text/html,application/xhtml+xml",
      },
      redirect: "follow",
    });
    if (!resp.ok) return null;
    const html = await resp.text();
    const high = html.match(/setVideoUrlHigh\('([^']+)'\)/i)?.[1];
    const low = html.match(/setVideoUrlLow\('([^']+)'\)/i)?.[1];
    const mp4Url = high || low;
    if (!mp4Url) return null;
    const titleMatch =
      html.match(/setVideoTitle\('([^']+)'\)/i)?.[1] ||
      html.match(/<meta\s+property="og:title"\s+content="([^"]+)"/i)?.[1] ||
      "XVideos Clip";
    return { mp4Url, title: decodeXmlEntities(titleMatch), pageUrl };
  } catch {
    return null;
  }
}

// MARK: - Server-Side Long-Video Resolver for Watchit (Bypasses IP-Locked CDN Tokens)

const WATCHIT_MOBILE_UA = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1";
const WATCHIT_DESKTOP_UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/128.0.0.0 Safari/537.36";
const watchitResolveCache = new Map();

function uint8ToB64Url(bytes) {
  let bin = "";
  for (let i = 0; i < bytes.length; i++) bin += String.fromCharCode(bytes[i]);
  return btoa(bin).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

function epornerBase36Hash(hex) {
  let out = "";
  for (let i = 0; i < Math.min(32, hex.length); i += 8) {
    const val = parseInt(hex.slice(i, i + 8), 16);
    out += Number.isFinite(val) ? val.toString(36) : "0";
  }
  return out;
}

async function resolveWatchitRemoteMedia(meta) {
  const pageUrl = String(meta.pageUrl || "").trim();
  const sourceUrl = String(meta.sourceUrl || "").trim();
  const combined = `${sourceUrl} ${pageUrl}`.toLowerCase();

  try {
    // 1. Pornhub (pornhub:<vid> or viewkey=<vid>)
    if (combined.includes("pornhub")) {
      const vid =
        sourceUrl.match(/^pornhub:([a-z0-9_-]+)/i)?.[1] ||
        pageUrl.match(/[?&]viewkey=([a-z0-9_-]+)/i)?.[1] ||
        pageUrl.match(/\/embed\/([a-z0-9_-]+)/i)?.[1];
      if (vid) {
        const embedResp = await fetch(`https://www.pornhub.com/embed/${vid}`, {
          headers: {
            "User-Agent": WATCHIT_MOBILE_UA,
            "Accept-Language": "en-US,en;q=0.9",
            Cookie: "accessAgeDisclaimerPH=1",
          },
          redirect: "follow",
        });
        if (embedResp.ok) {
          const setCookies = typeof embedResp.headers.getSetCookie === "function"
            ? embedResp.headers.getSetCookie()
            : [];
          const cookieHeader = ["accessAgeDisclaimerPH=1", ...setCookies.map((c) => c.split(";")[0]).filter(Boolean)].join("; ");
          const cleaned = (await embedResp.text()).replace(/\\\//g, "/");
          const gmMatch = cleaned.match(/https:\/\/www\.pornhub\.com\/video\/get_media\?[^"'\s\\]+/);
          if (gmMatch) {
            const gmResp = await fetch(gmMatch[0], {
              headers: {
                "User-Agent": WATCHIT_MOBILE_UA,
                Referer: `https://www.pornhub.com/embed/${vid}`,
                Cookie: cookieHeader,
              },
            });
            if (gmResp.ok) {
              const arr = await gmResp.json().catch(() => []);
              if (Array.isArray(arr)) {
                const mp4s = arr
                  .filter((x) => x && (x.format === "mp4" || String(x.videoUrl || "").includes(".mp4")) && x.videoUrl)
                  .sort((a, b) => (parseInt(String(b.quality || "0"), 10) || 0) - (parseInt(String(a.quality || "0"), 10) || 0));
                if (mp4s.length > 0) {
                  return { url: mp4s[0].videoUrl, referer: "https://www.pornhub.com/", isHls: false };
                }
              }
            }
          }
          const hlsMatch = cleaned.match(/https:\/\/[^"'\s\\]+?master\.m3u8[^"'\s\\]*/);
          if (hlsMatch) {
            return { url: hlsMatch[0], referer: "https://www.pornhub.com/", isHls: true };
          }
        }
      }
    }

    // 2. Eporner (eporner:<id> or /video-<id>/)
    if (combined.includes("eporner")) {
      const id =
        sourceUrl.match(/^eporner:([a-z0-9_-]+)/i)?.[1] ||
        pageUrl.match(/\/video-([a-z0-9_-]+)/i)?.[1] ||
        pageUrl.match(/\/embed\/([a-z0-9_-]+)/i)?.[1];
      if (id) {
        const embedUrl = `https://www.eporner.com/embed/${id}/`;
        const embedResp = await fetch(embedUrl, { headers: { "User-Agent": WATCHIT_MOBILE_UA } });
        if (embedResp.ok) {
          const html = await embedResp.text();
          const vid = html.match(/vid\s*=\s*'([^']+)'/)?.[1];
          const rawHash = html.match(/hash\s*=\s*'([^']+)'/)?.[1];
          if (vid && rawHash && rawHash.length >= 32) {
            const b36 = epornerBase36Hash(rawHash);
            const xhrResp = await fetch(
              `https://www.eporner.com/xhr/video/${vid}?hash=${b36}&domain=www.eporner.com&fallback=false&embed=true&supportedFormats=mp4`,
              { headers: { "User-Agent": WATCHIT_MOBILE_UA, Referer: embedUrl } }
            );
            if (xhrResp.ok) {
              const j = await xhrResp.json().catch(() => null);
              const mp4Dict = j?.sources?.mp4;
              if (mp4Dict && typeof mp4Dict === "object") {
                const entries = Object.entries(mp4Dict)
                  .map(([lbl, obj]) => ({ res: parseInt(lbl.replace(/\D+/g, ""), 10) || 480, src: obj?.src }))
                  .filter((e) => e.src)
                  .sort((a, b) => b.res - a.res);
                if (entries.length > 0) {
                  return { url: entries[0].src, referer: "https://www.eporner.com/", isHls: false };
                }
              }
            }
          }
          const ldMp4 = html.match(/"contentUrl"\s*:\s*"([^"]+\.mp4[^"]*)"/)?.[1];
          if (ldMp4) return { url: ldMp4, referer: "https://www.eporner.com/", isHls: false };
        }
      }
    }

    // 3. XVideos
    if (combined.includes("xvideos.com")) {
      const target = pageUrl.startsWith("https://") ? pageUrl : sourceUrl;
      const resp = await fetch(target, { headers: { "User-Agent": WATCHIT_DESKTOP_UA }, redirect: "follow" });
      if (resp.ok) {
        const html = await resp.text();
        const high = html.match(/setVideoUrlHigh\('([^']+)'\)/i)?.[1];
        const low = html.match(/setVideoUrlLow\('([^']+)'\)/i)?.[1];
        const hls = html.match(/setVideoHLS\('([^']+)'\)/i)?.[1];
        if (high || low) return { url: high || low, referer: "https://www.xvideos.com/", isHls: false };
        if (hls) return { url: hls, referer: "https://www.xvideos.com/", isHls: true };
      }
    }

    // 4. xHamster
    if (combined.includes("xhamster.com")) {
      const target = pageUrl.startsWith("https://") ? pageUrl : sourceUrl;
      const resp = await fetch(target, { headers: { "User-Agent": WATCHIT_MOBILE_UA }, redirect: "follow" });
      if (resp.ok) {
        const cleaned = (await resp.text()).replace(/\\\//g, "/");
        const mp4 =
          cleaned.match(/https?:\/\/[^"'\s\\]+xhcdn\.com[^"'\s\\]+?(?:1080p|720p|480p)[^"'\s\\]*\.mp4/)?.[0] ||
          cleaned.match(/https?:\/\/[^"'\s\\]+xhcdn\.com[^"'\s\\]+?\.mp4/)?.[0];
        if (mp4) return { url: mp4, referer: "https://xhamster.com/", isHls: false };
        const hls = cleaned.match(/https?:\/\/[^"'\s\\]+xhcdn\.com[^"'\s\\]+?\.m3u8[^"'\s\\]*/)?.[0];
        if (hls) return { url: hls, referer: "https://xhamster.com/", isHls: true };
      }
    }

    // 5. SpankBang
    if (combined.includes("spankbang.com")) {
      const target = pageUrl.startsWith("https://") ? pageUrl : sourceUrl;
      const resp = await fetch(target, { headers: { "User-Agent": WATCHIT_DESKTOP_UA }, redirect: "follow" });
      if (resp.ok) {
        const cleaned = (await resp.text()).replace(/\\\//g, "/");
        const matches = cleaned.match(/https?:\/\/[^"'\s\\]+(?:sb-cd|spankbang)\.com[^"'\s\\]+?\.mp4[^"'\s\\]*/g) || [];
        if (matches.length > 0) {
          matches.sort((a, b) => {
            const score = (s) => (s.includes("1080p") ? 1080 : s.includes("720p") ? 720 : s.includes("480p") ? 480 : 240);
            return score(b) - score(a);
          });
          return { url: matches[0], referer: "https://spankbang.com/", isHls: false };
        }
      }
    }

    // 6. Erome
    if (combined.includes("erome.com")) {
      const target = pageUrl.startsWith("https://") ? pageUrl : sourceUrl;
      const resp = await fetch(target, {
        headers: { "User-Agent": WATCHIT_DESKTOP_UA, Referer: "https://www.erome.com/" },
        redirect: "follow",
      });
      if (resp.ok) {
        const html = await resp.text();
        const mp4 = html.match(/<source[^>]+src="(https:\/\/[^"]+\.mp4[^"]*)"/i)?.[1];
        if (mp4) return { url: mp4, referer: "https://www.erome.com/", isHls: false };
      }
    }
  } catch {}
  return null;
}

// MARK: - Telegram Watchit Library (/watchitlist + 1-Tap Delete)

async function listWatchitEntries(env) {
  const out = [];
  let cursor;
  for (let i = 0; i < 6; i++) {
    const res = await env.LICENSES.list({ prefix: "watchit:", cursor, limit: 200 });
    for (const k of res.keys || []) {
      const name = k.name || "";
      if (name.startsWith("watchit:seen:") || name.startsWith("watchit:pending:") || name.startsWith("watchit:chunk:")) {
        continue;
      }
      const id = name.slice("watchit:".length);
      if (!id) continue;
      const raw = await env.LICENSES.get(name);
      const meta = safeJsonParse(raw, null);
      if (meta) out.push({ id, ...meta });
    }
    if (res.list_complete || !res.cursor) break;
    cursor = res.cursor;
  }
  out.sort((a, b) => (b.createdAt || 0) - (a.createdAt || 0));
  return out;
}

async function deleteWatchitEntry(env, id) {
  if (!id) return;
  const raw = await env.LICENSES.get(`watchit:${id}`);
  const meta = safeJsonParse(raw, null);
  await env.LICENSES.delete(`watchit:${id}`).catch(() => null);
  await env.LICENSES.delete(`watchit:pending:${id}`).catch(() => null);
  if (meta?.mode === "vps" && env.VPS_ORIGIN && env.VPS_SHARED_SECRET) {
    await vpsFetch(env, `/vps/watchit/${encodeURIComponent(id)}`, { method: "DELETE" }).catch(() => null);
  }
  if (meta?.davPath) {
    const auth = await getSeedrAuthHeader(env).catch(() => null);
    if (auth) {
      const encodedPath = String(meta.davPath).split("/").map(encodeURIComponent).join("/");
      await fetch(`${SEEDR_DAV_BASE}/${encodedPath}`, { method: "DELETE", headers: { Authorization: auth } }).catch(() => null);
    }
  }
  if (meta?.mode === "r2" && meta.r2Key && env.DIRECT_R2) {
    await env.DIRECT_R2.delete(meta.r2Key).catch(() => null);
  }
  if (meta?.mode === "kv_chunks" && meta.chunkCount > 0) {
    const deletes = [];
    for (let i = 0; i < Math.min(meta.chunkCount, 80); i++) {
      deletes.push(env.LICENSES.delete(`watchit:chunk:${id}:${i}`).catch(() => null));
    }
    await Promise.all(deletes);
  }
}

async function buildWatchitListPage(env, page = 1) {
  const all = await listWatchitEntries(env);
  const perPage = 5;
  const totalPages = Math.max(1, Math.ceil(all.length / perPage));
  const p = Math.min(totalPages, Math.max(1, page));
  const slice = all.slice((p - 1) * perPage, p * perPage);
  const baseUrl = getPublicBaseUrl(env);

  const lines = slice.map((item) => {
    const badge =
      item.mode === "r2" ? "☁️ R2" : item.mode === "kv_chunks" ? "📦 KV" : item.mode === "remote" ? "🌐 Link" : "📁 Seedr";
    const sizeStr = item.size ? ` · ${formatBytesHuman(item.size)}` : "";
    const agoMin = item.createdAt ? Math.max(0, Math.floor((nowSec() - item.createdAt) / 60)) : null;
    const agoStr =
      agoMin === null ? "" : agoMin < 60 ? ` · ${agoMin}m ago` : agoMin < 1440 ? ` · ${Math.floor(agoMin / 60)}h ago` : ` · ${Math.floor(agoMin / 1440)}d ago`;
    const title = escapeHtmlTg((item.filename || item.id).slice(0, 48));
    return `${badge} <b>${title}</b>${sizeStr}${agoStr}\n  Watch: ${baseUrl}/w/${item.id}\n  DL: ${baseUrl}/w/${item.id}/download`;
  });

  const text = [
    `<b>🎬 Active Watchit Links</b> · ${all.length} total · Page ${p}/${totalPages}`,
    env.DIRECT_R2 ? `Storage: <b>Cloudflare R2 (Multi-GB)</b>` : `Storage: <b>KV Chunks (up to 500 MB)</b>`,
    ``,
    lines.length ? lines.join("\n\n") : "<i>No active Watchit links right now.</i>",
  ].join("\n");

  const delRows = slice.map((item) => [
    {
      text: `🗑 Delete ${(item.filename || item.id).slice(0, 26)}`,
      callback_data: `wlist:del:${item.id}:${p}`,
    },
  ]);
  const navRow = [];
  if (p > 1) navRow.push({ text: "◀ Prev", callback_data: `wlist:page:${p - 1}` });
  if (p < totalPages) navRow.push({ text: "Next ▶", callback_data: `wlist:page:${p + 1}` });
  navRow.push({ text: "🔄 Refresh", callback_data: `wlist:page:${p}` });
  navRow.push({ text: "🏠 Menu", callback_data: "menu:home" });

  return { text, keyboard: { inline_keyboard: [...delRows, navRow] } };
}

// MARK: - Seedr "Watchit" Folder Auto-Link + Telegram Notifier

const WATCHIT_FOLDER = "Watchit";
const WATCHIT_EXT_MIME = {
  ".mp4": "video/mp4",
  ".mov": "video/quicktime",
  ".m4v": "video/x-m4v",
  ".webm": "video/webm",
  ".mkv": "video/x-matroska",
  ".avi": "video/x-msvideo",
};

function getPublicBaseUrl(env) {
  return String(env.PUBLIC_URL || "https://tinytiny-license.aokifrlol.workers.dev").replace(/\/+$/, "");
}

function guessVideoMime(filename) {
  const lower = String(filename || "").toLowerCase();
  const dot = lower.lastIndexOf(".");
  if (dot === -1) return null;
  return WATCHIT_EXT_MIME[lower.slice(dot)] || null;
}

function decodeXmlEntities(str) {
  return String(str || "")
    .replace(/&amp;/g, "&")
    .replace(/&lt;/g, "<")
    .replace(/&gt;/g, ">")
    .replace(/&quot;/g, '"')
    .replace(/&apos;/g, "'");
}

async function seedrEnsureWatchitFolder(auth) {
  const folderUrl = `${SEEDR_DAV_BASE}/${WATCHIT_FOLDER}/`;
  await fetch(folderUrl, { method: "MKCOL", headers: { Authorization: auth } }).catch(() => null);
}

async function seedrListWatchitVideos(auth) {
  const folderUrl = `${SEEDR_DAV_BASE}/${WATCHIT_FOLDER}/`;
  const resp = await fetch(folderUrl, {
    method: "PROPFIND",
    headers: {
      Authorization: auth,
      Depth: "1",
      "Content-Type": "application/xml",
    },
  });
  if (!resp.ok) {
    return { ok: false, error: `Seedr PROPFIND ${resp.status}`, files: [] };
  }

  const xml = await resp.text();
  const files = [];
  const respMatches = xml.matchAll(/<[^:>]*:?response\b[^>]*>([\s\S]*?)<\/[^:>]*:?response>/gi);
  for (const m of respMatches) {
    const block = m[1];
    const hrefMatch = block.match(/<[^:>]*:?href\b[^>]*>([\s\S]*?)<\/[^:>]*:?href>/i);
    if (!hrefMatch) continue;
    const rawHref = decodeXmlEntities(hrefMatch[1].trim());
    let decodedPath = rawHref;
    try {
      decodedPath = decodeURIComponent(rawHref.replace(/^https?:\/\/[^/]+/i, ""));
    } catch {}
    decodedPath = decodedPath.replace(/^\/+/, "");
    if (!decodedPath || decodedPath.endsWith("/")) continue;
    if (decodedPath.toLowerCase() === WATCHIT_FOLDER.toLowerCase()) continue;

    const filename = decodedPath.split("/").pop() || "";
    const contentType = guessVideoMime(filename);
    if (!contentType) continue;

    const lenMatch = block.match(/<[^:>]*:?getcontentlength\b[^>]*>(\d+)<\/[^:>]*:?getcontentlength>/i);
    const size = lenMatch ? Number(lenMatch[1]) : 0;

    files.push({
      davPath: decodedPath,
      filename,
      contentType,
      size,
    });
  }
  return { ok: true, files };
}

async function syncWatchitFolder(env, baseUrl, notifyEvenIfEmpty = false) {
  const auth = await getSeedrAuthHeader(env);
  if (!auth) return { ok: false, error: "Missing SEEDR_EMAIL / SEEDR_PASSWORD", total: 0, sent: 0 };

  await seedrEnsureWatchitFolder(auth);
  const listed = await seedrListWatchitVideos(auth);
  if (!listed.ok) return { ok: false, error: listed.error, total: 0, sent: 0 };

  let sent = 0;
  for (const file of listed.files) {
    const seenKey = `watchit:seen:${file.davPath}`;
    const existingId = await env.LICENSES.get(seenKey);
    if (existingId) continue;

    const id = randomId(10);
    const meta = {
      davPath: file.davPath,
      filename: file.filename,
      contentType: file.contentType,
      size: file.size,
      createdAt: nowSec(),
    };
    await env.LICENSES.put(`watchit:${id}`, JSON.stringify(meta));
    await env.LICENSES.put(seenKey, id);

    const watchUrl = `${baseUrl}/w/${id}`;
    const dlUrl = `${baseUrl}/w/${id}/download`;
    if (env.ADMIN_USER_ID && env.TELEGRAM_BOT_TOKEN) {
      const sizeStr = file.size ? ` (${formatBytesHuman(file.size)})` : "";
      const escName = file.filename.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
      await sendTelegram(
        env,
        env.ADMIN_USER_ID,
        `<b>New Watchit Video</b>\n<code>${escName}</code>${sizeStr}\n\nWatch &amp; Download:\n${watchUrl}\n\nDirect Download:\n${dlUrl}`
      );
      sent++;
    }
  }

  return { ok: true, total: listed.files.length, sent };
}

function renderWatchitHTML(id, meta) {
  const rawTitle = String(meta.title || meta.filename || "FapFeed Video").replace(/\.mp4$/i, "");
  const safeTitle = rawTitle
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;");
  const safeFile = sanitizeFilename(meta.filename || `${rawTitle}.mp4`)
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;");
  const h = Number(meta.height || 0);
  const resTag = h >= 2160 ? "4K UHD" : h >= 1440 ? "1440p QHD" : h >= 1080 ? "1080p HD" : h >= 720 ? "720p HD" : (h > 0 ? `${h}p` : "");
  const dur = Number(meta.duration || 0);
  const durTag = dur > 0 ? (dur >= 3600 ? `${Math.floor(dur / 3600)}:${String(Math.floor((dur % 3600) / 60)).padStart(2, "0")}:${String(dur % 60).padStart(2, "0")}` : `${Math.floor(dur / 60)}:${String(dur % 60).padStart(2, "0")}`) : "";
  const sizeTag = meta.size ? formatBytesHuman(meta.size) : "";
  const metaChips = [resTag, sizeTag, durTag].filter(Boolean);

  return `<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<meta name="color-scheme" content="dark">
<title>${safeTitle} — Watchit</title>
<style>
  :root {
    --bg-0: #000000;
    --bg-1: #0A0A0A;
    --bg-2: #111111;
    --bg-3: #18181B;
    --text-1: #F5F5F7;
    --text-2: #A1A1A6;
    --text-3: #6E6E73;
    --hairline: rgba(255, 255, 255, 0.08);
    --hairline-strong: rgba(255, 255, 255, 0.14);
    --accent: #F43F73;
    --accent-hover: #FF5585;
    --ease: cubic-bezier(0.22, 1, 0.36, 1);
    --font-sans: -apple-system, BlinkMacSystemFont, "SF Pro Display", "SF Pro Text", "Inter", system-ui, sans-serif;
  }
  *, *::before, *::after { box-sizing: border-box; }
  html, body {
    margin: 0;
    background: var(--bg-0);
    color: var(--text-1);
    font-family: var(--font-sans);
    -webkit-font-smoothing: antialiased;
    min-height: 100vh;
  }
  .ambient {
    position: fixed;
    inset: 0 0 auto 0;
    height: 440px;
    pointer-events: none;
    background: radial-gradient(65% 55% at 50% 0%, rgba(255, 255, 255, 0.045) 0%, rgba(244, 63, 115, 0.025) 45%, transparent 100%);
    z-index: 0;
  }
  .nav {
    position: sticky;
    top: 0;
    z-index: 30;
    height: 54px;
    background: rgba(0, 0, 0, 0.78);
    backdrop-filter: saturate(180%) blur(20px);
    -webkit-backdrop-filter: saturate(180%) blur(20px);
    border-bottom: 1px solid var(--hairline);
  }
  .nav-inner {
    max-width: 1160px;
    margin: 0 auto;
    height: 100%;
    padding: 0 24px;
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 16px;
  }
  .brand {
    display: inline-flex;
    align-items: center;
    gap: 10px;
    font-weight: 600;
    font-size: 15px;
    letter-spacing: -0.02em;
    color: var(--text-1);
    text-decoration: none;
  }
  .brand-mark {
    width: 22px;
    height: 22px;
    border-radius: 6px;
    background: var(--text-1);
    color: var(--bg-0);
    display: grid;
    place-items: center;
  }
  .brand-sub { color: var(--text-3); font-weight: 500; }
  .nav-meta {
    display: flex;
    align-items: center;
    gap: 10px;
  }
  .pill {
    display: inline-flex;
    align-items: center;
    font-size: 12px;
    font-weight: 500;
    color: var(--text-2);
    padding: 4px 10px;
    border-radius: 999px;
    background: rgba(255, 255, 255, 0.04);
    border: 1px solid var(--hairline);
    font-variant-numeric: tabular-nums;
  }
  .pill-res { color: var(--text-1); border-color: var(--hairline-strong); font-weight: 600; }
  .stage-wrap {
    position: relative;
    z-index: 1;
    max-width: 1160px;
    margin: 0 auto;
    padding: 32px 24px 64px;
    transition: max-width 0.35s var(--ease);
  }
  .stage-wrap.theater { max-width: 1480px; }
  .player-frame {
    position: relative;
    width: 100%;
    background: #000;
    border-radius: 16px;
    overflow: hidden;
    border: 1px solid var(--hairline);
    box-shadow: 0 32px 80px rgba(0, 0, 0, 0.72);
    animation: fadeUp 0.55s var(--ease) both;
  }
  video {
    width: 100%;
    max-height: 78vh;
    display: block;
    background: #000;
    outline: none;
  }
  .info-bar {
    margin-top: 28px;
    padding-bottom: 24px;
    border-bottom: 1px solid var(--hairline);
    display: flex;
    align-items: flex-start;
    justify-content: space-between;
    gap: 24px;
    flex-wrap: wrap;
    animation: fadeUp 0.55s var(--ease) 0.08s both;
  }
  .video-title {
    margin: 0 0 10px;
    font-size: clamp(1.25rem, 2.5vw, 1.75rem);
    font-weight: 600;
    letter-spacing: -0.03em;
    line-height: 1.2;
    word-break: break-word;
  }
  .meta-row {
    display: flex;
    align-items: center;
    gap: 8px;
    flex-wrap: wrap;
    color: var(--text-2);
    font-size: 13px;
  }
  .actions {
    display: flex;
    align-items: center;
    gap: 8px;
    flex-wrap: wrap;
  }
  .btn {
    display: inline-flex;
    align-items: center;
    justify-content: center;
    gap: 7px;
    height: 38px;
    padding: 0 16px;
    border-radius: 9px;
    font-size: 13px;
    font-weight: 500;
    letter-spacing: -0.01em;
    text-decoration: none;
    cursor: pointer;
    border: 1px solid transparent;
    font-family: inherit;
    transition: background 0.18s var(--ease), border-color 0.18s var(--ease), color 0.18s var(--ease), transform 0.14s var(--ease);
    white-space: nowrap;
  }
  .btn:active { transform: scale(0.98); }
  .btn-primary { background: var(--text-1); color: var(--bg-0); font-weight: 600; }
  .btn-primary:hover { background: #FFFFFF; }
  .btn-ghost { background: var(--bg-2); color: var(--text-2); border-color: var(--hairline); }
  .btn-ghost:hover { background: var(--bg-3); color: var(--text-1); border-color: var(--hairline-strong); }
  .btn-sm { height: 32px; padding: 0 12px; font-size: 12px; border-radius: 7px; }
  .controls-strip {
    margin-top: 18px;
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 12px;
    flex-wrap: wrap;
    color: var(--text-3);
    font-size: 12.5px;
    animation: fadeUp 0.55s var(--ease) 0.14s both;
  }
  .seg {
    display: inline-flex;
    background: var(--bg-2);
    border: 1px solid var(--hairline);
    border-radius: 8px;
    padding: 2px;
    gap: 2px;
  }
  .seg button {
    height: 28px;
    padding: 0 10px;
    border: 0;
    border-radius: 6px;
    background: transparent;
    color: var(--text-2);
    font-size: 12px;
    font-weight: 500;
    cursor: pointer;
    font-family: inherit;
    transition: background 0.16s var(--ease), color 0.16s var(--ease);
  }
  .seg button:hover { color: var(--text-1); }
  .seg button.active { background: var(--bg-3); color: var(--text-1); box-shadow: inset 0 0 0 1px var(--hairline-strong); }
  .toast {
    position: fixed;
    right: 24px;
    bottom: 24px;
    z-index: 60;
    background: var(--bg-3);
    color: var(--text-1);
    border: 1px solid var(--hairline-strong);
    border-radius: 12px;
    padding: 11px 16px;
    font-size: 13px;
    font-weight: 500;
    box-shadow: 0 12px 32px rgba(0, 0, 0, 0.55);
    opacity: 0;
    transform: translateY(10px);
    pointer-events: none;
    transition: opacity 0.24s var(--ease), transform 0.24s var(--ease);
  }
  .toast.show { opacity: 1; transform: translateY(0); }
  @keyframes fadeUp { from { opacity: 0; transform: translateY(12px); } to { opacity: 1; transform: translateY(0); } }
  @media (max-width: 720px) {
    .nav-inner, .stage-wrap { padding-left: 16px; padding-right: 16px; }
    .stage-wrap { padding-top: 18px; }
    .player-frame { border-radius: 12px; }
    .nav-meta .pill-hide-sm { display: none; }
    .actions { width: 100%; }
    .actions .btn { flex: 1; }
  }
</style>
</head>
<body>
  <div class="ambient" aria-hidden="true"></div>

  <header class="nav">
    <div class="nav-inner">
      <div class="brand">
        <span class="brand-mark" aria-hidden="true">
          <svg width="13" height="13" viewBox="0 0 16 16" fill="none"><path d="M3 4.5h10M8 4.5v7.5" stroke="currentColor" stroke-width="2" stroke-linecap="round"/></svg>
        </span>
        <span>FapFeed</span>
        <span class="brand-sub">/ Watchit</span>
      </div>
      <div class="nav-meta">
        ${resTag ? `<span class="pill pill-res">${resTag}</span>` : ""}
        ${sizeTag ? `<span class="pill pill-hide-sm">${sizeTag}</span>` : ""}
        <button id="shareTopBtn" class="btn btn-ghost btn-sm" type="button">Copy Link</button>
      </div>
    </div>
  </header>

  <main class="stage-wrap" id="stageWrap">
    <div class="player-frame">
      <video id="player" controls playsinline preload="metadata" ${meta.isHls ? "" : `src="/w/${id}/video"`}></video>
    </div>

    <div class="info-bar">
      <div style="flex:1;min-width:240px">
        <h1 class="video-title">${safeTitle}</h1>
        <div class="meta-row">
          ${metaChips.map((c, i) => (i === 0 && resTag ? `<span class="pill pill-res">${c}</span>` : `<span>${c}</span>`)).join("<span>·</span>")}
          ${metaChips.length ? "<span>·</span>" : ""}
          <span>Direct Stream</span>
        </div>
      </div>

      <div class="actions">
        <a class="btn btn-primary" href="/w/${id}/download" download="${safeFile}">
          <svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4"/><polyline points="7 10 12 15 17 10"/><line x1="12" y1="15" x2="12" y2="3"/></svg>
          Download MP4
        </a>
        <button id="copyDlBtn" class="btn btn-ghost" type="button">Copy Direct URL</button>
        <button id="pipBtn" class="btn btn-ghost" type="button">PiP</button>
        <button id="theaterBtn" class="btn btn-ghost" type="button">Theater</button>
      </div>
    </div>

    <div class="controls-strip">
      <span>Playback Speed</span>
      <div class="seg" id="speedSeg">
        <button type="button" data-rate="0.75">0.75×</button>
        <button type="button" data-rate="1" class="active">1×</button>
        <button type="button" data-rate="1.25">1.25×</button>
        <button type="button" data-rate="1.5">1.5×</button>
        <button type="button" data-rate="2">2×</button>
      </div>
    </div>
  </main>

  <div id="toast" class="toast" role="status" aria-live="polite"></div>

  ${meta.isHls ? `<script src="https://cdn.jsdelivr.net/npm/hls.js@1"></script>` : ""}
  <script>
    const player = document.getElementById("player");
    let toastTimer = null;
    function showToast(msg) {
      const el = document.getElementById("toast");
      el.textContent = msg;
      el.classList.add("show");
      clearTimeout(toastTimer);
      toastTimer = setTimeout(() => el.classList.remove("show"), 2200);
    }
    async function copyStr(text, label) {
      try {
        if (navigator.clipboard && navigator.clipboard.writeText) {
          await navigator.clipboard.writeText(text);
          showToast(label);
          return;
        }
      } catch {}
      const ta = document.createElement("textarea");
      ta.value = text;
      ta.style.position = "fixed";
      ta.style.opacity = "0";
      document.body.appendChild(ta);
      ta.select();
      document.execCommand("copy");
      document.body.removeChild(ta);
      showToast(label);
    }
    document.getElementById("shareTopBtn").addEventListener("click", () => copyStr(location.href, "Watch link copied"));
    document.getElementById("copyDlBtn").addEventListener("click", () => copyStr(location.origin + "/w/${id}/download", "Direct download URL copied"));
    document.getElementById("theaterBtn").addEventListener("click", (e) => {
      const w = document.getElementById("stageWrap");
      w.classList.toggle("theater");
      e.currentTarget.textContent = w.classList.contains("theater") ? "Standard" : "Theater";
    });
    document.getElementById("pipBtn").addEventListener("click", async () => {
      try {
        if (document.pictureInPictureElement) await document.exitPictureInPicture();
        else if (player.requestPictureInPicture) await player.requestPictureInPicture();
        else showToast("PiP not supported in this browser");
      } catch { showToast("Start playback first for PiP"); }
    });
    document.getElementById("speedSeg").addEventListener("click", (e) => {
      const btn = e.target.closest("button[data-rate]");
      if (!btn) return;
      player.playbackRate = Number(btn.dataset.rate) || 1;
      document.querySelectorAll("#speedSeg button").forEach((b) => b.classList.toggle("active", b === btn));
      showToast("Speed " + btn.textContent);
    });
    ${meta.isHls ? `
    const src = "/w/${id}/video";
    if (player.canPlayType("application/vnd.apple.mpegurl")) {
      player.src = src;
    } else if (window.Hls && Hls.isSupported()) {
      const hls = new Hls();
      hls.loadSource(src);
      hls.attachMedia(player);
    } else {
      player.src = src;
    }` : ""}
  </script>
</body>
</html>`;
}

async function vpsFetch(env, vpsPath, init = {}) {
  const origin = String(env.VPS_ORIGIN || "").replace(/\/+$/, "");
  const headers = new Headers(init.headers || {});
  headers.set("X-VPS-Secret", String(env.VPS_SHARED_SECRET || ""));
  return fetch(`${origin}${vpsPath}`, { ...init, headers });
}

async function requireAdminDashboardKey(request, env) {
  const rawKey = request.headers.get("X-Admin-Key") || "";
  if (!rawKey) return null;
  const rec = await getLicense(env, rawKey);
  if (!rec || !rec.admin || rec.revoked) return null;
  if (!rec.lifetime && rec.expiresAt && rec.expiresAt <= nowSec()) return null;
  return rec;
}

function renderAdminDashboardHTML() {
  return `<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<meta name="color-scheme" content="dark">
<title>FapFeed — Command</title>
<style>
  :root {
    --bg-0: #000000;
    --bg-1: #0A0A0A;
    --bg-2: #111111;
    --bg-3: #18181B;
    --bg-hover: #1D1D21;
    --text-1: #F5F5F7;
    --text-2: #A1A1A6;
    --text-3: #6E6E73;
    --hairline: rgba(255, 255, 255, 0.08);
    --hairline-strong: rgba(255, 255, 255, 0.14);
    --accent: #F43F73;
    --accent-hover: #FF5585;
    --ok: #30D158;
    --warn: #FFD60A;
    --danger: #FF453A;
    --radius-sm: 8px;
    --radius-md: 12px;
    --radius-lg: 18px;
    --ease: cubic-bezier(0.22, 1, 0.36, 1);
    --font-sans: -apple-system, BlinkMacSystemFont, "SF Pro Display", "SF Pro Text", "Inter", system-ui, sans-serif;
    --font-mono: "SF Mono", ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  }

  *, *::before, *::after { box-sizing: border-box; }
  html {
    background: var(--bg-0);
    color: var(--text-1);
    font-family: var(--font-sans);
    -webkit-font-smoothing: antialiased;
    -moz-osx-font-smoothing: grayscale;
    scroll-behavior: smooth;
    text-rendering: optimizeLegibility;
  }
  body { margin: 0; background: var(--bg-0); min-height: 100vh; overflow-x: hidden; }
  a { color: inherit; text-decoration: none; }
  button, input, select { font-family: inherit; }

  .hidden { display: none !important; }
  .sr-only { position: absolute; width: 1px; height: 1px; overflow: hidden; clip: rect(0,0,0,0); }

  /* Subtle top studio light */
  .ambient-light {
    position: fixed;
    inset: 0 0 auto 0;
    height: 460px;
    pointer-events: none;
    background: radial-gradient(65% 55% at 50% 0%, rgba(255, 255, 255, 0.045) 0%, rgba(244, 63, 115, 0.025) 45%, transparent 100%);
    z-index: 0;
  }

  /* Slim Translucent Navigation Bar */
  .nav {
    position: sticky;
    top: 0;
    z-index: 40;
    height: 54px;
    background: rgba(0, 0, 0, 0.76);
    backdrop-filter: saturate(180%) blur(20px);
    -webkit-backdrop-filter: saturate(180%) blur(20px);
    border-bottom: 1px solid var(--hairline);
  }
  .nav-inner {
    max-width: 1180px;
    margin: 0 auto;
    height: 100%;
    padding: 0 24px;
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 20px;
  }
  .brand {
    display: inline-flex;
    align-items: center;
    gap: 10px;
    font-weight: 600;
    font-size: 15px;
    letter-spacing: -0.02em;
    color: var(--text-1);
  }
  .brand-mark {
    width: 22px;
    height: 22px;
    border-radius: 6px;
    background: var(--text-1);
    color: var(--bg-0);
    display: grid;
    place-items: center;
  }
  .nav-links {
    display: flex;
    align-items: center;
    gap: 26px;
  }
  .nav-links a {
    font-size: 13px;
    font-weight: 500;
    color: var(--text-2);
    transition: color 0.2s var(--ease);
  }
  .nav-links a:hover, .nav-links a.active { color: var(--text-1); }
  .nav-actions {
    display: flex;
    align-items: center;
    gap: 12px;
  }
  .status-indicator {
    display: inline-flex;
    align-items: center;
    gap: 7px;
    font-size: 12px;
    font-weight: 500;
    color: var(--text-2);
    padding: 5px 10px;
    border-radius: 999px;
    background: rgba(255, 255, 255, 0.04);
    border: 1px solid var(--hairline);
  }
  .dot {
    width: 6px;
    height: 6px;
    border-radius: 50%;
    background: var(--text-3);
  }
  .dot.ok { background: var(--ok); }
  .dot.bad { background: var(--danger); }

  /* Buttons */
  .btn {
    display: inline-flex;
    align-items: center;
    justify-content: center;
    gap: 7px;
    height: 36px;
    padding: 0 16px;
    border-radius: var(--radius-sm);
    font-size: 13px;
    font-weight: 500;
    letter-spacing: -0.01em;
    border: 1px solid transparent;
    cursor: pointer;
    transition: background 0.18s var(--ease), border-color 0.18s var(--ease), color 0.18s var(--ease), transform 0.14s var(--ease), opacity 0.18s var(--ease);
    white-space: nowrap;
  }
  .btn:active:not(:disabled) { transform: scale(0.98); }
  .btn:focus-visible { outline: 2px solid var(--accent); outline-offset: 2px; }
  .btn:disabled { opacity: 0.45; cursor: not-allowed; }
  .btn-primary { background: var(--text-1); color: var(--bg-0); font-weight: 600; }
  .btn-primary:hover:not(:disabled) { background: #FFFFFF; }
  .btn-accent { background: var(--accent); color: #FFFFFF; font-weight: 600; }
  .btn-accent:hover:not(:disabled) { background: var(--accent-hover); }
  .btn-ghost { background: transparent; color: var(--text-2); border-color: var(--hairline); }
  .btn-ghost:hover:not(:disabled) { background: var(--bg-3); color: var(--text-1); border-color: var(--hairline-strong); }
  .btn-danger { background: transparent; color: var(--danger); border-color: rgba(255, 69, 58, 0.22); }
  .btn-danger:hover:not(:disabled) { background: rgba(255, 69, 58, 0.12); border-color: rgba(255, 69, 58, 0.36); }
  .btn-sm { height: 30px; padding: 0 11px; font-size: 12px; border-radius: 7px; }
  .btn-icon { width: 32px; height: 32px; padding: 0; border-radius: 8px; }

  /* Inputs */
  .field {
    height: 40px;
    padding: 0 13px;
    background: var(--bg-2);
    border: 1px solid var(--hairline);
    border-radius: var(--radius-sm);
    color: var(--text-1);
    font-size: 14px;
    transition: border-color 0.2s var(--ease), background 0.2s var(--ease);
  }
  .field::placeholder { color: var(--text-3); }
  .field:hover { border-color: var(--hairline-strong); }
  .field:focus { outline: none; border-color: rgba(255, 255, 255, 0.34); background: var(--bg-3); }
  .field-mono { font-family: var(--font-mono); letter-spacing: 0.04em; font-size: 13px; }

  /* Segmented Control */
  .segmented {
    display: inline-flex;
    background: var(--bg-2);
    border: 1px solid var(--hairline);
    border-radius: var(--radius-sm);
    padding: 3px;
    gap: 2px;
  }
  .seg-btn {
    height: 32px;
    padding: 0 12px;
    border: 0;
    border-radius: 6px;
    background: transparent;
    color: var(--text-2);
    font-size: 12.5px;
    font-weight: 500;
    cursor: pointer;
    transition: background 0.18s var(--ease), color 0.18s var(--ease);
  }
  .seg-btn:hover { color: var(--text-1); }
  .seg-btn.active { background: var(--bg-3); color: var(--text-1); box-shadow: inset 0 0 0 1px var(--hairline-strong); }

  /* Cinematic Auth Gate */
  .auth-wrap {
    position: relative;
    z-index: 1;
    min-height: calc(100vh - 54px);
    display: flex;
    flex-direction: column;
    align-items: center;
    justify-content: center;
    padding: 48px 24px 80px;
    text-align: center;
  }
  .auth-eyebrow {
    font-size: 12px;
    font-weight: 600;
    letter-spacing: 0.12em;
    text-transform: uppercase;
    color: var(--accent);
    margin-bottom: 14px;
    animation: fadeUp 0.65s var(--ease) both;
  }
  .auth-title {
    font-size: clamp(2.15rem, 5vw, 3.4rem);
    font-weight: 700;
    letter-spacing: -0.04em;
    line-height: 1.06;
    margin: 0 0 16px;
    max-width: 14ch;
    animation: fadeUp 0.65s var(--ease) 0.06s both;
  }
  .auth-sub {
    font-size: 16px;
    line-height: 1.5;
    color: var(--text-2);
    max-width: 42ch;
    margin: 0 0 36px;
    animation: fadeUp 0.65s var(--ease) 0.12s both;
  }
  .auth-form {
    width: 100%;
    max-width: 440px;
    display: flex;
    flex-direction: column;
    gap: 12px;
    animation: fadeUp 0.65s var(--ease) 0.18s both;
  }
  .auth-input-group {
    position: relative;
    display: flex;
    align-items: center;
  }
  .auth-input-group .field {
    width: 100%;
    height: 48px;
    padding: 0 88px 0 16px;
    border-radius: var(--radius-md);
    font-size: 14px;
  }
  .auth-input-tools {
    position: absolute;
    right: 8px;
    display: flex;
    gap: 4px;
  }
  .auth-submit {
    height: 48px;
    border-radius: var(--radius-md);
    font-size: 15px;
  }
  .auth-err {
    min-height: 20px;
    font-size: 13px;
    color: var(--danger);
    margin-top: 4px;
  }

  /* Main Container & Editorial Bands */
  .main { position: relative; z-index: 1; }
  .band {
    border-bottom: 1px solid var(--hairline);
    padding: 64px 0;
  }
  .band-alt { background: var(--bg-1); }
  .container {
    max-width: 1180px;
    margin: 0 auto;
    padding: 0 24px;
  }

  /* Dashboard Hero & Open Telemetry Strip */
  .hero-band { padding: 56px 0 52px; }
  .hero-header {
    display: flex;
    align-items: flex-end;
    justify-content: space-between;
    gap: 24px;
    flex-wrap: wrap;
    margin-bottom: 44px;
  }
  .hero-eyebrow {
    font-size: 12px;
    font-weight: 600;
    letter-spacing: 0.1em;
    text-transform: uppercase;
    color: var(--text-3);
    margin-bottom: 10px;
  }
  .hero-title {
    font-size: clamp(1.9rem, 3.6vw, 2.85rem);
    font-weight: 700;
    letter-spacing: -0.038em;
    line-height: 1.08;
    margin: 0;
  }
  .hero-meta {
    font-size: 13px;
    color: var(--text-3);
    font-variant-numeric: tabular-nums;
  }

  .telemetry-strip {
    display: grid;
    grid-template-columns: repeat(4, 1fr);
    border-top: 1px solid var(--hairline);
    border-bottom: 1px solid var(--hairline);
  }
  .metric {
    padding: 28px 24px 28px 0;
    border-right: 1px solid var(--hairline);
    padding-left: 24px;
  }
  .metric:first-child { padding-left: 0; }
  .metric:last-child { border-right: 0; padding-right: 0; }
  .metric-label {
    font-size: 12px;
    font-weight: 500;
    color: var(--text-3);
    letter-spacing: 0.01em;
    margin-bottom: 10px;
  }
  .metric-value {
    font-size: clamp(1.5rem, 2.4vw, 2rem);
    font-weight: 600;
    letter-spacing: -0.03em;
    font-variant-numeric: tabular-nums;
    color: var(--text-1);
    line-height: 1.15;
  }
  .metric-sub {
    margin-top: 8px;
    font-size: 12.5px;
    color: var(--text-2);
    font-variant-numeric: tabular-nums;
  }
  .meter {
    margin-top: 14px;
    height: 2px;
    background: rgba(255, 255, 255, 0.08);
    border-radius: 2px;
    overflow: hidden;
  }
  .meter-fill {
    height: 100%;
    background: var(--text-1);
    border-radius: 2px;
    transition: width 0.6s var(--ease);
  }
  .meter-fill.accent { background: var(--accent); }
  .meter-fill.ok { background: var(--ok); }

  /* Section Headers */
  .section-head {
    display: flex;
    align-items: flex-end;
    justify-content: space-between;
    gap: 20px;
    flex-wrap: wrap;
    margin-bottom: 28px;
  }
  .section-title {
    font-size: clamp(1.35rem, 2.2vw, 1.75rem);
    font-weight: 600;
    letter-spacing: -0.03em;
    margin: 0 0 6px;
  }
  .section-desc {
    font-size: 14px;
    color: var(--text-2);
    margin: 0;
  }

  /* Composer Bars (Elevated Surface, Minimal Chrome) */
  .composer {
    background: var(--bg-2);
    border: 1px solid var(--hairline);
    border-radius: var(--radius-lg);
    padding: 20px;
    margin-bottom: 28px;
  }
  .composer-row {
    display: flex;
    align-items: center;
    gap: 12px;
    flex-wrap: wrap;
  }
  .composer-label {
    font-size: 11px;
    font-weight: 600;
    letter-spacing: 0.08em;
    text-transform: uppercase;
    color: var(--text-3);
    margin-bottom: 12px;
  }
  .stepper {
    display: inline-flex;
    align-items: center;
    gap: 8px;
    height: 40px;
    padding: 0 12px;
    background: var(--bg-1);
    border: 1px solid var(--hairline);
    border-radius: var(--radius-sm);
    font-size: 13px;
    color: var(--text-2);
  }
  .stepper input {
    width: 36px;
    background: transparent;
    border: 0;
    color: var(--text-1);
    font-weight: 600;
    font-size: 13px;
    text-align: center;
    font-variant-numeric: tabular-nums;
  }
  .stepper input:focus { outline: none; }

  /* Switch Toggle */
  .switch-wrap {
    display: inline-flex;
    align-items: center;
    gap: 9px;
    height: 40px;
    padding: 0 12px;
    border-radius: var(--radius-sm);
    border: 1px solid var(--hairline);
    background: var(--bg-1);
    font-size: 13px;
    color: var(--text-2);
    cursor: pointer;
    user-select: none;
  }
  .switch-wrap input { accent-color: var(--accent); width: 15px; height: 15px; cursor: pointer; }

  .result-banner {
    margin-top: 14px;
    padding: 12px 14px;
    border-radius: var(--radius-md);
    background: rgba(255, 255, 255, 0.03);
    border: 1px solid var(--hairline-strong);
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 12px;
    flex-wrap: wrap;
    font-size: 13px;
    animation: fadeUp 0.35s var(--ease) both;
  }

  /* Filter Toolbar */
  .toolbar {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 12px;
    flex-wrap: wrap;
    margin-bottom: 16px;
  }
  .search-wrap {
    position: relative;
    flex: 1;
    min-width: 220px;
    max-width: 340px;
  }
  .search-wrap svg {
    position: absolute;
    left: 12px;
    top: 50%;
    transform: translateY(-50%);
    color: var(--text-3);
    pointer-events: none;
  }
  .search-wrap .field {
    width: 100%;
    height: 36px;
    padding-left: 36px;
    font-size: 13px;
  }

  /* Open Hairline Data Tables */
  .table-wrap { width: 100%; overflow-x: auto; }
  table {
    width: 100%;
    border-collapse: collapse;
    font-size: 13.5px;
  }
  thead th {
    text-align: left;
    padding: 12px 10px;
    font-size: 11px;
    font-weight: 600;
    letter-spacing: 0.08em;
    text-transform: uppercase;
    color: var(--text-3);
    border-bottom: 1px solid var(--hairline-strong);
  }
  thead th:first-child, tbody td:first-child { padding-left: 0; }
  thead th:last-child, tbody td:last-child { padding-right: 0; text-align: right; }
  tbody tr {
    border-bottom: 1px solid var(--hairline);
    transition: background 0.16s var(--ease);
  }
  tbody tr:hover { background: rgba(255, 255, 255, 0.02); }
  tbody td {
    padding: 16px 10px;
    vertical-align: middle;
  }
  .key-code {
    font-family: var(--font-mono);
    font-size: 13px;
    font-weight: 500;
    color: var(--text-1);
    letter-spacing: 0.03em;
    user-select: all;
  }
  .sub-line {
    font-size: 12px;
    color: var(--text-2);
    margin-top: 4px;
    display: flex;
    align-items: center;
    gap: 6px;
    flex-wrap: wrap;
  }
  .tag {
    display: inline-flex;
    align-items: center;
    gap: 5px;
    font-size: 11px;
    font-weight: 600;
    letter-spacing: 0.02em;
    padding: 2px 8px;
    border-radius: 5px;
    border: 1px solid var(--hairline);
    color: var(--text-2);
    background: rgba(255, 255, 255, 0.03);
  }
  .tag-ok { color: var(--ok); border-color: rgba(48, 209, 88, 0.25); background: rgba(48, 209, 88, 0.08); }
  .tag-accent { color: var(--accent); border-color: rgba(244, 63, 115, 0.28); background: rgba(244, 63, 115, 0.09); }
  .tag-danger { color: var(--danger); border-color: rgba(255, 69, 58, 0.28); background: rgba(255, 69, 58, 0.08); }
  .row-actions {
    display: inline-flex;
    align-items: center;
    justify-content: flex-end;
    gap: 6px;
    flex-wrap: wrap;
  }
  .link-inline {
    color: var(--text-1);
    font-weight: 500;
    font-size: 13px;
    transition: color 0.16s var(--ease);
  }
  .link-inline:hover { color: var(--accent); }

  /* Diagnostics Feed */
  .log-list { border-top: 1px solid var(--hairline); }
  .log-item {
    display: flex;
    align-items: baseline;
    gap: 14px;
    padding: 13px 0;
    border-bottom: 1px solid var(--hairline);
    font-size: 13px;
  }
  .log-src {
    font-family: var(--font-mono);
    font-size: 11.5px;
    color: var(--text-3);
    min-width: 96px;
    flex-shrink: 0;
  }
  .log-msg { color: var(--text-2); word-break: break-word; }
  .empty-state {
    padding: 36px 0;
    text-align: center;
    color: var(--text-3);
    font-size: 14px;
  }

  /* Footer */
  .footer {
    padding: 36px 0 48px;
    font-size: 12px;
    color: var(--text-3);
  }
  .footer-inner {
    display: flex;
    justify-content: space-between;
    align-items: center;
    flex-wrap: wrap;
    gap: 12px;
  }

  /* Toast */
  .toast {
    position: fixed;
    right: 24px;
    bottom: 24px;
    z-index: 60;
    background: var(--bg-3);
    color: var(--text-1);
    border: 1px solid var(--hairline-strong);
    border-radius: var(--radius-md);
    padding: 11px 16px;
    font-size: 13px;
    font-weight: 500;
    box-shadow: 0 12px 32px rgba(0, 0, 0, 0.55);
    opacity: 0;
    transform: translateY(10px);
    pointer-events: none;
    transition: opacity 0.24s var(--ease), transform 0.24s var(--ease);
  }
  .toast.show { opacity: 1; transform: translateY(0); }

  /* Scroll Reveal & Animations */
  .reveal {
    opacity: 0;
    transform: translateY(14px);
    transition: opacity 0.6s var(--ease), transform 0.6s var(--ease);
  }
  .reveal.in { opacity: 1; transform: translateY(0); }

  @keyframes fadeUp {
    from { opacity: 0; transform: translateY(14px); }
    to { opacity: 1; transform: translateY(0); }
  }
  @keyframes spin {
    to { transform: rotate(360deg); }
  }
  .spinning svg { animation: spin 0.7s linear infinite; }

  /* Responsive Design */
  @media (max-width: 960px) {
    .telemetry-strip { grid-template-columns: repeat(2, 1fr); }
    .metric { padding: 22px 16px; border-bottom: 1px solid var(--hairline); }
    .metric:nth-child(2n) { border-right: 0; }
    .metric:nth-child(odd) { padding-left: 0; }
    .metric:nth-last-child(-n+2) { border-bottom: 0; }
  }
  @media (max-width: 720px) {
    .nav-links { display: none; }
    .nav-inner, .container { padding: 0 16px; }
    .band { padding: 44px 0; }
    .hero-band { padding: 36px 0 36px; }
    .telemetry-strip { grid-template-columns: 1fr; }
    .metric { padding: 18px 0; border-right: 0; border-bottom: 1px solid var(--hairline); }
    .metric:last-child { border-bottom: 0; }
    .composer { padding: 16px; }
    .composer-row > * { width: 100%; }
    .segmented { width: 100%; justify-content: space-between; }
    .seg-btn { flex: 1; }
    .search-wrap { max-width: none; }
    .status-indicator span { display: none; }
    thead { display: none; }
    tbody tr { display: block; padding: 14px 0; }
    tbody td { display: block; padding: 4px 0; text-align: left !important; }
    .row-actions { justify-content: flex-start; margin-top: 8px; }
  }
  @media (prefers-reduced-motion: reduce) {
    *, *::before, *::after { animation-duration: 0.01ms !important; transition-duration: 0.01ms !important; scroll-behavior: auto !important; }
    .reveal { opacity: 1; transform: none; }
  }
</style>
</head>
<body>
  <div class="ambient-light" aria-hidden="true"></div>

  <header class="nav">
    <div class="nav-inner">
      <a href="#overview" class="brand">
        <span class="brand-mark" aria-hidden="true">
          <svg width="13" height="13" viewBox="0 0 16 16" fill="none"><path d="M3 4.5h10M8 4.5v7.5" stroke="currentColor" stroke-width="2" stroke-linecap="round"/></svg>
        </span>
        <span>FapFeed</span>
      </a>

      <nav class="nav-links hidden" id="navLinks" aria-label="Primary">
        <a href="#overview" class="active">Overview</a>
        <a href="#licenses">Licenses</a>
        <a href="#watchit">Watchit</a>
        <a href="#seedr">Seedr</a>
      <a href="#ig-bot">IG Bot</a>
        <a href="#diagnostics">Diagnostics</a>
      </nav>

      <div class="nav-actions">
        <div class="status-indicator hidden" id="navStatus">
          <i class="dot" id="navDot"></i>
          <span id="navStatusText">Connecting</span>
        </div>
        <button type="button" class="btn btn-ghost btn-icon hidden" id="refreshBtn" title="Refresh" aria-label="Refresh">
          <svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="M21 12a9 9 0 1 1-2.64-6.36"/><polyline points="21 3 21 9 15 9"/></svg>
        </button>
        <button type="button" class="btn btn-ghost btn-sm hidden" id="logoutBtn">Sign Out</button>
      </div>
    </div>
  </header>

  <!-- Cinematic Minimal Sign-In -->
  <section id="loginBox" class="auth-wrap">
    <div class="auth-eyebrow">FapFeed Infrastructure</div>
    <h1 class="auth-title">Command, refined.</h1>
    <p class="auth-sub">Authenticate with your Admin License Key to manage devices, keys, Watchit media pipelines, Seedr storage, and live VPS telemetry.</p>
    <form class="auth-form" id="loginForm">
      <div class="auth-input-group">
        <input id="keyInput" class="field field-mono" type="password" autocomplete="off" spellcheck="false" placeholder="TT-XXXX-XXXX-XXXX" aria-label="Admin License Key">
        <div class="auth-input-tools">
          <button type="button" class="btn btn-ghost btn-sm" id="pasteBtn" title="Paste">Paste</button>
        </div>
      </div>
      <button type="submit" class="btn btn-primary auth-submit" id="loginBtn">Continue</button>
      <div id="loginErr" class="auth-err" role="alert"></div>
    </form>
  </section>

  <!-- Main Command Interface -->
  <main id="dash" class="main hidden">
    <!-- Hero & Open Telemetry Strip -->
    <section id="overview" class="band hero-band">
      <div class="container">
        <div class="hero-header reveal in">
          <div>
            <div class="hero-eyebrow">Control Plane</div>
            <h1 class="hero-title">System Overview</h1>
          </div>
          <div class="hero-meta" id="lastSyncText">Synced just now</div>
        </div>
        <div class="telemetry-strip reveal in" id="statsGrid"></div>
      </div>
    </section>

    <!-- Licenses Section -->
    <section id="licenses" class="band band-alt">
      <div class="container reveal">
        <div class="section-head">
          <div>
            <h2 class="section-title">License Registry</h2>
            <p class="section-desc">Issue access keys, inspect bound devices, and adjust entitlements in real time.</p>
          </div>
        </div>

        <div class="composer">
          <div class="composer-label">Issue New Key</div>
          <div class="composer-row">
            <div class="segmented" id="durSeg" role="group" aria-label="Duration">
              <button type="button" class="seg-btn" data-dur="24h">24h</button>
              <button type="button" class="seg-btn" data-dur="7d">7d</button>
              <button type="button" class="seg-btn active" data-dur="30d">30d</button>
              <button type="button" class="seg-btn" data-dur="lifetime">Lifetime</button>
            </div>
            <div class="stepper" title="Maximum bound devices">
              <span>Devices</span>
              <button type="button" class="btn btn-ghost btn-icon" id="devMinus" style="width:24px;height:24px;border-radius:6px" aria-label="Decrease devices">-</button>
              <input id="genMax" type="number" min="1" max="10" value="1">
              <button type="button" class="btn btn-ghost btn-icon" id="devPlus" style="width:24px;height:24px;border-radius:6px" aria-label="Increase devices">+</button>
            </div>
            <input id="genNote" class="field" placeholder="Note or recipient (optional)" style="flex:1;min-width:180px">
            <label class="switch-wrap">
              <input type="checkbox" id="genAdmin">
              <span>Admin Role</span>
            </label>
            <button type="button" class="btn btn-primary" id="genBtn">Generate Key</button>
          </div>
          <div id="genOut" class="hidden"></div>
        </div>

        <div class="toolbar">
          <div class="search-wrap">
            <svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"><circle cx="11" cy="11" r="8"/><path d="m21 21-4.3-4.3"/></svg>
            <input id="keySearch" class="field" placeholder="Search keys, notes, or devices...">
          </div>
          <div class="segmented" id="keyFilterSeg" role="group" aria-label="Filter keys">
            <button type="button" class="seg-btn active" data-filter="all">All</button>
            <button type="button" class="seg-btn" data-filter="active">Active</button>
            <button type="button" class="seg-btn" data-filter="admin">Admin</button>
            <button type="button" class="seg-btn" data-filter="revoked">Revoked</button>
          </div>
        </div>

        <div class="table-wrap">
          <table id="keysTable"></table>
        </div>
      </div>
    </section>

    <!-- Watchit Media Pipeline Section -->
    <section id="watchit" class="band">
      <div class="container reveal">
        <div class="section-head">
          <div>
            <h2 class="section-title">Watchit Studio</h2>
            <p class="section-desc">Server-side yt-dlp and ffmpeg ingestion. Paste any supported URL to publish an instant stream and download link.</p>
          </div>
        </div>

        <div class="composer">
          <div class="composer-label">Ingest Video on VPS · AES-256-CTR Encrypted → Seedr</div>
          <div class="composer-row">
            <input id="wiUrl" class="field" placeholder="https://... (Pornhub, Eporner, BangBros, Brazzers, Rule34Video, Reddit, X, MP4/M3U8)" style="flex:2;min-width:240px">
            <input id="wiTitle" class="field" placeholder="Custom title (optional)" style="flex:1;min-width:140px">
            <div class="segmented" id="wiQualSeg" role="group" aria-label="Quality">
              <button type="button" class="seg-btn active" data-qual="best">Best / 4K</button>
              <button type="button" class="seg-btn" data-qual="1080p">1080p</button>
              <button type="button" class="seg-btn" data-qual="720p">720p</button>
            </div>
            <div class="segmented" id="wiTtlSeg" role="group" aria-label="Expiry">
              <button type="button" class="seg-btn" data-ttl="86400">24h</button>
              <button type="button" class="seg-btn active" data-ttl="604800">7d</button>
              <button type="button" class="seg-btn" data-ttl="2592000">30d</button>
            </div>
            <button type="button" class="btn btn-accent" id="wiBtn">Create Link</button>
          </div>
          <div class="composer-row" style="margin-top:12px;padding-top:12px;border-top:1px solid var(--hairline)">
            <input id="wiFileInput" type="file" accept="video/*,.mkv,.mp4,.mov,.webm,.avi,.m4v,.ts,.flv" class="hidden">
            <button type="button" class="btn btn-ghost" id="wiPickFileBtn">Choose Video File (.mp4, .mkv, .mov, .webm...)</button>
            <span id="wiFileName" class="muted" style="flex:1;min-width:180px">No file selected (up to 1.2 GB)</span>
            <button type="button" class="btn btn-primary" id="wiUploadBtn" disabled>Upload &amp; Encrypt</button>
          </div>
          <div id="wiOut" class="hidden"></div>
        </div>

        <div class="table-wrap">
          <table id="wiTable"></table>
        </div>
      </div>
    </section>

    <!-- Seedr Storage & Account Management Section -->
    <section id="seedr" class="band band-alt">
      <div class="container reveal">
        <div class="section-head">
          <div>
            <h2 class="section-title">Seedr Storage</h2>
            <p class="section-desc">Monitor remaining Seedr cloud quota, purge temporary encrypted drops, or switch the linked Seedr account.</p>
          </div>
          <div class="row-actions">
            <button type="button" class="btn btn-ghost btn-sm" id="seedrRefreshBtn">Refresh Space</button>
            <button type="button" class="btn btn-danger btn-sm" id="seedrPurgeBtn">Purge tt_drops</button>
          </div>
        </div>

        <div class="telemetry-strip" id="seedrStatsGrid" style="margin-bottom:28px">
          <div class="metric"><div class="metric-label">Seedr Account</div><div class="metric-value">Loading...</div><div class="metric-sub">Checking storage quota</div></div>
        </div>

        <div class="composer">
          <div class="composer-label">Change Linked Seedr Account</div>
          <div class="composer-row">
            <input id="seedrEmail" class="field" type="email" autocomplete="off" placeholder="Seedr account email" style="flex:1;min-width:200px">
            <input id="seedrPass" class="field" type="password" autocomplete="new-password" placeholder="Seedr account password" style="flex:1;min-width:180px">
            <button type="button" class="btn btn-primary" id="seedrSaveBtn">Verify &amp; Link Account</button>
            <button type="button" class="btn btn-ghost" id="seedrResetBtn" title="Revert to Worker default environment secret">Reset Default</button>
          </div>
          <div id="seedrOut" class="hidden"></div>
        </div>
      </div>
    </section>

    <!-- Instagram !goon Auto-Responder Bot Section -->
    <section id="ig-bot" class="band">
      <div class="container reveal">
        <div class="section-head">
          <div>
            <h2 class="section-title">Instagram !goon Bot</h2>
            <p class="section-desc">24/7 burner-account DM auto-responder. Users DM <code>!goon #tag</code> and the bot sends 5 videos or images directly from X &amp; Rule34.</p>
          </div>
          <div class="row-actions">
            <label class="btn btn-ghost btn-sm" style="display:inline-flex;align-items:center;gap:8px;cursor:pointer">
              <input type="checkbox" id="igBotEnabled" style="accent-color:#ff2d55;width:16px;height:16px">
              <span id="igBotToggleLabel">Bot Off</span>
            </label>
            <button type="button" class="btn btn-ghost btn-sm" id="igBotRefreshBtn">Refresh</button>
          </div>
        </div>

        <div class="telemetry-strip" id="igBotStats" style="margin-bottom:24px">
          <div class="metric"><div class="metric-label">Status</div><div class="metric-value" id="igBotStateVal">Stopped</div><div class="metric-sub" id="igBotAcctSub">No burner account linked</div></div>
          <div class="metric"><div class="metric-label">Commands Served</div><div class="metric-value" id="igBotCmdVal">0</div><div class="metric-sub" id="igBotLastCmd">Waiting for !goon #tag</div></div>
          <div class="metric"><div class="metric-label">Delivery</div><div class="metric-value" id="igBotModeVal">Direct Media</div><div class="metric-sub">5 permanent videos/images</div></div>
        </div>

        <div class="composer">
          <div class="composer-label">Burner Instagram Login &amp; Source Credentials</div>
          <div class="composer-row" style="margin-bottom:10px">
            <input id="igBotUser" class="field" autocomplete="off" placeholder="Burner IG username" style="flex:1;min-width:170px">
            <input id="igBotPass" class="field" type="password" autocomplete="new-password" placeholder="Burner IG password (leave blank to keep)" style="flex:1;min-width:200px">
            <select id="igBotDelivery" class="field" style="min-width:170px">
              <option value="direct">Direct Media (5 Videos/Images)</option>
              <option value="link">Private Gallery Link (/g/...)</option>
            </select>
            <input id="igBotCount" class="field" type="number" min="1" max="8" value="5" style="width:90px" title="Items per command">
          </div>
          <div class="composer-row" style="margin-bottom:10px">
            <input id="igBotXAuth" class="field" type="password" autocomplete="new-password" placeholder="X auth_token (leave blank to keep)" style="flex:1;min-width:180px">
            <input id="igBotXCt0" class="field" type="password" autocomplete="new-password" placeholder="X ct0 (leave blank to keep)" style="flex:1;min-width:180px">
          </div>
          <div class="composer-row" style="margin-bottom:10px">
            <input id="igBotR34Uid" class="field" autocomplete="off" placeholder="Rule34 User ID" style="flex:1;min-width:150px">
            <input id="igBotR34Key" class="field" type="password" autocomplete="new-password" placeholder="Rule34 API Key (leave blank to keep)" style="flex:2;min-width:220px">
            <button type="button" class="btn btn-primary" id="igBotSaveBtn">Save &amp; Sync Live</button>
          </div>
          <div class="composer-row">
            <input id="igBotTestCmd" class="field" value="!goon #nsfw" placeholder="!goon #tag" style="flex:1;min-width:180px">
            <button type="button" class="btn btn-ghost" id="igBotTestBtn">Test Dry Run</button>
          </div>
          <div id="igBotOut" class="hidden" style="margin-top:10px;font-size:13px;color:#a1a1a6"></div>
        </div>
      </div>
    </section>

    <!-- Source Health & Remote Config Section -->
    <section id="config" class="band">
      <div class="container reveal">
        <div class="section-head">
          <div>
            <h2 class="section-title">Sources &amp; Remote Config</h2>
            <p class="section-desc">Live upstream source health, in-app announcements, maintenance mode, and AltStore/SideStore distribution.</p>
          </div>
          <div class="row-actions">
            <button type="button" class="btn btn-ghost btn-sm" id="sourcesRefreshBtn">Check Sources</button>
            <button type="button" class="btn btn-ghost btn-sm" id="copyAltstoreBtn">Copy AltStore Source URL</button>
          </div>
        </div>

        <div class="row-actions" id="sourcesGrid" style="justify-content:flex-start;margin-bottom:24px">
          <span class="tag">Checking sources...</span>
        </div>

        <div class="composer">
          <div class="composer-label">Live Remote Config (Pushes Instantly to iOS &amp; Android)</div>
          <div class="composer-row">
            <input id="cfgAnn" class="field" placeholder="In-app announcement banner (leave blank to clear)" style="flex:2;min-width:220px">
            <input id="cfgMinVer" class="field field-mono" placeholder="Min version (e.g. 1.7.1)" style="width:180px">
            <input id="cfgMaint" class="field" placeholder="Maintenance lock message (leave blank = off)" style="flex:1;min-width:200px">
            <button type="button" class="btn btn-primary" id="cfgSaveBtn">Save Config</button>
          </div>
          <div id="cfgOut" class="hidden"></div>
        </div>
      </div>
    </section>

    <!-- Diagnostics Section -->
    <section id="diagnostics" class="band band-alt">
      <div class="container reveal">
        <div class="section-head">
          <div>
            <h2 class="section-title">Diagnostics</h2>
            <p class="section-desc">Recent client telemetry errors reported by iOS and Android builds.</p>
          </div>
          <button type="button" class="btn btn-ghost btn-sm" id="clearErrBtn">Clear Log</button>
        </div>
        <div id="errBox"></div>
      </div>
    </section>

    <footer class="footer">
      <div class="container footer-inner">
        <span>FapFeed Command · Cloudflare D1 + Zero-Log GCP Media Node</span>
        <span>RAM-only transcode cache · No access logging</span>
      </div>
    </footer>
  </main>

  <div id="toast" class="toast" role="status" aria-live="polite"></div>

<script>
const SKEY = "tt_admin_key";
let selectedDur = "30d";
let selectedWiQual = "best";
let selectedWiTtl = 604800;
let keyFilter = "all";
let cachedKeys = [];
let currentAdminKey = "";
let toastTimer = null;
let revealObserver = null;

function adminKey() { return sessionStorage.getItem(SKEY) || ""; }

function showToast(msg) {
  const el = document.getElementById("toast");
  if (!el) return;
  el.textContent = msg;
  el.classList.add("show");
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => el.classList.remove("show"), 2600);
}

async function copyText(text, label) {
  if (!text) return;
  try {
    if (navigator.clipboard && navigator.clipboard.writeText) {
      await navigator.clipboard.writeText(text);
      showToast(label || "Copied to clipboard");
      return;
    }
  } catch {}
  try {
    const ta = document.createElement("textarea");
    ta.value = text;
    ta.setAttribute("readonly", "");
    ta.style.position = "fixed";
    ta.style.opacity = "0";
    document.body.appendChild(ta);
    ta.select();
    const ok = document.execCommand("copy");
    document.body.removeChild(ta);
    showToast(ok ? (label || "Copied to clipboard") : "Copy failed");
  } catch {
    showToast("Copy failed");
  }
}

async function pasteKey() {
  try {
    const txt = await navigator.clipboard.readText();
    if (txt) {
      document.getElementById("keyInput").value = txt.trim();
      showToast("Key pasted");
    }
  } catch {
    showToast("Clipboard permission denied — paste manually");
  }
}

function setDur(v) {
  selectedDur = v;
  document.querySelectorAll("#durSeg .seg-btn").forEach((b) => b.classList.toggle("active", b.dataset.val === v));
}

function setKeyFilter(v) {
  keyFilter = v;
  document.querySelectorAll("#keyFilterSeg .seg-btn").forEach((b) => b.classList.toggle("active", b.dataset.val === v));
  renderKeys();
}

function esc(s) {
  return String(s || "").replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[c]));
}

function fmtUptime(sec) {
  const s = Number(sec || 0);
  const d = Math.floor(s / 86400);
  const h = Math.floor((s % 86400) / 3600);
  const m = Math.floor((s % 3600) / 60);
  if (d > 0) return d + "d " + h + "h uptime";
  if (h > 0) return h + "h " + m + "m uptime";
  return Math.max(1, m) + "m uptime";
}

function fmtAgo(ts) {
  if (!ts) return "";
  const diff = Math.max(0, Math.floor(Date.now() / 1000) - Number(ts));
  if (diff < 60) return "just now";
  if (diff < 3600) return Math.floor(diff / 60) + "m ago";
  if (diff < 86400) return Math.floor(diff / 3600) + "h ago";
  return Math.floor(diff / 86400) + "d ago";
}

async function api(path, opts = {}) {
  const headers = Object.assign({ "X-Admin-Key": adminKey() }, opts.headers || {});
  if (opts.body && !headers["Content-Type"]) headers["Content-Type"] = "application/json";
  const r = await fetch(path, { ...opts, headers });
  const j = await r.json().catch(() => ({ ok: false, error: "HTTP " + r.status }));
  if (!r.ok) throw new Error(j.error || ("HTTP " + r.status));
  return j;
}

async function login() {
  const k = document.getElementById("keyInput").value.trim();
  const errEl = document.getElementById("loginErr");
  const btn = document.getElementById("loginBtn");
  if (!k) { errEl.textContent = "Enter your Admin License Key."; return; }
  btn.disabled = true;
  btn.textContent = "Verifying...";
  errEl.textContent = "";
  sessionStorage.setItem(SKEY, k);
  try {
    await loadOverview(false);
    loadSeedr(false);
    loadSourcesAndConfig();
  } catch (e) {
    sessionStorage.removeItem(SKEY);
    errEl.textContent = e.message;
  } finally {
    btn.disabled = false;
    btn.textContent = "Continue";
  }
}

function logout() {
  sessionStorage.removeItem(SKEY);
  location.reload();
}

function initReveals() {
  if (revealObserver) revealObserver.disconnect();
  const els = document.querySelectorAll(".reveal");
  if ("IntersectionObserver" in window) {
    revealObserver = new IntersectionObserver((entries) => {
      entries.forEach((e) => { if (e.isIntersecting) e.target.classList.add("in"); });
    }, { threshold: 0, rootMargin: "160px 0px" });
    els.forEach((el) => revealObserver.observe(el));
  }
  // Guaranteed visibility fallback so tall sections never stay hidden
  setTimeout(() => {
    document.querySelectorAll(".reveal").forEach((el) => el.classList.add("in"));
  }, 350);
}

async function loadOverview(isManual) {
  const refBtn = document.getElementById("refreshBtn");
  if (isManual) refBtn.classList.add("spinning");
  try {
    const d = await api("/v1/admin/dashboard/overview");
    currentAdminKey = d.currentAdminKey || "";
    document.getElementById("loginBox").classList.add("hidden");
    document.getElementById("dash").classList.remove("hidden");
    document.getElementById("navLinks").classList.remove("hidden");
    document.getElementById("navStatus").classList.remove("hidden");
    document.getElementById("refreshBtn").classList.remove("hidden");
    document.getElementById("logoutBtn").classList.remove("hidden");

    const vs = d.vpsStats || {};
    const dot = document.getElementById("navDot");
    dot.className = "dot " + (d.vpsOnline ? "ok" : "bad");
    document.getElementById("navStatusText").textContent = d.vpsOnline ? "VPS Online" : "VPS Offline";
    document.getElementById("lastSyncText").textContent = "Updated " + new Date().toLocaleTimeString([], { hour: "2-digit", minute: "2-digit", second: "2-digit" });

    const memUsedPct = vs.memTotalMB ? Math.min(100, Math.round(((vs.memTotalMB - vs.memFreeMB) / vs.memTotalMB) * 100)) : 0;
    const watchitPct = Math.min(100, Math.round(((vs.watchitMB || 0) / 35840) * 100));
    const activeCount = d.keys.filter((k) => !k.revoked).length;
    const activePct = d.keys.length ? Math.round((activeCount / d.keys.length) * 100) : 0;

    document.getElementById("statsGrid").innerHTML = [
      {
        label: "Media Node",
        value: d.vpsOnline ? "Operational" : "Offline",
        sub: d.vpsOnline ? ("Load " + (vs.loadAvg || []).join(" · ") + " · " + fmtUptime(vs.uptimeSec)) : "Check GCP instance",
        pct: d.vpsOnline ? 100 : 0,
        cls: d.vpsOnline ? "ok" : ""
      },
      {
        label: "Memory Headroom",
        value: d.vpsOnline ? (vs.memFreeMB + " MB") : "—",
        sub: d.vpsOnline ? ("of " + vs.memTotalMB + " MB · RAM cache " + (vs.ramCacheMB || 0) + " MB") : "Unavailable",
        pct: memUsedPct,
        cls: ""
      },
      {
        label: "Watchit Storage",
        value: (vs.watchitCount || 0) + " videos",
        sub: (vs.watchitMB || 0) + " MB used · Redis " + (vs.redisKeys || 0) + " cached",
        pct: Math.max(watchitPct, (vs.watchitCount || 0) > 0 ? 4 : 0),
        cls: "accent"
      },
      {
        label: "Active Licenses",
        value: activeCount + " / " + d.keys.length,
        sub: d.keys.filter((k) => k.admin && !k.revoked).length + " admin · " + d.keys.filter((k) => k.revoked).length + " revoked",
        pct: activePct,
        cls: ""
      }
    ].map((m) =>
      '<div class="metric">' +
        '<div class="metric-label">' + m.label + '</div>' +
        '<div class="metric-value">' + m.value + '</div>' +
        '<div class="metric-sub">' + m.sub + '</div>' +
        '<div class="meter"><div class="meter-fill ' + m.cls + '" style="width:' + m.pct + '%"></div></div>' +
      '</div>'
    ).join("");

    cachedKeys = d.keys || [];
    renderKeys();
    renderWatchit(d.watchit || []);
    renderErrors(d.errors || []);
    initReveals();
    if (isManual) showToast("Telemetry refreshed");
  } finally {
    refBtn.classList.remove("spinning");
  }
}

function renderKeys() {
  const q = (document.getElementById("keySearch").value || "").trim().toLowerCase();
  const filtered = cachedKeys.filter((k) => {
    if (keyFilter === "active" && k.revoked) return false;
    if (keyFilter === "admin" && !k.admin) return false;
    if (keyFilter === "revoked" && !k.revoked) return false;
    if (!q) return true;
    const hay = [k.key, k.note, ...Object.values(k.devices || {}).map((x) => (x.model || "") + " " + (x.ios || ""))].join(" ").toLowerCase();
    return hay.includes(q);
  });

  const table = document.getElementById("keysTable");
  if (!filtered.length) {
    table.innerHTML = '<tbody><tr><td colspan="4" class="empty-state">No license keys match your filter.</td></tr></tbody>';
    return;
  }

  table.innerHTML =
    '<thead><tr><th>License Key</th><th>Entitlement</th><th>Bound Devices</th><th>Actions</th></tr></thead><tbody>' +
    filtered.map((k) => {
      const devList = Object.values(k.devices || {});
      const devHtml = devList.length
        ? devList.map((x) => {
            const seen = fmtAgo(x.lastSeen || x.seenAt);
            return '<div class="sub-line"><span>' + esc(x.model || "Device") + '</span><span>·</span><span>' + esc(x.ios || "?") + '</span><span>·</span><span>v' + esc(x.app || "1.0") + '</span>' + (seen ? '<span>·</span><span>' + seen + '</span>' : '') + '</div>';
          }).join("")
        : '<div class="sub-line">Unbound</div>';

      const statusTag = k.revoked
        ? '<span class="tag tag-danger">Revoked</span>'
        : k.lifetime
          ? '<span class="tag tag-ok">Lifetime</span>'
          : '<span class="tag">' + esc(k.durationLabel || "Active") + '</span>';

      const isSelf = k.key === currentAdminKey;
      const roleTag = (k.admin ? '<span class="tag tag-accent">Admin</span>' : '<span class="tag">Standard</span>') +
        (isSelf ? ' <span class="tag tag-ok">Current</span>' : '');
      const safeKey = esc(k.key);
      return (
        '<tr>' +
          '<td><div class="key-code">' + safeKey + '</div><div class="sub-line">' + statusTag + (k.note ? '<span>' + esc(k.note) + '</span>' : '') + '</div></td>' +
          '<td>' + roleTag + '</td>' +
          '<td><div style="font-variant-numeric:tabular-nums">' + (k.deviceIds || []).length + ' / ' + (k.maxDevices || 1) + '</div>' + devHtml + '</td>' +
          '<td><div class="row-actions">' +
            '<button type="button" class="btn btn-ghost btn-sm" data-copy="' + safeKey + '" data-copy-label="Key copied">Copy</button>' +
            '<button type="button" class="btn btn-ghost btn-sm" data-key="' + safeKey + '" data-key-action="unbind">Unbind</button>' +
            '<button type="button" class="btn btn-ghost btn-sm" data-key="' + safeKey + '" data-key-action="extend30d">+30d</button>' +
            (isSelf ? '' :
              '<button type="button" class="btn ' + (k.revoked ? 'btn-ghost' : 'btn-danger') + ' btn-sm" data-key="' + safeKey + '" data-key-action="' + (k.revoked ? 'unrevoke' : 'revoke') + '">' + (k.revoked ? 'Restore' : 'Revoke') + '</button>' +
              '<button type="button" class="btn btn-danger btn-sm" data-key="' + safeKey + '" data-key-action="delete">Delete</button>'
            ) +
          '</div></td>' +
        '</tr>'
      );
    }).join("") + '</tbody>';
}

function renderWatchit(items) {
  const table = document.getElementById("wiTable");
  if (!items.length) {
    table.innerHTML = '<tbody><tr><td colspan="4" class="empty-state">No Watchit links published yet. Paste a video URL above to create one.</td></tr></tbody>';
    return;
  }
  table.innerHTML =
    '<thead><tr><th>Title</th><th>Storage</th><th>Size</th><th>Actions</th></tr></thead><tbody>' +
    items.map((w) => {
      const safeId = esc(w.id);
      const safeWatch = esc(w.watchUrl);
      const safeDl = esc(w.downloadUrl);
      const mb = ((w.size || 0) / 1048576).toFixed(1) + " MB";
      const h = Number(w.height || 0);
      const qBadge = h >= 2160 ? "4K" : h >= 1440 ? "1440p" : h >= 1080 ? "1080p" : h >= 720 ? "720p" : (h > 0 ? (h + "p") : "");
      const modeLabel = w.mode === "seedr_enc" ? "SEEDR · E2EE" : w.mode === "vps_enc" ? "VPS · E2EE" : esc((w.mode || "vps").toUpperCase());
      return (
        '<tr>' +
          '<td><div style="font-weight:500">' + esc(w.title || w.filename || w.id) + (qBadge ? ' <span class="tag tag-accent" style="margin-left:6px">' + qBadge + '</span>' : '') + '</div><div class="sub-line"><a class="link-inline" target="_blank" rel="noopener" href="' + safeWatch + '">Open Stream</a><span>·</span><a class="link-inline" target="_blank" rel="noopener" href="' + safeDl + '">Direct Download</a></div></td>' +
          '<td><span class="tag tag-ok">' + modeLabel + '</span></td>' +
          '<td style="font-variant-numeric:tabular-nums;color:var(--text-2)">' + mb + '</td>' +
          '<td><div class="row-actions">' +
            '<button type="button" class="btn btn-ghost btn-sm" data-copy="' + safeWatch + '" data-copy-label="Watch URL copied">Copy Watch</button>' +
            '<button type="button" class="btn btn-ghost btn-sm" data-copy="' + safeDl + '" data-copy-label="Download URL copied">Copy DL</button>' +
            '<button type="button" class="btn btn-danger btn-sm" data-watchit-del="' + safeId + '">Delete</button>' +
          '</div></td>' +
        '</tr>'
      );
    }).join("") + '</tbody>';
}

function renderErrors(errors) {
  const box = document.getElementById("errBox");
  if (!errors.length) {
    box.innerHTML = '<div class="empty-state">All systems nominal. No recent errors recorded.</div>';
    return;
  }
  box.innerHTML = '<div class="log-list">' + errors.map((e) => {
    const src = esc(e.source || "client");
    const detail = esc(e.detail || e.message || (typeof e === "string" ? e : JSON.stringify(e)));
    const metaParts = [];
    if (e.model) metaParts.push(esc(e.model));
    if (e.ios) metaParts.push(esc(String(e.ios).toLowerCase().startsWith("android") ? e.ios : ("iOS " + e.ios)));
    if (e.app) metaParts.push("v" + esc(e.app));
    if (e.at) metaParts.push(fmtAgo(e.at));
    const metaHtml = metaParts.length ? '<span class="muted" style="font-size:12px;margin-left:auto;white-space:nowrap">' + metaParts.join(" · ") + '</span>' : '';
    return '<div class="log-item" style="flex-wrap:wrap"><span class="log-src" style="color:var(--text-1);font-weight:600">' + src + '</span><span class="log-msg">' + detail + '</span>' + metaHtml + '</div>';
  }).join("") + '</div>';
}

function fmtBytes(bytes) {
  const b = Number(bytes || 0);
  if (b >= 1073741824) return (b / 1073741824).toFixed(2) + " GB";
  if (b >= 1048576) return (b / 1048576).toFixed(1) + " MB";
  return Math.round(b / 1024) + " KB";
}

function renderSeedr(s) {
  const grid = document.getElementById("seedrStatsGrid");
  if (!grid) return;
  if (!s || !s.linked) {
    grid.innerHTML = '<div class="metric"><div class="metric-label">Seedr Account</div><div class="metric-value">Not Linked</div><div class="metric-sub">Enter your Seedr email and password below to connect.</div></div>';
    return;
  }
  if (!s.ok) {
    grid.innerHTML = '<div class="metric"><div class="metric-label">Seedr Account</div><div class="metric-value" style="color:var(--danger)">Auth Error</div><div class="metric-sub">' + esc(s.email || "") + ' · ' + esc(s.error || "Check credentials") + '</div></div>';
    return;
  }
  const pct = s.spaceMax > 0 ? Math.min(100, Math.round((s.spaceUsed / s.spaceMax) * 100)) : 0;
  const srcLabel = s.source === "custom" ? "Custom Linked" : "Default Secret";
  grid.innerHTML = [
    {
      label: "Linked Account",
      value: esc(s.email),
      sub: srcLabel + (s.updatedAt ? (" · updated " + fmtAgo(s.updatedAt)) : ""),
      pct: 100,
      cls: "ok"
    },
    {
      label: "Space Available",
      value: fmtBytes(s.spaceFree),
      sub: fmtBytes(s.spaceUsed) + " used of " + fmtBytes(s.spaceMax) + " (" + pct + "%)",
      pct: pct,
      cls: pct > 85 ? "accent" : "ok"
    },
    {
      label: "Root Contents",
      value: (s.folderCount || 0) + " folders",
      sub: (s.fileCount || 0) + " root files",
      pct: Math.min(100, ((s.folderCount || 0) + (s.fileCount || 0)) * 10),
      cls: ""
    }
  ].map((m) =>
    '<div class="metric">' +
      '<div class="metric-label">' + m.label + '</div>' +
      '<div class="metric-value" style="font-size:clamp(1.2rem,2vw,1.65rem);word-break:break-all">' + m.value + '</div>' +
      '<div class="metric-sub">' + m.sub + '</div>' +
      '<div class="meter"><div class="meter-fill ' + m.cls + '" style="width:' + m.pct + '%"></div></div>' +
    '</div>'
  ).join("");
}

async function loadSeedr(isManual) {
  const btn = document.getElementById("seedrRefreshBtn");
  if (isManual && btn) { btn.disabled = true; btn.textContent = "Checking..."; }
  try {
    const s = await api("/v1/admin/dashboard/seedr");
    renderSeedr(s);
    if (isManual) showToast("Seedr storage updated");
  } catch (e) {
    renderSeedr({ linked: true, ok: false, error: e.message });
    if (isManual) showToast(e.message);
  } finally {
    if (isManual && btn) { btn.disabled = false; btn.textContent = "Refresh Space"; }
  }
}

async function saveSeedrAccount() {
  const email = (document.getElementById("seedrEmail").value || "").trim();
  const password = document.getElementById("seedrPass").value || "";
  const out = document.getElementById("seedrOut");
  const btn = document.getElementById("seedrSaveBtn");
  if (!email || !password) {
    out.className = "result-banner";
    out.innerHTML = '<span style="color:var(--danger)">Enter both Seedr email and password.</span>';
    return;
  }
  btn.disabled = true;
  btn.textContent = "Verifying...";
  out.className = "hidden";
  try {
    const s = await api("/v1/admin/dashboard/seedr", {
      method: "POST",
      body: JSON.stringify({ email, password })
    });
    document.getElementById("seedrEmail").value = "";
    document.getElementById("seedrPass").value = "";
    renderSeedr(s);
    out.className = "result-banner";
    out.innerHTML = '<span style="color:var(--ok)">Linked ' + esc(s.email) + ' (' + fmtBytes(s.spaceFree) + ' free of ' + fmtBytes(s.spaceMax) + ')</span>';
    showToast("Seedr account linked");
  } catch (e) {
    out.className = "result-banner";
    out.innerHTML = '<span style="color:var(--danger)">' + esc(e.message) + '</span>';
    showToast(e.message);
  } finally {
    btn.disabled = false;
    btn.textContent = "Verify & Link Account";
  }
}

async function resetSeedrAccount() {
  const btn = document.getElementById("seedrResetBtn");
  btn.disabled = true;
  btn.textContent = "Resetting...";
  try {
    const d = await api("/v1/admin/dashboard/seedr", { method: "DELETE" });
    renderSeedr(d.seedr);
    showToast("Reverted to default Seedr secret");
  } catch (e) {
    showToast(e.message);
  } finally {
    btn.disabled = false;
    btn.textContent = "Reset Default";
  }
}

async function purgeSeedrDrops(btn) {
  const orig = btn.textContent;
  btn.disabled = true;
  btn.textContent = "Purging...";
  try {
    const d = await api("/v1/admin/dashboard/seedr/purge-drops", { method: "POST", body: "{}" });
    if (d.seedr) renderSeedr(d.seedr);
    showToast("Cleared tt_drops folder on Seedr");
  } catch (e) {
    showToast(e.message);
  } finally {
    btn.disabled = false;
    btn.textContent = orig;
    btn.dataset.armed = "";
  }
}

async function genKey() {
  const btn = document.getElementById("genBtn");
  const out = document.getElementById("genOut");
  btn.disabled = true;
  btn.textContent = "Generating...";
  try {
    const d = await api("/v1/admin/dashboard/gen", {
      method: "POST",
      body: JSON.stringify({
        duration: selectedDur,
        maxDevices: Math.min(10, Math.max(1, Number(document.getElementById("genMax").value) || 1)),
        note: document.getElementById("genNote").value.trim(),
        admin: document.getElementById("genAdmin").checked
      })
    });
    const safeKey = esc(d.key.key);
    out.className = "result-banner";
    out.innerHTML = '<div><span style="color:var(--text-2);margin-right:10px">Issued</span><span class="key-code">' + safeKey + '</span></div><button type="button" class="btn btn-primary btn-sm" data-copy="' + safeKey + '" data-copy-label="Key copied">Copy Key</button>';
    document.getElementById("genNote").value = "";
    showToast("License key generated");
    await loadOverview(false);
  } catch (e) {
    out.className = "result-banner";
    out.innerHTML = '<span style="color:var(--danger)">' + esc(e.message) + '</span>';
    showToast(e.message);
  } finally {
    btn.disabled = false;
    btn.textContent = "Generate Key";
  }
}

async function keyAct(key, action, btn) {
  const origText = btn ? btn.textContent : "";
  if (btn) { btn.disabled = true; btn.textContent = "..."; }
  try {
    await api("/v1/admin/dashboard/key-action", { method: "POST", body: JSON.stringify({ key, action }) });
    showToast(action === "delete" ? ("Deleted " + key) : ("Updated " + key));
    await loadOverview(false);
  } catch (e) {
    showToast(e.message);
    if (btn) { btn.disabled = false; btn.textContent = origText; }
  }
}

async function pollWatchitJob(jobId, outEl) {
  for (let i = 0; i < 180; i++) {
    await new Promise((r) => setTimeout(r, 1500));
    const j = await api("/v1/admin/dashboard/watchit-job/" + encodeURIComponent(jobId));
    if (j.status === "done") return j;
    if (j.status === "error") throw new Error(j.error || "Processing failed");
    outEl.className = "result-banner";
    outEl.innerHTML = '<span style="color:var(--text-2)">' + esc(j.stage || "Processing...") + '</span><span class="tag">Job ' + esc(jobId) + '</span>';
  }
  throw new Error("Timed out waiting for Watchit job");
}

function showWatchitReady(d, out) {
  const safeWatch = esc(d.watchUrl);
  const safeDl = esc(d.downloadUrl);
  const mb = ((d.sizeBytes || 0) / 1048576).toFixed(1) + " MB";
  const qLabel = d.height ? (d.height >= 2160 ? "4K · " : (d.height + "p · ")) : "";
  const encBadge = d.storage === "seedr_enc" ? "SEEDR · E2EE · " : (d.storage === "vps_enc" ? "VPS · E2EE · " : "");
  out.className = "result-banner";
  out.innerHTML = '<div><span class="tag tag-ok" style="margin-right:10px">' + encBadge + qLabel + mb + '</span><a class="link-inline" target="_blank" rel="noopener" href="' + safeWatch + '">' + safeWatch + '</a></div><div class="row-actions"><button type="button" class="btn btn-primary btn-sm" data-copy="' + safeWatch + '" data-copy-label="Watch URL copied">Copy Watch</button><button type="button" class="btn btn-ghost btn-sm" data-copy="' + safeDl + '" data-copy-label="Download URL copied">Copy DL</button></div>';
  showToast("Encrypted Watchit link ready");
  loadOverview(false);
}

async function createWatchit() {
  const urlVal = document.getElementById("wiUrl").value.trim();
  const out = document.getElementById("wiOut");
  if (!urlVal) {
    out.className = "result-banner";
    out.innerHTML = '<span style="color:var(--danger)">Paste a video URL first.</span>';
    return;
  }
  const btn = document.getElementById("wiBtn");
  btn.disabled = true;
  btn.textContent = "Starting...";
  out.className = "result-banner";
  out.innerHTML = '<span style="color:var(--text-2)">Starting VPS job...</span>';
  try {
    const start = await api("/v1/admin/dashboard/watchit-create", {
      method: "POST",
      body: JSON.stringify({
        url: urlVal,
        title: document.getElementById("wiTitle").value.trim(),
        quality: selectedWiQual,
        ttlSec: selectedWiTtl
      })
    });
    const d = start.async ? await pollWatchitJob(start.jobId, out) : start;
    document.getElementById("wiUrl").value = "";
    document.getElementById("wiTitle").value = "";
    showWatchitReady(d, out);
  } catch (e) {
    out.className = "result-banner";
    out.innerHTML = '<span style="color:var(--danger)">' + esc(e.message) + '</span>';
    showToast(e.message);
  } finally {
    btn.disabled = false;
    btn.textContent = "Create Link";
  }
}

async function uploadWatchitFile() {
  const fileInp = document.getElementById("wiFileInput");
  const file = fileInp.files && fileInp.files[0];
  const out = document.getElementById("wiOut");
  if (!file) { showToast("Select a video file first"); return; }
  const btn = document.getElementById("wiUploadBtn");
  btn.disabled = true;
  btn.textContent = "Uploading...";
  out.className = "result-banner";
  out.innerHTML = '<span style="color:var(--text-2)">Uploading ' + esc(file.name) + ' (' + (file.size / 1048576).toFixed(1) + ' MB)...</span>';
  try {
    const r = await fetch("/v1/admin/dashboard/watchit-upload", {
      method: "POST",
      headers: {
        "X-Admin-Key": adminKey(),
        "Content-Type": "application/octet-stream",
        "X-Filename": file.name,
        "X-Title": document.getElementById("wiTitle").value.trim(),
        "X-Ttl-Sec": String(selectedWiTtl)
      },
      body: file
    });
    const start = await r.json().catch(() => ({ ok: false, error: "HTTP " + r.status }));
    if (!r.ok || !start.ok) throw new Error(start.error || ("HTTP " + r.status));
    btn.textContent = "Processing...";
    const d = start.async ? await pollWatchitJob(start.jobId, out) : start;
    fileInp.value = "";
    document.getElementById("wiFileName").textContent = "No file selected (up to 1.2 GB)";
    document.getElementById("wiTitle").value = "";
    showWatchitReady(d, out);
  } catch (e) {
    out.className = "result-banner";
    out.innerHTML = '<span style="color:var(--danger)">' + esc(e.message) + '</span>';
    showToast(e.message);
  } finally {
    btn.disabled = !(fileInp.files && fileInp.files[0]);
    btn.textContent = "Upload & Encrypt";
  }
}

async function delWatchit(id, btn) {
  const origText = btn ? btn.textContent : "";
  if (btn) { btn.disabled = true; btn.textContent = "..."; }
  try {
    await api("/v1/admin/dashboard/watchit-delete", { method: "POST", body: JSON.stringify({ id }) });
    showToast("Watchit link deleted");
    await loadOverview(false);
  } catch (e) {
    showToast(e.message);
    if (btn) { btn.disabled = false; btn.textContent = origText; }
  }
}

async function clearErrors() {
  const btn = document.getElementById("clearErrBtn");
  if (btn) { btn.disabled = true; btn.textContent = "Clearing..."; }
  try {
    await api("/v1/admin/dashboard/clear-errors", { method: "POST", body: "{}" });
    showToast("Diagnostics cleared");
    await loadOverview(false);
  } catch (e) {
    showToast(e.message);
  } finally {
    if (btn) { btn.disabled = false; btn.textContent = "Clear Log"; }
  }
}

// Wire static controls via addEventListener (zero inline onclick)
document.getElementById("loginForm").addEventListener("submit", (e) => { e.preventDefault(); login(); });
document.getElementById("pasteBtn").addEventListener("click", () => pasteKey());
document.getElementById("refreshBtn").addEventListener("click", () => { loadOverview(true); loadSeedr(false); });
document.getElementById("logoutBtn").addEventListener("click", () => logout());
document.getElementById("genBtn").addEventListener("click", () => genKey());
document.getElementById("wiBtn").addEventListener("click", () => createWatchit());
document.getElementById("wiPickFileBtn").addEventListener("click", () => document.getElementById("wiFileInput").click());
document.getElementById("wiFileInput").addEventListener("change", (e) => {
  const f = e.target.files && e.target.files[0];
  document.getElementById("wiFileName").textContent = f ? (f.name + " (" + (f.size / 1048576).toFixed(1) + " MB)") : "No file selected (up to 1.2 GB)";
  document.getElementById("wiUploadBtn").disabled = !f;
});
document.getElementById("wiUploadBtn").addEventListener("click", () => uploadWatchitFile());
document.getElementById("clearErrBtn").addEventListener("click", () => clearErrors());
document.getElementById("keySearch").addEventListener("input", () => renderKeys());
document.getElementById("seedrRefreshBtn").addEventListener("click", () => loadSeedr(true));
document.getElementById("seedrSaveBtn").addEventListener("click", () => saveSeedrAccount());
document.getElementById("seedrResetBtn").addEventListener("click", () => resetSeedrAccount());
document.getElementById("seedrPurgeBtn").addEventListener("click", (e) => {
  const btn = e.currentTarget;
  if (btn.dataset.armed !== "1") {
    btn.dataset.armed = "1";
    btn.textContent = "Confirm Purge?";
    setTimeout(() => { if (btn.dataset.armed === "1" && !btn.disabled) { btn.dataset.armed = ""; btn.textContent = "Purge tt_drops"; } }, 4000);
    return;
  }
  purgeSeedrDrops(btn);
});
document.getElementById("devMinus").addEventListener("click", () => {
  const inp = document.getElementById("genMax");
  inp.value = String(Math.max(1, (Number(inp.value) || 1) - 1));
});
document.getElementById("devPlus").addEventListener("click", () => {
  const inp = document.getElementById("genMax");
  inp.value = String(Math.min(10, (Number(inp.value) || 1) + 1));
});

async function loadSourcesAndConfig() {
  try {
    const [srcRes, cfgRes] = await Promise.all([
      api("/v1/admin/dashboard/sources").catch(() => null),
      api("/v1/admin/dashboard/config").catch(() => null)
    ]);
    if (srcRes && Array.isArray(srcRes.sources)) {
      document.getElementById("sourcesGrid").innerHTML = srcRes.sources.map((s) =>
        '<span class="tag ' + (s.ok ? 'tag-ok' : 'tag-danger') + '">' + esc(s.name) + ' · ' + (s.ok ? (s.ms + 'ms') : 'Down') + '</span>'
      ).join("");
    }
    if (cfgRes && cfgRes.config) {
      document.getElementById("cfgAnn").value = cfgRes.config.announcement || "";
      document.getElementById("cfgMinVer").value = cfgRes.config.minVersion || "";
      document.getElementById("cfgMaint").value = cfgRes.config.maintenance || "";
    }
  } catch {}
}

async function saveRemoteConfig() {
  const btn = document.getElementById("cfgSaveBtn");
  const out = document.getElementById("cfgOut");
  btn.disabled = true;
  btn.textContent = "Saving...";
  try {
    await api("/v1/admin/dashboard/config", {
      method: "POST",
      body: JSON.stringify({
        announcement: document.getElementById("cfgAnn").value.trim(),
        minVersion: document.getElementById("cfgMinVer").value.trim(),
        maintenance: document.getElementById("cfgMaint").value.trim()
      })
    });
    out.className = "result-banner";
    out.innerHTML = '<span style="color:var(--ok)">Remote config saved and pushed live.</span>';
    showToast("Remote config updated");
  } catch (e) {
    out.className = "result-banner";
    out.innerHTML = '<span style="color:var(--danger)">' + esc(e.message) + '</span>';
    showToast(e.message);
  } finally {
    btn.disabled = false;
    btn.textContent = "Save Config";
  }
}

document.getElementById("sourcesRefreshBtn").addEventListener("click", () => { loadSourcesAndConfig(); showToast("Checking sources..."); });
document.getElementById("copyAltstoreBtn").addEventListener("click", () => copyText(location.origin + "/apps.json", "AltStore Source URL copied"));
document.getElementById("cfgSaveBtn").addEventListener("click", () => saveRemoteConfig());

// Unified Event Delegation for segmented controls & all dynamic table buttons
document.addEventListener("click", (e) => {
  const btn = e.target.closest("button");
  if (!btn || btn.disabled) return;

  if (btn.dataset.dur) {
    selectedDur = btn.dataset.dur;
    document.querySelectorAll("#durSeg .seg-btn").forEach((b) => b.classList.toggle("active", b.dataset.dur === selectedDur));
    return;
  }

  if (btn.dataset.qual) {
    selectedWiQual = btn.dataset.qual;
    document.querySelectorAll("#wiQualSeg .seg-btn").forEach((b) => b.classList.toggle("active", b.dataset.qual === selectedWiQual));
    return;
  }

  if (btn.dataset.ttl) {
    selectedWiTtl = Number(btn.dataset.ttl) || 604800;
    document.querySelectorAll("#wiTtlSeg .seg-btn").forEach((b) => b.classList.toggle("active", Number(b.dataset.ttl) === selectedWiTtl));
    return;
  }

  if (btn.dataset.filter) {
    keyFilter = btn.dataset.filter;
    document.querySelectorAll("#keyFilterSeg .seg-btn").forEach((b) => b.classList.toggle("active", b.dataset.filter === keyFilter));
    renderKeys();
    return;
  }

  if (btn.dataset.copy !== undefined) {
    copyText(btn.dataset.copy, btn.dataset.copyLabel || "Copied");
    return;
  }

  if (btn.dataset.key && btn.dataset.keyAction) {
    const action = btn.dataset.keyAction;
    if (action === "delete" && btn.dataset.armed !== "1") {
      btn.dataset.armed = "1";
      btn.textContent = "Confirm?";
      setTimeout(() => {
        if (btn.isConnected && btn.dataset.armed === "1" && !btn.disabled) {
          btn.dataset.armed = "";
          btn.textContent = "Delete";
        }
      }, 4000);
      return;
    }
    keyAct(btn.dataset.key, action, btn);
    return;
  }

  if (btn.dataset.watchitDel) {
    if (btn.dataset.armed !== "1") {
      btn.dataset.armed = "1";
      btn.textContent = "Confirm?";
      setTimeout(() => {
        if (btn.isConnected && btn.dataset.armed === "1" && !btn.disabled) {
          btn.dataset.armed = "";
          btn.textContent = "Delete";
        }
      }, 4000);
      return;
    }
    delWatchit(btn.dataset.watchitDel, btn);
  }
});

// Enter-to-submit on composer inputs
["wiUrl", "wiTitle"].forEach((id) => {
  const el = document.getElementById(id);
  if (el) el.addEventListener("keydown", (e) => { if (e.key === "Enter") { e.preventDefault(); createWatchit(); } });
});
const noteEl = document.getElementById("genNote");
if (noteEl) noteEl.addEventListener("keydown", (e) => { if (e.key === "Enter") { e.preventDefault(); genKey(); } });
const spEl = document.getElementById("seedrPass");
if (spEl) spEl.addEventListener("keydown", (e) => { if (e.key === "Enter") { e.preventDefault(); saveSeedrAccount(); } });

async function loadIgBot() {
  try {
    const r = await api("/v1/admin/ig-bot");
    if (!r || !r.ok) return;
    const c = r.config || {};
    const s = r.status || {};
    const enEl = document.getElementById("igBotEnabled");
    if (enEl) enEl.checked = Boolean(c.enabled);
    const lbl = document.getElementById("igBotToggleLabel");
    if (lbl) lbl.textContent = c.enabled ? "Bot On" : "Bot Off";
    const stVal = document.getElementById("igBotStateVal");
    if (stVal) stVal.textContent = s.running ? "Running" : (c.enabled ? "Starting..." : "Stopped");
    const acctSub = document.getElementById("igBotAcctSub");
    if (acctSub) acctSub.textContent = s.lastError ? ("Err: " + s.lastError) : (s.loggedInAs ? ("@" + s.loggedInAs) : (c.ig?.username ? ("@" + c.ig.username) : "No burner account linked"));
    const cmdVal = document.getElementById("igBotCmdVal");
    if (cmdVal) cmdVal.textContent = String(s.commandsServed || 0);
    const lastCmd = document.getElementById("igBotLastCmd");
    if (lastCmd) lastCmd.textContent = s.lastCommand || "Waiting for !goon #tag";
    const modeVal = document.getElementById("igBotModeVal");
    if (modeVal) modeVal.textContent = c.deliveryMode === "link" ? "Gallery Link" : "Direct Media";
    const uEl = document.getElementById("igBotUser");
    if (uEl && !uEl.value) uEl.value = c.ig?.username || "";
    const delEl = document.getElementById("igBotDelivery");
    if (delEl) delEl.value = c.deliveryMode === "link" ? "link" : "direct";
    const cntEl = document.getElementById("igBotCount");
    if (cntEl) cntEl.value = String(c.resultsPerCommand || 5);
    const r34u = document.getElementById("igBotR34Uid");
    if (r34u && !r34u.value) r34u.value = c.rule34?.userId || "";
  } catch {}
}

async function saveIgBot() {
  const out = document.getElementById("igBotOut");
  if (out) { out.classList.remove("hidden"); out.textContent = "Saving & syncing live to VPS..."; }
  const payload = {
    enabled: Boolean(document.getElementById("igBotEnabled")?.checked),
    deliveryMode: document.getElementById("igBotDelivery")?.value || "direct",
    resultsPerCommand: Number(document.getElementById("igBotCount")?.value || 5),
    ig: {
      username: document.getElementById("igBotUser")?.value || "",
      password: document.getElementById("igBotPass")?.value || "",
    },
    x: {
      authToken: document.getElementById("igBotXAuth")?.value || "",
      ct0: document.getElementById("igBotXCt0")?.value || "",
    },
    rule34: {
      userId: document.getElementById("igBotR34Uid")?.value || "",
      apiKey: document.getElementById("igBotR34Key")?.value || "",
    },
  };
  try {
    const r = await api("/v1/admin/ig-bot", { method: "POST", body: JSON.stringify(payload) });
    if (out) out.textContent = r?.ok ? "Saved & synced live to VPS!" : ("Save failed: " + (r?.error || "unknown"));
    ["igBotPass", "igBotXAuth", "igBotXCt0", "igBotR34Key"].forEach((id) => { const el = document.getElementById(id); if (el) el.value = ""; });
    await loadIgBot();
  } catch (e) {
    if (out) out.textContent = "Error: " + String(e);
  }
}

async function testIgBot() {
  const out = document.getElementById("igBotOut");
  const cmd = document.getElementById("igBotTestCmd")?.value || "!goon #nsfw";
  if (out) { out.classList.remove("hidden"); out.textContent = "Testing " + cmd + "..."; }
  try {
    const r = await api("/v1/admin/ig-bot/test", { method: "POST", body: JSON.stringify({ command: cmd }) });
    if (out) out.textContent = r?.ok ? ("Matched " + (r.count || 0) + " items (" + (r.tags || []).join(", ") + ")" + (r.galleryUrl ? (" · Preview: " + r.galleryUrl) : "")) : ("Test failed: " + (r?.error || "error"));
  } catch (e) {
    if (out) out.textContent = "Test error: " + String(e);
  }
}

document.getElementById("igBotEnabled")?.addEventListener("change", saveIgBot);
document.getElementById("igBotSaveBtn")?.addEventListener("click", saveIgBot);
document.getElementById("igBotRefreshBtn")?.addEventListener("click", loadIgBot);
document.getElementById("igBotTestBtn")?.addEventListener("click", testIgBot);
if (adminKey()) { setTimeout(loadIgBot, 600); }

// Track active nav section on scroll
window.addEventListener("scroll", () => {
  const sections = ["overview", "licenses", "watchit", "seedr", "diagnostics"];
  let current = "overview";
  for (const id of sections) {
    const el = document.getElementById(id);
    if (el && el.getBoundingClientRect().top <= 140) current = id;
  }
  document.querySelectorAll("#navLinks a").forEach((a) => {
    a.classList.toggle("active", a.getAttribute("href") === "#" + current);
  });
}, { passive: true });

if (adminKey()) {
  loadOverview(false).then(() => { loadSeedr(false); loadSourcesAndConfig(); }).catch(() => logout());
}
</script>
</body>
</html>`;
}
