import SwiftUI
import WebKit

// MARK: - X.com Session & Credentials

struct XAccountSession: Codable, Equatable {
    var authToken: String = ""
    var ct0: String = ""
    var userId: String = ""
    var screenName: String = ""
    var mixIntoForYou: Bool = true

    var isConnected: Bool {
        !authToken.isEmpty && !ct0.isEmpty
    }
}

// MARK: - Recursive X GraphQL / REST Video Tweet Parser

enum XTweetParser {
    /// Recursively walks any X GraphQL or REST JSON payload and extracts eligible adult video/GIF posts as `Gif` items.
    static func parseTweets(from data: Data, routeKey: String = "") -> [Gif] {
        guard let root = try? JSONSerialization.jsonObject(with: data, options: []) else {
            return []
        }
        var results: [Gif] = []
        var seen = Set<String>()
        walk(
            node: root,
            inheritedAuthor: nil,
            inheritedBio: nil,
            inheritedFollowed: nil,
            routeKey: routeKey,
            results: &results,
            seen: &seen
        )
        return results
    }

    /// Attempts to extract the logged-in user's `@screen_name` from a settings or viewer payload.
    static func parseScreenName(from data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] else {
            return nil
        }
        if let sn = obj["screen_name"] as? String, !sn.isEmpty {
            return sn
        }
        if let dataDict = obj["data"] as? [String: Any],
           let viewer = dataDict["viewer"] as? [String: Any],
           let userResult = (viewer["user_results"] as? [String: Any])?["result"] as? [String: Any] {
            if let core = userResult["core"] as? [String: Any], let sn = core["screen_name"] as? String, !sn.isEmpty {
                return sn
            }
            if let leg = userResult["legacy"] as? [String: Any], let sn = leg["screen_name"] as? String, !sn.isEmpty {
                return sn
            }
        }
        return nil
    }

    private static func walk(
        node: Any,
        inheritedAuthor: String?,
        inheritedBio: String?,
        inheritedFollowed: Bool?,
        routeKey: String,
        results: inout [Gif],
        seen: inout Set<String>
    ) {
        if let dict = node as? [String: Any] {
            // Skip promoted/ad timeline items
            if dict["promotedMetadata"] != nil || dict["promoted_metadata"] != nil {
                return
            }
            if let entryId = dict["entryId"] as? String {
                let lowerEntry = entryId.lowercased()
                if lowerEntry.contains("promoted") || lowerEntry.contains("who-to-follow") || lowerEntry.contains(" module") {
                    return
                }
            }

            let authorMeta = extractAuthorAndBio(from: dict)
            let currentAuthor = authorMeta.screenName ?? inheritedAuthor
            let currentBio = authorMeta.bio ?? inheritedBio
            let currentFollowed = authorMeta.isFollowedByViewer ?? inheritedFollowed

            // Check if this dictionary is a Tweet object with `legacy` or direct `extended_entities`
            if let gif = extractGif(
                fromTweetDict: dict,
                fallbackAuthor: currentAuthor,
                fallbackBio: currentBio,
                fallbackFollowed: currentFollowed,
                routeKey: routeKey
            ), seen.insert(gif.canonicalDedupeKey).inserted, seen.insert(gif.id).inserted {
                results.append(gif)
            }

            // Continue walking children
            for (key, value) in dict {
                if key == "promotedMetadata" { continue }
                // On `x_following`, do NOT walk into retweets or quote-tweets of unfollowed 3rd-party accounts
                if routeKey == "x_following" && (
                    key == "retweeted_status_result" ||
                    key == "retweeted_status_results" ||
                    key == "quoted_status_result" ||
                    key == "quoted_status_results" ||
                    key == "retweeted_status" ||
                    key == "quoted_status"
                ) {
                    continue
                }
                walk(
                    node: value,
                    inheritedAuthor: currentAuthor,
                    inheritedBio: currentBio,
                    inheritedFollowed: currentFollowed,
                    routeKey: routeKey,
                    results: &results,
                    seen: &seen
                )
            }
        } else if let array = node as? [Any] {
            for item in array {
                walk(
                    node: item,
                    inheritedAuthor: inheritedAuthor,
                    inheritedBio: inheritedBio,
                    inheritedFollowed: inheritedFollowed,
                    routeKey: routeKey,
                    results: &results,
                    seen: &seen
                )
            }
        }
    }

    private static func extractAuthorAndBio(from dict: [String: Any]) -> (screenName: String?, bio: String?, isFollowedByViewer: Bool?) {
        // GraphQL tweet -> core -> user_results -> result -> (core | legacy) -> (screen_name, description, following)
        if let core = dict["core"] as? [String: Any],
           let userResults = core["user_results"] as? [String: Any],
           let result = userResults["result"] as? [String: Any] {
            let innerCore = result["core"] as? [String: Any]
            let innerLegacy = result["legacy"] as? [String: Any]
            let relPersp = result["relationship_perspectives"] as? [String: Any]
            let sn = (innerCore?["screen_name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? (innerLegacy?["screen_name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let bio = (innerLegacy?["description"] as? String)
                ?? (innerCore?["description"] as? String)
                ?? (result["description"] as? String)
            let following = (relPersp?["following"] as? Bool)
                ?? (innerLegacy?["following"] as? Bool)
            if sn != nil || bio != nil || following != nil {
                return (sn, bio, following)
            }
        }
        // REST / v1.1 tweet -> user -> (screen_name, description, following)
        if let user = dict["user"] as? [String: Any] {
            let sn = (user["screen_name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let bio = user["description"] as? String
            let following = user["following"] as? Bool
            if sn != nil || bio != nil || following != nil {
                return (sn, bio, following)
            }
        }
        return (nil, nil, nil)
    }

    private static func extractGif(
        fromTweetDict dict: [String: Any],
        fallbackAuthor: String?,
        fallbackBio: String?,
        fallbackFollowed: Bool?,
        routeKey: String
    ) -> Gif? {
        let legacy = (dict["legacy"] as? [String: Any]) ?? dict
        if dict["retweeted_status_results"] != nil || legacy["retweeted_status_result"] != nil || legacy["retweeted_status_results"] != nil {
            if routeKey == "x_following" {
                return nil
            }
            if dict["media_entities2"] == nil && legacy["extended_entities"] == nil {
                return nil
            }
        }

        // Support BOTH x-web Relay `media_entities2` and legacy `extended_entities.media` / `entities.media`
        let mediaList: [[String: Any]] =
            (dict["media_entities2"] as? [[String: Any]]).flatMap { $0.isEmpty ? nil : $0 }
            ?? (legacy["media_entities2"] as? [[String: Any]]).flatMap { $0.isEmpty ? nil : $0 }
            ?? (legacy["extended_entities"] as? [String: Any])?["media"] as? [[String: Any]]
            ?? (dict["extended_entities"] as? [String: Any])?["media"] as? [[String: Any]]
            ?? (legacy["entities"] as? [String: Any])?["media"] as? [[String: Any]]
            ?? []

        guard !mediaList.isEmpty else {
            return nil
        }

        let details = dict["details"] as? [String: Any]
        let noteText = (((dict["note_tweet"] as? [String: Any])?["note_tweet_results"] as? [String: Any])?["result"] as? [String: Any])?["text"] as? String

        // Solely Images route (`x_images`): extract ONLY photo attachments (and multi-photo albums), skip all videos/GIFs
        if routeKey == "x_images" {
            var photoItems: [(url: String, w: Int?, h: Int?)] = []
            for media in mediaList {
                let type = ((media["type"] as? String) ?? "").lowercased()
                guard type == "photo" else { continue }
                guard let photoStr = (media["media_url_https"] as? String) ?? (media["media_url"] as? String),
                      !photoStr.isEmpty else { continue }
                var w: Int? = (media["original_img_width"] as? Int)
                var h: Int? = (media["original_img_height"] as? Int)
                if let origInfo = media["original_info"] as? [String: Any] {
                    if w == nil { w = origInfo["width"] as? Int }
                    if h == nil { h = origInfo["height"] as? Int }
                } else if let sizes = media["sizes"] as? [String: Any],
                          let large = sizes["large"] as? [String: Any] {
                    if w == nil { w = large["w"] as? Int }
                    if h == nil { h = large["h"] as? Int }
                }
                photoItems.append((photoStr, w, h))
            }
            guard let firstPhoto = photoItems.first else { return nil }
            let rawTweetId = (dict["rest_id"] as? String)
                ?? (legacy["id_str"] as? String)
                ?? (mediaList.first?["source_status_id_str"] as? String)
                ?? (mediaList.first?["id_str"] as? String)
                ?? UUID().uuidString
            let authorMeta = extractAuthorAndBio(from: dict)
            let author = authorMeta.screenName ?? fallbackAuthor ?? "x_user"
            let authorBio = authorMeta.bio ?? fallbackBio ?? ""
            let isFollowed = authorMeta.isFollowedByViewer ?? fallbackFollowed
            let rawText = (legacy["full_text"] as? String)
                ?? (details?["full_text"] as? String)
                ?? (dict["full_text"] as? String)
                ?? noteText
                ?? (legacy["text"] as? String)
                ?? (dict["text"] as? String)
                ?? ""
            let cleanTitle = cleanTweetText(rawText)
            let possiblySensitive = (legacy["possibly_sensitive"] as? Bool)
                ?? (dict["possibly_sensitive"] as? Bool)
                ?? (dict["is_nsfw"] as? Bool)
                ?? false
            let firstMedia = mediaList.first
            let warningDict = (firstMedia?["sensitive_media_warning"] as? [String: Any])
                ?? (firstMedia?["ext_sensitive_media_warning"] as? [String: Any])
            let hasAdultWarning = (warningDict?["adult_content"] as? Bool == true)
                || (warningDict?["nudity"] as? Bool == true)
            let hasGraphicViolenceOnly = (warningDict?["graphic_violence"] as? Bool == true) && !hasAdultWarning
            guard AdultContentClassifier.isEligibleXTweet(
                text: cleanTitle,
                author: author,
                authorBio: authorBio,
                possiblySensitive: possiblySensitive,
                hasAdultWarning: hasAdultWarning,
                hasGraphicViolenceOnly: hasGraphicViolenceOnly,
                routeKey: routeKey
            ) else { return nil }

            let gid = "x_img_\(rawTweetId)"
            let bioTags = PornTagCatalog.extractRecognizedTags(fromQuery: authorBio, categories: GoonedCategory.defaultCategories)
            MediaMetaRegistry.register(
                postId: gid,
                tags: bioTags,
                creatorName: author,
                followedByViewer: isFollowed
            )
            if photoItems.count > 1 {
                let slides = photoItems.enumerated().compactMap { idx, item -> AlbumMediaItem? in
                    guard let u = URL(string: item.url) else { return nil }
                    return AlbumMediaItem(id: "\(gid)_\(idx)", url: u, posterURL: u, isVideo: false)
                }
                if slides.count > 1 {
                    MediaMetaRegistry.registerAlbumItems(postId: gid, items: slides)
                }
            }
            let favCount = (legacy["favorite_count"] as? Int) ?? (dict["favorite_count"] as? Int) ?? 0
            let isoCreated = parseTwitterDate((legacy["created_at"] as? String) ?? (dict["created_at"] as? String))
                ?? parseCreatedAtMs(details?["created_at_ms"] ?? dict["created_at_ms"])
            let permalink = "https://x.com/\(author)/status/\(rawTweetId)"
            return Gif(
                id: gid,
                title: cleanTitle,
                author: author,
                subreddit: nil,
                upvotes: favCount,
                duration: nil,
                width: firstPhoto.w,
                height: firstPhoto.h,
                mediaType: "image",
                mediaUrl: firstPhoto.url,
                muxedUrl: nil,
                muxedUrlHd: nil,
                hlsUrl: nil,
                posterUrl: firstPhoto.url,
                thumbnailUrl: firstPhoto.url,
                sourceUrl: permalink,
                permalink: permalink,
                createdUtc: isoCreated
            )
        }

        // Find the first video or animated_gif media attachment
        for media in mediaList {
            let type = ((media["type"] as? String) ?? "").lowercased()
            guard type == "video" || type == "animated_gif" || media["video_info"] != nil else {
                continue
            }
            guard let videoInfo = media["video_info"] as? [String: Any],
                  let variants = videoInfo["variants"] as? [[String: Any]] else {
                continue
            }

            // Collect MP4 variants & sort by reliability + bitrate
            var mp4Variants: [(bitrate: Int, url: String)] = []
            var hlsVariant: String?

            for v in variants {
                guard let url = v["url"] as? String, !url.isEmpty else { continue }
                let contentType = ((v["content_type"] as? String) ?? "").lowercased()
                if contentType.contains("mp4") || url.contains(".mp4") {
                    let br = (v["bitrate"] as? Int) ?? 0
                    mp4Variants.append((br, url))
                } else if contentType.contains("mpegurl") || contentType.contains("m3u8") || url.contains(".m3u8") {
                    hlsVariant = url
                }
            }

            // Sort high-to-low, while preferring fast-starting <=2.5Mbps AVC stream for SD/default and fallback chain
            mp4Variants.sort { $0.bitrate > $1.bitrate }
            let fastStartMp4 = mp4Variants.first(where: { $0.bitrate > 0 && $0.bitrate <= 2_500_000 })?.url
                ?? mp4Variants.last?.url
            guard let bestMp4 = mp4Variants.first?.url ?? hlsVariant else {
                continue
            }
            let sdMp4 = fastStartMp4 ?? mp4Variants.dropFirst().first?.url ?? bestMp4

            let rawTweetId = (dict["rest_id"] as? String)
                ?? (legacy["id_str"] as? String)
                ?? (media["source_status_id_str"] as? String)
                ?? (media["id_str"] as? String)
                ?? UUID().uuidString

            let mediaFingerprint: String? = (media["media_key"] as? String)
                ?? (media["source_status_id_str"] as? String).map { "xsrc_\($0)" }
                ?? (media["id_str"] as? String).map { "xmed_\($0)" }

            let authorMeta = extractAuthorAndBio(from: dict)
            let author = authorMeta.screenName ?? fallbackAuthor ?? "x_user"
            let authorBio = authorMeta.bio ?? fallbackBio ?? ""
            let isFollowed = authorMeta.isFollowedByViewer ?? fallbackFollowed

            // Strict X Following check: if X reports `following == false` on the author, reject on x_following
            if routeKey == "x_following", isFollowed == false {
                return nil
            }

            let allVariantURLs = mp4Variants.map(\.url) + (hlsVariant.map { [$0] } ?? [])
            let bioTags = PornTagCatalog.extractRecognizedTags(fromQuery: authorBio, categories: GoonedCategory.defaultCategories)
            MediaMetaRegistry.register(
                postId: "x_\(rawTweetId)",
                fingerprint: mediaFingerprint,
                extraVideoURLs: allVariantURLs,
                tags: bioTags,
                creatorName: author,
                followedByViewer: isFollowed
            )
            let rawText = (legacy["full_text"] as? String)
                ?? (details?["full_text"] as? String)
                ?? (dict["full_text"] as? String)
                ?? noteText
                ?? (legacy["text"] as? String)
                ?? (dict["text"] as? String)
                ?? ""
            let cleanTitle = cleanTweetText(rawText)

            let possiblySensitive = (legacy["possibly_sensitive"] as? Bool)
                ?? (dict["possibly_sensitive"] as? Bool)
                ?? (dict["is_nsfw"] as? Bool)
                ?? false
            let warningDict = (media["sensitive_media_warning"] as? [String: Any])
                ?? (media["ext_sensitive_media_warning"] as? [String: Any])
            let hasAdultWarning = (warningDict?["adult_content"] as? Bool == true)
                || (warningDict?["nudity"] as? Bool == true)
            let hasGraphicViolenceOnly = (warningDict?["graphic_violence"] as? Bool == true) && !hasAdultWarning

            guard AdultContentClassifier.isEligibleXTweet(
                text: cleanTitle,
                author: author,
                authorBio: authorBio,
                possiblySensitive: possiblySensitive,
                hasAdultWarning: hasAdultWarning,
                hasGraphicViolenceOnly: hasGraphicViolenceOnly,
                routeKey: routeKey
            ) else {
                continue
            }

            let favCount = (legacy["favorite_count"] as? Int)
                ?? (dict["favorite_count"] as? Int)
                ?? 0
            let durationMs = (videoInfo["duration_millis"] as? Int)
            let durationSec = durationMs.map { Double($0) / 1000.0 }

            var width: Int? = (media["original_img_width"] as? Int)
            var height: Int? = (media["original_img_height"] as? Int)
            if let origInfo = media["original_info"] as? [String: Any] {
                if width == nil { width = origInfo["width"] as? Int }
                if height == nil { height = origInfo["height"] as? Int }
            } else if let sizes = media["sizes"] as? [String: Any],
                      let large = sizes["large"] as? [String: Any] {
                if width == nil { width = large["w"] as? Int }
                if height == nil { height = large["h"] as? Int }
            }

            let poster = (media["media_url_https"] as? String) ?? (media["media_url"] as? String)
            let isoCreated = parseTwitterDate((legacy["created_at"] as? String) ?? (dict["created_at"] as? String))
                ?? parseCreatedAtMs(details?["created_at_ms"] ?? dict["created_at_ms"])
            let permalink = "https://x.com/\(author)/status/\(rawTweetId)"

            return Gif(
                id: "x_\(rawTweetId)",
                title: cleanTitle,
                author: author,
                subreddit: nil,
                upvotes: favCount,
                duration: durationSec,
                width: width,
                height: height,
                mediaType: type == "animated_gif" ? "gif" : "video",
                mediaUrl: bestMp4,
                muxedUrl: sdMp4,
                muxedUrlHd: bestMp4,
                hlsUrl: hlsVariant,
                posterUrl: poster,
                thumbnailUrl: poster,
                sourceUrl: permalink,
                permalink: permalink,
                createdUtc: isoCreated
            )
        }

        return nil
    }

    private static func cleanTweetText(_ text: String) -> String {
        // Strip trailing https://t.co/... links
        let pattern = #"https?://t\.co/[A-Za-z0-9]+"#
        let stripped = text.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        return stripped.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let dateLock = NSLock()
    private static let twitterDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "EEE MMM dd HH:mm:ss Z yyyy"
        return df
    }()
    private static let isoFormatter = ISO8601DateFormatter()

    private static func parseTwitterDate(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        dateLock.lock()
        defer { dateLock.unlock() }
        guard let date = twitterDateFormatter.date(from: raw) else { return nil }
        return isoFormatter.string(from: date)
    }

    private static func parseCreatedAtMs(_ val: Any?) -> String? {
        let ms: Double?
        if let d = val as? Double { ms = d }
        else if let i = val as? Int { ms = Double(i) }
        else if let s = val as? String { ms = Double(s) }
        else { ms = nil }
        guard let ms, ms > 1_000_000_000_000 else { return nil }
        dateLock.lock()
        defer { dateLock.unlock() }
        return isoFormatter.string(from: Date(timeIntervalSince1970: ms / 1000.0))
    }

    static func extractBottomCursor(from data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data, options: []) else {
            return nil
        }
        return findBottomCursor(in: root)
    }

    private static func findBottomCursor(in node: Any) -> String? {
        if let dict = node as? [String: Any] {
            let cursorType = (dict["cursorType"] as? String) ?? (dict["cursor_type"] as? String)
            if cursorType == "Bottom",
               let val = dict["value"] as? String, !val.isEmpty {
                return val
            }
            if let bottom = dict["bottom_cursor"] as? String, !bottom.isEmpty {
                return bottom
            }
            for (_, v) in dict {
                if let found = findBottomCursor(in: v) {
                    return found
                }
            }
        } else if let arr = node as? [Any] {
            for item in arr {
                if let found = findBottomCursor(in: item) {
                    return found
                }
            }
        }
        return nil
    }
}

// MARK: - Window-Attached Authenticated X WebView Engine (`XWebEngine`)

@MainActor
final class XWebEngine: NSObject, ObservableObject, WKScriptMessageHandler, WKNavigationDelegate {
    /// Search / creator profiles / bookmarks / likes lane.
    static let shared = XWebEngine()
    /// Dedicated lane for X Home (For You + Following) so background home loading never kicks a search or profile off the page.
    static let home = XWebEngine()

    static var isRateLimitedNow: Bool { shared.isRateLimited || home.isRateLimited }

    private var webView: WKWebView?
    private var webViewCreationTask: Task<WKWebView, Never>?
    private var activeRouteKey: String = ""
    private var routeBuffers: [String: [Gif]] = [:]
    private var seenIds = Set<String>()
    private var seenIdsByRoute: [String: Set<String>] = [:]
    private var routePayloadCounts: [String: Int] = [:]
    private var searchStageByQuery: [String: Int] = [:]
    private var searchDryByQuery: [String: Int] = [:]
    private var waiters: [(routeKey: String, token: UUID, cont: CheckedContinuation<[Gif], Never>)] = []
    private var pageCounter: Int = 0
    private var dryPayloadCount: Int = 0
    private var adultSupplementIndex: Int = 0
    private var isEngineBusy: Bool = false
    private var lockWaiters: [CheckedContinuation<Void, Never>] = []
    private var pumpTask: Task<Void, Never>?
    private var lastLoadedTab: String = ""
    private var capturedSearchURL: String?
    private var capturedSearchHeaders: [String: String] = [:]
    private var capturedGraphQLOps: [String: (url: String, headers: [String: String])] = [:]
    private var routeCursors: [String: String] = [:]
    private var directDisabledOps = Set<String>()
    private var routeRateLimits: [String: Date] = [:]

    func capturedCursor(for routeKey: String) -> String? {
        routeCursors[routeKey]
    }

    func isRouteRateLimited(_ routeKey: String) -> Bool {
        (routeRateLimits[routeKey] ?? .distantPast) > Date()
    }

    var hasCapturedSearch: Bool { capturedSearchURL != nil }
    var isRateLimited: Bool { isRouteRateLimited("x_foryou") }
    var isCurrentlyBusy: Bool { isEngineBusy }

    private override init() {
        super.init()
    }

    /// Per-route dedupe so revisiting a search or creator never returns an empty feed.
    private func insertSeen(_ key: String, route: String) -> Bool {
        var set = seenIdsByRoute[route] ?? []
        let inserted = set.insert(key).inserted
        seenIdsByRoute[route] = set
        return inserted
    }

    /// Creator profiles and personal bookmarks/likes show every post (even ones already watched in For You).
    /// Searches (`x_search_`) filter out already-watched videos so you don't repeat videos.
    private static func routeAllowsSeen(_ route: String) -> Bool {
        route.hasPrefix("x_user_") || route == "x_bookmarks" || route.hasPrefix("x_likes_")
    }

    private func resolveWaiter(token: UUID) {
        guard let idx = waiters.firstIndex(where: { $0.token == token }) else { return }
        let w = waiters.remove(at: idx)
        let buf = routeBuffers[w.routeKey] ?? []
        routeBuffers[w.routeKey] = []
        w.cont.resume(returning: buf)
    }

    /// Recovers automatically if iOS kills the hidden X WebView process (memory pressure) instead of hanging on "Loading X".
    func webViewWebContentProcessDidTerminate(_ terminatedView: WKWebView) {
        guard terminatedView === webView else { return }
        pumpTask?.cancel()
        pumpTask = nil
        terminatedView.removeFromSuperview()
        webView = nil
        activeRouteKey = ""
        lastLoadedTab = ""
        let pending = waiters
        waiters.removeAll()
        for w in pending {
            let buf = routeBuffers[w.routeKey] ?? []
            routeBuffers[w.routeKey] = []
            w.cont.resume(returning: buf)
        }
    }

    /// Navigates X's own single-page app to a new route without reloading the whole site (~0.3-0.6s vs 2-4s).
    private func softNavigate(_ wv: WKWebView, to url: URL) async -> Bool {
        guard !wv.isLoading,
              let host = wv.url?.host?.lowercased(),
              host == "x.com" || host.hasSuffix(".x.com") else { return false }
        var path = url.path.isEmpty ? "/" : url.path
        if let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQuery, !q.isEmpty {
            path += "?" + q
        }
        let js = """
        try {
            if (!document.getElementById('react-root')) return false;
            if ((location.pathname + location.search) === p) return false;
            window.history.pushState({}, '', p);
            window.dispatchEvent(new PopStateEvent('popstate', { state: {} }));
            window.scrollTo(0, 0);
            return true;
        } catch (e) { return false; }
        """
        let result = try? await wv.callAsyncJavaScript(js, arguments: ["p": path], in: nil, contentWorld: .page)
        if let b = result as? Bool { return b }
        return (result as? NSNumber)?.boolValue ?? false
    }

    private func acquireLock() async {
        if !isEngineBusy {
            isEngineBusy = true
            return
        }
        await withCheckedContinuation { cont in
            lockWaiters.append(cont)
        }
    }

    private func releaseLock() {
        if !lockWaiters.isEmpty {
            let next = lockWaiters.removeFirst()
            next.resume()
        } else {
            isEngineBusy = false
        }
    }

    func resolveCt0IfNeeded(authToken: String) async -> String {
        let token = authToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return "" }
        guard let url = URL(string: "https://x.com/home") else { return "" }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue(Config.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("auth_token=\(token)", forHTTPHeaderField: "Cookie")

        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            if let http = resp as? HTTPURLResponse {
                var headers: [String: String] = [:]
                for (k, v) in http.allHeaderFields {
                    if let ks = k as? String, let vs = v as? String {
                        headers[ks] = vs
                    }
                }
                let cookies = HTTPCookie.cookies(withResponseHeaderFields: headers, for: url)
                if let ct0Cookie = cookies.first(where: { $0.name == "ct0" }), !ct0Cookie.value.isEmpty {
                    return ct0Cookie.value
                }
                for (k, v) in headers where k.lowercased() == "set-cookie" {
                    if let range = v.range(of: #"ct0=([^;]+)"#, options: .regularExpression) {
                        let pair = String(v[range])
                        return String(pair.dropFirst(4))
                    }
                }
            }
        } catch {}
        return ""
    }

    /// Attaches the WKWebView behind the root window at alpha 0.011 so iOS WebKit never throttles JS/timers/IntersectionObserver.
    private func attachToKeyWindowIfNeeded(_ wv: WKWebView) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let keyWindow = scenes.flatMap(\.windows).first(where: { $0.isKeyWindow }) ?? scenes.flatMap(\.windows).first
        guard let window = keyWindow else { return }
        if wv.superview !== window {
            wv.removeFromSuperview()
            wv.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
            wv.alpha = 0.011
            wv.isUserInteractionEnabled = false
            window.insertSubview(wv, at: 0)
        }
    }

    func ensureWebView() async -> WKWebView {
        if let existing = webView {
            attachToKeyWindowIfNeeded(existing)
            await injectStoredCookies(into: existing.configuration.websiteDataStore.httpCookieStore)
            return existing
        }
        // Prevent two concurrent callers (warm-up + feed fetch) from creating two hidden WebViews
        if let pending = webViewCreationTask {
            return await pending.value
        }
        let task = Task { @MainActor [unowned self] in
            await self.buildWebView()
        }
        webViewCreationTask = task
        let wv = await task.value
        webViewCreationTask = nil
        return wv
    }

    private func buildWebView() async -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = false
        config.mediaTypesRequiringUserActionForPlayback = [.all]

        let hookJS = """
        (function() {
            if (window.__goonedXHooked) return;
            window.__goonedXHooked = true;

            try {
                HTMLMediaElement.prototype.play = function() {
                    try { this.muted = true; this.pause(); } catch (e) {}
                    return Promise.resolve();
                };
            } catch (e) {}

            function shouldCapture(url) {
                if (!url) return false;
                if (url.indexOf('/graphql') !== -1) {
                    return url.indexOf('Timeline') !== -1 ||
                           url.indexOf('Search') !== -1 ||
                           url.indexOf('Bookmarks') !== -1 ||
                           url.indexOf('UserMedia') !== -1 ||
                           url.indexOf('UserTweets') !== -1 ||
                           url.indexOf('Likes') !== -1;
                }
                return url.indexOf('adaptive.json') !== -1 ||
                       url.indexOf('settings.json') !== -1;
            }

            const origFetch = window.fetch;
            window.fetch = async function(...args) {
                const req = args[0];
                const url = (typeof req === 'string') ? req : (req && req.url ? req.url : '');
                try {
                    if (url && url.indexOf('/graphql/') !== -1 && window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.xBridge) {
                        const ops = ['HomeTimeline', 'HomeLatestTimeline', 'SearchTimeline', 'UserMedia', 'Bookmarks'];
                        let matchedOp = null;
                        for (let i = 0; i < ops.length; i++) {
                            if (url.indexOf('/' + ops[i]) !== -1) { matchedOp = ops[i]; break; }
                        }
                        if (matchedOp) {
                            const init = args[1] || {};
                            const hdrs = {};
                            const src = (req && req.headers) ? req.headers : init.headers;
                            if (src && typeof src.forEach === 'function') {
                                src.forEach(function(v, k) { hdrs[k] = v; });
                            } else if (src && typeof src === 'object') {
                                Object.keys(src).forEach(function(k) { hdrs[k] = src[k]; });
                            }
                            window.webkit.messageHandlers.xBridge.postMessage({ type: 'graphqlOp', op: matchedOp, url: url, headers: hdrs });
                        }
                    }
                } catch (e) {}
                const resp = await origFetch.apply(this, args);
                try {
                    if (shouldCapture(url)) {
                        const clone = resp.clone();
                        clone.text().then(function(body) {
                            if (body && body.length > 10 && window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.xBridge) {
                                window.webkit.messageHandlers.xBridge.postMessage({ type: 'payload', url: url, pageUrl: location.href, body: body, status: resp.status });
                            }
                        }).catch(function(){});
                    }
                } catch (e) {}
                return resp;
            };

            const origOpen = XMLHttpRequest.prototype.open;
            const origSend = XMLHttpRequest.prototype.send;
            XMLHttpRequest.prototype.open = function(method, url) {
                this.__goonedUrl = url;
                return origOpen.apply(this, arguments);
            };
            XMLHttpRequest.prototype.send = function() {
                const xhr = this;
                xhr.addEventListener('load', function() {
                    try {
                        const url = xhr.__goonedUrl || '';
                        if (shouldCapture(url) && xhr.responseText && xhr.responseText.length > 10) {
                            if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.xBridge) {
                                window.webkit.messageHandlers.xBridge.postMessage({ type: 'payload', url: url, pageUrl: location.href, body: xhr.responseText, status: xhr.status });
                            }
                        }
                    } catch (e) {}
                });
                return origSend.apply(this, arguments);
            };

            let foundSN = false;
            function scanPageMeta() {
                try {
                    if (!foundSN && window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.xBridge) {
                        const html = document.documentElement ? document.documentElement.innerHTML : '';
                        const m = html.match(/"screen_name":"([A-Za-z0-9_]{1,20})"/);
                        if (m && m[1]) {
                            foundSN = true;
                            window.webkit.messageHandlers.xBridge.postMessage({ type: 'screenName', screenName: m[1] });
                        }
                    }
                    const scripts = document.querySelectorAll('script[type="application/json"]');
                    for (const s of scripts) {
                        if (s.__goonedXScanned) continue;
                        s.__goonedXScanned = true;
                        const text = s.textContent || '';
                        if (text.length > 100 && (text.indexOf('video_info') !== -1 || text.indexOf('media_entities2') !== -1)) {
                            window.webkit.messageHandlers.xBridge.postMessage({ type: 'payload', url: 'ssr_x', body: text });
                        }
                    }
                } catch (e) {}
            }
            document.addEventListener('DOMContentLoaded', scanPageMeta);
            setTimeout(scanPageMeta, 350);
            setTimeout(scanPageMeta, 1800);
        })();
        """

        let userScript = WKUserScript(source: hookJS, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        config.userContentController.addUserScript(userScript)
        config.userContentController.add(self, name: "xBridge")

        // Block heavy images, fonts, and media downloads in the hidden scraper WebView
        let blockRulesJSON = """
        [
          {"trigger":{"url-filter":".*","resource-type":["image","font","media"]},"action":{"type":"block"}}
        ]
        """
        if let ruleList = try? await WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "tinytiny-x-scraper-fast",
            encodedContentRuleList: blockRulesJSON
        ) {
            config.userContentController.add(ruleList)
        }

        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: config)
        wv.customUserAgent = Config.userAgent
        wv.navigationDelegate = self
        attachToKeyWindowIfNeeded(wv)
        await injectStoredCookies(into: config.websiteDataStore.httpCookieStore)
        self.webView = wv
        return wv
    }

    private func injectStoredCookies(into cookieStore: WKHTTPCookieStore) async {
        let session = UserStore.shared.data.xSession
        guard session.isConnected else { return }

        let existing = await cookieStore.allCookies()
        let hasLiveAuth = existing.contains { ($0.domain.contains("x.com") || $0.domain.contains("twitter.com")) && $0.name == "auth_token" && $0.value == session.authToken }
        if hasLiveAuth { return }

        let domains = [".x.com", ".twitter.com"]
        for domain in domains {
            if let authCookie = HTTPCookie(properties: [
                .domain: domain,
                .path: "/",
                .name: "auth_token",
                .value: session.authToken,
                .secure: "TRUE",
                .expires: Date(timeIntervalSinceNow: 31_536_000)
            ]) {
                await cookieStore.setCookie(authCookie)
            }
            if let ct0Cookie = HTTPCookie(properties: [
                .domain: domain,
                .path: "/",
                .name: "ct0",
                .value: session.ct0,
                .secure: "TRUE",
                .expires: Date(timeIntervalSinceNow: 31_536_000)
            ]) {
                await cookieStore.setCookie(ct0Cookie)
            }
        }
    }

    func warmUp() async {
        // VPS handles X feeds directly — avoid eagerly spinning up a hidden WKWebView on cold launch.
    }

    /// Hydrates the search/profile lane once so the first search can use instant in-app navigation.
    func warmUpSearchLane() async {
        guard UserStore.shared.data.xSession.isConnected else { return }
        let wv = await ensureWebView()
        guard wv.url == nil || wv.url?.absoluteString == "about:blank" else { return }
        if let url = URL(string: "https://x.com/explore") {
            wv.load(URLRequest(url: url))
        }
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any],
              let type = body["type"] as? String else { return }

        if type == "screenName", let sn = body["screenName"] as? String, !sn.isEmpty {
            if UserStore.shared.data.xSession.screenName.isEmpty {
                UserStore.shared.data.xSession.screenName = sn
            }
            return
        }

        if type == "graphqlOp",
           let op = body["op"] as? String,
           let url = body["url"] as? String {
            let hdrs = (body["headers"] as? [String: String]) ?? [:]
            let opKey = (op == "UserMedia" && !activeRouteKey.isEmpty) ? "UserMedia:\(activeRouteKey)" : op
            capturedGraphQLOps[opKey] = (url: url, headers: hdrs)
            if op == "SearchTimeline" {
                capturedSearchURL = url
                capturedSearchHeaders = hdrs
            }
            return
        }

        guard type == "payload",
              let url = body["url"] as? String,
              let jsonText = body["body"] as? String,
              let data = jsonText.data(using: .utf8) else { return }

        let routeAtCapture = activeRouteKey
        guard !routeAtCapture.isEmpty else { return }
        let pageUrl = (body["pageUrl"] as? String ?? "").lowercased()
        let status = (body["status"] as? Int) ?? (body["status"] as? NSNumber)?.intValue ?? 200

        // X rate limit: cool down only this route, release anyone waiting on it, and let other routes keep working
        if status == 429 || (status >= 400 && jsonText.contains("\"code\":88")) {
            routeRateLimits[routeAtCapture] = Date().addingTimeInterval(45)
            for w in waiters where w.routeKey == routeAtCapture {
                resolveWaiter(token: w.token)
            }
            return
        }
        if status >= 400 { return }

        // Strict route isolation before dispatching off-main parse
        if routeAtCapture == "x_following" {
            let isForYouTimeline = (url.contains("HomeTimeline") && !url.contains("HomeLatestTimeline")) || url == "ssr_x"
            let isSearchResult = url.contains("SearchTimeline") || pageUrl.contains("/search") || url.contains("adaptive.json")
            if isForYouTimeline || isSearchResult {
                return
            }
        } else if routeAtCapture == "x_foryou" && url.contains("HomeLatestTimeline") {
            return
        } else if routeAtCapture == "x_bookmarks" && !url.contains("Bookmarks") && !pageUrl.contains("/bookmarks") && url != "ssr_x" {
            return
        } else if routeAtCapture.hasPrefix("x_search_") && !(url.contains("SearchTimeline") || url.contains("adaptive.json") || url == "ssr_x") {
            return
        } else if routeAtCapture.hasPrefix("x_user_") && !(url.contains("UserMedia") || url.contains("UserTweets") || url.contains("UserVideo") || url == "ssr_x") {
            return
        }
        routePayloadCounts[routeAtCapture, default: 0] += 1
        let allowSeen = Self.routeAllowsSeen(routeAtCapture)

        let blockedSnapshot = Set(UserStore.shared.data.algorithm.blockedTags + SmartTasteEngine.shared.state.suppressedTags)
        let followedXSnapshot = Set(UserStore.shared.data.followedXUsers.map { $0.lowercased() })
        let needScreenName = UserStore.shared.data.xSession.screenName.isEmpty

        Task.detached(priority: .userInitiated) { [weak self] in
            let sn = needScreenName ? XTweetParser.parseScreenName(from: data) : nil
            let extractedCursor = XTweetParser.extractBottomCursor(from: data)
            let tweets = XTweetParser.parseTweets(from: data, routeKey: routeAtCapture)
            let filteredPre = tweets.filter { post in
                if !allowSeen && !blockedSnapshot.isEmpty {
                    let tLower = (post.title ?? "").lowercased()
                    if blockedSnapshot.contains(where: { !$0.isEmpty && tLower.contains($0.lowercased()) }) {
                        return false
                    }
                }
                if routeAtCapture == "x_following" {
                    let author = post.author ?? ""
                    let viewerFollows = MediaMetaRegistry.isFollowedByViewer(postId: post.id, author: author)
                    if viewerFollows == false && !followedXSnapshot.contains(author.lowercased()) {
                        return false
                    }
                }
                return true
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                if let extractedCursor, !extractedCursor.isEmpty {
                    self.routeCursors[routeAtCapture] = "cursor:\(extractedCursor)"
                }
                if let sn, !sn.isEmpty, UserStore.shared.data.xSession.screenName.isEmpty {
                    UserStore.shared.data.xSession.screenName = sn
                }
                let store = UserStore.shared
                let fresh = filteredPre.filter { post in
                    guard allowSeen || (!store.isSeen(post) && !store.isBlockedByAlgorithm(post)) else { return false }
                    return self.insertSeen(post.canonicalDedupeKey, route: routeAtCapture)
                }
                if !fresh.isEmpty {
                    self.dryPayloadCount = 0
                    var buf = self.routeBuffers[routeAtCapture] ?? []
                    buf.append(contentsOf: fresh)
                    self.routeBuffers[routeAtCapture] = buf
                    self.flushWaitersIfNeeded(for: routeAtCapture)
                    if buf.count < 24, let wv = self.webView, self.activeRouteKey == routeAtCapture {
                        self.scheduleBackgroundPump(for: routeAtCapture, wv: wv)
                    }
                    return
                }

                guard self.activeRouteKey == routeAtCapture else { return }
                let isTimelinePayload = url.contains("Timeline") || url.contains("Search") || url.contains("Bookmarks") || url.contains("likes") || url.contains("Likes") || url.contains("UserVideo") || url.contains("UserMedia") || jsonText.contains("media_entities2") || jsonText.contains("video_info")
                guard isTimelinePayload else { return }

                self.dryPayloadCount += 1
                let bufCount = self.routeBuffers[routeAtCapture]?.count ?? 0
                let shouldSupplement = (routeAtCapture == "x_foryou")
                if shouldSupplement && bufCount == 0 && self.dryPayloadCount >= 1,
                   let wv = self.webView,
                   let supURL = self.nextAdultSupplementURL() {
                    if self.dryPayloadCount >= 2 {
                        wv.load(URLRequest(url: supURL))
                    } else {
                        Task { @MainActor [weak self] in
                            _ = try? await wv.evaluateJavaScript(Self.scrollAdvanceJS)
                            try? await Task.sleep(nanoseconds: 1_100_000_000)
                            guard let self,
                                  self.activeRouteKey == "x_foryou",
                                  !self.waiters.filter({ $0.routeKey == self.activeRouteKey }).isEmpty,
                                  (self.routeBuffers[self.activeRouteKey]?.isEmpty ?? true),
                                  let nextSup = self.nextAdultSupplementURL() else { return }
                            wv.load(URLRequest(url: nextSup))
                        }
                    }
                }
            }
        }
    }

    func nextAdultSupplementURL() -> URL? {
        let topTags = UserStore.shared.data.algorithm.tagWeights
            .filter { $0.value > 0 }
            .sorted { $0.value > $1.value }
            .prefix(4)
            .map(\.key)
        let blocked = Set(
            UserStore.shared.data.algorithm.blockedTags.map { $0.lowercased() }
            + SmartTasteEngine.shared.state.suppressedTags.map { $0.lowercased() }
        )
        let exclusions = blocked.prefix(4).map { "-\($0)" }.joined(separator: " ")
        var queries = topTags.filter { !blocked.contains($0.lowercased()) }.map { "nsfw \($0) \(exclusions) filter:videos" }
        queries.append(contentsOf: [
            "nsfw \(exclusions) filter:videos",
            "porn \(exclusions) filter:videos",
            "hentai \(exclusions) filter:videos",
            "nsfw gif \(exclusions) filter:native_video",
            "onlyfans \(exclusions) filter:videos"
        ])
        let q = queries[adultSupplementIndex % queries.count]
        adultSupplementIndex += 1
        let tab = (adultSupplementIndex % 2 == 0) ? "top" : "live"
        guard let encoded = q.addingPercentEncoding(withAllowedCharacters: CharacterSet.urlQueryAllowed) else {
            return nil
        }
        return URL(string: "https://x.com/search?q=\(encoded)&src=typed_query&f=\(tab)")
    }

    private func flushWaitersIfNeeded(for routeKey: String) {
        let buf = routeBuffers[routeKey] ?? []
        guard !buf.isEmpty else { return }
        let matching = waiters.filter { $0.routeKey == routeKey }
        guard !matching.isEmpty else { return }
        waiters.removeAll { $0.routeKey == routeKey }
        routeBuffers[routeKey] = []
        for w in matching {
            w.cont.resume(returning: buf)
        }
    }

    private static let scrollAdvanceJS = """
    (function() {
        try {
            // Auto-dismiss X NSFW profile warning ("Yes, view profile") or "Show more" gates
            const btns = document.querySelectorAll('[data-testid="empty_state_button_text"], [role="button"], button');
            for (let i = 0; i < btns.length; i++) {
                const txt = (btns[i].innerText || '').trim().toLowerCase();
                if (txt === 'yes, view profile' || txt === 'view profile' || txt === 'show' || txt === 'show more') {
                    btns[i].click();
                }
            }
            function nudgeBottom() {
                try {
                    const maxH = Math.max(
                        document.documentElement ? document.documentElement.scrollHeight : 0,
                        document.body ? document.body.scrollHeight : 0
                    );
                    window.scrollBy(0, 2600);
                    if (maxH > 0) {
                        window.scrollTo(0, maxH);
                    }
                    if (document.scrollingElement) {
                        document.scrollingElement.scrollTop = document.scrollingElement.scrollHeight;
                    }
                    const els = document.querySelectorAll('div, main, section');
                    for (let i = 0; i < els.length; i++) {
                        const el = els[i];
                        if (el.scrollHeight > el.clientHeight + 120) {
                            const st = getComputedStyle(el);
                            if (st.overflowY === 'auto' || st.overflowY === 'scroll') {
                                el.scrollTop = el.scrollHeight;
                            }
                        }
                    }
                    window.dispatchEvent(new Event('scroll'));
                    window.dispatchEvent(new WheelEvent('wheel', { deltaY: 900, bubbles: true }));
                } catch (e) {}
            }
            nudgeBottom();
            setTimeout(nudgeBottom, 250);
        } catch (e) {}
    })();
    """

    private func scheduleBackgroundPump(for routeKey: String, wv: WKWebView) {
        // Only Home timelines pre-scroll in the background. Search/creator pages paginate on demand
        // so they don't burn through X's search rate limit in the background.
        guard routeKey == "x_foryou" || routeKey == "x_following" else { return }
        guard pumpTask == nil || pumpTask?.isCancelled == true else { return }
        pumpTask = Task { @MainActor [weak self] in
            defer { self?.pumpTask = nil }
            for _ in 0..<3 {
                try? await Task.sleep(nanoseconds: 700_000_000)
                guard let self,
                      !Task.isCancelled,
                      self.activeRouteKey == routeKey,
                      (self.routeBuffers[routeKey]?.count ?? 0) < 16 else { return }
                _ = try? await wv.evaluateJavaScript(Self.scrollAdvanceJS)
            }
        }
    }

    private static func selectHomeTabJS(_ tabLabel: String) -> String {
        let escaped = tabLabel.replacingOccurrences(of: "'", with: "\\'")
        return """
        (function() {
            let tries = 0;
            const iv = setInterval(function() {
                tries++;
                const tabs = Array.from(document.querySelectorAll('[role="tab"]'));
                const target = tabs.find(el => (el.innerText || '').trim().toLowerCase() === '\(escaped)'.toLowerCase());
                if (target) {
                    if (target.getAttribute('aria-selected') !== 'true') {
                        target.click();
                    }
                    clearInterval(iv);
                } else if (tries > 24) {
                    clearInterval(iv);
                }
            }, 180);
        })();
        """
    }

    func fetchFeed(
        routeKey: String,
        targetURL: URL,
        homeTabLabel: String? = nil,
        isRefresh: Bool
    ) async -> GoonedFeedResponse {
        guard UserStore.shared.data.xSession.isConnected else {
            return GoonedFeedResponse(posts: [], after: nil)
        }
        if isRouteRateLimited(routeKey) {
            let buffered = routeBuffers[routeKey] ?? []
            routeBuffers[routeKey] = []
            return GoonedFeedResponse(posts: buffered, after: nil)
        }

        if isRefresh {
            seenIdsByRoute[routeKey] = []
            if routeKey.hasPrefix("x_user_") {
                let staleTokens = waiters
                    .filter { $0.routeKey.hasPrefix("x_user_") && $0.routeKey != routeKey }
                    .map(\.token)
                for token in staleTokens {
                    resolveWaiter(token: token)
                }
                routeCursors.removeValue(forKey: routeKey)
                directDisabledOps.remove("UserMedia:\(routeKey)")
            }
        }

        if !isRefresh, let existing = routeBuffers[routeKey], !existing.isEmpty {
            routeBuffers[routeKey] = []
            activeRouteKey = routeKey
            pageCounter += 1
            if let wv = webView {
                scheduleBackgroundPump(for: routeKey, wv: wv)
            }
            return GoonedFeedResponse(posts: existing, after: "xpage_\(pageCounter)")
        }

        await acquireLock()
        defer { releaseLock() }

        if !isRefresh, let existing = routeBuffers[routeKey], !existing.isEmpty {
            routeBuffers[routeKey] = []
            activeRouteKey = routeKey
            pageCounter += 1
            if let wv = webView {
                scheduleBackgroundPump(for: routeKey, wv: wv)
            }
            return GoonedFeedResponse(posts: existing, after: "xpage_\(pageCounter)")
        }

        let wv = await ensureWebView()
        var didLoadNewURL = false
        var usedSoftNav = false
        let beforePayloadCount = routePayloadCounts[routeKey, default: 0]

        if isRefresh || activeRouteKey != routeKey {
            pumpTask?.cancel()
            pumpTask = nil
            activeRouteKey = routeKey
            if isRefresh {
                routeBuffers[routeKey] = []
            }
            dryPayloadCount = 0
            pageCounter = 0

            let onHomeAlready = wv.url?.path == "/home"
            if let homeTabLabel, onHomeAlready, lastLoadedTab != homeTabLabel {
                lastLoadedTab = homeTabLabel
                _ = try? await wv.evaluateJavaScript(Self.selectHomeTabJS(homeTabLabel))
            } else if homeTabLabel == nil, !routeKey.hasPrefix("x_user_"), await softNavigate(wv, to: targetURL) {
                lastLoadedTab = ""
                usedSoftNav = true
            } else {
                let alreadyLoadingSameHome = onHomeAlready && homeTabLabel != nil && !isRefresh
                if !alreadyLoadingSameHome {
                    lastLoadedTab = homeTabLabel ?? ""
                    wv.load(URLRequest(url: targetURL))
                    didLoadNewURL = true
                }
                if let homeTabLabel {
                    _ = try? await wv.evaluateJavaScript(Self.selectHomeTabJS(homeTabLabel))
                }
            }
        } else {
            _ = try? await wv.evaluateJavaScript(Self.scrollAdvanceJS)
        }

        let isProfileRoute = routeKey.hasPrefix("x_user_")
        let nudgeDelayNs: UInt64 = didLoadNewURL ? 550_000_000 : (usedSoftNav ? 420_000_000 : 280_000_000)
        let maxRemainingNs: UInt64 = isProfileRoute
            ? (didLoadNewURL ? 2_600_000_000 : (usedSoftNav ? 2_100_000_000 : 1_600_000_000))
            : (didLoadNewURL ? 1_700_000_000 : (usedSoftNav ? 1_100_000_000 : 900_000_000))

        let posts = await withCheckedContinuation { (cont: CheckedContinuation<[Gif], Never>) in
            let token = UUID()
            self.waiters.append((routeKey: routeKey, token: token, cont: cont))
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: nudgeDelayNs)
                guard let self else { return }
                if self.waiters.contains(where: { $0.token == token }) {
                    _ = try? await wv.evaluateJavaScript(Self.scrollAdvanceJS)
                    if let homeTabLabel {
                        _ = try? await wv.evaluateJavaScript(Self.selectHomeTabJS(homeTabLabel))
                    }
                    // If X already delivered a timeline payload for this route that simply had 0 video tweets,
                    // wait briefly for the scroll nudge and then return cleanly instead of hanging.
                    if !isProfileRoute && self.routePayloadCounts[routeKey, default: 0] > beforePayloadCount {
                        try? await Task.sleep(nanoseconds: 450_000_000)
                        self.resolveWaiter(token: token)
                        return
                    }
                }
                try? await Task.sleep(nanoseconds: maxRemainingNs)
                self.resolveWaiter(token: token)
            }
        }

        scheduleBackgroundPump(for: routeKey, wv: wv)
        pageCounter += 1
        if isProfileRoute && posts.isEmpty && dryPayloadCount >= 6 {
            return GoonedFeedResponse(posts: [], after: nil)
        }
        return GoonedFeedResponse(posts: posts, after: "xpage_\(pageCounter)")
    }

    private static func xSearchTarget(baseQuery: String, sort: String, stage: Int) -> (routeKey: String, url: URL) {
        let wantsLive = sort.lowercased() == "new" || sort.lowercased() == "latest"
        let firstTab = wantsLive ? "live" : "top"
        let altTab = wantsLive ? "top" : "live"
        let cleanKey = baseQuery.lowercased()

        let qStr: String
        let tab: String
        switch stage {
        case 0:
            qStr = "\(baseQuery) filter:videos"
            tab = firstTab
        case 1:
            qStr = "\(baseQuery) filter:videos"
            tab = altTab
        case 2:
            qStr = "\(baseQuery) filter:media"
            tab = "media"
        case 3:
            qStr = "\(baseQuery) filter:native_video"
            tab = firstTab
        case 4:
            qStr = "\(baseQuery) nsfw filter:videos"
            tab = altTab
        default:
            // Infinite rolling historical time-windows (`until:YYYY-MM-DD`) so search NEVER runs out of videos!
            let step = stage - 5
            let daysBackList = [14, 35, 75, 130, 210, 320, 460, 640, 860, 1120]
            let daysBack = step < daysBackList.count ? daysBackList[step] : (1120 + (step - daysBackList.count + 1) * 240)
            let cutoffDate = Date().addingTimeInterval(-Double(daysBack) * 86_400)
            let fmt = DateFormatter()
            fmt.dateFormat = "yyyy-MM-dd"
            fmt.timeZone = TimeZone(secondsFromGMT: 0)
            let untilStr = fmt.string(from: cutoffDate)
            qStr = "\(baseQuery) filter:videos until:\(untilStr)"
            tab = (step % 2 == 0) ? "top" : "live"
        }

        let encoded = qStr.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "nsfw"
        let url = URL(string: "https://x.com/search?q=\(encoded)&src=typed_query&f=\(tab)")
            ?? URL(string: "https://x.com/explore")!
        return (routeKey: "x_search_\(cleanKey)_s\(stage)_\(tab)", url: url)
    }

    /// Fast authenticated X Search with infinite multi-stage & historical time-window pagination.
    func searchFast(query: String, sort: String, after: String?) async -> GoonedFeedResponse {
        let session = UserStore.shared.data.xSession
        guard session.isConnected else { return GoonedFeedResponse(posts: [], after: nil) }

        let cleaned = query
            .replacingOccurrences(of: "x:", with: "", options: .caseInsensitive)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let baseQuery = cleaned.isEmpty ? "nsfw" : cleaned
        let qKey = "\(baseQuery.lowercased()):\(sort.lowercased())"

        if after == nil {
            searchStageByQuery[qKey] = 0
            searchDryByQuery[qKey] = 0
        }

        var stage = searchStageByQuery[qKey] ?? 0
        var target = Self.xSearchTarget(baseQuery: baseQuery, sort: sort, stage: stage)
        if isRouteRateLimited(target.routeKey) {
            return GoonedFeedResponse(posts: [], after: nil)
        }
        let isStageStart = (after == nil) || (activeRouteKey != target.routeKey)

        let res = await fetchFeed(
            routeKey: target.routeKey,
            targetURL: target.url,
            isRefresh: isStageStart
        )
        if !res.posts.isEmpty || isRouteRateLimited(target.routeKey) {
            searchDryByQuery[qKey] = 0
            return res
        }

        // Current search tab/window ran dry — advance to the next pivot (capped at stage 8 so empty queries terminate)
        if stage >= 8 {
            return GoonedFeedResponse(posts: [], after: nil)
        }
        let dry = (searchDryByQuery[qKey] ?? 0) + 1
        searchDryByQuery[qKey] = dry
        if dry >= 1 {
            stage += 1
            searchStageByQuery[qKey] = stage
            searchDryByQuery[qKey] = 0
            target = Self.xSearchTarget(baseQuery: baseQuery, sort: sort, stage: stage)
            let nextRes = await fetchFeed(
                routeKey: target.routeKey,
                targetURL: target.url,
                isRefresh: true
            )
            return GoonedFeedResponse(posts: nextRes.posts, after: (nextRes.posts.isEmpty && stage >= 8) ? nil : "xsearch_s\(stage)_\(pageCounter)")
        }

        return GoonedFeedResponse(posts: [], after: "xsearch_s\(stage)_\(pageCounter)")
    }

    /// Executes a captured X GraphQL query directly inside the warmed `x.com` WebView context (~250-450ms, no full page reload).
    func fetchGraphQLDirect(op: String, routeKey: String, count: Int = 40, cursor: String? = nil) async -> GoonedFeedResponse? {
        guard !isRouteRateLimited(routeKey),
              !directDisabledOps.contains(op),
              let template = capturedGraphQLOps[op],
              var comps = URLComponents(string: template.url),
              let wv = webView else { return nil }
        var items = comps.queryItems ?? []
        if let varsItem = items.first(where: { $0.name == "variables" })?.value,
           let varsData = varsItem.data(using: .utf8),
           var varsObj = (try? JSONSerialization.jsonObject(with: varsData)) as? [String: Any] {
            varsObj["count"] = count
            if let cursor, cursor.hasPrefix("cursor:"), !cursor.dropFirst(7).isEmpty {
                varsObj["cursor"] = String(cursor.dropFirst(7))
            } else {
                varsObj.removeValue(forKey: "cursor")
            }
            if let updatedData = try? JSONSerialization.data(withJSONObject: varsObj),
               let updatedStr = String(data: updatedData, encoding: .utf8) {
                items.removeAll { $0.name == "variables" }
                items.append(URLQueryItem(name: "variables", value: updatedStr))
                comps.queryItems = items
            }
        }
        guard let targetURL = comps.url?.absoluteString else { return nil }
        let cleanHeaders = template.headers.filter { key, _ in
            let lower = key.lowercased()
            return lower != "x-client-transaction-id" && lower != "x-xp-forwarded-for"
        }
        let js = """
        const res = await fetch(url, { headers: cleanHeaders, credentials: 'include' });
        if (res.status === 429) return '__RATE_LIMIT__';
        if (!res.ok) return '__ERR__';
        return await res.text();
        """
        guard let rawText = try? await wv.callAsyncJavaScript(
            js,
            arguments: ["url": targetURL, "cleanHeaders": cleanHeaders],
            in: nil,
            contentWorld: .page
        ) as? String else {
            return nil
        }
        if rawText == "__RATE_LIMIT__" {
            routeRateLimits[routeKey] = Date().addingTimeInterval(45)
            return nil
        }
        if rawText == "__ERR__" {
            // X rejected replayed transaction header for this op; disable direct replay so we don't trigger rate limits
            directDisabledOps.insert(op)
            return nil
        }
        guard let data = rawText.data(using: .utf8) else { return nil }

        let parsed = await Task.detached(priority: .userInitiated) {
            XTweetParser.parseTweets(from: data, routeKey: routeKey)
        }.value
        let store = UserStore.shared
        let allowSeen = Self.routeAllowsSeen(routeKey)
        let filtered = parsed.filter {
            (allowSeen || (!store.isSeen($0) && !store.isBlockedByAlgorithm($0)))
            && insertSeen($0.canonicalDedupeKey, route: routeKey)
        }
        let nextCursor = XTweetParser.extractBottomCursor(from: data).map { "cursor:\($0)" }
        if let nextCursor {
            routeCursors[routeKey] = nextCursor
        }
        return filtered.isEmpty ? nil : GoonedFeedResponse(posts: filtered, after: nextCursor)
    }

    /// Fast VPS-accelerated X feed fetch (home, following, bookmarks, search) — zero WebView overhead.
    func fetchFeedViaVPS(
        op: String,
        routeKey: String,
        query: String? = nil,
        product: String = "Top",
        after: String? = nil
    ) async -> GoonedFeedResponse? {
        let session = UserStore.shared.data.xSession
        guard session.isConnected else { return nil }

        let rawCursor: String?
        if let after {
            if after.hasPrefix("cursor:") {
                let stripped = String(after.dropFirst(7))
                rawCursor = stripped.isEmpty ? nil : stripped
            } else if let captured = routeCursors[routeKey], captured.hasPrefix("cursor:") {
                let stripped = String(captured.dropFirst(7))
                rawCursor = stripped.isEmpty ? nil : stripped
            } else {
                return nil
            }
        } else {
            seenIdsByRoute[routeKey] = []
            routeCursors.removeValue(forKey: routeKey)
            rawCursor = nil
        }

        guard let url = URL(string: "\(LicenseManager.defaultServerURL)/v1/feed/x") else { return nil }
        var payload: [String: Any] = [
            "op": op,
            "product": product,
            "authToken": session.authToken,
            "ct0": session.ct0,
            "userId": session.userId,
            "count": 40
        ]
        if let query, !query.isEmpty {
            payload["query"] = query
        }
        if let rawCursor, !rawCursor.isEmpty {
            payload["cursor"] = rawCursor
        }
        guard let bodyData = try? JSONSerialization.data(withJSONObject: payload) else { return nil }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 8
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("FapFeed/2.1.0", forHTTPHeaderField: "User-Agent")
        req.httpBody = bodyData

        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse else {
            return nil
        }
        if http.statusCode == 429 {
            // Do NOT freeze the phone's X engine — seamlessly fall back to residential IP
            return nil
        }
        guard http.statusCode == 200 else { return nil }

        let parsed = await Task.detached(priority: .userInitiated) {
            (
                tweets: XTweetParser.parseTweets(from: data, routeKey: routeKey),
                cursor: XTweetParser.extractBottomCursor(from: data)
            )
        }.value

        let store = UserStore.shared
        let allowSeen = Self.routeAllowsSeen(routeKey)
        let fresh = parsed.tweets.filter { post in
            guard allowSeen || (!store.isSeen(post) && !store.isBlockedByAlgorithm(post)) else { return false }
            return insertSeen(post.canonicalDedupeKey, route: routeKey)
        }
        let nextCursor = parsed.cursor.flatMap { $0.isEmpty ? nil : $0 }
        if let nextCursor {
            routeCursors[routeKey] = "cursor:\(nextCursor)"
        }
        guard !fresh.isEmpty else { return nil }
        return GoonedFeedResponse(posts: fresh, after: nextCursor.map { "cursor:\($0)" })
    }

    /// Fast VPS-accelerated X `@user` media fetch (~300ms, zero WebView overhead).
    func fetchUserMediaViaVPS(username: String, routeKey: String, after: String?) async -> GoonedFeedResponse? {
        let session = UserStore.shared.data.xSession
        guard session.isConnected else { return nil }

        let clean = username
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "@", with: "")
            .replacingOccurrences(of: "x:", with: "")
        guard !clean.isEmpty else { return nil }

        let rawCursor: String?
        if let after {
            if after.hasPrefix("cursor:") {
                let stripped = String(after.dropFirst(7))
                rawCursor = stripped.isEmpty ? nil : stripped
            } else if let captured = routeCursors[routeKey], captured.hasPrefix("cursor:") {
                let stripped = String(captured.dropFirst(7))
                rawCursor = stripped.isEmpty ? nil : stripped
            } else {
                return nil
            }
        } else {
            seenIdsByRoute[routeKey] = []
            routeCursors.removeValue(forKey: routeKey)
            rawCursor = nil
        }

        guard let url = URL(string: "\(LicenseManager.defaultServerURL)/v1/feed/x-user") else { return nil }
        var payload: [String: Any] = [
            "username": clean,
            "authToken": session.authToken,
            "ct0": session.ct0,
            "count": 40
        ]
        if let rawCursor {
            payload["cursor"] = rawCursor
        }
        guard let bodyData = try? JSONSerialization.data(withJSONObject: payload) else { return nil }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 8
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("FapFeed/2.1.0", forHTTPHeaderField: "User-Agent")
        req.httpBody = bodyData

        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse else {
            return nil
        }
        if http.statusCode == 429 {
            // Do NOT freeze the phone's X engine — seamlessly fall back to on-device WebView
            return nil
        }
        guard http.statusCode == 200 else { return nil }

        let parsed = await Task.detached(priority: .userInitiated) {
            (
                tweets: XTweetParser.parseTweets(from: data, routeKey: routeKey),
                cursor: XTweetParser.extractBottomCursor(from: data)
            )
        }.value

        let fresh = parsed.tweets.filter { post in
            insertSeen(post.canonicalDedupeKey, route: routeKey)
        }
        let nextCursor = parsed.cursor.flatMap { $0.isEmpty ? nil : $0 }
        if let nextCursor {
            routeCursors[routeKey] = "cursor:\(nextCursor)"
        }
        if !fresh.isEmpty || (after != nil && nextCursor != nil) {
            return GoonedFeedResponse(posts: fresh, after: nextCursor.map { "cursor:\($0)" })
        }
        return nil
    }

    /// Follows or unfollows an account directly on the user's real X account using authenticated CSRF headers.
    @discardableResult
    func followUser(_ screenName: String, unfollow: Bool) async -> Bool {
        let session = UserStore.shared.data.xSession
        guard session.isConnected else { return false }
        let handle = screenName.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "@", with: "")
        guard !handle.isEmpty else { return false }

        let endpoint = unfollow
            ? "https://x.com/i/api/1.1/friendships/destroy.json"
            : "https://x.com/i/api/1.1/friendships/create.json"
        guard let url = URL(string: endpoint) else { return false }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 10
        req.setValue(Config.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("Bearer AAAAAAAAAAAAAAAAAAAAANRILgAAAAAAnNwIzUejRCOuH5E6I8xnZz4puTs%3D1Zv7ttfk8LF81IUq16cHjhLTvJu4FA33AGWWjCpTnA", forHTTPHeaderField: "Authorization")
        req.setValue(session.ct0, forHTTPHeaderField: "x-csrf-token")
        req.setValue("auth_token=\(session.authToken); ct0=\(session.ct0)", forHTTPHeaderField: "Cookie")
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue("OAuth2Session", forHTTPHeaderField: "x-twitter-auth-type")
        req.setValue("https://x.com/\(handle)", forHTTPHeaderField: "Referer")
        let enc = handle.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? handle
        req.httpBody = "screen_name=\(enc)&follow=true".data(using: .utf8)

        if let (_, resp) = try? await URLSession.shared.data(for: req),
           let code = (resp as? HTTPURLResponse)?.statusCode,
           (200..<300).contains(code) {
            return true
        }
        return false
    }

    func resetSession() async {
        pumpTask?.cancel()
        pumpTask = nil
        activeRouteKey = ""
        lastLoadedTab = ""
        routeBuffers.removeAll()
        seenIds.removeAll()
        seenIdsByRoute.removeAll()
        routePayloadCounts.removeAll()
        directDisabledOps.removeAll()
        routeRateLimits.removeAll()
        dryPayloadCount = 0
        if self === Self.shared {
            await Self.home.resetSession()
        }
        let store = WKWebsiteDataStore.default()
        let cookies = await store.httpCookieStore.allCookies()
        for c in cookies where c.domain.contains("x.com") || c.domain.contains("twitter.com") {
            await store.httpCookieStore.deleteCookie(c)
        }
        webView?.load(URLRequest(url: URL(string: "about:blank")!))
    }
}

