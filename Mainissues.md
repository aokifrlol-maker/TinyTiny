# FapFeed / TinyTiny — Full Forensic Issue Audit & VPS Supercharge Plan

> **Generated from 6 parallel deep audits** across Android (`APK VERSION/`), iOS (`FapFeed/`), Cloudflare Worker (`backend/license-worker.js`), and the new Ubuntu 24.04 VPS (`34.59.155.156` — **4 vCPU · 15 GB RAM · 4 GB `/mnt/tt-ram` RAM disk · 75 GB NVMe · Redis · ffmpeg · yt-dlp + curl_cffi · Cloudflare WARP**).
>
> **Focus 1:** Every concrete bug, playback failure ("Tap to Retry"), scroll/pagination stall, lag source, auth/cookie bug, OOM crash risk, and UI/parity gap.
> **Focus 2:** How to exploit the new VPS to make loading, playback, transcoding, search, and feeds **dramatically faster and near zero-fail**.

---

## Executive Summary — Top 10 Root Causes Breaking the App Right Now

1. **`vpsFetch()` hard 6-second timeout kills streaming, uploads, and every ffmpeg/yt-dlp route** (`backend/license-worker.js:5598-5618`) — also aborts live streaming response bodies after 6s.
2. **Worker routes still disabled/bypassing the new VPS** — `/v1/media/webm2mp4` returns hardcoded `501`, while `/v1/media/proxy`, `/v1/media/faststart`, `/v1/media/thumb`, `/v1/feed/pixiv`, `/v1/pixiv/ugoira`, and `/v1/feed/fanbox` bypass the VPS completely.
3. **Android "Tap to Retry" never re-resolves expired signed URLs** (`FeedView.kt:466-485, 888-892`) — tapping retry leaves `resolvedUrls` populated, retrying the exact same dead CDN token forever.
4. **Android `SharedExoClients` uses `.addInterceptor` instead of `.addNetworkInterceptor`** (`FeedView.kt:1615-1632`) — breaks cross-host 302 redirect headers (Rule34Video `boomio-cdn`, Eporner, RedGIFs, Fanbox) and `CookieManager` clobbers `FANBOXSESSID`.
5. **4.8s stall watchdog + zero real video preloading** (`FeedView.kt:638-645`, `FeedView.swift:417-481, 656-664`) — non-faststart MP4s (moov atom at EOF on Rule34/R34Video/Eporner) get killed mid-buffer; iOS `VideoPreloader.preloadedItems` is dead code + `.opacity(0)` ready-state deadlock + stale KVO `.failed` callback race.
6. **VPS `pruneRamCache()` leaks 6 of 8 file prefixes** (`backend/vps/server.js:294-316`) + **6 endpoints have concurrent cache-write races** (no in-flight lock or atomic rename) → serves half-written/corrupt MP4s and eventually hits `ENOSPC`.
7. **Rule34 / Rule34Video catalog & scroll bugs** — iOS `Rule34VideoAPI.resolvedCache` has **no TTL** (serves dead 403/410 tokens forever) and rejects relative `/video/` links; Android `SAVED` sub-tab never rotates tags; `tasteTagPages` skips page 0 for tags 1..5; `sort == "random"` breaks after page 0; iOS drops 30–40% of Rule34 videos (`.webm`).
8. **Pixiv / FANBOX / Reddit / X.com breakage** — Pixiv Ugoira is static still frames; Android `PixivLoginSheet` kicks user off login page on guest `PHPSESSID`; iOS `AVPlayer` strips `Cookie: FANBOXSESSID` on `downloads.fanbox.cc`; FANBOX `supporting` fallback loops page 1 forever; Reddit `CMAF_*.mp4` plays silent & RedGIFs plays as static images; X.com strips `x-client-transaction-id` on GraphQL replay.
9. **Main-thread scroll lag & OOM crashes** — iOS runs full ranking/regex compilation on `@MainActor`; Android `markSeen` triggers a 500ms full AES-GCM vault save on **every swipe** + O(N²) `removeAt(0)` shifts; iOS animated GIFs allocate ~560 MB RAM each bypassing `NSCache` cost limits; cold launch fires 5 channels at once on Android.
10. **Watchit & Telegram `/watchit` broken** — Telegram `/watchit` has a payload schema mismatch; mobile Watchit strips `.m3u8` and downloads unbounded >1 GB files before checking the 500 MB cap.

---

# PART 1 — ALL CONCRETE ISSUES (BY SUBSYSTEM & SEVERITY)

## 1. Video & Image Playback ("Tap to Retry", Black Screens, Stutter, OOM)

