import crypto from "node:crypto";
import fs from "node:fs";
import fsp from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { execFile } from "node:child_process";
import { promisify } from "node:util";
import express from "express";
import Redis from "ioredis";
import sharp from "sharp";

const execFileAsync = promisify(execFile);

const PORT = Number(process.env.PORT || 4100);
const VPS_SECRET = String(process.env.VPS_SHARED_SECRET || "").trim();
const RAM_DIR = process.env.RAM_DIR || "/mnt/tt-ram";
const WATCHIT_DIR = process.env.WATCHIT_DIR || "/var/lib/tinytiny/watchit";
const WATCHIT_MAX_BYTES = Number(process.env.WATCHIT_MAX_BYTES || 35 * 1024 * 1024 * 1024); // 35 GB
const RAM_CACHE_MAX_BYTES = Number(process.env.RAM_CACHE_MAX_BYTES || 750 * 1024 * 1024); // 750 MB
const DEFAULT_WATCHIT_TTL = 7 * 86400; // 7 days

const redis = new Redis(process.env.REDIS_URL || "redis://127.0.0.1:6379", {
  maxRetriesPerRequest: 2,
  enableOfflineQueue: false,
});
redis.on("error", () => {});

const app = express();
app.disable("x-powered-by");
app.use(express.json({ limit: "2mb" }));

// Constant-time secret verification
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

// SSRF guard — only allow public http(s) hosts
function isSafePublicUrl(raw) {
  try {
    const u = new URL(String(raw || "").trim());
    if (u.protocol !== "https:" && u.protocol !== "http:") return false;
    const h = u.hostname.toLowerCase();
    if (!h || h === "localhost" || h.endsWith(".local") || h.endsWith(".internal")) return false;
    if (/^(127\.|10\.|192\.168\.|169\.254\.|0\.|172\.(1[6-9]|2\d|3[01])\.)/.test(h)) return false;
    if (h === "::1" || h.startsWith("fc") || h.startsWith("fd") || h.startsWith("fe80")) return false;
    return true;
  } catch {
    return false;
  }
}

function inferReferer(rawUrl) {
  try {
    const h = new URL(rawUrl).hostname.toLowerCase();
    if (h.includes("rule34video")) return "https://rule34video.com/";
    if (h.includes("rule34")) return "https://rule34.xxx/";
    if (h.includes("yande.re")) return "https://yande.re/";
    if (h.includes("hypnohub")) return "https://hypnohub.net/";
    if (h.includes("realbooru")) return "https://realbooru.com/";
    if (h.includes("redgifs")) return "https://www.redgifs.com/";
    if (h.includes("eporner")) return "https://www.eporner.com/";
    if (h.includes("pornhub") || h.includes("phncdn")) return "https://www.pornhub.com/";
    return "";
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

// Health (public minimal status only — no secrets/info leaked)
app.get("/health", (_req, res) => {
  res.json({ ok: true, service: "tinytiny-vps" });
});

// All operational endpoints require X-VPS-Secret from Cloudflare Worker
app.use("/vps", requireSecret);

// 1. System Stats for Admin Dashboard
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
    });
  } catch (err) {
    res.status(500).json({ ok: false, error: String(err?.message || err) });
  }
});

// 2. Server-Side Watchit (yt-dlp + ffmpeg -> local NVMe, Range-streamed)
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
        const mp4Path = path.join(WATCHIT_DIR, `${meta.id}.mp4`);
        if (meta.expiresAt && meta.expiresAt <= now) {
          await fsp.unlink(mp4Path).catch(() => {});
          await fsp.unlink(metaPath).catch(() => {});
        } else {
          live.push({ meta, metaPath, mp4Path });
        }
      } catch {}
    }
    // Enforce storage cap (evict oldest first)
    live.sort((a, b) => (a.meta.createdAt || 0) - (b.meta.createdAt || 0));
    let total = live.reduce((acc, x) => acc + (x.meta.sizeBytes || 0), 0);
    while (total > WATCHIT_MAX_BYTES && live.length > 0) {
      const victim = live.shift();
      total -= victim.meta.sizeBytes || 0;
      await fsp.unlink(victim.mp4Path).catch(() => {});
      await fsp.unlink(victim.metaPath).catch(() => {});
    }
  } catch {}
}

