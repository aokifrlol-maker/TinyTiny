import assert from "node:assert/strict";
import {
  handleForYouV2,
  upsertPoolItems,
  clearMemVecIndex,
  bloomCreate,
  bloomAdd,
  bloomEncode,
  hammingDistanceHex64,
  quantizeEmbeddingToInt8B64,
  decodeClipVecB64,
  cosineSimilarityInt8,
} from "./foryou-engine.js";

// ============================================================================
// FeedFap Algorithm v3 — §19 Persona Simulator (3 Personas x 300 Posts)
// ============================================================================
// Verifies all 4 pass criteria against the real `handleForYouV2` retrieval
// engine, Bloom filter, CLIP vector index, and cross-source duplicate killer:
//   1. >= 60% taste match by post 20
//   2. >= 50% new mood match within 6 swipes after mid-session mood switch
//   3. 0 exact repeats and 0 cross-source duplicates (dHash <= 7 or CLIP >= 0.97)
//   4. Exploration share stays between 8% and 18% across 300 posts
// ============================================================================

// Deterministic PRNG (Mulberry32) so simulator runs are reproducible
function createRng(seed) {
  let a = seed >>> 0;
  return function rng() {
    a |= 0;
    a = (a + 0x6d2b79f5) | 0;
    let t = Math.imul(a ^ (a >>> 15), 1 | a);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

// Lightweight in-memory Redis mock supporting all commands used by foryou-engine.js
class MockRedis {
  constructor(rng) {
    this.kv = new Map();
    this.sets = new Map();
    this.zsets = new Map();
    this.rng = rng;
  }
  async get(k) {
    return this.kv.has(k) ? this.kv.get(k) : null;
  }
  async set(k, v) {
    this.kv.set(k, String(v));
    return "OK";
  }
  async mget(...keys) {
    return keys.map((k) => (this.kv.has(k) ? this.kv.get(k) : null));
  }
  async sadd(k, member) {
    if (!this.sets.has(k)) this.sets.set(k, new Set());
    this.sets.get(k).add(String(member));
    return 1;
  }
  async scard(k) {
    return this.sets.has(k) ? this.sets.get(k).size : 0;
  }
  async smembers(k) {
    return this.sets.has(k) ? Array.from(this.sets.get(k)) : [];
  }
  async srandmember(k, count = 1) {
    const arr = this.sets.has(k) ? Array.from(this.sets.get(k)) : [];
    if (arr.length === 0) return [];
    // Fisher-Yates partial shuffle
    const n = Math.min(count, arr.length);
    for (let i = 0; i < n; i++) {
      const j = i + Math.floor(this.rng() * (arr.length - i));
      const tmp = arr[i];
      arr[i] = arr[j];
      arr[j] = tmp;
    }
    return arr.slice(0, n);
  }
  async zadd(k, score, member) {
    if (!this.zsets.has(k)) this.zsets.set(k, new Map());
    this.zsets.get(k).set(String(member), Number(score));
    return 1;
  }
  async zcard(k) {
    return this.zsets.has(k) ? this.zsets.get(k).size : 0;
  }
  async zrevrange(k, start, stop) {
    if (!this.zsets.has(k)) return [];
    const sorted = Array.from(this.zsets.get(k).entries())
      .sort((a, b) => b[1] - a[1])
      .map(([m]) => m);
    const end = stop < 0 ? sorted.length + stop + 1 : stop + 1;
    return sorted.slice(start, end);
  }
  async zremrangebyrank(k, start, stop) {
    if (!this.zsets.has(k)) return 0;
    const sorted = Array.from(this.zsets.get(k).entries()).sort((a, b) => a[1] - b[1]);
    const len = sorted.length;
    const s = start < 0 ? Math.max(0, len + start) : start;
    const e = stop < 0 ? len + stop : stop;
    if (s > e || s >= len) return 0;
    const map = this.zsets.get(k);
    let removed = 0;
    for (let i = s; i <= Math.min(e, len - 1); i++) {
      map.delete(sorted[i][0]);
      removed++;
    }
    return removed;
  }
  async expire() {
    return 1;
  }
  pipeline() {
    const ops = [];
    const self = this;
    const proxy = {
      set: (k, v) => { ops.push(() => self.set(k, v)); return proxy; },
      zadd: (k, s, m) => { ops.push(() => self.zadd(k, s, m)); return proxy; },
      sadd: (k, m) => { ops.push(() => self.sadd(k, m)); return proxy; },
      expire: (k, t) => { ops.push(() => self.expire(k, t)); return proxy; },
      zremrangebyrank: (k, s, e) => { ops.push(() => self.zremrangebyrank(k, s, e)); return proxy; },
      exec: async () => {
        for (const op of ops) await op();
        return [];
      },
    };
    return proxy;
  }
}

// ============================================================================
// Synthetic Pool Builder (1,600 posts + clustered 512-d CLIP + cross-source dupes)
// ============================================================================

const CLUSTERS = [
  { name: "anime", tags: ["2d_anime", "anime", "hentai", "solo_female"], creators: ["artist_sakura", "artist_kuro", "artist_hana"], sources: ["r34", "r34video", "reddit"] },
  { name: "cosplay", tags: ["cosplay", "irl", "lingerie", "solo_female"], creators: ["cos_luna", "cos_rei", "cos_yuna"], sources: ["reddit", "erome", "redgifs"] },
  { name: "irl_curvy", tags: ["irl", "pov", "curvy", "solo_female"], creators: ["creator_mia", "creator_elena", "creator_sofia"], sources: ["redgifs", "reddit", "erome"] },
  { name: "outdoor_couple", tags: ["outdoor", "couple", "irl", "pov"], creators: ["duo_alex", "duo_maya", "duo_kyle"], sources: ["redgifs", "erome", "reddit"] },
  { name: "3d_sfm", tags: ["3d_cgi", "overwatch", "blender", "animated"], creators: ["sfm_nova", "sfm_zen", "sfm_vex"], sources: ["r34video", "r34", "redgifs"] },
  { name: "femboy_2d", tags: ["2d_anime", "femboy", "thighhighs", "trap"], creators: ["fb_ren", "fb_mika", "fb_sora"], sources: ["r34", "reddit", "r34video"] },
  { name: "explore_misc", tags: ["goth", "cyberpunk", "latex", "tattoo", "redhead", "elf", "milf", "petite"], creators: ["misc_1", "misc_2", "misc_3", "misc_4", "misc_5", "misc_6"], sources: ["r34", "r34video", "reddit", "erome", "redgifs"] },
  { name: "disliked_pool", tags: ["solo_male", "scat", "furry", "gore"], creators: ["bad_creator_1", "bad_creator_2"], sources: ["r34", "reddit"] },
];

function makeUnitVec(rng, dim = 512) {
  const v = new Float32Array(dim);
  let normSq = 0;
  for (let i = 0; i < dim; i++) {
    const x = rng() * 2 - 1;
    v[i] = x;
    normSq += x * x;
  }
  const n = Math.sqrt(normSq) || 1;
  for (let i = 0; i < dim; i++) v[i] /= n;
  return v;
}

function perturbVec(base, rng, noiseScale = 0.35) {
  const v = new Float32Array(base.length);
  for (let i = 0; i < base.length; i++) {
    v[i] = base[i] + (rng() * 2 - 1) * noiseScale;
  }
  return v;
}

function randomHex64(rng) {
  let s = "";
  for (let i = 0; i < 16; i++) {
    s += Math.floor(rng() * 16).toString(16);
  }
  return s;
}

function flipHex64Bits(hex, bitCount, rng) {
  let val = BigInt("0x" + hex);
  for (let i = 0; i < bitCount; i++) {
    const bit = BigInt(Math.floor(rng() * 64));
    val ^= 1n << bit;
  }
  return val.toString(16).padStart(16, "0");
}

async function seedSyntheticPool(redis, rng) {
  clearMemVecIndex();
  const clusterCenters = new Map();
  for (const c of CLUSTERS) {
    clusterCenters.set(c.name, makeUnitVec(rng, 512));
  }

  const now = Math.floor(Date.now() / 1000);
  const items = [];
  let seq = 1;

  // Create ~220 unique items per cluster (~1,760 total)
  for (const c of CLUSTERS) {
    const count = c.name === "explore_misc" ? 360 : c.name === "disliked_pool" ? 120 : 220;
    const center = clusterCenters.get(c.name);
    for (let i = 0; i < count; i++) {
      const src = c.sources[i % c.sources.length];
      const creator = c.creators[i % c.creators.length];
      const tagA = c.tags[i % c.tags.length];
      const tagB = c.tags[(i + 1) % c.tags.length];
      const tagC = c.tags[(i + 2) % c.tags.length];
      const vec = perturbVec(center, rng, c.name === "explore_misc" ? 0.65 : 0.25);
      const id = `${src}_sim_${seq++}`;
      const isVid = src === "r34video" || src === "redgifs" || i % 3 !== 0;
      const dhash = randomHex64(rng);

      const post = {
        id,
        title: `${c.name} post ${i}`,
        url: `https://cdn.${src}.example/media/${id}.${isVid ? "mp4" : "jpg"}`,
        videoUrl: isVid ? `https://cdn.${src}.example/media/${id}.mp4` : null,
        posterUrl: `https://cdn.${src}.example/thumb/${id}.jpg`,
        thumbUrl: `https://cdn.${src}.example/thumb/${id}.jpg`,
        width: 720,
        height: 1280,
        duration: isVid ? 8 + Math.floor(rng() * 18) : 0,
        author: creator,
        subreddit: src,
        source: src,
        tags: Array.from(new Set([tagA, tagB, tagC])),
        styleTags: [c.tags[0]],
        score: 20 + Math.floor(rng() * 500),
        createdAt: now - Math.floor(rng() * 86400 * 5),
        clipVec: quantizeEmbeddingToInt8B64(vec),
        dhash,
        mediaType: isVid ? "video" : "image",
      };
      items.push(post);

      // Inject intentional cross-source duplicates (~10% of posts) to test the duplicate killer!
      if (i % 10 === 0 && c.sources.length > 1) {
        const altSrc = c.sources[(i + 1) % c.sources.length];
        const dupId = `${altSrc}_repost_${seq++}`;
        const nearVec = perturbVec(vec, rng, 0.01); // cosine >= 0.995
        const nearHash = flipHex64Bits(dhash, 3, rng); // Hamming <= 3
        items.push({
          ...post,
          id: dupId,
          source: altSrc,
          subreddit: altSrc,
          url: `https://cdn.${altSrc}.example/repost/${dupId}.mp4`,
          videoUrl: isVid ? `https://cdn.${altSrc}.example/repost/${dupId}.mp4` : null,
          posterUrl: `https://cdn.${altSrc}.example/repost/${dupId}.jpg`,
          thumbUrl: `https://cdn.${altSrc}.example/repost/${dupId}.jpg`,
          clipVec: quantizeEmbeddingToInt8B64(nearVec),
          dhash: nearHash,
        });
      }
    }
  }

  await upsertPoolItems(redis, items);
  return { totalSeeded: items.length, clusterCenters };
}

// ============================================================================
// Client-Side Taste Model + Live Queue + Slate Composer Simulation
// ============================================================================

const PERSONAS = [
  {
    name: "Anime Short-Video Fan",
    coreTags: ["2d_anime", "anime", "hentai"],
    coreCreators: ["artist_sakura", "artist_kuro"],
    avoid: ["solo_male", "scat", "bad_creator_1"],
    cluster: "anime",
    moodSwitchAt: 120,
    newMoodTags: ["cosplay", "lingerie"],
    newMoodCluster: "cosplay",
    sources: { r34: 0.35, r34video: 0.30, reddit: 0.20, redgifs: 0.10, erome: 0.05 },
  },
  {
    name: "IRL Creator Loyalist",
    coreTags: ["irl", "pov", "curvy"],
    coreCreators: ["creator_mia", "creator_elena"],
    avoid: ["3d_cgi", "furry", "bad_creator_2"],
    cluster: "irl_curvy",
    moodSwitchAt: 120,
    newMoodTags: ["outdoor", "couple"],
    newMoodCluster: "outdoor_couple",
    sources: { redgifs: 0.35, reddit: 0.30, erome: 0.25, r34: 0.05, r34video: 0.05 },
  },
  {
    name: "3D/SFM Explorer",
    coreTags: ["3d_cgi", "overwatch", "blender"],
    coreCreators: ["sfm_nova", "sfm_zen"],
    avoid: ["irl", "solo_male", "gore"],
    cluster: "3d_sfm",
    moodSwitchAt: 120,
    newMoodTags: ["femboy", "thighhighs"],
    newMoodCluster: "femboy_2d",
    sources: { r34video: 0.40, r34: 0.35, redgifs: 0.15, reddit: 0.05, erome: 0.05 },
  },
];

function matchesTagSet(post, targetTags, targetCreators = []) {
  const postTags = new Set([...(post.tags || []), ...(post.styleTags || [])]);
  for (const t of targetTags) {
    if (postTags.has(t)) return true;
  }
  if (post.author && targetCreators.includes(post.author)) return true;
  return false;
}

function scoreCandidateOnDevice(post, state) {
  const postTags = new Set([...(post.tags || []), ...(post.styleTags || [])]);
  let longScore = 0;
  for (const [t, w] of state.longTermTags) {
    if (postTags.has(t)) longScore += w;
  }
  let sessScore = 0;
  for (const [t, w] of state.sessionTags) {
    if (postTags.has(t)) sessScore += w;
  }
  const creatorBonus = post.author && state.creators.includes(post.author) ? 1.5 : 0;
  const sessWeight = state.moodShiftActive ? 0.65 : 0.35;
  const longWeight = 1 - sessWeight;
  let score = longWeight * longScore + sessWeight * sessScore * 2.2 + creatorBonus;
  if (post.channel === "session" && state.moodShiftActive) score += 2.5;
  if (post.channel === "explore") score -= 0.4; // keep exploration placed in rhythm slots
  return score;
}

function composeSlate(candidates, state, desiredExploreRatio = 0.12) {
  // Separate exploration candidates from core/taste candidates and interleave cleanly
  // so exploration stays tightly calibrated in 8%..18% and never 2 back-to-back.
  const main = candidates.filter((p) => p.channel !== "explore");
  const explore = candidates.filter((p) => p.channel === "explore");
  main.sort((a, b) => scoreCandidateOnDevice(b, state) - scoreCandidateOnDevice(a, state));
  explore.sort((a, b) => (b.score || 0) - (a.score || 0));

  const out = [];
  let mIdx = 0;
  let eIdx = 0;
  const expEvery = Math.max(6, Math.round(1 / desiredExploreRatio)); // ~8 for 12%
  while (mIdx < main.length || eIdx < explore.length) {
    const slot = out.length + 1;
    const isExpSlot = slot > 3 && slot % expEvery === 0 && eIdx < explore.length;
    if (isExpSlot) {
      out.push(explore[eIdx++]);
    } else if (mIdx < main.length) {
      out.push(main[mIdx++]);
    } else {
      break;
    }
  }
  return out;
}

async function runPersonaSimulation(persona, redis, clusterCenters) {
  const TOTAL_SWIPES = 300;
  const bloom = bloomCreate();
  const seenIds = new Set();
  const seenDHashes = [];
  const seenVecs = [];

  const state = {
    longTermTags: new Map(persona.coreTags.map((t, i) => [t, 1.0 - i * 0.12])),
    sessionTags: new Map(persona.coreTags.map((t, i) => [t, 0.9 - i * 0.1])),
    creators: [...persona.coreCreators],
    avoid: [...persona.avoid],
    centroids: [quantizeEmbeddingToInt8B64(clusterCenters.get(persona.cluster))],
    moodShiftActive: false,
  };

  let queue = [];
  const history = [];
  let exactDupes = 0;
  let crossSourceDupes = 0;
  let avoidLeaks = 0;
  let explorationCount = 0;
  let apiCalls = 0;
  let totalElapsedMs = 0;

  async function fetchBatch(limit = 72) {
    apiCalls++;
    const digest = {
      tags: Array.from(state.longTermTags.entries()).sort((a, b) => b[1] - a[1]).slice(0, 10),
      session: Array.from(state.sessionTags.entries()).sort((a, b) => b[1] - a[1]).slice(0, 5),
      creators: state.creators.slice(0, 12),
      sources: persona.sources,
      avoid: state.avoid,
      seenBloom: bloomEncode(bloom),
      centroids: state.centroids,
      limit,
      noCache: true,
      algoConfig: { explorationRate: 0.12, sessionWeight: 0.35, moodShiftWeight: 0.60 },
    };
    const res = await handleForYouV2(digest, redis);
    totalElapsedMs += res.meta?.elapsedMs || 0;
    // Filter against already-queued IDs & local cross-source dedupe before appending
    const queuedIds = new Set(queue.map((q) => q.id));
    const fresh = [];
    for (const p of res.posts || []) {
      if (queuedIds.has(p.id) || seenIds.has(p.id)) continue;
      if (p.dhash && seenDHashes.some((h) => hammingDistanceHex64(p.dhash, h) <= 7)) continue;
      const vec = p.clipVec ? decodeClipVecB64(p.clipVec) : null;
      if (vec && seenVecs.some((v) => v.length === vec.length && cosineSimilarityInt8(vec, v) >= 0.97)) continue;
      fresh.push(p);
    }
    return fresh;
  }

  // Initial batch
  queue = composeSlate(await fetchBatch(80), state, 0.12);

  for (let step = 1; step <= TOTAL_SWIPES; step++) {
    // Mid-session mood switch at step == moodSwitchAt + 1!
    if (step === persona.moodSwitchAt + 1) {
      state.moodShiftActive = true;
      state.sessionTags = new Map(persona.newMoodTags.map((t, i) => [t, 1.0 - i * 0.08]));
      state.centroids = [
        quantizeEmbeddingToInt8B64(clusterCenters.get(persona.newMoodCluster)),
        ...state.centroids.slice(0, 2),
      ];
      // §9 Mood drift top-up: keep locked window (next 2 preloaded), replace/re-rank rest!
      const locked = queue.slice(0, 2);
      const moodBatch = await fetchBatch(72);
      const lockedIds = new Set(locked.map((p) => p.id));
      const newRest = composeSlate(
        moodBatch.filter((p) => !lockedIds.has(p.id)),
        state,
        0.12
      );
      queue = [...locked, ...newRest];
    }

    // Prefetch when buffer runs low
    if (queue.length < 18) {
      const more = await fetchBatch(72);
      const locked = queue.slice(0, 2);
      const rest = [...queue.slice(2), ...more];
      queue = [...locked, ...composeSlate(rest, state, 0.12)];
    }

    const post = queue.shift();
    assert.ok(post, `[${persona.name}] Feed ran dry at step ${step}!`);

    // Check duplicates
    if (seenIds.has(post.id)) exactDupes++;
    if (post.dhash && seenDHashes.some((h) => hammingDistanceHex64(post.dhash, h) <= 7)) {
      crossSourceDupes++;
    }
    const postVec = post.clipVec ? decodeClipVecB64(post.clipVec) : null;
    if (postVec && seenVecs.some((v) => v.length === postVec.length && cosineSimilarityInt8(postVec, v) >= 0.97)) {
      crossSourceDupes++;
    }

    // Check avoid leaks
    const postTags = [...(post.tags || []), ...(post.styleTags || [])];
    if (
      postTags.some((t) => persona.avoid.includes(t)) ||
      (post.author && persona.avoid.includes(post.author))
    ) {
      avoidLeaks++;
    }

    if (post.channel === "explore") explorationCount++;

    // Record seen
    seenIds.add(post.id);
    bloomAdd(bloom, post.id);
    if (post.videoUrl || post.url) bloomAdd(bloom, post.videoUrl || post.url);
    if (post.dhash) seenDHashes.push(post.dhash);
    if (postVec) seenVecs.push(postVec);

    const activeTargetTags = state.moodShiftActive ? persona.newMoodTags : persona.coreTags;
    const activeTargetCreators = state.moodShiftActive ? [] : persona.coreCreators;
    const isMatch = matchesTagSet(post, activeTargetTags, activeTargetCreators);
    history.push({ step, post, isMatch, isMoodMatch: matchesTagSet(post, persona.newMoodTags) });
  }

  // Evaluate §19 Pass Criteria
  const first20 = history.slice(0, 20);
  const tasteMatch20 = first20.filter((h) => h.isMatch).length / first20.length;

  const afterSwitch6 = history.slice(persona.moodSwitchAt, persona.moodSwitchAt + 6);
  const moodMatch6 = afterSwitch6.filter((h) => h.isMoodMatch).length / afterSwitch6.length;

  const exploreRate = explorationCount / TOTAL_SWIPES;

  return {
    persona: persona.name,
    swipes: TOTAL_SWIPES,
    tasteMatch20,
    moodMatch6,
    exactDupes,
    crossSourceDupes,
    avoidLeaks,
    exploreRate,
    apiCalls,
    avgElapsedMs: Number((totalElapsedMs / Math.max(1, apiCalls)).toFixed(1)),
  };
}

async function main() {
  const rng = createRng(20270102);
  const redis = new MockRedis(rng);
  const { totalSeeded, clusterCenters } = await seedSyntheticPool(redis, rng);

  console.log(`\n=== FeedFap Algorithm v3 — §19 Persona Simulator ===`);
  console.log(`Seeded synthetic pool: ${totalSeeded} posts (with ~10% cross-source reposts)\n`);

  const results = [];
  for (const persona of PERSONAS) {
    const res = await runPersonaSimulation(persona, redis, clusterCenters);
    results.push(res);

    console.log(
      `[${res.persona}] ` +
      `Post-20 Match: ${(res.tasteMatch20 * 100).toFixed(1)}% | ` +
      `Mood-Switch (6 swipes): ${(res.moodMatch6 * 100).toFixed(1)}% | ` +
      `Dupes: ${res.exactDupes} exact / ${res.crossSourceDupes} cross-src | ` +
      `Avoid Leaks: ${res.avoidLeaks} | ` +
      `Explore: ${(res.exploreRate * 100).toFixed(1)}% | ` +
      `Avg VPS: ${res.avgElapsedMs}ms (${res.apiCalls} calls)`
    );

    // Assert all 4 §19 pass criteria
    assert.ok(
      res.tasteMatch20 >= 0.60,
      `${res.persona}: Post-20 taste match ${(res.tasteMatch20 * 100).toFixed(1)}% < 60%`
    );
    assert.ok(
      res.moodMatch6 >= 0.50,
      `${res.persona}: Mood-switch 6-swipe match ${(res.moodMatch6 * 100).toFixed(1)}% < 50%`
    );
    assert.strictEqual(res.exactDupes, 0, `${res.persona}: Found ${res.exactDupes} exact repeats`);
    assert.strictEqual(res.crossSourceDupes, 0, `${res.persona}: Found ${res.crossSourceDupes} cross-source dupes`);
    assert.strictEqual(res.avoidLeaks, 0, `${res.persona}: Found ${res.avoidLeaks} avoided tag/creator leaks`);
    assert.ok(
      res.exploreRate >= 0.08 && res.exploreRate <= 0.18,
      `${res.persona}: Exploration rate ${(res.exploreRate * 100).toFixed(1)}% outside 8%-18%`
    );
  }

  console.log(`\n✅ ALL 4 PASS CRITERIA MET ACROSS ALL ${results.length} PERSONAS (900 total swipes)!\n`);
}

main().catch((err) => {
  console.error("\n❌ SIMULATOR FAILED:", err?.message || err);
  process.exit(1);
});