### CRITICAL
- **[Android] "Tap to Retry" never re-resolves expired signed URLs** (`APK VERSION/.../FeedView.kt:466-485, 888-892`): `LaunchedEffect(gif.id, retryToken)` only calls `LongVideoAPI.resolvePlayableURLs` / `Rule34VideoAPI.resolvePlayableURLs` when `resolvedUrls.isEmpty()`. Tapping retry increments `retryToken` without clearing `resolvedUrls` (or busting cache), retrying the exact same dead signed URL forever.
- **[Android] Zero video preloading + main-thread ExoPlayer cold construction on every swipe** (`FeedView.kt:534-582`, `FapFeedApplication.kt:50-56`): `exoPlayer` stays `null` until `isCurrentPage == true`; no `CacheWriter` range prefetcher warms `mediaSimpleCache`. Every swipe builds `ExoPlayer` + `MediaCodec` synchronously on Main (500–2000ms cold start).
- **[Android] 4.8s stall watchdog kills non-faststart MP4s & triggers destructive player rebuilds** (`FeedView.kt:522-534, 638-645`): Non-faststart MP4s (moov atom at EOF on Rule34, R34Video, Eporner, RedGIFs) need extra range-seek RTTs. Hitting 4.8s flips `useReferer = false` (a `remember` key on `exoPlayer`), tearing down the player and restarting from byte 0 before giving up with "Tap to Retry".
- **[Android] `SharedExoClients` uses Application Interceptor instead of Network Interceptor** (`FeedView.kt:1615-1632`, `Models.kt:648-678`): Redirected CDN hosts (Rule34Video `boomio-cdn`, Eporner, RedGIFs, Fanbox) never get their own per-host `MediaHeaders`. Also `FeedView.kt:1624-1627` unconditionally overwrites `Cookie` with `CookieManager`, clobbering `FANBOXSESSID`.
- **[Android] Multi-slide album video failure hangs permanently** (`FeedView.kt:511-534`): `rawActiveVideoUrl` uses `currentAlbumItem.url` ignoring `resolvedUrls[urlIndex]`, and `urlIndex` isn't an `exoPlayer` key, so `advanceOrFail()` never recreates the player.
- **[Android] Missing ExoPlayer DASH module + silent Reddit videos + static Ugoira** (`build.gradle.kts:74-78`, `Models.kt:238-262, 311-323`): No `media3-exoplayer-dash` dependency; fallback `DASH_720.mp4` plays silent; `isPlayableVideoURLString` omits `/v1/pixiv/ugoira`.
- **[iOS] Dead `VideoPreloader.preloadedItems` + 55ms forced delay + cold buffering** (`FapFeed/FeedView.swift:417-481, 687-695, 1994-2002`): `preloadedItems` / `popPreloadedItem` are never populated or consumed. `scheduleActivePrepare()` sleeps 55ms then buffers from scratch on every swipe (300–1200ms latency).
- **[iOS] `.opacity(0)` ready-state deadlock & KVO `.failed` race → false "Tap to Retry"** (`FeedView.swift:542-555, 605-619, 656-664, 713-741, 2673-2682`): Hiding `PlayerLayerView` at `.opacity(0)` until `isReadyForDisplay` can defer layer readiness until the 4.8s watchdog fires. Stale `statusObservation` `.failed` callbacks dispatch to `MainActor` without checking `teardownGeneration` or `currentURLIndex`, double-advancing to `allFailed = true`.
- **[iOS] `.webm` completely unplayable (30–40% of Rule34 videos dropped)** (`Models.swift:276`, `Rule34Service.swift:775-780`): `AVPlayer` has no WebM decoder; without VPS transcoding, `.webm` posts are discarded or fail.
- **[iOS] Silent native Reddit videos** (`Models.swift:315-327`): Unlike Android, iOS does not synthesize `v.redd.it/<id>/HLSPlaylist.m3u8` when `hlsUrl` is nil; `DASH_720.mp4` plays with no audio.
- **[iOS] `AVURLAsset` strips `Cookie` headers** (`FeedView.swift:69-115, 448, 478`): `AVFoundation` ignores `Cookie` inside `AVURLAssetHTTPHeaderFieldsKey` (requires `AVURLAssetHTTPCookiesKey` or VPS proxy), breaking `downloads.fanbox.cc` videos and cookie-gated CDNs.
- **[iOS] Multi-slide album video slides have no poster, no spinner, no retry UI, and sticky failure** (`FeedView.swift:2602-2634, 593`): Failed slides stay permanently black when swiping away and back.

### HIGH
- **[iOS] Animated GIFs allocate ~560 MB RAM each & bypass `NSCache` eviction (Jetsam OOM crashes)** (`FeedView.swift:150-213, 244-252`): Up to 120 frames decoded at 1080px RGBA; `image.cgImage == nil` makes `bitmapCost` fall back to compressed `data.count` (100× undercount). Full-screen Rule34/Pixiv images pass `maxPixelSize: nil` (full 4K–8K bitmaps in RAM), and in-flight downloads aren't cancelled on scroll-away.
- **[Android] `SimpleCache` thrashing & uncached HLS loops** (`FeedView.kt:548-555`, `FapFeedApplication.kt:50-56`): No custom `CacheKeyFactory` stripping rotating CDN query tokens; `.m3u8` streams bypass `SimpleCache` completely, stuttering on every loop.
- **[Android] Double disk image caching + no Referer fallback + tall-image OOM risk** (`FapFeedApplication.kt:27-35, 70-103`, `FeedView.kt:856-860, 1675-1746`): OkHttp 150 MB disk cache + Coil 180 MB disk cache write every image twice; `TallOrNormalImage` has no no-Referer retry and passes unbounded height to Coil on 4K–8K PNGs; video poster `AsyncImage` ignores `posterFallbackURLs`.
- **[Android] Scrub preview hammers CDNs with new HTTP `MediaMetadataRetriever` every 140ms** (`FeedView.kt:755-761, 2362-2381`): Triggers CDN 429s and thread contention.
- **[Android] `ExoTextureSurface` alpha=0 compositor stall & missed initial aspect ratio** (`FeedView.kt:1636-1673`) + **audio focus thrashing on every 2x hold gesture** (`FeedView.kt:654-666`).
- **[iOS] Idle `AVPlayer` allocated for every image cell + 150–400ms loop stutter** (`FeedView.swift:502, 698-711, 1553`): Image-only cells still construct `PlayerModel`/`AVPlayer`; `seek(to: .zero)` stutters vs `AVQueuePlayer` + `AVPlayerLooper`.
- **[iOS] Incomplete no-Referer fallback & `routeVideoURL` extension check** (`FeedView.swift:621-638`, `Models.swift:79`): Only retries no-Referer on `routedURLs.first`; `pathExtension == "mp4"` skips extensionless URLs (`rule34video.com/get_file/...`, Eporner).