async function pruneRamCache() {
  try {
    const entries = await fsp.readdir(RAM_DIR).catch(() => []);
    const files = [];
    let total = 0;
    for (const name of entries) {
      if (!name.startsWith("webm_")) continue;
      const full = path.join(RAM_DIR, name);
      const st = await fsp.stat(full).catch(() => null);
      if (st && st.isFile()) {
        files.push({ full, size: st.size, mtime: st.mtimeMs });
        total += st.size;
      }
    }
    if (total <= RAM_CACHE_MAX_BYTES) return;
    files.sort((a, b) => a.mtime - b.mtime);
    while (total > RAM_CACHE_MAX_BYTES * 0.7 && files.length > 0) {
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

app.post("/vps/watchit/create", async (req, res) => {
  const { id: rawId, url, title: rawTitle, referer: rawRef, ttlSec, quality } = req.body || {};
  if (!isSafePublicUrl(url)) {
    return res.status(400).json({ ok: false, error: "Invalid or unsafe URL" });
  }
  const id = sanitizeId(rawId);
  const tmpPrefix = path.join(RAM_DIR, `wi_${id}_${Date.now()}`);
  const outMp4 = path.join(WATCHIT_DIR, `${id}.mp4`);
  const outMeta = path.join(WATCHIT_DIR, `${id}.json`);
  const ref = rawRef || inferReferer(url);
  const maxH = quality === "720p" ? 720 : quality === "1080p" ? 1080 : 2160;

  try {
    const args = [
      "--no-playlist",
      "--no-warnings",
      "--max-filesize", "1200M",
      "--socket-timeout", "30",
      "--retries", "3",
      "--concurrent-fragments", "4",
      "-S", `res:${maxH},vcodec:h264,acodec:aac,ext:mp4:m4a`,
      "-f", `bv*[height<=${maxH}]+ba/b[height<=${maxH}]/bv*+ba/b`,
      "--merge-output-format", "mp4",
      "--remux-video", "mp4",
      "--postprocessor-args", "Merger+ffmpeg:-movflags +faststart",
      "--user-agent", "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
      "-o", `${tmpPrefix}.%(ext)s`,
      "--print-json",
    ];
    if (ref) args.push("--add-header", `Referer:${ref}`);
    args.push(url);

    let extractedTitle = rawTitle || "";
    try {
      const { stdout } = await execFileAsync("yt-dlp", args, {
        timeout: 300_000,
        maxBuffer: 12 * 1024 * 1024,
      });
      const lastLine = stdout.trim().split("\n").pop();
      if (lastLine && lastLine.startsWith("{")) {
        const info = JSON.parse(lastLine);
        if (!extractedTitle && info.title) extractedTitle = String(info.title).slice(0, 120);
      }
    } catch (ytErr) {
      // Fallback: direct HTTP download if URL is a direct MP4/video
      const headers = {
        "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36",
      };
      if (ref) headers["Referer"] = ref;
      const r = await fetch(url, { headers, redirect: "follow" });
      if (!r.ok) {
        throw new Error(`yt-dlp failed and direct fetch returned HTTP ${r.status}`);
      }
      const ctype = (r.headers.get("content-type") || "").toLowerCase();
      if (!ctype.includes("video") && !ctype.includes("octet-stream")) {
        throw new Error(`Could not extract video (${ytErr.stderr?.slice(0, 180) || ytErr.message})`);
      }
      const buf = Buffer.from(await r.arrayBuffer());
      await fsp.writeFile(`${tmpPrefix}.mp4`, buf);
    }

    // Locate downloaded file in RAM_DIR
    const ramFiles = await fsp.readdir(RAM_DIR);
    const match = ramFiles.find((f) => f.startsWith(path.basename(tmpPrefix)));
    if (!match) throw new Error("Downloaded video file not found");
    const downloadedPath = path.join(RAM_DIR, match);

    // Ensure MP4 faststart (lossless remux if already H.264, high-quality CRF 18 only if re-encoding needed)
    if (!match.toLowerCase().endsWith(".mp4")) {
      const fixedPath = `${tmpPrefix}_fixed.mp4`;
      await execFileAsync(
        "ffmpeg",
        ["-y", "-i", downloadedPath, "-c:v", "libx264", "-preset", "fast", "-crf", "18", "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "192k", "-movflags", "+faststart", fixedPath],
        { timeout: 240_000 }
      );
      await fsp.unlink(downloadedPath).catch(() => {});
      await fsp.copyFile(fixedPath, outMp4);
      await fsp.unlink(fixedPath).catch(() => {});
    } else {
      await fsp.copyFile(downloadedPath, outMp4);
      await fsp.unlink(downloadedPath).catch(() => {});
    }

    // Probe real resolution & duration via ffprobe
    let width = 0;
    let height = 0;
    let duration = 0;
    try {
      const { stdout: pOut } = await execFileAsync(
        "ffprobe",
        ["-v", "error", "-select_streams", "v:0", "-show_entries", "stream=width,height:format=duration", "-of", "json", outMp4],
        { timeout: 10_000 }
      );
      const pInfo = JSON.parse(pOut);
      const st0 = pInfo?.streams?.[0];
      if (st0) {
        width = Number(st0.width || 0);
        height = Number(st0.height || 0);
      }
      if (pInfo?.format?.duration) duration = Math.round(Number(pInfo.format.duration || 0));
    } catch {}

    const st = await fsp.stat(outMp4);
    const now = Math.floor(Date.now() / 1000);
    const ttl = Math.min(Math.max(Number(ttlSec) || DEFAULT_WATCHIT_TTL, 3600), 30 * 86400);
    const meta = {
      id,
      title: extractedTitle || `Video ${id}`,
      filename: sanitizeFilename(extractedTitle || id),
      sizeBytes: st.size,
      width,
      height,
      duration,
      createdAt: now,
      expiresAt: now + ttl,
      storage: "vps",
    };
    await fsp.writeFile(outMeta, JSON.stringify(meta));
    pruneWatchitStorage();
    res.json({ ok: true, ...meta });
  } catch (err) {
    // Clean up any partial files in RAM_DIR
    try {
      const ramFiles = await fsp.readdir(RAM_DIR);
      for (const f of ramFiles) {
        if (f.startsWith(path.basename(tmpPrefix))) {
          await fsp.unlink(path.join(RAM_DIR, f)).catch(() => {});
        }
      }
    } catch {}
    res.status(502).json({ ok: false, error: String(err?.message || err).slice(0, 300) });
  }
});

app.get("/vps/watchit/list", async (_req, res) => {
  res.json({ ok: true, items: await listWatchitMeta() });
});

app.delete("/vps/watchit/:id", async (req, res) => {
  const id = sanitizeId(req.params.id);
  await fsp.unlink(path.join(WATCHIT_DIR, `${id}.mp4`)).catch(() => {});
  await fsp.unlink(path.join(WATCHIT_DIR, `${id}.json`)).catch(() => {});
  res.json({ ok: true, id });
});

async function streamFileWithRange(req, res, filePath, filename, asDownload) {
  const st = await fsp.stat(filePath).catch(() => null);
  if (!st || !st.isFile()) return res.status(404).json({ ok: false, error: "not_found" });
  const total = st.size;
  const range = req.headers.range;
  res.setHeader("Content-Type", "video/mp4");
  res.setHeader("Accept-Ranges", "bytes");
  res.setHeader("Cache-Control", "public, max-age=3600");
  if (asDownload) {
    res.setHeader("Content-Disposition", `attachment; filename="${sanitizeFilename(filename)}"`);
  }
  if (range && range.startsWith("bytes=")) {
    const [startStr, endStr] = range.slice(6).split("-");
    let start = startStr ? Number(startStr) : 0;
    let end = endStr ? Number(endStr) : total - 1;
    if (!Number.isFinite(start) || start < 0) start = 0;
    if (!Number.isFinite(end) || end >= total) end = total - 1;
    if (start > end) return res.status(416).setHeader("Content-Range", `bytes */${total}`).end();
    res.status(206);
    res.setHeader("Content-Range", `bytes ${start}-${end}/${total}`);
    res.setHeader("Content-Length", String(end - start + 1));
    fs.createReadStream(filePath, { start, end }).pipe(res);
  } else {
    res.status(200);
    res.setHeader("Content-Length", String(total));
    fs.createReadStream(filePath).pipe(res);
  }
}

app.get("/vps/watchit/:id/stream", async (req, res) => {
  const id = sanitizeId(req.params.id);
  await streamFileWithRange(req, res, path.join(WATCHIT_DIR, `${id}.mp4`), `${id}.mp4`, false);
});

app.get("/vps/watchit/:id/download", async (req, res) => {
  const id = sanitizeId(req.params.id);
  let filename = `${id}.mp4`;
  try {
    const meta = JSON.parse(await fsp.readFile(path.join(WATCHIT_DIR, `${id}.json`), "utf8"));
    if (meta.filename) filename = meta.filename;
  } catch {}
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
    const r = await fetch(rawUrl, { headers, redirect: "follow" });
    if (!r.ok) return res.status(502).json({ ok: false, error: `upstream_${r.status}` });
    const rawBuf = Buffer.from(await r.arrayBuffer());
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

// 5. Cached Scraper API (rule34video.com — Redis 3-min cache, hotfixable on VPS)
app.get("/vps/scrape/rule34video", async (req, res) => {
  const q = String(req.query.q || "").trim();
  const sort = String(req.query.sort || "latest").toLowerCase();
  const page = Math.max(1, Number(req.query.page) || 1);
  const cacheKey = `r34v:list:${sort}:${page}:${q.toLowerCase()}`;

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
      const sortParam = sort === "top" ? "rating" : sort === "popular" ? "video_viewed" : "post_date";
      targetUrl = `https://rule34video.com/search/${slug}/?sort_by=${sortParam}&from_videos=${page}`;
    } else if (sort === "top") {
      targetUrl = `https://rule34video.com/top-rated/${page}/`;
    } else if (sort === "popular") {
      targetUrl = `https://rule34video.com/most-popular/${page}/`;
    } else {
      targetUrl = `https://rule34video.com/latest-updates/${page}/`;
    }

    const r = await fetch(targetUrl, {
      headers: {
        "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
        "Referer": "https://rule34video.com/",
      },
    });
    if (!r.ok) return res.status(502).json({ ok: false, error: `upstream_${r.status}` });
    const html = await r.text();

    const items = [];
    const seen = new Set();
    const cardRe = /<a[^>]+href="(https?:\/\/rule34video\.com\/video\/(\d+)\/[^"]+)"[^>]*title="([^"]*)"[^>]*>([\s\S]*?)<\/a>/gi;
    let m;
    while ((m = cardRe.exec(html)) !== null) {
      const pageUrl = m[1];
      const vidId = m[2];
      if (seen.has(vidId)) continue;
      seen.add(vidId);
      const title = m[3].replace(/&amp;/g, "&").replace(/&#039;/g, "'").replace(/&quot;/g, '"').trim();
      const inner = m[4];
      const imgM = inner.match(/data-original="([^"]+)"/i) || inner.match(/src="(https?:\/\/[^"]+)"/i);
      const durM = inner.match(/class="time"[^>]*>\s*([0-9:]+)\s*</i);
      items.push({
        id: `r34v_${vidId}`,
        videoId: vidId,
        title,
        pageUrl,
        thumbUrl: imgM ? imgM[1] : "",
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

app.get("/vps/scrape/rule34video/resolve", async (req, res) => {
  const pageUrl = String(req.query.url || "").trim();
  if (!isSafePublicUrl(pageUrl)) return res.status(400).json({ ok: false, error: "invalid_url" });
  const cacheKey = `r34v:res:${crypto.createHash("sha256").update(pageUrl).digest("hex").slice(0, 20)}`;

  try {
    const cached = await redis.get(cacheKey).catch(() => null);
    if (cached) {
      res.setHeader("Content-Type", "application/json");
      res.setHeader("X-Cache", "HIT");
      return res.send(cached);
    }
    const { stdout } = await execFileAsync(
      "yt-dlp",
      ["--no-warnings", "--dump-single-json", "-f", "best[ext=mp4]/best", "--add-header", "Referer:https://rule34video.com/", pageUrl],
      { timeout: 30_000, maxBuffer: 4 * 1024 * 1024 }
    );
    const info = JSON.parse(stdout);
    const payload = JSON.stringify({
      ok: true,
      mp4Url: info.url || "",
      title: info.title || "",
      duration: info.duration || 0,
      thumbUrl: info.thumbnail || "",
    });
    await redis.set(cacheKey, payload, "EX", 900).catch(() => {});
    res.setHeader("Content-Type", "application/json");
    res.setHeader("X-Cache", "MISS");
    res.send(payload);
  } catch (err) {
    res.status(502).json({ ok: false, error: String(err?.message || err).slice(0, 200) });
  }
});

// 6. HLS-to-MP4 Lossless Remuxer (for Offline Vault saving of .m3u8 streams)
app.get("/vps/remux/hls", async (req, res) => {
  const rawUrl = String(req.query.url || "").trim();
  const ref = String(req.query.referer || inferReferer(rawUrl)).trim();
  if (!isSafePublicUrl(rawUrl)) return res.status(400).json({ ok: false, error: "invalid_url" });
  const hash = crypto.createHash("sha256").update(rawUrl).digest("hex").slice(0, 20);
  const outMp4 = path.join(RAM_DIR, `hls_${hash}.mp4`);
  try {
    if (!fs.existsSync(outMp4)) {
      const ffArgs = ["-y"];
      if (ref) ffArgs.push("-headers", `Referer: ${ref}\r\n`);
      ffArgs.push("-i", rawUrl, "-c", "copy", "-bsf:a", "aac_adtstoasc", "-movflags", "+faststart", outMp4);
      await execFileAsync("ffmpeg", ffArgs, { timeout: 180_000 });
      pruneRamCache();
    }
    await streamFileWithRange(req, res, outMp4, `${hash}.mp4`, true);
  } catch (err) {
    await fsp.unlink(outMp4).catch(() => {});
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

await fsp.mkdir(RAM_DIR, { recursive: true }).catch(() => {});
await fsp.mkdir(WATCHIT_DIR, { recursive: true }).catch(() => {});

app.listen(PORT, "127.0.0.1", () => {
  console.log(`tinytiny-vps listening on 127.0.0.1:${PORT}`);
});
