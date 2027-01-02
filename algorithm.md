# FeedFap For You Algorithm v3: Blueprint

> **Goal:** After 5–10 swipes, the feed should feel like it knows exactly what you want right now, and it should never run dry, repeat itself, or stall.
> **Rule #1:** Nothing new shows up in the UI. Every change happens under the hood. The iOS and Android layouts stay exactly as they are.
> **Rule #2:** Everything is built around the user: what *they* watch, loop, save, skip and search. We don't use other users' data, and taste profiles are never shared.

---

## 0. TL;DR

| Phase | What ships | Rating |
|---|---|---|
| Today | Client-side reranking of a generic pool | **6.5 / 10** |
| **Phase 1: Brain** | Better signals, live session mood, queue re-ranking while you scroll, smart pacing | **8.0** |
| **Phase 2: Reach** | VPS personal retrieval (it fetches *for you*), pre-warmed Redis pool, instant start | **8.8** |
| **Phase 3: Eyes** | CLIP visual taste (multi-centroid), cross-source duplicate killing, on-device learning ranker | **9.3+** |

---

## 1. What we already have (audit of the current code)

The current engine is a decent starting point. We're upgrading it, not rewriting it.

| Already built | Where |
|---|---|
| Tag weights with wall-clock decay | `SmartTasteEngine.applyWallClockDecay`, `TasteV2Data.lastDecayAtSec` |
| Session tag weight (decaying) | `SmartTasteEngine.decayedSessionTagWeight` |
| Creator graph + latent clusters | `ingestPostIntoCreatorGraph`, `creatorLatentClusters`, `creatorWatchStats` |
| Dwell / loop / follow / share / profile / unmute / search signals | `UserStore.recordDwellSignal`, `recordLoopSignal`, `recordFollowSignal`, … |
| Fast-skip penalties, suppressed tags/creators, dislikes | `recordFastSkip`, `suppressedTags`, `tagPenalties`, `dislikedSimilarityKeys` |
| Visual taste (48-dim color/skin descriptor, pos/neg prototypes) | `AndroidVisualTasteAnalyzer`, `androidPos/NegVisualVectors` |
| VPS visual filter | `VPSVisualAI.filterAndScore` |
| Seen + similarity dedupe, persisted | `isSeenOrDuplicate`, `seenSimilarityKeys`, `purgeSeenUpcoming` |
| Batch ranking | `UserStore.rankWithAlgorithm` (called in `FeedModel.loadMore`) |
| iOS mirror of all of the above | `SmartTasteEngine.swift`, `UserStore.swift`, `FeedModel.swift` |

### The real gaps (why it's stuck at 6.5)
1. **Retrieval is generic.** For You pulls a random cursor from a generic pool (`GoonedAPI.randomForYouCursor`) and *then* sorts it. If your favorite niche isn't in the batch, no amount of ranking will show it to you.
2. **Ranking only happens when a batch loads.** Once a batch is in the queue its order is fixed. If you like 3 posts of a certain vibe in a row, the next ~20 posts don't react.
3. **Signals are noisy.** A video that was buffering for 4 seconds counts as "4s dwell". A skip caused by a stall counts as a fast-skip, so posts that *failed to load* get punished.
4. **Visual taste is too shallow.** A 48-dim color histogram can't tell 2D from IRL, or a solo post from a duo. It only sees "warm, skin-toned, bright".
5. **One blended taste.** Most people have 2–4 different tastes. Averaging them produces a mushy middle that doesn't match any of them.
6. **No pacing.** Nothing controls rhythm: format mix, intensity, or when to explore vs. exploit.
7. **Cross-source reposts.** The same clip on Reddit, X and Erome has different URLs, so it gets past the dedupe.

---

## 2. Design principles

1. **Invisible.** No new screens, toggles, or badges. The only touch point is the existing long-press sheet (see §12).
2. **Fast or nothing.** Time to the first post is under 300 ms and there's zero loading between swipes. If the VPS is slow, we silently fall back to today's pipeline.
3. **Taste lives on the device.** The phone holds the profile and sends the VPS only a small, anonymous "taste digest" per request.
4. **Never punish what the user didn't actually see.** Stall time is subtracted, and failed loads count as neutral.
5. **Never lock the user in.** There's always a floor of exploration so the feed evolves instead of collapsing onto 3 tags.
6. **Never break the scroll.** Re-ranking never touches the post on screen or the next one that's already preloaded (§9).

