import crypto from "node:crypto";
import fs from "node:fs";
import fsp from "node:fs/promises";
import path from "node:path";
import sharp from "sharp";
import { IgApiClient } from "instagram-private-api";

// InstaFix: 24/7 Instagram `!goon #<tag>` Direct Media Auto-Responder Bot
// - Burner Username + Password login via instagram-private-api (state persisted in RAM Redis)
// - Sends 5 permanent Direct Media Videos/Images (NOT View Once) from Rule34.xxx & X.com
// - Startup high-water mark (never spams old DMs), Redis message dedupe, 30s per-user cooldown
// - Optional fallback to /g/<id> private gallery link

const DEFAULT_UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";
const X_BEARER = "Bearer AAAAAAAAAAAAAAAAAAAAANRILgAAAAAAnNwIzUejRCOuH5E6I8xnZz4puTs%3D1Zv7ttfk8LF81IUq16cHjhLTvJu4FA33AGWWjCpTnA";
const WORKER_BASE = "https://tinytiny-license.aokifrlol.workers.dev";

let botConfig = {
  enabled: false,
  deliveryMode: "direct", // "direct" (5 permanent photos/videos) or "link" (/g/<id> gallery)
  commandPrefix: "!goon",
  resultsPerCommand: 5,
  cooldownSec: 30,
  pollIntervalSec: 12,
  sources: { x: true, rule34: true },
  ig: { username: "", password: "" },
  x: { authToken: "", ct0: "" },
  rule34: { userId: "", apiKey: "" },
};

let botStatus = {
  running: false,
  loggedInAs: null,
  loggedInUserId: null,
  lastPollAt: 0,
  commandsServed: 0,
  mediaSent: 0,
  lastCommand: null,
  lastError: null,
  pausedUntil: 0,
};

let igClient = null;
let loggedInCredHash = "";
let bootWatermarkUs = 0;
let pollTimer = null;
let deps = null;

function credHash(ig) {
  return crypto.createHash("sha256").update(`${ig?.username || ""}:${ig?.password || ""}`).digest("hex");
}

export function getIgBotStatus() {
  return {
    ...botStatus,
    enabled: Boolean(botConfig.enabled),
    deliveryMode: botConfig.deliveryMode || "direct",
    commandPrefix: botConfig.commandPrefix || "!goon",
    resultsPerCommand: Number(botConfig.resultsPerCommand || 5),
  };
}

export async function updateIgBotConfig(nextCfg) {
  if (!nextCfg || typeof nextCfg !== "object") return getIgBotStatus();
  const prevHash = credHash(botConfig.ig);
  botConfig = {
    enabled: Boolean(nextCfg.enabled),
    deliveryMode: nextCfg.deliveryMode === "link" ? "link" : "direct",
    commandPrefix: String(nextCfg.commandPrefix || "!goon").trim() || "!goon",
    resultsPerCommand: Math.min(Math.max(Number(nextCfg.resultsPerCommand) || 5, 1), 8),
    cooldownSec: Math.min(Math.max(Number(nextCfg.cooldownSec) || 30, 5), 300),
    pollIntervalSec: Math.min(Math.max(Number(nextCfg.pollIntervalSec) || 12, 6), 60),
    sources: {
      x: nextCfg.sources?.x !== false,
      rule34: nextCfg.sources?.rule34 !== false,
    },
    ig: {
      username: String(nextCfg.ig?.username || "").replace(/^@/, "").trim(),
      password: String(nextCfg.ig?.password || "").trim(),
    },
    x: {
      authToken: String(nextCfg.x?.authToken || "").trim(),
      ct0: String(nextCfg.x?.ct0 || "").trim(),
    },
    rule34: {
      userId: String(nextCfg.rule34?.userId || "").trim(),
      apiKey: String(nextCfg.rule34?.apiKey || "").trim(),
    },
  };

  const newHash = credHash(botConfig.ig);
  if (newHash !== prevHash) {
    igClient = null;
    loggedInCredHash = "";
    botStatus.loggedInAs = null;
    botStatus.loggedInUserId = null;
    botStatus.pausedUntil = 0;
    botStatus.lastError = null;
  }

  if (botConfig.enabled) {
    bootWatermarkUs = Date.now() * 1000;
    botStatus.pausedUntil = 0;
    scheduleNextPoll(1500);
  } else {
    botStatus.running = false;
    if (pollTimer) {
      clearTimeout(pollTimer);
      pollTimer = null;
    }
  }
  return getIgBotStatus();
}

