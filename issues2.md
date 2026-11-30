# TinyTiny — Deep-Dive Audit & Upgrade Roadmap (`issues2.md`)

**Date:** 2026-11-30  
**Scope:** Three major focus areas across **Android (`APK VERSION/`)**, **iOS (`TinyTiny/`)**, and **Backend (`backend/license-worker.js`)**:
1. **License Key Login & Auth Reliability (L1–L6)**
2. **Recommendation Algorithm Deep-Dive, Engine Overhaul & UI/UX (A1–A6, U1–U5)**
3. **Rule34 Complete Redo — Bug Fixes, Loading, AI Filter, `rule34video.com`, & UI/UX (R1–R10)**

---

## Part 1: License Key Login & Auth Reliability (`L1–L6`)

Audited `APK VERSION/.../LicenseManager.kt`, `MainActivity.kt`, `Screens.kt`, `Security.kt`, `TinyTiny/LicenseManager.swift`, `TinyTinyApp.swift`, and `backend/license-worker.js`.

### Root Causes & Planned Fixes

- [x] **L1. Smart Copy-Paste & Canonical Key Parser (Android, iOS, Backend)**
  - **Root Cause:**
    - Telegram single-key messages render `<b>TT-...</b>` (`license-worker.js:434`) instead of tap-to-copy `<code>TT-...</code>`.
    - Copy-pasting from Telegram/Discord/WhatsApp often includes invisible Unicode characters (`\u200B`, `\u00A0`, `\uFEFF`, `\u00AD`), Unicode dashes (`–`, `—`, `‑`, `−`), internal spaces, newlines, or extra lines (`"Key: TT-...\nRole: Standard"`).
    - `LicenseManager.kt:294` and `license-worker.js:108` only run `.trim().uppercase()`, failing exact lookup with `403 License key not found.`.
    - Android calls `.uppercase()` without `Locale.ROOT` (breaks on `tr_TR`/`az_AZ` locales).
  - **Fix:**
    - Add a shared canonicalizer on Android, iOS, and Backend: strip invisible/control chars, normalize all Unicode dashes to `-`, uppercase with `Locale.ROOT`, auto-extract `TT-[A-Z0-9]{4}-[A-Z0-9]{4}-[A-Z0-9]{4}` from any pasted blob, or reformat raw `TTXXXXXXXXXXXX` with dashes.
    - Change Telegram `formatKeyDetails()` (`license-worker.js:434`) from `<b>${rec.key}</b>` to `<code>${rec.key}</code>` for 1-tap copy.
    - Return canonical `key: rec.key` from `/v1/activate` and persist it on the client.

- [x] **L2. Fix `onStart()` `verifySilently()` Race Clobbering Freshly Activated Keys (Android & iOS)**
  - **Root Cause:**
    - When a user with an expired key switches to Telegram to copy a new key and returns to TinyTiny, `MainActivity.onStart()` (`MainActivity.kt:100-112`) launches `verifySilently()` on the **old** key.
    - `verifySilently()` captures `val s = status.value` *before* the HTTP request (`LicenseManager.kt:348`). If the user activates the new key while `verifySilently()` is in flight, the stale response overwrites the new key with `isExpiredOrRevoked = true` and kicks the user back to `LicenseGateView`.
    - iOS (`TinyTinyApp.swift:153-162`, `LicenseManager.swift:354-390`) has the same race (marks the newly activated key as expired/revoked).
  - **Fix:**
    - Cancel any in-flight `verifySilently()` job/task at the start of `activate()`.
    - Before writing `next` in `verifySilently()`, verify `status.value.licenseKey == s.licenseKey` and `!isChecking`.
    - Skip `verifySilently()` in `onStart()` when `isExpiredOrRevoked` is already `true`.