---

## 3. Architecture

```mermaid
flowchart LR
    A["Signals (watch, loop, skip, save...)"] --> B["Taste Model (long-term + session + negatives)"]
    B --> C["Taste Digest (tiny, anonymous)"]
    C --> D["VPS Retrieval (6 channels, Redis pool)"]
    D --> E["Candidates (~80, with CLIP vectors)"]
    E --> F["On-device Ranker (learned scores)"]
    F --> G["Slate Composer (pacing + spacing)"]
    G --> H["Live Queue (re-ranks while scrolling)"]
    H --> A
```

---

## 4. Signals: what counts and how much

### 4.1 Signal weights (positive)

| Signal | Weight | Notes |
|---|---|---|
| Download / Save | **+10** | Strongest intent |
| Follow creator | **+8** | Creator-level, not just post-level |
| Swipe *back* to a post | **+7** | "Wait, I want that again" is huge and we currently ignore it |
| Loop ×3+ | **+7** | |
| Loop ×2 | **+5** | Already tracked by `recordLoopSignal`, re-weighted |
| Scrub / rewind within video | **+5** | New |
| Profile tap / "more from creator" | **+4** | |
| Like | **+4** | Likes are noisy, so they're worth less than loops |
| Long-press (opened description sheet) | **+3** | New: curiosity signal |
| Full watch (≥ 90%) | **+3** | Duration-normalized (below) |
| Unmute | **+2** | |
| Carousel swiped through to the end (Erome/Reddit galleries) | **+2** | New |
| Pinch-zoom on an image | **+2** | New |
| Search for a term | **+2 to that term** | Already exists, feeds the session vector too |

### 4.2 Signal weights (negative)

| Signal | Weight | Notes |
|---|---|---|
| "Not interested" (long-press) | **−12** | Hard: post + creator cooldown + visual push-away |
| Instant skip < 0.6 s *after the first frame rendered* | **−4** | |
| Fast skip 0.6–1.5 s | **−2** | |
| Skip at 1.5–3 s | **−0.5** | Mild. They looked, then decided no |
| Left the app on this post (< 2 s in) | **−1** | Weak, a session-ender hint |
| 3 fast skips in a row on the same tag/creator | **Cooldown 45 min** | Session-only, doesn't ban it forever |

### 4.3 Noise cleaning (the part nobody else does)
- **Stall subtraction:** `effectiveWatch = wallTime − bufferingTime − backgroundedTime`. Both players already expose buffering state (ExoPlayer `STATE_BUFFERING`, AVPlayer `timeControlStatus`).
- **Dwell starts at the first rendered frame, not when the card appears.** Skipping a black card doesn't count.
- **Failed media = neutral.** If a post errors out or shows "Tap to retry", it's not a skip. It gets retried later, or dropped without a penalty.
- **Duration normalization:** `watchScore = clamp(effectiveWatch / min(duration, 30s), 0, 1.5)`. Watching 6 s of a 6 s clip beats watching 6 s of a 90 s clip. Long videos cap at 30 s so they don't dominate.
- **Autoscroll sessions** count at 0.3× (already partly handled by `isAutoScroll`).
- **Per-post cap:** one post can never contribute more than +15 or less than −12 in total.

---

## 5. Taste model: 4 layers

### 5.1 Long-term profile (weeks)
The existing `TasteV2Data`, tuned:

| Dimension | Half-life |
|---|---|
| Tags | 21 days |
| Creators | 30 days |
| Sources (X / Reddit / R34 / R34Video / Erome / OF / Fanbox mix) | 14 days |
| Format prefs | 14 days |
| Visual centroids | 30 days |