// MARK: - High-Level X API Facade (`XAPI`)

@MainActor
enum XAPI {
    private static var tasteRoundRobin: Int = 0
    private static var tasteSearchCursors: [String: String] = [:]

    private static func fetchForYouOnDeviceThenVPS(after: String?) async -> GoonedFeedResponse {
        if let direct = await XWebEngine.home.fetchGraphQLDirect(op: "HomeTimeline", routeKey: "x_foryou", count: 40, cursor: after),
           !direct.posts.isEmpty {
            return direct
        }
        let url = URL(string: "https://x.com/home")!
        let webRes = await XWebEngine.home.fetchFeed(
            routeKey: "x_foryou",
            targetURL: url,
            homeTabLabel: "For you",
            isRefresh: after == nil
        )
        if !webRes.posts.isEmpty {
            return webRes
        }
        if let vps = await XWebEngine.home.fetchFeedViaVPS(op: "home", routeKey: "x_foryou", after: after),
           !vps.posts.isEmpty {
            return vps
        }
        return webRes
    }

    static func forYou(after: String? = nil) async -> GoonedFeedResponse {
        if after == nil {
            tasteSearchCursors.removeAll()
        }
        let store = UserStore.shared
        let activeTags = SmartTasteEngine.shared.activeQueryTags(
            pinned: store.data.algorithm.boostedTags,
            blocked: store.data.algorithm.blockedTags,
            count: 6
        )

        // Blend matching X search videos every 2nd page (`tasteRoundRobin % 2 == 0`) to cut X Search load in half.
        if store.data.settings.algorithmEnabled, !activeTags.isEmpty {
            let shouldBlendSearch = (tasteRoundRobin % 2 == 0)
            let pickKey = activeTags[(tasteRoundRobin / 2) % activeTags.count]
            tasteRoundRobin += 1
            if shouldBlendSearch && !XWebEngine.shared.isCurrentlyBusy {
                let pick = pickKey.replacingOccurrences(of: "_", with: " ")
                let blocked = Set(store.data.algorithm.blockedTags + SmartTasteEngine.shared.state.suppressedTags)
                    .filter { !MediaMetaRegistry.isStopTag($0) }
                    .prefix(3)
                    .map { "-\($0)" }
                    .joined(separator: " ")
                let q = "nsfw \(pick) \(blocked)".trimmingCharacters(in: .whitespaces)
                let tagCursor = tasteSearchCursors[pickKey]

                async let homeTask = fetchForYouOnDeviceThenVPS(after: after)
                async let tagTask = XAPI.search(q, sort: "Top", after: tagCursor)
                let (h, t) = await (homeTask, tagTask)
                if let ta = t.after, !ta.isEmpty {
                    tasteSearchCursors[pickKey] = ta
                }
                if !t.posts.isEmpty {
                    var merged: [Gif] = []
                    var seen = Set<String>()
                    let maxLen = max(h.posts.count, t.posts.count)
                    for i in 0..<maxLen {
                        if i < t.posts.count, seen.insert(t.posts[i].canonicalDedupeKey).inserted {
                            merged.append(t.posts[i])
                        }
                        if i < h.posts.count, seen.insert(h.posts[i].canonicalDedupeKey).inserted {
                            merged.append(h.posts[i])
                        }
                    }
                    return GoonedFeedResponse(posts: merged, after: h.after ?? t.after)
                }
                return h
            }
        }

        return await fetchForYouOnDeviceThenVPS(after: after)
    }

