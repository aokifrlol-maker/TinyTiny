// Cloudflare Worker-native Pixiv & Pixiv FANBOX Engine (no VPS required)
// - 120+ EN <-> JP Tag Translation Bridge for SmartTasteEngine & For You
// - Pixiv Ajax API (recommended, following, bookmarks, ranking, search, user, ugoira as still frame)
// - Pixiv FANBOX API (supporting, following, discover/recommended, creator)
// - Guarded KV fbsess token for authenticated downloads.fanbox.cc proxying

export const PIXIV_UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";
const WORKER_BASE = "https://tinytiny-license.aokifrlol.workers.dev";

const MEM_CACHE_MAP = new Map();
const KNOWN_FB_TOKENS = new Set();

export function makeMemCache() {
  return {
    async get(k) {
      const entry = MEM_CACHE_MAP.get(k);
      if (!entry) return null;
      if (entry.exp <= Date.now()) {
        MEM_CACHE_MAP.delete(k);
        return null;
      }
      return entry.v;
    },
    async set(k, v, _ex, ttlSec) {
      if (MEM_CACHE_MAP.size >= 300) {
        const firstKey = MEM_CACHE_MAP.keys().next().value;
        if (firstKey !== undefined) MEM_CACHE_MAP.delete(firstKey);
      }
      const ttl = Math.max(10, Number(ttlSec) || 120);
      MEM_CACHE_MAP.set(k, { v, exp: Date.now() + ttl * 1000 });
    },
  };
}

export function workerFetch(url, opts = {}) {
  return fetch(url, {
    headers: opts.headers || {},
    redirect: "follow",
    signal: AbortSignal.timeout(9000),
  });
}

export const EN_TO_JP_TAGS = {
  milf: "熟女",
  mature: "人妻",
  housewife: "人妻",
  mom: "母親",
  big_breasts: "巨乳",
  boobs: "巨乳",
  tits: "巨乳",
  huge_breasts: "爆乳",
  busty: "巨乳",
  paizuri: "パイズリ",
  titfuck: "パイズリ",
  ass: "お尻",
  big_ass: "巨尻",
  booty: "巨尻",
  thick: "むちむち",
  thighs: "太もも",
  curvy: "むちむち",
  bbw: "ぽっちゃり",
  petite: "貧乳",
  flat_chest: "貧乳",
  futanari: "ふたなり",
  futa: "ふたなり",
  femboy: "男の娘",
  trap: "男の娘",
  trans: "ニューハーフ",
  yuri: "百合",
  lesbian: "百合",
  anal: "アナル",
  blowjob: "フェラ",
  oral: "フェラ",
  deepthroat: "イラマチオ",
  handjob: "手コキ",
  footjob: "足コキ",
  feet: "足裏",
  creampie: "中出し",
  cum: "精液",
  bukkake: "ぶっかけ",
  facial: "顔射",
  ahegao: "アヘ顔",
  orgasm: "絶頂",
  masturbation: "オナニー",
  solo: "ソロ",
  threesome: "3P",
  group: "乱交",
  gangbang: "輪姦",
  harem: "ハーレム",
  bondage: "拘束",
  bdsm: "SM",
  tentacles: "触手",
  monster: "モンスター",
  elf: "エルフ",
  catgirl: "猫耳",
  neko: "猫耳",
  bunny_girl: "バニーガール",
  maid: "メイド",
  nurse: "ナース",
  teacher: "女教師",
  office_lady: "OL",
  swimsuit: "水着",
  bikini: "ビキニ",
  lingerie: "下着",
  stockings: "ストッキング",
  pantyhose: "タイツ",
  cosplay: "コスプレ",
  schoolgirl: "制服",
  uniform: "制服",
  gym: "ブルマ",
  latex: "ラテックス",
  pov: "主観",
  doggy: "後背位",
  cowgirl: "騎乗位",
  missionary: "正常位",
  pregnant: "妊婦",
  lactation: "母乳",
  hypnosis: "催眠",
  mind_break: "堕ち",
  netorare: "NTR",
  ntr: "NTR",
  cheating: "浮気",
  public: "露出",
  outdoor: "野外",
  beach: "ビーチ",
  bath: "お風呂",
  onsen: "温泉",
  blonde: "金髪",
  redhead: "赤髪",
  brunette: "黒髪",
  silver_hair: "銀髪",
  pink_hair: "ピンク髪",
  dark_skin: "褐色",
  tan: "日焼け",
  gyaru: "ギャル",
  goth: "ゴスロリ",
  demon: "悪魔",
  succubus: "サキュバス",
  angel: "天使",
  vampire: "吸血鬼",
  witch: "魔女",
  genshin: "原神",
  pokemon: "ポケモン",
  zelda: "ゼルダの伝説",
  overwatch: "オーバーウォッチ",
  naruto: "NARUTO",
  one_piece: "ワンピース",
  bleach: "BLEACH",
  blue_archive: "ブルーアーカイブ",
  azur_lane: "アズールレーン",
  fate: "FGO",
  nikke: "NIKKE",
  honkai: "崩壊スターレイル",
  hololive: "ホロライブ",
  vtuber: "バーチャルYouTuber",
  hentai: "R-18",
  nsfw: "R-18",
  ecchi: "エッチ",
  uncensored: "無修正",
  gif: "うごイラ",
  animated: "うごイラ",
  gay: "ゲイ",
  yaoi: "BL",
  bara: "ゲイ",
  dick: "ちんこ",
  cock: "ちんこ",
};