- [x] **L3. Fix Android Keyboard / IME Corruption & Login Screen UX**
  - **Root Cause:**
    - `OutlinedTextField` (`LicenseManager.kt:825-837`) leaves `autoCorrectEnabled = true` while mutating `keyInput = it.uppercase()` on every keystroke — Gboard/Samsung Keyboard corrupts 4-char blocks or inserts spaces after `-`.
    - Missing `imeAction = ImeAction.Done`, missing `.imePadding().verticalScroll(...)` (keyboard hides error message & Activate button on smaller screens), `errMsg` not cleared on edit, and `keyInput` pre-fills with the old expired key with no Clear/Paste button.
  - **Fix:**
    - Set `KeyboardOptions(capitalization = KeyboardCapitalization.Characters, autoCorrectEnabled = false, keyboardType = KeyboardType.Ascii, imeAction = ImeAction.Done)` + `KeyboardActions(onDone = { triggerActivate() })`.
    - Wrap `LicenseGateView` in `.imePadding().verticalScroll(rememberScrollState())`.
    - Clear `errorMessage` on edit and add 1-tap **Paste** and **Clear (`X`)** buttons on the field.

- [x] **L4. Fix `deviceId` Instability & Reinstall `1/1 device(s)` Lockouts (Android)**
  - **Root Cause:**
    - `LicenseManager.prefs` (`LicenseManager.kt:172-198`) silently falls back to `tinytiny_license_secure_v1_fb` on transient Android 12–15 Keystore glitches, losing `DEVICE_ID_KEY` and generating a brand-new `UUID`. Re-entering a 1-device key fails with `403 Key already active on 1/1 device(s). Ask admin for /unbind.`.
    - Uninstalling/reinstalling the APK also wipes `SharedPreferences` and burns a device slot (unlike iOS Keychain).
  - **Fix:**
    - Store `deviceId` consistently across prefs and use a hashed app-scoped `Settings.Secure.ANDROID_ID` fallback when `DEVICE_ID_KEY` is missing so Keystore blips and APK reinstalls keep the same `deviceId`.

- [x] **L5. Clock Skew Tolerance, Non-Blocking Login, Retry & Safe Backend Errors**
  - **Root Cause:**
    - Local clock ahead of UTC makes `isValidAccess` reject valid short-duration keys (`LicenseManager.kt:207-217`).
    - `activate()` blocks the login UI waiting on `restoreEncryptedBackupIfPresent()` (up to 43s timeout) and doesn't call `startLiveAutoSync()` afterward.
    - No transient retry on network timeout during `/v1/activate`.
    - `"Check Status"` (`LicenseManager.kt:883-896`) shows no loading indicator and silently discards `/v1/verify` error messages (e.g., `"Device is not activated on this license key."` after `/unbind`).
    - Backend `fetch()` (`license-worker.js:2564`) has no top-level `try/catch` and `createHybridStore.getWithMetadata` doesn't guard `kv.getWithMetadata` / `JSON.parse(row.metadata)`.
  - **Fix:**
    - Return `serverTime` in `/v1/activate` & `/v1/verify` and apply clock-offset correction client-side.
    - Unlock UI immediately after `/v1/activate` succeeds; run backup restore + `startLiveAutoSync()` asynchronously.
    - Add 1 automatic retry (600ms backoff) for `IOException` on `/v1/activate`.
    - Surface errors on `"Check Status"` (and auto-re-activate if server reports device unbound).
    - Wrap Worker `fetch()` and `createHybridStore` KV fallback in safe JSON error handlers (`503`).

- [x] **L6. Add "Switch License Key" Button in Android Settings**
  - **Root Cause:** `LicenseManager.clearLicense()` (`LicenseManager.kt:242-247`) is never wired to any UI on Android.
  - **Fix:** Add a **"Switch License Key"** button in `Screens.kt` Settings under `"Vault, License & Security"` (preserving local likes/follows).

---

## Part 2: Recommendation Algorithm Deep-Dive & Overhaul (`A1–A6`, `U1–U5`)

Audited `SmartTasteEngine.swift`, `SmartTasteEngine.kt`, `UserStore.swift`, `UserStore.kt`, `FeedModel.swift`, `FeedModel.kt`, `FeedView.swift`, `FeedView.kt`, `OnlyFansService.*`, `XService.*`, `LongVideoService.*`, and `Screens.*`.