### 5.2 Session mood vector (minutes)
- An exponentially weighted vector of the **last ~12 strong interactions** (half-life about 6 swipes), over tags, creators, format and visual centroid.
- **Mood shift detection:** if the cosine between the session vector and the long-term vector drops below 0.55, the user is "in a different mood tonight". The session weight rises from 35% to 60% of the score.
- **Session resume:** reopen within 30 min and the mood continues. After 30 min idle it fades back toward long-term.

### 5.3 Negative model (separate)
- Kept separate so positives and negatives never cancel out into noise.
- Skip penalties decay fast (half-life 3 days). "Not interested" decays slowly (60 days).
- Suppression is **narrow first**: skip one creator and it cools that creator, not the whole tag. A tag only cools after skips across 3+ different creators.

### 5.4 Format and context preferences (learned, not set)
The engine learns these ratios from completion rates and adapts instead of hard-coding a mix:
- **Media:** video / GIF / image / carousel
- **Length bucket:** < 10 s, 10–30 s, 30–90 s, long
- **Style:** 2D, 3D/SFM, IRL, cosplay (from CLIP zero-shot in Phase 3, tags before that)
- **Orientation:** vertical vs. horizontal
- **Time of day:** separate light profiles for day and late night (many users want different things at 2 AM)

### 5.5 Personal tag graph
- For every liked/looped post, strengthen the edges between its tags. This is *your* co-occurrence graph and nobody else's.
- Used for **adjacent exploration**: you love A + B and often see B with C, so try C.

---

## 6. Retrieval: fetch for the user, not just sort (Phase 2)

### 6.1 Taste digest (sent with each request, ~1 KB)
```json
{
  "tags": [["tagA", 0.92], ["tagB", 0.81], "... top 10"],
  "session": [["tagC", 0.9], "... top 5"],
  "creators": ["x:@name", "r34:artist", "... top 12"],
  "sources": {"x": 0.3, "reddit": 0.25, "r34": 0.2, "r34video": 0.15, "erome": 0.1},
  "format": {"video": 0.8, "short": 0.6, "style2d": 0.4},
  "avoid": ["tagZ", "creatorQ"],
  "seenBloom": "base64 bloom filter of last ~3000 media keys",
  "centroids": ["optional: 3-6 compressed CLIP centroids (Phase 3)"]
}
```
There's no user ID. The VPS caches results by digest hash for 90 s and stores nothing else.

### 6.2 Six retrieval channels (run in parallel, 700 ms budget)

| Channel | What it pulls | Default share |
|---|---|---|
| **A. Session mood** | Posts matching the current session tags/creators | 25% (up to 45% during a mood shift) |
| **B. Core taste** | Long-term top tags across all enabled sources | 25% |
| **C. Creators you like** | New posts from high-affinity/followed creators you haven't seen | 15% |
| **D. Visual neighbors** | Nearest CLIP matches to your centroids from the pool (Phase 3) | 15% |
| **E. Adjacent exploration** | Tags from your personal tag graph plus unseen creators in your clusters | 12% |
| **F. Fresh & hot** | Each site's own top/hot (Rule34 score, Reddit upvotes, etc.) inside your source mix | 8% (safety net) |

Shares adapt. A channel whose posts you keep completing gets more weight, and one you keep skipping shrinks (min 5%, so it can recover).

### 6.3 Pre-warmed pool: how retrieval stays fast
Live-scraping 6 sites per request would be slow, so the VPS keeps a **rolling Redis pool**:
- Every 5–10 min a background crawler refreshes the top ~300 tags/creators across Rule34, R34Video, Reddit, Erome, X and OF (with the existing WARP/proxy setup).
- Each post is stored once with its metadata and a CLIP embedding computed at crawl time, **never at request time**.
- Posts are indexed by tag, creator and source in Redis sets, plus a small in-memory vector index for CLIP.
- A request then becomes a Redis set lookup + vector search, **p50 under 250 ms**.
- Rare tags that aren't in the pool trigger a one-off live fetch whose results get merged into the *next* batch, so the current batch is never held up.

### 6.4 Fallback chain (never a dead end)
`VPS personal retrieval → today's GoonedAPI For You path → cached last-good batch → offline cached posts`. The user never sees an empty feed or a spinner between posts.

---

## 7. Ranking: predicted enjoyment per post

