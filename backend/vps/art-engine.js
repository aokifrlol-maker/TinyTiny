// Multi-Source Art / Doujinshi Engine for FeedFap (VPS)
// Sources: nhentai (nhentai.xxx), E-Hentai (e-hentai.org), Hitomi (hitomi.la), HentaiFox (hentaifox.com), ASMHentai (asmhentai.com)

const WORKER_BASE = "https://tinytiny-license.aokifrlol.workers.dev";
const ART_UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";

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
    .replace(/&nbsp;/g, " ")
    .replace(/\s+/g, " ")
    .trim();
}

export const ART_SOURCES_CATALOG = [
  {
    id: "nhentai",
    name: "nhentai",
    version: "v17",
    languages: ["All", "en", "ja", "zh"],
    rating: "18+",
    accentHex: "#ED2553",
    badge: "NH",
    subtitle: "Multi-Language · Doujinshi",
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
  },
];

async function fastFetchText(url, headers = {}, warpFetch = null, timeoutMs = 10000) {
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
  const blocks = html.split(/class="gallery_item"/i).slice(1);
  for (const blk of blocks) {
    const idM = blk.match(/href="\/g\/(\d+)\//i);
    if (!idM) continue;
    const id = idM[1];
    if (seen.has(id)) continue;
    seen.add(id);
    const imgM = blk.match(/data-src="(https?:\/\/[^"]+)"/i) || blk.match(/src="(https?:\/\/[^"]+\.(?:jpg|jpeg|png|webp)[^"]*)"/i);
    const titleM = blk.match(/class="caption"[^>]*>([\s\S]*?)<\/div>/i) || blk.match(/alt="([^"]+)"/i);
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
  const coverM = html.match(/class="cover"[\s\S]{0,400}?(?:data-src|src)="((?:https?:)?\/\/[^"]+)"/i);
  const rawCover = coverM ? coverM[1].replace(/^\/\//, "https://") : "";

  // Extract real tag names from nhentai.xxx (<a class="tag_btn" href="/tag/..."><span class="tag_name">...</span>)
  const tags = [];
  for (const m of html.matchAll(/href="\/tag\/[^"]+"[^>]*>[\s\S]{0,180}?class="tag_name"[^>]*>([^<]+)</gi)) {
    const t = decodeHtml(m[1]).toLowerCase();
    if (t && !/^\d+$/.test(t)) tags.push(t);
  }
  const artistM = html.match(/href="\/artist\/[^"]+"[^>]*>[\s\S]{0,180}?class="tag_name"[^>]*>([^<]+)</i);
  const artist = artistM ? decodeHtml(artistM[1]) : (title.match(/^\[([^\]]+)\]/)?.[1] || "");

  // Extract gallery pages from g_th (note: nhentai.xxx wraps it inside {"fl": {"1": "w,1280,1807", ...}}!)
  const pages = [];
  const gthM = html.match(/g_th\s*=\s*\$\.parseJSON\('([^']+)'\)/i) || html.match(/var\s+g_th\s*=\s*(\{[^;]+\})/i);
  const loadServerM = html.match(/id="load_server"[^>]*value="([^"]+)"/i);
  const loadDirM = html.match(/id="load_dir"[^>]*value="([^"]+)"/i);
  const loadIdM = html.match(/id="load_id"[^>]*value="([^"]+)"/i);
  const loadPagesM = html.match(/id="load_pages"[^>]*value="(\d+)"/i);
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
      for (const n of nums.slice(0, 120)) {
        const meta = String(pagesMap[String(n)] || "j");
        const ext = extMap[meta[0]] || "jpg";
        pages.push(proxyImg(`https://${host}/${dir}/${lid}/${n}.${ext}`, "https://nhentai.xxx/"));
      }
    } catch {}
  }
  if (pages.length === 0 && loadDirM && loadIdM && loadPagesM) {
    const total = Math.min(120, parseInt(loadPagesM[1], 10) || 0);
    for (let n = 1; n <= total; n++) {
      pages.push(proxyImg(`https://${host}/${loadDirM[1]}/${loadIdM[1]}/${n}.jpg`, "https://nhentai.xxx/"));
    }
  }
  if (pages.length === 0) {
    const thumbMatches = [...html.matchAll(/data-src="((?:https?:)?\/\/[^"]+\/(\d+)t\.(jpg|jpeg|png|webp))"/gi)];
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

async function browseEHentai(page = 1, sort = "latest", lang = "all", query = "", warpFetch = null) {
  let q = String(query || "").trim();
  if (lang === "en" && !/language:english/i.test(q)) q = q ? `${q} language:english` : "language:english";
  else if (lang === "ja" && !/language:japanese/i.test(q)) q = q ? `${q} language:japanese` : "language:japanese";
  else if (lang === "zh" && !/language:chinese/i.test(q)) q = q ? `${q} language:chinese` : "language:chinese";
  let url = "";
  if (sort === "popular" && !q) {
    url = "https://e-hentai.org/popular";
  } else {
    const qs = new URLSearchParams();
    if (q) qs.set("f_search", q);
    if (page > 1) qs.set("next", String(Math.max(1, page - 1)));
    url = `https://e-hentai.org/?${qs.toString()}`;
  }
  const html = await fastFetchText(url, { Referer: "https://e-hentai.org/", Cookie: "nw=1" }, warpFetch);
  if (!html) return [];
  return parseEHentaiCards(html);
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

  // Collect reader page links (first 28 pages resolved in parallel batches of 6 for speed!)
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
let hitomiGgCache = { b: "", o: 0, mMap: new Set(), fetchedAt: 0 };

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

async function browseHitomi(page = 1, sort = "latest", lang = "all", query = "", redis = null) {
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
// 4. HENTAIFOX (hentaifox.com — 200 OK direct from VPS!)
// ============================================================================
function parseHentaiFoxCards(html) {
  const out = [];
  const seen = new Set();
  const blocks = html.split(/class="thumb"/i).slice(1);
  for (const blk of blocks) {
    const idM = blk.match(/href="\/gallery\/(\d+)\//i);
    if (!idM) continue;
    const id = idM[1];
    if (seen.has(id)) continue;
    seen.add(id);
    const imgM = blk.match(/data-src="(https?:\/\/[^"]+)"/i) || blk.match(/src="(https?:\/\/[^"]+\.(?:jpg|jpeg|png|webp)[^"]*)"/i);
    const titleM = blk.match(/class="g_title"[^>]*>[\s\S]*?<a[^>]*>([\s\S]*?)<\/a>/i) || blk.match(/alt="([^"]+)"/i);
    const title = decodeHtml((titleM ? titleM[1] : "").replace(/<[^>]+>/g, "")) || `HentaiFox #${id}`;
    const artistM = title.match(/^\[([^\]]+)\]/);
    out.push({
      id,
      source: "hentaifox",
      title,
      artist: artistM ? artistM[1].trim() : "",
      coverUrl: proxyImg(imgM ? imgM[1] : "", "https://hentaifox.com/"),
      pages: 0,
      language: "en",
      tags: [],
    });
  }
  return out;
}

async function browseHentaiFox(page = 1, sort = "latest", lang = "all", query = "", warpFetch = null) {
  const q = String(query || "").trim();
  const url = q
    ? `https://hentaifox.com/search/?q=${encodeURIComponent(q)}&page=${page}`
    : sort === "popular"
      ? `https://hentaifox.com/pag/${page}/?sort=popular`
      : page <= 1 ? "https://hentaifox.com/" : `https://hentaifox.com/pag/${page}/`;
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
  const coverM = html.match(/class="cover"[\s\S]{0,400}?(?:data-src|src)="(https?:\/\/[^"]+)"/i);
  const tags = [...html.matchAll(/href="\/tag\/[^"]+"[^>]*>([^<]+)</gi)].map((m) => decodeHtml(m[1]).toLowerCase()).filter(Boolean);
  const artistM = html.match(/href="\/artist\/[^"]+"[^>]*>([^<]+)</i);
  const artist = artistM ? decodeHtml(artistM[1]) : (title.match(/^\[([^\]]+)\]/)?.[1] || "");

  const pages = [];
  const gthM = html.match(/g_th\s*=\s*\$\.parseJSON\('([^']+)'\)/i);
  const dirM = html.match(/id="load_dir"[^>]*value="([^"]+)"/i);
  const lidM = html.match(/id="load_id"[^>]*value="([^"]+)"/i);
  if (gthM && dirM && lidM) {
    try {
      const thObj = JSON.parse(gthM[1]);
      const extMap = { j: "jpg", p: "png", g: "gif", w: "webp" };
      const nums = Object.keys(thObj).map(Number).filter((n) => !Number.isNaN(n)).sort((a, b) => a - b);
      for (const n of nums) {
        const meta = String(thObj[String(n)] || "j");
        const ext = extMap[meta[0]] || "jpg";
        pages.push(proxyImg(`https://i2.hentaifox.com/${dirM[1]}/${lidM[1]}/${n}.${ext}`, "https://hentaifox.com/"));
      }
    } catch {}
  }
  return {
    id: cleanId,
    source: "hentaifox",
    title,
    artist,
    coverUrl: proxyImg(coverM ? coverM[1] : "", "https://hentaifox.com/"),
    pagesCount: pages.length,
    language: "en",
    tags: [...new Set(tags)].slice(0, 30),
    pageUrls: pages,
  };
}

