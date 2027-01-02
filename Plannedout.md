# Plannedout.md — FeedFap Art / Doujinshi & Core Polish Master Plan

> Deep-dive root-cause audit of every single issue observed across Backend (`art-engine.js`, `license-worker.js`), Android (`ArtReader.kt`, `MainActivity.kt`, `Screens.kt`), and iOS (`ArtReader.swift`, `FapFeedApp.swift`, `Screens.swift`), followed by the exact fix plan.

---

## 1. Root-Cause Analysis (Every Issue Verified Live)

### A. Backend & Source Scraper Bugs (`backend/vps/art-engine.js`)
1. **nhentai `"Pages Unavailable"` (`0 pages` — Screenshot 1):**
   - Live inspection of `https://nhentai.xxx/g/729177/` revealed `g_th = $.parseJSON('{"fl":{"1":"w,1280,1807",...}}')`.
   - The page map is nested inside `thObj.fl`! Our previous parser ran `Object.keys(thObj)` directly, saw only `"fl"`, failed `Number("fl")`, and returned `0` pages.
   - **Fix:** Unwrap `const pagesMap = thObj.fl || thObj;` and build `https://i{srv}.nhentaimg.com/{dir}/{lid}/{n}.{ext}` (plus `load_pages` fallback).
2. **nhentai Missing Tags:**
   - `nhentai.xxx` tag links don't match `/tag/` — inspect exact tag anchor class (`tag_btn` / `/tags/` / `span.tag_name`) and parse cleanly so every nhentai gallery returns real tags & artist!
3. **ASMHentai Blank Covers & Number-Only Tags `(240,801)` + `(187)` Artist (Screenshots 5, 8, 9):**
   - **Blank covers:** ASMHentai uses protocol-relative URLs (`data-src="//images.asmhentai.com/..."`). Our regex required `https?://`, skipping every single cover!
   - **Number tags `(240,801)` & `(187)` artist:** ASMHentai HTML is:
     `href="/tag/big-breasts/"><span class="badge tag">big breasts <span class="gallery_count">(240,801)</span></span></a>`
     Our regex matched the inner `<span>(240,801)</span>` instead of `big breasts`!
   - **Fix:** Match `(?:https?:)?//` and prepend `https:`, and strip `<span class="gallery_count">...</span>` before extracting tag/artist names.
4. **Reader Page `"Tap to retry"` Failures (Screenshot 7):**
   - On `nhentai`, `hentaifox`, and `asmhentai`, ensure every page URL uses the exact extension (`w` → `.webp`, `j` → `.jpg`, `p` → `.png`, `g` → `.gif`) from `g_th` and exact CDN server (`load_server`), proxied via `/v1/media/proxy` with proper `Referer`.
   - On `ArtReader.swift` / `ArtReader.kt`, ensure reader image views support `WebP` cleanly and retry cleanly on tap.
5. **Multi-Word Search (`"femboy colored"`) & Search Freezing on 2nd Search:**
   - Verified live on VPS: `https://nhentai.xxx/search/?q=femboy+colored&page=1` returns **25 exact galleries** matching both tags, titles, and artists!
   - **Why it froze on 2nd search:** In `ArtSourceGridScreen` (Android & iOS), submitting a new search while `searchQuery` changed didn't reset `page = 1` / cancel the in-flight request or re-trigger `LaunchedEffect` / `.task` cleanly until the box was cleared!
   - **Fix:** Use an explicit `searchNonce` / `submittedQuery` counter that cancels any in-flight search job, resets `page = 1` and `items = emptyList()`, and executes immediately on every Search submit (works for single words `"femboy"`, multi-word tag+title combos `"femboy colored"`, full titles, AND artist names!).
   - Also upgrade `browseHitomi` & `browseEHentai` & `browseHentaiFox` & `browseAsmHentai` multi-word matching so `"femboy colored"` matches across **title + tags + artist** cleanly!

---

### B. Art / Doujinshi UI & UX Fixes (Both Android & iOS)
6. **Rename `Browse` → `Home`:**
   - Change the bottom dock tab and page title from `"Browse"` to **`"Home"`** (with clean home icon) on both Android & iOS.
7. **Remove Redundant `18+` / `NSFW` Badges Everywhere in Art:**
   - The entire app is already 18+ — remove the noisy `18+` pill on source rows and `NSFW` pill on gallery detail pages!