async function ensureIgLogin() {
  const user = botConfig.ig.username;
  const pass = botConfig.ig.password;
  if (!user || !pass) {
    throw new Error("Instagram burner username & password not configured");
  }
  const hash = credHash(botConfig.ig);
  if (igClient && loggedInCredHash === hash && botStatus.loggedInUserId) {
    return igClient;
  }

  const ig = new IgApiClient();
  ig.state.generateDevice(user);

  // Try restoring serialized session from RAM Redis first so we don't trigger fresh logins on restarts
  const stateKey = `igbot:state:${hash.slice(0, 16)}`;
  try {
    const saved = await deps.redis.get(stateKey).catch(() => null);
    if (saved) {
      await ig.state.deserialize(JSON.parse(saved));
      const me = await ig.account.currentUser();
      if (me?.pk) {
        igClient = ig;
        loggedInCredHash = hash;
        botStatus.loggedInAs = me.username || user;
        botStatus.loggedInUserId = String(me.pk);
        botStatus.lastError = null;
        return ig;
      }
    }
  } catch {}

  await ig.simulate.preLoginFlow().catch(() => {});
  const auth = await ig.account.login(user, pass);
  const serialized = await ig.state.serialize();
  delete serialized.constants;
  await deps.redis.set(stateKey, JSON.stringify(serialized), "EX", 7 * 86400).catch(() => {});

  igClient = ig;
  loggedInCredHash = hash;
  botStatus.loggedInAs = auth.username || user;
  botStatus.loggedInUserId = String(auth.pk);
  botStatus.lastError = null;
  return ig;
}