### Why the Current Algorithm Feels Bad (6 Structural Flaws)
1. **Zero Diversity / Anti-Repetition:** `rankWithAlgorithm()` and `fetchBalancedForYou()` sort purely by raw score — no creator cap, no subreddit cap, no consecutive-tag penalty. One high-weight creator or boosted tag dumps 5–10 consecutive clips from the same creator/niche.
2. **Broken Dwell / Completion / Loop Accounting:**
   - Raw wall-clock seconds with zero duration normalization: a 3s GIF watched 100% gets penalized as a fast skip (`< 1.6s`) or neutral, while a 25-minute Long Video closed after 9.1s (0.6% completion) gets `+3.2` positive signal.
   - Pausing, backgrounding, or opening a sheet keeps the dwell timer running; Auto-Scroll (`6s`) gives *every* post `+1.6` positive dwell passively.
   - Android fires `recordLoopSignal(+3.8)` **twice per loop** (`STATE_ENDED` + `AUTO_TRANSITION`, `FeedView.kt:503-515`) with no cap — leaving a 4s GIF looping for 1 minute fires `+57.0` and hijacks the taste profile.
3. **Unbalanced Scoring Math & Backwards Exploration:**
   - Unbounded tag summation (`SUM(tagWeight * 1.9)`) lets 8-tag spam score `+200` and crush 1-tag niche posts.
   - Liked creators are **triple-counted** (`creatorWeights * 1.6` + `creatorWatchStats * 1.35` + `creatorLatentClusters` up to `+24`).
   - Pinned tags add `+48.0` **per tag** and completely starve all learned tags during candidate fetching (`!pinned.isEmpty ? pinned : activeTaste`).
   - The 75/25 "explore" split (`UserStore.swift:1027-1046`, `UserStore.kt:840-853`) pulls from the **bottom 25%** of the scored batch — literally injecting the *worst* / mildly penalized posts every 4th swipe.
4. **Visual Similarity Async Race:** `precomputeVisualSimilarity()` starts downloading thumbnails *right before* `scorePost()` runs, so `visualScoreMirror` is still `0.0` during ranking. On Android, the 16×16 HSV histogram's `-42.0` hard-drop at `>= 0.93` cosine similarity false-positives on normal skin tones.
5. **Stale Pagination, Zero Time-Decay, & Broken Dislike Immunity:**
   - `redditTasteTask` and `fetchTailoredRedditHome` **always pass `after: nil`** (`FeedModel.swift:944-954, 1025-1036`, `FeedModel.kt:646-653, 792`), re-fetching Page 1 forever.
   - `SmartTasteEngine` weights (`creatorWatchStats`, `sourceWeights`, `creatorLatentClusters`, `tagPenalties`) **never decay**.
   - `isUserLikedOrPinnedTag` protects any tag with `weight >= 0.8` — so a single accidental 4s dwell (`+1.36`) permanently immunizes that tag against Dislike penalties!
   - Following a creator/sub, sharing, unmuting, or opening a profile emit **zero** signals.
6. **iOS ↔ Android Parity Gaps:**
   - iOS `topOnlyFansSeedHandles` leaks `creator:`/`sub:` Reddit keys into OnlyFans `/similar` API calls (404s) and omits `isFollowingOFCreator` in scoring; `NLEmbedding` is dead code.
   - Android skips `extractExtendedTags` and `sessionContextTags` in scoring, only blends X taste on page 1 (`after == null`), only handles `man` for OF gender dislike, doesn't fetch fresh candidates on tag edits, has dead `includeLongVideos`, and uses a different `PornTagCatalog` alias map (causing Cloud Sync taste drift).

### Core Engine Upgrades (`A1–A6`)

