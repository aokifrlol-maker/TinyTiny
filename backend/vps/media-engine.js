import crypto from "node:crypto";
import fs from "node:fs";
import fsp from "node:fs/promises";
import path from "node:path";
import { Readable } from "node:stream";

// Phase 5 & Phase 8: Universal Media Resolver, Faststart/Adaptive Transcode,
// Storyboard Sprites, Cover Extraction, Privacy IP-Masking Proxy, & Unified Multi-Search.

const DEFAULT_UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";
const YTDLP_BIN = fs.existsSync("/opt/tinytiny-vps/ig-venv/bin/yt-dlp") ? "/opt/tinytiny-vps/ig-venv/bin/yt-dlp" : "yt-dlp";
const mediaInFlight = new Map();

async function dedupedFileCache(key, finalPath, producer) {
  if (fs.existsSync(finalPath)) return finalPath;
  let job = mediaInFlight.get(key);
  if (!job) {
    job = (async () => {
      try {
        await producer();
        return finalPath;
      } finally {
        mediaInFlight.delete(key);
      }
    })();
    mediaInFlight.set(key, job);
  }
  return await job;
}

export async function resolveMediaUrl(rawUrl, redis, isSafePublicUrl, execFileAsync, force = false) {
  if (!isSafePublicUrl(rawUrl)) {
    return { ok: false, status: 400, error: "invalid_url" };
  }
  const hash = crypto.createHash("sha256").update(rawUrl).digest("hex").slice(0, 24);
  const cacheKey = `mres:v3:${hash}`;
  if (!force) {
    try {
      const cached = await redis.get(cacheKey).catch(() => null);
      if (cached) return { ...JSON.parse(cached), cached: true };
    } catch {}
  }

  let lastErr = null;
  for (const useWarp of [false, true]) {
    try {
      const args = [
        "--no-playlist",
        "--no-warnings",
        "--skip-download",
        "--impersonate", "chrome",
        "-J",
        "--socket-timeout",
        "10",
      ];
      if (useWarp) args.push("--proxy", "socks5h://127.0.0.1:40000");
      args.push(rawUrl);
      const { stdout } = await execFileAsync(YTDLP_BIN, args, { timeout: 22_000, maxBuffer: 8 * 1024 * 1024 });
      const info = JSON.parse(stdout || "{}");
      const formats = Array.isArray(info.formats) ? info.formats : [];
      const mp4Formats = formats
        .filter((f) => f && f.url && (String(f.ext || "").toLowerCase() === "mp4" || String(f.protocol || "").includes("m3u8")))
        .filter((f) => f.vcodec !== "none")
        .sort((a, b) => (Number(b.height || 0) - Number(a.height || 0)) || (Number(b.tbr || 0) - Number(a.tbr || 0)));

      const bestDirect = mp4Formats.find((f) => f.acodec !== "none" && String(f.ext || "").toLowerCase() === "mp4")
        || mp4Formats.find((f) => String(f.ext || "").toLowerCase() === "mp4")
        || mp4Formats[0];
      const streamUrl = bestDirect?.url || info.url || null;
      if (!streamUrl) {
        lastErr = new Error("no_playable_stream");
        continue;
      }
      const payload = {
        ok: true,
        title: String(info.title || "").slice(0, 180),
        streamUrl,
        expiresAt: Math.floor(Date.now() / 1000) + 900,
        thumbUrl: info.thumbnail || null,
        duration: Number(info.duration || 0) || null,
        extractor: info.extractor_key || info.extractor || null,
        width: Number(bestDirect?.width || info.width || 0) || null,
        height: Number(bestDirect?.height || info.height || 0) || null,
        formats: mp4Formats.filter(f => f.acodec !== "none" || f.protocol?.includes("m3u8")).slice(0, 6).map((f) => ({
          height: Number(f.height || 0) || null,
          ext: f.ext || "mp4",
          url: f.url,
        })),
      };
      await redis.set(cacheKey, JSON.stringify(payload), "EX", 900).catch(() => {});
      return payload;
    } catch (err) {
      lastErr = err;
    }
  }
  return { ok: false, status: 502, error: String(lastErr?.message || lastErr || "resolve_failed").slice(0, 160) };
}