### MEDIUM
- **[Both] Offline Vault download & cloud backup gaps** (`OfflineManager.kt:122-135, 211-214, 364`, `OfflineManager.swift:187-200, 260-268, 448-511`): Never resolves `Rule34VideoAPI`; skips `.m3u8` (failing HLS-only streams or saving silent Reddit DASH); iOS `backupVaultToCloud()` re-uploads every video on every run without checking `/v1/vault/list` and loads full files into RAM via `Data(contentsOf:)`.

---

## 2. Backend Worker ↔ VPS Mismatches & Stability Bugs

### CRITICAL
- **`vpsFetch()` hard 6s timeout kills slow VPS routes & cuts off streams** (`backend/license-worker.js:5598-5618`): Hardcodes `AbortSignal.timeout(6000)` for ALL VPS calls — aborts `/w/:id/video|download`, `/v1/vault/stream|upload`, `/v1/media/reddit-mux`, `/v1/media/remux-hls`, `/v1/media/resolve`, `/v1/media/sprite`, `/v1/media/cover`, `/v1/scrape/rule34video/resolve`, `/v1/hub/search`, and `/v1/admin/watchit`.
- **`/v1/media/webm2mp4` hardcoded to HTTP 501** (`license-worker.js:3901-3903`): Blocks iOS `.webm` playback even though VPS `/vps/transcode/webm` is live.
- **`/v1/media/proxy`, `/v1/media/faststart`, `/v1/media/thumb` bypass the VPS** (`license-worker.js:3905-3907, 4177-4179`): Losing ffmpeg `+faststart` remuxing, Sharp WebP thumbnail resizing + Redis cache, HLS `.m3u8` rewriting, and WARP egress.
- **`/v1/feed/pixiv`, `/v1/pixiv/ugoira`, `/v1/feed/fanbox` run in Worker instead of VPS** (`license-worker.js:4003-4031`): Worker egress gets 403'd by Pixiv/Fanbox and returns static frames for Ugoira instead of VPS H.264 MP4s. Also `backend/vps/pixiv-engine.js` needs `&fs=<token>` + `recommended`/`supporting<->following` parity from `pixiv-worker.js`.
- **Telegram `/watchit` command broken** (`license-worker.js:1759-1774` vs `server.js:762-797`): Payload schema mismatch (`ttlDays`/`seedrUser` vs `ttlSec`/`seedrAuth`/`async: true`), killed by 6s timeout, never registers Watchit in D1/KV.
- **`pruneRamCache()` leaks 6 of 8 RAM-disk file prefixes → guaranteed `ENOSPC`** (`backend/vps/server.js:294-316`): Only prunes `webm_*` and `hls_*`, ignoring `fs_*`, `spr_*`, `cov_*`, `rdmux_*`, `ugoira_*`, and orphaned `vault_*`. Default `RAM_CACHE_MAX_BYTES` is 750 MB on a 4 GB RAM disk (env already raises it to 3 GB, code default should match).
- **Concurrent cache-write race in 6 VPS endpoints** (`media-engine.js:70, 98, 123`, `server.js:1233, 1637`, `pixiv-engine.js:496`): No in-flight lock and writes ffmpeg directly to final path instead of `.tmp` + atomic `rename` → concurrent requests serve half-written corrupt MP4s/WebPs.
- **Stream FD leaks & AES-CTR Range decryption bug** (`server.js:879-959, 1876-1884`): Raw `.pipe()` with no `res.on("close")` / `AbortController` cleanup leaks FDs and keeps downloading full Seedr files on scrub; `/vps/watchit/seedr-stream` derives CTR offset from `req.headers.range` instead of upstream `Content-Range`.