- [x] **A1. Completion-Aware Engagement & Full Signal Wiring**
  - Normalize watch time by duration (`watchSec / max(duration, 4.0)`): short loops watched to completion count positive (never fast-skip); long videos require `>= 15s` or `>= 15%` before positive credit.
  - Pause dwell timer on background, pause, or open sheets; suppress passive dwell during Auto-Scroll; cap loop credit at 2 loops/post; fix Android double-loop fire.
  - Wire **Follow (`+6.0`)**, **Unfollow (`-4.0`)**, **Share (`+5.5`)**, **Profile Visit (`+2.5`)**, and **Unmute (`+1.5`)** into the algorithm.

- [x] **A2. Rebuilt Scoring Formula + Diversity Re-Ranker (MMR / Sliding Window)**
  - Dampen multi-tag sums (`sum / sqrt(max(1, tagCount))`); eliminate creator triple-counting; reduce pinned-tag spike from `+48` to `+18` and blend pinned (60%) + learned (40%) tags instead of starving learned tags.
  - Add a **post-ranking diversity pass**: max 1 post per creator in any 6-post window, max 2 per subreddit/niche in any 5-post window, and no back-to-back identical primary tags.
  - **Fix Exploration:** Replace bottom-25% reject injection with 15–20% **high-quality, novel-tag, non-penalized (`score >= 0`)** exploration slots.
  - Fix format/duration preference so image preference actually boosts images (not just penalizing videos) and tracks short vs long clip preference.

- [x] **A3. Real Exponential Time-Decay & Fixed Dislike / Blocking**
  - Add wall-clock half-life decay across both `UserStore` and `SmartTasteEngine` (14-day half-life for long-term weights/sources/creators, 2-hour half-life for `sessionContextTags`).
  - Raise `isUserLikedOrPinnedTag` immunity threshold from `0.8` to `>= 6.0` (or explicit like/pin only) so accidental dwells can still be disliked/suppressed.
  - Switch blocked-tag and niche rules from raw `contains()` to **word-boundary matching** (fixes `"anal"` blocking `"canal"`).

- [x] **A4. Smarter Candidate Generation & Per-Tag Pagination Cursors**
  - Track per-tag / per-subreddit cursors (`tasteCursors[tag]`) so Reddit Taste, Reddit Home, and X For You paginate into fresh pages instead of repeating Page 1.
  - Fix iOS `topOnlyFansSeedHandles` (strictly `of:` IDs / followed OF creators only), enable Android X taste blending on page 2+, and wire Rule34 & Long Videos cleanly into For You on both platforms.

- [x] **A5. Fix Visual Similarity Pipeline**
  - Re-rank the unviewed queue tail (`index > currentIndex + 1`) asynchronously as visual scores arrive instead of scoring before downloads finish.
  - Remove/tighten Android's `-42.0` hard-drop on 16×16 HSV cosine `>= 0.93` to stop false-positive skin-tone drops.

- [x] **A6. Full iOS ↔ Android Algorithm Parity**
  - Unify `PornTagCatalog` canonical tags & aliases across iOS and Android so Cloud Sync profiles match 1:1.
  - Bring Android to parity on `extractExtendedTags`, `sessionContextTags` scoring, full OF gender dislike resolution, and live tail re-fetching on tag edits; fix iOS `isFollowingOFCreator` bonus and remove dead `NLEmbedding`.

### Algorithm UI / UX Upgrades (`U1–U5`)

- [x] **U1. Quick "More Like This" & Granular "Not Interested" Sheet**
  - In-feed action menu / thumbs-down sheet with: **"More like this"** (boosts tags/creator/vibe & refreshes upcoming tail), **"Less #tag"**, **"Hide this creator"**, or **"Just skip this clip"**.
- [x] **U2. "Why Am I Seeing This?" Taste Inspector**
  - Compact sheet on any post showing matched `#tags`, creator affinity, source weight, and 1-tap **Boost / Mute / Block** chips.
- [x] **U3. Session Mode / Vibe Switcher Pill**
  - Quick pill in the For You header: **Balanced** · **Strict Taste (Deep Dive)** · **Explore New** · **Incognito (Pause Learning)**.
