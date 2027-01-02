import crypto from "node:crypto";
import fs from "node:fs";
import fsp from "node:fs/promises";
import http from "node:http";
import https from "node:https";
import os from "node:os";
import path from "node:path";
import { execFile, spawn } from "node:child_process";
import { Readable, Transform } from "node:stream";
import { pipeline } from "node:stream/promises";
import { promisify } from "node:util";
import express from "express";
import Redis from "ioredis";
import sharp from "sharp";
import { SocksProxyAgent } from "socks-proxy-agent";
import { warmUpAI, getAIStatus, rankBatchWithAI, scoreNsfwImage, waitForClipReady, extractClipEmbeddingAndStyle } from "./ai-engine.js";
import { handleForYouV2, getForYouPoolStats, startForYouPoolCrawler } from "./foryou-engine.js";
import {
  resolveMediaUrl,
  faststartMedia,
  generateStoryboardSprite,
  extractCoverThumb,
  proxyMediaStream,
  unifiedMultiSearch,
} from "./media-engine.js";
import { handlePixivFeed, transcodeUgoiraToMp4, handleFanboxFeed, startFanboxNsfwPoolRefresher } from "./pixiv-engine.js";
import {
  ART_SOURCES_CATALOG,
  getArtSourcesCatalog,
  handleArtBrowse,
  handleArtSearch,
  handleArtDetail,
  probeAndAddCustomSource,
  toggleArtSource,
  removeCustomArtSource,
} from "./art-engine.js";

const execFileAsync = promisify(execFile);

const PORT = Number(process.env.PORT || 4100);
const VPS_SECRET = String(process.env.VPS_SHARED_SECRET || "").trim();
const RAM_DIR = process.env.RAM_DIR || "/mnt/tt-ram";
const WATCHIT_DIR = process.env.WATCHIT_DIR || "/var/lib/tinytiny/watchit";
const WATCHIT_TMP_DIR = process.env.WATCHIT_TMP_DIR || "/var/lib/tinytiny/watchit-tmp";
const WATCHIT_MAX_BYTES = Number(process.env.WATCHIT_MAX_BYTES || 35 * 1024 * 1024 * 1024); // 35 GB
const RAM_CACHE_MAX_BYTES = Number(process.env.RAM_CACHE_MAX_BYTES || 3 * 1024 * 1024 * 1024); // 3 GB on 4 GB tmpfs
const DEFAULT_WATCHIT_TTL = 7 * 86400;

const redis = new Redis(process.env.REDIS_URL || "redis://127.0.0.1:6379", {
  maxRetriesPerRequest: 2,
  enableOfflineQueue: false,
});
redis.on("error", () => {});

const WARP_PROXY_URL = process.env.WARP_PROXY_URL || "socks5h://127.0.0.1:40000";
const warpAgent = new SocksProxyAgent(WARP_PROXY_URL);
let warpStatusCache = { ts: 0, connected: false, ip: null };

async function warpFetch(urlStr, opts = {}) {
  const method = (opts.method || "GET").toUpperCase();
  const headers = opts.headers || {};
  const body = opts.body || null;
  const timeoutMs = opts.timeoutMs || 12_000;

  const trySocks = () =>
    new Promise((resolve, reject) => {
      const u = new URL(urlStr);
      const lib = u.protocol === "http:" ? http : https;
      const req = lib.request(
        u,
        { method, headers, agent: warpAgent, timeout: timeoutMs },
        (resp) => {
          if (resp.statusCode >= 300 && resp.statusCode < 400 && resp.headers.location && (opts._redirects || 0) < 3) {
            resp.resume();
            const nextUrl = new URL(resp.headers.location, u).toString();
            if (opts.sameOrigin && new URL(nextUrl).origin !== u.origin) {
              reject(new Error("cross_origin_redirect"));
              return;
            }
            warpFetch(nextUrl, { ...opts, _redirects: (opts._redirects || 0) + 1 }).then(resolve, reject);
            return;
          }
          const chunks = [];
          let totalBytes = 0;
          const MAX_WARP_BYTES = opts.maxBytes || 16 * 1024 * 1024;
          resp.on("data", (c) => {
            totalBytes += c.length;
            if (totalBytes > MAX_WARP_BYTES) {
              req.destroy(new Error("warp_response_too_large"));
              return;
            }
            chunks.push(c);
          });
          resp.on("error", reject);
          resp.on("end", () => {
            const buf = Buffer.concat(chunks);
            const textStr = buf.toString("utf8");
            resolve({
              ok: resp.statusCode >= 200 && resp.statusCode < 300,
              status: resp.statusCode || 500,
              viaWarp: true,
              buffer: async () => buf,
              text: async () => textStr,
              json: async () => JSON.parse(textStr),
            });
          });
        }
      );
      req.on("timeout", () => { req.destroy(new Error("warp_timeout")); });
      req.on("error", reject);
      if (body) req.write(body);
      req.end();
    });

  try {
    return await trySocks();
  } catch {
    const r = await fetch(urlStr, {
      method,
      headers,
      body,
      redirect: "follow",
      signal: AbortSignal.timeout(timeoutMs),
    });
    const ab = await r.arrayBuffer();
    const buf = Buffer.from(ab);
    const textStr = buf.toString("utf8");
    return {
      ok: r.ok,
      status: r.status,
      viaWarp: false,
      buffer: async () => buf,
      text: async () => textStr,
      json: async () => JSON.parse(textStr),
    };
  }
}

async function getWarpStatus(force = false) {
  if (!force && Date.now() - warpStatusCache.ts < 60_000 && warpStatusCache.ts > 0) {
    return warpStatusCache;
  }
  try {
    const r = await warpFetch("https://www.cloudflare.com/cdn-cgi/trace", { timeoutMs: 4000 });
    const txt = await r.text();
    const ipM = txt.match(/^ip=(.+)$/m);
    const warpM = txt.match(/^warp=(.+)$/m);
    warpStatusCache = {
      ts: Date.now(),
      connected: Boolean(r.viaWarp && warpM && warpM[1].trim() === "on"),
      ip: ipM ? ipM[1].trim() : null,
    };
  } catch {
    warpStatusCache = { ts: Date.now(), connected: false, ip: null };
  }
  return warpStatusCache;
}

const app = express();
app.disable("x-powered-by");
app.use(express.json({ limit: "4mb" }));

function constantTimeEq(a, b) {
  const ab = Buffer.from(String(a || ""));
  const bb = Buffer.from(String(b || ""));
  if (ab.length !== bb.length || ab.length === 0) return false;
  return crypto.timingSafeEqual(ab, bb);
}

function requireSecret(req, res, next) {
  if (!VPS_SECRET) return res.status(503).json({ ok: false, error: "vps_secret_not_configured" });
  const provided = req.get("X-VPS-Secret") || "";
  if (!constantTimeEq(provided, VPS_SECRET)) {
    return res.status(403).json({ ok: false, error: "forbidden" });
  }
  next();
}

function isSafePublicUrl(raw) {
  try {
    const u = new URL(String(raw || "").trim());
    if (u.protocol !== "https:" && u.protocol !== "http:") return false;
    const h = u.hostname.toLowerCase();
    if (!h || h === "localhost" || h.endsWith(".local") || h.endsWith(".internal")) return false;
    if (/^(127\.|10\.|192\.168\.|169\.254\.|0\.|172\.(1[6-9]|2\d|3[01])\.)/.test(h)) return false;
    if (h.includes(":") || u.username || u.password) return false;
    return true;
  } catch {
    return false;
  }
}

function inferReferer(rawUrl) {
  try {
    const u = new URL(rawUrl);
    const h = u.hostname.toLowerCase();
    if (h.includes("rule34video") || h.includes("boomio-cdn")) return "https://rule34video.com/";
    if (h.includes("rule34")) return "https://rule34.xxx/";
    if (h.includes("yande.re")) return "https://yande.re/";
    if (h.includes("hypnohub")) return "https://hypnohub.net/";
    if (h.includes("realbooru")) return "https://realbooru.com/";
    if (h.includes("redgifs")) return "https://www.redgifs.com/";
    if (h.includes("eporner")) return "https://www.eporner.com/";
    if (h.includes("pornhub") || h.includes("phncdn")) return "https://www.pornhub.com/";
    if (h.includes("brazzers")) return "https://www.brazzers.com/";
    if (h.includes("bangbros")) return "https://www.bangbros.com/";
    if (h.includes("xvideos")) return "https://www.xvideos.com/";
    if (h.includes("xhamster")) return "https://xhamster.com/";
    if (h.includes("spankbang")) return "https://spankbang.com/";
    return `${u.protocol}//${u.host}/`;
  } catch {
    return "";
  }
}

function sanitizeId(raw) {
  const s = String(raw || "").replace(/[^A-Za-z0-9_-]/g, "").slice(0, 48);
  return s || crypto.randomBytes(6).toString("base64url");
}

function sanitizeFilename(raw) {
  const clean = String(raw || "video")
    .replace(/[^\w\s.-]/g, "")
    .replace(/\s+/g, " ")
    .trim()
    .slice(0, 80);
  return clean ? (clean.toLowerCase().endsWith(".mp4") ? clean : `${clean}.mp4`) : "video.mp4";
}

// ============================================================================
// AES-256-CTR Streaming Encryption & Seekable Range Decryption
// ============================================================================

function computeCtrCounter(ivBuf, blockIndex) {
  let ctr = BigInt("0x" + ivBuf.toString("hex"));
  ctr = (ctr + BigInt(blockIndex)) & ((1n << 128n) - 1n);
  return Buffer.from(ctr.toString(16).padStart(32, "0"), "hex");
}

function createCtrDecryptTransform(keyHex, ivHex, byteOffset = 0) {
  const key = Buffer.from(keyHex, "hex");
  const iv = Buffer.from(ivHex, "hex");
  const blockIndex = Math.floor(byteOffset / 16);
  let skip = byteOffset % 16;
  const counter = computeCtrCounter(iv, blockIndex);
  const cipher = crypto.createDecipheriv("aes-256-ctr", key, counter);
  if (skip > 0) {
    cipher.update(Buffer.alloc(skip));
  }
  return new Transform({
    transform(chunk, _enc, cb) {
      try {
        cb(null, cipher.update(chunk));
      } catch (e) {
        cb(e);
      }
    },
    flush(cb) {
      try {
        const tail = cipher.final();
        if (tail && tail.length) this.push(tail);
        cb();
      } catch (e) {
        cb(e);
      }
    },
  });
}

async function encryptFileAesCtr(srcPath, dstPath) {
  const key = crypto.randomBytes(32);
  const iv = crypto.randomBytes(16);
  const cipher = crypto.createCipheriv("aes-256-ctr", key, iv);
  await pipeline(fs.createReadStream(srcPath), cipher, fs.createWriteStream(dstPath));
  return { encKey: key.toString("hex"), encIv: iv.toString("hex") };
}

// Health (minimal public info)
app.get("/health", (_req, res) => {
  res.json({ ok: true, service: "tinytiny-vps" });
});

app.use("/vps", requireSecret);

// 1. System Stats
async function listWatchitMeta() {
  const out = [];
  const entries = await fsp.readdir(WATCHIT_DIR).catch(() => []);
  const now = Math.floor(Date.now() / 1000);
  for (const name of entries) {
    if (!name.endsWith(".json")) continue;
    try {
      const raw = await fsp.readFile(path.join(WATCHIT_DIR, name), "utf8");
      const meta = JSON.parse(raw);
      if (meta.expiresAt && meta.expiresAt <= now) continue;
      out.push(meta);
    } catch {}
  }
  return out.sort((a, b) => (b.createdAt || 0) - (a.createdAt || 0));
}

async function pruneWatchitStorage() {
  try {
    const entries = await fsp.readdir(WATCHIT_DIR).catch(() => []);
    const now = Math.floor(Date.now() / 1000);
    const live = [];
    for (const name of entries) {
      if (!name.endsWith(".json")) continue;
      const metaPath = path.join(WATCHIT_DIR, name);
      try {
        const meta = JSON.parse(await fsp.readFile(metaPath, "utf8"));
        const dataPath = path.join(WATCHIT_DIR, `${meta.id}.${meta.encrypted ? "ttenc" : "mp4"}`);
        if (meta.expiresAt && meta.expiresAt <= now) {
          await fsp.unlink(dataPath).catch(() => {});
          await fsp.unlink(path.join(WATCHIT_DIR, `${meta.id}.mp4`)).catch(() => {});
          await fsp.unlink(path.join(WATCHIT_DIR, `${meta.id}.ttenc`)).catch(() => {});
          await fsp.unlink(metaPath).catch(() => {});
        } else {
          live.push({ meta, metaPath, dataPath });
        }
      } catch {}
    }
    live.sort((a, b) => (a.meta.createdAt || 0) - (b.meta.createdAt || 0));
    let total = live.reduce((acc, x) => acc + (x.meta.sizeBytes || 0), 0);
    while (total > WATCHIT_MAX_BYTES && live.length > 0) {
      const victim = live.shift();
      total -= victim.meta.sizeBytes || 0;
      await fsp.unlink(victim.dataPath).catch(() => {});
      await fsp.unlink(victim.metaPath).catch(() => {});
    }
  } catch {}
}

const RAM_CACHE_PREFIXES = ["webm_", "hls_", "fs_", "spr_", "cov_", "rdmux_", "ugoira_"];
const RAM_TEMP_PREFIXES = ["in_", "tmp_", "vault_raw_", "vault_enc_"];

async function pruneRamCache() {
  try {
    const entries = await fsp.readdir(RAM_DIR).catch(() => []);
    const files = [];
    let total = 0;
    const now = Date.now();
    for (const name of entries) {
      const full = path.join(RAM_DIR, name);
      const st = await fsp.stat(full).catch(() => null);
      if (!st) continue;
      const isTmp = RAM_TEMP_PREFIXES.some((p) => name.startsWith(p)) || name.includes(".tmp.");
      if (isTmp) {
        if (now - st.mtimeMs > 30 * 60 * 1000) {
          await fsp.rm(full, { recursive: true, force: true }).catch(() => {});
        }
        continue;
      }
      if (!st.isFile()) {
        if (name.startsWith("ug_") && now - st.mtimeMs > 30 * 60 * 1000) {
          await fsp.rm(full, { recursive: true, force: true }).catch(() => {});
        }
        continue;
      }
      if (!RAM_CACHE_PREFIXES.some((p) => name.startsWith(p))) continue;
      files.push({ full, size: st.size, mtime: st.mtimeMs });
      total += st.size;
    }
    if (total <= RAM_CACHE_MAX_BYTES) return;
    files.sort((a, b) => a.mtime - b.mtime);
    while (total > RAM_CACHE_MAX_BYTES * 0.72 && files.length > 0) {
      const f = files.shift();
      total -= f.size;
      await fsp.unlink(f.full).catch(() => {});
    }
  } catch {}
}

