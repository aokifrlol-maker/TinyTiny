# Fixes30.md — Deep-Dive Audit & Master Fix Plan (v2.3.0)

> **Status:** Audit complete. **Zero code modified yet** — awaiting your greenlight to execute.

---

## 1. Deep-Dive: Why Pixiv & FANBOX Still Show "Failed to load / Please retry"

### Root Cause A (CRITICAL — Kills 99–100% of All Pixiv & FANBOX Posts on iOS & Android)
- **What happens:**
  1. Our VPS (`backend/vps/pixiv-engine.js:218-221, 270`) wraps every Pixiv & FANBOX media URL in:
     - `https://tinytiny-license.aokifrlol.workers.dev/v1/media/proxy?url=https%3A%2F%2Fi.pximg.net%2F...`
     - `https://tinytiny-license.aokifrlol.workers.dev/v1/pixiv/ugoira?id=152853207`
  2. Both iOS ([Models.swift](file:///c:/Users/Bella/Downloads/TinyTiny/FapFeed/Models.swift#L150-L207)) and Android ([Models.kt](file:///c:/Users/Bella/Downloads/TinyTiny/APK%20VERSION/app/src/main/java/com/bella/tinytiny/Models.kt#L165-L202)) compute `Gif.canonicalDedupeKey` from **`host + path` ONLY — stripping the `?url=` and `?id=` query string!**
  3. **Result:** Every single Pixiv & FANBOX image gets the **EXACT SAME dedupe key**:
     `media_tinytiny-license.aokifrlol.workers.dev/v1/media/proxy`
     and every single Ugoira gets:
     `media_tinytiny-license.aokifrlol.workers.dev/v1/pixiv/ugoira`
  4. **Chain reaction:**
     - On load #1, `mediaKeys.insert(post.canonicalDedupeKey)` drops **48 out of 49** posts as "duplicates".
     - The second that 1 surviving post appears, `UserStore.markSeen()` writes `media_tinytiny-license.aokifrlol.workers.dev/v1/media/proxy` into `seenSet`.
     - On every load after that, **100% of all Pixiv & FANBOX posts match `seenSet` and are silently dropped**, leaving `items = []` → **"Couldn't load / Please retry"**!

### Root Cause B — Android Ugoira Treated as Static Image
- [Models.kt](file:///c:/Users/Bella/Downloads/TinyTiny/APK%20VERSION/app/src/main/java/com/bella/tinytiny/Models.kt#L317-L330) is missing `/v1/pixiv/ugoira` in `isPlayableVideoURLString` (iOS has it, Android didn't), so Ugoira videos fail to enter `ExoPlayer`.

### Root Cause C — iOS Login Wall Flashes Before `isLoading`
- [FeedView.swift](file:///c:/Users/Bella/Downloads/TinyTiny/FapFeed/FeedView.swift#L1449-L1471) checks `model.source.isPixivFeed && !store.data.pixivSession.isConnected` **before** `model.isLoading`, blocking Ranking / For You / FANBOX Discover / Ugoira (all of which work even when logged out) while loading.

### Root Cause D — Backend `pixiv-engine.js` Double-Proxy & Redundant Round-Trips
- [pixiv-engine.js](file:///c:/Users/Bella/Downloads/TinyTiny/backend/vps/pixiv-engine.js#L587) double-proxies `images[0]` when a FANBOX post has no `cover.url`.
- [PixivService.kt](file:///c:/Users/Bella/Downloads/TinyTiny/APK%20VERSION/app/src/main/java/com/bella/tinytiny/PixivService.kt#L87-L94) makes up to 3 sequential FANBOX calls (`supporting` → `following` → `discover`) even though the VPS already handles that fallback in 1 call.

### Exact Fix for Pixiv & FANBOX
1. **Fix `canonicalDedupeKey` (`Models.swift` & `Models.kt`):**
   - If the URL path is `/v1/media/proxy` or `/v1/media/faststart` or `/v1/media/reddit-mux`, **unwrap the `?url=` query param** and normalize the *underlying* real media URL (or fall back to `post.id` for `/v1/pixiv/ugoira?id=...` and `isPixivPost`).
   - Also run a one-time cleanup in `UserStore.init()` that purges any poisoned `"media_tinytiny-license.aokifrlol.workers.dev/v1/media/proxy"` and `.../v1/pixiv/ugoira` entries from the user's saved `seenSet` so existing installs recover immediately without wiping data!
2. **Add `/v1/pixiv/ugoira` to Android `isPlayableVideoURLString` (`Models.kt`).**
3. **Fix iOS `FeedStateView` ordering (`FeedView.swift`):** Check `isLoading` first, and only show the login gate on `following` / `bookmarks` when unconnected.
4. **Fix double-proxy in `pixiv-engine.js` + collapse Android FANBOX to 1 call.**

---

## 2. Deep-Dive: Why Sections Take 6+ Seconds & Why `R34Video` Fails Into "Retry"

### Exact Wall-Clock Bottlenecks Found
1. **Synchronous `VPSVisualAI.filterAndScore()` Adds +3.2–3.5 Seconds to EVERY Feed Load:**
   - [FeedModel.swift](file:///c:/Users/Bella/Downloads/TinyTiny/FapFeed/FeedModel.swift#L773-L783) and [FeedModel.kt](file:///c:/Users/Bella/Downloads/TinyTiny/APK%20VERSION/app/src/main/java/com/bella/tinytiny/FeedModel.kt#L622-L634) **block** `loadMore()` waiting for `/v1/ai/rank` (3.2s iOS / 3.5s Android timeout) **before** displaying a single post.
   - When thumbnails aren't already cached in Redis, CLIP ViT-B/32 takes 2.5–3.5s → **every tab feels sluggish for 3.5+ extra seconds!**
2. **Rule34 Taking 6–11 Seconds:**
   - `Rule34 All` and `Rule34 Videos` synchronously `await` **both** `api.rule34.xxx` (~0.4s) AND `Rule34VideoAPI.fetchFeed()` (5s VPS timeout → 16s direct fallback) + `VPSVisualAI` (+3.5s) = **6–11 seconds!**
3. **`R34Video` Failing Into "Retry" (Verified Live: HTTP 502!):**
   - Live test of `/v1/scrape/rule34video/resolve` returned **HTTP `502 Bad Gateway` in 2.13s**.
   - **Why:** `rule34video.com` returns **HTTP 403** to our raw GCP datacenter IP on video pages, AND `server.js:1018` shells out to slow `yt-dlp` on every single video instead of fast HTML/KVS extraction over our Cloudflare WARP SOCKS5 proxy!
4. **`For You` Waiting on the Slowest Source:**
   - `fetchBalancedForYou` awaits 8–10 sources with **no per-source timeout**, so one slow source stalls the entire `For You` load.
5. **iOS `Following` Fetching Sequentially:**
   - [FeedModel.swift](file:///c:/Users/Bella/Downloads/TinyTiny/FapFeed/FeedModel.swift#L962-L988) fetches selected Following pools in a sequential `for` loop instead of parallel `withTaskGroup`.

### Exact Speed & `R34Video` Fixes (Target: `< 0.8s` Feed Loads)
1. **Make `VPSVisualAI` Non-Blocking (Instant `-3.5s` on Every Channel!):**
   - Append freshly fetched posts to `items` **immediately** (~0.4–0.8s), then run `VPSVisualAI.filterAndScore()` **asynchronously in the background** — pruning visual duplicates / CLIP-flagged solo-male clips and re-ranking the unviewed tail (`index > currentIndex + 1`) seamlessly without interrupting the video you're watching!
2. **Fix `/vps/scrape/rule34video/resolve` (Zero 502s, ~300ms instead of 5s+):**
   - Route `rule34video.com` video page fetches through our **Cloudflare WARP proxy (`warpFetch`)** and extract `video_url` / `video_alt_url` / `get_file/...mp4` directly in pure Node.js (~250ms, cached 15 min in Redis!), falling back to `yt-dlp --proxy socks5://127.0.0.1:40000` only if needed!
   - Pre-resolve the first 3 videos right inside `/vps/scrape/rule34video` so `R34Video` starts playing **instantly** on tap!
3. **Cap `Rule34Video` Timeout Inside `Rule34 All` / `Videos` to `2.0s`:**
   - Never let `Rule34Video` delay `Rule34.xxx` when browsing `Rule34 All`!
4. **Add `2.8s` Per-Source Timeout in `For You` (`fetchBalancedForYou`):**
   - Every source gets a clean 2.8s budget; fast sources render immediately instead of waiting on a slow upstream.
5. **Parallelize iOS `fetchMultiFollowing` (`withTaskGroup`):**
   - Cuts `Following` load time in half on iOS.

---

## 3. Rule34 Artist / Profile UI Cleanup (Remove `"Save Tag"` & `"R34 "` Prefix)

### What's Changing (Exact Locations)
1. **Remove `"R34 "` / `"R34: "` Prefix from Usernames & Titles:**
   - **iOS ([FeedModel.swift](file:///c:/Users/Bella/Downloads/TinyTiny/FapFeed/FeedModel.swift#L120-L133)) & Android ([FeedModel.kt](file:///c:/Users/Bella/Downloads/TinyTiny/APK%20VERSION/app/src/main/java/com/bella/tinytiny/FeedModel.kt#L187-L202)):**
     - Change `"R34 @\(artist)"` → **`"@\(artist)"`** (clean username, no `"R34 "` prefix!).
     - Change `"R34: \(trimmed)"` → **`"\(trimmed)"`** (clean tag/artist name!).
2. **Replace `"Save Tag"` With Real `Follow` / `Following` Button:**
   - **iOS ([Screens.swift](file:///c:/Users/Bella/Downloads/TinyTiny/FapFeed/Screens.swift#L3924-L4007)) & Android ([Screens.kt](file:///c:/Users/Bella/Downloads/TinyTiny/APK%20VERSION/app/src/main/java/com/bella/tinytiny/Screens.kt#L1645-L1710)):**
     - Remove `"Save Tag"` / `"★ Saved"` / bookmark icon on Rule34 artist/tag profiles.
     - Show the exact same sleek **`Follow` / `Following`** pill button used on X, IG, OF, and Reddit creators!
     - Back it with `followedRule34Tags` (reusing existing `savedRule34Tags` storage so all existing saved artists automatically migrate to Followed Rule34 artists!) and include them directly inside the **Following** channel!

---

## 4. Following Section Upgrade — Dynamic Platform Filter Bar (UI Design & Architecture)

### UX & Visual Design (Apple-Grade, Zero Clutter)
When the user selects **Following** in the top channel rail, a compact frosted pill bar appears directly beneath the top rail — showing **ONLY** the platforms where the user actually follows at least one creator (or has an active connected account with follows):

```text
[ 🔍 ]   Following   For You   𝕏   r/   34   P   IG   OF   [ ⚙️ ]
        ┌───────────────────────────────────────────────┐
        │  All  ·  [𝕏]  ·  [r/]  ·  [34]  ·  [OF]  ·  [P]  │
        └───────────────────────────────────────────────┘
```

- **Dynamic Visibility Rules (Zero Dead Icons):**
  - **`All`** — Always first (blended multi-platform Following feed across everything you follow).
  - **`𝕏` icon** — Shown only if `followedXUsers` is non-empty OR `xSession.isConnected`. Tapping loads **only** X accounts you follow (`X Following` + `followedXUsers`).
  - **`r/` icon** — Shown only if `followedUsers` / `followedSubreddits` is non-empty OR `redditSession.isConnected`. Tapping loads **only** Reddit creators & subreddits you follow.
  - **`34` icon** — Shown only if `savedRule34Tags` (Followed Rule34 artists) is non-empty. Tapping loads **only** Rule34 artists you follow.
  - **`IG` icon** — Shown only if `followedIGUsers` is non-empty OR `igSession.isConnected`. Tapping loads **only** Instagram creators you follow.
  - **`OF` icon** — Shown only if `followedOFCreators` is non-empty. Tapping loads **only** OnlyFans creators you follow.
  - **`P` icon** — Shown only if `pixivSession.isConnected` (or followed Pixiv artists). Tapping loads **only** Pixiv artists & FANBOX creators you follow.
- **Visual Polish:**
  - Frosted `liquidGlassCapsule` container centered below the main channel rail.
  - Active platform pill highlights with a subtle crisp white ring + soft glow (`BrandLogo*` at 22×22pt + subtle count dot or active capsule fill).
  - Switching between `All`, `𝕏`, `r/`, `34`, `OF`, `IG`, `P` is instant (`followingFilter: FollowingPlatformFilter` passed into `FeedSource.followingFiltered(filter)` or `followingModel.switchSource(...)`!).
  - If the user has 0 follows across all platforms, the sub-bar stays hidden cleanly.

---

## 5. Execution Checklist (Once You Give the Greenlight)

1. **VPS Backend (`backend/vps/`):**
   - Fix `pixiv-engine.js` double-proxy + Ugoira fallback.
   - Rewrite `/vps/scrape/rule34video/resolve` to use WARP + fast pure-Node HTML/KVS extraction + 15-min Redis cache + pre-resolve top 3 in `/vps/scrape/rule34video`.
   - Deploy & live-test `/v1/scrape/rule34video/resolve`, `/v1/feed/pixiv`, and `/v1/feed/fanbox` until 100% `200 OK` and `< 0.8s`.
2. **iOS (`FapFeed/`) & Android (`APK VERSION/`) in Parallel (`v2.3.0`):**
   - Fix `canonicalDedupeKey` proxy-URL unwrapping + auto-purge poisoned proxy keys from `seenSet` (fixes Pixiv & FANBOX completely!).
   - Add `/v1/pixiv/ugoira` to Android `isPlayableVideoURLString` + fix iOS `FeedStateView` loading order.
   - Move `VPSVisualAI` to non-blocking background tail-filtering (instant `-3.5s` speedup everywhere!).
   - Cap `Rule34Video` blend timeout to `2.0s`, add `2.8s` per-source timeout to `For You`, parallelize iOS `fetchMultiFollowing`.
   - Remove `"R34 "` prefix on artist profiles & replace `"Save Tag"` with real `Follow` / `Following` button.
   - Build the dynamic **Following Platform Filter Bar** (`All` + only platforms you follow on) on both iOS & Android.
3. **Verify, Build & Deliver (`v2.3.0`):**
   - Compile Android locally with Gradle 8.9, verify Swift syntax/types, commit & push `v2.3.0`, verify both `Build FapFeed APK` and `Build IPA` succeed, and deliver both actual binary files straight to Telegram.