- [x] **U4. Upgraded Algorithm Studio (Settings)**
  - Add **Exploration slider** (*Familiar ↔ Adventurous*), **Source Mix sliders** (% mix for Reddit / OF / X / IG / Rule34 / Long Videos), **Muted Creators manager** (unmute accidental dislikes), and **Visual Taste status/reset**.
- [x] **U5. 10-Second Cold-Start Taste Picker**
  - Optional quick chip picker on first launch (or after Reset Taste) to pick 3–5 favorite niches + hide unwanted orientations immediately.

---

## Part 3: Rule34 Complete Redo — Bugs, Loading, AI Filter, `rule34video.com`, & UI/UX (`R1–R10`)

Audited `TinyTiny/Rule34Service.swift` (718 lines), `APK VERSION/.../Rule34Service.kt` (556 lines), `Screens.swift`, `Screens.kt`, `FeedView.swift`, `FeedView.kt`, `FeedModel.swift`, `FeedModel.kt`, `Models.swift`, and `Models.kt`.

### Current Bugs & Loading Problems Found
1. **iOS Loads Multi-MB Original `fileUrl` as Grid Thumbnails (`Rule34Service.swift:482`, `Models.swift:303-310`):** Sets `posterUrl: sampleIsFastImg ? fileUrl : previewUrl` and `thumbURL` picks `posterUrl` first — downloading 5–20 MB PNGs for every grid tile instead of 20 KB `previewUrl`s!
2. **iOS Animated GIFs & WebPs Are Frozen on Frame 0 (`Rule34Service.swift:460-465`, `FeedView.swift:138-152`):** Decodes all images via single-frame `CGImageSourceCreateThumbnailAtIndex(..., 0)` / `UIImage(data:)`, so animated GIFs/WebPs never animate on iOS.
3. **iOS Turns `.webm` Videos Into Broken Static Images (`Rule34Service.swift:422-432`):** Because `sample_url` for `.webm` is a `.jpg`, `sampleLower.hasSuffix(".jpg")` sets `isImage = true`, silently displaying `.webm` videos as low-res static JPGs with no playback or badge.
4. **Empty Tag Searches Spin Through Empty Pages (`Rule34Service.kt:183`, `FeedModel.swift:585-587`, `FeedModel.kt:69`):** Android always returns `after = "${page + 1}"` even when `combined.isEmpty()`, and both platforms mark specific tag searches as `isInfiniteSource`, looping empty pages (`pid=0..4`) on typos or exhausted tags.
5. **Empty String `sample_url` & Unescaped `yande.re` URLs (`Rule34Service.swift:417, 562-564`):** Empty `""` `sample_url` isn't treated as missing on iOS; raw spaces/Unicode in `yande.re` URLs make `URL(string:)` return `nil` and silently drop posts.
6. **HTML Entities & URL-Encoding Break Tags & Autocomplete (`Rule34Service.swift:196, 202, 447`, `Rule34Service.kt:124, 321`):** Neither platform decodes `&amp;` / `&#039;` / `&quot;` in autocomplete or post tags (`assassin&#039;s_creed` fails when tapped); iOS `.urlQueryAllowed` doesn't encode `&`, `+`, `=`, `#`.
7. **Broken Multi-Tag & Grid Search (`FeedModel.swift:1153`, `Screens.swift:3539, 3636`, `Screens.kt:1537-1614`):**
   - MultiSearch turns `"overwatch mercy"` into `"overwatch_mercy"` (0 results).
   - iOS grid placeholder says `"e.g. solo, animated"` but sends literal commas `solo,` to the API (0 results).
   - Android grid filter bar **only filters locally loaded items** and has no remote search submit at all!
8. **Broken Sort, Taste Pagination & Uploader vs Artist Confusion:**
   - `Hot` and `Top` are literally identical (`sort:score:desc`) on Rule34.
   - Taste interleaving reuses `mainFetch`'s `page` index (`tasteTags[page % count]`), skipping pages of each taste tag.
   - `owner` is the **uploader account** (often bots/`anonymous`), not the artist — iOS `PostMoreSheet:2714` displays `u/owner` (Reddit prefix!) and Android `FeedView.kt:1704` follows the uploader as a **Reddit user**!
