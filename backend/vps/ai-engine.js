import crypto from "crypto";
import sharp from "sharp";

// Phase 6: Server-Side Visual AI (CLIP ViT-B/32 q8 ONNX) + 64-bit Perceptual Hashing (dHash)
// Zero-log, RAM-only caching in Redis. Lazy-loads ONNX model so server boot stays <1s.

const VISUAL_PROMPTS = [
  { key: "solo_female", text: "a photo of a woman, female model, girl" },
  { key: "female_curves", text: "a photo of a curvy woman, lingerie, cleavage, feminine body" },
  { key: "couple_mf", text: "a photo of a man and a woman together, heterosexual couple" },
  { key: "solo_male", text: "a photo of a solo shirtless man, muscular male body, masculine man" },
  { key: "male_genitalia", text: "a close-up photo of male penis, dick, solo male crotch" },
  { key: "gay_male", text: "a photo of two men together, gay male couple" },
  { key: "trans_femboy", text: "a photo of a feminine femboy or transgender woman in feminine clothes" },
  { key: "anime_hentai", text: "an anime illustration, cartoon drawing, 2d hentai art, 3d cgi render" },
  { key: "real_life", text: "a real life camera photograph of real people" },
  { key: "pov", text: "a first person point of view camera shot looking down" },
  { key: "outdoor", text: "an outdoor scene in nature, beach, car, or public street" },
];

const CACHE_TTL_SEC = 6 * 3600;
const FETCH_TIMEOUT_MS = 2000;
const MAX_IMG_BYTES = 2 * 1024 * 1024;
const MAX_CONCURRENCY = 6;
const RETRY_COOLDOWN_MS = 5 * 60 * 1000;

let clipState = {
  loading: false,
  ready: false,
  failed: false,
  failedAt: 0,
  error: null,
  classifier: null,
  RawImage: null,
  visionModel: null,
  visionProcessor: null,
  visionLoading: false,
  visionFailedAt: 0,
};

async function ensureClipLoaded() {
  if (clipState.ready) return true;
  if (clipState.failed && Date.now() - clipState.failedAt < RETRY_COOLDOWN_MS) return false;
  if (clipState.loading) return false;
  clipState.loading = true;
  clipState.failed = false;
  try {
    const mod = await import("@huggingface/transformers");
    mod.env.cacheDir = "/mnt/tt-ram/hf-cache";
    mod.env.allowLocalModels = true;
    clipState.RawImage = mod.RawImage;
    clipState.classifier = await mod.pipeline("zero-shot-image-classification", "Xenova/clip-vit-base-patch32", {
      dtype: "q8",
    });
    clipState.ready = true;
    clipState.loading = false;
    return true;
  } catch (err) {
    clipState.failed = true;
    clipState.failedAt = Date.now();
    clipState.loading = false;
    clipState.error = String(err?.message || err).slice(0, 200);
    return false;
  }
}

export function warmUpAI() {
  // Fire-and-forget background warmup
  ensureClipLoaded().catch(() => {});
}

export function getAIStatus() {
  return {
    ready: clipState.ready,
    loading: clipState.loading,
    failed: clipState.failed,
    error: clipState.error,
  };
}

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

async function computeDHash(buffer) {
  const { data } = await sharp(buffer)
    .greyscale()
    .resize(9, 8, { fit: "fill" })
    .raw()
    .toBuffer({ resolveWithObject: true });

  let bits = 0n;
  for (let y = 0; y < 8; y++) {
    for (let x = 0; x < 8; x++) {
      const left = data[y * 9 + x];
      const right = data[y * 9 + x + 1];
      bits = (bits << 1n) | (left > right ? 1n : 0n);
    }
  }
  return bits.toString(16).padStart(16, "0");
}

function inferThumbReferer(url) {
  try {
    const h = new URL(url).hostname.toLowerCase();
    if (h.includes("pximg.net") || h.includes("pixiv.net")) return "https://www.pixiv.net/";
    if (h.includes("fanbox.cc")) return "https://www.fanbox.cc/";
    if (h.includes("rule34video")) return "https://rule34video.com/";
    if (h.includes("rule34.xxx") || h.includes("r34.xxx")) return "https://rule34.xxx/";
    if (h.includes("phncdn") || h.includes("pornhub")) return "https://www.pornhub.com/";
    if (h.includes("xhcdn") || h.includes("xhamster")) return "https://xhamster.com/";
    if (h.includes("eporner")) return "https://www.eporner.com/";
    if (h.includes("redgifs")) return "https://www.redgifs.com/";
    return "";
  } catch {
    return "";
  }
}