const JP_TO_EN_TAGS = {};
for (const [en, jp] of Object.entries(EN_TO_JP_TAGS)) {
  if (!JP_TO_EN_TAGS[jp]) JP_TO_EN_TAGS[jp] = en;
}
Object.assign(JP_TO_EN_TAGS, {
  "R-18": "nsfw",
  "R-18G": "guro",
  "AI生成": "ai_generated",
  "AIイラスト": "ai_generated",
  "StableDiffusion": "ai_generated",
  "NovelAI": "ai_generated",
  "うごイラ": "animated",
  "漫画": "comic",
  "マンガ": "comic",
  "女の子": "female",
  "美少女": "female",
  "男の子": "male",
  "ホモ": "gay",
  "腐向け": "gay",
  "男のみ": "solo_male",
  "ちんぽ": "dick",
  "ペニス": "dick",
  "爆乳": "big_breasts",
  "超乳": "big_breasts",
  "巨尻": "big_ass",
  "美脚": "legs",
  "黒タイツ": "pantyhose",
  "白タイツ": "pantyhose",
  "ニーソ": "stockings",
  "エロ": "nsfw",
  "セックス": "sex",
  "騎乗位": "cowgirl",
  "後背位": "doggy",
  "正常位": "missionary",
  "ふたなり": "futanari",
});

export function translateQueryEnToJp(rawQuery) {
  const clean = String(rawQuery || "").trim();
  if (!clean) return "";
  if (/[\u3040-\u30ff\u4e00-\u9faf]/.test(clean)) return clean;
  const tokens = clean.toLowerCase().replace(/[,+]/g, " ").split(/\s+/).filter(Boolean);
  const mapped = [];
  for (const tok of tokens) {
    if (tok.startsWith("-")) {
      const inner = tok.slice(1).replace(/-/g, "_");
      const jp = EN_TO_JP_TAGS[inner];
      mapped.push(jp ? `-${jp}` : tok);
    } else {
      const key = tok.replace(/-/g, "_");
      mapped.push(EN_TO_JP_TAGS[key] || tok);
    }
  }
  return mapped.join(" ");
}