// ============================================================================
// 5. ASMHENTAI (asmhentai.com — 200 OK direct from VPS!)
// ============================================================================
function parseAsmHentaiCards(html) {
  const out = [];
  const seen = new Set();
  const blocks = html.split(/class="preview_item"/i).slice(1);
  for (const blk of blocks) {
    const idM = blk.match(/href="\/g\/(\d+)\//i);
    if (!idM) continue;
    const id = idM[1];
    if (seen.has(id)) continue;
    seen.add(id);
    // ASMHentai uses protocol-relative URLs (//images.asmhentai.com/...)!
    const imgM = blk.match(/data-src="((?:https?:)?\/\/[^"]+)"/i) || blk.match(/src="((?:https?:)?\/\/[^"]+\.(?:jpg|jpeg|png|webp)[^"]*)"/i);
    const rawCover = imgM ? imgM[1].replace(/^\/\//, "https://") : "";
    const titleM = blk.match(/class="caption"[^>]*>[\s\S]*?<a[^>]*>([\s\S]*?)<\/a>/i) || blk.match(/alt="([^"]+)"/i);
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
    : page <= 1 ? "https://asmhentai.com/" : `https://asmhentai.com/pag/${page}/`;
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
  const coverM = html.match(/class="cover"[\s\S]{0,400}?(?:data-src|src)="((?:https?:)?\/\/[^"]+)"/i);
  const rawCover = coverM ? coverM[1].replace(/^\/\//, "https://") : "";

  // Strip <span class="gallery_count">(240,801)</span> BEFORE extracting real tag & artist names!
  const tags = [];
  for (const m of html.matchAll(/href="\/tag\/[^"]+"[^>]*>([\s\S]{0,200}?)<\/a>/gi)) {
    const cleanTag = decodeHtml(m[1].replace(/<span[^>]*class="gallery_count"[^>]*>[\s\S]*?<\/span>/gi, "").replace(/<[^>]+>/g, "")).toLowerCase();
    if (cleanTag && !/^\(?[\d,]+\)?$/.test(cleanTag)) tags.push(cleanTag);
  }
  const artistBlock = html.match(/href="\/artist\/[^"]+"[^>]*>([\s\S]{0,200}?)<\/a>/i);
  const parsedArtist = artistBlock
    ? decodeHtml(artistBlock[1].replace(/<span[^>]*class="gallery_count"[^>]*>[\s\S]*?<\/span>/gi, "").replace(/<[^>]+>/g, ""))
    : "";
  const artist = (parsedArtist && !/^\(?[\d,]+\)?$/.test(parsedArtist)) ? parsedArtist : (title.match(/^\[([^\]]+)\]/)?.[1] || "");

  const dirM = html.match(/id="load_dir"[^>]*value="([^"]+)"/i);
  const lidM = html.match(/id="load_id"[^>]*value="([^"]+)"/i);
  const pagesM = html.match(/id="t_pages"[^>]*value="(\d+)"/i);
  const total = pagesM ? Math.min(100, parseInt(pagesM[1], 10)) : 0;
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
// UNIFIED HANDLERS
// ============================================================================
export async function handleArtBrowse(queryObj, redis, warpFetch) {
  const source = String(queryObj?.source || "nhentai").toLowerCase().trim();
  const page = Math.max(1, parseInt(queryObj?.page || "1", 10) || 1);
  const sort = String(queryObj?.sort || "latest").toLowerCase().trim();
  const lang = String(queryObj?.lang || "all").toLowerCase().trim();
  const q = String(queryObj?.q || "").trim();

  const cacheKey = `art:b:v2:${source}:${sort}:${lang}:${page}:${q.toLowerCase().slice(0, 40)}`;
  const cached = await redis.get(cacheKey).catch(() => null);
  if (cached) return JSON.parse(cached);

  let items = [];
  try {
    if (source === "nhentai") items = await browseNhentai(page, sort, lang, q, warpFetch);
    else if (source === "ehentai") items = await browseEHentai(page, sort, lang, q, warpFetch);
    else if (source === "hitomi") items = await browseHitomi(page, sort, lang, q, redis);
    else if (source === "hentaifox") items = await browseHentaiFox(page, sort, lang, q, warpFetch);
    else if (source === "asmhentai") items = await browseAsmHentai(page, sort, lang, q, warpFetch);
  } catch {}

  const out = { ok: true, source, page, items, nextPage: items.length >= 8 ? page + 1 : null };
  if (items.length > 0) await redis.set(cacheKey, JSON.stringify(out), "EX", 180).catch(() => {});
  return out;
}