async function fetchImageBuffer(url) {
  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), FETCH_TIMEOUT_MS);
  try {
    const hdrs = {
      "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36",
      Accept: "image/*,*/*;q=0.8",
    };
    const ref = inferThumbReferer(url);
    if (ref) hdrs.Referer = ref;
    const r = await fetch(url, {
      headers: hdrs,
      signal: ctrl.signal,
    });
    if (!r.ok) return null;
    const cl = Number(r.headers.get("content-length") || 0);
    if (cl > MAX_IMG_BYTES) return null;
    const ab = await r.arrayBuffer();
    if (!ab || ab.byteLength < 256 || ab.byteLength > MAX_IMG_BYTES) return null;
    return Buffer.from(ab);
  } catch {
    return null;
  } finally {
    clearTimeout(timer);
  }
}

export async function analyzeThumbnail(url, redis, isSafePublicUrl) {
  if (!url || !isSafePublicUrl(url)) return null;
  const hash = crypto.createHash("sha256").update(url).digest("hex").slice(0, 24);
  const cacheKey = `ai:v1:${hash}`;

  try {
    const cached = await redis.get(cacheKey).catch(() => null);
    if (cached) return JSON.parse(cached);
  } catch {}

  const buf = await fetchImageBuffer(url);
  if (!buf) return null;

  let dhash = null;
  let jpeg224 = null;
  try {
    dhash = await computeDHash(buf);
    jpeg224 = await sharp(buf).resize(224, 224, { fit: "cover" }).jpeg({ quality: 80 }).toBuffer();
  } catch {
    return null;
  }

  let scores = {};
  let autoTags = [];
  let soloMaleScore = 0;
  let femaleScore = 0;
  let animeScore = 0;

  if (clipState.ready && clipState.classifier && clipState.RawImage && jpeg224) {
    try {
      const blob = new Blob([jpeg224], { type: "image/jpeg" });
      const rawImg = await clipState.RawImage.fromBlob(blob);
      const labels = VISUAL_PROMPTS.map((p) => p.text);
      const out = await clipState.classifier(rawImg, labels);
      const byText = new Map(out.map((o) => [o.label, Number(o.score || 0)]));
      for (const p of VISUAL_PROMPTS) {
        scores[p.key] = Number((byText.get(p.text) || 0).toFixed(4));
      }
      const maleTotal = (scores.solo_male || 0) + (scores.male_genitalia || 0) + (scores.gay_male || 0);
      const femTotal = (scores.solo_female || 0) + (scores.female_curves || 0) + (scores.couple_mf || 0) * 0.65;
      soloMaleScore = Number(maleTotal.toFixed(4));
      femaleScore = Number(femTotal.toFixed(4));
      animeScore = Number((scores.anime_hentai || 0).toFixed(4));

      if (scores.anime_hentai >= 0.35) autoTags.push("anime");
      if (scores.solo_female >= 0.22 || scores.female_curves >= 0.22) autoTags.push("female");
      if (scores.couple_mf >= 0.22) autoTags.push("couple");
      if (scores.pov >= 0.20) autoTags.push("pov");
      if (scores.outdoor >= 0.20) autoTags.push("outdoor");
      if (scores.trans_femboy >= 0.22) autoTags.push("femboy");
      if (maleTotal >= 0.38 && femTotal < 0.24) autoTags.push("solo_male");
    } catch {}
  }

  const result = {
    dhash,
    soloMaleScore,
    femaleScore,
    animeScore,
    autoTags,
    scores,
    clipUsed: clipState.ready,
  };

  if (clipState.ready || dhash) {
    await redis.set(cacheKey, JSON.stringify(result), "EX", CACHE_TTL_SEC).catch(() => {});
  }
  return result;
}