### HIGH
- **`@huggingface/transformers` missing from `backend/vps/package.json` + permanent AI failure latch** (`ai-engine.js:24-56, 98-119`): `clipState.failed = true` latches forever on first boot error; `fetchImageBuffer()` sends no `Referer` (403 on Pixiv/Rule34/Pornhub thumbs) and its 3.5s timeout exceeds the 2.5s batch deadline.
- **VPS proxy & scrapers missing WARP fallback + timeouts** (`media-engine.js:214-265`, `server.js:46-95, 1022-1091, 1166-1225`, `pixiv-engine.js:510`): `proxyMediaStream`, `/vps/thumb`, `/vps/scrape/rule34video`, `/vps/cache/reddit`, `/vps/cache/eporner`, and Ugoira ZIP fetch use bare `fetch()` with no timeout and no WARP fallback; `warpFetch` has unbounded chunk buffering and no `resp.on("error")`.
- **Bare `"yt-dlp"` instead of `YTDLP_BIN`** (`media-engine.js:25`, `server.js:1138`): Missing `--impersonate chrome` and WARP fallback.
- **`watchit_search.py` dead xHamster scraper** (`watchit_search.py:136-168, 251-256`): Implemented but omitted from `runners`.
- **`finalizeAndEncryptWatchit()` skips `+faststart` on `.mp4` uploads** (`server.js:450-470, 508, 543`): Moov-at-end MP4s stall on mobile web; uses `copyFile` instead of `rename` on same NVMe.

### MEDIUM
- **Vault security & stability** (`server.js:1722-1899`, `license-worker.js:4091-4175`): `keyHex`/`ivHex` passed in query string (logs leak); unbounded `/vps/vault/upload` in `/mnt/tt-ram`; `/v1/vault/*` skips `expiresAt` check.
- **WARP DNS leak & hardcoded old IP** (`server.js:615, 1142, 1717`): `socks5://` instead of `socks5h://`; old GCP IP `"35.194.63.161"` in `/vps/media/proxy-test`; no ffmpeg/Playwright concurrency semaphore.

---

## 3. Rule34, Rule34Video & LongVideo Bugs

### CRITICAL
- **[Android] Rule34 `SAVED` sub-tab never rotates saved tags & ignores them when `userTags` non-empty** (`Rule34Service.kt:109, 257-293`): `savedTagPages` is dead code; stays on `saved[0]` for thousands of pages and never shows `saved[1..N]`.
- **[iOS] `Rule34VideoAPI.resolvedCache` has NO TTL, ignores `hd` toggle, and evicts randomly** (`Rule34Service.swift:925, 1091, 1162-1166`): Serves expired 403/410 KVS URLs forever with no invalidation hook.
- **[iOS & Android] `Rule34VideoAPI.parseListingHTML` bugs** (`Rule34Service.swift:1022-1025`, `Rule34Service.kt:777-806`): iOS rejects relative `/video/<id>/` hrefs (0 results); Android parses rating `%` (e.g. `94%`) as `94` views.
- **[Both] Hard 2.0s timeout drops Rule34Video in `ALL`/`VIDEOS` + Android double-pre-resolves concurrently** (`Rule34Service.kt:242-250, 326, 753-759`, `Rule34Service.swift:338-416`).
- **[Android] `LongVideoSite.ALL` hijacks entire mix with 1 `tasteQuery` + Erome omitted from `ALL` on both** (`LongVideoService.kt:89-97`, `LongVideoService.swift:92-106`).
- **[Both] `fetchEporner` bypasses `suppressGay` on Worker/VPS path + iOS `.urlQueryAllowed` bug** (`LongVideoService.kt:126-128`, `LongVideoService.swift:188-198`): Omits `&gay=0` on `/v1/feed/eporner`.
- **[Both] Pornhub geo/age-gate & modern JS `flashvars` failures + iOS missing HTML fallback & `Referer`** (`LongVideoService.kt:299-325, 671-705`, `LongVideoService.swift:466-470, 525-568`).
- **[Both] SpankBang direct scraping hits Cloudflare 403 + Android fires 6 wasted requests + preview `_t.mp4` mixed in** (`LongVideoService.kt:412-463, 719-726`, `LongVideoService.swift:659-725, 804-828`).

### HIGH
- **[Android] `tasteTagPages` skips page 0 of every taste tag except index 0** (`Rule34Service.kt:336-338`).
- **[Both] `sort == "random"` breaks after page 0** (`Rule34Service.kt:445-449`, `Rule34Service.swift:617-621`): Page 1+ goes sequential `1, 2, 3...` and duplicates page 0.
- **[Both] Client-side GIF/AI filtering breaks pagination** (`Rule34Service.kt:381-394`, `Rule34Service.swift:432-435`): Android terminates feed on 1 empty filtered page; iOS loops empty pages; iOS `.videos` searches `"mp4"` while Android searches `"video"`.
- **[Both] `r34AiFilterMode == "only"` / `soundOnly` / `minScore` ignored in Rule34Video** (`Rule34Service.swift:372-426, 1043-1046`, `Rule34Service.kt:238-253`).
- **[Both] Zero-Auth Booru sends Gelbooru operators (`score:>25`, `sort:id:desc`) to Moebooru (`yande.re`) → 0 results** (`Rule34Service.kt:453-485`, `Rule34Service.swift:656-665`).
- **[Both] KVS decoder edge cases** (`Rule34Service.swift:1126-1135, 1214`, `Rule34Service.kt:732-748, 870-878, 924-925`): iOS `Int64` overflow crash risk on 36+ char license codes; Android non-digit crash in `BigInteger`; Android ignores `sort == "random"` and `video_alt_url5`; iOS fallback regex mixes lower-quality/download links into `flashvars` results.
- **[Both] xHamster `window.initials` fragile parsing + `resolveXHamster` grabs related-video hover previews** (`LongVideoService.kt:346, 707-717`, `LongVideoService.swift:630-655, 1076`).
- **[Both] XVideos `"hot"` jumps to `/new/$page` on page 2+ + Android registers page-wide nav tags into taste** (`LongVideoService.kt:171-177, 599-601`, `LongVideoService.swift:355-363`).
- **[Both] Erome photo-only albums waste 12s on failed VPS fallback + Android leaks video posters into `albumItems`** (`LongVideoService.kt:498, 556-561, 584`, `LongVideoService.swift:847-897, 1021-1030`).
- **[Both] `resolveViaVPS` returns only 1 URL (no qualities/headers/TTL/invalidation hook)** (`LongVideoService.kt:513-565`, `LongVideoService.swift:964-1042`).

