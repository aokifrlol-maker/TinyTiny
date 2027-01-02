import crypto from "node:crypto";

// Pure-JS perceptual hash & int8 CLIP vector helpers (zero native deps so
// foryou-engine.js and algo-simulator.js run anywhere without sharp/ONNX).
export function hammingDistanceHex64(a, b) {
  if (!a || !b || a.length !== 16 || b.length !== 16) return 64;
  try {
    let x = BigInt("0x" + a) ^ BigInt("0x" + b);
    let dist = 0;
    while (x > 0n) {
      x &= x - 1n;
      dist++;
    }
    return dist;
  } catch {
    return 64;
  }
}

export function quantizeEmbeddingToInt8B64(floatArr) {
  if (!floatArr || !floatArr.length) return null;
  let normSq = 0;
  for (let i = 0; i < floatArr.length; i++) {
    const v = Number(floatArr[i]) || 0;
    normSq += v * v;
  }
  const norm = Math.sqrt(normSq) || 1;
  const int8 = new Int8Array(floatArr.length);
  for (let i = 0; i < floatArr.length; i++) {
    const scaled = Math.round(((Number(floatArr[i]) || 0) / norm) * 127);
    int8[i] = Math.max(-127, Math.min(127, scaled));
  }
  return Buffer.from(int8.buffer, int8.byteOffset, int8.byteLength).toString("base64");
}

export function decodeClipVecB64(b64) {
  if (typeof b64 !== "string" || b64.length < 16) return null;
  try {
    const buf = Buffer.from(b64, "base64");
    if (buf.length < 16) return null;
    return new Int8Array(buf.buffer, buf.byteOffset, buf.byteLength);
  } catch {
    return null;
  }
}

export function cosineSimilarityInt8(a, b) {
  if (!a || !b || a.length === 0 || b.length === 0 || a.length !== b.length) return 0;
  let dot = 0;
  let na = 0;
  let nb = 0;
  for (let i = 0; i < a.length; i++) {
    const av = a[i];
    const bv = b[i];
    dot += av * bv;
    na += av * av;
    nb += bv * bv;
  }
  if (na === 0 || nb === 0) return 0;
  const sim = dot / (Math.sqrt(na) * Math.sqrt(nb));
  return Number.isFinite(sim) ? sim : 0;
}

// ============================================================================
// FeedFap Algorithm v3: Personal 6-Channel Retrieval Engine + Rolling Pool
// ============================================================================
//
// EXACT BLOOM FILTER SPECIFICATION (shared identically by VPS, Android, iOS):
// - Byte length: 4096 bytes (32,768 bits; bitmask = 0x7FFF)
// - Wire format: standard Base64 of the 4096-byte Uint8Array
// - Key normalization: String(key).trim().toLowerCase() -> UTF-8 bytes
// - Hash functions (unsigned 32-bit math):
//     h1 = FNV-1a 32-bit:
//          h = 0x811c9dc5
//          for each byte b: h = imul(h ^ b, 0x01000193) >>> 0
//     h2 = DJB2 32-bit:
//          h = 5381
//          for each byte b: h = ((h << 5) + h + b) >>> 0
//     3 bit positions (Kirsch-Mitzenmacher double hashing, i = 0, 1, 2):
//          bit_0 = h1 & 0x7FFF
//          bit_1 = (h1 + h2) & 0x7FFF
//          bit_2 = (h1 + imul(2, h2)) & 0x7FFF
// - Bit addressing (LSB-first within each byte):
//     byteIndex = bit >>> 3
//     bitMask   = 1 << (bit & 7)
// ============================================================================

export const BLOOM_BYTES = 4096;
export const BLOOM_BITS = 32768;
const BLOOM_MASK = 0x7fff;

const POOL_TTL_SEC = 12 * 3600; // 12 hours
const DIGEST_CACHE_TTL_SEC = 90;
const CRAWL_INTERVAL_MS = 8 * 60 * 1000; // 8 minutes
const RETRIEVAL_BUDGET_MS = 700;
const MAX_RECENT_POOL = 4000;
const MAX_MEM_VEC_INDEX = 4000;
const TAG_SCRAPE_LOCK_SEC = 15 * 60;

const CRAWL_UA =
  "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";
const REDDIT_APP_UA = "android:com.feedfap.app:v3.2 (by /u/feedfap_client)";
const BOORU_APP_UA = "FeedFap/3.2";

const ALL_VPS_SOURCES = ["r34", "r34video", "reddit", "erome", "redgifs"];
const SOURCE_ALIAS_MAP = {
  r34: "r34",
  rule34: "r34",
  r34video: "r34video",
  rule34video: "r34video",
  reddit: "reddit",
  redgifs: "redgifs",
  erome: "erome",
};

function normalizeSourceKey(raw) {
  const k = String(raw || "").trim().toLowerCase();
  return SOURCE_ALIAS_MAP[k] || null;
}

// In-memory vector index for <10ms Channel D (Visual CLIP Neighbors)
// Map<id, { id, vec: Int8Array, dhash: string|null, source: string, author: string, tags: string[], createdAt: number }>
const memVecIndex = new Map();

let crawlerTimer = null;
let crawlerRunning = false;
let lastCrawlAt = 0;
let lastCrawlCount = 0;
let crawlCycle = 0;
let enrichQueue = [];
let enrichActive = false;

export function clearMemVecIndex() {
  memVecIndex.clear();
}

// ============================================================================
// Bloom Filter Helpers (4096 bytes / 32,768 bits / 3 hashes)
// ============================================================================

function fnv1a32(bytes) {
  let h = 0x811c9dc5;
  for (let i = 0; i < bytes.length; i++) {
    h ^= bytes[i];
    h = Math.imul(h, 0x01000193) >>> 0;
  }
  return h >>> 0;
}

function djb2_32(bytes) {
  let h = 5381;
  for (let i = 0; i < bytes.length; i++) {
    h = (((h << 5) + h) + bytes[i]) >>> 0;
  }
  return h >>> 0;
}

function bloomBitsForKey(rawKey) {
  const norm = String(rawKey || "").trim().toLowerCase();
  if (!norm) return null;
  const bytes = Buffer.from(norm, "utf8");
  const h1 = fnv1a32(bytes);
  const h2 = djb2_32(bytes);
  return [
    h1 & BLOOM_MASK,
    ((h1 + h2) >>> 0) & BLOOM_MASK,
    ((h1 + Math.imul(2, h2)) >>> 0) & BLOOM_MASK,
  ];
}

export function bloomCreate() {
  return new Uint8Array(BLOOM_BYTES);
}

export function bloomAdd(filter, key) {
  if (!filter || filter.length !== BLOOM_BYTES) return;
  const bits = bloomBitsForKey(key);
  if (!bits) return;
  for (let i = 0; i < 3; i++) {
    const bit = bits[i];
    filter[bit >>> 3] |= 1 << (bit & 7);
  }
}

export function bloomHas(filter, key) {
  if (!filter || filter.length !== BLOOM_BYTES) return false;
  const bits = bloomBitsForKey(key);
  if (!bits) return false;
  for (let i = 0; i < 3; i++) {
    const bit = bits[i];
    if ((filter[bit >>> 3] & (1 << (bit & 7))) === 0) return false;
  }
  return true;
}