### 7.1 Score formula
For each candidate the ranker predicts 4 probabilities and combines them:

```
score = 3.0·P(completes) + 4.0·P(loops or saves) + 2.0·P(likes)
        − 5.0·P(fast skip)
        + 0.6·freshness + 0.4·source popularity (site score)
        + explorationBonus (slot-dependent, §8)
```

### 7.2 Features (all computed on-device)
- Tag match vs. long-term, session and negatives (three separate features)
- Creator affinity, creator fatigue (how recently you saw them), creator completion rate
- Source weight, format fit, length-bucket fit, style fit, time-of-day fit
- Visual similarity: best centroid cosine + worst negative-prototype cosine
- Retrieval channel it came from
- Post age and site popularity (normalized per source)

### 7.3 Learning (Phase 3: the 9+ part)
- Phase 1 uses hand-tuned weights (the formula above).
- Phase 3 adds a **tiny on-device logistic model per user** (about 40 weights, updated with SGD after every impression). It learns *your* weighting. For example, it might discover that for you creator matters more than tags, or that loops predict saves.
- Cost is microseconds per update, it's stored in the existing taste file, and there's no server involved.
- Safety: the learned weights are blended with the hand-tuned ones (starting 20% learned, rising to 70% after 500 impressions), so a weird session can't wreck the feed.

---

## 8. Slate composer: the pacing

Ranking decides *what's good*. The composer decides *order*. Order is what creates the "one more swipe" feeling.

### 8.1 Session hook
- The **first 3 posts of every session** are the highest-confidence picks available: top creators, top loop probability. You're hooked in the first 10 seconds.

### 8.2 Rhythm pattern (repeating block of ~6)
```
[Strong hit] → [Strong hit] → [Adjacent twist] → [Strong hit] → [Format change] → [Exploration or Hot]
```
- **Adjacent twist:** same vibe, different creator or source.
- **Format change:** if you like images at all, break up long video runs and vice versa, following your learned ratio.
- **Exploration slot:** chosen by **Thompson sampling** over exploration "arms" (a tag, a creator, a source). Arms that get watched get picked more, and arms that get skipped fade out automatically.