### MEDIUM
- iOS `autocomplete` strips leading `-` exclusions (`Rule34Service.swift:314`); `normalizeHTTPS` breaks Unicode/brackets in `yande.re` URLs; default `api.rule34.xxx` credentials hardcoded in client binaries (shared rate-limit risk).

---

## 4. Pixiv, FANBOX, Reddit, X.com & OnlyFans Bugs

### CRITICAL
- **[Both] Pixiv Ugoira animations served as static images** (`PixivService.kt:460-476`, `PixivService.swift:723-743`).
- **[Android] `PixivLoginSheet` kicks user off login page before signing in** (`PixivService.kt:1310-1318`): `onPageFinished` accepts anonymous guest `PHPSESSID` (missing `_` check) and immediately redirects to `fanbox.cc`.
- **[Both] RedGIFs videos on personal Reddit downgraded to static thumbnails** (`RedditService.kt:460-467`, `RedditService.swift:404-411`).
- **[Both] X.com direct GraphQL replay strips `x-client-transaction-id` → immediately fails & self-disables** (`XService.kt:762-776`, `XService.swift:1462-1484`).
- **[Both] Sending users' raw X `authToken` + `ct0` to VPS (`/v1/feed/x`, `/v1/feed/x-user`) risks mass Arkose locks/shadowbans** (`XService.kt:801-891, 1165`, `XService.swift:1503-1620, 1836`).

### HIGH
- **[Both] Pixiv `For You` (`recommended`) loops forever on duplicates** (`PixivService.kt:581-608`, `PixivService.swift:838-875`): `/ajax/illust/discovery` is stateless (no `p=` param) yet pagination increments `page + 1` forever.
- **[Android] `PixivAPI.search()` hardcodes Premium-only `order = "popular_d"`** (`PixivService.kt:1032`) + neither platform checks `root["error"] == true`.
- **[Both] `i.pximg.net` URL rewrite causes 404 on `custom-thumb` & leaves Ranking blurry (`240x480`)** (`PixivService.kt:396-404`, `PixivService.swift:662-674`).
- **[Both] FANBOX list endpoints omit full `body` media (`post.info` never fetched)** (`PixivService.kt:753-800`, `PixivService.swift:973-1019`) — most posts degrade to cover image only.
- **[Both] FANBOX `supporting`/`following` → `discover` fallback loops page 1 forever** (`PixivService.kt:958-960`, `PixivService.swift:1217-1219`).
- **[iOS] FANBOX cursor pagination corrupts `+09:00` timezone offset → 400 Bad Request on page 2+** (`PixivService.swift:1138-1143, 1224-1231`).
- **[Both] Reddit `refreshTokenV2` hits Fastly-protected `www.reddit.com/` directly → personal Reddit breaks after ~1 hour** (`RedditService.kt:145-165`, `RedditService.swift:81-103`).
- **[Both] Reddit `v.redd.it` audio mux misses `CMAF_*.mp4` URLs → silent videos** (`RedditService.kt:335-341`, `RedditService.swift:283-294`).
- **[Both] Reddit `followingFeed` and `popularFeed` are clones of `homeFeed` (`/best`)** (`RedditService.kt:55-57`, `RedditService.swift:41-52`).
- **[Android] `RedditPersonalAPI.clearCookies()` wipes ALL WebView cookies globally** (`RedditService.kt:71` → `XService.kt:1049-1055`), logging out Pixiv, FANBOX, and X.
- **[Both] X.com GraphQL op capture race & iOS `SearchTimeline` key collision + Android `isSameBase` breaks search query switches** (`XService.kt:552-559, 918`, `XService.swift:897-904, 1514-1524`).
- **[Android] OnlyFans `fetchTrending` & `fetchDMs` pagination skips/overlaps pages** (`OnlyFansService.kt:404, 421-438, 454-475`).

### MEDIUM
- Pixiv discards multi-page `pageCount`, hardcodes `mode=r18` in `following` & `rest=show` in `bookmarks`; Android `API.kt:50` sends non-Reddit IDs and `.take(120)` oldest IDs; X.com ad filter typo `" module"` + drops videos 2–4 on multi-video tweets; OnlyFans `banner.webp` vs `header.webp` mismatch + iOS `mapDms`/search gender filter bugs + no Coomer fallback.