export function normalizePixivTagsToEn(rawTags = [], tagTranslations = {}) {
  const out = new Set();
  for (const t of rawTags) {
    const s = String(t || "").trim();
    if (!s) continue;
    const mapped = JP_TO_EN_TAGS[s];
    if (mapped) {
      out.add(mapped);
    } else if (tagTranslations && tagTranslations[s]?.en) {
      const en = String(tagTranslations[s].en).toLowerCase().replace(/[^a-z0-9_]+/g, "_").replace(/^_+|_+$/g, "");
      if (en) out.add(en);
    } else if (/^[a-zA-Z0-9_\- ]+$/.test(s)) {
      const clean = s.toLowerCase().replace(/[^a-z0-9_]+/g, "_").replace(/^_+|_+$/g, "");
      if (clean) out.add(clean);
    }
  }
  return [...out];
}

function proxyImg(url, fsToken = "") {
  if (!url) return null;
  let extra = "";
  if (fsToken) {
    try {
      const host = new URL(url).hostname.toLowerCase();
      if (host === "fanbox.cc" || host.endsWith(".fanbox.cc")) {
        extra = `&fs=${encodeURIComponent(fsToken)}`;
      }
    } catch {}
  }
  return `${WORKER_BASE}/v1/media/proxy?url=${encodeURIComponent(url)}${extra}`;
}

export function normalizePixivIllust(item, tagTranslations = {}) {
  if (!item) return null;
  const id = String(item.id || item.illustId || item.illust_id || "").trim();
  if (!id) return null;

  const isUgoira = Number(item.illustType ?? item.illust_type ?? 0) === 2;
  const pageCount = Number(item.pageCount ?? item.page_count ?? 1) || 1;
  const aiType = Number(item.aiType ?? item.ai_type ?? 0) || 0;
  const xRestrict = Number(item.xRestrict ?? item.x_restrict ?? 0) || 0;

  const rawThumb =
    item.url ||
    item.urls?.regular ||
    item.urls?.small ||
    item.urls?.thumb ||
    item.image_urls?.large ||
    item.image_urls?.medium ||
    null;

  let highRes = item.urls?.original || item.urls?.regular || rawThumb;
  if (highRes && highRes.includes("/c/250x250_80_a2/")) {
    highRes = highRes.replace("/c/250x250_80_a2/", "/");
  }
  if (highRes && highRes.includes("/c/360x360_70/")) {
    highRes = highRes.replace("/c/360x360_70/", "/");
  }
  if (highRes && highRes.includes("_square1200.")) {
    highRes = highRes.replace("_square1200.", "_master1200.");
  }

  const rawTags = Array.isArray(item.tags)
    ? item.tags.map((t) => (typeof t === "string" ? t : t?.tag || "")).filter(Boolean)
    : [];
  const tags = normalizePixivTagsToEn(rawTags, tagTranslations);
  if (aiType === 2 && !tags.includes("ai_generated")) tags.push("ai_generated");
  if (isUgoira && !tags.includes("animated")) tags.push("animated");

  const author = String(item.userName || item.user_name || "pixiv_artist").trim();
  const userId = String(item.userId || item.user_id || "").trim();
  const title = String(item.title || "").trim();
  const width = Number(item.width || 0) || null;
  const height = Number(item.height || 0) || null;
  const upvotes = Number(item.bookmarkCount ?? item.likeCount ?? item.total_bookmarks ?? 0) || 0;
  const createdUtc = item.createDate || item.updateDate || item.date || null;

  // Ugoira returned as still image (first frame) since VPS ffmpeg transcoder is offline
  const bestImg = proxyImg(highRes || rawThumb);
  const thumbUrl = proxyImg(rawThumb || highRes);

  return {
    id: `pixiv_${id}`,
    illustId: id,
    title,
    author,
    authorId: userId,
    upvotes,
    width,
    height,
    mediaType: "image",
    mediaUrl: bestImg,
    posterUrl: bestImg,
    thumbnailUrl: thumbUrl,
    sourceUrl: `https://www.pixiv.net/artworks/${id}`,
    permalink: `https://www.pixiv.net/artworks/${id}`,
    createdUtc,
    tags,
    pageCount,
    aiType,
    xRestrict,
    isUgoira,
  };
}