export async function faststartMedia(rawUrl, quality, ramDir, execFileAsync, pruneRamCache, inferReferer) {
  const q = ["720", "480"].includes(String(quality)) ? String(quality) : "orig";
  const hash = crypto.createHash("sha256").update(`${q}:${rawUrl}`).digest("hex").slice(0, 20);
  const outMp4 = path.join(ramDir, `fs_${q}_${hash}.mp4`);
  await dedupedFileCache(`fs:${q}:${hash}`, outMp4, async () => {
    const tmpMp4 = path.join(ramDir, `fs_${q}_${hash}_${Date.now()}.tmp.mp4`);
    const ref = inferReferer(rawUrl);
    const ffArgs = ["-y", "-threads", "2", "-rw_timeout", "15000000"];
    if (ref) ffArgs.push("-headers", `Referer: ${ref}\r\nUser-Agent: ${DEFAULT_UA}\r\n`);
    else ffArgs.push("-headers", `User-Agent: ${DEFAULT_UA}\r\n`);
    ffArgs.push("-i", rawUrl);
    if (q === "orig") {
      ffArgs.push("-c", "copy", "-movflags", "+faststart", tmpMp4);
    } else {
      const targetH = q === "480" ? 480 : 720;
      ffArgs.push(
        "-vf", `scale=-2:'min(${targetH},ih)'`,
        "-c:v", "libx264", "-preset", "veryfast", "-crf", q === "480" ? "26" : "23",
        "-c:a", "aac", "-b:a", "96k",
        "-movflags", "+faststart",
        tmpMp4
      );
    }
    try {
      await execFileAsync("ffmpeg", ffArgs, { timeout: 120_000 });
      await fsp.rename(tmpMp4, outMp4);
      pruneRamCache();
    } catch (err) {
      await fsp.unlink(tmpMp4).catch(() => {});
      throw err;
    }
  });
  return { outMp4, fileName: `${hash}.mp4` };
}

export async function generateStoryboardSprite(rawUrl, ramDir, execFileAsync, pruneRamCache, inferReferer) {
  const hash = crypto.createHash("sha256").update(`sprite:${rawUrl}`).digest("hex").slice(0, 20);
  const outWebp = path.join(ramDir, `spr_${hash}.webp`);
  await dedupedFileCache(`spr:${hash}`, outWebp, async () => {
    const tmpWebp = path.join(ramDir, `spr_${hash}_${Date.now()}.tmp.webp`);
    const ref = inferReferer(rawUrl);
    const ffArgs = ["-y", "-threads", "2", "-rw_timeout", "15000000"];
    if (ref) ffArgs.push("-headers", `Referer: ${ref}\r\nUser-Agent: ${DEFAULT_UA}\r\n`);
    ffArgs.push(
      "-i", rawUrl,
      "-vf", "fps=1/12,scale=160:-2,tile=5x2",
      "-frames:v", "1",
      "-q:v", "72",
      tmpWebp
    );
    try {
      await execFileAsync("ffmpeg", ffArgs, { timeout: 45_000 });
      await fsp.rename(tmpWebp, outWebp);
      pruneRamCache();
    } catch (err) {
      await fsp.unlink(tmpWebp).catch(() => {});
      throw err;
    }
  });
  return outWebp;
}

export async function extractCoverThumb(rawUrl, ramDir, execFileAsync, pruneRamCache, inferReferer) {
  const hash = crypto.createHash("sha256").update(`cover:${rawUrl}`).digest("hex").slice(0, 20);
  const outWebp = path.join(ramDir, `cov_${hash}.webp`);
  await dedupedFileCache(`cov:${hash}`, outWebp, async () => {
    const tmpWebp = path.join(ramDir, `cov_${hash}_${Date.now()}.tmp.webp`);
    const ref = inferReferer(rawUrl);
    const ffArgs = ["-y", "-threads", "2", "-rw_timeout", "15000000", "-ss", "00:00:02"];
    if (ref) ffArgs.push("-headers", `Referer: ${ref}\r\nUser-Agent: ${DEFAULT_UA}\r\n`);
    ffArgs.push(
      "-i", rawUrl,
      "-frames:v", "1",
      "-vf", "scale='min(480,iw)':-2",
      "-q:v", "78",
      tmpWebp
    );
    try {
      await execFileAsync("ffmpeg", ffArgs, { timeout: 30_000 });
      await fsp.rename(tmpWebp, outWebp);
      pruneRamCache();
    } catch (err) {
      await fsp.unlink(tmpWebp).catch(() => {});
      throw err;
    }
  });
  return outWebp;
}