export async function handleArtSearch(queryObj, redis, warpFetch) {
  const q = String(queryObj?.q || "").trim();
  const lang = String(queryObj?.lang || "all").toLowerCase().trim();
  const rawSources = String(queryObj?.sources || "nhentai,ehentai,hitomi,hentaifox,asmhentai")
    .split(",")
    .map((s) => s.trim().toLowerCase())
    .filter((s) => ART_SOURCES_CATALOG.some((c) => c.id === s));
  const sources = rawSources.length > 0 ? rawSources : ART_SOURCES_CATALOG.map((c) => c.id);

  const groups = await Promise.all(
    sources.map(async (srcId) => {
      const res = await handleArtBrowse({ source: srcId, page: 1, sort: q ? "latest" : "popular", lang, q }, redis, warpFetch);
      const meta = ART_SOURCES_CATALOG.find((c) => c.id === srcId);
      return {
        source: srcId,
        name: meta?.name || srcId,
        badge: meta?.badge || srcId.toUpperCase(),
        accentHex: meta?.accentHex || "#E11D48",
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
  const cacheKey = `art:d:v2:${source}:${id}`;
  const cached = await redis.get(cacheKey).catch(() => null);
  if (cached) return JSON.parse(cached);

  let detail = null;
  try {
    if (source === "nhentai") detail = await detailNhentai(id, warpFetch);
    else if (source === "ehentai") detail = await detailEHentai(id, warpFetch);
    else if (source === "hitomi") detail = await detailHitomi(id);
    else if (source === "hentaifox") detail = await detailHentaiFox(id, warpFetch);
    else if (source === "asmhentai") detail = await detailAsmHentai(id, warpFetch);
  } catch {}

  if (!detail) return { ok: false, error: "not_found" };
  const out = { ok: true, ...detail };
  if (detail.pageUrls && detail.pageUrls.length > 0) {
    await redis.set(cacheKey, JSON.stringify(out), "EX", 1800).catch(() => {});
  }
  return out;
}