export async function rankBatchWithAI(items, prefs, redis, isSafePublicUrl) {
  // Kick off lazy load if not started yet
  if (!clipState.ready && !clipState.loading && !clipState.failed) {
    warmUpAI();
  }

  const blockSoloMale = Boolean(prefs?.blockSoloMale);
  const preferFemale = prefs?.preferFemale !== false;
  const allowFemboy = Boolean(prefs?.allowFemboy);
  const seenHashes = Array.isArray(prefs?.seenHashes) ? prefs.seenHashes.filter((h) => typeof h === "string" && h.length === 16) : [];
  const batchHashes = [...seenHashes];

  const limited = (Array.isArray(items) ? items : []).slice(0, 36);
  const analysisMap = new Map();

  // Bounded concurrency + soft 2.5s budget so feeds stay snappy
  const deadline = Date.now() + 2500;
  let cursor = 0;
  async function worker() {
    while (cursor < limited.length && Date.now() < deadline) {
      const idx = cursor++;
      const item = limited[idx];
      if (!item?.id || !item?.thumbUrl) continue;
      const res = await analyzeThumbnail(item.thumbUrl, redis, isSafePublicUrl);
      if (res) analysisMap.set(item.id, res);
    }
  }
  await Promise.all(Array.from({ length: Math.min(MAX_CONCURRENCY, limited.length) }, () => worker()));

  const results = {};
  const dedupedIds = [];

  for (const item of limited) {
    if (!item?.id) continue;
    const info = analysisMap.get(item.id);
    if (!info) {
      results[item.id] = { score: 0, drop: false, dhash: null, autoTags: [] };
      continue;
    }

    // 1. Cross-source perceptual duplicate detection
    let isDup = false;
    if (info.dhash) {
      for (const prev of batchHashes) {
        if (hammingDistanceHex64(info.dhash, prev) <= 7) {
          isDup = true;
          break;
        }
      }
      if (!isDup) batchHashes.push(info.dhash);
    }

    if (isDup) {
      dedupedIds.push(item.id);
      results[item.id] = {
        score: -100,
        drop: true,
        reason: "visual_duplicate",
        dhash: info.dhash,
        autoTags: info.autoTags,
      };
      continue;
    }

    // 2. Visual AI solo-male / dick-focus suppression (beats spam #milf tags!)
    let score = 0;
    let drop = false;
    let reason = null;

    if (info.clipUsed) {
      const femboyScore = info.scores?.trans_femboy || 0;
      const isClearlySoloMale =
        info.soloMaleScore >= 0.42 &&
        info.femaleScore < 0.24 &&
        !(allowFemboy && femboyScore >= 0.25);

      if (blockSoloMale && isClearlySoloMale) {
        drop = true;
        score = -80;
        reason = "visual_solo_male";
      } else {
        if (preferFemale) {
          score += info.femaleScore * 24 - info.soloMaleScore * 20;
        }
      }
    }

    results[item.id] = {
      score: Number(score.toFixed(2)),
      drop,
      reason,
      dhash: info.dhash,
      autoTags: info.autoTags,
      soloMaleScore: info.soloMaleScore,
      femaleScore: info.femaleScore,
    };
  }

  return {
    ok: true,
    modelReady: clipState.ready,
    analyzedCount: analysisMap.size,
    dedupedIds,
    results,
  };
}

// ============================================================================
// Layer 3: Strictly-NSFW Visual Classifier + Fast Sketch/Banner Killer (FANBOX)
// ============================================================================

const NSFW_VISUAL_PROMPTS = [
  { key: "explicit_nsfw", text: "explicit hentai pornography, nude anime girl, bare breasts, exposed nipples, exposed pussy, sexual intercourse, nsfw" },
  { key: "ecchi_nude", text: "naked erotic anime girl, topless, nude body, lewd explicit hentai art" },
  { key: "sfw_clothed", text: "fully clothed anime character portrait, wearing normal clothes, safe for work anime illustration, cute character" },
  { key: "sketch_banner", text: "black and white pencil sketch, rough lineart, text announcement banner, goods merchandise, chibi character sheet" },
];

export async function waitForClipReady(maxWaitMs = 45000) {
  warmUpAI();
  const start = Date.now();
  while (!clipState.ready && Date.now() - start < maxWaitMs) {
    if (clipState.failed && !clipState.loading) return false;
    await new Promise((r) => setTimeout(r, 500));
  }
  return clipState.ready;
}