export function pixivHeaders(phpSessId) {
  const h = {
    "User-Agent": PIXIV_UA,
    Referer: "https://www.pixiv.net/",
    Accept: "application/json",
    "Accept-Language": "en-US,en;q=0.9,ja;q=0.8",
  };
  if (phpSessId) h.Cookie = `PHPSESSID=${phpSessId}`;
  return h;
}

export async function handlePixivFeed(body, cache, fetchFn = workerFetch) {
  const op = String(body?.op || "recommended").toLowerCase().trim();
  const phpSessId = String(body?.phpSessId || "").trim();
  const page = Math.max(1, Number(body?.page || 1));
  const query = String(body?.query || "").trim();
  const userId = String(body?.userId || (phpSessId.includes("_") ? phpSessId.split("_")[0] : "")).trim();
  const order = String(body?.order || "date_d").trim();
  const aiFilter = String(body?.aiFilter || "all").toLowerCase();
  const blockMale = Boolean(body?.blockMale);
  const r18 = Boolean(phpSessId);

  const headers = pixivHeaders(phpSessId);
  const applyFilters = (items) =>
    items.filter((it) => {
      if (!it || !it.mediaUrl) return false;
      if (aiFilter === "no_ai" && (it.aiType === 2 || it.tags.includes("ai_generated"))) return false;
      if (aiFilter === "only_ai" && it.aiType !== 2 && !it.tags.includes("ai_generated")) return false;
      if (blockMale && (it.tags.includes("gay") || it.tags.includes("solo_male") || it.tags.includes("yaoi"))) return false;
      return true;
    });

  try {
    const fetchRanking = async (useR18) => {
      const mode = useR18 ? "daily_r18" : "daily";
      const cacheKey = `px:rank:${mode}:p${page}`;
      let rawJson = null;
      const cached = await cache.get(cacheKey).catch(() => null);
      if (cached) {
        rawJson = JSON.parse(cached);
      } else {
        const r = await fetchFn(`https://www.pixiv.net/ranking.php?mode=${mode}&content=illust&format=json&p=${page}`, { headers });
        if (!r.ok) return null;
        rawJson = await r.json();
        await cache.set(cacheKey, JSON.stringify(rawJson), "EX", 180).catch(() => {});
      }
      const contents = Array.isArray(rawJson?.contents) ? rawJson.contents : [];
      return applyFilters(
        contents.map((c) =>
          normalizePixivIllust({
            id: c.illust_id,
            title: c.title,
            userName: c.user_name,
            userId: c.user_id,
            url: c.url,
            width: c.width,
            height: c.height,
            tags: c.tags || [],
            pageCount: c.illust_page_count,
            illustType: c.illust_type,
            aiType: c.illust_content_type?.ai ? 2 : 1,
            bookmarkCount: c.rating_count || 0,
            createDate: c.date,
          })
        )
      );
    };

    if (op === "ranking" || (!phpSessId && op !== "search" && op !== "user" && op !== "ugoira")) {
      let posts = await fetchRanking(r18);
      if ((!posts || posts.length === 0) && r18) {
        posts = await fetchRanking(false);
      }
      if (!posts) return { ok: false, status: 502, error: "pixiv_rank_failed" };
      return { ok: true, posts, nextPage: posts.length >= 10 ? String(page + 1) : null, isR18: r18 };
    }

    if (op === "recommended" || op === "ugoira") {
      const modeParam = r18 ? "r18" : (op === "ugoira" ? "safe" : "all");
      const url = op === "ugoira"
        ? `https://www.pixiv.net/ajax/search/artworks/${encodeURIComponent("うごイラ")}?word=${encodeURIComponent("うごイラ")}&order=date_d&mode=${modeParam}&p=${page}&s_mode=s_tag&type=ugoira&lang=en`
        : `https://www.pixiv.net/ajax/illust/discovery?mode=${modeParam}&limit=40&lang=en`;
      const r = await fetchFn(url, { headers });
      let posts = [];
      if (r.ok) {
        const j = await r.json();
        const tt = j?.body?.tagTranslation || {};
        const list = op === "ugoira"
          ? (j?.body?.illustManga?.data || [])
          : (j?.body?.thumbnails?.illust || []);
        posts = applyFilters(list.map((it) => normalizePixivIllust(it, tt)));
        if (op === "ugoira") posts = posts.filter((p) => p.isUgoira);
      }
      if (posts.length === 0 && op === "recommended") {
        posts = (await fetchRanking(r18)) || (await fetchRanking(false)) || [];
      }
      return { ok: true, posts, nextPage: posts.length >= 8 ? String(page + 1) : null, isR18: r18 };
    }

    if (op === "following") {
      if (!phpSessId) return { ok: false, status: 401, error: "pixiv_login_required" };
      const r = await fetchFn(`https://www.pixiv.net/ajax/follow_latest/illust?p=${page}&mode=r18&lang=en`, { headers });
      if (!r.ok) return { ok: false, status: r.status, error: `pixiv_following_${r.status}` };
      const j = await r.json();
      const tt = j?.body?.tagTranslation || {};
      const list = j?.body?.thumbnails?.illust || [];
      const posts = applyFilters(list.map((it) => normalizePixivIllust(it, tt)));
      return { ok: true, posts, nextPage: list.length >= 10 ? String(page + 1) : null, isR18: true };
    }

    if (op === "bookmarks") {
      if (!phpSessId || !userId) return { ok: false, status: 401, error: "pixiv_login_required" };
      const offset = (page - 1) * 32;
      const r = await fetchFn(`https://www.pixiv.net/ajax/user/${encodeURIComponent(userId)}/illusts/bookmarks?tag=&offset=${offset}&limit=32&rest=show&lang=en`, { headers });
      if (!r.ok) return { ok: false, status: r.status, error: `pixiv_bookmarks_${r.status}` };
      const j = await r.json();
      const list = j?.body?.works || [];
      const total = Number(j?.body?.total || 0);
      const posts = list.map((it) => normalizePixivIllust(it, {})).filter(Boolean);
      return { ok: true, posts, nextPage: offset + list.length < total ? String(page + 1) : null, isR18: true };
    }

    if (op === "search") {
      let jpQuery = translateQueryEnToJp(query || "R-18");
      if (blockMale && !jpQuery.includes("-BL")) jpQuery += " -BL -ゲイ -ホモ";
      if (aiFilter === "no_ai" && !jpQuery.includes("-AI")) jpQuery += " -AI生成";
      const modeParam = r18 ? "r18" : "safe";
      const cacheKey = `px:srch:${jpQuery}:${modeParam}:${order}:${page}`;
      let j = null;
      const cached = await cache.get(cacheKey).catch(() => null);
      if (cached) {
        j = JSON.parse(cached);
      } else {
        const enc = encodeURIComponent(jpQuery);
        const r = await fetchFn(
          `https://www.pixiv.net/ajax/search/artworks/${enc}?word=${enc}&order=${encodeURIComponent(order)}&mode=${modeParam}&p=${page}&s_mode=s_tag&type=all&lang=en`,
          { headers }
        );
        if (!r.ok) return { ok: false, status: r.status, error: `pixiv_search_${r.status}` };
        j = await r.json();
        await cache.set(cacheKey, JSON.stringify(j), "EX", 120).catch(() => {});
      }
      const tt = j?.body?.tagTranslation || {};
      const list = j?.body?.illustManga?.data || [];
      const posts = applyFilters(list.map((it) => normalizePixivIllust(it, tt)));
      return { ok: true, posts, nextPage: list.length >= 10 ? String(page + 1) : null, translatedQuery: jpQuery, isR18: r18 };
    }

    if (op === "user") {
      const targetUid = String(body?.targetUserId || userId).replace(/[^0-9]/g, "");
      if (!targetUid) return { ok: false, status: 400, error: "missing_user_id" };
      const allKey = `px:uall:${targetUid}`;
      let allIds = null;
      const cachedIds = await cache.get(allKey).catch(() => null);
      if (cachedIds) {
        allIds = JSON.parse(cachedIds);
      } else {
        const r = await fetchFn(`https://www.pixiv.net/ajax/user/${targetUid}/profile/all?lang=en`, { headers });
        if (!r.ok) return { ok: false, status: r.status, error: `pixiv_user_${r.status}` };
        const j = await r.json();
        const illustObj = j?.body?.illusts || {};
        const mangaObj = j?.body?.manga || {};
        allIds = [...Object.keys(illustObj), ...Object.keys(mangaObj)]
          .sort((a, b) => Number(b) - Number(a));
        await cache.set(allKey, JSON.stringify(allIds), "EX", 300).catch(() => {});
      }
      const pageSize = 24;
      const slice = allIds.slice((page - 1) * pageSize, page * pageSize);
      if (!slice.length) return { ok: true, posts: [], nextPage: null };
      const qs = slice.map((id) => `ids[]=${encodeURIComponent(id)}`).join("&");
      const dr = await fetchFn(`https://www.pixiv.net/ajax/user/${targetUid}/profile/illusts?${qs}&work_category=illustManga&is_first_page=${page === 1 ? 1 : 0}&lang=en`, { headers });
      if (!dr.ok) return { ok: false, status: dr.status, error: `pixiv_user_illusts_${dr.status}` };
      const dj = await dr.json();
      const works = dj?.body?.works || {};
      const posts = slice.map((id) => normalizePixivIllust(works[id], {})).filter(Boolean);
      const hasMore = page * pageSize < allIds.length;
      return { ok: true, posts, nextPage: hasMore ? String(page + 1) : null };
    }

    return { ok: false, status: 400, error: "invalid_pixiv_op" };
  } catch (err) {
    return { ok: false, status: 502, error: String(err?.message || err).slice(0, 160) };
  }
}