    static func following(after: String? = nil) async -> GoonedFeedResponse {
        if let direct = await XWebEngine.home.fetchGraphQLDirect(op: "HomeLatestTimeline", routeKey: "x_following", count: 40, cursor: after),
           !direct.posts.isEmpty {
            return direct
        }
        let url = URL(string: "https://x.com/home")!
        let webRes = await XWebEngine.home.fetchFeed(
            routeKey: "x_following",
            targetURL: url,
            homeTabLabel: "Following",
            isRefresh: after == nil
        )
        if !webRes.posts.isEmpty {
            return webRes
        }
        if let vps = await XWebEngine.home.fetchFeedViaVPS(op: "following", routeKey: "x_following", after: after),
           !vps.posts.isEmpty {
            return vps
        }
        return webRes
    }

    static func bookmarks(after: String? = nil) async -> GoonedFeedResponse {
        if let direct = await XWebEngine.shared.fetchGraphQLDirect(op: "Bookmarks", routeKey: "x_bookmarks", count: 40, cursor: after),
           !direct.posts.isEmpty {
            return direct
        }
        let url = URL(string: "https://x.com/i/bookmarks")!
        let webRes = await XWebEngine.shared.fetchFeed(
            routeKey: "x_bookmarks",
            targetURL: url,
            isRefresh: after == nil
        )
        if !webRes.posts.isEmpty {
            return webRes
        }
        if let vps = await XWebEngine.shared.fetchFeedViaVPS(op: "bookmarks", routeKey: "x_bookmarks", after: after),
           !vps.posts.isEmpty {
            return vps
        }
        return webRes
    }