export async function scoreNsfwImage(url, redis, isSafePublicUrl) {
  if (!url || !isSafePublicUrl(url)) return { ok: false, nsfwScore: 0, sfwScore: 1, sketchScore: 1, isSketch: true, clipUsed: false };
  const hash = crypto.createHash("sha256").update(`nsfw_v2:${url}`).digest("hex").slice(0, 24);
  const cacheKey = `fb:nsfw_v2:${hash}`;
  try {
    const cached = await redis.get(cacheKey).catch(() => null);
    if (cached) {
      const parsed = JSON.parse(cached);
      if (parsed.clipUsed) return parsed;
    }
  } catch {}

  // Real neural model is REQUIRED for strict NSFW verification (never fall back to skin-tone heuristic!)
  if (!clipState.ready || !clipState.classifier || !clipState.RawImage) {
    warmUpAI();
    return { ok: false, nsfwScore: 0, sfwScore: 1, sketchScore: 0, isSketch: false, clipUsed: false };
  }

  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), 6000);
  let buf = null;
  try {
    const hdrs = {
      "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36",
      Accept: "image/*,*/*;q=0.8",
    };
    const host = new URL(url).hostname.toLowerCase();
    if (host.includes("kemono.")) hdrs.Referer = "https://kemono.cr/";
    else {
      const ref = inferThumbReferer(url);
      if (ref) hdrs.Referer = ref;
    }
    const r = await fetch(url, { headers: hdrs, redirect: "follow", signal: ctrl.signal });
    if (r.ok) {
      const ab = await r.arrayBuffer();
      if (ab && ab.byteLength >= 1024 && ab.byteLength <= 4 * 1024 * 1024) {
        buf = Buffer.from(ab);
      }
    }
  } catch {} finally {
    clearTimeout(timer);
  }
  if (!buf) return { ok: false, nsfwScore: 0, sfwScore: 1, sketchScore: 0, isSketch: false, clipUsed: false };

  // Fast <5ms sharp sketch/banner check
  let isSketch = false;
  try {
    const { data, info } = await sharp(buf)
      .resize(64, 64, { fit: "fill" })
      .removeAlpha()
      .raw()
      .toBuffer({ resolveWithObject: true });
    const pxCount = info.width * info.height;
    let whitePx = 0;
    let grayPx = 0;
    for (let i = 0; i < data.length; i += 3) {
      const r = data[i], g = data[i + 1], b = data[i + 2];
      const sat = Math.max(r, g, b) - Math.min(r, g, b);
      if (r >= 240 && g >= 240 && b >= 240) whitePx++;
      if (sat <= 12) grayPx++;
    }
    if (whitePx / pxCount >= 0.70 || grayPx / pxCount >= 0.82) {
      isSketch = true;
    }
  } catch {}

  if (isSketch) {
    const out = { ok: true, nsfwScore: 0, sfwScore: 0.2, sketchScore: 0.95, isSketch: true, clipUsed: true };
    await redis.set(cacheKey, JSON.stringify(out), "EX", 7 * 86400).catch(() => {});
    return out;
  }

  try {
    const jpegBuf = await sharp(buf)
      .resize(224, 224, { fit: "cover" })
      .jpeg({ quality: 82 })
      .toBuffer();
    const blob = new Blob([jpegBuf], { type: "image/jpeg" });
    const rawImg = await clipState.RawImage.fromBlob(blob);
    const labels = NSFW_VISUAL_PROMPTS.map((p) => p.text);
    const preds = await clipState.classifier(rawImg, labels);
    const s = {};
    for (const p of preds || []) {
      const found = NSFW_VISUAL_PROMPTS.find((vp) => vp.text === p.label);
      if (found) s[found.key] = Number(p.score || 0);
    }
    const nsfw = (s.explicit_nsfw || 0) + (s.ecchi_nude || 0);
    const sfwScore = s.sfw_clothed || 0;
    const sketchScore = s.sketch_banner || 0;
    const out = {
      ok: true,
      nsfwScore: Number(nsfw.toFixed(3)),
      sfwScore: Number(sfwScore.toFixed(3)),
      sketchScore: Number(sketchScore.toFixed(3)),
      isSketch: sketchScore >= 0.20,
      clipUsed: true,
    };
    await redis.set(cacheKey, JSON.stringify(out), "EX", 7 * 86400).catch(() => {});
    return out;
  } catch {
    return { ok: false, nsfwScore: 0, sfwScore: 1, sketchScore: 0, isSketch: false, clipUsed: false };
  }
}

// ============================================================================
// Algorithm v3 (Phase 3): 512-d CLIP Image Embedding + Expanded Style Tags
// ============================================================================