---

## 5. FeedModel, SmartTasteEngine, UserStore & Scroll/Cold-Start Performance

### CRITICAL
- **[iOS] `@MainActor` ranking/filtering/regex storm on every page load & swipe** (`FeedModel.swift:770-820, 1451-1507`, `UserStore.swift:1079-1182`, `SmartTasteEngine.swift:448-451`): Compiles fresh `NSRegularExpression` on every call and runs all 7-bucket ranking + diversity reranking synchronously on the Main thread.
- **[Android] `fetchBalancedForYou` / `fetchMultiSearch` run ranking on `Main.immediate` + 36× `StateFlow` collector storm per page** (`FeedModel.kt:229, 296-306, 402-446, 1009-1027`, `UserStore.kt:998`): `ingestPostIntoCreatorGraph` mutates `SmartTasteEngine.state` inside a per-post loop, waking Main-thread collectors up to 36 times per page.
- **[iOS] `loadMore()` race condition on tab/sort switch + blank feed on same-tab refresh** (`FeedModel.swift:525-528, 752-944`): `loadGeneration` is never checked inside `loadMore()`; untracked `Task { await loadMore() }` calls append stale-tab posts into the new tab; re-tapping active tab clears `items` without resetting `isLoading`.
- **[Android] `loadMore()` `finally { isLoading.value = false }` clobbers newer tab loads** (`FeedModel.kt:372-378, 756-766`): Cancelled old job resets `isLoading = false` while the new tab's job is still running.
- **[Both] Synchronous encrypted disk I/O & decryption on Main thread at cold start** (`UserStore.swift:196-237`, `SmartTasteEngine.swift:380-405`, `UserStore.kt:153-188`, `SmartTasteEngine.kt:491-514`).
- **[Both] Infinite-scroll stalls & pool starvation** (`FeedModel.kt:138-144, 732-734, 838-875, 1039-1080`, `FeedModel.swift:1091-1122, 1317-1348, 1395-1441`): Android `Following` permanently dies on 1 empty batch; iOS `Following` and both `RedditHome` lack per-pool timeouts; `For You` cursor rotation caps at 300–400 posts.

### HIGH
- **[Android] O(N²) `removeAt(0)` shifts (24M shifts on Main) + 500ms full AES-GCM vault save on EVERY swipe** (`UserStore.kt:241-291`, `SmartTasteEngine.kt:837-840, 900-902`, `FeedModel.kt:779`): `markSeen` calls `scheduleSave()` without `passive = true`.
- **[Both] SwiftUI/Compose re-render storms on every swipe, dwell & dislike** (`UserStore.swift:158-184, 842-860`, `SmartTasteEngine.swift:549-578, 790-926`, `UserStore.kt:692-710`).
- **[iOS] `VPSVisualAI` drops re-fetch in a loop + Category sends stale `seenIDs` from previous launch** (`FeedModel.swift:854-856, 956`).
- **[Both] `seenIDs` double-counting halves cap (12k → 6k posts) + uncapped `dislikedMediaKeys`/`dislikedSimilarityKeys`/`visualScoreMirror` + unbounded `FeedModel.items` growth**.
- **[Both] Broken/inefficient preloading** — iOS `onItemAppear` does zero poster/URL preloading; Android pre-resolves without in-flight dedupe and downloads visual-similarity thumbs sequentially bypassing Coil.

---

## 6. UI, Navigation, Search, Settings, Watchit, Share & Security Gaps

### CRITICAL
- **[Both] Cold-launch 5–7 channel network storm & per-tag-tap refresh storm** (`MainActivity.kt:299-304`, `FapFeedApp.swift:815-839`): Fires all channels on startup and again on every tag tap in Taste Picker / Algorithm Editor.
- **[Android] "Fill Screen (Portrait)" toggle broken after iOS sync** (`Screens.kt:2108`, `FeedView.kt:460`): Only updates `fillScreen`, never `videoFitScreen`.
- **[Both] Watchit fails on HLS-only (`.m3u8`) videos & downloads unbounded >1 GB files before checking 500 MB cap** (`ShareService.kt:369-397`, `ShareService.swift:166-195`).
- **[Android] `submitSearch()` ignores `BrowseScope.PIXIV` & `pixiv:` prefix** (`Screens.kt:139-156`).
- **[Both] Cloud Backup restore drops Pixiv/FANBOX sessions (and `r34Credentials` on iOS)** (`LicenseManager.kt:737-940`, `LicenseManager.swift:782-974`).