    static func likes(after: String? = nil) async -> GoonedFeedResponse {
        let sn = UserStore.shared.data.xSession.screenName.trimmingCharacters(in: .whitespacesAndNewlines)
        let urlString = sn.isEmpty
            ? "https://x.com/i/history/likes"
            : "https://x.com/\(sn)/likes"
        let url = URL(string: urlString) ?? URL(string: "https://x.com/i/history/likes")!
        return await XWebEngine.shared.fetchFeed(
            routeKey: "x_likes_\(sn.isEmpty ? "me" : sn)",
            targetURL: url,
            isRefresh: after == nil
        )
    }

    private static var imageQueryIndex = 0

    static func images(after: String? = nil) async -> GoonedFeedResponse {
        let algo = UserStore.shared.data.algorithm
        let tasteTags = Array(Set(algo.boostedTags + SmartTasteEngine.shared.activeQueryTags(pinned: algo.boostedTags, blocked: algo.blockedTags, count: 6)))
        let blocked = algo.blockedTags.map { $0.lowercased() }.filter { !$0.isEmpty }.prefix(4)
        let exclusions = blocked.map { "-\($0)" }.joined(separator: " ")
        var pool = tasteTags.map { "\($0.replacingOccurrences(of: "_", with: " ")) nsfw" }
        pool.append(contentsOf: ["nsfw", "nudes", "onlyfans nsfw", "porn"])
        let idx = imageQueryIndex
        imageQueryIndex += 1
        let chosen = pool[idx % pool.count]
        let tab = (idx % 2 == 0) ? "top" : "live"
        let query = "\(chosen) \(exclusions) filter:images -filter:videos"
            .replacingOccurrences(of: "  ", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "nsfw%20filter:images"
        let searchURL = URL(string: "https://x.com/search?q=\(encoded)&src=typed_query&f=\(tab)")!
        let homeURL = URL(string: "https://x.com/home")!

        // Combine user's X For You Home photos + algorithm-tuned porn photo search, then rank with SmartTaste
        async let fypResp = XWebEngine.home.fetchFeed(
            routeKey: "x_images",
            targetURL: homeURL,
            homeTabLabel: "For you",
            isRefresh: after == nil
        )
        async let searchResp = XWebEngine.shared.fetchFeed(
            routeKey: "x_images",
            targetURL: searchURL,
            isRefresh: after == nil
        )
        let (fyp, srch) = await (fypResp, searchResp)
        var merged: [Gif] = []
        var seen = Set<String>()
        let maxLen = max(fyp.posts.count, srch.posts.count)
        for i in 0..<maxLen {
            if i < fyp.posts.count, fyp.posts[i].isImage, seen.insert(fyp.posts[i].id).inserted {
                merged.append(fyp.posts[i])
            }
            if i < srch.posts.count, srch.posts[i].isImage, seen.insert(srch.posts[i].id).inserted {
                merged.append(srch.posts[i])
            }
        }
        let ranked = UserStore.shared.rankWithAlgorithm(merged)
        return GoonedFeedResponse(posts: ranked, after: srch.after ?? fyp.after)
    }

    static func search(_ query: String, sort: String = "Top", after: String? = nil) async -> GoonedFeedResponse {
        let onDevice = await XWebEngine.shared.searchFast(query: query, sort: sort, after: after)
        if !onDevice.posts.isEmpty {
            return onDevice
        }
        let cleaned = query
            .replacingOccurrences(of: "x:", with: "", options: .caseInsensitive)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let baseQuery = cleaned.isEmpty ? "nsfw" : cleaned
        let isLatest = sort.lowercased() == "new" || sort.lowercased() == "latest"
        let product = isLatest ? "Latest" : "Top"
        let routeKey = "x_search_\(baseQuery.lowercased())_\(product.lowercased())"
        if let vps = await XWebEngine.shared.fetchFeedViaVPS(
            op: "search",
            routeKey: routeKey,
            query: "\(baseQuery) filter:videos",
            product: product,
            after: after
        ), !vps.posts.isEmpty {
            return vps
        }
        return onDevice
    }

    static func userMedia(_ username: String, after: String? = nil) async -> GoonedFeedResponse {
        let clean = username
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "@", with: "")
            .replacingOccurrences(of: "x:", with: "")
        let routeKey = "x_user_\(clean.lowercased())"
        if let vps = await XWebEngine.shared.fetchUserMediaViaVPS(username: clean, routeKey: routeKey, after: after),
           (!vps.posts.isEmpty || (after != nil && vps.after != nil)) {
            return vps
        }
        if let after {
            let effectiveCursor = after.hasPrefix("cursor:") ? after : XWebEngine.shared.capturedCursor(for: routeKey)
            if let effectiveCursor,
               let direct = await XWebEngine.shared.fetchGraphQLDirect(
                   op: "UserMedia:\(routeKey)",
                   routeKey: routeKey,
                   count: 40,
                   cursor: effectiveCursor
               ) {
                return direct
            }
        }
        let url = URL(string: "https://x.com/\(clean)/media") ?? URL(string: "https://x.com/home")!
        return await XWebEngine.shared.fetchFeed(
            routeKey: routeKey,
            targetURL: url,
            isRefresh: after == nil
        )
    }
}