async function ensureFanboxSessionToken(fanboxSessId, env) {
  if (!fanboxSessId || !env?.LICENSES) return "";
  try {
    const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(fanboxSessId));
    const token = [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, "0")).join("").slice(0, 24);
    if (!KNOWN_FB_TOKENS.has(token)) {
      const kvKey = `fbsess:${token}`;
      const existing = await env.LICENSES.get(kvKey).catch(() => null);
      if (!existing) {
        await env.LICENSES.put(kvKey, fanboxSessId, { expirationTtl: 21600 }).catch(() => {});
      }
      KNOWN_FB_TOKENS.add(token);
      if (KNOWN_FB_TOKENS.size > 500) KNOWN_FB_TOKENS.clear();
    }
    return token;
  } catch {
    return "";
  }
}

export async function handleFanboxFeed(body, cache, fetchFn = workerFetch, env = null) {
  const op = String(body?.op || "supporting").toLowerCase().trim();
  const fanboxSessId = String(body?.fanboxSessId || "").trim();
  const creatorId = String(body?.creatorId || "").replace(/^@/, "").trim();
  const maxPublishedDatetime = String(body?.maxPublishedDatetime || "").trim();
  const maxId = String(body?.maxId || "").trim();
  const page = Math.max(1, Number(body?.page || 1));

  const fsToken = await ensureFanboxSessionToken(fanboxSessId, env);

  const headers = {
    "User-Agent": PIXIV_UA,
    Origin: "https://www.fanbox.cc",
    Referer: "https://www.fanbox.cc/",
    Accept: "application/json, text/plain, */*",
  };
  if (fanboxSessId) headers.Cookie = `FANBOXSESSID=${fanboxSessId}`;

  const normalizeFanboxPost = (p) => {
    if (!p || !p.id) return null;
    const rawCover = p.cover?.url || p.coverImageUrl || null;
    if (p.isRestricted && !rawCover) return null;
    const isRestricted = Boolean(p.isRestricted);
    const bodyObj = p.body || {};
    let videoUrl = null;
    const images = [];

    if (Array.isArray(bodyObj.files)) {
      for (const f of bodyObj.files) {
        const ext = String(f?.extension || "").toLowerCase();
        if (["mp4", "mov", "webm"].includes(ext) && f?.url && !videoUrl) {
          videoUrl = proxyImg(f.url, fsToken);
        }
      }
    }
    if (Array.isArray(bodyObj.images)) {
      for (const img of bodyObj.images) {
        if (img?.originalUrl || img?.thumbnailUrl) {
          images.push(proxyImg(img.originalUrl || img.thumbnailUrl, fsToken));
        }
      }
    }
    if (bodyObj.imageMap && typeof bodyObj.imageMap === "object") {
      for (const img of Object.values(bodyObj.imageMap)) {
        if (img?.originalUrl || img?.thumbnailUrl) {
          images.push(proxyImg(img.originalUrl || img.thumbnailUrl, fsToken));
        }
      }
    }

    const cover = rawCover ? proxyImg(rawCover, fsToken) : (images[0] || null);
    const primaryMedia = videoUrl || images[0] || cover;
    if (!primaryMedia) return null;

    const tags = normalizePixivTagsToEn(Array.isArray(p.tags) ? p.tags : []);
    tags.push("fanbox");
    const cid = String(p.creatorId || p.user?.userId || "fanbox_creator");
    const author = String(p.user?.name || cid);

    return {
      id: `fanbox_${p.id}`,
      postId: String(p.id),
      title: String(p.title || "").trim(),
      author,
      creatorId: cid,
      upvotes: Number(p.likeCount || 0),
      mediaType: videoUrl ? "video" : "image",
      mediaUrl: primaryMedia,
      posterUrl: cover || primaryMedia,
      thumbnailUrl: cover || primaryMedia,
      albumUrls: images.slice(0, 20),
      sourceUrl: `https://${cid}.fanbox.cc/posts/${p.id}`,
      permalink: `https://${cid}.fanbox.cc/posts/${p.id}`,
      createdUtc: p.publishedDatetime || null,
      tags: [...new Set(tags)],
      isRestricted,
      feeRequired: Number(p.feeRequired || 0),
    };
  };

  const fetchDiscoverPosts = async () => {
    const cacheKey = `fb:disc:p${page}`;
    const cached = await cache.get(cacheKey).catch(() => null);
    if (cached) return JSON.parse(cached);

    const cr = await fetchFn("https://api.fanbox.cc/creator.listRecommended", { headers });
    if (!cr.ok) return { ok: false, status: cr.status, error: `fanbox_creators_${cr.status}` };
    const cj = await cr.json();
    const creators = (Array.isArray(cj?.body?.creators) ? cj.body.creators : (Array.isArray(cj?.body) ? cj.body : []))
      .sort((a, b) => (b?.hasAdultContent ? 1 : 0) - (a?.hasAdultContent ? 1 : 0));
    const sliceStart = ((page - 1) * 6) % Math.max(1, creators.length);
    const chosen = creators.slice(sliceStart, sliceStart + 6).map((c) => c?.creatorId).filter(Boolean);

    const allPosts = [];
    await Promise.all(
      chosen.map(async (cid) => {
        try {
          const pr = await fetchFn(`https://api.fanbox.cc/post.listCreator?creatorId=${encodeURIComponent(cid)}&limit=8`, { headers });
          if (!pr.ok) return;
          const pj = await pr.json();
          const items = Array.isArray(pj?.body?.posts)
            ? pj.body.posts
            : (Array.isArray(pj?.body?.items) ? pj.body.items : (Array.isArray(pj?.body) ? pj.body : []));
          for (const raw of items) {
            const norm = normalizeFanboxPost(raw);
            if (norm) allPosts.push(norm);
          }
        } catch {}
      })
    );
    const out = {
      ok: true,
      posts: allPosts,
      nextCursor: creators.length > sliceStart + 6 ? String(page + 1) : null,
      nextPage: creators.length > sliceStart + 6 ? String(page + 1) : null,
    };
    if (allPosts.length > 0) {
      await cache.set(cacheKey, JSON.stringify(out), "EX", 180).catch(() => {});
    }
    return out;
  };

  try {
    if (op === "discover" || op === "recommended" || (!fanboxSessId && op !== "creator")) {
      return await fetchDiscoverPosts();
    }

    const fetchCursorEndpoint = async (endpointPath) => {
      const qs = new URLSearchParams({ limit: "20" });
      if (op === "creator" && creatorId) qs.set("creatorId", creatorId);
      if (maxPublishedDatetime) qs.set("maxPublishedDatetime", maxPublishedDatetime);
      if (maxId) qs.set("maxId", maxId);
      const r = await fetchFn(`https://api.fanbox.cc/${endpointPath}?${qs.toString()}`, { headers });
      if (!r.ok) return { ok: false, status: r.status, rawItems: [], body: null };
      const j = await r.json();
      const rawItems = Array.isArray(j?.body?.posts)
        ? j.body.posts
        : (Array.isArray(j?.body?.items) ? j.body.items : (Array.isArray(j?.body) ? j.body : []));
      return { ok: true, status: 200, rawItems, body: j?.body || {} };
    };

    let res = null;
    if (op === "supporting" || op === "following") {
      // Both "supporting" (Android) and "following" (iOS) work seamlessly; try primary then sibling then discover
      res = await fetchCursorEndpoint(op === "supporting" ? "post.listSupporting" : "post.listHome");
      if (!res.ok || res.rawItems.length === 0) {
        const alt = await fetchCursorEndpoint(op === "supporting" ? "post.listHome" : "post.listSupporting");
        if (alt.ok && alt.rawItems.length > 0) res = alt;
      }
    } else if (op === "creator") {
      if (!creatorId) return { ok: false, status: 400, error: "missing_creator_id" };
      res = await fetchCursorEndpoint("post.listCreator");
    } else {
      return await fetchDiscoverPosts();
    }

    if (!res || !res.ok) {
      if (op === "following" || op === "supporting") {
        return await fetchDiscoverPosts();
      }
      return { ok: false, status: res?.status || 502, error: `fanbox_${op}_${res?.status || 502}` };
    }

    const posts = res.rawItems
      .map(normalizeFanboxPost)
      .filter((p) => p && (op === "creator" || !p.isRestricted));

    if (posts.length === 0 && (op === "following" || op === "supporting")) {
      return await fetchDiscoverPosts();
    }

    let nextCursor = null;
    const nextUrl = res.body?.nextUrl || null;
    if (nextUrl) {
      try {
        const nu = new URL(nextUrl);
        const mp = nu.searchParams.get("maxPublishedDatetime") || "";
        const mi = nu.searchParams.get("maxId") || "";
        if (mp && mi) nextCursor = `${mp}|${mi}`;
      } catch {}
    } else if (res.rawItems.length >= 15) {
      const last = res.rawItems[res.rawItems.length - 1];
      if (last?.publishedDatetime && last?.id) {
        nextCursor = `${last.publishedDatetime}|${last.id}`;
      }
    }

    return { ok: true, posts, nextCursor };
  } catch (err) {
    return { ok: false, status: 502, error: String(err?.message || err).slice(0, 160) };
  }
}