const WORKER_PROXY_PREFIX = "https://tinytiny-license.aokifrlol.workers.dev/v1/media/proxy?url=";

function smartMediaHeaders(rawUrl, explicitRef, inferReferer) {
  let ref = String(explicitRef || "").trim();
  let origin = "";
  try {
    const host = new URL(rawUrl).hostname.toLowerCase();
    if (!ref) {
      if (host.includes("twimg.com") || host.includes("x.com")) {
        ref = "https://x.com/";
        origin = "https://x.com";
      } else if (host.includes("redd.it") || host.includes("redditmedia.com") || host.includes("reddit.com")) {
        ref = "https://www.reddit.com/";
      } else if (host.includes("redgifs.com")) {
        ref = "https://www.redgifs.com/";
        origin = "https://www.redgifs.com";
      } else if (host.includes("rule34.xxx") || host.includes("r34.xxx")) {
        ref = "https://rule34.xxx/";
      } else if (host.includes("rule34video.com") || host.includes("boomio-cdn.com")) {
        ref = "https://rule34video.com/";
      } else if (host.includes("eporner.com")) {
        ref = "https://www.eporner.com/";
      } else if (host.includes("pximg.net") || host.includes("pixiv.net")) {
        ref = "https://www.pixiv.net/";
      } else if (host.includes("fanbox.cc")) {
        ref = "https://www.fanbox.cc/";
        origin = "https://www.fanbox.cc";
      } else if (host.includes("kemono.cr") || host.includes("kemono.su") || host.includes("kemono.party")) {
        ref = "https://kemono.cr/";
      } else {
        ref = inferReferer(rawUrl) || "";
      }
    }
  } catch {}
  const hdrs = {
    "User-Agent": DEFAULT_UA,
    Accept: "*/*",
    "Accept-Language": "en-US,en;q=0.9",
  };
  if (ref) hdrs.Referer = ref;
  if (origin) hdrs.Origin = origin;
  return hdrs;
}

function rewriteHlsPlaylist(playlistText, baseUrl) {
  const resolveAbs = (u) => {
    try {
      return new URL(u, baseUrl).toString();
    } catch {
      return u;
    }
  };
  const wrapProxy = (u) => `${WORKER_PROXY_PREFIX}${encodeURIComponent(resolveAbs(u))}`;
  return playlistText
    .split(/\r?\n/)
    .map((line) => {
      const trimmed = line.trim();
      if (!trimmed) return line;
      if (trimmed.startsWith("#")) {
        return line.replace(/URI="([^"]+)"/g, (_m, uri) => `URI="${wrapProxy(uri)}"`);
      }
      return wrapProxy(trimmed);
    })
    .join("\n");
}