### HIGH
- **[Android] `ShareItemSheet` auto-uploads up to 45 MB on dialog open** (`ShareService.kt:67-74, 525`) + **OOM risk in `createEncryptedFileShareLink`** on both platforms (`ShareService.kt:85`, `ShareService.swift:83`).
- **[Android] `FLAG_SECURE` doesn't update live on PIN toggle + allows enabling PIN/Biometric with no PIN set** (`MainActivity.kt:76, 127-133`, `Screens.kt:2238-2250`).
- **[Android] Plaintext `LicenseStatus` (`licenseKey` + `isAdmin`) written to `fallbackPrefs`** (`LicenseManager.kt:421`).
- **[iOS] Deep links silently dropped during onboarding/gates** (`FapFeedApp.swift:145-156`).
- **[iOS] `GoonedBrowseOverlay` fires all 4 APIs on every 180ms keystroke regardless of `searchScope` & ignores tapped Erome album** (`Screens.swift:209-215, 897-904, 1006-1055`).
- **[Both] `explorationRatio` stored in different fields on Android vs iOS** (`Screens.kt:2530` vs `Screens.swift:3958`) + **Guardrail chip mismatch** (iOS "Hide Gay" doesn't hide male OF creators).
- **[Both] Unnecessary full backup downloads on every cold launch** (`lastRemoteBackupVersion` not persisted) + duplicate iOS `verifySilently()`.
- **[Both] Grid & navigation glitches:** Android `isCreatorProfile()` missing `PixivUser`/`FanboxCreator`; Android Rule34 grid filter mutates main `r34Model`; iOS Rule34 filter bar overlaps top grid row (`padding 235`); iOS Erome tab resets `lastLongChannel`; `ReceiveDropSheet` double-pushes posts onto back stack; iOS `ShareCollectionSheet` promises browser link but emits `tinytiny://drop/...`.

### MEDIUM
- Settings parity gaps (Android missing `autoScrollDelay`, Likes filter/export, Pixiv quick pill; iOS missing Switch Key, Remove PIN, Muted/Auto-Scroll toggles in Settings, persistent R34/Pixiv sub-tab scroll positions); Android R34 autocomplete replaces whole query instead of last token; stale `"𝕏 / IG / R34"` & `"Gooned"` copy; horizontal swipe resets sub-channel.

---

# PART 2 — VPS SUPERCHARGE ARCHITECTURE (`34.59.155.156`)

**Hardware Available:** **4 vCPU · 15 GB RAM · 4.0 GB `/mnt/tt-ram` tmpfs · 75 GB NVMe · Redis · ffmpeg · yt-dlp + curl_cffi · Cloudflare WARP · Caddy Auto-HTTPS**

## Clean Split: What Runs on VPS vs What Stays On-Device

| Workload | Where | Why |
|---|---|---|
| **Media Transforms:** `+faststart` remux, `.webm` → H.264 MP4, Pixiv Ugoira ZIP → MP4, Reddit DASH/CMAF audio mux, HLS → MP4, WebP grid thumbs, storyboard scrub sprites | **VPS (`/mnt/tt-ram` + Redis)** | Eliminates 95% of "Tap to Retry", unlocks `.webm` & Ugoira on iOS, fixes silent Reddit videos, cuts grid bandwidth 80%, stops iOS 560 MB GIF OOMs. |
| **Public Scrapers & Aggregators:** Rule34.xxx DAPI gateway, Rule34Video listing + pre-resolved streams, LongVideo `ALL` aggregator (Eporner/Pornhub/XVideos/xHamster/SpankBang/Erome), RedGIFs v2 resolver, FANBOX Discover, Public Reddit, Public OnlyFans (`cum.st` + Coomer fallback), Unified `/v1/search/all` | **VPS (WARP + Redis + `yt-dlp`/`curl_cffi`)** | Single <50ms Redis-cached call instead of 5–9 fragile mobile scrapes; bypasses Cloudflare 403s (SpankBang/Rule34Video/Pornhub); embeds pre-resolved `streamUrls` right in feed responses. |
| **Server-Side Watchit Ingest & Web Player:** `/v1/admin/watchit/ingest` + `/w/<id>` | **VPS (`yt-dlp` + `ffmpeg` + Seedr)** | Handles HLS/DASH & >500 MB videos without downloading/re-uploading from phone. |
| **Ingest-Time CLIP Visual AI & Perceptual dHash** | **VPS (`ai-engine.js` + Redis)** | Scores posts *once* on ingest instead of 3.5s scroll-time blocking or redundant on-device thumbnail downloads. |
| **Authenticated Personal Feeds:** Personal X.com (`For You`/`Following`/`Bookmarks`/`Likes`), Personal Reddit (`/best`/`/saved`), Personal Pixiv R-18 & FANBOX Supporting feeds | **On-Device (Residential/Mobile IP)** | **Critical safety rule:** Never route personal X `auth_token`/`ct0` through shared VPS/WARP IPs (causes Arkose locks/shadowbans). Only pass Pixiv/FANBOX cookies *statelessly* to VPS media endpoints (Ugoira MP4, `downloads.fanbox.cc` iOS AVPlayer proxy). |

## Key VPS Upgrades to Implement

1. **Tiered `vpsFetch()` Timeouts in `license-worker.js`:**
   - Fast JSON/Redis (`15s`), Heavy ffmpeg/yt-dlp (`90s`), Streaming video/upload (`null` — no body abort timer).
   - Re-enable `/v1/media/webm2mp4`, `/v1/media/faststart`, `/v1/media/thumb`, `/v1/media/proxy` (forwarding `X-Upstream-Cookie` for Fanbox `fs` tokens), and `/v1/pixiv/ugoira` → VPS!
2. **Rock-Solid `/mnt/tt-ram` (3.0 GB LRU Cache) + Atomic Writes + Concurrency Semaphores:**
   - Fix `pruneRamCache()` to evict **all** prefixes (`webm_`, `hls_`, `fs_`, `spr_`, `cov_`, `rdmux_`, `ugoira_`) + stale temp dirs.
   - Add shared `dedupedFileCache(key, finalPath, fn)` (in-flight `Map` + `.tmp` atomic `rename`) across all 6 ffmpeg/sharp endpoints.
   - Cap concurrency on 4 vCPUs: max **2** heavy `ffmpeg` transcodes (`-threads 2`), max **4** `yt-dlp`/remux jobs, max **2** Playwright instances; configure Redis `maxmemory 2gb allkeys-lru`.
   - Fix stream FD leaks (`res.on("close")` + `AbortController`) and AES-CTR `Content-Range` byte-offset decryption.
3. **Predictive Next-3-Clip Warmer (`/v1/media/warm`) & Inline Pre-Resolution:**
   - When a user settles on reel `N`, the app fires `POST /v1/media/warm` with reels `N+1..N+3`. The VPS pre-fetches/remuxes (`+faststart`) or transcodes (`.webm`/Ugoira/Reddit CMAF) straight into `/mnt/tt-ram` **before** the user swipes → **<200ms instant playback**.
   - Rule34Video & LongVideo feeds pre-resolve the top 6–8 clips in parallel on the VPS (following `302` redirects on `/get_file/` + returning `{ streams, headers, expiresAt }` with `?force=1` cache-bust on Retry).
4. **Unified Fast `/v1/search/all`, `/v1/media/sprite` & `/v1/media/redgifs`:**
   - Replace 4–7 client-side per-keystroke searches with 1 Redis-cached `/v1/search/all` call (<50ms).
   - Replace Android's 140ms HTTP `MediaMetadataRetriever` scrub hammer with 1 cached WebP storyboard sprite from `/v1/media/sprite`.
   - Add `/v1/media/redgifs?id=...` (Redis-cached RedGIFs v2 bearer token via WARP) so personal Reddit RedGIFs play as real HD videos.

---

# PART 3 — RECOMMENDED EXECUTION ORDER (WHEN YOU GREENLIGHT)

1. **Phase 1 — Backend Worker + VPS Core (Immediate massive win for BOTH existing & new builds):**
   - Fix `vpsFetch` tiered timeouts + re-enable `/v1/media/webm2mp4`, `/v1/media/faststart`, `/v1/media/thumb`, `/v1/media/proxy` (with Fanbox cookie forwarding), `/v1/pixiv/ugoira`, and Telegram `/watchit`.
   - Fix VPS `pruneRamCache()`, atomic `dedupedFileCache()`, stream `AbortController`/AES-CTR Range bug, WARP fallbacks (`socks5h://`), `YTDLP_BIN`, `ai-engine.js`, `watchit_search.py` xHamster, and add `/v1/media/warm`, `/v1/media/redgifs`, and `/v1/r34video/feed` + `/resolve` v2 (with `?force=1`).
2. **Phase 2 — Playback & "Tap to Retry" Elimination (Android + iOS):**
   - Fix Android `SharedExoClients` (`addNetworkInterceptor` + don't clobber `FANBOXSESSID`), "Tap to Retry" clearing `resolvedUrls` + `?force=1`, album video retry, 4.8s watchdog + `/v1/media/faststart` + `/v1/media/warm`, ExoPlayer `CacheKeyFactory` + HLS caching + DASH module.
   - Fix iOS `VideoPreloader`, `.opacity(0)` deadlock, stale KVO `.failed` guard, re-enable `.webm` via VPS `/v1/media/webm2mp4`, synthesize Reddit HLS + match `CMAF_`, proxy `downloads.fanbox.cc` via VPS, cap animated GIF memory (stop 560 MB OOMs), and wire `/v1/media/warm`.
3. **Phase 3 — Rule34, Rule34Video, LongVideo, Pixiv, FANBOX, Reddit & X Fixes (Android + iOS):**
   - Fix Rule34 `SAVED` rotation, `tasteTagPages` page-0 skip, `random` pagination, client-filtered empty-page pagination, R34Video `resolvedCache` TTL + relative `/video/` regex + KVS `Int64` overflow + VPS feed/pre-resolve, LongVideo Eporner `gay=0` / Pornhub / SpankBang (WARP) / xHamster / Erome, Pixiv Ugoira MP4 + `PixivLoginSheet` `_` check + `popular_d` + `custom-thumb` URLs, FANBOX `post.info` + `+09:00` cursor + infinite fallback loop, Reddit `CMAF_` + RedGIFs + `token_v2` WebView refresh + scoped cookie clear, X.com remove VPS token leakage + fix GraphQL op race.
4. **Phase 4 — Scroll Speed, Cold Start & UI/Parity Polish (Android + iOS):**
   - Move iOS ranking/regex off `@MainActor`, fix Android `markSeen` passive save + O(N²) evictions + 36× `StateFlow` storm, fix `loadGeneration` / `isLoading` tab-switch races, fix cold-launch 5-channel storm, fix `fillScreen` toggle, `BrowseScope.PIXIV` search, Cloud Backup Pixiv/FANBOX restore, plaintext `LicenseStatus`, and Watchit VPS ingest.