9. **Missing iOS WebView Key Auto-Extract & Keychain-on-Render Overhead (`Rule34Service.swift:110-133, 701-717`):** Android auto-extracts `user_id`/`api_key` on login; iOS declares unused bindings and reads Keychain synchronously on every SwiftUI `body` render.
10. **Bare-Bones Rule34 UI:** Single undifferentiated stream with **no sub-tabs**, **no AI filter**, **no media-type filter**, **no grid view on main feed**, **no tag bookmarking/following**, **no full tag list** (only first 8 tags shown), and dead `r34Chip` code.

### Rule34 Redo Plan (`R1–R10`)

- [x] **R1. AI Content Filter (`Exclude AI` Toggle — Default ON, API + Client-Side)**
  - Add a persistent `r34ExcludeAI: Bool` (default `true`) toggle right in the Rule34 header bar + Settings + Cloud Sync.
  - **API-level:** Append `-ai_generated -ai_assisted` to DAPI queries when enabled.
  - **Client-side safety net:** Filter out ~20 known AI tags (`ai_generated`, `ai-generated`, `ai_assisted`, `stable_diffusion`, `novelai`, `nai`, `midjourney`, `dalle`, `dall-e`, `pony_diffusion`, `flux`, `comfyui`, `civitai`, `niji_journey`, `waifu_diffusion`, `anything_v3/4/5`, `ai_art`, `img2img`, `txt2img`) so untagged/fallback-booru AI posts are also cleanly excluded.
  - Optional 3-state mode: **Hide AI** · **Show All** · **AI Only**.

- [x] **R2. Add `rule34video.com` Inside the Rule34 Section (iOS & Android)**
  - Build `Rule34VideoAPI` (paralleling `LongVideoService`) supporting:
    - Feeds: **Latest**, **Top Rated**, **Most Popular**, **Search** (auto-converting `overwatch_mercy` underscores to spaces), **Tags**, and **Categories**.
    - Lazy MP4 resolution on playback (extracting `flashvars` `video_url` / `video_alt_url` 720p/1080p/2160p + KVS `function/0/` de-obfuscation or direct download links), with `Referer: https://rule34video.com/` in `MediaHeaders`.
    - Full metadata: duration badge, HD/4K badge, views, rating, tags, and poster thumbnail.
    - Works seamlessly with Watchit (for Admin), Vault Downloads, Likes, and Algorithm signals!

- [x] **R3. Rule34 Sub-Channel Switcher (Matching X / Reddit / OF / Long Videos)**
  - Replace the single undifferentiated Rule34 stream with clean sub-tabs under the Rule34 channel:
    - **All** (curated mix of Rule34.xxx + Rule34Video)
    - **Videos** (**`rule34video.com`** HD MP4s with audio + `rule34.xxx` `.mp4` videos)
    - **Animated** (`rule34.xxx` `animated` / `gif` / `video` / `sound`)
    - **Images** (`rule34.xxx` `-animated -video` high-res art)
    - **Saved Tags** (personalized feed built from your followed/bookmarked R34 tags & artists)

- [x] **R4. Fix Loading Speed, Thumbnails, Animated GIFs & `.webm` Handling**
  - **Fast Thumbnails:** Always use `previewUrl` for grid tiles, `sampleUrl` (falling back to `fileUrl` only when empty) for feed display, and optional **"Load Original HD"** toggle/button for full uncompressed PNGs.
  - **Real Animated GIF/WebP Playback on iOS:** Decode multi-frame animated GIFs/WebPs properly (`CGImageSource` frame loop / `FLAnimatedImage`-style lightweight `UIImageView` animation) instead of freezing on frame 0.
  - **Fix `.webm` on iOS:** Stop misclassifying `.webm` posts as static JPG images; filter unplayable `.webm`-only posts out on iOS (while showing `.mp4` + `rule34video.com` videos) instead of showing broken static thumbnails; keep native VP8/VP9 `.webm` support on Android with clean fallback.
  - **Smart Prefetching & Image Cache:** Prefetch next 3–5 Rule34 images/thumbnails ahead of scroll and enable Coil disk cache on Android (`TinyTinyApplication.kt`).

