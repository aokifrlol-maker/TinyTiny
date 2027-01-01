import crypto from "node:crypto";
import fs from "node:fs";
import fsp from "node:fs/promises";
import path from "node:path";

// Phase 11: Full Pixiv & Pixiv FANBOX VPS Engine
// - 120+ EN <-> JP Tag Translation Bridge for SmartTasteEngine & For You
// - Pixiv Ajax API (recommended, following, bookmarks, ranking, search, user, ugoira, like)
// - Pixiv FANBOX API (supporting, following, discover, creator)
// - RAM-only Ugoira ZIP -> H.264 +faststart MP4 transcoder
// - Zero-log, RAM Redis caching

const PIXIV_UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";
const WORKER_BASE = "https://tinytiny-license.aokifrlol.workers.dev";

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
  // If already contains CJK characters, keep as-is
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

function proxyImg(url) {
  if (!url) return null;
  return `${WORKER_BASE}/v1/media/proxy?url=${encodeURIComponent(url)}`;
}

function normalizePixivIllust(item, tagTranslations = {}) {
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

  // Upgrade small/thumb pximg URLs to higher-res master1200 when possible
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

  const mediaUrl = isUgoira
    ? `${WORKER_BASE}/v1/pixiv/ugoira?id=${encodeURIComponent(id)}`
    : proxyImg(highRes || rawThumb);
  const posterUrl = proxyImg(highRes || rawThumb);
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
    mediaType: isUgoira ? "video" : "image",
    mediaUrl,
    posterUrl,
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

function pixivHeaders(phpSessId) {
  const h = {
    "User-Agent": PIXIV_UA,
    Referer: "https://www.pixiv.net/",
    Accept: "application/json",
    "Accept-Language": "en-US,en;q=0.9,ja;q=0.8",
  };
  if (phpSessId) h.Cookie = `PHPSESSID=${phpSessId}`;
  return h;
}

export async function handlePixivFeed(body, redis, warpFetch) {
  const op = String(body?.op || "recommended").toLowerCase().trim();
  const phpSessId = String(body?.phpSessId || "").trim();
  const page = Math.max(1, Number(body?.page || 1));
  const query = String(body?.query || "").trim();
  const userId = String(body?.userId || (phpSessId.includes("_") ? phpSessId.split("_")[0] : "")).trim();
  const order = String(body?.order || "date_d").trim();
  const aiFilter = String(body?.aiFilter || "all").toLowerCase(); // "no_ai", "all", "only_ai"
  const blockMale = Boolean(body?.blockMale);
  const r18 = Boolean(phpSessId); // R-18 requires logged-in PHPSESSID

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
      const cached = await redis.get(cacheKey).catch(() => null);
      if (cached) {
        rawJson = JSON.parse(cached);
      } else {
        const r = await warpFetch(`https://www.pixiv.net/ranking.php?mode=${mode}&content=illust&format=json&p=${page}`, { headers });
        if (!r.ok) return null;
        rawJson = await r.json();
        await redis.set(cacheKey, JSON.stringify(rawJson), "EX", 180).catch(() => {});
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
      const r = await warpFetch(url, { headers });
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
        // Fallback to R-18 ranking (or daily ranking) so Recommended never shows blank!
        posts = (await fetchRanking(r18)) || (await fetchRanking(false)) || [];
      }
      return { ok: true, posts, nextPage: posts.length >= 8 ? String(page + 1) : null, isR18: r18 };
    }

    if (op === "following") {
      if (!phpSessId) return { ok: false, status: 401, error: "pixiv_login_required" };
      const r = await warpFetch(`https://www.pixiv.net/ajax/follow_latest/illust?p=${page}&mode=r18&lang=en`, { headers });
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
      const r = await warpFetch(`https://www.pixiv.net/ajax/user/${encodeURIComponent(userId)}/illusts/bookmarks?tag=&offset=${offset}&limit=32&rest=show&lang=en`, { headers });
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
      const cacheKey = `px:srch:${crypto.createHash("sha256").update(`${jpQuery}:${modeParam}:${order}:${page}`).digest("hex").slice(0, 16)}`;
      let j = null;
      const cached = await redis.get(cacheKey).catch(() => null);
      if (cached) {
        j = JSON.parse(cached);
      } else {
        const enc = encodeURIComponent(jpQuery);
        const r = await warpFetch(
          `https://www.pixiv.net/ajax/search/artworks/${enc}?word=${enc}&order=${encodeURIComponent(order)}&mode=${modeParam}&p=${page}&s_mode=s_tag&type=all&lang=en`,
          { headers }
        );
        if (!r.ok) return { ok: false, status: r.status, error: `pixiv_search_${r.status}` };
        j = await r.json();
        await redis.set(cacheKey, JSON.stringify(j), "EX", 120).catch(() => {});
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
      const cachedIds = await redis.get(allKey).catch(() => null);
      if (cachedIds) {
        allIds = JSON.parse(cachedIds);
      } else {
        const r = await warpFetch(`https://www.pixiv.net/ajax/user/${targetUid}/profile/all?lang=en`, { headers });
        if (!r.ok) return { ok: false, status: r.status, error: `pixiv_user_${r.status}` };
        const j = await r.json();
        const illustObj = j?.body?.illusts || {};
        const mangaObj = j?.body?.manga || {};
        allIds = [...Object.keys(illustObj), ...Object.keys(mangaObj)]
          .sort((a, b) => Number(b) - Number(a));
        await redis.set(allKey, JSON.stringify(allIds), "EX", 300).catch(() => {});
      }
      const pageSize = 24;
      const slice = allIds.slice((page - 1) * pageSize, page * pageSize);
      if (!slice.length) return { ok: true, posts: [], nextPage: null };
      const qs = slice.map((id) => `ids[]=${encodeURIComponent(id)}`).join("&");
      const dr = await warpFetch(`https://www.pixiv.net/ajax/user/${targetUid}/profile/illusts?${qs}&work_category=illustManga&is_first_page=${page === 1 ? 1 : 0}&lang=en`, { headers });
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

const ugoiraInFlight = new Map();

export async function transcodeUgoiraToMp4(illustId, phpSessId, ramDir, execFileAsync, pruneRamCache, warpFetch) {
  const cleanId = String(illustId || "").replace(/[^0-9]/g, "");
  if (!cleanId) throw new Error("invalid_illust_id");
  const outMp4 = path.join(ramDir, `ugoira_${cleanId}.mp4`);
  if (fs.existsSync(outMp4)) return outMp4;

  let job = ugoiraInFlight.get(cleanId);
  if (!job) {
    job = (async () => {
      const headers = pixivHeaders(phpSessId);
      const mr = await warpFetch(`https://www.pixiv.net/ajax/illust/${cleanId}/ugoira_meta?lang=en`, { headers });
      if (!mr.ok) throw new Error(`ugoira_meta_${mr.status}`);
      const mj = await mr.json();
      const zipUrl = mj?.body?.src || mj?.body?.originalSrc;
      const frames = mj?.body?.frames || [];
      if (!zipUrl || !frames.length) throw new Error("ugoira_missing_zip");

      const workDir = path.join(ramDir, `ug_${cleanId}_${Date.now()}`);
      const zipPath = path.join(workDir, "frames.zip");
      const tmpMp4 = path.join(ramDir, `ugoira_${cleanId}_${Date.now()}.tmp.mp4`);
      await fsp.mkdir(workDir, { recursive: true });
      try {
        let zipBuf = null;
        try {
          const zr = await fetch(zipUrl, {
            headers: { "User-Agent": PIXIV_UA, Referer: "https://www.pixiv.net/" },
            signal: AbortSignal.timeout(20_000),
          });
          if (zr.ok) zipBuf = Buffer.from(await zr.arrayBuffer());
        } catch {}
        if (!zipBuf) {
          throw new Error("ugoira_zip_failed");
        }
        await fsp.writeFile(zipPath, zipBuf);
        await execFileAsync("unzip", ["-oq", zipPath, "-d", workDir], { timeout: 20_000 });

        const lines = [];
        for (const f of frames) {
          const dur = Math.max(0.015, Number(f.delay || 50) / 1000);
          lines.push(`file '${path.join(workDir, f.file).replace(/'/g, "'\\''")}'`);
          lines.push(`duration ${dur.toFixed(4)}`);
        }
        const lastFile = frames[frames.length - 1].file;
        lines.push(`file '${path.join(workDir, lastFile).replace(/'/g, "'\\''")}'`);
        const listPath = path.join(workDir, "list.txt");
        await fsp.writeFile(listPath, lines.join("\n"));

        await execFileAsync(
          "ffmpeg",
          [
            "-y", "-threads", "2", "-f", "concat", "-safe", "0", "-i", listPath,
            "-vf", "scale=trunc(iw/2)*2:trunc(ih/2)*2",
            "-c:v", "libx264", "-preset", "veryfast", "-pix_fmt", "yuv420p",
            "-movflags", "+faststart",
            tmpMp4,
          ],
          { timeout: 60_000 }
        );
        await fsp.rename(tmpMp4, outMp4);
        pruneRamCache();
        return outMp4;
      } finally {
        await fsp.unlink(tmpMp4).catch(() => {});
        await fsp.rm(workDir, { recursive: true, force: true }).catch(() => {});
        ugoiraInFlight.delete(cleanId);
      }
    })();
    ugoiraInFlight.set(cleanId, job);
  }
  return await job;
}

export async function handleFanboxFeed(body, redis, warpFetch) {
  const op = String(body?.op || "supporting").toLowerCase().trim();
  const fanboxSessId = String(body?.fanboxSessId || "").trim();
  const creatorId = String(body?.creatorId || "").replace(/^@/, "").trim();
  const maxPublishedDatetime = String(body?.maxPublishedDatetime || "").trim();
  const maxId = String(body?.maxId || "").trim();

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
          videoUrl = proxyImg(f.url);
        }
      }
    }
    if (Array.isArray(bodyObj.images)) {
      for (const img of bodyObj.images) {
        if (img?.originalUrl || img?.thumbnailUrl) {
          images.push(proxyImg(img.originalUrl || img.thumbnailUrl));
        }
      }
    }
    if (bodyObj.imageMap && typeof bodyObj.imageMap === "object") {
      for (const img of Object.values(bodyObj.imageMap)) {
        if (img?.originalUrl || img?.thumbnailUrl) {
          images.push(proxyImg(img.originalUrl || img.thumbnailUrl));
        }
      }
    }

    const cover = rawCover ? proxyImg(rawCover) : (images[0] || null);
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
    const page = Math.max(1, Number(body?.page || 1));
    const cacheKey = `fb:nsfw:disc:v2:p${page}`;
    const cached = await redis.get(cacheKey).catch(() => null);
    if (cached) return JSON.parse(cached);

    // Pixiv's api.fanbox.cc/creator.listRecommended returns 0% adult creators (all SFW).
    // Fetch real unpaywalled R-18 NSFW FANBOX posts with full high-res images & videos.
    const offset = (page - 1) * 50;
    const kHeaders = {
      "User-Agent": PIXIV_UA,
      Accept: "text/css, application/json, */*",
      Referer: "https://kemono.cr/",
    };
    const isMediaPath = (p) => /\.(jpe?g|png|webp|gif|mp4|mov|webm)$/i.test(String(p || ""));
    const isVideoPath = (p) => /\.(mp4|mov|webm)$/i.test(String(p || ""));
    const normalizeKemonoFanbox = (p) => {
      if (!p || !p.id || p.service !== "fanbox") return null;
      const files = [];
      if (p.file?.path && isMediaPath(p.file.path)) files.push(p.file.path);
      if (Array.isArray(p.attachments)) {
        for (const a of p.attachments) {
          if (a?.path && isMediaPath(a.path) && !files.includes(a.path)) files.push(a.path);
        }
      }
      if (!files.length) return null;
      const videoPath = files.find(isVideoPath) || null;
      const imagePaths = files.filter((fp) => !isVideoPath(fp));
      const toFull = (fp) => proxyImg(`https://n1.kemono.cr/data${fp}`);
      const toThumb = (fp) => proxyImg(`https://img.kemono.cr/thumbnail/data${fp}`);
      const primaryMedia = videoPath ? toFull(videoPath) : toFull(imagePaths[0]);
      const poster = imagePaths[0] ? toThumb(imagePaths[0]) : primaryMedia;
      const cid = String(p.user || "fanbox_creator");
      const rawTitle = String(p.title || "").trim();
      if (!rawTitle && !files.length) return null;
      return {
        id: `fanbox_${p.id}`,
        postId: String(p.id),
        title: rawTitle || "FANBOX R-18",
        author: `creator_${cid}`,
        creatorId: cid,
        upvotes: 0,
        mediaType: videoPath ? "video" : "image",
        mediaUrl: primaryMedia,
        posterUrl: poster,
        thumbnailUrl: poster,
        albumUrls: imagePaths.slice(0, 18).map(toFull),
        sourceUrl: `https://www.fanbox.cc/@${cid}/posts/${p.id}`,
        permalink: `https://www.fanbox.cc/@${cid}/posts/${p.id}`,
        createdUtc: p.published || null,
        tags: ["fanbox", "r18", "nsfw"],
        isRestricted: false,
        feeRequired: 0,
      };
    };

    const rawPosts = [];
    const seen = new Set();
    const urlsToFetch = page === 1
      ? ["https://kemono.cr/api/v1/posts/popular", `https://kemono.cr/api/v1/posts?q=fanbox&o=${offset}`]
      : [`https://kemono.cr/api/v1/posts?q=fanbox&o=${offset}`];

    for (const u of urlsToFetch) {
      try {
        const kr = await warpFetch(u, { headers: kHeaders, timeoutMs: 12000 });
        if (!kr.ok) continue;
        const kj = await kr.json();
        const arr = Array.isArray(kj?.posts) ? kj.posts : (Array.isArray(kj) ? kj : []);
        for (const item of arr) {
          const norm = normalizeKemonoFanbox(item);
          if (norm && !seen.has(norm.id)) {
            seen.add(norm.id);
            rawPosts.push(norm);
          }
        }
      } catch {}
    }

    const out = {
      ok: true,
      posts: rawPosts,
      nextCursor: rawPosts.length >= 10 ? String(page + 1) : null,
      nextPage: rawPosts.length >= 10 ? String(page + 1) : null,
    };
    if (rawPosts.length > 0) {
      await redis.set(cacheKey, JSON.stringify(out), "EX", 180).catch(() => {});
    }
    return out;
  };

  try {
    if (op === "discover" || (!fanboxSessId && op !== "creator")) {
      return await fetchDiscoverPosts();
    }

    let url = "";
    if (op === "supporting") {
      const qs = new URLSearchParams({ limit: "20" });
      if (maxPublishedDatetime) qs.set("maxPublishedDatetime", maxPublishedDatetime);
      if (maxId) qs.set("maxId", maxId);
      url = `https://api.fanbox.cc/post.listSupporting?${qs.toString()}`;
    } else if (op === "following") {
      const qs = new URLSearchParams({ limit: "20" });
      if (maxPublishedDatetime) qs.set("maxPublishedDatetime", maxPublishedDatetime);
      if (maxId) qs.set("maxId", maxId);
      url = `https://api.fanbox.cc/post.listHome?${qs.toString()}`;
    } else if (op === "creator") {
      if (!creatorId) return { ok: false, status: 400, error: "missing_creator_id" };
      const qs = new URLSearchParams({ creatorId, limit: "20" });
      if (maxPublishedDatetime) qs.set("maxPublishedDatetime", maxPublishedDatetime);
      if (maxId) qs.set("maxId", maxId);
      url = `https://api.fanbox.cc/post.listCreator?${qs.toString()}`;
    }

    const r = await warpFetch(url, { headers });
    if (!r.ok) {
      if (op === "following" || op === "supporting") {
        return await fetchDiscoverPosts();
      }
      return { ok: false, status: r.status, error: `fanbox_${op}_${r.status}` };
    }
    const j = await r.json();
    const rawItems = Array.isArray(j?.body?.posts)
      ? j.body.posts
      : (Array.isArray(j?.body?.items) ? j.body.items : (Array.isArray(j?.body) ? j.body : []));
    const posts = rawItems
      .map(normalizeFanboxPost)
      .filter((p) => p && (op === "creator" || !p.isRestricted));

    if (posts.length === 0 && (op === "following" || op === "supporting")) {
      return await fetchDiscoverPosts();
    }

    let nextCursor = null;
    const nextUrl = j?.body?.nextUrl || null;
    if (nextUrl) {
      try {
        const nu = new URL(nextUrl);
        const mp = nu.searchParams.get("maxPublishedDatetime") || "";
        const mi = nu.searchParams.get("maxId") || "";
        if (mp && mi) nextCursor = `${mp}|${mi}`;
      } catch {}
    } else if (rawItems.length >= 15) {
      const last = rawItems[rawItems.length - 1];
      if (last?.publishedDatetime && last?.id) {
        nextCursor = `${last.publishedDatetime}|${last.id}`;
      }
    }

    return { ok: true, posts, nextCursor };
  } catch (err) {
    return { ok: false, status: 502, error: String(err?.message || err).slice(0, 160) };
  }
}
