// Multi-Source Art / Doujinshi Engine + Smart Auto-Adapter for FeedFap (VPS)
// Built-in Sources: nhentai (nhentai.xxx), E-Hentai (e-hentai.org), Hitomi (hitomi.la), HentaiFox (hentaifox.com), ASMHentai (asmhentai.com)
// Dynamic Sources: Admin-added via Telegram /source <url> (persisted in custom_art_sources.json)

import fs from "node:fs";
import fsp from "node:fs/promises";
import path from "node:path";
import * as cheerio from "cheerio";

const WORKER_BASE = "https://tinytiny-license.aokifrlol.workers.dev";
const ART_UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";
const CUSTOM_SOURCES_PATH = process.env.ART_CUSTOM_SOURCES_PATH || "/opt/tinytiny-vps/custom_art_sources.json";

function proxyImg(urlStr, referer = "") {
  if (!urlStr) return "";
  if (urlStr.startsWith(`${WORKER_BASE}/v1/media/proxy`)) return urlStr;
  let u = `${WORKER_BASE}/v1/media/proxy?url=${encodeURIComponent(urlStr)}`;
  if (referer) u += `&referer=${encodeURIComponent(referer)}`;
  return u;
}

function decodeHtml(s) {
  return String(s || "")
    .replace(/&amp;/g, "&")
    .replace(/&lt;/g, "<")
    .replace(/&gt;/g, ">")
    .replace(/&quot;/g, '"')
    .replace(/&#039;/g, "'")
    .replace(/&#x27;/g, "'")
    .replace(/&#39;/g, "'")
    .replace(/&#8211;/g, "-")
    .replace(/&#8217;/g, "'")
    .replace(/&nbsp;/g, " ")
    .replace(/\s+/g, " ")
    .trim();
}

function resolveUrl(raw, baseUrl) {
  if (!raw) return "";
  const cleaned = String(raw).trim().replace(/\\\//g, "/");
  if (!cleaned || cleaned.startsWith("data:") || cleaned.startsWith("javascript:")) return "";
  try {
    return new URL(cleaned.startsWith("//") ? `https:${cleaned}` : cleaned, baseUrl).href;
  } catch {
    return "";
  }
}

export const BUILTIN_ART_SOURCES = [
  {
    id: "nhentai",
    name: "nhentai",
    version: "v17",
    languages: ["All", "en", "ja", "zh"],
    rating: "18+",
    accentHex: "#ED2553",
    badge: "NH",
    subtitle: "Multi-Language · Doujinshi",
    builtin: true,
  },
  {
    id: "ehentai",
    name: "E-Hentai",
    version: "v2",
    languages: ["All", "en", "ja", "zh"],
    rating: "18+",
    accentHex: "#B91C1C",
    badge: "E-H",
    subtitle: "Multi-Language · Galleries",
    builtin: true,
  },
  {
    id: "hitomi",
    name: "Hitomi",
    version: "v2",
    languages: ["All", "en", "ja", "zh"],
    rating: "18+",
    accentHex: "#4F46E5",
    badge: "H",
    subtitle: "Multi-Language · HD Doujinshi",
    builtin: true,
  },
  {
    id: "hentaifox",
    name: "HentaiFox",
    version: "v3",
    languages: ["All", "en", "ja"],
    rating: "18+",
    accentHex: "#EA580C",
    badge: "HF",
    subtitle: "English & JP · Fast CDN",
    builtin: true,
  },
  {
    id: "asmhentai",
    name: "ASMHentai",
    version: "v2",
    languages: ["All", "en", "ja"],
    rating: "18+",
    accentHex: "#0EA5E9",
    badge: "ASM",
    subtitle: "Multi-Language · High-Res",
    builtin: true,
  },
];

// Keep backward-compatible export name
export const ART_SOURCES_CATALOG = BUILTIN_ART_SOURCES;

// ============================================================================
// CUSTOM SOURCES PERSISTENCE
// ============================================================================
let customStoreCache = null;

function defaultCustomStore() {
  return { custom: [], disabledBuiltins: [] };
}

function loadCustomStoreSync() {
  if (customStoreCache) return customStoreCache;
  try {
    if (fs.existsSync(CUSTOM_SOURCES_PATH)) {
      const parsed = JSON.parse(fs.readFileSync(CUSTOM_SOURCES_PATH, "utf8"));
      if (parsed && typeof parsed === "object") {
        customStoreCache = {
          custom: Array.isArray(parsed.custom) ? parsed.custom : [],
          disabledBuiltins: Array.isArray(parsed.disabledBuiltins) ? parsed.disabledBuiltins : [],
        };
        return customStoreCache;
      }
    }
  } catch {}
  customStoreCache = defaultCustomStore();
  return customStoreCache;
}

async function saveCustomStore(store) {
  customStoreCache = store;
  try {
    await fsp.mkdir(path.dirname(CUSTOM_SOURCES_PATH), { recursive: true });
    await fsp.writeFile(CUSTOM_SOURCES_PATH, JSON.stringify(store, null, 2), "utf8");
  } catch (e) {
    console.error("[art-engine] Failed to persist custom sources:", e?.message || e);
  }
}

export function getArtSourcesCatalog(includeDisabled = false) {
  const store = loadCustomStoreSync();
  const disabledSet = new Set(store.disabledBuiltins || []);
  const builtins = BUILTIN_ART_SOURCES
    .filter((s) => includeDisabled || !disabledSet.has(s.id))
    .map((s) => ({ ...s, enabled: !disabledSet.has(s.id), builtin: true }));
  const customs = (store.custom || [])
    .filter((c) => includeDisabled || c.enabled !== false)
    .map((c) => ({
      id: c.id,
      name: c.name,
      version: c.version || "v1",
      languages: c.languages || ["All", "en"],
      rating: "18+",
      accentHex: c.accentHex || "#E11D48",
      badge: c.badge || c.name.slice(0, 2).toUpperCase(),
      subtitle: c.subtitle || `${c.host} · Auto`,
      iconUrl: c.iconUrl || "",
      baseUrl: c.baseUrl,
      engine: c.engine,
      enabled: c.enabled !== false,
      builtin: false,
    }));
  return [...builtins, ...customs];
}

function findCustomSource(sourceId) {
  const store = loadCustomStoreSync();
  return (store.custom || []).find((c) => c.id === sourceId) || null;
}

async function fastFetchText(url, headers = {}, warpFetch = null, timeoutMs = 11000) {
  const h = { "User-Agent": ART_UA, "Accept-Language": "en-US,en;q=0.9", ...headers };
  try {
    const r = await fetch(url, { headers: h, signal: AbortSignal.timeout(timeoutMs), redirect: "follow" });
    if (r.ok) return await r.text();
  } catch {}
  if (typeof warpFetch === "function") {
    try {
      const r2 = await warpFetch(url, { headers: h, timeoutMs });
      if (r2 && r2.ok) return await r2.text();
    } catch {}
  }
  return null;
}

async function fastFetchBuffer(url, headers = {}, timeoutMs = 10000) {
  const h = { "User-Agent": ART_UA, ...headers };
  try {
    const r = await fetch(url, { headers: h, signal: AbortSignal.timeout(timeoutMs), redirect: "follow" });
    if (r.ok) return Buffer.from(await r.arrayBuffer());
  } catch {}
  return null;
}

// ============================================================================
// 1. NHENTAI (nhentai.xxx — 200 OK direct from VPS, identical catalog to nhentai.net)
// ============================================================================
function parseNhentaiCards(html) {
  const out = [];
  const seen = new Set();
  const blocks = html.split(/class=['"]gallery_item['"]/i).slice(1);
  for (const blk of blocks) {
    const idM = blk.match(/href=['"]\/g\/(\d+)\//i);
    if (!idM) continue;
    const id = idM[1];
    if (seen.has(id)) continue;
    seen.add(id);
    const imgM = blk.match(/data-src=['"]((?:https?:)?\/\/[^'"]+)['"]/i) || blk.match(/src=['"]((?:https?:)?\/\/[^'"]+\.(?:jpg|jpeg|png|webp)[^'"]*)['"]/i);
    const titleM = blk.match(/class=['"]caption['"][^>]*>([\s\S]*?)<\/div>/i) || blk.match(/alt=['"]([^'"]+)['"]/i);
    const rawCover = imgM ? imgM[1].replace(/^\/\//, "https://") : "";
    const title = decodeHtml((titleM ? titleM[1] : "").replace(/<[^>]+>/g, "")) || `nhentai #${id}`;
    const artistM = title.match(/^\[([^\]]+)\]/);
    out.push({
      id,
      source: "nhentai",
      title,
      artist: artistM ? artistM[1].trim() : "",
      coverUrl: proxyImg(rawCover, "https://nhentai.xxx/"),
      pages: 0,
      language: /english/i.test(title) ? "en" : /chinese/i.test(title) ? "zh" : "ja",
      tags: [],
    });
  }
  return out;
}

async function browseNhentai(page = 1, sort = "latest", lang = "all", query = "", warpFetch = null) {
  let q = String(query || "").trim();
  if (lang === "en" && !/english/i.test(q)) q = q ? `${q} english` : "english";
  else if (lang === "ja" && !/japanese/i.test(q)) q = q ? `${q} japanese` : "japanese";
  else if (lang === "zh" && !/chinese/i.test(q)) q = q ? `${q} chinese` : "chinese";
  let url = "";
  if (q) {
    const sortParam = sort === "popular" ? "&sort=popular" : "";
    url = `https://nhentai.xxx/search/?q=${encodeURIComponent(q)}&page=${page}${sortParam}`;
  } else if (sort === "popular") {
    url = `https://nhentai.xxx/popular/?page=${page}`;
  } else {
    url = page <= 1 ? "https://nhentai.xxx/" : `https://nhentai.xxx/?page=${page}`;
  }
  const html = await fastFetchText(url, { Referer: "https://nhentai.xxx/" }, warpFetch);
  if (!html) return [];
  return parseNhentaiCards(html);
}

async function detailNhentai(id, warpFetch = null) {
  const cleanId = String(id || "").replace(/[^0-9]/g, "");
  if (!cleanId) return null;
  const html = await fastFetchText(`https://nhentai.xxx/g/${cleanId}/`, { Referer: "https://nhentai.xxx/" }, warpFetch);
  if (!html) return null;
  const titleM = html.match(/<h1[^>]*>([\s\S]*?)<\/h1>/i);
  const title = decodeHtml((titleM ? titleM[1] : "").replace(/<[^>]+>/g, "")) || `nhentai #${cleanId}`;
  const coverM = html.match(/class=['"]cover['"][\s\S]{0,400}?(?:data-src|src)=['"]((?:https?:)?\/\/[^'"]+)['"]/i);
  const rawCover = coverM ? coverM[1].replace(/^\/\//, "https://") : "";

  // nhentai.xxx uses single quotes: <a class='tag_btn ' href='/tag/sole-female/'><span class='tag_name'>sole female</span>
  const tags = [];
  for (const m of html.matchAll(/href=['"]\/tag\/[^'"]+['"][^>]*>[\s\S]{0,200}?class=['"]tag_name['"][^>]*>([^<]+)</gi)) {
    const t = decodeHtml(m[1]).toLowerCase();
    if (t && !/^\d+$/.test(t)) tags.push(t);
  }
  const artistM = html.match(/href=['"]\/artist\/[^'"]+['"][^>]*>[\s\S]{0,200}?class=['"]tag_name['"][^>]*>([^<]+)</i);
  const artist = artistM ? decodeHtml(artistM[1]) : (title.match(/^\[([^\]]+)\]/)?.[1] || "");

  // Extract gallery pages from g_th (nhentai.xxx wraps it inside {"fl": {"1": "w,1280,1807", ...}})
  const pages = [];
  const gthM = html.match(/g_th\s*=\s*\$\.parseJSON\('([^']+)'\)/i) || html.match(/var\s+g_th\s*=\s*(\{[^;]+\})/i);
  const loadServerM = html.match(/id=['"]load_server['"][^>]*value=['"]([^'"]+)['"]/i);
  const loadDirM = html.match(/id=['"]load_dir['"][^>]*value=['"]([^'"]+)['"]/i);
  const loadIdM = html.match(/id=['"]load_id['"][^>]*value=['"]([^'"]+)['"]/i);
  const loadPagesM = html.match(/id=['"]load_pages['"][^>]*value=['"](\d+)['"]/i);
  const srv = loadServerM ? loadServerM[1] : "5";
  const host = srv.includes(".") ? srv : `i${srv.replace(/^i/, "")}.nhentaimg.com`;
  if (gthM && loadDirM && loadIdM) {
    try {
      const parsed = JSON.parse(gthM[1]);
      const pagesMap = (parsed && typeof parsed.fl === "object" && parsed.fl) ? parsed.fl : parsed;
      const dir = loadDirM[1];
      const lid = loadIdM[1];
      const extMap = { j: "jpg", p: "png", g: "gif", w: "webp" };
      const nums = Object.keys(pagesMap).map(Number).filter((n) => !Number.isNaN(n) && n > 0).sort((a, b) => a - b);
      for (const n of nums.slice(0, 140)) {
        const meta = String(pagesMap[String(n)] || "j");
        const ext = extMap[meta[0]] || "jpg";
        pages.push(proxyImg(`https://${host}/${dir}/${lid}/${n}.${ext}`, "https://nhentai.xxx/"));
      }
    } catch {}
  }
  if (pages.length === 0 && loadDirM && loadIdM && loadPagesM) {
    const total = Math.min(140, parseInt(loadPagesM[1], 10) || 0);
    for (let n = 1; n <= total; n++) {
      pages.push(proxyImg(`https://${host}/${loadDirM[1]}/${loadIdM[1]}/${n}.jpg`, "https://nhentai.xxx/"));
    }
  }
  if (pages.length === 0) {
    const thumbMatches = [...html.matchAll(/data-src=['"]((?:https?:)?\/\/[^'"]+\/(\d+)t\.(jpg|jpeg|png|webp))['"]/gi)];
    const seenP = new Set();
    for (const m of thumbMatches) {
      const full = m[1].replace(/^\/\//, "https://").replace(/(\d+)t\.(jpg|jpeg|png|webp)$/i, "$1.$2");
      if (!seenP.has(full)) {
        seenP.add(full);
        pages.push(proxyImg(full, "https://nhentai.xxx/"));
      }
    }
  }
  return {
    id: cleanId,
    source: "nhentai",
    title,
    artist,
    coverUrl: proxyImg(rawCover, "https://nhentai.xxx/"),
    pagesCount: pages.length,
    language: tags.includes("english") || /english/i.test(title) ? "en" : tags.includes("chinese") || /chinese/i.test(title) ? "zh" : "ja",
    tags: [...new Set(tags)].slice(0, 40),
    pageUrls: pages,
  };
}

// ============================================================================
// 2. E-HENTAI (e-hentai.org — 200 OK direct from VPS!)
// ============================================================================
function parseEHentaiCards(html) {
  const out = [];
  const seen = new Set();
  const rows = html.split(/<td class="gl2c"/i).slice(1);
  for (const row of rows) {
    const linkM = row.match(/href="https:\/\/e-hentai\.org\/g\/(\d+)\/([a-f0-9]+)\//i);
    if (!linkM) continue;
    const gid = `${linkM[1]}_${linkM[2]}`;
    if (seen.has(gid)) continue;
    seen.add(gid);
    const imgM = row.match(/data-src="(https?:\/\/[^"]+)"/i) || row.match(/src="(https?:\/\/[^"]+\.(?:jpg|jpeg|png|webp)[^"]*)"/i);
    const titleM = row.match(/class="glink"[^>]*>([\s\S]*?)<\/div>/i);
    const pagesM = row.match(/(\d+)\s+pages/i);
    const title = decodeHtml((titleM ? titleM[1] : "").replace(/<[^>]+>/g, "")) || `E-Hentai #${linkM[1]}`;
    const artistM = title.match(/^\[([^\]]+)\]/);
    out.push({
      id: gid,
      source: "ehentai",
      title,
      artist: artistM ? artistM[1].trim() : "",
      coverUrl: proxyImg(imgM ? imgM[1] : "", "https://e-hentai.org/"),
      pages: pagesM ? parseInt(pagesM[1], 10) : 0,
      language: /english/i.test(title) ? "en" : /chinese/i.test(title) ? "zh" : "ja",
      tags: [],
    });
  }
  return out;
}

async function browseEHentai(page = 1, sort = "latest", lang = "all", query = "", warpFetch = null, redis = null) {
  let q = String(query || "").trim();
  if (lang === "en" && !/language:english/i.test(q)) q = q ? `${q} language:english` : "language:english";
  else if (lang === "ja" && !/language:japanese/i.test(q)) q = q ? `${q} language:japanese` : "language:japanese";
  else if (lang === "zh" && !/language:chinese/i.test(q)) q = q ? `${q} language:chinese` : "language:chinese";

  const cursorKeyPrefix = `art:eh:next:v1:${sort}:${lang}:${q.toLowerCase().slice(0, 40)}`;
  let url = "";
  if (sort === "popular" && !q && page <= 1) {
    url = "https://e-hentai.org/popular";
  } else {
    const qs = new URLSearchParams();
    if (q) qs.set("f_search", q);
    if (page > 1) {
      let nextGid = redis ? await redis.get(`${cursorKeyPrefix}:${page}`).catch(() => null) : null;
      if (!nextGid) {
        // Walk from previous page if cursor wasn't cached yet
        const prevItems = await browseEHentai(page - 1, sort, lang, query, warpFetch, redis);
        nextGid = redis ? await redis.get(`${cursorKeyPrefix}:${page}`).catch(() => null) : null;
        if (!nextGid && prevItems.length > 0) {
          nextGid = String(prevItems[prevItems.length - 1].id || "").split("_")[0] || null;
        }
      }
      if (nextGid && /^\d+$/.test(nextGid)) {
        qs.set("next", nextGid);
      } else {
        return [];
      }
    }
    const qsStr = qs.toString();
    url = qsStr ? `https://e-hentai.org/?${qsStr}` : "https://e-hentai.org/";
  }
  const html = await fastFetchText(url, { Referer: "https://e-hentai.org/", Cookie: "nw=1" }, warpFetch);
  if (!html) return [];
  const items = parseEHentaiCards(html);
  // Save exact next-page cursor from E-Hentai's dnext link (or last item's numeric GID) for infinite scroll
  const nextM = html.match(/id="dnext"[^>]*href="[^"]*[?&]next=(\d+)/i) || html.match(/href="https:\/\/e-hentai\.org\/\?[^"]*next=(\d+)/i);
  const nextCursor = nextM ? nextM[1] : (items.length > 0 ? String(items[items.length - 1].id || "").split("_")[0] : "");
  if (redis && nextCursor && /^\d+$/.test(nextCursor)) {
    await redis.set(`${cursorKeyPrefix}:${page + 1}`, nextCursor, "EX", 1800).catch(() => {});
  }
  return items;
}

async function detailEHentai(gidToken, warpFetch = null) {
  const [gid, token] = String(gidToken || "").split("_");
  if (!gid || !token) return null;
  const html = await fastFetchText(`https://e-hentai.org/g/${gid}/${token}/?p=0`, { Referer: "https://e-hentai.org/", Cookie: "nw=1" }, warpFetch);
  if (!html) return null;
  const titleM = html.match(/id="gn"[^>]*>([\s\S]*?)<\/h1>/i);
  const title = decodeHtml((titleM ? titleM[1] : "").replace(/<[^>]+>/g, "")) || `E-Hentai #${gid}`;
  const coverM = html.match(/id="gd1"[\s\S]{0,400}?url\((https?:\/\/[^)]+)\)/i);
  const tags = [...html.matchAll(/id="td_[^"]+"[^>]*><a[^>]*>([^<]+)<\/a>/gi)]
    .map((m) => decodeHtml(m[1]).toLowerCase())
    .filter(Boolean);
  const artistM = html.match(/id="td_artist:([^"]+)"/i);
  const artist = artistM ? decodeHtml(artistM[1].replace(/_/g, " ")) : (title.match(/^\[([^\]]+)\]/)?.[1] || "");

  const viewerLinks = [...new Set([...html.matchAll(/href="(https:\/\/e-hentai\.org\/s\/[a-f0-9]+\/\d+-\d+)"/gi)].map((m) => m[1]))].slice(0, 28);
  const pageUrls = [];
  for (let i = 0; i < viewerLinks.length; i += 6) {
    const chunk = viewerLinks.slice(i, i + 6);
    const resolved = await Promise.all(
      chunk.map(async (vurl) => {
        const vh = await fastFetchText(vurl, { Referer: `https://e-hentai.org/g/${gid}/${token}/`, Cookie: "nw=1" }, warpFetch, 7000);
        if (!vh) return null;
        const im = vh.match(/id="img"[^>]+src="(https?:\/\/[^"]+)"/i);
        return im ? proxyImg(im[1].replace(/&amp;/g, "&"), "https://e-hentai.org/") : null;
      })
    );
    for (const u of resolved) if (u) pageUrls.push(u);
  }
  return {
    id: `${gid}_${token}`,
    source: "ehentai",
    title,
    artist,
    coverUrl: proxyImg(coverM ? coverM[1] : "", "https://e-hentai.org/"),
    pagesCount: pageUrls.length,
    language: tags.includes("english") ? "en" : tags.includes("chinese") ? "zh" : "ja",
    tags: [...new Set(tags)].slice(0, 30),
    pageUrls,
  };
}

// ============================================================================
// 3. HITOMI.LA (ltn.gold-usergeneratedcontent.net — 200 OK direct from VPS!)
// ============================================================================
let hitomiGgCache = { b: "", oDefault: 0, oAlt: 1, mMap: new Set(), fetchedAt: 0 };

async function getHitomiGg() {
  if (Date.now() - hitomiGgCache.fetchedAt < 10 * 60 * 1000 && hitomiGgCache.b) return hitomiGgCache;
  const txt = await fastFetchText("https://ltn.gold-usergeneratedcontent.net/gg.js", { Referer: "https://hitomi.la/" });
  if (!txt) return hitomiGgCache;
  const bM = txt.match(/b:\s*'([^']+)'/);
  const oDefM = txt.match(/var\s+o\s*=\s*(\d+)/);
  const oAltM = txt.match(/o\s*=\s*(\d+);\s*break/);
  const cases = new Set([...txt.matchAll(/case\s+(\d+):/g)].map((m) => parseInt(m[1], 10)));
  hitomiGgCache = {
    b: bM ? bM[1] : "",
    oDefault: oDefM ? parseInt(oDefM[1], 10) : 0,
    oAlt: oAltM ? parseInt(oAltM[1], 10) : 1,
    mMap: cases,
    fetchedAt: Date.now(),
  };
  return hitomiGgCache;
}

function hitomiImageUrl(hash, hasWebp, gg) {
  if (!hash || hash.length < 3 || !gg.b) return "";
  const s = parseInt(hash.slice(-1) + hash.slice(-3, -1), 16);
  const sub = gg.mMap.has(s) ? gg.oAlt : gg.oDefault;
  const ext = hasWebp ? "webp" : "avif";
  const prefix = hasWebp ? "w" : "a";
  return `https://${prefix}${sub + 1}.gold-usergeneratedcontent.net/${gg.b}${s}/${hash}.${ext}`;
}

async function fetchHitomiGalleryMeta(gid) {
  const txt = await fastFetchText(`https://ltn.gold-usergeneratedcontent.net/galleries/${gid}.js`, { Referer: "https://hitomi.la/" }, null, 6000);
  if (!txt) return null;
  const jsonStr = txt.replace(/^var\s+galleryinfo\s*=\s*/, "").trim().replace(/;$/, "");
  try { return JSON.parse(jsonStr); } catch { return null; }
}

async function browseHitomi(page = 1, sort = "latest", lang = "all", query = "") {
  const langKey = lang === "ja" ? "japanese" : lang === "zh" ? "chinese" : lang === "en" ? "english" : "all";
  const nozomiUrl = sort === "popular"
    ? `https://ltn.gold-usergeneratedcontent.net/popular/week-${langKey}.nozomi`
    : `https://ltn.gold-usergeneratedcontent.net/index-${langKey}.nozomi`;
  const startByte = (page - 1) * 16 * 4;
  const endByte = startByte + 16 * 4 - 1;
  const buf = await fastFetchBuffer(nozomiUrl, { Referer: "https://hitomi.la/", Range: `bytes=${startByte}-${endByte}` }, 8000);
  if (!buf || buf.length < 4) return [];
  const ids = [];
  for (let i = 0; i + 4 <= buf.length; i += 4) {
    ids.push(buf.readInt32BE(i));
  }
  const gg = await getHitomiGg();
  const qLower = String(query || "").trim().toLowerCase();
  const metas = await Promise.all(ids.slice(0, 14).map((gid) => fetchHitomiGalleryMeta(gid)));
  const out = [];
  for (const g of metas) {
    if (!g || !g.id) continue;
    const title = String(g.title || `Hitomi #${g.id}`).trim();
    const artists = Array.isArray(g.artists) ? g.artists.map((a) => a.artist).filter(Boolean) : [];
    const tags = Array.isArray(g.tags) ? g.tags.map((t) => String(t.tag || "").toLowerCase()).filter(Boolean) : [];
    if (qLower) {
      const tokens = qLower.split(/\s+/).filter(Boolean);
      const hay = `${title.toLowerCase()} ${artists.join(" ").toLowerCase()} ${tags.join(" ")}`;
      if (!tokens.every((tok) => hay.includes(tok))) continue;
    }
    const firstFile = Array.isArray(g.files) ? g.files[0] : null;
    const coverRaw = firstFile ? hitomiImageUrl(firstFile.hash, Boolean(firstFile.haswebp), gg) : "";
    out.push({
      id: String(g.id),
      source: "hitomi",
      title,
      artist: artists.join(", "),
      coverUrl: proxyImg(coverRaw, "https://hitomi.la/"),
      pages: Array.isArray(g.files) ? g.files.length : 0,
      language: String(g.language || "en").slice(0, 2),
      tags: tags.slice(0, 20),
    });
  }
  return out;
}

async function detailHitomi(id) {
  const cleanId = String(id || "").replace(/[^0-9]/g, "");
  if (!cleanId) return null;
  const [g, gg] = await Promise.all([fetchHitomiGalleryMeta(cleanId), getHitomiGg()]);
  if (!g) return null;
  const files = Array.isArray(g.files) ? g.files : [];
  const pageUrls = files.slice(0, 80).map((f) => proxyImg(hitomiImageUrl(f.hash, Boolean(f.haswebp), gg), "https://hitomi.la/")).filter(Boolean);
  const artists = Array.isArray(g.artists) ? g.artists.map((a) => a.artist).filter(Boolean) : [];
  const tags = Array.isArray(g.tags) ? g.tags.map((t) => String(t.tag || "").toLowerCase()).filter(Boolean) : [];
  return {
    id: cleanId,
    source: "hitomi",
    title: String(g.title || `Hitomi #${cleanId}`).trim(),
    artist: artists.join(", "),
    coverUrl: pageUrls[0] || "",
    pagesCount: files.length,
    language: String(g.language || "en").slice(0, 2),
    tags: [...new Set(tags)].slice(0, 30),
    pageUrls,
  };
}

// ============================================================================
// 4. HENTAIFOX (hentaifox.com — dynamic CDN host extraction, kills 404s!)
// ============================================================================
function parseHentaiFoxCards(html) {
  const out = [];
  const seen = new Set();
  const blocks = html.split(/class=['"]thumb['"]/i).slice(1);
  for (const blk of blocks) {
    const idM = blk.match(/href=['"]\/gallery\/(\d+)\//i);
    if (!idM) continue;
    const id = idM[1];
    if (seen.has(id)) continue;
    seen.add(id);
    const imgM = blk.match(/data-src=['"]((?:https?:)?\/\/[^'"]+)['"]/i) || blk.match(/src=['"]((?:https?:)?\/\/[^'"]+\.(?:jpg|jpeg|png|webp)[^'"]*)['"]/i);
    const titleM = blk.match(/class=['"]g_title['"][^>]*>[\s\S]*?<a[^>]*>([\s\S]*?)<\/a>/i) || blk.match(/alt=['"]([^'"]+)['"]/i);
    const rawCover = imgM ? imgM[1].replace(/^\/\//, "https://") : "";
    const title = decodeHtml((titleM ? titleM[1] : "").replace(/<[^>]+>/g, "")) || `HentaiFox #${id}`;
    const artistM = title.match(/^\[([^\]]+)\]/);
    out.push({
      id,
      source: "hentaifox",
      title,
      artist: artistM ? artistM[1].trim() : "",
      coverUrl: proxyImg(rawCover, "https://hentaifox.com/"),
      pages: 0,
      language: "en",
      tags: [],
    });
  }
  return out;
}

async function browseHentaiFox(page = 1, sort = "latest", lang = "all", query = "", warpFetch = null) {
  const q = String(query || "").trim();
  let url = "";
  if (q) {
    url = `https://hentaifox.com/search/?q=${encodeURIComponent(q)}&page=${page}`;
  } else if (sort === "popular") {
    url = page <= 1 ? "https://hentaifox.com/?sort=popular" : page === 2 ? "https://hentaifox.com/page/2/?sort=popular" : `https://hentaifox.com/pag/${page}/?sort=popular`;
  } else {
    url = page <= 1 ? "https://hentaifox.com/" : page === 2 ? "https://hentaifox.com/page/2/" : `https://hentaifox.com/pag/${page}/`;
  }
  const html = await fastFetchText(url, { Referer: "https://hentaifox.com/" }, warpFetch);
  if (!html) return [];
  return parseHentaiFoxCards(html);
}

async function detailHentaiFox(id, warpFetch = null) {
  const cleanId = String(id || "").replace(/[^0-9]/g, "");
  if (!cleanId) return null;
  const html = await fastFetchText(`https://hentaifox.com/gallery/${cleanId}/`, { Referer: "https://hentaifox.com/" }, warpFetch);
  if (!html) return null;
  const titleM = html.match(/<h1[^>]*>([\s\S]*?)<\/h1>/i);
  const title = decodeHtml((titleM ? titleM[1] : "").replace(/<[^>]+>/g, "")) || `HentaiFox #${cleanId}`;
  const coverM = html.match(/class=['"]cover['"][\s\S]{0,400}?(?:data-src|src)=['"]((?:https?:)?\/\/[^'"]+)['"]/i);
  const rawCover = coverM ? coverM[1].replace(/^\/\//, "https://") : "";

  // HentaiFox uses single quotes & <span class='t_badge'>count</span> inside <a>
  const tags = [];
  for (const m of html.matchAll(/href=['"]\/tag\/[^'"]+['"][^>]*>([\s\S]{0,200}?)<\/a>/gi)) {
    const cleanTag = decodeHtml(m[1].replace(/<span[^>]*class=['"]t_badge['"][^>]*>[\s\S]*?<\/span>/gi, "").replace(/<[^>]+>/g, "")).toLowerCase();
    if (cleanTag && !/^\d+$/.test(cleanTag)) tags.push(cleanTag);
  }
  const artistBlock = html.match(/href=['"]\/artist\/[^'"]+['"][^>]*>([\s\S]{0,200}?)<\/a>/i);
  const parsedArtist = artistBlock
    ? decodeHtml(artistBlock[1].replace(/<span[^>]*class=['"]t_badge['"][^>]*>[\s\S]*?<\/span>/gi, "").replace(/<[^>]+>/g, ""))
    : "";
  const artist = parsedArtist || (title.match(/^\[([^\]]+)\]/)?.[1] || "");

  // Dynamically detect real CDN host from cover/thumb URLs (e.g. i3.hentaifoxcd.com!) so domain changes never cause 404s
  const cdnMatch =
    rawCover.match(/https?:\/\/([^/]+)\/\d+\/\d+\//i) ||
    html.match(/(?:data-src|src)=['"]https?:\/\/([^/'"]+)\/\d+\/\d+\/(?:cover|\d+t)\./i);
  const cdnHost = cdnMatch ? cdnMatch[1] : "i3.hentaifoxcd.com";

  const pages = [];
  const gthM = html.match(/g_th\s*=\s*\$\.parseJSON\('([^']+)'\)/i);
  const dirM = html.match(/id=['"]load_dir['"][^>]*value=['"]([^'"]+)['"]/i);
  const lidM = html.match(/id=['"]load_id['"][^>]*value=['"]([^'"]+)['"]/i);
  if (gthM && dirM && lidM) {
    try {
      const thObj = JSON.parse(gthM[1]);
      const extMap = { j: "jpg", p: "png", g: "gif", w: "webp" };
      const nums = Object.keys(thObj).map(Number).filter((n) => !Number.isNaN(n) && n > 0).sort((a, b) => a - b);
      for (const n of nums.slice(0, 140)) {
        const meta = String(thObj[String(n)] || "j");
        const ext = extMap[meta[0]] || "jpg";
        pages.push(proxyImg(`https://${cdnHost}/${dirM[1]}/${lidM[1]}/${n}.${ext}`, "https://hentaifox.com/"));
      }
    } catch {}
  }
  return {
    id: cleanId,
    source: "hentaifox",
    title,
    artist,
    coverUrl: proxyImg(rawCover, "https://hentaifox.com/"),
    pagesCount: pages.length,
    language: tags.includes("japanese") ? "ja" : "en",
    tags: [...new Set(tags)].slice(0, 40),
    pageUrls: pages,
  };
}

// ============================================================================
// 5. ASMHENTAI (asmhentai.com — 200 OK direct from VPS!)
// ============================================================================
function parseAsmHentaiCards(html) {
  const out = [];
  const seen = new Set();
  const blocks = html.split(/class=['"]preview_item['"]/i).slice(1);
  for (const blk of blocks) {
    const idM = blk.match(/href=['"]\/g\/(\d+)\//i);
    if (!idM) continue;
    const id = idM[1];
    if (seen.has(id)) continue;
    seen.add(id);
    const imgM = blk.match(/data-src=['"]((?:https?:)?\/\/[^'"]+)['"]/i) || blk.match(/src=['"]((?:https?:)?\/\/[^'"]+\.(?:jpg|jpeg|png|webp)[^'"]*)['"]/i);
    const rawCover = imgM ? imgM[1].replace(/^\/\//, "https://") : "";
    const titleM = blk.match(/class=['"]caption['"][^>]*>[\s\S]*?<a[^>]*>([\s\S]*?)<\/a>/i) || blk.match(/alt=['"]([^'"]+)['"]/i);
    const title = decodeHtml((titleM ? titleM[1] : "").replace(/<[^>]+>/g, "")) || `ASMHentai #${id}`;
    const artistM = title.match(/^\[([^\]]+)\]/);
    out.push({
      id,
      source: "asmhentai",
      title,
      artist: artistM ? artistM[1].trim() : "",
      coverUrl: proxyImg(rawCover, "https://asmhentai.com/"),
      pages: 0,
      language: /english/i.test(title) ? "en" : "ja",
      tags: [],
    });
  }
  return out;
}

async function browseAsmHentai(page = 1, sort = "latest", lang = "all", query = "", warpFetch = null) {
  const q = String(query || "").trim();
  const url = q
    ? `https://asmhentai.com/search/?q=${encodeURIComponent(q)}&page=${page}`
    : page <= 1 ? "https://asmhentai.com/" : `https://asmhentai.com/?page=${page}`;
  const html = await fastFetchText(url, { Referer: "https://asmhentai.com/" }, warpFetch);
  if (!html) return [];
  return parseAsmHentaiCards(html);
}

async function detailAsmHentai(id, warpFetch = null) {
  const cleanId = String(id || "").replace(/[^0-9]/g, "");
  if (!cleanId) return null;
  const html = await fastFetchText(`https://asmhentai.com/g/${cleanId}/`, { Referer: "https://asmhentai.com/" }, warpFetch);
  if (!html) return null;
  const titleM = html.match(/<h1[^>]*>([\s\S]*?)<\/h1>/i);
  const title = decodeHtml((titleM ? titleM[1] : "").replace(/<[^>]+>/g, "")) || `ASMHentai #${cleanId}`;
  const coverM = html.match(/class=['"]cover['"][\s\S]{0,400}?(?:data-src|src)=['"]((?:https?:)?\/\/[^'"]+)['"]/i);
  const rawCover = coverM ? coverM[1].replace(/^\/\//, "https://") : "";

  const tags = [];
  for (const m of html.matchAll(/href=['"]\/tag\/[^'"]+['"][^>]*>([\s\S]{0,200}?)<\/a>/gi)) {
    const cleanTag = decodeHtml(m[1].replace(/<span[^>]*class=['"]gallery_count['"][^>]*>[\s\S]*?<\/span>/gi, "").replace(/<[^>]+>/g, "")).toLowerCase();
    if (cleanTag && !/^\(?[\d,]+\)?$/.test(cleanTag)) tags.push(cleanTag);
  }
  const artistBlock = html.match(/href=['"]\/artist\/[^'"]+['"][^>]*>([\s\S]{0,200}?)<\/a>/i);
  const parsedArtist = artistBlock
    ? decodeHtml(artistBlock[1].replace(/<span[^>]*class=['"]gallery_count['"][^>]*>[\s\S]*?<\/span>/gi, "").replace(/<[^>]+>/g, ""))
    : "";
  const artist = (parsedArtist && !/^\(?[\d,]+\)?$/.test(parsedArtist)) ? parsedArtist : (title.match(/^\[([^\]]+)\]/)?.[1] || "");

  const dirM = html.match(/id=['"]load_dir['"][^>]*value=['"]([^'"]+)['"]/i);
  const lidM = html.match(/id=['"]load_id['"][^>]*value=['"]([^'"]+)['"]/i);
  const pagesM = html.match(/id=['"]t_pages['"][^>]*value=['"](\d+)['"]/i);
  const total = pagesM ? Math.min(120, parseInt(pagesM[1], 10)) : 0;
  const pages = [];
  if (dirM && lidM && total > 0) {
    for (let n = 1; n <= total; n++) {
      pages.push(proxyImg(`https://images.asmhentai.com/${dirM[1]}/${lidM[1]}/${n}.jpg`, "https://asmhentai.com/"));
    }
  }
  return {
    id: cleanId,
    source: "asmhentai",
    title,
    artist,
    coverUrl: proxyImg(rawCover, "https://asmhentai.com/"),
    pagesCount: pages.length,
    language: tags.includes("english") ? "en" : "ja",
    tags: [...new Set(tags)].slice(0, 40),
    pageUrls: pages,
  };
}

// ============================================================================
// 6. SMART 5-LAYER AUTO-ADAPTER FOR DYNAMIC /source <url> SITES
// ============================================================================
const CHROME_IMG_RE = /(?:plugins\/|themes\/|favicon|apple-touch-icon|cropped-icon|\/logo|logo\.|avatar|splash|banner|emoji|smilies|gravatar|\/ads?\/|widget|badge|flag|rating|star|spinner|loader|blank\.|placeholder)/i;
const PAGE_ONLY_SKIP_RE = /(?:cover-cache|thumb|thumbnail)/i;
const NAV_PREFIX_BLOCKLIST = new Set([
  "tag", "tags", "hentai-tag", "genre", "genres", "hentai-genre", "parody", "parodies",
  "artist", "artists", "author", "authors", "character", "characters", "group", "groups",
  "language", "languages", "category", "categories", "collection", "collections",
  "wp-content", "wp-includes", "wp-admin", "wp-json", "search", "login", "register",
  "account", "profile", "my-library", "library", "bookmarks", "history", "about", "contact",
  "dmca", "privacy", "terms", "page", "pag", "popular", "latest", "top", "trending",
  "latest-manga", "trending-this-week", "top-rated", "manga-hub", "manga-genres-index",
  "hentai-parodies-index", "feed", "comments", "user", "users", "member", "members",
]);

function extractBestLogo(html, baseUrl) {
  const candidates = [];
  for (const m of html.matchAll(/<link[^>]+>/gi)) {
    const tag = m[0];
    const relM = tag.match(/rel=['"]([^'"]+)['"]/i);
    const hrefM = tag.match(/href=['"]([^'"]+)['"]/i);
    if (!relM || !hrefM) continue;
    const rel = relM[1].toLowerCase();
    const href = resolveUrl(hrefM[1], baseUrl);
    if (!href) continue;
    let score = 0;
    if (rel.includes("apple-touch-icon")) score = 100;
    else if (rel.includes("icon")) {
      score = 60;
      const szM = tag.match(/sizes=['"](\d+)x\d+['"]/i);
      if (szM) score += Math.min(50, Math.floor(parseInt(szM[1], 10) / 4));
      if (/\.png(?:\?|$)/i.test(href)) score += 10;
    }
    if (score > 0) candidates.push({ href, score });
  }
  candidates.sort((a, b) => b.score - a.score);
  if (candidates.length > 0) return candidates[0].href;
  const ogM = html.match(/<meta[^>]+property=['"]og:image['"][^>]+content=['"]([^'"]+)['"]/i);
  if (ogM) {
    const u = resolveUrl(ogM[1], baseUrl);
    if (u) return u;
  }
  return resolveUrl("/favicon.ico", baseUrl);
}

function extractSiteMeta(html, baseUrl) {
  const u = new URL(baseUrl);
  const host = u.hostname.replace(/^www\./i, "");
  const ogName = html.match(/<meta[^>]+property=['"]og:site_name['"][^>]+content=['"]([^'"]+)['"]/i)?.[1];
  const titleRaw = html.match(/<title[^>]*>([\s\S]*?)<\/title>/i)?.[1];
  let name = decodeHtml(ogName || "");
  if (!name && titleRaw) {
    const cleaned = decodeHtml(titleRaw);
    const parts = cleaned.split(/\s*[|\-–—:]\s*/).filter(Boolean);
    name = (parts[parts.length - 1] && parts[parts.length - 1].length <= 24 ? parts[parts.length - 1] : parts[0]) || "";
  }
  if (name && /\.(com|net|org|io|to|la|xxx|tv|me|cc|co)$/i.test(name)) {
    name = name.replace(/\.(com|net|org|io|to|la|xxx|tv|me|cc|co)$/i, "");
  }
  if (!name || name.length > 28) {
    name = host.split(".")[0].replace(/(^|[-_])([a-z])/g, (_, a, b) => b.toUpperCase());
  }
  let themeColor = html.match(/<meta[^>]+name=['"]theme-color['"][^>]+content=['"](#[0-9a-fA-F]{6})['"]/i)?.[1] || "";
  if (themeColor) {
    const r = parseInt(themeColor.slice(1, 3), 16);
    const g = parseInt(themeColor.slice(3, 5), 16);
    const b = parseInt(themeColor.slice(5, 7), 16);
    const lum = (0.299 * r + 0.587 * g + 0.114 * b) / 255;
    if (lum < 0.22) themeColor = "";
  }
  const palette = ["#E11D48", "#8B5CF6", "#0EA5E9", "#EA580C", "#10B981", "#EC4899"];
  let hash = 0;
  for (let i = 0; i < host.length; i++) hash = ((hash << 5) - hash + host.charCodeAt(i)) | 0;
  const accentHex = themeColor || palette[Math.abs(hash) % palette.length];
  const id = host.toLowerCase().replace(/[^a-z0-9]+/g, "_").replace(/^_|_$/g, "").slice(0, 28);
  const badge = name.replace(/[^a-zA-Z0-9]/g, "").slice(0, 3).toUpperCase() || "SRC";
  return { id, host, name, accentHex, badge };
}

function detectSearchPattern(html, baseUrl) {
  const origin = new URL(baseUrl).origin;
  const isWp = /wp-content|wp-includes|wp-manga/i.test(html);
  const isMadara = /wp-manga|page-item-detail/i.test(html);
  for (const fm of html.matchAll(/<form[^>]*>[\s\S]{0,1200}?<\/form>/gi)) {
    const f = fm[0];
    if (!/search|query|keyword|name=['"][sq]['"]/i.test(f)) continue;
    const actionM = f.match(/action=['"]([^'"]*)['"]/i);
    const inputM = f.match(/<input[^>]+(?:type=['"](?:search|text)['"][^>]*name=['"]([^'"]+)['"]|name=['"]([^'"]+)['"][^>]*type=['"](?:search|text)['"])/i);
    const paramName = inputM ? (inputM[1] || inputM[2]) : "";
    if (!paramName || /email|pass|user|login/i.test(paramName)) continue;
    const actionUrl = resolveUrl(actionM ? actionM[1] : "/", baseUrl) || `${origin}/`;
    const sep = actionUrl.includes("?") ? "&" : "?";
    const hasPostType = /name=['"]post_type['"][^>]*value=['"]wp-manga['"]/i.test(f);
    const extra = hasPostType && paramName === "s" ? "&post_type=wp-manga" : "";
    return `${actionUrl}${sep}${encodeURIComponent(paramName)}={q}${extra}`;
  }
  if (isWp) return `${origin}/?s={q}`;
  return `${origin}/search/?q={q}`;
}

function detectPaginationCandidates(html, browseUrl) {
  const u = new URL(browseUrl);
  const origin = u.origin;
  const cleanBrowse = browseUrl.split("?")[0].replace(/\/+$/, "");
  const cands = [];
  const add = (p) => { if (p && !cands.includes(p)) cands.push(p); };

  // 1. Extract actual page-2 link from the live DOM via cheerio
  try {
    const $ = cheerio.load(html);
    $("a[href]").each((_, el) => {
      const href = $(el).attr("href") || "";
      const txt = decodeHtml($(el).text()).trim();
      const rel = String($(el).attr("rel") || "").toLowerCase();
      const abs = resolveUrl(href, browseUrl);
      if (!abs || !abs.startsWith(origin)) return;
      if (txt === "2" || rel === "next" || /next|›|»/i.test(txt) || /[?&]page=2(?:&|$)|\/(?:page|pag)\/2\/?$/i.test(abs)) {
        if (/[?&]page=2(?:&|$)/i.test(abs)) {
          add(abs.replace(/([?&]page=)2(?=&|$)/i, "$1{page}"));
        } else if (/\/(page|pag)\/2\/?/i.test(abs)) {
          add(abs.replace(/\/(page|pag)\/2(\/?)/i, "/$1/{page}$2"));
        }
      }
    });
  } catch {}

  // 2. Smart fallbacks preserving browseUrl path (e.g. /go?page=2, /porncomic/page/2/)
  add(`${cleanBrowse}/page/{page}/`);
  add(`${cleanBrowse}?page={page}`);
  add(`${origin}/page/{page}/`);
  add(`${origin}/?page={page}`);
  add(`${origin}/pag/{page}/`);
  return cands;
}

function detectPaginationPattern(html, baseUrl) {
  return detectPaginationCandidates(html, baseUrl)[0] || `${new URL(baseUrl).origin}/?page={page}`;
}

function detectDominantGalleryPrefix(html, baseUrl) {
  const origin = new URL(baseUrl).origin;
  const bodyIdx = html.search(/<body/i);
  const body = bodyIdx >= 0 ? html.slice(bodyIdx) : html;
  const counts = new Map();
  const seenUrls = new Set();

  for (const m of body.matchAll(/<a\b[^>]*href=['"]([^'"#?]+)['"][^>]*>([\s\S]{0,2200}?)<\/a>/gi)) {
    const abs = resolveUrl(m[1], baseUrl);
    if (!abs || !abs.startsWith(origin)) continue;
    if (seenUrls.has(abs)) continue;
    const pathname = new URL(abs).pathname.replace(/^\/+|\/+$/g, "");
    const segs = pathname.split("/").filter(Boolean);
    if (segs.length < 2 || segs.length > 3) continue;
    const prefix = segs[0].toLowerCase();
    if (NAV_PREFIX_BLOCKLIST.has(prefix)) continue;
    // Must have an image inside or nearby, or be a clean gallery slug
    const inner = m[2];
    const hasImg = /<img\b/i.test(inner);
    const score = hasImg ? 3 : 1;
    seenUrls.add(abs);
    counts.set(prefix, (counts.get(prefix) || 0) + score);
  }
  const ranked = [...counts.entries()].sort((a, b) => b[1] - a[1]);
  return ranked.length > 0 && ranked[0][1] >= 4 ? `/${ranked[0][0]}/` : "";
}

async function fastFetchWithMeta(url, headers = {}, warpFetch = null, timeoutMs = 12000) {
  const h = { "User-Agent": ART_UA, "Accept-Language": "en-US,en;q=0.9", Accept: "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", ...headers };
  let lastStatus = 0;
  try {
    const r = await fetch(url, { headers: h, signal: AbortSignal.timeout(timeoutMs), redirect: "follow" });
    lastStatus = r.status;
    if (r.ok) return { ok: true, status: r.status, finalUrl: r.url || url, text: await r.text() };
  } catch {}
  if (typeof warpFetch === "function") {
    try {
      const r2 = await warpFetch(url, { headers: h, timeoutMs });
      if (r2) {
        lastStatus = r2.status || lastStatus;
        if (r2.ok) return { ok: true, status: r2.status, finalUrl: r2.url || url, text: await r2.text() };
      }
    } catch {}
  }
  return { ok: false, status: lastStatus, finalUrl: url, text: "" };
}

// ============================================================================
// 6A. OFFICIAL API-FIRST ADAPTER: MANGADEX (api.mangadex.org)
// ============================================================================
async function browseMangaDex(bp, page = 1, sort = "latest", lang = "all", query = "") {
  const limit = 24;
  const offset = Math.max(0, (page - 1) * limit);
  const qs = new URLSearchParams();
  qs.set("limit", String(limit));
  qs.set("offset", String(offset));
  qs.append("contentRating[]", "erotica");
  qs.append("contentRating[]", "pornographic");
  qs.append("includes[]", "cover_art");
  qs.append("includes[]", "author");
  qs.append("includes[]", "artist");
  qs.set("hasAvailableChapters", "true");
  if (query) {
    qs.set("title", query);
  }
  if (lang && lang !== "all") {
    qs.append("availableTranslatedLanguage[]", lang);
  }
  if (sort === "popular") {
    qs.set("order[followedCount]", "desc");
  } else {
    qs.set("order[latestUploadedChapter]", "desc");
  }
  try {
    const r = await fetch(`https://api.mangadex.org/manga?${qs.toString()}`, {
      headers: { "User-Agent": "FeedFap/3.2 (https://tinytiny-license.aokifrlol.workers.dev)" },
      signal: AbortSignal.timeout(10000),
    });
    if (!r.ok) return [];
    const data = await r.json();
    const list = Array.isArray(data?.data) ? data.data : [];
    return list.map((m) => {
      const id = m.id;
      const attrs = m.attributes || {};
      const titleObj = attrs.title || {};
      const title = titleObj.en || titleObj["ja-ro"] || Object.values(titleObj)[0] || `MangaDex #${id.slice(0, 8)}`;
      const rels = Array.isArray(m.relationships) ? m.relationships : [];
      const coverRel = rels.find((x) => x.type === "cover_art");
      const coverFile = coverRel?.attributes?.fileName;
      const rawCover = coverFile ? `https://uploads.mangadex.org/covers/${id}/${coverFile}.256.jpg` : "";
      const artistRel = rels.find((x) => x.type === "artist") || rels.find((x) => x.type === "author");
      const artist = artistRel?.attributes?.name || "";
      const tags = (Array.isArray(attrs.tags) ? attrs.tags : [])
        .map((t) => String(t?.attributes?.name?.en || "").toLowerCase())
        .filter(Boolean)
        .slice(0, 16);
      return {
        id,
        source: bp.id,
        title: String(title).trim(),
        artist,
        // uploads.mangadex.org requires non-browser UA (FeedFap/3.2) -> stream via VPS /v1/art/img
        coverUrl: rawCover ? `${WORKER_BASE}/v1/art/img?url=${encodeURIComponent(rawCover)}` : "",
        pages: 0,
        language: String(attrs.originalLanguage || "ja").slice(0, 2),
        tags,
      };
    });
  } catch {
    return [];
  }
}

async function detailMangaDex(bp, id) {
  const cleanId = String(id || "").trim();
  if (!cleanId) return null;
  const ua = { "User-Agent": "FeedFap/3.2 (https://tinytiny-license.aokifrlol.workers.dev)" };
  try {
    const [mResp, chRespEn] = await Promise.all([
      fetch(`https://api.mangadex.org/manga/${encodeURIComponent(cleanId)}?includes[]=cover_art&includes[]=author&includes[]=artist`, { headers: ua, signal: AbortSignal.timeout(9000) }),
      fetch(`https://api.mangadex.org/manga/${encodeURIComponent(cleanId)}/feed?limit=5&order[chapter]=asc&translatedLanguage[]=en&contentRating[]=safe&contentRating[]=suggestive&contentRating[]=erotica&contentRating[]=pornographic`, { headers: ua, signal: AbortSignal.timeout(9000) }),
    ]);
    if (!mResp.ok) return null;
    const mData = (await mResp.json())?.data;
    if (!mData) return null;
    const attrs = mData.attributes || {};
    const titleObj = attrs.title || {};
    const title = titleObj.en || titleObj["ja-ro"] || Object.values(titleObj)[0] || cleanId;
    const rels = Array.isArray(mData.relationships) ? mData.relationships : [];
    const coverFile = rels.find((x) => x.type === "cover_art")?.attributes?.fileName;
    const rawCover = coverFile ? `https://uploads.mangadex.org/covers/${cleanId}/${coverFile}.512.jpg` : "";
    const artist = (rels.find((x) => x.type === "artist") || rels.find((x) => x.type === "author"))?.attributes?.name || "";
    const tags = (Array.isArray(attrs.tags) ? attrs.tags : [])
      .map((t) => String(t?.attributes?.name?.en || "").toLowerCase())
      .filter(Boolean)
      .slice(0, 35);

    let chapters = chRespEn.ok ? ((await chRespEn.json())?.data || []) : [];
    chapters = chapters.filter((c) => !c?.attributes?.externalUrl && Number(c?.attributes?.pages || 0) > 0);
    if (chapters.length === 0) {
      const chAll = await fetch(`https://api.mangadex.org/manga/${encodeURIComponent(cleanId)}/feed?limit=8&order[chapter]=asc&contentRating[]=safe&contentRating[]=suggestive&contentRating[]=erotica&contentRating[]=pornographic`, { headers: ua, signal: AbortSignal.timeout(9000) });
      if (chAll.ok) {
        chapters = ((await chAll.json())?.data || []).filter((c) => !c?.attributes?.externalUrl && Number(c?.attributes?.pages || 0) > 0);
      }
    }
    const pageUrls = [];
    if (chapters.length > 0) {
      const chId = chapters[0].id;
      const ahResp = await fetch(`https://api.mangadex.org/at-home/server/${encodeURIComponent(chId)}`, { headers: ua, signal: AbortSignal.timeout(9000) });
      if (ahResp.ok) {
        const ah = await ahResp.json();
        const base = ah?.baseUrl;
        const hash = ah?.chapter?.hash;
        const files = (Array.isArray(ah?.chapter?.dataSaver) && ah.chapter.dataSaver.length > 0)
          ? { dir: "data-saver", list: ah.chapter.dataSaver }
          : { dir: "data", list: Array.isArray(ah?.chapter?.data) ? ah.chapter.data : [] };
        if (base && hash) {
          for (const fname of files.list.slice(0, 120)) {
            pageUrls.push(proxyImg(`${base}/${files.dir}/${hash}/${fname}`, "https://mangadex.org/"));
          }
        }
      }
    }
    return {
      id: cleanId,
      source: bp.id,
      title: String(title).trim(),
      artist,
      coverUrl: rawCover ? `${WORKER_BASE}/v1/art/img?url=${encodeURIComponent(rawCover)}` : (pageUrls[0] || ""),
      pagesCount: pageUrls.length,
      language: String(chapters[0]?.attributes?.translatedLanguage || attrs.originalLanguage || "en").slice(0, 2),
      tags: [...new Set(tags)],
      pageUrls,
    };
  } catch {
    return null;
  }
}

// ============================================================================
// 6B. SMART CHEERIO DOM CARD EXTRACTOR + SPLASH ENTRY FOLLOWER
// ============================================================================
function extractImgFromElement($, el, baseUrl) {
  const $el = $(el);
  const pickUrl = (raw) => {
    if (!raw) return "";
    const s = String(raw).trim();
    if (!s || s.startsWith("data:") || s.startsWith("blob:")) return "";
    const u = resolveUrl(s, baseUrl);
    if (!u || CHROME_IMG_RE.test(u)) return "";
    return u;
  };
  const imgs = $el.is("img") ? $el : $el.find("img");
  for (let i = 0; i < imgs.length; i++) {
    const img = $(imgs[i]);
    for (const attr of ["data-lazy-src", "data-src", "data-original", "data-echo", "data-url", "src"]) {
      const u = pickUrl(img.attr(attr));
      if (u) return u;
    }
    const srcset = img.attr("data-srcset") || img.attr("srcset");
    if (srcset) {
      const first = srcset.split(",")[0]?.trim().split(/\s+/)[0];
      const u = pickUrl(first);
      if (u) return u;
    }
  }
  // Check <picture><source srcset>
  const sources = $el.find("picture source");
  for (let i = 0; i < sources.length; i++) {
    const ss = $(sources[i]).attr("data-srcset") || $(sources[i]).attr("srcset");
    if (ss) {
      const first = ss.split(",")[0]?.trim().split(/\s+/)[0];
      const u = pickUrl(first);
      if (u) return u;
    }
  }
  // Check inline background-image: url(...)
  const bgNodes = $el.find("[style*='background']").addBack("[style*='background']");
  for (let i = 0; i < bgNodes.length; i++) {
    const style = $(bgNodes[i]).attr("style") || "";
    const m = style.match(/url\(\s*['"]?([^'")]+)['"]?\s*\)/i);
    if (m) {
      const u = pickUrl(m[1]);
      if (u) return u;
    }
  }
  return "";
}

function discoverSplashEntryUrls(html, baseUrl) {
  const $ = cheerio.load(html);
  const origin = new URL(baseUrl).origin;
  const scored = [];
  const seen = new Set([baseUrl]);
  $("a[href]").each((_, el) => {
    const rawHref = $(el).attr("href") || "";
    const abs = resolveUrl(rawHref, baseUrl);
    if (!abs || !abs.startsWith(origin) || seen.has(abs)) return;
    const p = new URL(abs).pathname.toLowerCase().replace(/\/+$/, "");
    const text = decodeHtml($(el).text()).toLowerCase();
    const cls = String($(el).attr("class") || "").toLowerCase();
    let score = 0;
    if (/^\/(go|home|browse|latest|gallery|galleries|manga|hentai|doujinshi|doujin|comics|read)$/.test(p)) score += 60;
    if (/(enter|18\+|older|doujinshi|browse|latest|start reading|view all|home)/.test(text)) score += 40;
    if (/(btn|button|cta|enter|primary)/.test(cls)) score += 20;
    if (score >= 40) {
      seen.add(abs);
      scored.push({ url: abs, score });
    }
  });
  scored.sort((a, b) => b.score - a.score);
  return scored.slice(0, 4).map((x) => x.url);
}

function extractCardsWithDom(html, bp) {
  const $ = cheerio.load(html);
  const origin = new URL(bp.baseUrl).origin;
  const prefix = (bp.galleryPrefix || "").toLowerCase();
  const referer = bp.useReferer === false ? "" : bp.baseUrl;
  const out = [];
  const seen = new Set();

  $("a[href]").each((_, el) => {
    if (out.length >= 36) return false;
    const $a = $(el);
    const abs = resolveUrl($a.attr("href") || "", bp.browseUrl || bp.baseUrl);
    if (!abs || !abs.startsWith(origin)) return;
    let pathname;
    try { pathname = new URL(abs).pathname; } catch { return; }

    if (prefix) {
      if (!pathname.toLowerCase().startsWith(prefix)) return;
      const rest = pathname.slice(prefix.length).replace(/^\/+|\/+$/g, "");
      if (!rest || rest.includes("/")) return;
    } else {
      const segs = pathname.replace(/^\/+|\/+$/g, "").split("/").filter(Boolean);
      if (segs.length < 2 || NAV_PREFIX_BLOCKLIST.has(segs[0].toLowerCase())) return;
    }

    const id = pathname.replace(/^\/+|\/+$/g, "");
    if (seen.has(id)) return;

    // Look for cover inside <a> first, then inside the closest card wrapper
    let rawCover = extractImgFromElement($, el, bp.browseUrl || bp.baseUrl);
    const $card = $a.closest("article, li, .gallery, .gallery_item, .thumb, .preview_item, .page-item-detail, .bsx, .item, .card, .book-item, .manga-item");
    if (!rawCover && $card.length) {
      rawCover = extractImgFromElement($, $card[0], bp.browseUrl || bp.baseUrl);
    }
    if (!rawCover) return;

    const titleAttr = $a.attr("data-title") || $a.attr("aria-label") || $a.attr("title") || "";
    const altAttr = $a.find("img").first().attr("alt") || ($card.length ? $card.find("img").first().attr("alt") : "") || "";
    const captionText = $card.length
      ? decodeHtml($card.find(".caption, .title, .g_title, .post-title, h2, h3, h4, h5").first().text())
      : "";
    const ownText = decodeHtml($a.text());
    let title = decodeHtml(
      titleAttr ||
      (captionText.length >= 3 && captionText.length <= 200 ? captionText : "") ||
      (ownText.length >= 3 && ownText.length <= 180 ? ownText : "") ||
      altAttr
    );
    if (!title || /^(read|view|more|chapter\s*\d+|ch\.?\s*\d+)$/i.test(title)) {
      title = id.split("/").pop().replace(/[-_]+/g, " ");
    }

    seen.add(id);
    const artistM = title.match(/^\[([^\]]+)\]/);
    out.push({
      id,
      source: bp.id,
      title,
      artist: artistM ? artistM[1].trim() : "",
      coverUrl: proxyImg(rawCover, referer),
      pages: 0,
      language: /english/i.test(title) ? "en" : /japanese/i.test(title) ? "ja" : "en",
      tags: [],
    });
  });

  return out;
}

function extractGenericCards(html, bp) {
  const domCards = extractCardsWithDom(html, bp);
  if (domCards.length > 0) return domCards;
  // Regex fallback if DOM structure was unusual
  const origin = new URL(bp.baseUrl).origin;
  const bodyIdx = html.search(/<body/i);
  const body = bodyIdx >= 0 ? html.slice(bodyIdx) : html;
  const out = [];
  const seen = new Set();
  const prefix = bp.galleryPrefix || "";
  const referer = bp.useReferer === false ? "" : bp.baseUrl;

  const anchorRe = /<a\b[^>]*href=['"]([^'"#?]+)['"][^>]*>([\s\S]{0,2200}?)<\/a>/gi;
  let m;
  while ((m = anchorRe.exec(body)) !== null) {
    const abs = resolveUrl(m[1], bp.baseUrl);
    if (!abs || !abs.startsWith(origin)) continue;
    const u = new URL(abs);
    const pathname = u.pathname;
    if (prefix) {
      if (!pathname.toLowerCase().startsWith(prefix.toLowerCase())) continue;
      const rest = pathname.slice(prefix.length).replace(/^\/+|\/+$/g, "");
      if (!rest || rest.includes("/")) continue;
    } else {
      const segs = pathname.replace(/^\/+|\/+$/g, "").split("/").filter(Boolean);
      if (segs.length < 2 || NAV_PREFIX_BLOCKLIST.has(segs[0].toLowerCase())) continue;
    }

    const id = pathname.replace(/^\/+|\/+$/g, "");
    if (seen.has(id)) continue;

    const inner = m[2];
    const ctxStart = Math.max(0, m.index - 220);
    const ctxEnd = Math.min(body.length, anchorRe.lastIndex + 450);
    const ctx = body.slice(ctxStart, ctxEnd);

    const imgM =
      inner.match(/(?:data-lazy-src|data-src|data-original|src)=['"]((?:https?:)?\/\/[^'"]+\.(?:jpg|jpeg|png|webp)[^'"]*)['"]/i) ||
      ctx.match(/(?:data-lazy-src|data-src|data-original|src)=['"]((?:https?:)?\/\/[^'"]+\.(?:jpg|jpeg|png|webp)[^'"]*)['"]/i);
    const rawCover = imgM ? resolveUrl(imgM[1], bp.baseUrl) : "";
    if (!rawCover || CHROME_IMG_RE.test(rawCover)) continue;

    const titleAttr =
      m[0].match(/data-title=['"]([^'"]{3,220})['"]/i)?.[1] ||
      m[0].match(/aria-label=['"]([^'"]{3,220})['"]/i)?.[1] ||
      m[0].match(/title=['"]([^'"]{3,220})['"]/i)?.[1] || "";
    const altAttr = inner.match(/alt=['"]([^'"]{3,220})['"]/i)?.[1] || "";
    const innerText = decodeHtml(inner.replace(/<[^>]+>/g, ""));
    let title = decodeHtml(titleAttr || (innerText.length >= 3 && innerText.length <= 180 ? innerText : "") || altAttr);
    if (!title || title.length < 2) {
      const hM = ctx.match(/<h[2-5][^>]*>([\s\S]{3,220}?)<\/h[2-5]>/i);
      if (hM) title = decodeHtml(hM[1].replace(/<[^>]+>/g, ""));
    }
    if (!title || /^(read|view|more|chapter\s*\d+|ch\.?\s*\d+)$/i.test(title)) {
      title = id.split("/").pop().replace(/[-_]+/g, " ");
    }

    seen.add(id);
    const artistM = title.match(/^\[([^\]]+)\]/);
    out.push({
      id,
      source: bp.id,
      title,
      artist: artistM ? artistM[1].trim() : "",
      coverUrl: proxyImg(rawCover, referer),
      pages: 0,
      language: /english/i.test(title) ? "en" : /japanese/i.test(title) ? "ja" : "en",
      tags: [],
    });
    if (out.length >= 36) break;
  }
  return out;
}

function naturalPageSort(a, b) {
  const numA = parseInt((a.match(/(\d+)(?:\.[a-z0-9]+)?(?:\?.*)?$/i) || [])[1] || "0", 10);
  const numB = parseInt((b.match(/(\d+)(?:\.[a-z0-9]+)?(?:\?.*)?$/i) || [])[1] || "0", 10);
  if (numA !== numB) return numA - numB;
  return a.localeCompare(b);
}

// Directory-Cluster Page Extractor: works on HTML, lazy-loaded <img>, WP-manga, ts_reader JSON, and <script> arrays!
function extractPagesByCluster(html, baseUrl) {
  // 1. Check for nhentai-clone g_th first
  const gthM = html.match(/g_th\s*=\s*\$\.parseJSON\('([^']+)'\)/i) || html.match(/var\s+g_th\s*=\s*(\{[^;]+\})/i);
  const dirM = html.match(/id=['"]load_dir['"][^>]*value=['"]([^'"]+)['"]/i);
  const lidM = html.match(/id=['"]load_id['"][^>]*value=['"]([^'"]+)['"]/i);
  if (gthM && dirM && lidM) {
    const cdnM = html.match(/(?:data-src|src)=['"]((?:https?:)?\/\/[^/'"]+)\/\d+\/\d+\/(?:cover|\d+t)\./i);
    if (cdnM) {
      try {
        const parsed = JSON.parse(gthM[1]);
        const pagesMap = (parsed && typeof parsed.fl === "object" && parsed.fl) ? parsed.fl : parsed;
        const extMap = { j: "jpg", p: "png", g: "gif", w: "webp" };
        const hostBase = cdnM[1].replace(/^\/\//, "https://");
        const nums = Object.keys(pagesMap).map(Number).filter((n) => !Number.isNaN(n) && n > 0).sort((a, b) => a - b);
        const out = nums.slice(0, 140).map((n) => {
          const meta = String(pagesMap[String(n)] || "j");
          return `${hostBase}/${dirM[1]}/${lidM[1]}/${n}.${extMap[meta[0]] || "jpg"}`;
        });
        if (out.length >= 2) return out;
      } catch {}
    }
  }

  // 2. Check for Themesia ts_reader.run({"sources":[{"images":[...]}]})
  const tsM = html.match(/ts_reader\.run\(\s*(\{[\s\S]{0,60000}?\})\s*\)/i);
  if (tsM) {
    try {
      const obj = JSON.parse(tsM[1]);
      const imgs = obj?.sources?.[0]?.images;
      if (Array.isArray(imgs) && imgs.length >= 2) {
        return imgs.map((u) => resolveUrl(u, baseUrl)).filter(Boolean).slice(0, 140);
      }
    } catch {}
  }

  // 3. Universal Directory-Cluster Extractor across entire document (HTML + inline JSON scripts)
  const rawUrls = [];
  for (const m of html.matchAll(/(?:https?:\\?\/\\?\/|\/\/)[^"'\s<>\\)]+?\.(?:jpg|jpeg|png|webp)(?:\?[^"'\s<>\\)]*)?/gi)) {
    const u = resolveUrl(m[0], baseUrl);
    if (!u || CHROME_IMG_RE.test(u) || PAGE_ONLY_SKIP_RE.test(u)) continue;
    // Skip obvious thumbnail variants like -150x150, -300x400, 1t.jpg
    if (/-\d{2,3}x\d{2,3}\.(?:jpg|jpeg|png|webp)/i.test(u)) continue;
    if (/\/\d+t\.(?:jpg|jpeg|png|webp)(?:\?|$)/i.test(u)) continue;
    rawUrls.push(u);
  }
  const unique = [...new Set(rawUrls)];
  const clusters = new Map();
  for (const u of unique) {
    const dir = u.replace(/\/[^/]+$/, "");
    if (!clusters.has(dir)) clusters.set(dir, []);
    clusters.get(dir).push(u);
  }
  const ranked = [...clusters.entries()]
    .filter(([, list]) => list.length >= 3)
    .sort((a, b) => b[1].length - a[1].length);

  if (ranked.length > 0) {
    const best = ranked[0][1];
    const numericCount = best.filter((u) => /\/\D*\d+\.(?:jpg|jpeg|png|webp)(?:\?|$)/i.test(u)).length;
    if (numericCount >= best.length * 0.7) {
      best.sort(naturalPageSort);
    }
    return best.slice(0, 140);
  }

  // 4. nhentai-clone thumb-to-full expansion (e.g. t1.site.com/galleries/123/1t.jpg -> i1.site.com/galleries/123/1.jpg)
  const thumbUrls = [];
  for (const m of html.matchAll(/(?:https?:\\?\/\\?\/|\/\/)[^"'\s<>\\)]+?\/\d+t\.(?:jpg|jpeg|png|webp)/gi)) {
    const u = resolveUrl(m[0], baseUrl);
    if (u && !CHROME_IMG_RE.test(u)) thumbUrls.push(u);
  }
  const uniqThumbs = [...new Set(thumbUrls)];
  if (uniqThumbs.length >= 3) {
    uniqThumbs.sort(naturalPageSort);
    return uniqThumbs.slice(0, 140).map((u) =>
      u
        .replace(/\/\/t(\d*)\./i, "//i$1.")
        .replace(/\/(\d+)t\.(jpg|jpeg|png|webp)$/i, "/$1.$2")
    );
  }
  return [];
}

function findFirstChapterOrReaderUrl(html, galleryUrl) {
  const gUrl = new URL(galleryUrl);
  const gPath = gUrl.pathname.replace(/\/+$/, "");
  const bodyIdx = html.search(/<body/i);
  const body = bodyIdx >= 0 ? html.slice(bodyIdx) : html;
  const subLinks = [];
  for (const m of body.matchAll(/href=['"]([^'"#?]+)['"]/gi)) {
    const abs = resolveUrl(m[1], galleryUrl);
    if (!abs || !abs.startsWith(gUrl.origin)) continue;
    const p = new URL(abs).pathname.replace(/\/+$/, "");
    if (p.startsWith(gPath + "/") && p.length > gPath.length + 1) {
      const tail = p.slice(gPath.length + 1);
      if (/^(?:chapter|ch|ep|read|page|1$|\d+$)/i.test(tail) || !tail.includes("/")) {
        subLinks.push(abs);
      }
    }
  }
  const unique = [...new Set(subLinks)];
  // Prefer chapter-1 / ch-1 / /1/ if multiple chapters exist (Madara often lists newest chapter first)
  const ch1 = unique.find((u) => /(?:chapter[-_]?0*1|ch[-_]?0*1|\/1)\/?$/i.test(u));
  return ch1 || unique[unique.length - 1] || unique[0] || "";
}

async function browseCustomSource(bp, page = 1, sort = "latest", lang = "all", query = "", warpFetch = null) {
  if (bp.engine === "mangadex_api") {
    return await browseMangaDex(bp, page, sort, lang, query);
  }
  const q = String(query || "").trim();
  let url = bp.browseUrl || bp.baseUrl;
  if (q && bp.searchPattern) {
    url = bp.searchPattern.replace("{q}", encodeURIComponent(q));
    if (page > 1) {
      url += (url.includes("?") ? "&" : "?") + `paged=${page}&page=${page}`;
    }
  } else if (page > 1 && bp.paginationPattern) {
    url = bp.paginationPattern.replace("{page}", String(page));
  }
  const html = await fastFetchText(url, { Referer: bp.browseUrl || bp.baseUrl }, warpFetch);
  if (!html) return [];
  return extractGenericCards(html, bp);
}

async function detailCustomSource(bp, id, warpFetch = null) {
  if (bp.engine === "mangadex_api") {
    return await detailMangaDex(bp, id);
  }
  const cleanId = String(id || "").replace(/^\/+/, "");
  if (!cleanId) return null;
  const galleryUrl = resolveUrl(`/${cleanId}/`, bp.baseUrl);
  const html = await fastFetchText(galleryUrl, { Referer: bp.browseUrl || bp.baseUrl }, warpFetch);
  if (!html) return null;
  const referer = bp.useReferer === false ? "" : bp.baseUrl;

  const titleM = html.match(/<h1[^>]*>([\s\S]*?)<\/h1>/i) || html.match(/<meta[^>]+property=['"]og:title['"][^>]+content=['"]([^'"]+)['"]/i);
  const title = decodeHtml((titleM ? titleM[1] : "").replace(/<[^>]+>/g, "")) || cleanId.split("/").pop();
  const coverM = html.match(/<meta[^>]+property=['"]og:image['"][^>]+content=['"]([^'"]+)['"]/i);
  const rawCover = coverM ? resolveUrl(coverM[1], galleryUrl) : "";

  const tags = [];
  for (const m of html.matchAll(/<a[^>]+(?:rel=['"]tag['"]|href=['"][^'"]*\/(?:tag|hentai-tag|genre|hentai-genre)\/[^'"]+['"])[^>]*>([\s\S]{0,160}?)<\/a>/gi)) {
    const t = decodeHtml(m[1].replace(/<span[^>]*>[\s\S]*?<\/span>/gi, "").replace(/<[^>]+>/g, "")).toLowerCase();
    if (t && t.length <= 32 && !/^\(?[\d,]+\)?$/.test(t)) tags.push(t);
  }
  const artistM = html.match(/<a[^>]+href=['"][^'"]*\/(?:artist|author|manga-author)\/[^'"]+['"][^>]*>([\s\S]{0,120}?)<\/a>/i);
  const artist = artistM ? decodeHtml(artistM[1].replace(/<[^>]+>/g, "")) : (title.match(/^\[([^\]]+)\]/)?.[1] || "");

  let rawPages = extractPagesByCluster(html, galleryUrl);
  if (rawPages.length === 0) {
    let chapterUrl = findFirstChapterOrReaderUrl(html, galleryUrl);
    // Madara AJAX chapter list fallback (POST {galleryUrl}ajax/chapters/)
    if (!chapterUrl && bp.engine === "wp_madara") {
      try {
        const ajaxResp = await fetch(`${galleryUrl.replace(/\/+$/, "")}/ajax/chapters/`, {
          method: "POST",
          headers: { "User-Agent": ART_UA, Referer: galleryUrl, "X-Requested-With": "XMLHttpRequest" },
          signal: AbortSignal.timeout(8000),
        });
        if (ajaxResp.ok) {
          const ajaxHtml = await ajaxResp.text();
          chapterUrl = findFirstChapterOrReaderUrl(ajaxHtml, galleryUrl);
        }
      } catch {}
    }
    if (chapterUrl) {
      const chHtml = await fastFetchText(chapterUrl, { Referer: galleryUrl }, warpFetch);
      if (chHtml) {
        rawPages = extractPagesByCluster(chHtml, chapterUrl);
      }
    }
  }

  const pageUrls = rawPages.map((u) => proxyImg(u, referer));
  return {
    id: cleanId,
    source: bp.id,
    title,
    artist,
    coverUrl: proxyImg(rawCover || rawPages[0] || "", referer),
    pagesCount: pageUrls.length,
    language: tags.includes("japanese") ? "ja" : "en",
    tags: [...new Set(tags)].slice(0, 40),
    pageUrls,
  };
}

async function probeImageHeaders(imgUrl, siteBaseUrl) {
  for (const useReferer of [true, false]) {
    try {
      const headers = { "User-Agent": ART_UA };
      if (useReferer) headers.Referer = siteBaseUrl;
      const r = await fetch(imgUrl, { headers, signal: AbortSignal.timeout(8000), redirect: "follow" });
      const ct = (r.headers.get("content-type") || "").toLowerCase();
      if (r.ok && (ct.startsWith("image/") || ct.includes("octet-stream"))) {
        return { ok: true, useReferer, status: r.status, contentType: ct };
      }
    } catch {}
  }
  return { ok: false, useReferer: true, status: 0, contentType: "" };
}

export async function probeAndAddCustomSource(rawUrl, redis, warpFetch) {
  let parsedUrl;
  try {
    const normalized = /^https?:\/\//i.test(rawUrl) ? rawUrl.trim() : `https://${rawUrl.trim()}`;
    parsedUrl = new URL(normalized);
  } catch {
    return { ok: false, error: "Invalid URL format. Example: /source https://hentai4free.net/" };
  }
  const baseUrl = `${parsedUrl.origin}/`;
  const hostClean = parsedUrl.hostname.replace(/^www\./i, "").toLowerCase();

  // 0. API-First Official Adapter: MangaDex
  if (hostClean === "mangadex.org" || hostClean.endsWith(".mangadex.org")) {
    const candidate = {
      id: "mangadex",
      name: "MangaDex",
      host: "mangadex.org",
      baseUrl: "https://mangadex.org/",
      browseUrl: "https://mangadex.org/",
      version: "v5",
      languages: ["All", "en", "ja", "zh"],
      accentHex: "#FF6740",
      badge: "MD",
      subtitle: "mangadex.org · Official API",
      iconUrl: "https://www.google.com/s2/favicons?domain=mangadex.org&sz=128",
      engine: "mangadex_api",
      useReferer: true,
      enabled: true,
      addedAt: Date.now(),
    };
    const items = await browseMangaDex(candidate, 1, "popular", "en", "");
    if (items.length === 0) {
      return { ok: false, error: "MangaDex API returned 0 items (API may be temporarily down)." };
    }
    let testedDetail = null;
    for (const s of items.slice(0, 4)) {
      const det = await detailMangaDex(candidate, s.id);
      if (det && det.pageUrls && det.pageUrls.length >= 2) { testedDetail = det; break; }
    }
    if (!testedDetail) {
      return { ok: false, error: "MangaDex API reachable, but sample chapters returned 0 readable pages." };
    }
    const store = loadCustomStoreSync();
    store.custom = (store.custom || []).filter((c) => c.id !== candidate.id);
    store.custom.push(candidate);
    await saveCustomStore(store);
    return {
      ok: true,
      source: candidate,
      stats: {
        galleriesFound: items.length,
        sampleTitle: testedDetail.title,
        samplePages: testedDetail.pageUrls.length,
        engine: "mangadex_api",
        useReferer: true,
        hasLogo: true,
      },
    };
  }

  // 1. Fetch homepage with status diagnostics
  const homeRes = await fastFetchWithMeta(baseUrl, { Referer: baseUrl }, warpFetch, 14000);
  if (!homeRes.ok || !homeRes.text || homeRes.text.length < 400) {
    const statusHint = homeRes.status ? ` (HTTP ${homeRes.status})` : " (network timeout / unreachable)";
    return { ok: false, error: `Could not reach ${parsedUrl.hostname}${statusHint}.` };
  }
  let html = homeRes.text;
  let browseUrl = homeRes.finalUrl || baseUrl;

  if (/Just a moment\.\.\.|cf-turnstile|Attention Required! \| Cloudflare/i.test(html) && html.length < 30000) {
    return { ok: false, error: `${parsedUrl.hostname} is protected by an interactive Cloudflare Turnstile / anti-bot challenge and cannot be added automatically.` };
  }

  // 2. Extract site metadata & logo from homepage
  const meta = extractSiteMeta(html, baseUrl);
  const rawLogo = extractBestLogo(html, baseUrl);

  const buildCandidate = (pageHtml, pageUrl) => {
    const galleryPrefix = detectDominantGalleryPrefix(pageHtml, pageUrl);
    const searchPattern = detectSearchPattern(pageHtml, pageUrl);
    const paginationPattern = detectPaginationPattern(pageHtml, pageUrl);
    const engine = /wp-manga|page-item-detail/i.test(pageHtml)
      ? "wp_madara"
      : /ts_reader\.run/i.test(pageHtml)
        ? "wp_themesia"
        : /g_th\s*=|load_dir|\/g\/\d+\//i.test(pageHtml)
          ? "nhentai_clone"
          : "smart_generic";
    return {
      id: meta.id,
      name: meta.name,
      host: meta.host,
      baseUrl,
      browseUrl: pageUrl,
      version: "v1",
      languages: ["All", "en"],
      accentHex: meta.accentHex,
      badge: meta.badge,
      subtitle: `${meta.host} · Auto`,
      iconUrl: rawLogo ? proxyImg(rawLogo, baseUrl) : "",
      engine,
      galleryPrefix,
      searchPattern,
      paginationPattern,
      useReferer: true,
      enabled: true,
      addedAt: Date.now(),
    };
  };

  let candidate = buildCandidate(html, browseUrl);
  let items = extractGenericCards(html, candidate);

  // 2b. Splash / Landing-Page Auto-Follower (handles sites like nhentai.to/go, nhentai.website/go, /home, /browse!)
  if (items.length === 0) {
    const entryUrls = discoverSplashEntryUrls(html, baseUrl);
    for (const entryUrl of entryUrls) {
      const entryRes = await fastFetchWithMeta(entryUrl, { Referer: baseUrl }, warpFetch, 12000);
      if (!entryRes.ok || !entryRes.text || entryRes.text.length < 500) continue;
      if (/Just a moment\.\.\.|cf-turnstile/i.test(entryRes.text) && entryRes.text.length < 30000) continue;
      const tryCand = buildCandidate(entryRes.text, entryRes.finalUrl || entryUrl);
      const tryItems = extractGenericCards(entryRes.text, tryCand);
      if (tryItems.length > 0) {
        html = entryRes.text;
        browseUrl = entryRes.finalUrl || entryUrl;
        candidate = tryCand;
        items = tryItems;
        break;
      }
    }
  }

  if (items.length === 0) {
    const isSpa = /__NEXT_DATA__|__NUXT__|<div id="(?:app|root|__nuxt)">\s*<\/div>/i.test(html);
    const reason = isSpa
      ? `${meta.host} is a client-side JavaScript SPA with no public API detected.`
      : `Reached ${meta.host} (HTTP ${homeRes.status}), checked homepage + splash links, but found 0 gallery cards (engine: ${candidate.engine}).`;
    return { ok: false, error: reason };
  }

  // Try up to 3 sample galleries in case the first is a promo/announcement post
  let testedDetail = null;
  let testedRawPage = "";
  for (const sample of items.slice(0, 3)) {
    const det = await detailCustomSource(candidate, sample.id, warpFetch);
    if (det && det.pageUrls && det.pageUrls.length >= 2) {
      testedDetail = det;
      // Unwrap proxy URL to probe raw CDN headers
      const m = det.pageUrls[0].match(/[?&]url=([^&]+)/);
      testedRawPage = m ? decodeURIComponent(m[1]) : det.pageUrls[0];
      break;
    }
  }
  if (!testedDetail || !testedRawPage) {
    return { ok: false, error: `Found ${items.length} galleries on ${meta.host}, but could not extract readable manga pages (may use custom JS/canvas scrambling).` };
  }

  // 4. Auto-tune CDN Referer header
  const imgProbe = await probeImageHeaders(testedRawPage, baseUrl);
  if (!imgProbe.ok) {
    return { ok: false, error: `Extracted ${testedDetail.pageUrls.length} pages from ${meta.host}, but the image CDN blocked direct proxy downloads.` };
  }
  candidate.useReferer = imgProbe.useReferer;
  if (rawLogo) {
    candidate.iconUrl = proxyImg(rawLogo, imgProbe.useReferer ? baseUrl : "");
  }

  // 4b. Auto-verify & self-heal Search URL (e.g. if ?s={q}&post_type=wp-manga 403s, auto-fallback to ?s={q})
  const searchCandidates = [...new Set([
    candidate.searchPattern,
    `${parsedUrl.origin}/?s={q}`,
    `${parsedUrl.origin}/search/?q={q}`,
  ].filter(Boolean))];
  for (const pat of searchCandidates) {
    const testHtml = await fastFetchText(pat.replace("{q}", "big"), { Referer: baseUrl }, warpFetch, 8000);
    if (testHtml && extractGenericCards(testHtml, candidate).length > 0) {
      candidate.searchPattern = pat;
      break;
    }
  }

  // 4c. Auto-verify & pick the exact Page-2 pagination URL that returns NEW galleries (guarantees infinite scroll!)
  const p1Ids = new Set(items.map((x) => x.id));
  const pagCandidates = detectPaginationCandidates(html, browseUrl);
  for (const pat of pagCandidates.slice(0, 5)) {
    const p2Url = pat.replace("{page}", "2");
    const p2Html = await fastFetchText(p2Url, { Referer: browseUrl }, warpFetch, 8000);
    if (!p2Html) continue;
    const p2Items = extractGenericCards(p2Html, candidate);
    const freshCount = p2Items.filter((x) => !p1Ids.has(x.id)).length;
    if (freshCount >= 3) {
      candidate.paginationPattern = pat;
      break;
    }
  }

  // 5. Persist to custom_art_sources.json (replacing existing if same id)
  const store = loadCustomStoreSync();
  store.custom = (store.custom || []).filter((c) => c.id !== candidate.id);
  store.custom.push(candidate);
  await saveCustomStore(store);

  // Clear any stale cache keys for this source
  if (redis) {
    try {
      const keys = await redis.keys(`art:*:${candidate.id}:*`);
      if (keys.length > 0) await redis.del(...keys);
    } catch {}
  }

  return {
    ok: true,
    source: candidate,
    stats: {
      galleriesFound: items.length,
      sampleTitle: testedDetail.title,
      samplePages: testedDetail.pageUrls.length,
      engine: candidate.engine,
      useReferer: imgProbe.useReferer,
      hasLogo: Boolean(candidate.iconUrl),
    },
  };
}

export async function toggleArtSource(sourceId, enabled) {
  const id = String(sourceId || "").trim().toLowerCase();
  const store = loadCustomStoreSync();
  const isBuiltin = BUILTIN_ART_SOURCES.some((s) => s.id === id);
  if (isBuiltin) {
    const set = new Set(store.disabledBuiltins || []);
    if (enabled) set.delete(id);
    else set.add(id);
    store.disabledBuiltins = [...set];
    await saveCustomStore(store);
    return { ok: true, id, enabled: !set.has(id), builtin: true };
  }
  const custom = (store.custom || []).find((c) => c.id === id);
  if (!custom) return { ok: false, error: "source_not_found" };
  custom.enabled = Boolean(enabled);
  await saveCustomStore(store);
  return { ok: true, id, enabled: custom.enabled, builtin: false };
}

export async function removeCustomArtSource(sourceId) {
  const id = String(sourceId || "").trim().toLowerCase();
  const store = loadCustomStoreSync();
  const before = (store.custom || []).length;
  store.custom = (store.custom || []).filter((c) => c.id !== id);
  if (store.custom.length === before) return { ok: false, error: "source_not_found" };
  await saveCustomStore(store);
  return { ok: true, id };
}

// ============================================================================
// UNIFIED HANDLERS
// ============================================================================
export async function handleArtBrowse(queryObj, redis, warpFetch) {
  const source = String(queryObj?.source || "nhentai").toLowerCase().trim();
  const page = Math.max(1, parseInt(queryObj?.page || "1", 10) || 1);
  const sort = String(queryObj?.sort || "latest").toLowerCase().trim();
  const lang = String(queryObj?.lang || "all").toLowerCase().trim();
  const q = String(queryObj?.q || "").trim();

  const cacheKey = `art:b:v5:${source}:${sort}:${lang}:${page}:${q.toLowerCase().slice(0, 40)}`;
  const cached = await redis.get(cacheKey).catch(() => null);
  if (cached) return JSON.parse(cached);

  let items = [];
  try {
    if (source === "nhentai") items = await browseNhentai(page, sort, lang, q, warpFetch);
    else if (source === "ehentai") items = await browseEHentai(page, sort, lang, q, warpFetch, redis);
    else if (source === "hitomi") items = await browseHitomi(page, sort, lang, q);
    else if (source === "hentaifox") items = await browseHentaiFox(page, sort, lang, q, warpFetch);
    else if (source === "asmhentai") items = await browseAsmHentai(page, sort, lang, q, warpFetch);
    else {
      const custom = findCustomSource(source);
      if (custom) items = await browseCustomSource(custom, page, sort, lang, q, warpFetch);
    }
  } catch {}

  const out = { ok: true, source, page, items, nextPage: items.length >= 8 ? page + 1 : null };
  if (items.length > 0) await redis.set(cacheKey, JSON.stringify(out), "EX", 180).catch(() => {});
  return out;
}

export async function handleArtSearch(queryObj, redis, warpFetch) {
  const q = String(queryObj?.q || "").trim();
  const lang = String(queryObj?.lang || "all").toLowerCase().trim();
  const catalog = getArtSourcesCatalog(false);
  const rawSources = String(queryObj?.sources || catalog.map((c) => c.id).join(","))
    .split(",")
    .map((s) => s.trim().toLowerCase())
    .filter((s) => catalog.some((c) => c.id === s));
  const sources = rawSources.length > 0 ? rawSources : catalog.map((c) => c.id);

  const groups = await Promise.all(
    sources.map(async (srcId) => {
      const res = await handleArtBrowse({ source: srcId, page: 1, sort: q ? "latest" : "popular", lang, q }, redis, warpFetch);
      const meta = catalog.find((c) => c.id === srcId);
      return {
        source: srcId,
        name: meta?.name || srcId,
        badge: meta?.badge || srcId.toUpperCase(),
        accentHex: meta?.accentHex || "#E11D48",
        iconUrl: meta?.iconUrl || "",
        items: (res.items || []).slice(0, 12),
      };
    })
  );
  return { ok: true, query: q, groups: groups.filter((g) => g.items.length > 0) };
}

export async function handleArtDetail(queryObj, redis, warpFetch) {
  const source = String(queryObj?.source || "nhentai").toLowerCase().trim();
  const id = String(queryObj?.id || "").trim();
  if (!id) return { ok: false, error: "missing_id" };
  const cacheKey = `art:d:v3:${source}:${id}`;
  const cached = await redis.get(cacheKey).catch(() => null);
  if (cached) return JSON.parse(cached);

  let detail = null;
  try {
    if (source === "nhentai") detail = await detailNhentai(id, warpFetch);
    else if (source === "ehentai") detail = await detailEHentai(id, warpFetch);
    else if (source === "hitomi") detail = await detailHitomi(id);
    else if (source === "hentaifox") detail = await detailHentaiFox(id, warpFetch);
    else if (source === "asmhentai") detail = await detailAsmHentai(id, warpFetch);
    else {
      const custom = findCustomSource(source);
      if (custom) detail = await detailCustomSource(custom, id, warpFetch);
    }
  } catch {}

  if (!detail) return { ok: false, error: "not_found" };
  const out = { ok: true, ...detail };
  if (detail.pageUrls && detail.pageUrls.length > 0) {
    await redis.set(cacheKey, JSON.stringify(out), "EX", 1800).catch(() => {});
  }
  return out;
}