setInterval(() => {
  pruneWatchitStorage();
  pruneRamCache();
}, 10 * 60 * 1000);

app.get("/vps/stats", async (_req, res) => {
  try {
    const watchitFiles = await listWatchitMeta();
    const watchitBytes = watchitFiles.reduce((acc, f) => acc + (f.sizeBytes || 0), 0);
    let ramFiles = 0;
    let ramBytes = 0;
    try {
      const entries = await fsp.readdir(RAM_DIR);
      for (const e of entries) {
        const st = await fsp.stat(path.join(RAM_DIR, e)).catch(() => null);
        if (st && st.isFile()) {
          ramFiles++;
          ramBytes += st.size;
        }
      }
    } catch {}
    let redisKeys = 0;
    try {
      redisKeys = await redis.dbsize();
    } catch {}
    res.json({
      ok: true,
      uptimeSec: Math.floor(os.uptime()),
      loadAvg: os.loadavg().map((n) => Number(n.toFixed(2))),
      memTotalMB: Math.round(os.totalmem() / 1048576),
      memFreeMB: Math.round(os.freemem() / 1048576),
      ramCacheFiles: ramFiles,
      ramCacheMB: Number((ramBytes / 1048576).toFixed(1)),
      watchitCount: watchitFiles.length,
      watchitMB: Number((watchitBytes / 1048576).toFixed(1)),
      redisKeys,
      ai: getAIStatus(),
      warp: await getWarpStatus(false),
    });
  } catch (err) {
    res.status(500).json({ ok: false, error: String(err?.message || err) });
  }
});

// ============================================================================
// 2. Watchit Ingestion Pipeline (yt-dlp + Generic HTML5 Extractor + Upload + AES-256-CTR -> Seedr)
// ============================================================================

const watchitJobs = new Map();

function setJob(jobId, patch) {
  const prev = watchitJobs.get(jobId) || { jobId, createdAt: Math.floor(Date.now() / 1000) };
  const next = { ...prev, ...patch, updatedAt: Math.floor(Date.now() / 1000) };
  watchitJobs.set(jobId, next);
  if (watchitJobs.size > 100) {
    const firstKey = watchitJobs.keys().next().value;
    if (firstKey) watchitJobs.delete(firstKey);
  }
  return next;
}