export function bloomEncode(filter) {
  if (!filter || filter.length !== BLOOM_BYTES) return "";
  return Buffer.from(filter.buffer, filter.byteOffset, filter.byteLength).toString("base64");
}

export function bloomDecode(b64) {
  if (typeof b64 !== "string" || !b64.trim()) return null;
  try {
    const buf = Buffer.from(b64.trim(), "base64");
    if (buf.length !== BLOOM_BYTES) return null;
    return new Uint8Array(buf.buffer, buf.byteOffset, buf.byteLength);
  } catch {
    return null;
  }
}

// ============================================================================
// Normalization Helpers
// ============================================================================

function normTag(t) {
  return String(t || "")
    .trim()
    .toLowerCase()
    .replace(/^#/, "")
    .replace(/\s+/g, "_")
    .replace(/[^a-z0-9_:-]/g, "")
    .slice(0, 48);
}

function normCreator(c) {
  return String(c || "")
    .trim()
    .toLowerCase()
    .replace(/^(?:x:|r34:|r34v:|reddit:|erome:|redgifs:|of:|u\/|r\/)/i, "")
    .replace(/^@/, "")
    .replace(/[^a-z0-9_.-]/g, "")
    .slice(0, 64);
}

function parseDurationSec(raw) {
  if (typeof raw === "number" && Number.isFinite(raw)) return Math.max(0, Math.round(raw));
  const s = String(raw || "").trim();
  if (!s) return 0;
  if (/^\d+(\.\d+)?$/.test(s)) return Math.round(Number(s));
  const parts = s.split(":").map((p) => Number(p));
  if (parts.some((n) => !Number.isFinite(n))) return 0;
  if (parts.length === 2) return parts[0] * 60 + parts[1];
  if (parts.length === 3) return parts[0] * 3600 + parts[1] * 60 + parts[2];
  return 0;
}

function inferMediaType(item) {
  if (item.mediaType) return item.mediaType;
  const u = String(item.videoUrl || item.url || "").toLowerCase();
  if (item.videoUrl || /\.(mp4|webm|m3u8|mov)(\?|$)/.test(u)) return "video";
  if (/\.gif(\?|$)/.test(u)) return "gif";
  return "image";
}

function normalizePoolPost(raw) {
  if (!raw || !raw.id) return null;
  const id = String(raw.id).trim();
  const url = String(raw.url || raw.videoUrl || raw.posterUrl || "").trim();
  if (!id || !url) return null;
  const tags = Array.from(
    new Set(
      (Array.isArray(raw.tags) ? raw.tags : [])
        .map(normTag)
        .filter((t) => t.length >= 2)
    )
  ).slice(0, 24);
  const styleTags = Array.from(
    new Set((Array.isArray(raw.styleTags) ? raw.styleTags : []).map(normTag).filter(Boolean))
  ).slice(0, 12);

  const post = {
    id,
    title: String(raw.title || "").trim().slice(0, 180) || "Post",
    url,
    videoUrl: raw.videoUrl ? String(raw.videoUrl).trim() : null,
    posterUrl: String(raw.posterUrl || raw.thumbUrl || url).trim(),
    thumbUrl: String(raw.thumbUrl || raw.posterUrl || url).trim(),
    width: Math.max(0, Number(raw.width) || 0),
    height: Math.max(0, Number(raw.height) || 0),
    duration: parseDurationSec(raw.duration),
    author: raw.author ? String(raw.author).trim().slice(0, 64) : null,
    subreddit: raw.subreddit ? String(raw.subreddit).trim().slice(0, 64) : null,
    source: String(raw.source || "r34").trim().toLowerCase(),
    tags,
    score: Number.isFinite(Number(raw.score)) ? Number(raw.score) : 0,
    createdAt: Number.isFinite(Number(raw.createdAt))
      ? Number(raw.createdAt)
      : Math.floor(Date.now() / 1000),
    clipVec: typeof raw.clipVec === "string" && raw.clipVec.length >= 16 ? raw.clipVec : null,
    dhash: typeof raw.dhash === "string" && raw.dhash.length === 16 ? raw.dhash : null,
    styleTags,
    mediaType: inferMediaType(raw),
  };
  return post;
}

function indexMemVec(post) {
  if (!post?.id || !post.clipVec) return;
  const vec = decodeClipVecB64(post.clipVec);
  if (!vec) return;
  if (memVecIndex.size >= MAX_MEM_VEC_INDEX && !memVecIndex.has(post.id)) {
    const oldestKey = memVecIndex.keys().next().value;
    if (oldestKey) memVecIndex.delete(oldestKey);
  }
  memVecIndex.set(post.id, {
    id: post.id,
    vec,
    dim: vec.length,
    dhash: post.dhash || null,
    source: normalizeSourceKey(post.source) || String(post.source || "").toLowerCase(),
    author: normCreator(post.author),
    tags: [...(post.tags || []), ...(post.styleTags || [])],
    createdAt: post.createdAt || 0,
  });
}

// ============================================================================
// Rolling Redis Pool Storage
// ============================================================================

export async function upsertPoolItems(redis, rawItems) {
  if (!redis || !Array.isArray(rawItems) || rawItems.length === 0) return 0;
  let stored = 0;
  const pipe = typeof redis.pipeline === "function" ? redis.pipeline() : null;

  const execCmd = (fn) => {
    if (pipe) fn(pipe);
    else fn(redis);
  };

  for (const raw of rawItems) {
    const post = normalizePoolPost(raw);
    if (!post) continue;
    stored++;
    const itemKey = `fy:pool:item:${post.id}`;
    const payload = JSON.stringify(post);
    execCmd((r) => r.set(itemKey, payload, "EX", POOL_TTL_SEC));
    execCmd((r) => r.zadd("fy:pool:recent", post.createdAt, post.id));
    execCmd((r) => r.sadd(`fy:pool:src:${post.source}`, post.id));
    execCmd((r) => r.expire(`fy:pool:src:${post.source}`, POOL_TTL_SEC));

    const allTags = new Set([...post.tags, ...post.styleTags]);
    for (const tag of allTags) {
      if (!tag) continue;
      execCmd((r) => r.sadd(`fy:pool:tag:${tag}`, post.id));
      execCmd((r) => r.expire(`fy:pool:tag:${tag}`, POOL_TTL_SEC));
    }

    const creatorKey = normCreator(post.author);
    if (creatorKey) {
      execCmd((r) => r.sadd(`fy:pool:creator:${creatorKey}`, post.id));
      execCmd((r) => r.expire(`fy:pool:creator:${creatorKey}`, POOL_TTL_SEC));
    }

    if (post.clipVec) indexMemVec(post);
  }

  if (stored > 0) {
    execCmd((r) => r.expire("fy:pool:recent", POOL_TTL_SEC));
    // Cap recent zset to MAX_RECENT_POOL
    execCmd((r) => r.zremrangebyrank("fy:pool:recent", 0, -(MAX_RECENT_POOL + 1)));
    if (pipe) {
      await pipe.exec().catch(() => {});
    }
  }
  return stored;
}

async function fetchPoolItemsByIds(redis, ids) {
  const unique = Array.from(new Set(ids.filter(Boolean)));
  if (unique.length === 0) return new Map();
  const keys = unique.map((id) => `fy:pool:item:${id}`);
  let rawValues = [];
  try {
    if (typeof redis.mget === "function") {
      rawValues = await redis.mget(...keys);
    } else {
      rawValues = await Promise.all(keys.map((k) => redis.get(k).catch(() => null)));
    }
  } catch {
    return new Map();
  }
  const out = new Map();
  for (let i = 0; i < unique.length; i++) {
    const raw = rawValues[i];
    if (!raw) continue;
    try {
      const parsed = JSON.parse(raw);
      if (parsed && parsed.id) {
        out.set(parsed.id, parsed);
        if (parsed.clipVec && !memVecIndex.has(parsed.id)) {
          indexMemVec(parsed);
        }
      }
    } catch {}
  }
  return out;
}

// ============================================================================
// Source Crawlers (Rule34, Rule34Video, Reddit, Erome, RedGIFs)
// ============================================================================

const R34_SEED_TAGS = [
  "animated", "solo_female", "hentai", "3d", "blender", "overwatch", "genshin_impact",
  "cosplay", "pov", "couple", "femboy", "big_breasts", "ass", "lingerie", "outdoor",
  "yuri", "thighhighs", "blonde_hair", "catgirl", "elf",
];

const REDDIT_SEED_SUBS = [
  "nsfw_gif", "hentai", "rule34", "cosplaygirls", "realgirls",
  "boobs", "ass", "pawg", "nsfwhardcore", "collegesluts",
];

export async function crawlRule34(tagQuery, limit, warpFetch) {
  const items = [];
  const safeLimit = clamp(Number(limit) || 20, 1, 50);
  const cleanQuery = String(tagQuery || "").trim();
  const tagsParam = cleanQuery ? encodeURIComponent(cleanQuery) : "sort:score:desc";

  // 1. Official Rule34.xxx API if credentials are configured in environment
  const r34ApiKey = String(process.env.R34_API_KEY || "").trim();
  const r34UserId = String(process.env.R34_USER_ID || "").trim();
  if (r34ApiKey && r34UserId) {
    try {
      const authUrl = `https://api.rule34.xxx/index.php?page=dapi&s=post&q=index&json=1&limit=${safeLimit}&tags=${tagsParam}&api_key=${encodeURIComponent(r34ApiKey)}&user_id=${encodeURIComponent(r34UserId)}`;
      const r = await warpFetch(authUrl, {
        headers: { "User-Agent": BOORU_APP_UA, Accept: "application/json" },
        timeoutMs: 8000,
      });
      if (r?.ok) {
        const data = await r.json();
        const arr = Array.isArray(data) ? data : Array.isArray(data?.post) ? data.post : [];
        for (const p of arr) {
          const fileUrl = String(p.file_url || "").trim();
          if (!fileUrl) continue;
          const isVid = /\.(mp4|webm)(\?|$)/i.test(fileUrl);
          const tagList = String(p.tags || "")
            .split(/\s+/)
            .map(normTag)
            .filter((t) => t.length >= 2)
            .slice(0, 18);
          const creator = p.owner || tagList.find((t) => t.startsWith("artist:"))?.slice(7) || null;
          items.push({
            id: `r34_${p.id}`,
            title: tagList.slice(0, 4).join(" ") || "Rule34",
            url: fileUrl,
            videoUrl: isVid ? fileUrl : null,
            posterUrl: p.sample_url || p.preview_url || fileUrl,
            thumbUrl: p.preview_url || p.sample_url || fileUrl,
            width: Number(p.width) || 0,
            height: Number(p.height) || 0,
            duration: isVid ? 12 : 0,
            author: creator,
            subreddit: "Rule34",
            source: "r34",
            tags: tagList,
            score: Number(p.score) || 0,
            createdAt: Number(p.change) || Math.floor(Date.now() / 1000),
            mediaType: isVid ? "video" : /\.gif(\?|$)/i.test(fileUrl) ? "gif" : "image",
          });
        }
        if (items.length > 0) return items;
      }
    } catch {}
  }

  // 2. Danbooru public JSON API (no auth required, max 2 tags per anonymous query)
  try {
    const danTagTokens = cleanQuery
      ? cleanQuery.split(/\s+/).map(normTag).filter(Boolean).slice(0, 2)
      : ["rating:explicit"];
    const danUrl = `https://danbooru.donmai.us/posts.json?limit=${safeLimit}&tags=${encodeURIComponent(danTagTokens.join(" "))}`;
    const r = await warpFetch(danUrl, {
      headers: { "User-Agent": BOORU_APP_UA, Accept: "application/json" },
      timeoutMs: 8000,
    });
    if (r?.ok) {
      const arr = await r.json();
      if (Array.isArray(arr)) {
        for (const p of arr) {
          const fileUrl = String(p.file_url || p.large_file_url || "").trim();
          if (!fileUrl || !/^https?:\/\//i.test(fileUrl)) continue;
          if (/\.zip(\?|$)/i.test(fileUrl) || String(p.file_ext || "").toLowerCase() === "zip") continue;
          const isVid = /\.(mp4|webm)(\?|$)/i.test(fileUrl);
          const rawTags = [
            p.tag_string_character,
            p.tag_string_copyright,
            p.tag_string_general,
            p.tag_string,
          ]
            .filter(Boolean)
            .join(" ");
          const tagList = Array.from(
            new Set(
              rawTags
                .split(/\s+/)
                .map(normTag)
                .filter((t) => t.length >= 2)
            )
          ).slice(0, 18);
          const artist = String(p.tag_string_artist || "").trim().split(/\s+/)[0] || null;
          const createdTs = p.created_at ? Math.floor(Date.parse(p.created_at) / 1000) : 0;
          const poster = String(p.preview_file_url || p.large_file_url || fileUrl).trim();
          items.push({
            id: `r34_db_${p.id}`,
            title: tagList.slice(0, 4).join(" ") || "Rule34",
            url: fileUrl,
            videoUrl: isVid ? fileUrl : null,
            posterUrl: poster,
            thumbUrl: String(p.preview_file_url || poster).trim(),
            width: Number(p.image_width) || 0,
            height: Number(p.image_height) || 0,
            duration: isVid ? 12 : 0,
            author: artist,
            subreddit: "Rule34",
            source: "r34",
            tags: tagList,
            score: Number(p.score) || 0,
            createdAt: Number.isFinite(createdTs) && createdTs > 0 ? createdTs : Math.floor(Date.now() / 1000),
            mediaType: isVid ? "video" : /\.gif(\?|$)/i.test(fileUrl) ? "gif" : "image",
          });
        }
        if (items.length > 0) return items;
      }
    }
  } catch {}

  // 3. Fallback booru JSON APIs (yande.re, hypnohub.net)
  const fallbackUrls = [
    {
      prefix: "yd",
      url: `https://yande.re/post.json?limit=${safeLimit}${cleanQuery ? `&tags=${encodeURIComponent(cleanQuery)}` : ""}`,
    },
    {
      prefix: "hh",
      url: `https://hypnohub.net/index.php?page=dapi&s=post&q=index&json=1&limit=${safeLimit}${cleanQuery ? `&tags=${encodeURIComponent(cleanQuery)}` : ""}`,
    },
  ];
  for (const fb of fallbackUrls) {
    try {
      const r = await warpFetch(fb.url, {
        headers: { "User-Agent": BOORU_APP_UA, Accept: "application/json" },
        timeoutMs: 8000,
      });
      if (!r?.ok) continue;
      const data = await r.json();
      const arr = Array.isArray(data) ? data : Array.isArray(data?.post) ? data.post : [];
      if (!arr.length) continue;
      for (const p of arr) {
        const fileUrl = String(p.file_url || p.sample_url || "").trim();
        if (!fileUrl || !/^https?:\/\//i.test(fileUrl)) continue;
        const isVid = /\.(mp4|webm)(\?|$)/i.test(fileUrl);
        const tagList = String(p.tags || "")
          .split(/\s+/)
          .map(normTag)
          .filter((t) => t.length >= 2)
          .slice(0, 18);
        items.push({
          id: `${fb.prefix}_${p.id}`,
          title: tagList.slice(0, 4).join(" ") || "Rule34",
          url: fileUrl,
          videoUrl: isVid ? fileUrl : null,
          posterUrl: p.sample_url || p.preview_url || fileUrl,
          thumbUrl: p.preview_url || p.sample_url || fileUrl,
          width: Number(p.width) || 0,
          height: Number(p.height) || 0,
          duration: isVid ? 12 : 0,
          author: p.author || p.owner || null,
          subreddit: "Rule34",
          source: "r34",
          tags: tagList,
          score: Number(p.score) || 0,
          createdAt: Number(p.created_at || p.change || p.created) || Math.floor(Date.now() / 1000),
          mediaType: isVid ? "video" : /\.gif(\?|$)/i.test(fileUrl) ? "gif" : "image",
        });
      }
      if (items.length > 0) break;
    } catch {}
  }
  return items;
}

async function crawlRule34Video(query, warpFetch) {
  const items = [];
  try {
    const slug = query ? encodeURIComponent(query.replace(/_/g, " ").trim()).replace(/%20/g, "-") : "";
    const targetUrl = slug
      ? `https://rule34video.com/search/${slug}/?sort_by=video_viewed&from_videos=1`
      : crawlCycle % 2 === 0
        ? "https://rule34video.com/latest-updates/1/"
        : "https://rule34video.com/most-popular/1/";
    const r = await warpFetch(targetUrl, {
      headers: { "User-Agent": CRAWL_UA, Referer: "https://rule34video.com/" },
      timeoutMs: 9000,
    });
    if (!r?.ok) return items;
    const html = await r.text();
    const seen = new Set();
    const cardRe = /<a[^>]+href="((?:https?:\/\/rule34video\.com)?\/video\/(\d+)\/[^"]+)"[^>]*>([\s\S]*?)<\/a>/gi;
    let m;
    while ((m = cardRe.exec(html)) !== null && items.length < 24) {
      const pageUrl = new URL(m[1], "https://rule34video.com").href;
      const vidId = m[2];
      if (seen.has(vidId)) continue;
      seen.add(vidId);
      const title = (m[0].match(/(?:title|alt)="([^"]+)"/i)?.[1] || "Rule34Video")
        .replace(/&amp;/g, "&")
        .replace(/&#039;/g, "'")
        .replace(/&quot;/g, '"')
        .trim();
      const inner = m[3];
      const imgM = inner.match(/data-original="([^"]+)"/i) || inner.match(/src="(https?:\/\/[^"]+)"/i);
      const durM = inner.match(/class="time"[^>]*>\s*([0-9:]+)\s*</i);
      const thumb = imgM ? new URL(imgM[1], pageUrl).href : "";
      const titleTags = title
        .toLowerCase()
        .split(/[^a-z0-9]+/)
        .filter((w) => w.length >= 3 && w.length <= 24)
        .slice(0, 8);
      if (query) titleTags.unshift(normTag(query));
      titleTags.push("animated", "video");
      items.push({
        id: `r34v_${vidId}`,
        title,
        url: pageUrl,
        videoUrl: pageUrl,
        posterUrl: thumb,
        thumbUrl: thumb,
        width: 1280,
        height: 720,
        duration: parseDurationSec(durM ? durM[1] : 20),
        author: null,
        subreddit: "Rule34Video",
        source: "r34video",
        tags: titleTags,
        score: 50,
        createdAt: Math.floor(Date.now() / 1000),
        mediaType: "video",
      });
    }
  } catch {}
  return items;
}

export async function crawlReddit(sub, warpFetch) {
  const items = [];
  const encodedSub = encodeURIComponent(sub);
  const attempts = [
    {
      url: `https://old.reddit.com/r/${encodedSub}/hot.json?limit=25&raw_json=1&include_over_18=on`,
      ua: REDDIT_APP_UA,
    },
    {
      url: `https://www.reddit.com/r/${encodedSub}/hot.json?limit=25&raw_json=1&include_over_18=on`,
      ua: REDDIT_APP_UA,
    },
    {
      url: `https://www.reddit.com/r/${encodedSub}/hot.json?limit=25&raw_json=1&include_over_18=on`,
      ua: CRAWL_UA,
    },
  ];

  let data = null;
  for (const attempt of attempts) {
    try {
      const r = await warpFetch(attempt.url, {
        headers: { "User-Agent": attempt.ua, Accept: "application/json" },
        timeoutMs: 9000,
      });
      if (!r?.ok) continue;
      const parsed = await r.json();
      if (Array.isArray(parsed?.data?.children) && parsed.data.children.length > 0) {
        data = parsed;
        break;
      }
    } catch {}
  }
  if (!data) return items;

  const children = data?.data?.children || [];
  for (const c of children) {
    const p = c?.data;
    if (!p || p.stickied || p.is_self) continue;
    const redditVid = p.secure_media?.reddit_video?.fallback_url || p.media?.reddit_video?.fallback_url || null;
    const previewImg = p.preview?.images?.[0]?.source?.url || p.thumbnail || "";
    const rawUrl = String(p.url_overridden_by_dest || p.url || "").trim();

    // Skip redgifs.com watch-page links without a direct MP4 videoUrl (crawlRedgifs supplies direct MP4s)
    if (/redgifs\.com/i.test(rawUrl) && !redditVid && !/\.(mp4|webm)(\?|$)/i.test(rawUrl)) {
      continue;
    }

    const resolvedUrl = /\.gifv(\?|$)/i.test(rawUrl)
      ? rawUrl.replace(/\.gifv(\?.*)?$/i, ".mp4$1")
      : rawUrl;
    const isImg = /\.(jpg|jpeg|png|webp|gif)(\?|$)/i.test(resolvedUrl);
    const videoUrl = redditVid || (/\.(mp4|webm)(\?|$)/i.test(resolvedUrl) ? resolvedUrl : null);
    if (!isImg && !videoUrl) continue;

    const poster = previewImg.startsWith("http") ? previewImg : isImg ? resolvedUrl : "";
    if (!poster && !videoUrl) continue;
    const tags = [
      normTag(p.subreddit || sub),
      ...(p.link_flair_text ? [normTag(p.link_flair_text)] : []),
    ].filter(Boolean);
    items.push({
      id: `rd_${p.id}`,
      title: String(p.title || "").trim().slice(0, 160),
      url: videoUrl || resolvedUrl,
      videoUrl,
      posterUrl: poster || resolvedUrl,
      thumbUrl: poster || resolvedUrl,
      width: Number(p.preview?.images?.[0]?.source?.width) || 0,
      height: Number(p.preview?.images?.[0]?.source?.height) || 0,
      duration: Number(p.secure_media?.reddit_video?.duration) || (videoUrl ? 12 : 0),
      author: p.author && p.author !== "[deleted]" ? p.author : null,
      subreddit: p.subreddit || sub,
      source: "reddit",
      tags,
      score: Number(p.score) || 0,
      createdAt: Number(p.created_utc) || Math.floor(Date.now() / 1000),
      mediaType: videoUrl ? "video" : /\.gif(\?|$)/i.test(resolvedUrl) ? "gif" : "image",
    });
  }
  return items;
}

async function crawlErome(query, warpFetch, parseEromeHtmlToPosts) {
  const items = [];
  if (typeof parseEromeHtmlToPosts !== "function") return items;
  try {
    const url = query
      ? `https://www.erome.com/search?q=${encodeURIComponent(query)}&page=1`
      : crawlCycle % 2 === 0
        ? "https://www.erome.com/explore?page=1"
        : "https://www.erome.com/explore/new?page=1";
    let html = "";
    try {
      const r = await fetch(url, {
        headers: { "User-Agent": CRAWL_UA, Referer: "https://www.erome.com/" },
        signal: AbortSignal.timeout(8000),
      });
      if (r.ok) html = await r.text();
    } catch {}
    if (!html) {
      const rw = await warpFetch(url, {
        headers: { "User-Agent": CRAWL_UA, Referer: "https://www.erome.com/" },
        timeoutMs: 8000,
      });
      if (rw?.ok) html = await rw.text();
    }
    if (!html) return items;
    const parsed = await parseEromeHtmlToPosts(html);
    for (const p of parsed) {
      const titleTags = String(p.title || "")
        .toLowerCase()
        .split(/[^a-z0-9]+/)
        .filter((w) => w.length >= 3 && w.length <= 24)
        .slice(0, 6);
      if (query) titleTags.unshift(normTag(query));
      items.push({
        id: p.id,
        title: p.title,
        url: p.sourceUrl,
        videoUrl: null,
        posterUrl: p.posterUrl,
        thumbUrl: p.posterUrl,
        width: 720,
        height: 1280,
        duration: 20,
        author: p.author || null,
        subreddit: "Erome",
        source: "erome",
        tags: titleTags,
        score: 40,
        createdAt: Math.floor(Date.now() / 1000),
        mediaType: "carousel",
      });
    }
  } catch {}
  return items;
}

export async function crawlRedgifs(query, redis, warpFetch) {
  const items = [];
  async function getToken(forceRefresh = false) {
    let token = forceRefresh ? null : await redis?.get?.("redgifs:token:v1").catch(() => null);
    if (!token) {
      const tr = await warpFetch("https://api.redgifs.com/v2/auth/temporary", {
        headers: { "User-Agent": CRAWL_UA },
        timeoutMs: 7000,
      });
      if (tr?.ok) {
        const td = await tr.json();
        token = td?.token || null;
        if (token && redis?.set) {
          await redis.set("redgifs:token:v1", token, "EX", 1800).catch(() => {});
        }
      }
    }
    return token;
  }

  try {
    let token = await getToken(false);
    if (!token) return items;

    const cleanQuery = String(query || "").trim();
    const endpoints = cleanQuery
      ? [`https://api.redgifs.com/v2/gifs/search?search_text=${encodeURIComponent(cleanQuery)}&order=trending&count=20`]
      : [
          "https://api.redgifs.com/v2/feeds/trending/popular?count=24",
          "https://api.redgifs.com/v2/gifs/search?search_text=trending&order=trending&count=24",
        ];

    for (const endpoint of endpoints) {
      let gr = await warpFetch(endpoint, {
        headers: {
          "User-Agent": CRAWL_UA,
          Authorization: `Bearer ${token}`,
          Referer: "https://www.redgifs.com/",
        },
        timeoutMs: 8000,
      });
      if (gr?.status === 401) {
        token = await getToken(true);
        if (!token) return items;
        gr = await warpFetch(endpoint, {
          headers: {
            "User-Agent": CRAWL_UA,
            Authorization: `Bearer ${token}`,
            Referer: "https://www.redgifs.com/",
          },
          timeoutMs: 8000,
        });
      }
      if (!gr?.ok) continue;
      const gd = await gr.json();
      const gifs = Array.isArray(gd?.gifs) ? gd.gifs : [];
      for (const g of gifs) {
        const hd = String(g?.urls?.hd || g?.urls?.sd || "").trim();
        if (!hd || !/^https?:\/\//i.test(hd)) continue;
        const poster = String(g?.urls?.poster || g?.urls?.thumbnail || "").trim();
        const thumb = String(g?.urls?.thumbnail || poster).trim();
        items.push({
          id: `rg_${g.id}`,
          title: (Array.isArray(g.tags) ? g.tags.slice(0, 4).join(" ") : "") || "RedGIFs",
          url: hd,
          videoUrl: hd,
          posterUrl: poster || hd,
          thumbUrl: thumb || poster || hd,
          width: Number(g.width) || 720,
          height: Number(g.height) || 1280,
          duration: Math.round(Number(g.duration) || 10),
          author: g.userName || null,
          subreddit: "RedGIFs",
          source: "redgifs",
          tags: Array.isArray(g.tags) ? g.tags.map(normTag).filter(Boolean).slice(0, 14) : [],
          score: Number(g.likes) || Number(g.views) || 0,
          createdAt: Number(g.createDate) || Math.floor(Date.now() / 1000),
          mediaType: "video",
        });
      }
      if (items.length > 0) break;
    }
  } catch {}
  return items;
}

// ============================================================================
// Asynchronous Background CLIP Enrichment (never blocks /vps/foryou/v2)
// ============================================================================

function enqueueEnrichment(items, redis, deps) {
  if (!deps?.extractClipEmbeddingAndStyle || !deps?.isSafePublicUrl) return;
  for (const item of items) {
    if (!item?.id || !item.thumbUrl || item.clipVec) continue;
    if (enrichQueue.length >= 120) break;
    enrichQueue.push(item);
  }
  if (!enrichActive) {
    drainEnrichQueue(redis, deps).catch(() => {});
  }
}

async function drainEnrichQueue(redis, deps) {
  if (enrichActive) return;
  enrichActive = true;
  try {
    const CONCURRENCY = 3;
    async function worker() {
      while (enrichQueue.length > 0) {
        const item = enrichQueue.shift();
        if (!item?.id || !item.thumbUrl) continue;
        try {
          const emb = await deps.extractClipEmbeddingAndStyle(item.thumbUrl, redis, deps.isSafePublicUrl);
          if (emb && (emb.clipVec || emb.dhash)) {
            const enriched = {
              ...item,
              clipVec: emb.clipVec || item.clipVec || null,
              dhash: emb.dhash || item.dhash || null,
              styleTags: Array.from(new Set([...(item.styleTags || []), ...(emb.styleTags || [])])),
            };
            await upsertPoolItems(redis, [enriched]);
          }
        } catch {}
      }
    }
    await Promise.all(Array.from({ length: CONCURRENCY }, () => worker()));
  } finally {
    enrichActive = false;
  }
}

// ============================================================================
// Background Pool Crawler (every 8 min) + On-Demand Tag Scrape
// ============================================================================

async function runPoolCrawlCycle(redis, deps) {
  if (crawlerRunning || !redis || !deps?.warpFetch) return;
  crawlerRunning = true;
  try {
    const r34Tag = R34_SEED_TAGS[crawlCycle % R34_SEED_TAGS.length];
    const subA = REDDIT_SEED_SUBS[(crawlCycle * 2) % REDDIT_SEED_SUBS.length];
    const subB = REDDIT_SEED_SUBS[(crawlCycle * 2 + 1) % REDDIT_SEED_SUBS.length];
    crawlCycle++;

    const settled = await Promise.allSettled([
      crawlRule34(r34Tag, 25, deps.warpFetch),
      crawlRule34("", 20, deps.warpFetch),
      crawlRule34Video("", deps.warpFetch),
      crawlReddit(subA, deps.warpFetch),
      crawlReddit(subB, deps.warpFetch),
      crawlErome("", deps.warpFetch, deps.parseEromeHtmlToPosts),
      crawlRedgifs("", redis, deps.warpFetch),
    ]);

    const all = [];
    for (const r of settled) {
      if (r.status === "fulfilled" && Array.isArray(r.value)) {
        all.push(...r.value);
      }
    }
    if (all.length > 0) {
      const stored = await upsertPoolItems(redis, all);
      lastCrawlAt = Math.floor(Date.now() / 1000);
      lastCrawlCount = stored;
      enqueueEnrichment(all.slice(0, 24), redis, deps);
    }
  } catch {
  } finally {
    crawlerRunning = false;
  }
}

export function startForYouPoolCrawler(redis, deps) {
  if (crawlerTimer) return;
  runPoolCrawlCycle(redis, deps).catch(() => {});
  crawlerTimer = setInterval(() => {
    runPoolCrawlCycle(redis, deps).catch(() => {});
  }, CRAWL_INTERVAL_MS);
  if (typeof crawlerTimer.unref === "function") crawlerTimer.unref();
}

function triggerBackgroundTagScrape(tag, redis, deps) {
  const clean = normTag(tag);
  if (!clean || !redis || !deps?.warpFetch) return;
  const lockKey = `fy:scrape:lock:${clean}`;
  (async () => {
    try {
      const exists = await redis.get(lockKey).catch(() => null);
      if (exists) return;
      await redis.set(lockKey, "1", "EX", TAG_SCRAPE_LOCK_SEC).catch(() => {});
      const settled = await Promise.allSettled([
        crawlRule34(clean, 20, deps.warpFetch),
        crawlRule34Video(clean, deps.warpFetch),
        crawlRedgifs(clean, redis, deps.warpFetch),
      ]);
      const found = [];
      for (const r of settled) {
        if (r.status === "fulfilled" && Array.isArray(r.value)) found.push(...r.value);
      }
      if (found.length > 0) {
        await upsertPoolItems(redis, found);
        enqueueEnrichment(found.slice(0, 12), redis, deps);
      }
    } catch {}
  })();
}

// ============================================================================
// 6-Channel Personal Retrieval: POST /vps/foryou/v2
// ============================================================================

function parseWeightedPairs(raw) {
  if (!Array.isArray(raw)) return [];
  const out = [];
  for (const entry of raw) {
    if (Array.isArray(entry) && entry.length >= 1) {
      const k = normTag(entry[0]);
      const w = Number(entry[1]);
      if (k) out.push([k, Number.isFinite(w) ? Math.max(0.05, w) : 0.5]);
    } else if (typeof entry === "string") {
      const k = normTag(entry);
      if (k) out.push([k, 0.5]);
    }
  }
  return out.sort((a, b) => b[1] - a[1]);
}

function computeTagVectorCosine(pairsA, pairsB) {
  if (!pairsA.length || !pairsB.length) return 1.0;
  const mapA = new Map(pairsA);
  const mapB = new Map(pairsB);
  let dot = 0;
  let normA = 0;
  let normB = 0;
  for (const [k, v] of mapA) {
    normA += v * v;
    if (mapB.has(k)) dot += v * mapB.get(k);
  }
  for (const [, v] of mapB) normB += v * v;
  if (normA === 0 || normB === 0) return 1.0;
  return dot / (Math.sqrt(normA) * Math.sqrt(normB));
}

function clamp(v, lo, hi) {
  return Math.max(lo, Math.min(hi, v));
}

async function sampleSetMembers(redis, key, count) {
  try {
    if (typeof redis.srandmember === "function") {
      const res = await redis.srandmember(key, count);
      return Array.isArray(res) ? res : res ? [res] : [];
    }
    if (typeof redis.smembers === "function") {
      const all = await redis.smembers(key);
      return Array.isArray(all) ? all.slice(0, count) : [];
    }
  } catch {}
  return [];
}

export async function handleForYouV2(body, redis, deps = {}) {
  const startedAt = Date.now();
  const deadline = startedAt + RETRIEVAL_BUDGET_MS;

  const limit = clamp(Number(body?.limit) || 72, 20, 100);
  const algoCfg = body?.algoConfig && typeof body.algoConfig === "object" ? body.algoConfig : {};

  // Strict Source Allowlist: parse body.sources before cache or retrieval
  const hasSourcesParam =
    body?.sources !== null &&
    body?.sources !== undefined &&
    typeof body?.sources === "object" &&
    !Array.isArray(body?.sources);
  const sourcesMap = hasSourcesParam ? body.sources : {};
  const enabledSourceWeights = new Map();
  if (hasSourcesParam) {
    for (const [rawKey, rawWeight] of Object.entries(sourcesMap)) {
      const w = Number(rawWeight);
      if (!Number.isFinite(w) || w <= 0) continue;
      const canonical = normalizeSourceKey(rawKey);
      if (!canonical) continue;
      enabledSourceWeights.set(canonical, Math.max(enabledSourceWeights.get(canonical) || 0, w));
    }
  }
  const allowedSourcesSet = hasSourcesParam
    ? new Set(enabledSourceWeights.keys())
    : new Set(ALL_VPS_SOURCES);

  if (hasSourcesParam && allowedSourcesSet.size === 0) {
    let poolSize = memVecIndex.size;
    try {
      if (typeof redis?.zcard === "function") {
        poolSize = Math.max(poolSize, Number(await redis.zcard("fy:pool:recent")) || 0);
      }
    } catch {}
    return {
      ok: true,
      posts: [],
      meta: {
        poolSize,
        channels: {},
        elapsedMs: Date.now() - startedAt,
      },
    };
  }

  const activeSources = hasSourcesParam
    ? Array.from(enabledSourceWeights.entries())
        .sort((a, b) => b[1] - a[1])
        .map(([k]) => k)
    : [...ALL_VPS_SOURCES];
  const sortedEnabledSources = Array.from(allowedSourcesSet).sort();

  // 90s digest cache (anonymous hash, no user ID; hashes FULL seenBloom + sorted enabled sources)
  const useCache = !body?.noCache && redis && typeof redis.get === "function";
  let digestCacheKey = null;
  if (useCache) {
    const hash = crypto
      .createHash("sha256")
      .update(JSON.stringify({
        tags: body?.tags || [],
        session: body?.session || [],
        creators: body?.creators || [],
        sources: sourcesMap,
        enabledSources: sortedEnabledSources,
        avoid: body?.avoid || [],
        seenBloom: typeof body?.seenBloom === "string" ? body.seenBloom : "",
        centroids: Array.isArray(body?.centroids) ? body.centroids.slice(0, 6) : [],
        limit,
      }))
      .digest("hex")
      .slice(0, 24);
    digestCacheKey = `fy:digest:v2:${hash}`;
    const cached = await redis.get(digestCacheKey).catch(() => null);
    if (cached) {
      try {
        const parsed = JSON.parse(cached);
        if (parsed?.ok && Array.isArray(parsed.posts)) {
          parsed.meta = { ...(parsed.meta || {}), cacheHit: true, elapsedMs: Date.now() - startedAt };
          return parsed;
        }
      } catch {}
    }
  }

  const coreTags = parseWeightedPairs(body?.tags).slice(0, 12);
  const sessionTags = parseWeightedPairs(body?.session).slice(0, 8);
  const creators = Array.from(
    new Set((Array.isArray(body?.creators) ? body.creators : []).map(normCreator).filter(Boolean))
  ).slice(0, 15);
  const avoidRaw = Array.isArray(body?.avoid) ? body.avoid : [];
  const avoidTags = new Set(avoidRaw.map(normTag).filter(Boolean));
  const avoidCreators = new Set(avoidRaw.map(normCreator).filter(Boolean));
  const seenFilter = bloomDecode(body?.seenBloom);

  const centroids = (Array.isArray(body?.centroids) ? body.centroids : [])
    .slice(0, 6)
    .map(decodeClipVecB64)
    .filter(Boolean);

  // Mood shift detection: cosine between session vector and long-term vector < 0.55
  const moodCosine = sessionTags.length >= 1 && coreTags.length >= 1
    ? computeTagVectorCosine(sessionTags, coreTags)
    : 1.0;
  const moodShift = sessionTags.length >= 1 && moodCosine < 0.55;

  // Channel shares (adaptive to mood shift & algoConfig)
  const expShare = clamp(Number(algoCfg.explorationRate) || 0.12, 0.08, 0.18);
  const freshShare = 0.08;
  let sessionShare = moodShift ? 0.45 : 0.25;
  let coreShare = moodShift ? 0.15 : 0.25;
  let creatorShare = creators.length > 0 ? (moodShift ? 0.10 : 0.15) : 0;
  let visualShare = centroids.length > 0 ? (moodShift ? 0.10 : 0.15) : 0;

  if (sessionTags.length === 0) {
    coreShare += sessionShare;
    sessionShare = 0;
  }
  if (creatorShare === 0) {
    coreShare += 0.10;
    visualShare += centroids.length > 0 ? 0.05 : 0;
  }
  if (visualShare === 0) {
    coreShare += 0.10;
    sessionShare += sessionTags.length > 0 ? 0.05 : 0;
  }

  // Normalize non-explore/non-fresh shares to fit (1 - expShare - freshShare)
  const remainBudget = Math.max(0.5, 1 - expShare - freshShare);
  const activeSum = sessionShare + coreShare + creatorShare + visualShare || 1;
  const quotas = {
    session: Math.round(limit * (sessionShare / activeSum) * remainBudget),
    core: Math.round(limit * (coreShare / activeSum) * remainBudget),
    creators: Math.round(limit * (creatorShare / activeSum) * remainBudget),
    visual: Math.round(limit * (visualShare / activeSum) * remainBudget),
    explore: Math.max(1, Math.round(limit * expShare)),
    fresh: Math.max(1, Math.round(limit * freshShare)),
  };

  const topCoreSet = new Set(coreTags.slice(0, 6).map(([t]) => t));
  const topSessionSet = new Set(sessionTags.slice(0, 5).map(([t]) => t));

  // Execute all 6 channels in parallel within soft 700ms budget
  const channelFetches = {
    // Channel A: Session Mood
    session: (async () => {
      if (quotas.session <= 0 || sessionTags.length === 0) return [];
      const perTag = Math.max(8, Math.ceil((quotas.session * 3) / sessionTags.length));
      const sets = await Promise.all(
        sessionTags.map(([t]) => sampleSetMembers(redis, `fy:pool:tag:${t}`, perTag))
      );
      if (sets[0] && sets[0].length < 3 && sessionTags[0]) {
        triggerBackgroundTagScrape(sessionTags[0][0], redis, deps);
      }
      return sets.flat();
    })(),

    // Channel B: Core Taste
    core: (async () => {
      if (quotas.core <= 0 || coreTags.length === 0) return [];
      const perTag = Math.max(6, Math.ceil((quotas.core * 3) / coreTags.length));
      const sets = await Promise.all(
        coreTags.slice(0, 8).map(([t]) => sampleSetMembers(redis, `fy:pool:tag:${t}`, perTag))
      );
      if (sets[0] && sets[0].length < 3 && coreTags[0]) {
        triggerBackgroundTagScrape(coreTags[0][0], redis, deps);
      }
      return sets.flat();
    })(),

    // Channel C: Creators You Like
    creators: (async () => {
      if (quotas.creators <= 0 || creators.length === 0) return [];
      const perCreator = Math.max(6, Math.ceil((quotas.creators * 3) / creators.length));
      const sets = await Promise.all(
        creators.map((c) => sampleSetMembers(redis, `fy:pool:creator:${c}`, perCreator))
      );
      return sets.flat();
    })(),

    // Channel D: Visual CLIP Neighbors (in-memory vector index, <10ms)
    visual: (async () => {
      if (quotas.visual <= 0 || centroids.length === 0 || memVecIndex.size === 0) return [];
      const scored = [];
      for (const entry of memVecIndex.values()) {
        const entrySrc = normalizeSourceKey(entry.source);
        if (!entrySrc || !allowedSourcesSet.has(entrySrc)) continue;
        if (seenFilter && bloomHas(seenFilter, entry.id)) continue;
        if (entry.author && avoidCreators.has(entry.author)) continue;
        if (entry.tags.some((t) => avoidTags.has(t))) continue;
        let bestSim = -1;
        for (const c of centroids) {
          if (!c || !entry.vec || c.length !== entry.vec.length) continue;
          const sim = cosineSimilarityInt8(entry.vec, c);
          if (sim > bestSim) bestSim = sim;
        }
        if (bestSim > 0.15) {
          scored.push({ id: entry.id, sim: bestSim });
        }
      }
      scored.sort((a, b) => b.sim - a.sim);
      return scored.slice(0, quotas.visual * 3).map((x) => x.id);
    })(),

    // Channel E: Adjacent Exploration (outside top core/session tags)
    explore: (async () => {
      const perSrc = Math.max(8, Math.ceil((quotas.explore * 4) / activeSources.length));
      const sets = await Promise.all(
        activeSources.map((src) => sampleSetMembers(redis, `fy:pool:src:${src}`, perSrc))
      );
      return sets.flat();
    })(),

    // Channel F: Fresh & Hot (pulls per-source sets for enabled sources + global recent so single-source filters never starve)
    fresh: (async () => {
      try {
        const out = [];
        const perSrc = Math.max(12, Math.ceil((limit * 2) / Math.max(1, activeSources.length)));
        const srcLists = await Promise.all(
          activeSources.map((src) => sampleSetMembers(redis, `fy:pool:src:${src}`, perSrc))
        );
        for (const list of srcLists) out.push(...list);
        if (typeof redis.zrevrange === "function") {
          const recent = await redis.zrevrange("fy:pool:recent", 0, Math.max(60, limit * 2));
          out.push(...recent);
        }
        return out;
      } catch {}
      return [];
    })(),
  };

  const budgetPromise = new Promise((resolve) =>
    setTimeout(() => resolve("timeout"), Math.max(50, deadline - Date.now()))
  );

  const channelNames = ["session", "core", "creators", "visual", "explore", "fresh"];
  const channelIds = { session: [], core: [], creators: [], visual: [], explore: [], fresh: [] };

  await Promise.race([
    Promise.all(
      channelNames.map(async (name) => {
        try {
          const res = await channelFetches[name];
          if (Array.isArray(res)) channelIds[name] = res;
        } catch {}
      })
    ),
    budgetPromise,
  ]);

  // Hydrate all candidate IDs from Redis in a single MGET
  const allCandidateIds = channelNames.flatMap((n) => channelIds[n]);
  const itemMap = await fetchPoolItemsByIds(redis, allCandidateIds);

  // Filter + Cross-Source Dedupe (dHash Hamming <= 7, CLIP cosine >= 0.97)
  const acceptedIds = new Set();
  const acceptedDHashes = [];
  const acceptedVecs = [];
  const finalPosts = [];
  const channelCounts = { session: 0, core: 0, creators: 0, visual: 0, explore: 0, fresh: 0 };

  function isAllowedAndUnique(post, requireNovelty = false) {
    if (!post || !post.id) return false;
    const postSrc = normalizeSourceKey(post.source);
    if (!postSrc || !allowedSourcesSet.has(postSrc)) return false;
    if (acceptedIds.has(post.id)) return false;

    // Bloom filter check on ID and normalized media URL
    if (seenFilter) {
      if (bloomHas(seenFilter, post.id)) return false;
      const mediaKey = post.videoUrl || post.url;
      if (mediaKey && bloomHas(seenFilter, mediaKey)) return false;
    }

    // Avoid creators / tags
    const creatorKey = normCreator(post.author);
    if (creatorKey && avoidCreators.has(creatorKey)) return false;
    const allPostTags = [...(post.tags || []), ...(post.styleTags || [])];
    for (const t of allPostTags) {
      if (avoidTags.has(t)) return false;
    }

    // For exploration channel, prefer posts outside user's core/session tags
    if (requireNovelty && (topCoreSet.size > 0 || topSessionSet.size > 0)) {
      const overlapsKnown = allPostTags.some((t) => topCoreSet.has(t) || topSessionSet.has(t));
      if (overlapsKnown) return false;
    }

    // Cross-source perceptual dHash duplicate check (Hamming <= 7)
    if (post.dhash) {
      for (const prevHash of acceptedDHashes) {
        if (hammingDistanceHex64(post.dhash, prevHash) <= 7) return false;
      }
    }

    // Cross-source CLIP embedding duplicate check (cosine >= 0.97)
    let vec = null;
    if (post.clipVec) {
      vec = decodeClipVecB64(post.clipVec);
      if (vec) {
        for (const prevVec of acceptedVecs) {
          if (prevVec.length === vec.length && cosineSimilarityInt8(vec, prevVec) >= 0.97) {
            return false;
          }
        }
      }
    }

    acceptedIds.add(post.id);
    if (post.dhash) acceptedDHashes.push(post.dhash);
    if (vec) acceptedVecs.push(vec);
    return true;
  }

  // Fill each channel up to its quota in priority order
  const pickOrder = moodShift
    ? ["session", "creators", "visual", "core", "explore", "fresh"]
    : ["session", "core", "creators", "visual", "explore", "fresh"];

  for (const ch of pickOrder) {
    const target = quotas[ch] || 0;
    if (target <= 0) continue;
    const ids = channelIds[ch] || [];
    for (const id of ids) {
      if (channelCounts[ch] >= target || finalPosts.length >= limit) break;
      const post = itemMap.get(id);
      if (!post) continue;
      if (!isAllowedAndUnique(post, ch === "explore")) continue;
      finalPosts.push({ ...post, channel: ch });
      channelCounts[ch]++;
    }
  }

  // If explore was too strict with novelty filter, allow relaxed explore picks up to explore quota
  if (channelCounts.explore < quotas.explore && finalPosts.length < limit) {
    for (const id of channelIds.explore || []) {
      if (channelCounts.explore >= quotas.explore || finalPosts.length >= limit) break;
      const post = itemMap.get(id);
      if (!post) continue;
      if (!isAllowedAndUnique(post, false)) continue;
      finalPosts.push({ ...post, channel: "explore" });
      channelCounts.explore++;
    }
  }

  // Backfill remaining slots from fresh/recent pool so we never under-deliver
  if (finalPosts.length < limit) {
    for (const id of channelIds.fresh || []) {
      if (finalPosts.length >= limit) break;
      const post = itemMap.get(id);
      if (!post) continue;
      if (!isAllowedAndUnique(post, false)) continue;
      finalPosts.push({ ...post, channel: "fresh" });
      channelCounts.fresh++;
    }
  }

  let poolSize = memVecIndex.size;
  try {
    if (typeof redis.zcard === "function") {
      poolSize = Math.max(poolSize, Number(await redis.zcard("fy:pool:recent")) || 0);
    }
  } catch {}

  const response = {
    ok: true,
    posts: finalPosts,
    meta: {
      poolSize,
      channels: channelCounts,
      moodShift,
      moodCosine: Number(moodCosine.toFixed(3)),
      elapsedMs: Date.now() - startedAt,
    },
  };

  if (useCache && digestCacheKey && finalPosts.length > 0) {
    await redis.set(digestCacheKey, JSON.stringify(response), "EX", DIGEST_CACHE_TTL_SEC).catch(() => {});
  }

  return response;
}

export async function getForYouPoolStats(redis) {
  let poolSize = 0;
  const bySource = {};
  try {
    if (typeof redis?.zcard === "function") {
      poolSize = Number(await redis.zcard("fy:pool:recent")) || 0;
    }
    for (const src of ["r34", "r34video", "reddit", "erome", "redgifs"]) {
      if (typeof redis?.scard === "function") {
        bySource[src] = Number(await redis.scard(`fy:pool:src:${src}`)) || 0;
      }
    }
  } catch {}
  return {
    ok: true,
    poolSize,
    memVecIndexSize: memVecIndex.size,
    bySource,
    crawlerRunning,
    lastCrawlAt,
    lastCrawlCount,
    enrichQueueLength: enrichQueue.length,
    bloomBytes: BLOOM_BYTES,
    bloomBits: BLOOM_BITS,
  };
}