const STYLE_PROMPTS = [
  { key: "2d_anime", text: "a 2d anime illustration, hentai drawing, manga art" },
  { key: "3d_cgi", text: "a 3d cgi render, sfm animation, blender 3d character model" },
  { key: "irl", text: "a real life camera photograph of a real person" },
  { key: "cosplay", text: "a real person wearing an anime or game cosplay costume" },
  { key: "pov", text: "a first person point of view camera angle looking down" },
  { key: "solo_female", text: "a solo woman, female model alone" },
  { key: "couple", text: "a couple of two people together, intimate duo" },
  { key: "outdoor", text: "an outdoor scene in nature, beach, car, or public street" },
  { key: "femboy", text: "a feminine femboy or transgender woman in feminine clothes" },
  { key: "solo_male", text: "a solo shirtless man, muscular male body, masculine man" },
];

const EMB_CACHE_TTL_SEC = 12 * 3600;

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
  if (!a || !b || a.length !== b.length || a.length === 0) return 0;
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
  return dot / (Math.sqrt(na) * Math.sqrt(nb));
}

async function ensureVisionEncoderLoaded() {
  if (clipState.visionModel && clipState.visionProcessor) return true;
  if (clipState.visionLoading) return false;
  if (clipState.visionFailedAt && Date.now() - clipState.visionFailedAt < RETRY_COOLDOWN_MS) return false;
  clipState.visionLoading = true;
  try {
    const mod = await import("@huggingface/transformers");
    mod.env.cacheDir = "/mnt/tt-ram/hf-cache";
    mod.env.allowLocalModels = true;
    if (!clipState.RawImage) clipState.RawImage = mod.RawImage;
    const [visionModel, visionProcessor] = await Promise.all([
      mod.CLIPVisionModelWithProjection.from_pretrained("Xenova/clip-vit-base-patch32", { dtype: "q8" }),
      mod.AutoProcessor.from_pretrained("Xenova/clip-vit-base-patch32"),
    ]);
    clipState.visionModel = visionModel;
    clipState.visionProcessor = visionProcessor;
    clipState.visionLoading = false;
    return true;
  } catch {
    clipState.visionFailedAt = Date.now();
    clipState.visionLoading = false;
    return false;
  }
}

async function extractRawClipVector512(rawImg) {
  // Path 1: Reuse already-loaded zero-shot CLIP pipeline's underlying model + processor
  if (clipState.ready && clipState.classifier?.model && clipState.classifier?.processor) {
    try {
      const model = clipState.classifier.model;
      const processor = clipState.classifier.processor;
      const inputs = await processor(rawImg);
      if (inputs?.pixel_values) {
        let out = null;
        if (typeof model.get_image_features === "function") {
          out = await model.get_image_features({ pixel_values: inputs.pixel_values });
        } else if (typeof model.vision_model === "function" && typeof model.visual_projection === "function") {
          const vis = await model.vision_model({ pixel_values: inputs.pixel_values });
          const pooled = vis?.pooler_output || vis?.last_hidden_state;
          if (pooled) out = await model.visual_projection(pooled);
        }
        const data = out?.data || out?.image_embeds?.data;
        if (data && data.length >= 256) {
          return Float32Array.from(data.slice(0, 512));
        }
      }
    } catch {}
  }

  // Path 2: Lazy-load CLIPVisionModelWithProjection + AutoProcessor
  if (await ensureVisionEncoderLoaded()) {
    try {
      const inputs = await clipState.visionProcessor(rawImg);
      const out = await clipState.visionModel(inputs);
      const data = out?.image_embeds?.data || out?.data;
      if (data && data.length >= 256) {
        return Float32Array.from(data.slice(0, 512));
      }
    } catch {}
  }

  return null;
}