export function parseGoonCommand(text) {
  const clean = String(text || "").trim();
  const prefix = (botConfig.commandPrefix || "!goon").toLowerCase();
  if (!clean.toLowerCase().startsWith(prefix)) return null;
  const rest = clean.slice(prefix.length).trim();
  if (!rest || rest.toLowerCase() === "help") {
    return { help: true, sourceFilter: "all", tags: [] };
  }
  const tokens = rest.split(/\s+/).filter(Boolean);
  let sourceFilter = "all";
  const tags = [];
  for (const tok of tokens) {
    const lower = tok.toLowerCase();
    if (tags.length === 0 && (lower === "x" || lower === "twitter")) {
      sourceFilter = "x";
      continue;
    }
    if (tags.length === 0 && (lower === "r34" || lower === "rule34")) {
      sourceFilter = "rule34";
      continue;
    }
    const cleanedTag = lower.replace(/^#+/, "").replace(/[^a-z0-9_()-]/g, "");
    if (cleanedTag) tags.push(cleanedTag);
  }
  return { help: false, sourceFilter, tags: tags.length ? tags : ["nsfw"] };
}

async function fetchRule34Items(tags, limit = 12) {
  const uid = botConfig.rule34.userId;
  const key = botConfig.rule34.apiKey;
  const tagStr = `${tags.join(" ")} -ai_generated -ai_assisted sort:score:desc`;
  const qs = new URLSearchParams({
    page: "dapi",
    s: "post",
    q: "index",
    json: "1",
    limit: String(limit),
    tags: tagStr,
  });
  if (uid && key) {
    qs.set("user_id", uid);
    qs.set("api_key", key);
  }
  try {
    const r = await fetch(`https://api.rule34.xxx/index.php?${qs.toString()}`, {
      headers: { "User-Agent": DEFAULT_UA },
    });
    if (!r.ok) return [];
    const arr = await r.json();
    if (!Array.isArray(arr)) return [];
    return arr
      .filter((p) => p && (p.file_url || p.sample_url))
      .map((p) => {
        const fileUrl = String(p.file_url || p.sample_url);
        const lower = fileUrl.toLowerCase();
        const isVideo = lower.endsWith(".mp4") || lower.endsWith(".webm");
        return {
          source: "rule34",
          id: `r34_${p.id}`,
          title: tags.map((t) => `#${t}`).join(" "),
          mediaType: isVideo ? "video" : "image",
          url: fileUrl,
          thumbUrl: String(p.preview_url || p.sample_url || fileUrl),
        };
      });
  } catch {
    return [];
  }
}

async function fetchXItems(tags, limit = 12) {
  const authToken = botConfig.x.authToken;
  const ct0 = botConfig.x.ct0;
  if (!authToken || !ct0 || !deps?.resolveXGqlOps) return [];
  try {
    const cookieHeader = `auth_token=${authToken}; ct0=${ct0}`;
    const ops = await deps.resolveXGqlOps(cookieHeader, false);
    const query = `${tags.join(" ")} filter:videos`;
    const vars = { rawQuery: query, count: 20, querySource: "typed_query", product: "Top" };
    const qs = new URLSearchParams({
      variables: JSON.stringify(vars),
      features: JSON.stringify(deps.X_MEDIA_FEATURES),
    });
    const r = await deps.warpFetch(`https://x.com/i/api/graphql/${ops.SearchTimeline}/SearchTimeline?${qs.toString()}`, {
      headers: {
        "User-Agent": DEFAULT_UA,
        Authorization: X_BEARER,
        "x-csrf-token": ct0,
        "x-twitter-auth-type": "OAuth2Session",
        "x-twitter-active-user": "yes",
        Cookie: cookieHeader,
        Referer: "https://x.com/search",
      },
    });
    if (!r.ok) return [];
    const root = await r.json();
    const out = [];
    const seen = new Set();
    const walk = (node) => {
      if (!node || typeof node !== "object") return;
      if (Array.isArray(node)) {
        for (const it of node) walk(it);
        return;
      }
      const media = node.extended_entities?.media || node.legacy?.extended_entities?.media;
      if (Array.isArray(media)) {
        for (const m of media) {
          const variants = m?.video_info?.variants;
          if (Array.isArray(variants)) {
            const mp4s = variants
              .filter((v) => v?.url && (String(v.content_type || "").includes("mp4") || String(v.url).includes(".mp4")))
              .sort((a, b) => (Number(b.bitrate || 0) - Number(a.bitrate || 0)));
            // Prefer <= 2.5Mbps for fast IG DM upload (under 15MB)
            const chosen = mp4s.find((v) => Number(v.bitrate || 0) <= 2_500_000 && Number(v.bitrate || 0) > 0) || mp4s[0];
            if (chosen?.url && !seen.has(chosen.url)) {
              seen.add(chosen.url);
              out.push({
                source: "x",
                id: `x_${m.id_str || out.length}`,
                title: String(node.legacy?.full_text || tags.join(" ")).replace(/https?:\/\/t\.co\/\S+/g, "").trim().slice(0, 100),
                mediaType: "video",
                url: chosen.url,
                thumbUrl: String(m.media_url_https || m.media_url || ""),
              });
            }
          }
        }
      }
      for (const v of Object.values(node)) walk(v);
    };
    walk(root);
    return out.slice(0, limit);
  } catch {
    return [];
  }
}

export async function searchGoonItems(tags, sourceFilter = "all", count = 5) {
  const wantR34 = (sourceFilter === "all" || sourceFilter === "rule34") && botConfig.sources.rule34;
  const wantX = (sourceFilter === "all" || sourceFilter === "x") && botConfig.sources.x;

  const [r34Items, xItems] = await Promise.all([
    wantR34 ? fetchRule34Items(tags, 15) : Promise.resolve([]),
    wantX ? fetchXItems(tags, 15) : Promise.resolve([]),
  ]);

  // Interleave X videos & Rule34 items cleanly
  const merged = [];
  const maxLen = Math.max(r34Items.length, xItems.length);
  for (let i = 0; i < maxLen && merged.length < count * 2; i++) {
    if (i < xItems.length) merged.push(xItems[i]);
    if (i < r34Items.length) merged.push(r34Items[i]);
  }
  return merged.slice(0, count);
}

async function preparePhotoBuffer(url) {
  const r = await fetch(url, { headers: { "User-Agent": DEFAULT_UA } });
  if (!r.ok) throw new Error(`img_http_${r.status}`);
  const raw = Buffer.from(await r.arrayBuffer());
  if (raw.length < 256 || raw.length > 20 * 1024 * 1024) throw new Error("img_size");
  return sharp(raw)
    .resize({ width: 1080, height: 1350, fit: "inside", withoutEnlargement: true })
    .jpeg({ quality: 86 })
    .toBuffer();
}

async function prepareVideoBuffers(url, thumbUrl, ramDir, execFileAsync) {
  const uid = crypto.randomBytes(6).toString("hex");
  const rawPath = path.join(ramDir, `igb_in_${uid}`);
  const outMp4 = path.join(ramDir, `igb_out_${uid}.mp4`);
  const outJpg = path.join(ramDir, `igb_cov_${uid}.jpg`);
  try {
    const r = await fetch(url, { headers: { "User-Agent": DEFAULT_UA } });
    if (!r.ok) throw new Error(`vid_http_${r.status}`);
    const ab = await r.arrayBuffer();
    if (ab.byteLength < 1024 || ab.byteLength > 45 * 1024 * 1024) throw new Error("vid_size");
    await fsp.writeFile(rawPath, Buffer.from(ab));

    // Normalize to IG-compatible H.264/AAC MP4 (max 720p, <= 59s, +faststart)
    await execFileAsync(
      "ffmpeg",
      [
        "-y", "-i", rawPath, "-t", "58",
        "-vf", "scale='min(720,iw)':-2",
        "-c:v", "libx264", "-preset", "veryfast", "-crf", "25", "-pix_fmt", "yuv420p",
        "-c:a", "aac", "-b:a", "96k",
        "-movflags", "+faststart",
        outMp4,
      ],
      { timeout: 45_000 }
    );
    await execFileAsync(
      "ffmpeg",
      ["-y", "-i", outMp4, "-frames:v", "1", "-q:v", "4", outJpg],
      { timeout: 15_000 }
    );

    const video = await fsp.readFile(outMp4);
    const coverImage = await fsp.readFile(outJpg);
    return { video, coverImage };
  } finally {
    await fsp.unlink(rawPath).catch(() => {});
    await fsp.unlink(outMp4).catch(() => {});
    await fsp.unlink(outJpg).catch(() => {});
  }
}

export async function createGalleryLink(tags, items) {
  const id = crypto.randomBytes(6).toString("base64url");
  const payload = { id, tags, items, createdAt: Math.floor(Date.now() / 1000) };
  await deps.redis.set(`igbot:gal:${id}`, JSON.stringify(payload), "EX", 86400).catch(() => {});
  return `${WORKER_BASE}/g/${id}`;
}

export async function getGallery(id) {
  const clean = String(id || "").replace(/[^a-zA-Z0-9_-]/g, "");
  if (!clean) return null;
  const raw = await deps.redis.get(`igbot:gal:${clean}`).catch(() => null);
  return raw ? JSON.parse(raw) : null;
}

async function handleThreadCommand(ig, threadId, senderUserId, parsed) {
  const thread = ig.entity.directThread(String(threadId));
  if (parsed.help) {
    await thread.broadcastText(`Usage: ${botConfig.commandPrefix} #tag1 #tag2 (or "${botConfig.commandPrefix} x #tag" / "${botConfig.commandPrefix} r34 #tag")`);
    return;
  }

  // Per-user cooldown
  const cdKey = `igbot:cd:${senderUserId}`;
  const inCd = await deps.redis.get(cdKey).catch(() => null);
  if (inCd) return;
  await deps.redis.set(cdKey, "1", "EX", botConfig.cooldownSec || 30).catch(() => {});

  const count = Number(botConfig.resultsPerCommand || 5);
  const items = await searchGoonItems(parsed.tags, parsed.sourceFilter, count);
  if (!items.length) {
    await thread.broadcastText(`No results found for ${parsed.tags.map((t) => `#${t}`).join(" ")}. Try another tag!`);
    return;
  }

  botStatus.commandsServed += 1;
  botStatus.lastCommand = `${botConfig.commandPrefix} ${parsed.tags.map((t) => `#${t}`).join(" ")}`;

  if (botConfig.deliveryMode === "link") {
    const link = await createGalleryLink(parsed.tags, items);
    await thread.broadcastText(`${parsed.tags.map((t) => `#${t}`).join(" ")} (${items.length} ready · 24h): ${link}`);
    botStatus.mediaSent += items.length;
    return;
  }

  // Direct Media Mode: send 5 permanent videos/images directly in DM (NOT View Once)
  let sentCount = 0;
  for (const item of items) {
    try {
      if (item.mediaType === "video") {
        const { video, coverImage } = await prepareVideoBuffers(item.url, item.thumbUrl, deps.ramDir, deps.execFileAsync);
        await thread.broadcastVideo({ video, coverImage });
      } else {
        const file = await preparePhotoBuffer(item.url);
        await thread.broadcastPhoto({ file });
      }
      sentCount += 1;
      botStatus.mediaSent += 1;
      // Small human-like delay between consecutive DM sends (1.2s)
      await new Promise((r) => setTimeout(r, 1200));
    } catch (err) {
      botStatus.lastError = `send_${item.mediaType}: ${String(err?.message || err).slice(0, 100)}`;
    }
  }

  if (sentCount === 0) {
    const link = await createGalleryLink(parsed.tags, items);
    await thread.broadcastText(`${parsed.tags.map((t) => `#${t}`).join(" ")} (${items.length} ready): ${link}`);
  }
}

async function pollOnce() {
  if (!botConfig.enabled) {
    botStatus.running = false;
    return;
  }
  if (Date.now() < botStatus.pausedUntil) {
    scheduleNextPoll(15_000);
    return;
  }

  botStatus.running = true;
  try {
    const ig = await ensureIgLogin();
    const inbox = await ig.feed.directInbox().items();
    botStatus.lastPollAt = Math.floor(Date.now() / 1000);

    for (const thread of (inbox || []).slice(0, 12)) {
      const items = Array.isArray(thread?.items) ? thread.items : [];
      for (const msg of items.slice(0, 3)) {
        if (!msg || msg.item_type !== "text" || !msg.text) continue;
        if (String(msg.user_id) === String(botStatus.loggedInUserId)) continue;
        const tsUs = Number(msg.timestamp || 0);
        if (bootWatermarkUs > 0 && tsUs > 0 && tsUs < bootWatermarkUs) continue;

        const parsed = parseGoonCommand(msg.text);
        if (!parsed) continue;

        const seenKey = `igbot:seen:${msg.item_id}`;
        const fresh = await deps.redis.set(seenKey, "1", "EX", 86400, "NX").catch(() => null);
        if (!fresh) continue;

        await handleThreadCommand(ig, thread.thread_id, msg.user_id, parsed);
      }
    }
  } catch (err) {
    const msg = String(err?.message || err).slice(0, 160);
    botStatus.lastError = msg;
    if (msg.toLowerCase().includes("challenge") || msg.includes("429") || msg.toLowerCase().includes("feedback_required")) {
      botStatus.pausedUntil = Date.now() + 15 * 60 * 1000;
    }
  }

  const jitter = Math.floor(Math.random() * 3000);
  scheduleNextPoll((botConfig.pollIntervalSec || 12) * 1000 + jitter);
}

function scheduleNextPoll(delayMs) {
  if (pollTimer) clearTimeout(pollTimer);
  if (!botConfig.enabled) return;
  pollTimer = setTimeout(() => {
    pollOnce().catch(() => {});
  }, delayMs);
}

export function initIgBot(injectedDeps) {
  deps = injectedDeps;
  bootWatermarkUs = Date.now() * 1000;
}