### 8.3 Spacing rules
- Same creator: max 1 per 8 posts (unless you're actively on a streak with them, §8.4)
- Same primary tag: max 3 in a row
- Same source: max 4 in a row
- Never 2 exploration posts back-to-back
- Never 3 static images in a row if your video ratio is above 70%

### 8.4 Streak reactions
- **Ride the wave:** 2–3 strong positives on the same vibe immediately lift that vibe's share for the next ~8 posts. The creator spacing rule relaxes to 1 per 4 while the streak lasts.
- **Rescue:** 3 fast skips in a row mean whatever is next isn't working. Inject the single highest-confidence post in the buffer right away, and cut exploration to zero for 5 posts.
- **Boredom guard:** if completion rate drops across 10 posts with no skips (passive zoning out), raise novelty: fresh creators, format change, one hot post.

---

## 9. Live queue: re-ranking while you scroll (Phase 1's biggest win)

- Keep a **buffer of ~30 ranked candidates** after the current post.
- **Locked window:** the current post plus the **next 2** (already preloaded) are never reordered. That avoids the ghost-flicker and skipped-video glitches we've fought before.
- On every strong signal (|weight| ≥ 3), debounced 300 ms: re-score positions current+3 onward in the background (`Dispatchers.Default` / a Swift background actor). Then apply the new order in a single list update. Under 5 ms for 30 items.
- **Mood drift top-up:** if the session vector moves by more than 0.25 cosine, fire a background request for 15 fresh candidates tuned to the new mood and merge them into the buffer.
- **Prefetch trigger:** start the next retrieval when 60% of the buffer is consumed. The feed never empties.

---

## 10. Repeats: killing them for good

What already exists: media-key dedupe, similarity keys, persisted seen IDs, and purging seen posts from the upcoming queue.

Additions:
- **Cross-source duplicate killer (Phase 3):** the same clip reposted on Reddit, X and Erome produces nearly identical CLIP embeddings. Cosine ≥ 0.97 against anything seen in the last 14 days means drop. This is the "I saw this exact video on X 5 minutes ago" fix.
- **Seen bloom filter sent to the VPS** so repeats are filtered *before* they come over the network.
- **Persisted across app restarts and reinstall-safe** (the bloom filter goes in the encrypted store).
- **Re-surfacing rule:** a post you *saved or looped* may come back only after 21+ days, at most 1 per 50 posts, as a deliberate "throwback". Nothing else ever repeats.

---

## 11. Zero-friction scrolling (the feel)

- **Instant start:** on app close, snapshot the next 8 ranked posts plus their first media chunk. On open, the first post plays in under 300 ms while the fresh batch loads behind it.
- **Preload depth 3:** the next 3 posts' media are warm, and thumbnails for the next 8.
- **Adaptive quality:** on slow networks, start at lower quality and upgrade in place instead of showing a spinner.
- **No dead ends:** the fallback chain from §6.4, plus a retry for failed media that slots the post back in later instead of showing an error card when possible.
- **Session continuity:** mood carries over if reopened within 30 min (§5.2).

---

## 12. UI changes (minimal)

| Change | Where | Visible? |
|---|---|---|
| "Not interested" and "More like this" rows | **Existing** long-press description sheet (iOS + Android) | Two rows in a sheet that already exists |
| Everything else | Under the hood | No |
| Feed Vibe | Stays hidden behind Telegram `/enable` | No |
| "Why this post" debug info | Admin-only (already exists as `tasteInfo`) | Admin only |

- **More like this:** injects 5 posts with the closest visual + tag match into positions current+3 onward and lifts the session vector.
- **Not interested:** −12, creator cooldown, tag penalty after repeats, and pushes that visual cluster into the negative prototypes.

---

## 13. Visual taste v2 (Phase 3)

- **Replace the 48-dim color descriptor with CLIP ViT-B/32 (512-d)**, computed on the VPS at crawl time and shipped with each candidate as an int8-quantized vector (512 bytes).
- **Multi-centroid taste:** run incremental k-means (k = 3–6) over the embeddings of your saved, looped and liked posts. Each centroid is one of your tastes. Candidates are scored against the *nearest* centroid, not an average, so separate tastes stay separate.
- **Zero-shot style tags:** CLIP text prompts label every post as 2D / 3D / IRL / cosplay / POV / solo / duo, etc. This finally gives tagless X, Erome and Fanbox posts real tags.
- **Negative prototypes** (from "Not interested" and hard skips) push scores down near disliked looks.
- The on-device 48-dim descriptor stays as an offline fallback.

---

## 14. Cold start (new users / reset taste)

- **First 20 posts = taste probe:** a deliberately diverse slate across sources, styles and formats, all high-popularity so each probe is a fair test.
- **Fast learning rate** for the first 50 interactions (3× weight), then normal.
- Existing pinned categories and tags from Settings seed the profile instantly.
- By around post 15 the session vector is usually enough to switch to full personalization.

---

## 15. Which feeds get what

| Feed | Gets |
|---|---|
| **For You** | Everything |
| **𝕏 For You, Reddit, Rule34, R34Video, Erome** | Signals + live re-ranking + spacing + dedupe (their retrieval stays source-specific) |
| **Following / Profiles / Search** | Dedupe + signal tracking only. Order stays chronological/relevance as the user expects |
| **FANBOX / Pixiv** | **Untouched** (working well). Only contributes signals when mixed into For You |
| **Art / Doujinshi** | Not in scope (separate reader app) |

---

## 16. Performance & battery budget

| Item | Budget |
|---|---|
| First post on launch | < 300 ms (instant-start snapshot) |
| VPS retrieval p50 / p95 | < 250 ms / < 700 ms (then fallback) |
| On-device rank of 80 candidates | < 8 ms, off the main thread |
| Live re-rank of 30 buffered | < 5 ms, debounced |
| Digest upload | ~1 KB gzip |
| Candidate payload | ~80 posts × (meta + 512 B vector) ≈ 60 KB gzip |
| Learning update | microseconds, saved with the existing debounced `scheduleSave` |

Android: keep every composable under the DEX register limit (`OVER_255 = 0`). All ranking goes in plain Kotlin objects, not composables.
iOS: ranking lives in a background actor, Swift 6 `Sendable`-clean.

---

## 17. Privacy & security
- The profile, learned weights and centroids stay **on the device** in the existing encrypted store.
- The VPS gets a digest without any user ID, and caches it only by hash (90 s TTL).
- The seen bloom filter is one-way. You can't read the history back out of it.
- Taste reset in Settings wipes everything locally, instantly.

---

## 18. Admin tuning (Telegram)

**`/algo`** works like `/enable`: inline buttons that update remote config live, with no app update.
- Exploration rate (default 12%), session weight, decay half-lives, channel shares, spacing rules
- Kill switch: **"Use v3 algorithm"** on/off, which falls back to today's engine instantly if anything misbehaves

---

## 19. How we'll prove it works (before it ships)

1. **Persona simulator on the VPS:** scripted fake users (e.g. "loves tag A + creator B, hates tag Z, prefers short videos"), each scrolling 300 posts against the real pipeline. Pass criteria:
   - By post 20, at least 60% of posts match the persona's taste
   - After a mid-session mood switch, at least 50% of posts match the new mood **within 6 swipes**
   - 0 exact repeats and 0 cross-source duplicates in 300 posts
   - Exploration stays between 8% and 18%
2. **Glitch tests:** rapid swiping while re-ranks fire. There must be no flicker, no skipped video, and no ghost frames (the locked window is verified).
3. **Stall tests:** throttled network. Buffering posts must not be penalized.
4. **Build checks:** Android compiles with the DEX audit passing, iOS CI is green, and the **APK actually opens** on the emulator before anything goes to Telegram.

---

## 20. Rollout plan

### Phase 1: Brain (6.5 → 8.0). Device-only, no VPS changes
- Stall-corrected dwell, new signals (swipe-back, scrub, long-press, carousel, zoom), re-weighted table
- Separate negative model and narrow-first suppression
- Session mood vector, mood-shift detection, session resume
- Live queue re-ranking with a locked window, rescue and ride-the-wave behavior
- Slate composer (hook, rhythm, spacing, Thompson-sampled exploration)
- "Not interested" / "More like this" in the existing long-press sheet
- **Files:** `SmartTasteEngine.kt/.swift`, `UserStore.kt/.swift`, `FeedModel.kt/.swift`, the player views (buffering/first-frame hooks), plus the long-press sheet

### Phase 2: Reach (8.0 → 8.8)
- VPS `/v1/foryou/v2` with taste digest, 6 channels and adaptive shares
- Background crawler + Redis pool + seen bloom filter
- Instant-start snapshot, prefetch at 60%, fallback chain
- Telegram `/algo` + kill switch
- **Files:** `backend/vps/foryou-engine.js` (new), `server.js`, `license-worker.js`, `GoonedAPI`/For You fetch path on both apps

### Phase 3: Eyes (8.8 → 9.3+)
- CLIP embeddings at crawl time, int8 vectors on candidates
- Multi-centroid visual taste, zero-shot style tags, negative prototypes
- Cross-source duplicate killer
- On-device learned ranker, blended with hand-tuned weights
- Persona simulator pass criteria met before release

---

## 21. Risks & mitigations

| Risk | Mitigation |
|---|---|
| Filter bubble / feed collapses onto 3 tags | Exploration floor (8%), boredom guard, adjacent exploration channel |
| Re-rank causes flicker or skipped videos | Locked window (current + 2), single atomic list update, glitch tests |
| Buffering punishes good posts | Stall subtraction, first-frame start, failed load = neutral |
| VPS slow or down | 700 ms hard timeout, then today's pipeline, then the cached batch |
| Learned ranker goes weird | Blended with hand-tuned weights and capped, plus the `/algo` kill switch |
| Battery / data | Vectors computed server-side, int8, gzip, debounced saves |
| Android DEX register limit | All logic in non-composable classes, `javap` audit each build |

---

**Status:** Plan only. Nothing coded yet. Waiting for your greenlight (all 3 phases in order, or Phase 1 first).