async function extractGenericPageVideo(pageUrl, ref) {
  const headers = {
    "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
    "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
  };
  if (ref) headers["Referer"] = ref;
  const r = await fetch(pageUrl, { headers, redirect: "follow" });
  if (!r.ok) throw new Error(`Page returned HTTP ${r.status}`);
  const ctype = (r.headers.get("content-type") || "").toLowerCase();
  if (ctype.includes("video") || ctype.includes("octet-stream")) {
    return { mediaUrl: pageUrl, title: "" };
  }
  const html = await r.text();
  const titleM = html.match(/<meta[^>]+property=["']og:title["'][^>]+content=["']([^"']+)["']/i) || html.match(/<title>([^<]+)<\/title>/i);
  const title = titleM ? titleM[1].replace(/&amp;/g, "&").replace(/&#039;/g, "'").replace(/&quot;/g, '"').trim() : "";

  const patterns = [
    /<meta[^>]+property=["']og:video(?::url|:secure_url)?["'][^>]+content=["'](https?:\/\/[^"']+)["']/i,
    /"contentUrl"\s*:\s*"(https?:\/\/[^"]+)"/i,
    /<source[^>]+src=["'](https?:\/\/[^"']+\.(?:mp4|m3u8)[^"']*)["']/i,
    /<video[^>]+src=["'](https?:\/\/[^"']+)["']/i,
    /(https?:\\?\/\\?\/[^"'\s<>]+\.(?:mp4|m3u8)(?:\?[^"'\s<>]*)?)/i,
  ];
  for (const re of patterns) {
    const m = html.match(re);
    if (m && m[1]) {
      const candidate = m[1].replace(/\\\//g, "/").replace(/&amp;/g, "&");
      if (isSafePublicUrl(candidate)) return { mediaUrl: candidate, title };
    }
  }
  throw new Error("No direct video or supported stream found on page (login/DRM-protected sites require uploading the video file directly)");
}

async function finalizeAndEncryptWatchit({ id, rawMp4Path, extractedTitle, ttlSec, seedrAuth, onStage }) {
  const tmpEnc = `${rawMp4Path}.ttenc`;
  const outEnc = path.join(WATCHIT_DIR, `${id}.ttenc`);
  const outMeta = path.join(WATCHIT_DIR, `${id}.json`);

  // Ensure H.264/AAC MP4 + faststart for instant mobile playback
  let readyMp4 = rawMp4Path;
  if (!rawMp4Path.toLowerCase().endsWith(".mp4")) {
    if (onStage) onStage("Transcoding to MP4 (H.264/AAC)");
    const fixedPath = `${rawMp4Path}_fixed.mp4`;
    await execFileAsync(
      "ffmpeg",
      [
        "-y", "-threads", "2", "-i", rawMp4Path,
        "-c:v", "libx264", "-preset", "fast", "-crf", "18",
        "-pix_fmt", "yuv420p", "-vf", "scale=trunc(iw/2)*2:trunc(ih/2)*2",
        "-c:a", "aac", "-b:a", "192k",
        "-movflags", "+faststart",
        fixedPath,
      ],
      { timeout: 360_000 }
    );
    await fsp.unlink(rawMp4Path).catch(() => {});
    readyMp4 = fixedPath;
  } else {
    try {
      if (onStage) onStage("Optimizing MP4 (faststart)");
      const fsPath = `${rawMp4Path}_fs.mp4`;
      await execFileAsync("ffmpeg", ["-y", "-i", rawMp4Path, "-c", "copy", "-movflags", "+faststart", fsPath], { timeout: 60_000 });
      await fsp.unlink(rawMp4Path).catch(() => {});
      readyMp4 = fsPath;
    } catch {
      // Keep original MP4 if remux fails
    }
  }

  // Probe resolution & duration
  let width = 0;
  let height = 0;
  let duration = 0;
  try {
    const { stdout: pOut } = await execFileAsync(
      "ffprobe",
      ["-v", "error", "-select_streams", "v:0", "-show_entries", "stream=width,height:format=duration", "-of", "json", readyMp4],
      { timeout: 12_000 }
    );
    const pInfo = JSON.parse(pOut);
    const st0 = pInfo?.streams?.[0];
    if (st0) {
      width = Number(st0.width || 0);
      height = Number(st0.height || 0);
    }
    if (pInfo?.format?.duration) duration = Math.round(Number(pInfo.format.duration || 0));
  } catch {}

  const st = await fsp.stat(readyMp4);
  if (onStage) onStage("Encrypting (AES-256-CTR)");
  const { encKey, encIv } = await encryptFileAesCtr(readyMp4, tmpEnc);
  await fsp.unlink(readyMp4).catch(() => {});

  const now = Math.floor(Date.now() / 1000);
  const ttl = Math.min(Math.max(Number(ttlSec) || DEFAULT_WATCHIT_TTL, 3600), 30 * 86400);
  const cleanFilename = sanitizeFilename(extractedTitle || id);

  // PRIMARY: Upload encrypted .ttenc to Seedr (keys stay strictly in Cloudflare D1, NEVER in Seedr)
  if (seedrAuth) {
    try {
      if (onStage) onStage("Uploading encrypted .ttenc to Seedr");
      const davFolder = "Watchit";
      const davPath = `${davFolder}/${id}.ttenc`;
      await fetch(`https://dav.seedr.cc/${davFolder}/`, {
        method: "MKCOL",
        headers: { Authorization: seedrAuth },
      }).catch(() => null);

      const encSt = await fsp.stat(tmpEnc);
      const putResp = await fetch(`https://dav.seedr.cc/${davPath}`, {
        method: "PUT",
        headers: {
          Authorization: seedrAuth,
          "Content-Type": "application/octet-stream",
          "Content-Length": String(encSt.size),
        },
        body: fs.createReadStream(tmpEnc),
        duplex: "half",
      });

      let seedrOk = putResp.status >= 200 && putResp.status < 300;
      if (!seedrOk) {
        const probe = await fetch(`https://dav.seedr.cc/${davPath}`, {
          method: "GET",
          headers: { Authorization: seedrAuth, Range: "bytes=0-0" },
        }).catch(() => null);
        seedrOk = Boolean(probe && (probe.status === 200 || probe.status === 206));
      }

      if (seedrOk) {
        await fsp.unlink(tmpEnc).catch(() => {});
        return {
          ok: true,
          id,
          title: extractedTitle || `Video ${id}`,
          filename: cleanFilename,
          sizeBytes: st.size,
          width,
          height,
          duration,
          createdAt: now,
          expiresAt: now + ttl,
          storage: "seedr_enc",
          davPath,
          encKey,
          encIv,
        };
      }
    } catch {}
  }

  // BACKUP: Store encrypted .ttenc on VPS NVMe (key/IV returned to Worker D1 only; not stored in VPS json!)
  if (onStage) onStage("Saving encrypted .ttenc to VPS backup");
  await fsp.rename(tmpEnc, outEnc).catch(async () => {
    await fsp.copyFile(tmpEnc, outEnc);
    await fsp.unlink(tmpEnc).catch(() => {});
  });
  const meta = {
    id,
    title: extractedTitle || `Video ${id}`,
    filename: cleanFilename,
    sizeBytes: st.size,
    width,
    height,
    duration,
    createdAt: now,
    expiresAt: now + ttl,
    storage: "vps_enc",
    encrypted: true,
  };
  await fsp.writeFile(outMeta, JSON.stringify(meta));
  pruneWatchitStorage();
  return { ok: true, ...meta, encKey, encIv };
}

const YTDLP_BIN = fs.existsSync("/opt/tinytiny-vps/ig-venv/bin/yt-dlp") ? "/opt/tinytiny-vps/ig-venv/bin/yt-dlp" : "yt-dlp";
const PY_BIN = fs.existsSync("/opt/tinytiny-vps/ig-venv/bin/python") ? "/opt/tinytiny-vps/ig-venv/bin/python" : "python3";
const WATCHIT_EXTRACTOR = path.join(path.dirname(new URL(import.meta.url).pathname), "watchit_extract.py");

function runWatchitPyHelper(mode, payload, timeoutMs = 45_000) {
  return new Promise((resolve, reject) => {
    const child = spawn(PY_BIN, [WATCHIT_EXTRACTOR, mode], { stdio: ["pipe", "pipe", "pipe"] });
    let out = "";
    let err = "";
    const timer = setTimeout(() => {
      try { child.kill("SIGKILL"); } catch {}
      reject(new Error(`watchit_helper_timeout_${mode}`));
    }, timeoutMs);
    child.stdout.on("data", (d) => { out += d.toString(); });
    child.stderr.on("data", (d) => { err += d.toString(); });
    child.on("close", () => {
      clearTimeout(timer);
      try {
        const line = out.trim().split("\n").pop() || "{}";
        resolve(JSON.parse(line));
      } catch {
        reject(new Error((err || out || `watchit_helper_failed_${mode}`).slice(0, 140)));
      }
    });
    child.stdin.end(JSON.stringify(payload || {}));
  });
}

async function runUrlWatchitIngestion({ id, url, rawTitle, rawRef, ttlSec, quality, seedrAuth, onStage }) {
  await fsp.mkdir(WATCHIT_TMP_DIR, { recursive: true }).catch(() => {});
  const tmpPrefix = path.join(WATCHIT_TMP_DIR, `wi_${id}_${Date.now()}`);
  const ref = rawRef || inferReferer(url);
  const maxH = quality === "720p" ? 720 : quality === "1080p" ? 1080 : 2160;

  try {
    if (onStage) onStage("Extracting & downloading best quality");
    const baseArgs = (target, useWarp = false, extraRef = "", cookieHeader = "") => {
      const a = [
        "--no-playlist",
        "--no-warnings",
        "--newline",
        "--progress",
        "--geo-bypass",
        "--no-check-certificate",
        "--impersonate", "chrome",
        "--extractor-retries", "2",
        "--max-filesize", "500M",
        "--socket-timeout", "25",
        "--retries", "2",
        "--concurrent-fragments", "6",
        "-S", `res:${maxH},vcodec:h264,acodec:aac,ext:mp4:m4a`,
        "-f", `bv*[height<=${maxH}][filesize<500M]+ba/b[height<=${maxH}]/bv*[height<=${maxH}]+ba/bv*+ba/b`,
        "--merge-output-format", "mp4",
        "--remux-video", "mp4",
        "--postprocessor-args", "Merger+ffmpeg:-movflags +faststart",
        "--user-agent", "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
        "-o", `${tmpPrefix}.%(ext)s`,
        "--print", "after_move:TITLE:%(title)s",
      ];
      if (useWarp) a.push("--proxy", "socks5h://127.0.0.1:40000");
      const finalRef = extraRef || ref;
      if (finalRef) {
        a.push("--add-header", `Referer:${finalRef}`);
        try {
          const uo = new URL(finalRef);
          a.push("--add-header", `Origin:${uo.origin}`);
        } catch {}
      }
      if (cookieHeader) a.push("--add-header", `Cookie:${cookieHeader}`);
      a.push(target);
      return a;
    };

    const spawnYtdlp = (args) => new Promise((resolve, reject) => {
      const child = spawn(YTDLP_BIN, args, { stdio: ["ignore", "pipe", "pipe"] });
      let out = "";
      let err = "";
      let lastStageAt = 0;
      const timer = setTimeout(() => {
        try { child.kill("SIGKILL"); } catch {}
        reject(new Error("Download timed out"));
      }, 360_000);
      const parseLine = (line) => {
        const now = Date.now();
        if (onStage && now - lastStageAt > 600) {
          const pm = line.match(/\[download\]\s+(\d+(?:\.\d+)?)%(?:\s+of\s+~?\s*([\d.]+\S+))?(?:\s+at\s+([\d.]+\S+))?/i);
          if (pm) {
            const pct = Math.round(Number(pm[1]));
            const spd = pm[3] ? ` · ${pm[3]}` : "";
            const sz = pm[2] ? ` of ${pm[2]}` : "";
            onStage(`Downloading ${pct}%${sz}${spd}`);
            lastStageAt = now;
          } else if (line.includes("[Merger]") || line.includes("[VideoRemuxer]")) {
            onStage("Remuxing MP4");
            lastStageAt = now;
          }
        }
      };
      child.stdout.on("data", (buf) => {
        const s = buf.toString();
        out += s;
        for (const l of s.split(/\r?\n/)) parseLine(l);
      });
      child.stderr.on("data", (buf) => {
        const s = buf.toString();
        err += s;
        for (const l of s.split(/\r?\n/)) parseLine(l);
      });
      child.on("close", (code) => {
        clearTimeout(timer);
        if (code === 0) resolve({ stdout: out, stderr: err });
        else reject(new Error((err || out || `yt-dlp exit ${code}`).trim().slice(-180)));
      });
    });

    const runYtdlp = async (target, extraRef = "", cookieHeader = "", preferWarp = null) => {
      const order = preferWarp === true ? [true, false] : (preferWarp === false ? [false, true] : [false, true]);
      let lastErr = null;
      for (const w of order) {
        try {
          return await spawnYtdlp(baseArgs(target, w, extraRef, cookieHeader));
        } catch (e) {
          lastErr = e;
        }
      }
      throw lastErr || new Error("yt-dlp failed");
    };

    let extractedTitle = rawTitle || "";
    try {
      const { stdout } = await runYtdlp(url);
      const tm = stdout.match(/^TITLE:(.+)$/m);
      if (!extractedTitle && tm && tm[1]) extractedTitle = tm[1].trim().slice(0, 120);
    } catch {
      // Fallback: Chrome 131 + WARP + iframe + Playwright network-intercept extractor (works on Pornhub, FamilyPorner, & any tube)
      if (onStage) onStage("Trying Chrome + WARP / browser extractor");
      const gen = await runWatchitPyHelper("extract", { url, referer: ref }, 55_000);
      if (!gen?.mediaUrl) throw new Error(gen?.error || "No direct video or supported stream found on page");
      if (!extractedTitle && gen.title) extractedTitle = String(gen.title).slice(0, 120);
      const mediaRef = gen.referer || ref || url;
      const cookieHeader = gen.cookies && typeof gen.cookies === "object"
        ? Object.entries(gen.cookies).map(([k, v]) => `${k}=${v}`).join("; ")
        : "";
      if (String(gen.mediaUrl).toLowerCase().includes(".m3u8")) {
        await runYtdlp(gen.mediaUrl, mediaRef, cookieHeader, Boolean(gen.useWarp));
      } else {
        const dl = await runWatchitPyHelper("download", {
          mediaUrl: gen.mediaUrl,
          outPath: `${tmpPrefix}.mp4`,
          referer: mediaRef,
          cookies: gen.cookies || {},
          useWarp: Boolean(gen.useWarp),
        }, 240_000);
        if (!dl?.ok) throw new Error(dl?.error || "Upstream download failed");
      }
    }

    const tmpFiles = await fsp.readdir(WATCHIT_TMP_DIR);
    const match = tmpFiles.find((f) => f.startsWith(path.basename(tmpPrefix)));
    if (!match) throw new Error("Downloaded video file not found");
    const downloadedPath = path.join(WATCHIT_TMP_DIR, match);
    if ((await fsp.stat(downloadedPath)).size > 500 * 1024 * 1024) throw new Error("Video exceeds 500 MB");

    return await finalizeAndEncryptWatchit({
      id,
      rawMp4Path: downloadedPath,
      extractedTitle,
      ttlSec,
      seedrAuth,
      onStage,
    });
  } catch (err) {
    try {
      const tmpFiles = await fsp.readdir(WATCHIT_TMP_DIR);
      for (const f of tmpFiles) {
        if (f.startsWith(path.basename(tmpPrefix))) {
          await fsp.unlink(path.join(WATCHIT_TMP_DIR, f)).catch(() => {});
        }
      }
    } catch {}
    throw err;
  }
}

const WATCHIT_SEARCHER = path.join(path.dirname(new URL(import.meta.url).pathname), "watchit_search.py");

app.post("/vps/watchit/search", async (req, res) => {
  const q = String(req.body?.q || "").trim().slice(0, 100);
  const source = String(req.body?.source || "all").toLowerCase().trim();
  const page = Math.min(Math.max(Number(req.body?.page) || 1, 1), 10);
  if (!q) return res.json({ ok: true, items: [], page });
  const cacheKey = `watchit:search:v2:${source}:${page}:${q.toLowerCase()}`;
  try {
    const cached = await redis.get(cacheKey);
    if (cached) return res.json(JSON.parse(cached));
  } catch {}
  try {
    const data = await new Promise((resolve, reject) => {
      const child = spawn(PY_BIN, [WATCHIT_SEARCHER], { stdio: ["pipe", "pipe", "pipe"] });
      let out = "";
      let err = "";
      const t = setTimeout(() => { try { child.kill("SIGKILL"); } catch {} reject(new Error("search_timeout")); }, 20_000);
      child.stdout.on("data", (d) => { out += d.toString(); });
      child.stderr.on("data", (d) => { err += d.toString(); });
      child.on("close", () => {
        clearTimeout(t);
        try { resolve(JSON.parse(out.trim().split("\n").pop() || "{}")); }
        catch { reject(new Error((err || out || "search_failed").slice(0, 120))); }
      });
      child.stdin.end(JSON.stringify({ q, source, page }));
    });
    if (data?.ok && Array.isArray(data.items) && data.items.length) {
      await redis.set(cacheKey, JSON.stringify(data), "EX", 600).catch(() => {});
    }
    return res.json(data);
  } catch (e) {
    return res.status(502).json({ ok: false, error: String(e?.message || e).slice(0, 120) });
  }
});

app.post("/vps/watchit/create", async (req, res) => {
  const { id: rawId, url, title: rawTitle, referer: rawRef, ttlSec, quality, seedrAuth, async: isAsync } = req.body || {};
  if (!isSafePublicUrl(url)) {
    return res.status(400).json({ ok: false, error: "Invalid or unsafe URL" });
  }
  const id = sanitizeId(rawId);

  if (isAsync) {
    setJob(id, { status: "running", stage: "Queued", id });
    res.json({ ok: true, async: true, jobId: id });
    runUrlWatchitIngestion({
      id,
      url,
      rawTitle,
      rawRef,
      ttlSec,
      quality,
      seedrAuth,
      onStage: (stage) => setJob(id, { status: "running", stage }),
    })
      .then((result) => setJob(id, { status: "done", stage: "Ready", result }))
      .catch((err) => setJob(id, { status: "error", error: String(err?.message || err).slice(0, 300) }));
    return;
  }

  try {
    const result = await runUrlWatchitIngestion({ id, url, rawTitle, rawRef, ttlSec, quality, seedrAuth });
    res.json(result);
  } catch (err) {
    res.status(502).json({ ok: false, error: String(err?.message || err).slice(0, 300) });
  }
});

// Direct File Upload (MKV, MP4, MOV, WEBM, AVI, M4V, TS, FLV -> MP4 -> AES-256-CTR -> Seedr/VPS)
app.post("/vps/watchit/upload", async (req, res) => {
  const id = sanitizeId(req.get("X-Watchit-Id") || "");
  const rawName = String(req.get("X-Filename") || "upload.mp4").trim();
  const rawTitle = String(req.get("X-Title") || "").trim().slice(0, 90);
  const ttlSec = Number(req.get("X-Ttl-Sec") || DEFAULT_WATCHIT_TTL);
  const seedrAuth = req.get("X-Seedr-Auth") || "";
  const extMatch = rawName.toLowerCase().match(/\.(mp4|mkv|mov|webm|avi|m4v|ts|flv)$/);
  const ext = extMatch ? `.${extMatch[1]}` : ".mp4";
  await fsp.mkdir(WATCHIT_TMP_DIR, { recursive: true }).catch(() => {});
  const tmpRaw = path.join(WATCHIT_TMP_DIR, `up_${id}_${Date.now()}${ext}`);

  setJob(id, { status: "running", stage: "Receiving uploaded video", id });
  try {
    await pipeline(req, fs.createWriteStream(tmpRaw));
    const st = await fsp.stat(tmpRaw);
    if (st.size < 1024) throw new Error("Uploaded file is empty");
    if (st.size > 1200 * 1024 * 1024) throw new Error("File exceeds 1.2 GB limit");

    // Respond immediately with jobId so Worker never times out during MKV->MP4 transcode + Seedr upload
    res.json({ ok: true, async: true, jobId: id });

    const extractedTitle = rawTitle || rawName.replace(/\.[^.]+$/, "");
    finalizeAndEncryptWatchit({
      id,
      rawMp4Path: tmpRaw,
      extractedTitle,
      ttlSec,
      seedrAuth,
      onStage: (stage) => setJob(id, { status: "running", stage }),
    })
      .then((result) => setJob(id, { status: "done", stage: "Ready", result }))
      .catch(async (err) => {
        await fsp.unlink(tmpRaw).catch(() => {});
        setJob(id, { status: "error", error: String(err?.message || err).slice(0, 300) });
      });
  } catch (err) {
    await fsp.unlink(tmpRaw).catch(() => {});
    setJob(id, { status: "error", error: String(err?.message || err).slice(0, 300) });
    if (!res.headersSent) {
      res.status(400).json({ ok: false, error: String(err?.message || err).slice(0, 200) });
    }
  }
});

app.get("/vps/watchit/job/:jobId", (req, res) => {
  const jobId = sanitizeId(req.params.jobId);
  const job = watchitJobs.get(jobId);
  if (!job) return res.status(404).json({ ok: false, error: "job_not_found" });
  res.json({ ok: true, ...job });
});

app.get("/vps/watchit/list", async (_req, res) => {
  res.json({ ok: true, items: await listWatchitMeta() });
});

app.delete("/vps/watchit/:id", async (req, res) => {
  const id = sanitizeId(req.params.id);
  await fsp.unlink(path.join(WATCHIT_DIR, `${id}.mp4`)).catch(() => {});
  await fsp.unlink(path.join(WATCHIT_DIR, `${id}.ttenc`)).catch(() => {});
  await fsp.unlink(path.join(WATCHIT_DIR, `${id}.json`)).catch(() => {});
  res.json({ ok: true, id });
});

function parseByteRange(range, size) {
  const match = /^bytes=(\d*)-(\d*)$/i.exec(range);
  if (!match || size <= 0 || (!match[1] && !match[2])) return null;
  const start = match[1] ? Number(match[1]) : Math.max(0, size - Number(match[2]));
  const end = match[1] && match[2] ? Math.min(size - 1, Number(match[2])) : size - 1;
  if (!Number.isSafeInteger(start) || start > end) return null;
  return { start, end };
}

async function streamFileWithRange(req, res, filePath, filename, asDownload, encKey = "", encIv = "") {
  const st = await fsp.stat(filePath).catch(() => null);
  if (!st || !st.isFile()) return res.status(404).json({ ok: false, error: "not_found" });
  const total = st.size;
  const range = req.headers.range;
  res.setHeader("Content-Type", "video/mp4");
  res.setHeader("Accept-Ranges", "bytes");
  res.setHeader("Cache-Control", encKey ? "private, no-store" : "public, max-age=3600");
  if (asDownload) {
    res.setHeader("Content-Disposition", `attachment; filename="${sanitizeFilename(filename)}"`);
  }
  const encrypted = Boolean(encKey && encIv);
  if (range) {
    const bounds = parseByteRange(range, total);
    if (!bounds) return res.status(416).setHeader("Content-Range", "bytes */" + total).end();
    const { start, end } = bounds;
    res.status(206);
    res.setHeader("Content-Range", `bytes ${start}-${end}/${total}`);
    res.setHeader("Content-Length", String(end - start + 1));
    if (req.method === "HEAD") return res.end();
    const rs = fs.createReadStream(filePath, { start, end });
    res.on("close", () => { try { rs.destroy(); } catch {} });
    rs.on("error", () => { try { res.end(); } catch {} });
    if (encrypted) {
      const dec = createCtrDecryptTransform(encKey, encIv, start);
      dec.on("error", () => { try { res.end(); } catch {} });
      rs.pipe(dec).pipe(res);
    } else {
      rs.pipe(res);
    }
  } else {
    res.status(200);
    res.setHeader("Content-Length", String(total));
    if (req.method === "HEAD") return res.end();
    const rs = fs.createReadStream(filePath);
    res.on("close", () => { try { rs.destroy(); } catch {} });
    rs.on("error", () => { try { res.end(); } catch {} });
    if (encrypted) {
      const dec = createCtrDecryptTransform(encKey, encIv, 0);
      dec.on("error", () => { try { res.end(); } catch {} });
      rs.pipe(dec).pipe(res);
    } else {
      rs.pipe(res);
    }
  }
}

// Decrypt-on-the-fly streaming for Seedr-stored encrypted .ttenc files
app.get("/vps/watchit/seedr-stream", async (req, res) => {
  const davPath = String(req.get("X-Dav-Path") || "").replace(/^\/+/, "");
  const seedrAuth = req.get("X-Seedr-Auth") || "";
  const encKey = req.get("X-Enc-Key") || "";
  const encIv = req.get("X-Enc-Iv") || "";
  const filename = req.get("X-Filename") || "video.mp4";
  const asDownload = req.get("X-Download") === "1";
  const totalSize = Number(req.get("X-File-Size") || 0);
  if (!davPath || !seedrAuth || !encKey || !encIv) {
    return res.status(400).json({ ok: false, error: "missing_seedr_decrypt_headers" });
  }
  const encodedPath = davPath.split("/").map(encodeURIComponent).join("/");
  const seedrUrl = `https://dav.seedr.cc/${encodedPath}`;
  const fwdHeaders = { Authorization: seedrAuth };
  const range = req.headers.range;
  let start = 0;
  if (range && range.startsWith("bytes=")) {
    fwdHeaders["Range"] = range;
    const m = range.slice(6).split("-")[0];
    if (m) start = Number(m) || 0;
  }

  const ctrl = new AbortController();
  res.on("close", () => ctrl.abort());
  try {
    const upstream = await fetch(seedrUrl, { method: req.method, headers: fwdHeaders, signal: ctrl.signal });
    if (!upstream.ok && upstream.status !== 206) {
      return res.status(upstream.status).send("Seedr upstream error");
    }
    const cr = upstream.headers.get("content-range");
    if (upstream.status === 200) {
      start = 0;
    } else if (cr) {
      const crm = cr.match(/bytes\s+(\d+)-/i);
      if (crm) start = Number(crm[1]) || 0;
    }
    res.status(upstream.status);
    res.setHeader("Content-Type", "video/mp4");
    res.setHeader("Accept-Ranges", "bytes");
    res.setHeader("Cache-Control", "private, max-age=3600");
    if (asDownload) {
      res.setHeader("Content-Disposition", `attachment; filename="${sanitizeFilename(filename)}"`);
    }
    const cl = upstream.headers.get("content-length") || (totalSize > 0 && !range ? String(totalSize) : "");
    if (cl) res.setHeader("Content-Length", cl);
    if (cr) res.setHeader("Content-Range", cr);
    if (req.method === "HEAD" || !upstream.body) return res.end();

    const upStream = Readable.fromWeb(upstream.body);
    const dec = createCtrDecryptTransform(encKey, encIv, start);
    res.on("close", () => { try { upStream.destroy(); } catch {} });
    upStream.on("error", () => { try { res.end(); } catch {} });
    dec.on("error", () => { try { res.end(); } catch {} });
    upStream.pipe(dec).pipe(res);
  } catch (err) {
    if (!res.headersSent) res.status(502).json({ ok: false, error: String(err?.message || err) });
  }
});

app.get("/vps/watchit/:id/stream", async (req, res) => {
  const id = sanitizeId(req.params.id);
  const encKey = req.get("X-Enc-Key") || "";
  const encIv = req.get("X-Enc-Iv") || "";
  const encPath = path.join(WATCHIT_DIR, `${id}.ttenc`);
  if (fs.existsSync(encPath)) {
    return streamFileWithRange(req, res, encPath, `${id}.mp4`, false, encKey, encIv);
  }
  await streamFileWithRange(req, res, path.join(WATCHIT_DIR, `${id}.mp4`), `${id}.mp4`, false);
});

app.get("/vps/watchit/:id/download", async (req, res) => {
  const id = sanitizeId(req.params.id);
  const encKey = req.get("X-Enc-Key") || "";
  const encIv = req.get("X-Enc-Iv") || "";
  let filename = `${id}.mp4`;
  try {
    const meta = JSON.parse(await fsp.readFile(path.join(WATCHIT_DIR, `${id}.json`), "utf8"));
    if (meta.filename) filename = meta.filename;
  } catch {}
  const encPath = path.join(WATCHIT_DIR, `${id}.ttenc`);
  if (fs.existsSync(encPath)) {
    return streamFileWithRange(req, res, encPath, filename, true, encKey, encIv);
  }
  await streamFileWithRange(req, res, path.join(WATCHIT_DIR, `${id}.mp4`), filename, true);
});

// 3. iOS Rule34 .webm -> .mp4 Live Transcoder (strictly in /mnt/tt-ram tmpfs)
const transcodeInFlight = new Map();

app.get("/vps/transcode/webm", async (req, res) => {
  const rawUrl = String(req.query.url || "").trim();
  if (!isSafePublicUrl(rawUrl)) return res.status(400).json({ ok: false, error: "invalid_url" });
  const hash = crypto.createHash("sha256").update(rawUrl).digest("hex").slice(0, 20);
  const cachedMp4 = path.join(RAM_DIR, `webm_${hash}.mp4`);

  if (fs.existsSync(cachedMp4)) {
    return streamFileWithRange(req, res, cachedMp4, `${hash}.mp4`, false);
  }

  let job = transcodeInFlight.get(hash);
  if (!job) {
    job = (async () => {
      const inFile = path.join(RAM_DIR, `in_${hash}.webm`);
      const tmpOut = path.join(RAM_DIR, `tmp_${hash}.mp4`);
      try {
        const headers = { "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15" };
        const ref = inferReferer(rawUrl);
        if (ref) headers["Referer"] = ref;
        const r = await fetch(rawUrl, { headers, redirect: "follow" });
        if (!r.ok) throw new Error(`Upstream HTTP ${r.status}`);
        const buf = Buffer.from(await r.arrayBuffer());
        if (buf.byteLength > 120 * 1024 * 1024) throw new Error("Source too large (>120MB)");
        await fsp.writeFile(inFile, buf);
        await execFileAsync(
          "ffmpeg",
          [
            "-y", "-i", inFile,
            "-c:v", "libx264", "-preset", "veryfast", "-crf", "23",
            "-pix_fmt", "yuv420p", "-vf", "scale=trunc(iw/2)*2:trunc(ih/2)*2",
            "-c:a", "aac", "-b:a", "128k",
            "-movflags", "+faststart",
            tmpOut,
          ],
          { timeout: 120_000 }
        );
        await fsp.rename(tmpOut, cachedMp4);
        pruneRamCache();
      } finally {
        await fsp.unlink(inFile).catch(() => {});
        await fsp.unlink(tmpOut).catch(() => {});
        transcodeInFlight.delete(hash);
      }
    })();
    transcodeInFlight.set(hash, job);
  }

  try {
    await job;
    return streamFileWithRange(req, res, cachedMp4, `${hash}.mp4`, false);
  } catch (err) {
    return res.status(502).json({ ok: false, error: String(err?.message || err).slice(0, 200) });
  }
});

// 4. Fast WebP Thumbnail Resizer (Redis RAM-cached)
app.get("/vps/thumb", async (req, res) => {
  const rawUrl = String(req.query.url || "").trim();
  const width = Math.min(Math.max(Number(req.query.w) || 420, 120), 960);
  if (!isSafePublicUrl(rawUrl)) return res.status(400).json({ ok: false, error: "invalid_url" });
  const key = `thumb:${width}:${crypto.createHash("sha256").update(rawUrl).digest("hex").slice(0, 20)}`;

  try {
    const cached = await redis.getBuffer(key).catch(() => null);
    if (cached && cached.length > 0) {
      res.setHeader("Content-Type", "image/webp");
      res.setHeader("Cache-Control", "public, max-age=86400");
      res.setHeader("X-Cache", "HIT");
      return res.send(cached);
    }
    const headers = { "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15" };
    const ref = inferReferer(rawUrl);
    if (ref) headers["Referer"] = ref;
    let rawBuf = null;
    try {
      const r = await fetch(rawUrl, { headers, redirect: "follow", signal: AbortSignal.timeout(10_000) });
      if (r.ok) rawBuf = Buffer.from(await r.arrayBuffer());
    } catch {}
    if (!rawBuf) {
      const wr = await warpFetch(rawUrl, { headers, timeoutMs: 10_000, maxBytes: 12 * 1024 * 1024 });
      if (!wr.ok) return res.status(502).json({ ok: false, error: `upstream_${wr.status}` });
      rawBuf = await wr.buffer();
    }
    const out = await sharp(rawBuf, { animated: false })
      .resize({ width, withoutEnlargement: true })
      .webp({ quality: 78 })
      .toBuffer();
    await redis.set(key, out, "EX", 1800).catch(() => {});
    res.setHeader("Content-Type", "image/webp");
    res.setHeader("Cache-Control", "public, max-age=86400");
    res.setHeader("X-Cache", "MISS");
    res.send(out);
  } catch (err) {
    res.status(502).json({ ok: false, error: String(err?.message || err).slice(0, 160) });
  }
});

// 5. Phase 3 Redis-Cached Feed Endpoints (Sub-150ms loads for Rule34Video, Reddit, Eporner)
app.get("/vps/scrape/spankbang", async (req, res) => {
  const page = Math.max(1, Math.min(1000, parseInt(req.query.page, 10) || 1));
  const query = String(req.query.q || "").trim().slice(0, 120);
  const mode = req.query.sort === "new" ? "new_videos" : req.query.sort === "top" ? "most_popular" : "trending_videos";
  const path = query ? "s/" + encodeURIComponent(query).replace(/%20/g, "+") : mode;
  const key = "sb:list:" + path + ":" + page;
  try {
    const cached = await redis.get(key).catch(() => null);
    if (cached) return res.type("text/plain").send(cached);
    const response = await warpFetch("https://spankbang.com/" + path + "/" + page + "/", {
      headers: { "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36" },
      timeoutMs: 8000,
      sameOrigin: true,
      maxBytes: 4 * 1024 * 1024,
    });
    if (!response.ok) return res.status(502).json({ ok: false, error: "listing_failed" });
    const html = await response.text();
    if (!html.includes("/video/")) return res.status(502).json({ ok: false, error: "empty_listing" });
    await redis.set(key, html, "EX", 120).catch(() => {});
    res.type("text/plain").send(html);
  } catch {
    res.status(502).json({ ok: false, error: "listing_failed" });
  }
});

app.get("/vps/scrape/rule34video", async (req, res) => {
  const q = String(req.query.q || "").trim();
  const sort = String(req.query.sort || "latest").toLowerCase();
  const page = sort === "random" ? 1 + Math.floor(Math.random() * 20) : Math.max(1, Number(req.query.page) || 1);
  const cacheKey = `r34v:list:v2:${sort}:${page}:${q.toLowerCase()}`;

  try {
    const cached = await redis.get(cacheKey).catch(() => null);
    if (cached) {
      res.setHeader("Content-Type", "application/json");
      res.setHeader("X-Cache", "HIT");
      return res.send(cached);
    }

    let targetUrl;
    if (q) {
      const slug = encodeURIComponent(q.replace(/_/g, " ").trim()).replace(/%20/g, "-");
      const sortParam = sort === "top" ? "rating" : ["popular", "hot", "trending"].includes(sort) ? "video_viewed" : "post_date";
      targetUrl = `https://rule34video.com/search/${slug}/?sort_by=${sortParam}&from_videos=${page}`;
    } else if (sort === "top") {
      targetUrl = `https://rule34video.com/top-rated/${page}/`;
    } else if (["popular", "hot", "trending"].includes(sort)) {
      targetUrl = `https://rule34video.com/most-popular/${page}/`;
    } else {
      targetUrl = `https://rule34video.com/latest-updates/${page}/`;
    }

    const r = await warpFetch(targetUrl, {
      headers: {
        "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
        "Referer": "https://rule34video.com/",
      },
      timeoutMs: 12_000,
    });
    if (!r.ok) return res.status(502).json({ ok: false, error: `upstream_${r.status}` });
    const html = await r.text();

    const items = [];
    const seen = new Set();
    const cardRe = /<a[^>]+href="((?:https?:\/\/rule34video\.com)?\/video\/(\d+)\/[^"]+)"[^>]*>([\s\S]*?)<\/a>/gi;
    let m;
    while ((m = cardRe.exec(html)) !== null) {
      const pageUrl = new URL(m[1], "https://rule34video.com").href;
      const vidId = m[2];
      if (seen.has(vidId)) continue;
      seen.add(vidId);
      const title = (m[0].match(/(?:title|alt)="([^"]+)"/i)?.[1] || "Rule34Video").replace(/&amp;/g, "&").replace(/&#039;/g, "'").replace(/&quot;/g, '"').trim();
      const inner = m[3];
      const imgM = inner.match(/data-original="([^"]+)"/i) || inner.match(/src="(https?:\/\/[^"]+)"/i);
      const durM = inner.match(/class="time"[^>]*>\s*([0-9:]+)\s*</i);
      items.push({
        id: `r34v_${vidId}`,
        videoId: vidId,
        title,
        pageUrl,
        thumbUrl: imgM ? new URL(imgM[1], pageUrl).href : "",
        durationText: durM ? durM[1] : "",
      });
    }

    const payload = JSON.stringify({ ok: true, page, items });
    await redis.set(cacheKey, payload, "EX", 180).catch(() => {});
    res.setHeader("Content-Type", "application/json");
    res.setHeader("X-Cache", "MISS");
    res.send(payload);
  } catch (err) {
    res.status(502).json({ ok: false, error: String(err?.message || err).slice(0, 160) });
  }
});

function resolveWarpRedirect(urlStr, timeoutMs = 6000) {
  return new Promise((resolve) => {
    try {
      const u = new URL(urlStr);
      const lib = u.protocol === "http:" ? http : https;
      const req = lib.request(
        u,
        {
          method: "HEAD",
          agent: warpAgent,
          timeout: timeoutMs,
          headers: {
            "User-Agent": X_UA,
            Referer: "https://rule34video.com/",
          },
        },
        (resp) => {
          resp.resume();
          const loc = resp.headers.location;
          if (resp.statusCode >= 300 && resp.statusCode < 400 && loc) {
            try {
              resolve(new URL(loc, u).toString());
              return;
            } catch {}
          }
          resolve(null);
        }
      );
      req.on("timeout", () => { req.destroy(); resolve(null); });
      req.on("error", () => resolve(null));
      req.end();
    } catch {
      resolve(null);
    }
  });
}

app.get("/vps/scrape/rule34video/resolve", async (req, res) => {
  const pageUrl = String(req.query.url || "").trim();
  const force = req.query.force === "1" || req.query.force === "true";
  if (!isSafePublicUrl(pageUrl)) return res.status(400).json({ ok: false, error: "invalid_url" });
  const cacheKey = `r34v:res:v5:${crypto.createHash("sha256").update(pageUrl).digest("hex").slice(0, 20)}`;

  try {
    if (!force) {
      const cached = await redis.get(cacheKey).catch(() => null);
      if (cached) {
        res.setHeader("Content-Type", "application/json");
        res.setHeader("X-Cache", "HIT");
        return res.send(cached);
      }
    }

    // Fast path (~300ms): WARP-routed HTML KVS extraction + HEAD 302 resolve to direct boomio-cdn.com MP4 (IP-free!)
    let mp4Url = "";
    let streams = [];
    let title = "";
    let thumbUrl = "";
    let uploaderId = "";
    let uploaderName = "";
    try {
      const hr = await warpFetch(pageUrl, {
        headers: {
          "User-Agent": X_UA,
          Referer: "https://rule34video.com/",
          Accept: "text/html,application/xhtml+xml,*/*;q=0.8",
        },
        timeoutMs: 9000,
      });
      if (hr.ok) {
        const html = await hr.text();
        const directMatches = [...html.matchAll(/https:\/\/rule34video\.com\/get_file\/[^"'<>\\\s]+/g)]
          .map((m) => m[0].replace(/&amp;/g, "&"))
          .filter((u) => u.includes(".mp4"));
        const withToken = [...new Set(directMatches.filter((u) => u.includes("v-acctoken=")))];
        const uniqueDirect = withToken.length > 0 ? withToken : [...new Set(directMatches)];
        uniqueDirect.sort((a, b) => {
          // Mobile-first quality ranking: 720p -> 1080p -> 480p -> 360p -> 2160p
          const score = (u) => (u.includes("720") ? 5 : u.includes("1080") ? 4 : u.includes("480") ? 3 : u.includes("360") ? 2 : u.includes("2160") ? 1 : 2);
          return score(b) - score(a);
        });
        if (uniqueDirect.length) {
          // Resolve the WARP-IP-bound get_file 302 redirect to the final IP-free boomio-cdn.com MP4 URL!
          const topCands = uniqueDirect.slice(0, 3);
          const resolved = await Promise.all(topCands.map((u) => resolveWarpRedirect(u)));
          const cdnUrls = [...new Set(resolved.filter((u) => u && u.startsWith("https://")))];
          if (cdnUrls.length) {
            streams = cdnUrls;
            mp4Url = streams[0];
          }
        }
        title = html.match(/<title>([^<]+)<\/title>/i)?.[1]?.replace(/\s*[-|].*$/, "").trim() || "";
        thumbUrl = html.match(/preview_url\s*:\s*'([^']+)'/)?.[1] || "";
        const upBlock = html.match(/Uploaded by[\s\S]{0,600}?href="https:\/\/rule34video\.com\/members\/(\d+)\/"[\s\S]{0,400}?alt="([^"]+)"/i)
          || html.match(/href="https:\/\/rule34video\.com\/members\/(\d+)\/"[\s\S]{0,300}?alt="([^"]+)"/i);
        if (upBlock) {
          uploaderId = upBlock[1];
          uploaderName = upBlock[2].trim();
        }
      }
    } catch {}

    // Fallback: yt-dlp routed through Cloudflare WARP SOCKS5H
    if (!mp4Url) {
      const { stdout } = await execFileAsync(
        YTDLP_BIN,
        [
          "--no-warnings", "--dump-single-json",
          "--impersonate", "chrome",
          "--proxy", "socks5h://127.0.0.1:40000",
          "-f", "best[height<=1080][ext=mp4]/best[ext=mp4]/best",
          "--add-header", "Referer:https://rule34video.com/",
          pageUrl,
        ],
        { timeout: 22_000, maxBuffer: 4 * 1024 * 1024 }
      );
      const info = JSON.parse(stdout);
      const rawYtUrl = info.url || "";
      if (rawYtUrl) {
        const finalUrl = rawYtUrl.includes("rule34video.com/get_file/")
          ? ((await resolveWarpRedirect(rawYtUrl)) || rawYtUrl)
          : rawYtUrl;
        mp4Url = finalUrl;
        streams = [finalUrl];
      }
      title = title || info.title || "";
      thumbUrl = thumbUrl || info.thumbnail || "";
    }

    if (!mp4Url) return res.status(404).json({ ok: false, error: "r34v_no_mp4" });

    const payload = JSON.stringify({
      ok: true,
      mp4Url,
      streams,
      title,
      duration: 0,
      thumbUrl,
      uploaderId: uploaderId || null,
      uploaderName: uploaderName || null,
      headers: { Referer: "https://rule34video.com/" },
      expiresAt: Math.floor(Date.now() / 1000) + 900,
    });
    await redis.set(cacheKey, payload, "EX", 900).catch(() => {});
    res.setHeader("Content-Type", "application/json");
    res.setHeader("X-Cache", "MISS");
    res.send(payload);
  } catch (err) {
    res.status(502).json({ ok: false, error: String(err?.message || err).slice(0, 200) });
  }
});

// Rule34Video Member / Uploader Gallery ("Uploaded by")
app.get("/vps/scrape/rule34video/member", async (req, res) => {
  const memberId = String(req.query.id || "").replace(/[^0-9]/g, "");
  const page = Math.max(1, parseInt(req.query.page, 10) || 1);
  if (!memberId) return res.status(400).json({ ok: false, error: "missing_member_id" });
  const cacheKey = `r34v:mem:v1:${memberId}:p${page}`;
  try {
    const cached = await redis.get(cacheKey).catch(() => null);
    if (cached) {
      res.setHeader("Content-Type", "application/json");
      return res.send(cached);
    }
    const targetUrl = page <= 1
      ? `https://rule34video.com/members/${memberId}/`
      : `https://rule34video.com/members/${memberId}/?mode=async&function=get_block&block_id=list_videos_uploaded_videos&sort_by=post_date&from=${page}`;
    const r = await warpFetch(targetUrl, {
      headers: { "User-Agent": X_UA, Referer: "https://rule34video.com/" },
      timeoutMs: 12_000,
    });
    if (!r.ok) return res.status(502).json({ ok: false, error: `upstream_${r.status}` });
    const html = await r.text();
    const items = [];
    const seen = new Set();
    const cardRe = /<a[^>]+href="((?:https?:\/\/rule34video\.com)?\/video\/(\d+)\/[^"]+)"[^>]*>([\s\S]*?)<\/a>/gi;
    let m;
    while ((m = cardRe.exec(html)) !== null) {
      const pageUrl = new URL(m[1], "https://rule34video.com").href;
      const vidId = m[2];
      if (seen.has(vidId)) continue;
      seen.add(vidId);
      const title = (m[0].match(/(?:title|alt)="([^"]+)"/i)?.[1] || "Rule34Video")
        .replace(/&amp;/g, "&").replace(/&#039;/g, "'").replace(/&quot;/g, '"').trim();
      const inner = m[3];
      const imgM = inner.match(/data-original="([^"]+)"/i) || inner.match(/src="(https?:\/\/[^"]+)"/i);
      const durM = inner.match(/class="time"[^>]*>\s*([0-9:]+)\s*</i);
      items.push({
        id: `r34v_${vidId}`,
        title,
        pageUrl,
        thumbUrl: imgM ? imgM[1] : "",
        duration: durM ? durM[1] : "",
      });
    }
    const payload = JSON.stringify({ ok: true, items, page, nextPage: items.length >= 12 ? page + 1 : null });
    if (items.length > 0) await redis.set(cacheKey, payload, "EX", 180).catch(() => {});
    res.setHeader("Content-Type", "application/json");
    res.send(payload);
  } catch (err) {
    res.status(502).json({ ok: false, error: String(err?.message || err).slice(0, 160) });
  }
});

// Erome VPS Feed & User Profile Proxy (fixes Android/iOS Erome timeouts & 403s)
async function parseEromeHtmlToPosts(html, fallbackUser = "") {
  const out = [];
  const seen = new Set();
  const blocks = String(html || "").split(/id="album-\d+"/i).slice(1);
  for (const blk of blocks) {
    if (out.length >= 24) break;
    const linkM = blk.match(/href="(?:https?:\/\/(?:www\.)?erome\.com)?(\/a\/([A-Za-z0-9]+))"/i);
    if (!linkM) continue;
    const rel = linkM[1];
    const code = linkM[2];
    const id = `lv_er_${code}`;
    if (seen.has(id)) continue;
    seen.add(id);
    const thumbM = blk.match(/(?:data-src|src)="(https?:\/\/s\d*\.erome\.com\/[^"]+)"/i);
    const titleM = blk.match(/class="album-title"[^>]*>([^<]+)</i) || blk.match(/alt="([^"]+)"/i);
    const userM = blk.match(/class="album-user"[^>]*>([^<]+)</i);
    const cleanTitle = String(titleM ? titleM[1] : "").replace(/&amp;/g, "&").replace(/&#039;/g, "'").replace(/\s*#[A-Za-z0-9_]+\s*$/, "").trim();
    const author = String(userM ? userM[1] : fallbackUser).replace(/&amp;/g, "&").trim();
    out.push({
      id,
      title: cleanTitle || "Erome Album",
      author: author || null,
      subreddit: "Erome",
      posterUrl: thumbM ? thumbM[1] : "",
      sourceUrl: `https://www.erome.com${rel}`,
    });
  }
  return out;
}

app.get("/vps/erome/feed", async (req, res) => {
  const q = String(req.query.q || "").trim();
  const sort = String(req.query.sort || "hot").toLowerCase();
  const page = Math.max(1, parseInt(req.query.page, 10) || 1);
  const cacheKey = `erome:f:v1:${sort}:${page}:${q.toLowerCase().slice(0, 40)}`;
  try {
    const cached = await redis.get(cacheKey).catch(() => null);
    if (cached) { res.setHeader("Content-Type", "application/json"); return res.send(cached); }
    const url = q
      ? `https://www.erome.com/search?q=${encodeURIComponent(q)}&page=${page}`
      : `https://www.erome.com/${sort === "new" ? "explore/new" : "explore"}?page=${page}`;
    let html = "";
    try {
      const r = await fetch(url, { headers: { "User-Agent": X_UA, Referer: "https://www.erome.com/" }, signal: AbortSignal.timeout(10000) });
      if (r.ok) html = await r.text();
    } catch {}
    if (!html) {
      const rw = await warpFetch(url, { headers: { "User-Agent": X_UA, Referer: "https://www.erome.com/" }, timeoutMs: 10000 });
      if (rw && rw.ok) html = await rw.text();
    }
    const posts = await parseEromeHtmlToPosts(html);
    const payload = JSON.stringify({ ok: true, posts, nextPage: posts.length >= 8 ? String(page + 1) : null });
    if (posts.length > 0) await redis.set(cacheKey, payload, "EX", 120).catch(() => {});
    res.setHeader("Content-Type", "application/json");
    res.send(payload);
  } catch (err) {
    res.status(502).json({ ok: false, error: String(err?.message || err).slice(0, 140) });
  }
});

app.get("/vps/erome/user", async (req, res) => {
  const username = String(req.query.username || "").replace(/^@/, "").trim();
  const page = Math.max(1, parseInt(req.query.page, 10) || 1);
  if (!username) return res.status(400).json({ ok: false, error: "missing_username" });
  const cacheKey = `erome:u:v1:${username.toLowerCase()}:p${page}`;
  try {
    const cached = await redis.get(cacheKey).catch(() => null);
    if (cached) { res.setHeader("Content-Type", "application/json"); return res.send(cached); }
    let posts = [];
    for (const u of [
      `https://www.erome.com/${encodeURIComponent(username)}?page=${page}`,
      `https://www.erome.com/search?q=${encodeURIComponent(username)}&page=${page}`,
    ]) {
      try {
        const r = await fetch(u, { headers: { "User-Agent": X_UA, Referer: "https://www.erome.com/" }, signal: AbortSignal.timeout(9000) });
        if (r.ok) {
          const parsed = await parseEromeHtmlToPosts(await r.text(), username);
          if (parsed.length > 0) {
            const exact = parsed.filter((p) => (p.author || "").toLowerCase() === username.toLowerCase());
            posts = exact.length > 0 ? exact : parsed;
            break;
          }
        }
      } catch {}
    }
    const payload = JSON.stringify({ ok: true, posts, nextPage: posts.length >= 6 ? String(page + 1) : null });
    if (posts.length > 0) await redis.set(cacheKey, payload, "EX", 180).catch(() => {});
    res.setHeader("Content-Type", "application/json");
    res.send(payload);
  } catch (err) {
    res.status(502).json({ ok: false, error: String(err?.message || err).slice(0, 140) });
  }
});

// Multi-Source Art / Doujinshi Reader Endpoints (Built-in + Dynamic /source sites)
app.get("/vps/art/sources", (req, res) => {
  const includeAll = req.query.all === "1" || req.query.all === "true";
  res.json({ ok: true, sources: getArtSourcesCatalog(includeAll) });
});
app.post("/vps/art/custom/add", async (req, res) => {
  const url = String(req.body?.url || req.query?.url || "").trim();
  if (!url) return res.status(400).json({ ok: false, error: "missing_url" });
  const out = await probeAndAddCustomSource(url, redis, warpFetch);
  res.status(out.ok ? 200 : 422).json(out);
});
app.post("/vps/art/custom/toggle", async (req, res) => {
  const id = String(req.body?.id || req.query?.id || "").trim();
  const enabled = req.body?.enabled !== false && req.body?.enabled !== "0";
  const out = await toggleArtSource(id, enabled);
  res.status(out.ok ? 200 : 404).json(out);
});
app.delete("/vps/art/custom/:id", async (req, res) => {
  const out = await removeCustomArtSource(req.params.id);
  res.status(out.ok ? 200 : 404).json(out);
});
app.get("/vps/art/browse", async (req, res) => {
  const out = await handleArtBrowse(req.query, redis, warpFetch);
  res.json(out);
});
app.get("/vps/art/search", async (req, res) => {
  const out = await handleArtSearch(req.query, redis, warpFetch);
  res.json(out);
});
app.get("/vps/art/detail", async (req, res) => {
  const out = await handleArtDetail(req.query, redis, warpFetch);
  res.status(out.ok ? 200 : 404).json(out);
});
app.get("/vps/art/img", async (req, res) => {
  const raw = String(req.query.url || "").trim();
  if (!raw || !/^https?:\/\//i.test(raw) || !isSafePublicUrl(raw)) {
    return res.status(400).end();
  }
  try {
    const r = await fetch(raw, {
      headers: { "User-Agent": "FeedFap/3.2 (https://tinytiny-license.aokifrlol.workers.dev)", Accept: "image/*,*/*;q=0.8" },
      signal: AbortSignal.timeout(12000),
      redirect: "follow",
    });
    if (!r.ok) return res.status(r.status).end();
    const ct = r.headers.get("content-type") || "image/jpeg";
    const buf = Buffer.from(await r.arrayBuffer());
    res.setHeader("Content-Type", ct);
    res.setHeader("Cache-Control", "public, max-age=86400");
    res.send(buf);
  } catch {
    res.status(502).end();
  }
});

// Phase 3: Redis-Cached Public Reddit JSON Proxy (supports both r/sub AND u/user!)
app.get("/vps/cache/reddit", async (req, res) => {
  const user = String(req.query.user || "").replace(/[^a-zA-Z0-9_-]/g, "");
  const sub = String(req.query.sub || "all").replace(/[^a-zA-Z0-9_+]/g, "");
  const sort = ["hot", "new", "top", "rising"].includes(String(req.query.sort || "").toLowerCase())
    ? String(req.query.sort).toLowerCase()
    : "hot";
  const after = String(req.query.after || "").replace(/[^a-zA-Z0-9_-]/g, "");
  const limit = Math.min(Math.max(Number(req.query.limit) || 25, 1), 50);
  const t = String(req.query.t || "week").replace(/[^a-z]/g, "");
  const cacheKey = user ? `rd:u:${user}:${sort}:${limit}:${after}` : `rd:${sub}:${sort}:${t}:${limit}:${after}`;

  try {
    const cached = await redis.get(cacheKey).catch(() => null);
    if (cached) {
      res.setHeader("Content-Type", "application/json");
      res.setHeader("X-Cache", "HIT");
      return res.send(cached);
    }
    const qs = new URLSearchParams({ limit: String(limit), raw_json: "1", include_over_18: "on" });
    if (after) qs.set("after", after);
    if (sort === "top") qs.set("t", t || "week");
    const target = user
      ? `https://www.reddit.com/user/${encodeURIComponent(user)}/submitted.json?sort=${sort}&${qs.toString()}`
      : `https://www.reddit.com/r/${encodeURIComponent(sub)}/${sort}.json?${qs.toString()}`;
    const r = await warpFetch(target, {
      headers: {
        "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
        "Accept": "application/json",
      },
      timeoutMs: 12_000,
    });
    if (!r.ok) return res.status(r.status).json({ ok: false, error: `reddit_${r.status}` });
    const text = await r.text();
    await redis.set(cacheKey, text, "EX", 120).catch(() => {});
    res.setHeader("Content-Type", "application/json");
    res.setHeader("X-Cache", "MISS");
    res.send(text);
  } catch (err) {
    res.status(502).json({ ok: false, error: String(err?.message || err).slice(0, 160) });
  }
});

// Phase 3: Redis-Cached Long Video JSON Proxy (Eporner API cached 3 min)
app.get("/vps/cache/eporner", async (req, res) => {
  const q = String(req.query.q || "all").trim();
  const order = String(req.query.order || "top-weekly").replace(/[^a-z-]/g, "");
  const page = Math.max(1, Number(req.query.page) || 1);
  const perPage = Math.min(Math.max(Number(req.query.per_page) || 24, 1), 40);
  const gay = req.query.gay === "1" ? "1" : "0";
  const cacheKey = `ep:${order}:${page}:${perPage}:${gay}:${q.toLowerCase()}`;

  try {
    const cached = await redis.get(cacheKey).catch(() => null);
    if (cached) {
      res.setHeader("Content-Type", "application/json");
      res.setHeader("X-Cache", "HIT");
      return res.send(cached);
    }
    const qs = new URLSearchParams({
      query: q || "all",
      per_page: String(perPage),
      page: String(page),
      thumbsize: "big",
      order: order || "top-weekly",
      gay,
      lq: "0",
      format: "json",
    });
    const r = await warpFetch(`https://www.eporner.com/api/v2/video/search/?${qs.toString()}`, {
      headers: { "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36" },
      timeoutMs: 12000,
    });
    if (!r.ok) return res.status(r.status).json({ ok: false, error: `eporner_${r.status}` });
    const text = await r.text();
    await redis.set(cacheKey, text, "EX", 180).catch(() => {});
    res.setHeader("Content-Type", "application/json");
    res.setHeader("X-Cache", "MISS");
    res.send(text);
  } catch (err) {
    res.status(502).json({ ok: false, error: String(err?.message || err).slice(0, 160) });
  }
});

// 6. HLS-to-MP4 Lossless Remuxer (deduped + atomic rename)
const hlsInFlight = new Map();
app.get("/vps/remux/hls", async (req, res) => {
  const rawUrl = String(req.query.url || "").trim();
  const ref = String(req.query.referer || inferReferer(rawUrl)).trim();
  if (!isSafePublicUrl(rawUrl)) return res.status(400).json({ ok: false, error: "invalid_url" });
  const hash = crypto.createHash("sha256").update(rawUrl).digest("hex").slice(0, 20);
  const outMp4 = path.join(RAM_DIR, `hls_${hash}.mp4`);
  try {
    if (!fs.existsSync(outMp4)) {
      let job = hlsInFlight.get(hash);
      if (!job) {
        job = (async () => {
          const tmpMp4 = path.join(RAM_DIR, `hls_${hash}_${Date.now()}.tmp.mp4`);
          try {
            const ffArgs = ["-y", "-threads", "2"];
            if (ref) ffArgs.push("-headers", `Referer: ${ref}\r\n`);
            ffArgs.push("-i", rawUrl, "-c", "copy", "-bsf:a", "aac_adtstoasc", "-movflags", "+faststart", tmpMp4);
            await execFileAsync("ffmpeg", ffArgs, { timeout: 180_000 });
            await fsp.rename(tmpMp4, outMp4);
            pruneRamCache();
          } catch (err) {
            await fsp.unlink(tmpMp4).catch(() => {});
            throw err;
          } finally {
            hlsInFlight.delete(hash);
          }
        })();
        hlsInFlight.set(hash, job);
      }
      await job;
    }
    await streamFileWithRange(req, res, outMp4, `${hash}.mp4`, true);
  } catch (err) {
    res.status(502).json({ ok: false, error: String(err?.message || err).slice(0, 200) });
  }
});

// 7. Live Source Uptime Monitor (Redis-cached 2 min)
app.get("/vps/health/sources", async (_req, res) => {
  const cacheKey = "health:sources:v1";
  try {
    const cached = await redis.get(cacheKey).catch(() => null);
    if (cached) return res.type("application/json").send(cached);
    const targets = [
      { name: "Reddit", url: "https://www.reddit.com/r/all.json?limit=1" },
      { name: "Rule34.xxx", url: "https://api.rule34.xxx/autocomplete.php?q=solo" },
      { name: "Rule34Video", url: "https://rule34video.com/latest-updates/1/" },
      { name: "Eporner", url: "https://www.eporner.com/api/v2/video/search/?query=solo&per_page=1&format=json" },
      { name: "Pornhub", url: "https://www.pornhub.com/" },
      { name: "RedGifs", url: "https://api.redgifs.com/v2/auth/temporary" },
    ];
    const results = await Promise.all(
      targets.map(async (t) => {
        const t0 = Date.now();
        try {
          const ctrl = new AbortController();
          const timer = setTimeout(() => ctrl.abort(), 6000);
          const r = await fetch(t.url, {
            method: "GET",
            headers: { "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36" },
            signal: ctrl.signal,
          });
          clearTimeout(timer);
          return { name: t.name, ok: r.status >= 200 && r.status < 405, status: r.status, ms: Date.now() - t0 };
        } catch {
          return { name: t.name, ok: false, status: 0, ms: Date.now() - t0 };
        }
      })
    );
    const payload = JSON.stringify({ ok: true, checkedAt: Math.floor(Date.now() / 1000), sources: results });
    await redis.set(cacheKey, payload, "EX", 120).catch(() => {});
    res.type("application/json").send(payload);
  } catch (err) {
    res.status(500).json({ ok: false, error: String(err?.message || err) });
  }
});

// 8. RAM-Only Zero-Log X @User Media GraphQL Accelerator
const X_BEARER = "Bearer AAAAAAAAAAAAAAAAAAAAANRILgAAAAAAnNwIzUejRCOuH5E6I8xnZz4puTs%3D1Zv7ttfk8LF81IUq16cHjhLTvJu4FA33AGWWjCpTnA";
const X_UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";
const X_USER_FEATURES = {
  hidden_profile_subscriptions_enabled: true,
  rweb_tipjar_consumption_enabled: true,
  responsive_web_graphql_exclude_directive_enabled: true,
  verified_phone_label_enabled: false,
  subscriptions_verification_info_is_identity_verified_enabled: true,
  subscriptions_verification_info_verified_since_enabled: true,
  highlights_tweets_tab_tweet_count: 20,
  responsive_web_twitter_article_notes_tab_enabled: true,
  subscriptions_feature_can_gift_premium: true,
  creator_subscriptions_tweet_preview_api_enabled: true,
  responsive_web_graphql_skip_user_profile_image_extensions_enabled: false,
  responsive_web_graphql_timeline_navigation_enabled: true,
};
const X_MEDIA_FEATURES = {
  rweb_video_screen_enabled: false,
  profile_label_improvements_pcf_label_in_post_enabled: true,
  rweb_tipjar_consumption_enabled: true,
  verified_phone_label_enabled: false,
  creator_subscriptions_tweet_preview_api_enabled: true,
  responsive_web_graphql_timeline_navigation_enabled: true,
  responsive_web_graphql_skip_user_profile_image_extensions_enabled: false,
  premium_content_api_read_enabled: false,
  communities_web_enable_tweet_community_results_fetch: true,
  c9s_tweet_anatomy_moderator_badge_enabled: true,
  responsive_web_grok_analyze_button_fetch_trends_enabled: false,
  responsive_web_grok_analyze_post_followups_enabled: true,
  responsive_web_jetfuel_frame: false,
  responsive_web_grok_share_attachment_enabled: true,
  articles_preview_enabled: true,
  responsive_web_edit_tweet_api_enabled: true,
  graphql_is_translatable_rweb_tweet_is_translatable_enabled: true,
  view_counts_everywhere_api_enabled: true,
  longform_notetweets_consumption_enabled: true,
  responsive_web_twitter_article_tweet_consumption_enabled: true,
  tweet_awards_web_tipping_enabled: false,
  responsive_web_grok_show_grok_translated_post: false,
  responsive_web_grok_analysis_button_from_backend: false,
  creator_subscriptions_quote_tweet_preview_enabled: false,
  freedom_of_speech_not_reach_fetch_enabled: true,
  standardized_nudges_misinfo: true,
  tweet_with_visibility_results_prefer_gql_limited_actions_policy_enabled: true,
  longform_notetweets_rich_text_read_enabled: true,
  longform_notetweets_inline_media_enabled: true,
  responsive_web_grok_image_annotation_enabled: true,
  responsive_web_enhance_cards_enabled: false,
  responsive_web_graphql_exclude_directive_enabled: true,
};

let xGqlOpsCache = {
  ts: 0,
  UserByScreenName: "xc8f1g7BYqr6VTzTbvNlGw",
  UserMedia: "vW2C3k8L7sR1w7s1vP8v4A",
  HomeTimeline: "uQs_2x8n0L2kP1y6mR9vZw",
  HomeLatestTimeline: "k9V3mQ1pL8nX4r2bW6cYdA",
  SearchTimeline: "M1jEez78PEfVfbQLvlWMvQ",
  Bookmarks: "x-6f8J2mK9pL1nQ4vW7rSA",
  Likes: "e9R2kM5pN8vL1qW4xY7cTA",
};

async function resolveXGqlOps(cookieHeader, force = false) {
  if (!force && Date.now() - xGqlOpsCache.ts < 6 * 3600 * 1000 && xGqlOpsCache.ts > 0) {
    return xGqlOpsCache;
  }
  try {
    const r = await warpFetch("https://x.com/home", {
      headers: { "User-Agent": X_UA, Cookie: cookieHeader },
    });
    const html = await r.text();
    const scripts = [...html.matchAll(/https:\/\/abs\.twimg\.com\/responsive-web\/client-web[^"']*main\.[^"']+\.js/g)].map((m) => m[0]);
    if (scripts[0]) {
      const js = await (await fetch(scripts[0], { headers: { "User-Agent": X_UA } })).text();
      for (const op of ["UserByScreenName", "UserMedia", "HomeTimeline", "HomeLatestTimeline", "SearchTimeline", "Bookmarks", "Likes"]) {
        const m = js.match(new RegExp(`queryId:"([^"]+)",operationName:"${op}"`));
        if (m?.[1]) xGqlOpsCache[op] = m[1];
      }
      xGqlOpsCache.ts = Date.now();
    }
  } catch {}
  return xGqlOpsCache;
}

app.post("/vps/x/user-media", async (req, res) => {
  const username = String(req.body?.username || "").replace(/^@/, "").trim();
  const cursor = String(req.body?.cursor || "").replace(/^cursor:/, "").trim();
  const authToken = String(req.body?.authToken || "").trim();
  const ct0 = String(req.body?.ct0 || "").trim();
  const count = Math.min(Math.max(Number(req.body?.count) || 40, 10), 60);

  if (!username || !authToken || !ct0) {
    return res.status(400).json({ ok: false, error: "missing_params" });
  }

  const cookieHeader = `auth_token=${authToken}; ct0=${ct0}`;
  const xHeaders = {
    "User-Agent": X_UA,
    Authorization: X_BEARER,
    "x-csrf-token": ct0,
    "x-twitter-auth-type": "OAuth2Session",
    "x-twitter-active-user": "yes",
    "x-twitter-client-language": "en",
    Cookie: cookieHeader,
    Referer: `https://x.com/${encodeURIComponent(username)}/media`,
  };

  const userMediaCacheKey = `xum:v1:${username.toLowerCase()}:${cursor || "p0"}:${count}`;
  try {
    const cached = await redis.get(userMediaCacheKey).catch(() => null);
    if (cached) {
      res.setHeader("Content-Type", "application/json");
      res.setHeader("X-Cache", "HIT");
      return res.send(cached);
    }
  } catch {}

  try {
    let ops = await resolveXGqlOps(cookieHeader, false);
    const uidCacheKey = `xuid:${username.toLowerCase()}`;
    let userId = await redis.get(uidCacheKey).catch(() => null);

    if (!userId) {
      const fetchUid = async (opId) => {
        const qs = new URLSearchParams({
          variables: JSON.stringify({ screen_name: username, withSafetyModeUserFields: true }),
          features: JSON.stringify(X_USER_FEATURES),
          fieldToggles: JSON.stringify({ withAuxiliaryUserLabels: false }),
        });
        return warpFetch(`https://x.com/i/api/graphql/${opId}/UserByScreenName?${qs.toString()}`, { headers: xHeaders });
      };
      let ur = await fetchUid(ops.UserByScreenName);
      if (ur.status === 404 || ur.status === 400) {
        ops = await resolveXGqlOps(cookieHeader, true);
        ur = await fetchUid(ops.UserByScreenName);
      }
      if (ur.status === 429) return res.status(429).json({ ok: false, error: "rate_limited" });
      if (!ur.ok) return res.status(ur.status).json({ ok: false, error: `x_user_lookup_${ur.status}` });
      const uJson = await ur.json();
      userId = uJson?.data?.user?.result?.rest_id || null;
      if (!userId) return res.status(404).json({ ok: false, error: "user_not_found" });
      await redis.set(uidCacheKey, String(userId), "EX", 1800).catch(() => {});
    }

    const fetchMedia = async (opId) => {
      const vars = {
        userId: String(userId),
        count,
        includePromotedContent: false,
        withClientEventToken: false,
        withBirdwatchNotes: false,
        withVoice: true,
        withV2Timeline: true,
      };
      if (cursor) vars.cursor = cursor;
      const qs = new URLSearchParams({
        variables: JSON.stringify(vars),
        features: JSON.stringify(X_MEDIA_FEATURES),
        fieldToggles: JSON.stringify({ withArticlePlainText: false }),
      });
      return warpFetch(`https://x.com/i/api/graphql/${opId}/UserMedia?${qs.toString()}`, { headers: xHeaders });
    };

    let mr = await fetchMedia(ops.UserMedia);
    if (mr.status === 404 || mr.status === 400) {
      ops = await resolveXGqlOps(cookieHeader, true);
      mr = await fetchMedia(ops.UserMedia);
    }
    if (mr.status === 429) return res.status(429).json({ ok: false, error: "rate_limited" });
    if (!mr.ok) return res.status(mr.status).json({ ok: false, error: `x_media_${mr.status}` });

    const rawText = await mr.text();
    if (rawText.length > 200) {
      await redis.set(userMediaCacheKey, rawText, "EX", 90).catch(() => {});
    }
    res.setHeader("Content-Type", "application/json");
    res.send(rawText);
  } catch (err) {
    res.status(502).json({ ok: false, error: String(err?.message || err).slice(0, 160) });
  }
});

// Phase 4A: RAM-Only Zero-Log Full X GraphQL Offload (Home, Following, Search, Bookmarks, Likes)
app.post("/vps/x/feed", async (req, res) => {
  const op = String(req.body?.op || "").toLowerCase().trim();
  const query = String(req.body?.query || "").trim();
  const product = String(req.body?.product || "Top").trim();
  const cursor = String(req.body?.cursor || "").replace(/^cursor:/, "").trim();
  const authToken = String(req.body?.authToken || "").trim();
  const ct0 = String(req.body?.ct0 || "").trim();
  const userId = String(req.body?.userId || "").trim();
  const count = Math.min(Math.max(Number(req.body?.count) || 40, 10), 60);

  if (!op || !authToken || !ct0) {
    return res.status(400).json({ ok: false, error: "missing_params" });
  }

  const opMap = {
    home: "HomeTimeline",
    following: "HomeLatestTimeline",
    search: "SearchTimeline",
    bookmarks: "Bookmarks",
    likes: "Likes",
  };
  const gqlOp = opMap[op];
  if (!gqlOp) return res.status(400).json({ ok: false, error: "invalid_op" });

  const cookieHeader = `auth_token=${authToken}; ct0=${ct0}`;
  const xHeaders = {
    "User-Agent": X_UA,
    Authorization: X_BEARER,
    "x-csrf-token": ct0,
    "x-twitter-auth-type": "OAuth2Session",
    "x-twitter-active-user": "yes",
    "x-twitter-client-language": "en",
    Cookie: cookieHeader,
    Referer: op === "search" ? "https://x.com/search" : "https://x.com/home",
  };

  try {
    let ops = await resolveXGqlOps(cookieHeader, false);
    const buildVars = () => {
      if (op === "search") {
        const v = { rawQuery: query || "nsfw filter:videos", count, querySource: "typed_query", product: product === "Latest" ? "Latest" : "Top" };
        if (cursor) v.cursor = cursor;
        return v;
      }
      if (op === "bookmarks") {
        const v = { count, includePromotedContent: false };
        if (cursor) v.cursor = cursor;
        return v;
      }
      if (op === "likes") {
        const v = { userId, count, includePromotedContent: false, withClientEventToken: false, withBirdwatchNotes: false, withVoice: true, withV2Timeline: true };
        if (cursor) v.cursor = cursor;
        return v;
      }
      const v = { count, includePromotedContent: false, latestControlAvailable: true, requestContext: "launch", withCommunity: true };
      if (cursor) v.cursor = cursor;
      return v;
    };

    const searchCacheKey = op === "search" ? `xsrch:v1:${query.toLowerCase().slice(0, 64)}:${product}:${cursor || "p0"}` : null;
    if (searchCacheKey) {
      const cached = await redis.get(searchCacheKey).catch(() => null);
      if (cached) {
        res.setHeader("Content-Type", "application/json");
        res.setHeader("X-Cache", "HIT");
        return res.send(cached);
      }
    }

    const runQuery = async (opId) => {
      const qs = new URLSearchParams({
        variables: JSON.stringify(buildVars()),
        features: JSON.stringify(X_MEDIA_FEATURES),
      });
      return warpFetch(`https://x.com/i/api/graphql/${opId}/${gqlOp}?${qs.toString()}`, { headers: xHeaders });
    };

    let r = await runQuery(ops[gqlOp]);
    if (r.status === 404 || r.status === 400) {
      ops = await resolveXGqlOps(cookieHeader, true);
      r = await runQuery(ops[gqlOp]);
    }
    if (r.status === 429) return res.status(429).json({ ok: false, error: "rate_limited" });
    if (!r.ok) return res.status(r.status).json({ ok: false, error: `x_${op}_${r.status}` });

    const text = await r.text();
    if (searchCacheKey && text.length > 200) {
      await redis.set(searchCacheKey, text, "EX", 60).catch(() => {});
    }
    res.setHeader("Content-Type", "application/json");
    res.send(text);
  } catch (err) {
    res.status(502).json({ ok: false, error: String(err?.message || err).slice(0, 160) });
  }
});

// Phase 4C: Lossless Reddit DASH/CMAF Video+Audio Muxer (RAM-only, +faststart, deduped + atomic)
const rdmuxInFlight = new Map();
app.get("/vps/reddit/mux", async (req, res) => {
  const videoUrl = String(req.query.video || "").trim();
  const explicitAudio = String(req.query.audio || "").trim();
  if (!isSafePublicUrl(videoUrl)) return res.status(400).json({ ok: false, error: "invalid_url" });
  try {
    const parsed = new URL(videoUrl);
    if (!parsed.hostname.endsWith("redd.it") && !parsed.hostname.endsWith("redditmedia.com")) {
      return res.status(400).json({ ok: false, error: "non_reddit_url" });
    }
    const hash = crypto.createHash("sha256").update(videoUrl).digest("hex").slice(0, 20);
    const outMp4 = path.join(RAM_DIR, `rdmux_${hash}.mp4`);
    if (!fs.existsSync(outMp4)) {
      let job = rdmuxInFlight.get(hash);
      if (!job) {
        job = (async () => {
          const tmpMp4 = path.join(RAM_DIR, `rdmux_${hash}_${Date.now()}.tmp.mp4`);
          try {
            const baseDir = videoUrl.slice(0, videoUrl.lastIndexOf("/") + 1);
            const audioCandidates = explicitAudio
              ? [explicitAudio]
              : [
                  `${baseDir}DASH_AUDIO_128.mp4`,
                  `${baseDir}CMAF_AUDIO_128.mp4`,
                  `${baseDir}DASH_AUDIO_64.mp4`,
                  `${baseDir}CMAF_AUDIO_64.mp4`,
                  `${baseDir}DASH_audio.mp4`,
                ];
            let validAudio = null;
            for (const cand of audioCandidates) {
              try {
                const head = await fetch(cand, { method: "HEAD", headers: { "User-Agent": X_UA }, signal: AbortSignal.timeout(4000) });
                if (head.ok) {
                  validAudio = cand;
                  break;
                }
              } catch {}
            }
            const ffArgs = validAudio
              ? ["-y", "-threads", "2", "-i", videoUrl, "-i", validAudio, "-c", "copy", "-map", "0:v:0", "-map", "1:a:0", "-shortest", "-movflags", "+faststart", tmpMp4]
              : ["-y", "-threads", "2", "-i", videoUrl, "-c", "copy", "-movflags", "+faststart", tmpMp4];
            await execFileAsync("ffmpeg", ffArgs, { timeout: 60_000 });
            await fsp.rename(tmpMp4, outMp4);
            pruneRamCache();
          } catch (err) {
            await fsp.unlink(tmpMp4).catch(() => {});
            throw err;
          } finally {
            rdmuxInFlight.delete(hash);
          }
        })();
        rdmuxInFlight.set(hash, job);
      }
      await job;
    }
    await streamFileWithRange(req, res, outMp4, `${hash}.mp4`, false);
  } catch (err) {
    res.status(502).json({ ok: false, error: String(err?.message || err).slice(0, 160) });
  }
});

// Phase 6: Server-Side Visual AI (CLIP ViT-B/32 q8 ONNX) + Cross-Source Perceptual Hash Deduplication
app.get("/vps/ai/status", (_req, res) => {
  warmUpAI();
  res.json({ ok: true, ...getAIStatus() });
});

app.post("/vps/ai/rank", async (req, res) => {
  try {
    const items = Array.isArray(req.body?.items) ? req.body.items : [];
    const prefs = req.body?.prefs || {};
    const out = await rankBatchWithAI(items, prefs, redis, isSafePublicUrl);
    res.json(out);
  } catch (err) {
    res.status(500).json({ ok: false, error: String(err?.message || err).slice(0, 160) });
  }
});

// Phase 5: Universal Media Resolver, Faststart/Adaptive Stream, Storyboard Sprites, Cover Extractor, Unified Search
app.post("/vps/media/resolve", async (req, res) => {
  const rawUrl = String(req.body?.url || req.query?.url || "").trim();
  const force = Boolean(req.body?.force || req.query?.force === "1");
  const out = await resolveMediaUrl(rawUrl, redis, isSafePublicUrl, execFileAsync, force);
  res.status(out.ok ? 200 : (out.status || 502)).json(out);
});

// Predictive Next-Clip Pre-Warmer: warms faststart MP4s / webm2mp4 / ugoira into /mnt/tt-ram before user swipes
app.post("/vps/media/warm", async (req, res) => {
  const urls = Array.isArray(req.body?.urls) ? req.body.urls.slice(0, 3) : [];
  const ugoiraIds = Array.isArray(req.body?.ugoiraIds) ? req.body.ugoiraIds.slice(0, 2) : [];
  const phpSess = String(req.body?.phpSessId || req.get("X-Pixiv-Session") || "").trim();
  let queued = 0;

  for (const raw of urls) {
    const u = String(raw || "").trim();
    if (!isSafePublicUrl(u)) continue;
    queued++;
    const lower = u.toLowerCase().split("?")[0];
    if (lower.endsWith(".webm")) {
      const hash = crypto.createHash("sha256").update(u).digest("hex").slice(0, 20);
      const cachedMp4 = path.join(RAM_DIR, `webm_${hash}.mp4`);
      if (!fs.existsSync(cachedMp4) && !transcodeInFlight.has(hash)) {
        // Trigger background transcode via internal helper
        (async () => {
          const inFile = path.join(RAM_DIR, `in_${hash}.webm`);
          const tmpOut = path.join(RAM_DIR, `tmp_${hash}.mp4`);
          const job = (async () => {
            try {
              const headers = { "User-Agent": X_UA };
              const ref = inferReferer(u);
              if (ref) headers["Referer"] = ref;
              const r = await fetch(u, { headers, redirect: "follow", signal: AbortSignal.timeout(20_000) });
              if (!r.ok) return;
              const buf = Buffer.from(await r.arrayBuffer());
              if (buf.byteLength > 120 * 1024 * 1024) return;
              await fsp.writeFile(inFile, buf);
              await execFileAsync(
                "ffmpeg",
                ["-y", "-threads", "2", "-i", inFile, "-c:v", "libx264", "-preset", "veryfast", "-crf", "23", "-pix_fmt", "yuv420p", "-vf", "scale=trunc(iw/2)*2:trunc(ih/2)*2", "-c:a", "aac", "-b:a", "128k", "-movflags", "+faststart", tmpOut],
                { timeout: 120_000 }
              );
              await fsp.rename(tmpOut, cachedMp4);
              pruneRamCache();
            } catch {} finally {
              await fsp.unlink(inFile).catch(() => {});
              await fsp.unlink(tmpOut).catch(() => {});
              transcodeInFlight.delete(hash);
            }
          })();
          transcodeInFlight.set(hash, job);
        })();
      }
    } else if (lower.endsWith(".mp4") || u.includes("/get_file/")) {
      faststartMedia(u, "orig", RAM_DIR, execFileAsync, pruneRamCache, inferReferer).catch(() => {});
    }
  }

  for (const id of ugoiraIds) {
    const clean = String(id || "").replace(/[^0-9]/g, "");
    if (!clean) continue;
    queued++;
    transcodeUgoiraToMp4(clean, phpSess, RAM_DIR, execFileAsync, pruneRamCache, pixivSafeFetch).catch(() => {});
  }

  res.json({ ok: true, queued });
});

// RedGIFs v2 Resolver (Redis-cached temporary token via WARP)
app.get("/vps/media/redgifs", async (req, res) => {
  const rawId = String(req.query.id || "").trim().toLowerCase().replace(/[^a-z0-9]/g, "");
  if (!rawId) return res.status(400).json({ ok: false, error: "missing_id" });
  const cacheKey = `redgifs:gif:v1:${rawId}`;
  try {
    const cached = await redis.get(cacheKey).catch(() => null);
    if (cached) {
      res.setHeader("Content-Type", "application/json");
      res.setHeader("X-Cache", "HIT");
      return res.send(cached);
    }
    let token = await redis.get("redgifs:token:v1").catch(() => null);
    if (!token) {
      const tr = await warpFetch("https://api.redgifs.com/v2/auth/temporary", {
        headers: { "User-Agent": X_UA, Accept: "application/json" },
        timeoutMs: 8000,
      });
      if (tr.ok) {
        const tj = await tr.json().catch(() => null);
        token = tj?.token || null;
        if (token) await redis.set("redgifs:token:v1", token, "EX", 1800).catch(() => {});
      }
    }
    if (!token) return res.status(502).json({ ok: false, error: "redgifs_auth_failed" });
    const gr = await warpFetch(`https://api.redgifs.com/v2/gifs/${encodeURIComponent(rawId)}`, {
      headers: {
        "User-Agent": X_UA,
        Authorization: `Bearer ${token}`,
        Referer: "https://www.redgifs.com/",
        Accept: "application/json",
      },
      timeoutMs: 8000,
    });
    if (!gr.ok) return res.status(gr.status).json({ ok: false, error: `redgifs_${gr.status}` });
    const gj = await gr.json().catch(() => null);
    const urls = gj?.gif?.urls || {};
    const hd = urls.hd || urls.sd || "";
    if (!hd) return res.status(404).json({ ok: false, error: "redgifs_no_video" });
    const payload = JSON.stringify({
      ok: true,
      id: rawId,
      hd,
      sd: urls.sd || hd,
      poster: urls.poster || urls.thumbnail || "",
      duration: Number(gj?.gif?.duration || 0),
    });
    await redis.set(cacheKey, payload, "EX", 1800).catch(() => {});
    res.setHeader("Content-Type", "application/json");
    res.setHeader("X-Cache", "MISS");
    res.send(payload);
  } catch (err) {
    res.status(502).json({ ok: false, error: String(err?.message || err).slice(0, 140) });
  }
});

app.get("/vps/media/faststart", async (req, res) => {
  const rawUrl = String(req.query.url || "").trim();
  const quality = String(req.query.quality || "orig").trim();
  if (!isSafePublicUrl(rawUrl)) return res.status(400).json({ ok: false, error: "invalid_url" });
  try {
    const { outMp4, fileName } = await faststartMedia(rawUrl, quality, RAM_DIR, execFileAsync, pruneRamCache, inferReferer);
    await streamFileWithRange(req, res, outMp4, fileName, false);
  } catch (err) {
    res.status(502).json({ ok: false, error: String(err?.message || err).slice(0, 160) });
  }
});

app.get("/vps/media/sprite", async (req, res) => {
  const rawUrl = String(req.query.url || "").trim();
  if (!isSafePublicUrl(rawUrl)) return res.status(400).json({ ok: false, error: "invalid_url" });
  try {
    const outWebp = await generateStoryboardSprite(rawUrl, RAM_DIR, execFileAsync, pruneRamCache, inferReferer);
    res.setHeader("Content-Type", "image/webp");
    res.setHeader("Cache-Control", "public, max-age=21600");
    fs.createReadStream(outWebp).pipe(res);
  } catch (err) {
    res.status(502).json({ ok: false, error: String(err?.message || err).slice(0, 160) });
  }
});

app.get("/vps/media/cover", async (req, res) => {
  const rawUrl = String(req.query.url || "").trim();
  if (!isSafePublicUrl(rawUrl)) return res.status(400).json({ ok: false, error: "invalid_url" });
  try {
    const outWebp = await extractCoverThumb(rawUrl, RAM_DIR, execFileAsync, pruneRamCache, inferReferer);
    res.setHeader("Content-Type", "image/webp");
    res.setHeader("Cache-Control", "public, max-age=21600");
    fs.createReadStream(outWebp).pipe(res);
  } catch (err) {
    res.status(502).json({ ok: false, error: String(err?.message || err).slice(0, 160) });
  }
});

app.get("/vps/search/all", async (req, res) => {
  const q = String(req.query.q || "").trim();
  const out = await unifiedMultiSearch(q, redis);
  res.json(out);
});

// Phase 8: Zero-Log IP-Masking Media & Image Proxy + Live Proxy Test
app.get("/vps/media/proxy", async (req, res) => {
  const rawUrl = String(req.query.url || "").trim();
  await proxyMediaStream(req, res, rawUrl, isSafePublicUrl, inferReferer);
});

app.get("/vps/media/proxy-test", async (_req, res) => {
  const w = await getWarpStatus(true);
  res.json({ ok: true, maskedIp: w.ip || "direct", viaWarp: w.connected });
});

// Phase 10: Encrypted Cloud Vault Upload / Stream / Delete (AES-256-CTR in Seedr Vault/ or VPS backup)
app.post("/vps/vault/upload", async (req, res) => {
  const id = String(req.get("X-Vault-Id") || crypto.randomBytes(8).toString("hex")).replace(/[^a-zA-Z0-9_-]/g, "");
  const seedrUser = String(req.get("X-Seedr-User") || process.env.SEEDR_USER || "").trim();
  const seedrPass = String(req.get("X-Seedr-Pass") || process.env.SEEDR_PASS || "").trim();
  await fsp.mkdir(WATCHIT_TMP_DIR, { recursive: true }).catch(() => {});
  const tmpRaw = path.join(WATCHIT_TMP_DIR, `vault_raw_${id}_${Date.now()}.mp4`);
  const tmpEnc = path.join(WATCHIT_TMP_DIR, `vault_enc_${id}_${Date.now()}.ttenc`);
  try {
    let received = 0;
    const MAX_VAULT_BYTES = 512 * 1024 * 1024;
    const limiter = new Transform({
      transform(chunk, _enc, cb) {
        received += chunk.length;
        if (received > MAX_VAULT_BYTES) return cb(new Error("vault_file_too_large"));
        cb(null, chunk);
      },
    });
    await pipeline(req, limiter, fs.createWriteStream(tmpRaw));
    const st = await fsp.stat(tmpRaw);
    if (!st.size) {
      await fsp.unlink(tmpRaw).catch(() => {});
      return res.status(400).json({ ok: false, error: "empty_upload" });
    }
    const key = crypto.randomBytes(32);
    const iv = crypto.randomBytes(16);
    const cipher = crypto.createCipheriv("aes-256-ctr", key, iv);
    await pipeline(fs.createReadStream(tmpRaw), cipher, fs.createWriteStream(tmpEnc));
    await fsp.unlink(tmpRaw).catch(() => {});

    let storage = "vps";
    let seedrPath = null;
    if (seedrUser && seedrPass) {
      try {
        const auth = "Basic " + Buffer.from(`${seedrUser}:${seedrPass}`).toString("base64");
        await fetch("https://dav.seedr.cc/Vault/", { method: "MKCOL", headers: { Authorization: auth } }).catch(() => {});
        const remote = `https://dav.seedr.cc/Vault/${id}.ttenc`;
        const up = await fetch(remote, {
          method: "PUT",
          headers: { Authorization: auth, "Content-Type": "application/octet-stream", "Content-Length": String(st.size) },
          body: Readable.toWeb(fs.createReadStream(tmpEnc)),
          duplex: "half",
        });
        if (up.ok || up.status === 201 || up.status === 204) {
          storage = "seedr";
          seedrPath = `/Vault/${id}.ttenc`;
          await fsp.unlink(tmpEnc).catch(() => {});
        }
      } catch {}
    }
    if (storage === "vps") {
      const dest = path.join(WATCHIT_DIR, `vault_${id}.ttenc`);
      await fsp.rename(tmpEnc, dest).catch(async () => {
        await fsp.copyFile(tmpEnc, dest);
        await fsp.unlink(tmpEnc).catch(() => {});
      });
    }
    res.json({
      ok: true,
      id,
      sizeBytes: st.size,
      keyHex: key.toString("hex"),
      ivHex: iv.toString("hex"),
      storage,
      seedrPath,
    });
  } catch (err) {
    await fsp.unlink(tmpRaw).catch(() => {});
    await fsp.unlink(tmpEnc).catch(() => {});
    res.status(500).json({ ok: false, error: String(err?.message || err).slice(0, 160) });
  }
});

app.get("/vps/vault/stream", async (req, res) => {
  const id = String(req.query.id || "").replace(/[^a-zA-Z0-9_-]/g, "");
  const storage = String(req.query.storage || "vps");
  const seedrPath = String(req.query.seedrPath || `/Vault/${id}.ttenc`);
  const keyHex = String(req.get("X-Vault-Key") || req.query.keyHex || "");
  const ivHex = String(req.get("X-Vault-Iv") || req.query.ivHex || "");
  const totalSize = Number(req.query.sizeBytes || 0);
  const seedrUser = String(req.get("X-Seedr-User") || process.env.SEEDR_USER || "").trim();
  const seedrPass = String(req.get("X-Seedr-Pass") || process.env.SEEDR_PASS || "").trim();
  if (!id || !/^[a-f0-9]{64}$/i.test(keyHex) || !/^[a-f0-9]{32}$/i.test(ivHex)) {
    return res.status(400).json({ ok: false, error: "invalid_vault_params" });
  }
  const localPath = path.join(WATCHIT_DIR, "vault_" + id + ".ttenc");
  if (storage === "vps") {
    return streamFileWithRange(req, res, localPath, id + ".mp4", false, keyHex, ivHex);
  }
  if (storage !== "seedr" || !seedrUser || !seedrPass) {
    return res.status(404).json({ ok: false, error: "vault_file_not_found" });
  }
  const ctrl = new AbortController();
  res.on("close", () => ctrl.abort());
  try {
    const auth = "Basic " + Buffer.from(seedrUser + ":" + seedrPass).toString("base64");
    const headers = { Authorization: auth };
    const range = req.headers.range;
    if (range) {
      const bounds = parseByteRange(range, totalSize);
      if (!bounds) return res.status(416).setHeader("Content-Range", "bytes */" + totalSize).end();
      headers.Range = "bytes=" + bounds.start + "-" + bounds.end;
    }
    const remote = "https://dav.seedr.cc" + seedrPath;
    const up = await fetch(remote, { method: req.method, headers, signal: ctrl.signal });
    if (!up.ok) { await up.body?.cancel(); return res.status(502).end(); }
    const contentRange = up.headers.get("content-range");
    const match = contentRange?.match(/^bytes (\d+)-\d+\/(\d+|\*)$/i);
    if (up.status === 206 && !match) {
      await up.body?.cancel();
      return res.status(502).end();
    }
    const offset = up.status === 206 ? Number(match[1]) : 0;
    res.status(up.status);
    res.setHeader("Content-Type", "video/mp4");
    res.setHeader("Cache-Control", "private, no-store");
    res.setHeader("Accept-Ranges", "bytes");
    if (up.status === 206) res.setHeader("Content-Range", contentRange);
    const length = up.headers.get("content-length");
    if (length) res.setHeader("Content-Length", length);
    if (req.method === "HEAD" || !up.body) return res.end();
    await pipeline(Readable.fromWeb(up.body), createCtrDecryptTransform(keyHex, ivHex, offset), res);
  } catch (err) {
    if (!res.headersSent && !res.destroyed) res.status(502).end();
  }
});

app.delete("/vps/vault/:id", async (req, res) => {
  const id = String(req.params.id || "").replace(/[^a-zA-Z0-9_-]/g, "");
  const seedrPath = String(req.query.seedrPath || `/Vault/${id}.ttenc`);
  const seedrUser = String(req.get("X-Seedr-User") || process.env.SEEDR_USER || "").trim();
  const seedrPass = String(req.get("X-Seedr-Pass") || process.env.SEEDR_PASS || "").trim();
  await fsp.unlink(path.join(WATCHIT_DIR, `vault_${id}.ttenc`)).catch(() => {});
  if (seedrUser && seedrPass) {
    const auth = "Basic " + Buffer.from(`${seedrUser}:${seedrPass}`).toString("base64");
    await fetch(`https://dav.seedr.cc${seedrPath}`, { method: "DELETE", headers: { Authorization: auth } }).catch(() => {});
  }
  res.json({ ok: true });
});

// Phase 11: Pixiv & Pixiv FANBOX Engine (Direct-First + WARP Fallback + EN<->JP Tag Bridge + Ugoira MP4)
async function pixivSafeFetch(url, opts = {}) {
  try {
    const r = await fetch(url, { headers: opts.headers || {}, redirect: "follow" });
    if (r.ok || r.status === 401 || r.status === 404) return r;
  } catch {}
  return warpFetch(url, opts);
}

app.post("/vps/pixiv/feed", async (req, res) => {
  const out = await handlePixivFeed(req.body || {}, redis, pixivSafeFetch);
  res.status(out.ok ? 200 : (out.status || 502)).json(out);
});

app.get("/vps/pixiv/ugoira", async (req, res) => {
  const id = String(req.query.id || "").replace(/[^0-9]/g, "");
  const phpSessId = String(req.get("X-Pixiv-Session") || req.query.sess || "").trim();
  if (!id) return res.status(400).json({ ok: false, error: "missing_id" });
  try {
    const outMp4 = await transcodeUgoiraToMp4(id, phpSessId, RAM_DIR, execFileAsync, pruneRamCache, pixivSafeFetch);
    await streamFileWithRange(req, res, outMp4, `ugoira_${id}.mp4`, false);
  } catch (err) {
    res.status(502).json({ ok: false, error: String(err?.message || err).slice(0, 160) });
  }
});

app.post("/vps/fanbox/feed", async (req, res) => {
  const out = await handleFanboxFeed(req.body || {}, redis, pixivSafeFetch, scoreNsfwImage, isSafePublicUrl);
  res.status(out.ok ? 200 : (out.status || 502)).json(out);
});

// Algorithm v3 (Phase 2/3): Personal 6-Channel ForYou Retrieval + Rolling Pool Stats
app.post("/vps/foryou/v2", async (req, res) => {
  try {
    const out = await handleForYouV2(req.body || {}, redis, {
      warpFetch,
      isSafePublicUrl,
      extractClipEmbeddingAndStyle,
      parseEromeHtmlToPosts,
    });
    res.json(out);
  } catch (err) {
    res.status(500).json({ ok: false, error: String(err?.message || err).slice(0, 160) });
  }
});

app.get("/vps/foryou/stats", async (_req, res) => {
  try {
    const out = await getForYouPoolStats(redis);
    res.json(out);
  } catch (err) {
    res.status(500).json({ ok: false, error: String(err?.message || err).slice(0, 160) });
  }
});

await fsp.mkdir(RAM_DIR, { recursive: true }).catch(() => {});
await fsp.mkdir(WATCHIT_DIR, { recursive: true }).catch(() => {});

app.listen(PORT, "127.0.0.1", () => {
  console.log(`tinytiny-vps listening on 127.0.0.1:${PORT}`);
  warmUpAI();
  startFanboxNsfwPoolRefresher(redis, warpFetch, scoreNsfwImage, isSafePublicUrl, waitForClipReady);
  setTimeout(() => {
    startForYouPoolCrawler(redis, {
      warpFetch,
      isSafePublicUrl,
      extractClipEmbeddingAndStyle,
      parseEromeHtmlToPosts,
    });
  }, 15_000);
});