// MARK: - In-App Personal X Login Sheet (`XLoginSheet`)

struct XLoginSheet: View {
    var onConnected: (() -> Void)? = nil
    @EnvironmentObject var store: UserStore
    @Environment(\.dismiss) private var dismiss

    @State private var statusText = "Sign in to your personal X account"
    @State private var showManualEntry = false
    @State private var manualAuthToken = ""
    @State private var manualCt0 = ""
    @State private var manualHandle = ""
    @State private var webViewRef: WKWebView?

    var body: some View {
        NavigationStack {
            ZStack {
                Color.clear.liquidGlassBackground(tinted: store.data.settings.tintedGlass)

                VStack(spacing: 0) {
                    // Top Bar
                    HStack(spacing: 12) {
                        ZStack {
                            Circle()
                                .fill(Color.black.opacity(0.65))
                                .frame(width: 36, height: 36)
                                .overlay(Circle().stroke(Color.white.opacity(0.25), lineWidth: 1))
                            Text("𝕏")
                                .font(.system(size: 18, weight: .black))
                                .foregroundStyle(.white)
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            Text("Connect Personal X")
                                .font(.system(size: 16, weight: .bold))
                                .foregroundStyle(.white)
                            Text(statusText)
                                .font(.system(size: 12))
                                .foregroundStyle(.white.opacity(0.7))
                                .lineLimit(1)
                        }

                        Spacer()

                        Button {
                            withAnimation { showManualEntry.toggle() }
                        } label: {
                            Image(systemName: "key.fill")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 34, height: 34)
                                .liquidGlassCircle()
                        }

                        Button {
                            Task {
                                if await checkAndCaptureCookies() {
                                    onConnected?()
                                    dismiss()
                                } else {
                                    dismiss()
                                }
                            }
                        } label: {
                            Text("Done")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .liquidGlassCapsule(active: store.data.xSession.isConnected)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)

                    if showManualEntry {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("MANUAL COOKIE LOGIN (OPTIONAL)")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.6))

                            TextField("auth_token cookie", text: $manualAuthToken)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .font(.system(size: 14, design: .monospaced))
                                .padding(10)
                                .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))

                            TextField("ct0 cookie (auto-fetched if blank)", text: $manualCt0)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .font(.system(size: 14, design: .monospaced))
                                .padding(10)
                                .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))

                            TextField("@username (optional)", text: $manualHandle)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .font(.system(size: 14))
                                .padding(10)
                                .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))

                            Button {
                                let auth = manualAuthToken.trimmingCharacters(in: .whitespacesAndNewlines)
                                let rawCt0 = manualCt0.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !auth.isEmpty else { return }
                                Task {
                                    statusText = "Verifying session..."
                                    let resolvedCt0 = rawCt0.isEmpty
                                        ? await XWebEngine.shared.resolveCt0IfNeeded(authToken: auth)
                                        : rawCt0
                                    guard !resolvedCt0.isEmpty else {
                                        statusText = "Could not resolve ct0 — paste both cookies"
                                        return
                                    }
                                    var updated = store.data.xSession
                                    updated.authToken = auth
                                    updated.ct0 = resolvedCt0
                                    updated.screenName = manualHandle.replacingOccurrences(of: "@", with: "")
                                    store.updateXSession(updated)
                                    Task { await XWebEngine.shared.warmUp() }
                                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                                    onConnected?()
                                    dismiss()
                                }
                            } label: {
                                Text("Save Session Cookies")
                                    .font(.system(size: 14, weight: .bold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .liquidGlassCapsule(active: true)
                            }
                        }
                        .foregroundStyle(.white)
                        .padding(14)
                        .liquidGlassCard(cornerRadius: 18)
                        .padding(.horizontal, 14)
                        .padding(.bottom, 8)
                    }

                    // Live X Login WebView
                    XLoginWebViewRepresentable(webViewRef: $webViewRef)
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .padding(.horizontal, 8)
                        .padding(.bottom, 8)
                }
            }
            .task {
                // Poll cookies every 1s so as soon as login finishes, we capture auth_token & ct0 automatically
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    if await checkAndCaptureCookies() {
                        statusText = "Connected! Loading your X feed..."
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                        try? await Task.sleep(nanoseconds: 700_000_000)
                        onConnected?()
                        dismiss()
                        break
                    }
                }
            }
        }
    }

    @MainActor
    private func checkAndCaptureCookies() async -> Bool {
        let cookieStore = WKWebsiteDataStore.default().httpCookieStore
        let cookies = await cookieStore.allCookies()

        var authToken = ""
        var ct0 = ""
        var twid = ""

        for c in cookies where c.domain.contains("x.com") || c.domain.contains("twitter.com") {
            if c.name == "auth_token" && !c.value.isEmpty {
                authToken = c.value
            } else if c.name == "ct0" && !c.value.isEmpty {
                ct0 = c.value
            } else if c.name == "twid" && !c.value.isEmpty {
                twid = c.value.removingPercentEncoding ?? c.value
            }
        }

        guard !authToken.isEmpty, !ct0.isEmpty else {
            return false
        }

        var updated = store.data.xSession
        updated.authToken = authToken
        updated.ct0 = ct0
        if let range = twid.range(of: "u=") {
            updated.userId = String(twid[range.upperBound...])
        }

        // Try to grab @screen_name from the active webView DOM if available
        if let wv = webViewRef, updated.screenName.isEmpty {
            let js = """
            (function() {
                const html = document.documentElement ? document.documentElement.innerHTML : '';
                const m = html.match(/"screen_name":"([A-Za-z0-9_]{1,20})"/);
                return m ? m[1] : '';
            })();
            """
            if let sn = try? await wv.evaluateJavaScript(js) as? String, !sn.isEmpty {
                updated.screenName = sn
            }
        }
        store.updateXSession(updated)

        Task { await XWebEngine.shared.warmUp() }
        return true
    }
}