export async function proxyMediaStream(req, res, rawUrl, isSafePublicUrl, inferReferer, warpFetch = null) {
  if (!isSafePublicUrl(rawUrl)) {
    return res.status(400).json({ ok: false, error: "invalid_url" });
  }
  const fwdHeaders = smartMediaHeaders(rawUrl, req.query.referer, inferReferer);
  if (req.headers.range) fwdHeaders.Range = req.headers.range;
  const upstreamCookie = req.get("X-Upstream-Cookie") || "";
  const target = new URL(rawUrl);
  if (upstreamCookie && target.protocol === "https:" && (target.hostname === "fanbox.cc" || target.hostname.endsWith(".fanbox.cc"))) {
    fwdHeaders.Cookie = upstreamCookie;
  }
  const needsWarp = typeof warpFetch === "function" && (
    target.hostname.includes("rule34video.com") || target.hostname.includes("boomio-cdn.com")
  );
  const doFetch = (u, opts) => (needsWarp ? warpFetch(u, opts) : fetch(u, opts));

  const ctrl = new AbortController();
  const deadline = setTimeout(() => ctrl.abort(), 20000);
  res.on("close", () => { clearTimeout(deadline); ctrl.abort(); });
  try {
    let upstream = await doFetch(rawUrl, {
      method: req.method === "HEAD" ? "HEAD" : "GET",
      headers: fwdHeaders,
      redirect: "follow",
      signal: ctrl.signal,
    });
    // Retry once without Referer if CDN rejects referer with 403
    if (upstream.status === 403 && fwdHeaders.Referer) {
      await upstream.body?.cancel();
      const noRef = { ...fwdHeaders };
      delete noRef.Referer;
      delete noRef.Origin;
      upstream = await doFetch(rawUrl, {
        method: req.method === "HEAD" ? "HEAD" : "GET",
        headers: noRef,
        redirect: "follow",
        signal: ctrl.signal,
      });
    }
    clearTimeout(deadline);
    if (!upstream.ok && upstream.status !== 206) {
      await upstream.body?.cancel();
      return res.status(upstream.status).json({ ok: false, error: `proxy_${upstream.status}` });
    }
    const ct = upstream.headers.get("content-type") || "application/octet-stream";
    const isHls =
      ct.toLowerCase().includes("mpegurl") ||
      rawUrl.toLowerCase().split("?")[0].endsWith(".m3u8");

    if (req.method === "HEAD") {
      res.status(upstream.status);
      res.setHeader("Content-Type", ct);
      res.setHeader("Cache-Control", "private, no-store");
      if (!isHls) {
        for (const name of ["content-length", "content-range", "accept-ranges"]) {
          const value = upstream.headers.get(name);
          if (value) res.setHeader(name, value);
        }
      }
      return res.end();
    }
    if (isHls) {
      const text = await upstream.text();
      const rewritten = rewriteHlsPlaylist(text, upstream.url || rawUrl);
      res.status(200);
      res.setHeader("Content-Type", "application/vnd.apple.mpegurl");
      res.setHeader("Cache-Control", "no-cache");
      return res.send(rewritten);
    }

    const cl = upstream.headers.get("content-length");
    const cr = upstream.headers.get("content-range");
    const ar = upstream.headers.get("accept-ranges");
    res.status(upstream.status);
    res.setHeader("Content-Type", ct);
    res.setHeader("Cache-Control", upstreamCookie ? "private, max-age=300" : "public, max-age=600");
    if (cl) res.setHeader("Content-Length", cl);
    if (cr) res.setHeader("Content-Range", cr);
    if (ar) res.setHeader("Accept-Ranges", ar);
    if (req.method === "HEAD" || !upstream.body) return res.end();
    const nodeStream = Readable.fromWeb(upstream.body);
    res.on("close", () => { try { nodeStream.destroy(); } catch {} });
    nodeStream.on("error", () => { try { res.end(); } catch {} });
    nodeStream.pipe(res);
  } catch (err) {
    clearTimeout(deadline);
    if (!res.headersSent) {
      res.status(502).json({ ok: false, error: String(err?.message || err).slice(0, 140) });
    }
  }
}

export async function unifiedMultiSearch(query, redis) {
  const clean = String(query || "").trim();
  if (!clean) return { ok: true, query: "", reddit: [], eporner: [] };
  const cacheKey = `usearch:v1:${clean.toLowerCase().slice(0, 64)}`;
  try {
    const cached = await redis.get(cacheKey).catch(() => null);
    if (cached) return JSON.parse(cached);
  } catch {}

  const [redditRes, epornerRes] = await Promise.all([
    fetch(`https://www.reddit.com/search.json?q=${encodeURIComponent(clean)}&sort=hot&limit=20&include_over_18=1&raw_json=1`, {
      headers: { "User-Agent": "FapFeed/2.0 (server-cache)" },
    }).then((r) => (r.ok ? r.json() : null)).catch(() => null),
    fetch(`https://www.eporner.com/api/v2/video/search/?query=${encodeURIComponent(clean)}&per_page=18&page=1&thumbsize=big&order=top-weekly&gay=0&lq=0&format=json`, {
      headers: { "User-Agent": DEFAULT_UA },
    }).then((r) => (r.ok ? r.json() : null)).catch(() => null),
  ]);

  const reddit = (redditRes?.data?.children || []).map((c) => c?.data).filter(Boolean).slice(0, 20);
  const eporner = (epornerRes?.videos || []).slice(0, 18);
  const out = { ok: true, query: clean, reddit, eporner };
  await redis.set(cacheKey, JSON.stringify(out), "EX", 120).catch(() => {});
  return out;
}