async function buildFallback64Vector(buf, styleScores) {
  // 64-dim compact visual + CLIP-prompt descriptor (always succeeds even if ONNX vision projection is unavailable)
  const vec = new Float32Array(64);
  try {
    const { data } = await sharp(buf)
      .resize(16, 16, { fit: "cover" })
      .removeAlpha()
      .raw()
      .toBuffer({ resolveWithObject: true });

    // 48-dim spatial RGB averages across a 4x4 grid (16 cells * 3 channels = 48)
    for (let gy = 0; gy < 4; gy++) {
      for (let gx = 0; gx < 4; gx++) {
        let rSum = 0, gSum = 0, bSum = 0;
        for (let dy = 0; dy < 4; dy++) {
          for (let dx = 0; dx < 4; dx++) {
            const idx = ((gy * 4 + dy) * 16 + (gx * 4 + dx)) * 3;
            rSum += data[idx];
            gSum += data[idx + 1];
            bSum += data[idx + 2];
          }
        }
        const base = (gy * 4 + gx) * 3;
        vec[base] = (rSum / (16 * 255)) * 2 - 1;
        vec[base + 1] = (gSum / (16 * 255)) * 2 - 1;
        vec[base + 2] = (bSum / (16 * 255)) * 2 - 1;
      }
    }
  } catch {}

  // Remaining 16 dims: style prompt scores (10 prompts) + color/contrast moments
  for (let i = 0; i < STYLE_PROMPTS.length && 48 + i < 64; i++) {
    vec[48 + i] = Number(styleScores?.[STYLE_PROMPTS[i].key] || 0) * 2 - 0.2;
  }
  return vec;
}

export async function extractClipEmbeddingAndStyle(url, redis, isSafePublicUrl) {
  if (!url || (typeof isSafePublicUrl === "function" && !isSafePublicUrl(url))) return null;
  const hash = crypto.createHash("sha256").update(url).digest("hex").slice(0, 24);
  const cacheKey = `ai:emb:v1:${hash}`;

  try {
    const cached = await redis?.get?.(cacheKey).catch(() => null);
    if (cached) return JSON.parse(cached);
  } catch {}

  const buf = await fetchImageBuffer(url);
  if (!buf) return null;

  let dhash = null;
  let jpeg224 = null;
  try {
    dhash = await computeDHash(buf);
    jpeg224 = await sharp(buf).resize(224, 224, { fit: "cover" }).jpeg({ quality: 82 }).toBuffer();
  } catch {
    return null;
  }

  let rawImg = null;
  const styleScores = {};
  const styleTags = [];
  let clipUsed = false;

  if (clipState.ready && clipState.classifier && clipState.RawImage && jpeg224) {
    try {
      const blob = new Blob([jpeg224], { type: "image/jpeg" });
      rawImg = await clipState.RawImage.fromBlob(blob);
      const labels = STYLE_PROMPTS.map((p) => p.text);
      const out = await clipState.classifier(rawImg, labels);
      const byText = new Map((out || []).map((o) => [o.label, Number(o.score || 0)]));
      for (const p of STYLE_PROMPTS) {
        styleScores[p.key] = Number((byText.get(p.text) || 0).toFixed(4));
      }
      clipUsed = true;

      // Primary visual medium tag (highest among 2d_anime / 3d_cgi / irl / cosplay if >= 0.22)
      const mediumKeys = ["2d_anime", "3d_cgi", "irl", "cosplay"];
      mediumKeys.sort((a, b) => (styleScores[b] || 0) - (styleScores[a] || 0));
      if ((styleScores[mediumKeys[0]] || 0) >= 0.22) styleTags.push(mediumKeys[0]);
      if ((styleScores.cosplay || 0) >= 0.24 && !styleTags.includes("cosplay")) styleTags.push("cosplay");

      if ((styleScores.pov || 0) >= 0.18) styleTags.push("pov");
      if ((styleScores.solo_female || 0) >= 0.18) styleTags.push("solo_female");
      if ((styleScores.couple || 0) >= 0.18) styleTags.push("couple");
      if ((styleScores.outdoor || 0) >= 0.18) styleTags.push("outdoor");
      if ((styleScores.femboy || 0) >= 0.20) styleTags.push("femboy");
      if ((styleScores.solo_male || 0) >= 0.28 && (styleScores.solo_female || 0) < 0.16) {
        styleTags.push("solo_male");
      }
    } catch {}
  }

  let clipFloat = null;
  if (rawImg) {
    clipFloat = await extractRawClipVector512(rawImg);
  }

  let clipDim = 512;
  if (!clipFloat) {
    clipFloat = await buildFallback64Vector(buf, styleScores);
    clipDim = 64;
  }

  const clipVec = quantizeEmbeddingToInt8B64(clipFloat);
  const result = {
    dhash,
    clipVec,
    clipDim,
    styleTags,
    styleScores,
    clipUsed,
  };

  if (redis?.set && (dhash || clipVec)) {
    await redis.set(cacheKey, JSON.stringify(result), "EX", EMB_CACHE_TTL_SEC).catch(() => {});
  }
  return result;
}