struct XLoginWebViewRepresentable: UIViewRepresentable {
    @Binding var webViewRef: WKWebView?

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        let wv = WKWebView(frame: .zero, configuration: config)
        wv.customUserAgent = Config.userAgent
        wv.isOpaque = false
        wv.backgroundColor = .black
        wv.uiDelegate = context.coordinator
        wv.navigationDelegate = context.coordinator
        context.coordinator.parentWebView = wv

        let url = URL(string: "https://x.com/i/flow/login")!
        wv.load(URLRequest(url: url))

        DispatchQueue.main.async {
            self.webViewRef = wv
        }
        return wv
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKUIDelegate, WKNavigationDelegate {
        weak var parentWebView: WKWebView?
        private var popupWebView: WKWebView?
        private var closeButton: UIButton?

        /// Supports Google & Apple OAuth popups (`window.open` / `target="_blank"`) while preserving `window.opener`.
        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if navigationAction.targetFrame == nil {
                let popup = WKWebView(frame: webView.bounds, configuration: configuration)
                popup.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                popup.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.6 Safari/605.1.15"
                popup.uiDelegate = self
                popup.navigationDelegate = self
                popup.backgroundColor = .systemBackground
                webView.addSubview(popup)

                let closeBtn = UIButton(type: .system)
                closeBtn.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
                closeBtn.tintColor = .white
                closeBtn.backgroundColor = UIColor.black.withAlphaComponent(0.6)
                closeBtn.layer.cornerRadius = 16
                closeBtn.frame = CGRect(x: webView.bounds.width - 46, y: 12, width: 32, height: 32)
                closeBtn.autoresizingMask = [.flexibleLeftMargin, .flexibleBottomMargin]
                closeBtn.addTarget(self, action: #selector(dismissPopup), for: .touchUpInside)
                webView.addSubview(closeBtn)

                self.popupWebView?.removeFromSuperview()
                self.closeButton?.removeFromSuperview()
                self.popupWebView = popup
                self.closeButton = closeBtn
                return popup
            }
            return nil
        }

        func webViewDidClose(_ webView: WKWebView) {
            if webView === popupWebView {
                dismissPopup()
            }
        }

        @objc private func dismissPopup() {
            popupWebView?.removeFromSuperview()
            popupWebView = nil
            closeButton?.removeFromSuperview()
            closeButton = nil
        }
    }
}