- [x] **R5. Fix Pagination, Empty-Search Loops, HTML Entities & URL Encoding**
  - Return `after = nil` immediately when a specific tag search returns 0 posts (stop `isInfiniteSource` from looping empty pages `pid=0..4`).
  - Decode HTML entities (`&amp;`, `&#039;`, `&quot;`, `&lt;`, `&gt;`) on all autocomplete results and post tags.
  - Properly percent-encode `+`, `&`, `=`, `#` in autocomplete/DAPI queries, and percent-encode raw spaces/Unicode in `yande.re` URLs.
  - Track separate per-taste-tag page cursors instead of skipping pages with `tasteTags[page % count]`.
  - Fix empty `""` `sample_url` / `preview_url` handling on iOS and fix `subreddit` attribution (`hypnohub.net` / `realbooru.com` / `yande.re`).

- [x] **R6. Upgraded Rule34 Search, Multi-Tag Chip Builder & Filter Bar**
  - Live autocomplete tag bar right inside the Rule34 section (not hidden in Browse) with **visual removable tag chips** (green `+tag` include chips, red `-tag` exclude chips — tap a chip to toggle include/exclude or remove!).
  - Fix comma-separated input (`solo, animated` → `solo animated`) and fix MultiSearch `"overwatch mercy"` splitting.
  - Wire remote tag search into Android's Rule34 grid bar (matching iOS).
  - Add quick filter pills right in the bar: **No AI**, **Sound** (`sound`), **Score 50+ / 100+** (`score:>50`), **Sort** (**Top** `sort:score:desc` · **New** · **Trending/Recent Top** · **Random**).

- [x] **R7. Complete Rule34 Grid & Masonry Gallery View**
  - Add a **Feed ↔ Grid toggle button** right on the main Rule34 screen (not only after searching a tag!).
  - Switch from cramped cropped 3-column portrait boxes to a clean **2-column or 3-column adaptive masonry / aspect-aware grid** with crisp badges (`MP4`, `GIF`, `🔊`, `4K`, duration, score `★ 420`).
  - Keep scroll position intact when tapping into a post and pressing Back (fixes the "rebuilds from page 1 on Back" bug).

- [x] **R8. Rich Post Inspector & Full Clickable Tag Drawer**
  - Store & display **all tags** (not just the first 8 truncated into `title`), grouped cleanly (e.g., **Quick Include `+`** / **Exclude `-`** / **Search** on tap).
  - Show real post metadata: resolution (`1920×1080`), file type (`MP4` / `GIF` / `PNG`), score, source domain (`rule34.xxx` / `rule34video.com` / `yande.re`), and clickable original source link (Pixiv/Twitter/Patreon if present).
  - Fix the uploader/artist bug: stop labeling uploaders as `u/owner` (iOS) or following them as Reddit users (Android); distinguish **Uploader** vs **Tag/Artist**.

- [x] **R9. Follow / Bookmark Rule34 Tags & Curated Discovery Chips**
  - Allow **following/bookmarking any Rule34 tag or multi-tag combo** (e.g., `overwatch + sound`, favorite artists/characters) stored in `UserStore` & synced via Cloud Backup, powering the **Saved Tags** sub-tab.
  - Replace dead `r34Chip` code with a clean **Trending / Quick Tags** horizontal strip (e.g., `animated`, `sound`, `3d`, `blender`, `overwatch`, `genshin_impact`, `pokemon`, `futanari`, etc. — dynamically respecting user's blocked/AI filters).

- [x] **R10. iOS Rule34 Account Auto-Extract & Credential Caching**
  - Cache `Rule34Credentials` Keychain reads in memory on iOS (eliminating synchronous Keychain IPC on every SwiftUI render).
  - Wire `WKNavigationDelegate` + JS extraction in iOS `Rule34AccountWebView` (matching Android) so logging into `rule34.xxx` auto-fills `user_id` and `api_key`.