8. **Real Source Logos (No Ugly `NH` / `EH` / `HI` / `HF` / `AS` Text Boxes!):**
   - Replace the generic text-letter boxes with **real crisp source logos** bundled directly into Android (`res/drawable-nodpi/ic_art_*.png`) and iOS (`FapFeed/Assets.xcassets/art_*.imageset/`):
     - **nhentai:** Real iconic crimson bat-wing `n` logo (extracted straight from user's uploaded image / `multi.nhentai-v17.aix` `Payload/icon.png`!)
     - **ASMHentai:** Real `AH` logo from user's uploaded image!
     - **E-Hentai, Hitomi, HentaiFox:** Real crisp logos (cleanly rendered/sourced as proper PNG assets, zero sloppy text boxes!).
9. **Fix iOS E-Hentai Overlapping Cover Images & Titles (Screenshot 6):**
   - In `ArtReader.swift`, `LazyVGrid` cover images used `.aspectRatio(contentMode: .fill)` WITHOUT `.clipped()` + fixed width container, causing wide landscape covers to bleed horizontally across neighboring columns and overlap adjacent titles!
   - **Fix:** Wrap every grid cover inside `Color.clear.aspectRatio(0.70, contentMode: .fit).overlay(RemoteImageView(..., fill: true)).clipped().clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))` so EVERY card stays razor-sharp inside its column with zero bleed or text overlap!
10. **Detail Page Tags (Both Android & iOS — Clean Collapsible Tags Dropdown!):**
    - Show a clean **Tags** section on the Detail screen (Android & iOS): first 5 top tags inline + a sleek **`All Tags (N) v`** collapsible dropdown so 30+ tags never crowd the screen! Tapping any tag immediately searches that tag!
11. **Fix Android Click-Through Bug on `"E-Hentai"` Header (Screenshot 12):**
    - Tapping `"E-Hentai"` at the top of `ArtReaderApp` was clicking *through* to the underlying `TopFeedHeader` of FeedFap, popping up the FeedFap `SourceFilterBottomSheet`!
    - **Fix:** Add a non-clickable touch-absorbing `.pointerInput(Unit) {}` / `.clickable(indication = null, interactionSource = ...) {}` barrier on `ArtReaderApp`'s root full-screen container AND hide `TopFeedHeader` / `SourceFilterBottomSheet` whenever `shell.showArtReader == true`! Users return to FeedFap ONLY by going back to Art Home and tapping `< Feed`.
12. **Tighten Floating Bottom Dock Proportions (Screenshot 13):**
    - Shrink the bottom dock icons (`20dp` → `17dp`) and labels (`10sp` → `9.5sp`) with tighter internal padding so `Library`, `Home`, `History`, `Settings` sit comfortably *inside* the glass capsule with generous breathing room instead of crowding the edges.
13. **De-Highlight `Art / Doujinshi` Entry Pill (Screenshot 12):**
    - Style the **`Art / Doujinshi`** rectangular button identically to the other channel buttons (`𝕏`, `Reddit`, `OnlyFans`) — same subtle dark surface `#1C1C22` and hairline border, NO loud colored highlight!

---

### C. Feed Vibe (`Balanced / Deep Dive / Explore / Incognito`) Explanation + Telegram `/enable` Toggle
14. **What Feed Vibe Modes Currently Do:**
    - **Balanced:** Default mix (~15–20% exploration, ~80% your top tags/creators/likes).
    - **Deep Dive:** Locks tightly onto your highest-weighted tags & creators (~6% exploration).
    - **Explore:** Injects ~35% fresh/unseen tags & creators outside your usual taste.
    - **Incognito:** Stops recording watch-time/like signals into your taste profile temporarily.
15. **Hide Feed Vibe by Default + Make Admin-Toggleable via Telegram `/enable`:**
    - Add `"feed_vibe"` (`"Feed Vibe Modes (Balanced / Deep Dive / Explore / Incognito)"`) to `REMOTE_SETTING_CATALOG` in `backend/license-worker.js` (default: `false` = hidden!).
    - On both **iOS** and **Android**, hide the Feed Vibe selector by default and lock `For You` to pure algorithm mode (driven by your tags, likes, follows, and taste weights). Admin can re-enable it anytime in Telegram via `/enable` — takes effect instantly with zero app update!

---

## 2. Execution Plan
1. **VPS + Worker:** Fix `art-engine.js` (nhentai `g_th.fl` + real tags, ASMHentai `//` covers + real tag/artist names, multi-word search across title/tag/artist, HentaiFox/Hitomi/E-Hentai reliability) + add `feed_vibe` to `license-worker.js` `/enable` → upload to VPS & deploy Worker.
2. **Real Source Logo Assets:** Extract `nhentai` icon from `multi.nhentai-v17.aix` / user's uploaded image + `ASMHentai` logo from user's uploaded image + generate/package crisp E-Hentai, Hitomi, HentaiFox logos into Android `drawable-nodpi/` and iOS `Assets.xcassets/`.
3. **Android (`ArtReader.kt`, `MainActivity.kt`):** Apply all UI/search/click-through/dock/tag-dropdown/de-highlighted-button/real-logo/feed_vibe fixes → local Gradle compile + DEX audit (`OVER_255: 0`) + stop Gradle daemon.
4. **iOS (`ArtReader.swift`, `FapFeedApp.swift`, `Screens.swift`):** Apply all UI/overlap/search/tag-dropdown/real-logo/dock/de-highlighted-button/feed_vibe fixes → Swift 6 safety audit.
5. **Ship & Verify:** Commit + push to `main`, watch CI `Build FapFeed APK` & `Build IPA`, deliver APK immediately on completion, then IPA immediately on completion.
