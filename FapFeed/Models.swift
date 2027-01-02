import Foundation
import Network

enum Config {
    static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
    static let goonedBase = "https://api.gooned.app"
    static let onlyHavenBase = "https://cum.st/api/v1"
    static let origin = "https://gooned.app"
    static let referer = "https://gooned.app/"
}

/// Thread-safe mirror of media routing preferences (Privacy IP-Masking Proxy & Data-Saver 720p).
final class MediaRoutingPrefs: @unchecked Sendable {
    static let shared = MediaRoutingPrefs()

    private let lock = NSLock()
    private let pathMonitor = NWPathMonitor()
    private let monitorQueue = DispatchQueue(label: "tinytiny.media.netmonitor", qos: .utility)
    private var _privacyMediaProxy: Bool = false
    private var _dataSaverStream: Bool = false
    private var _autoDataSaverOnCellular: Bool = false
    private var _isOnCellular: Bool = false

    private init() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let cellular = path.usesInterfaceType(.cellular)
            self.lock.lock()
            self._isOnCellular = cellular
            self.lock.unlock()
        }
        pathMonitor.start(queue: monitorQueue)
    }

    var privacyMediaProxy: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _privacyMediaProxy
    }

    var dataSaverStream: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _dataSaverStream
    }

    var autoDataSaverOnCellular: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _autoDataSaverOnCellular
    }

    var isOnCellular: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isOnCellular
    }

    func update(privacyMediaProxy: Bool, dataSaverStream: Bool, autoDataSaverOnCellular: Bool = false) {
        lock.lock()
        _privacyMediaProxy = privacyMediaProxy
        _dataSaverStream = dataSaverStream
        _autoDataSaverOnCellular = autoDataSaverOnCellular
        lock.unlock()
    }

    static func webmToMP4URLString(_ rawURL: String) -> String {
        let base = LicenseManager.defaultServerURL
        if rawURL.hasPrefix(base) { return rawURL }
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?#")
        guard let encoded = rawURL.addingPercentEncoding(withAllowedCharacters: allowed) else { return rawURL }
        return "\(base)/v1/media/webm2mp4?url=\(encoded)"
    }

    static func routeVideoURL(_ url: URL) -> URL {
        if url.isFileURL { return url }
        let raw = url.absoluteString
        let base = LicenseManager.defaultServerURL
        if raw.hasPrefix(base) { return url }
        guard raw.hasPrefix("http://") || raw.hasPrefix("https://") else { return url }

        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?#")
        guard let encoded = raw.addingPercentEncoding(withAllowedCharacters: allowed) else { return url }

        let lowerRaw = raw.lowercased()
        let lowerNoQuery = lowerRaw.split(separator: "?").first.map(String.init) ?? lowerRaw
        let ext = url.pathExtension.lowercased()

        // 1. iOS AVPlayer has no WebM decoder — always transcode .webm via VPS /v1/media/webm2mp4
        if ext == "webm" || lowerNoQuery.hasSuffix(".webm") {
            return URL(string: "\(base)/v1/media/webm2mp4?url=\(encoded)") ?? url
        }

        // 2. AVURLAsset strips Cookie headers in AVURLAssetHTTPHeaderFieldsKey — route downloads.fanbox.cc
        // through our VPS proxy (which forwards X-Upstream-Cookie: FANBOXSESSID=...)
        let host = url.host?.lowercased() ?? ""
        if (host.contains("downloads.fanbox.cc") || host.contains("fanbox.cc")),
           !PixivSessionCache.fanboxSessId.isEmpty {
            return URL(string: "\(base)/v1/media/proxy?url=\(encoded)") ?? url
        }

        let prefs = shared
        let useDataSaver = prefs.dataSaverStream || (prefs.autoDataSaverOnCellular && prefs.isOnCellular)
        let usePrivacyProxy = prefs.privacyMediaProxy
        guard useDataSaver || usePrivacyProxy else { return url }

        let isStreamPlaylist = ext == "m3u8" || lowerRaw.contains(".m3u8")
        if useDataSaver && !isStreamPlaylist && (ext == "mp4" || ext.isEmpty || lowerRaw.contains("/get_file/") || lowerRaw.contains("eporner.com")) {
            return URL(string: "\(base)/v1/media/faststart?quality=720&url=\(encoded)") ?? url
        }
        if usePrivacyProxy {
            return URL(string: "\(base)/v1/media/proxy?url=\(encoded)") ?? url
        }
        return url
    }

    static func routeImageURL(_ url: URL) -> URL {
        if url.isFileURL { return url }
        let raw = url.absoluteString
        let base = LicenseManager.defaultServerURL
        if raw.hasPrefix(base) { return url }
        guard raw.hasPrefix("http://") || raw.hasPrefix("https://") else { return url }
        guard shared.privacyMediaProxy else { return url }

        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?#")
        guard let encoded = raw.addingPercentEncoding(withAllowedCharacters: allowed) else { return url }
        return URL(string: "\(base)/v1/media/proxy?url=\(encoded)") ?? url
    }
}

struct Lossy<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

/// Unified post model supporting `api.gooned.app`, Personal X.com, Rule34.xxx, Pixiv, and Offline Vault.
struct Gif: Codable, Identifiable, Hashable, Sendable {
    let id: String
    var title: String?
    var author: String?
    var subreddit: String?
    var upvotes: Int?
    var duration: Double?
    var width: Int?
    var height: Int?
    var mediaType: String? // "embed", "video", "gif", "image"
    var mediaUrl: String?
    var muxedUrl: String?
    var muxedUrlHd: String?
    var hlsUrl: String?
    var posterUrl: String?
    var thumbnailUrl: String?
    var sourceUrl: String?
    var permalink: String?
    var createdUtc: String?
    var clipVec: String? = nil
    var dhash: String? = nil
    var styleTags: [String]? = nil
    var retrievalChannel: String? = nil

    static func == (a: Gif, b: Gif) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }

    /// Stable, query-stripped identifier so repeating posts across rotating CDN tokens
    /// or cross-posted URLs are always deduplicated.
    var canonicalDedupeKey: String {
        if isPixivPost {
            return "pixiv_\(id.lowercased())"
        }
        let media = muxedUrlHd ?? muxedUrl ?? mediaUrl ?? posterUrl
        if let extraKey = MediaMetaRegistry.canonicalMediaFingerprint(for: self) {
            return extraKey
        }
        if let media, let u = URL(string: media) {
            let normalized = Self.normalizedMediaDedupeKey(for: u)
            if !normalized.isEmpty {
                return normalized
            }
        }
        if let poster = posterUrl ?? thumbnailUrl, let u = URL(string: poster) {
            let normalized = Self.normalizedMediaDedupeKey(for: u)
            if !normalized.isEmpty {
                return normalized
            }
        }
        return id.lowercased()
    }

    private static func normalizedMediaDedupeKey(for url: URL, depth: Int = 0) -> String {
        guard depth < 3, let host = url.host else { return "" }
        let lowerHost = host.lowercased()
        let lowerPath = url.path.lowercased()
        let cleanPath = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !cleanPath.isEmpty else { return "" }

        // Unwrap Pixiv ugoira proxy endpoint by its numeric ?id= parameter
        if lowerPath.hasSuffix("/v1/pixiv/ugoira") {
            if let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
               let idVal = comps.queryItems?.first(where: { $0.name == "id" })?.value,
               !idVal.isEmpty {
                return "pixiv_ugoira_\(idVal.lowercased())"
            }
            return ""
        }

        // Unwrap Worker media proxy, faststart, webm2mp4, and reddit-mux endpoints
        if lowerPath.hasSuffix("/v1/media/proxy")
            || lowerPath.hasSuffix("/v1/media/faststart")
            || lowerPath.hasSuffix("/v1/media/webm2mp4")
            || lowerPath.hasSuffix("/v1/media/reddit-mux") {
            if let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
               let innerRaw = comps.queryItems?.first(where: { $0.name == "url" || $0.name == "video" })?.value,
               let innerURL = URL(string: innerRaw) {
                let innerKey = normalizedMediaDedupeKey(for: innerURL, depth: depth + 1)
                if !innerKey.isEmpty { return innerKey }
            }
            return ""
        }

        // Twitter/X CDN: group all bitrates/codecs/thumbnails sharing the same numeric asset ID
        if lowerHost.contains("twimg.com") {
            let parts = cleanPath.split(separator: "/").map(String.init)
            if let tagIdx = parts.firstIndex(where: {
                $0 == "ext_tw_video" || $0 == "ext_tw_video_thumb"
                || $0 == "amplify_video" || $0 == "amplify_video_thumb"
                || $0 == "tweet_video" || $0 == "tweet_video_thumb"
            }), tagIdx + 1 < parts.count {
                return "twvid_\(parts[tagIdx + 1])"
            }
        }

        // Reddit v.redd.it: group all DASH bitrates under the clip ID
        if lowerHost.contains("v.redd.it") {
            if let firstSeg = cleanPath.split(separator: "/").first, !firstSeg.isEmpty {
                return "vredd_\(firstSeg.lowercased())"
            }
        }

        // RedGifs: strip quality suffixes (-mobile, -silent, -large) and subdomains
        if lowerHost.contains("redgifs.com") {
            let last = (cleanPath as NSString).lastPathComponent.lowercased()
            let base = (last as NSString).deletingPathExtension
                .replacingOccurrences(of: "-mobile", with: "")
                .replacingOccurrences(of: "-silent", with: "")
                .replacingOccurrences(of: "-large", with: "")
            if !base.isEmpty {
                return "redgifs_\(base)"
            }
        }

        let noExt = (cleanPath as NSString).deletingPathExtension.lowercased()
        return "media_\(lowerHost)/\(noExt)"
    }

    /// Secondary fuzzy key matching reposts with identical normalized caption + rounded duration.
    var contentSimilarityKey: String? {
        let cleanTitle = (title ?? "")
            .lowercased()
            .replacingOccurrences(of: #"https?://\S+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"@[A-Za-z0-9_]+"#, with: "", options: .regularExpression)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard cleanTitle.count >= 14 else { return nil }
        let durBucket = duration.map { Int(($0 * 2.0).rounded()) } ?? -1
        return "sim_\(durBucket)_\(cleanTitle.prefix(80))"
    }

    var isXPost: Bool {
        id.hasPrefix("x_") || (sourceUrl?.contains("x.com") == true) || (permalink?.contains("x.com") == true)
    }

    var isRule34Post: Bool {
        id.hasPrefix("r34")
            || id.hasPrefix("gel_")
            || id.hasPrefix("dan_")
            || (subreddit?.lowercased().contains("rule34") == true)
            || (subreddit?.lowercased() == "gelbooru")
            || (subreddit?.lowercased() == "danbooru")
            || (sourceUrl?.contains("rule34.xxx") == true)
            || (sourceUrl?.contains("rule34video.com") == true)
    }

    var isRule34VideoPost: Bool {
        id.hasPrefix("r34v_") || (subreddit?.lowercased() == "rule34video.com") || (sourceUrl?.contains("rule34video.com") == true)
    }

    var isEromePost: Bool {
        id.hasPrefix("lv_er_")
            || (subreddit?.lowercased() == "erome")
            || (sourceUrl?.lowercased().contains("erome.com") == true)
    }

    var isOnlyFansPost: Bool {
        id.hasPrefix("of_") || (sourceUrl?.contains("cum.st") == true) || (permalink?.contains("cum.st") == true)
    }

    var isLongVideoPost: Bool {
        id.hasPrefix("lv_")
    }

    var isFanboxPost: Bool {
        id.hasPrefix("fanbox_")
            || (subreddit?.lowercased() == "fanbox")
            || (sourceUrl?.lowercased().contains("fanbox.cc") == true)
    }

    var isPixivPost: Bool {
        id.hasPrefix("pixiv_") || id.hasPrefix("fanbox_") || (sourceUrl?.contains("pixiv.net") == true) || (sourceUrl?.contains("fanbox.cc") == true)
    }

    var isAnimatedGif: Bool {
        if mediaType == "gif" { return true }
        let u = (mediaUrl ?? "").lowercased().split(separator: "?").first.map(String.init) ?? ""
        return u.hasSuffix(".gif")
    }

    var longVideoSiteLabel: String? {
        guard isLongVideoPost else { return nil }
        if id.hasPrefix("lv_ep_") { return "Eporner" }
        if id.hasPrefix("lv_xv_") { return "XVideos" }
        if id.hasPrefix("lv_ph_") { return "Pornhub" }
        if id.hasPrefix("lv_xh_") { return "xHamster" }
        if id.hasPrefix("lv_sb_") { return "SpankBang" }
        if id.hasPrefix("lv_er_") { return "Erome" }
        return subreddit
    }

    /// Extracts OnlyFans creator external ID from `https://cum.st/creators/onlyfans/{creatorId}/...`
    var onlyFansCreatorId: String? {
        guard isOnlyFansPost else { return nil }
        let candidate = permalink ?? sourceUrl ?? ""
        guard let url = URL(string: candidate) else { return nil }
        let parts = url.pathComponents
        if let idx = parts.firstIndex(of: "onlyfans"), idx + 1 < parts.count {
            let cid = parts[idx + 1]
            if !cid.isEmpty && cid != "post" { return cid }
        }
        return nil
    }

    var isImage: Bool {
        if mediaType == "image" || mediaType == "gif" { return true }
        if isLongVideoPost || isRule34VideoPost { return false }
        return remoteOrLocalVideoURLs(hd: true).isEmpty
    }

    var hasPlayableMedia: Bool {
        if isLongVideoPost || isRule34VideoPost { return true }
        return !remoteOrLocalVideoURLs(hd: true).isEmpty || imageURL != nil
    }

    static func isPlayableVideoURLString(_ s: String) -> Bool {
        let lower = s.lowercased()
        let pathExt = URL(string: s)?.pathExtension.lowercased() ?? ""
        if ["jpg", "jpeg", "png", "webp", "gif", "avif", "heic"].contains(pathExt) {
            return false
        }
        if lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg") || lower.hasSuffix(".png") || lower.hasSuffix(".webp") || lower.hasSuffix(".gif") {
            return false
        }
        if lower.contains("redgifs.com/watch/") || lower.contains("redgifs.com/ifr/") {
            return false
        }
        if lower.contains("/v1/pixiv/ugoira")
            || lower.contains("pixiv/ugoira")
            || lower.contains("/v1/media/webm2mp4")
            || lower.contains("/v1/media/faststart")
            || lower.contains("/v1/media/reddit-mux") {
            return true
        }
        if ["mp4", "mov", "m4v", "m3u8", "webm"].contains(pathExt)
            || lower.contains(".mp4") || lower.contains(".mov") || lower.contains(".m4v")
            || lower.contains(".m3u8") || lower.contains(".webm") {
            return true
        }
        // Some CDN video URLs don't end in .mp4 (e.g. X/Reddit v.redd.it without ext)
        return lower.contains("video.twimg.com") || lower.contains("v.redd.it") || lower.contains("eporner.com") || lower.contains("phncdn.com") || lower.contains("xhcdn.com") || lower.contains("sb-cd.com") || lower.contains("xvideos-cdn.com") || lower.contains("rule34video.com/get_file/")
    }

    private static func isRenderableImageURLString(_ s: String) -> Bool {
        let lower = s.lowercased()
        if lower.contains(".mp4") || lower.contains(".mov") || lower.contains(".m4v") || lower.contains(".m3u8") {
            return false
        }
        if lower.contains("redgifs.com/watch/") || lower.contains("redgifs.com/ifr/") {
            return false
        }
        return lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("file://")
    }

    /// Returns the actual width/height ratio only when real dimensions are known.
    var knownAspect: Double? {
        guard let w = width, let h = height, w > 0, h > 0 else { return nil }
        return Double(w) / Double(h)
    }

    var aspect: Double {
        knownAspect ?? 1.0
    }

    private static func extractVReddItID(from s: String) -> String? {
        guard let u = URL(string: s),
              let host = u.host?.lowercased(),
              host.contains("v.redd.it") else { return nil }
        let parts = u.path.split(separator: "/").map(String.init)
        guard let first = parts.first,
              !first.isEmpty,
              first.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }) else {
            return nil
        }
        return first
    }

    private static func redditMuxFallbackURL(for rawURL: String) -> String? {
        let lower = rawURL.lowercased()
        guard lower.contains("v.redd.it/"),
              (lower.contains("dash_") || lower.contains("cmaf_")),
              lower.contains(".mp4") else { return nil }
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?#")
        guard let encoded = rawURL.addingPercentEncoding(withAllowedCharacters: allowed), !encoded.isEmpty else {
            return nil
        }
        return "\(LicenseManager.defaultServerURL)/v1/media/reddit-mux?video=\(encoded)"
    }

    private func remoteOrLocalVideoURLs(hd: Bool) -> [URL] {
        guard mediaType != "image" else { return [] }
        var urls: [URL] = []
        // 1. Prefer offline local file if downloaded!
        if let local = OfflineManager.localMediaURL(forId: id),
           !["jpg", "jpeg", "png", "webp", "gif"].contains(local.pathExtension.lowercased()) {
            urls.append(local)
        }
        // 2. Remote stream candidates (validated so .gif/.jpg/HTML never enter AVPlayer)
        // Prefer non-v.redd.it muxed MP4s (e.g. RedGIFs with audio) over silent v.redd.it embed previews;
        // prefer HLS first on X posts and native v.redd.it videos (where DASH_/CMAF_*.mp4 is video-only).
        let hasNonVreddMuxed = [muxedUrlHd, muxedUrl].compactMap { $0 }.contains {
            !$0.isEmpty && !$0.lowercased().contains("v.redd.it")
        }

        // Synthesize v.redd.it/<id>/HLSPlaylist.m3u8 and /v1/media/reddit-mux fallback when hlsUrl is missing
        let rawVreddURL = [muxedUrlHd, muxedUrl, mediaUrl]
            .compactMap { $0 }
            .first { $0.lowercased().contains("v.redd.it/") }
        let synthesizedHls: String? = {
            if let hls = hlsUrl, !hls.isEmpty { return hls }
            guard !hasNonVreddMuxed,
                  let vredd = rawVreddURL,
                  let vidId = Self.extractVReddItID(from: vredd) else { return nil }
            return "https://v.redd.it/\(vidId)/HLSPlaylist.m3u8"
        }()
        let redditMuxFallback: String? = {
            guard !hasNonVreddMuxed, let vredd = rawVreddURL else { return nil }
            return Self.redditMuxFallbackURL(for: vredd)
        }()

        var candidates: [String?]
        if (isXPost || (synthesizedHls?.lowercased().contains("v.redd.it") == true && !hasNonVreddMuxed)),
           let hls = synthesizedHls, !hls.isEmpty {
            candidates = hd
                ? [hls, redditMuxFallback, muxedUrlHd, muxedUrl, mediaUrl]
                : [hls, redditMuxFallback, muxedUrl, muxedUrlHd, mediaUrl]
        } else {
            candidates = hd
                ? [muxedUrlHd, muxedUrl, mediaUrl, synthesizedHls, redditMuxFallback]
                : [muxedUrl, muxedUrlHd, mediaUrl, synthesizedHls, redditMuxFallback]
        }
        let extra = MediaMetaRegistry.extraVideoURLs(for: id)
        for u in extra { candidates.append(u) }
        var seen = Set<String>()
        for c in candidates {
            if let s = c, !s.isEmpty, Self.isPlayableVideoURLString(s), seen.insert(s).inserted, let u = URL(string: s) {
                urls.append(u)
            }
        }
        return urls
    }

    func allVideoURLs(hd: Bool) -> [URL] {
        remoteOrLocalVideoURLs(hd: hd)
    }

    func videoURL(hd: Bool) -> URL? {
        remoteOrLocalVideoURLs(hd: hd).first
    }

    var imageURL: URL? {
        imageFallbackURLs.first
    }

    var imageFallbackURLs: [URL] {
        var urls: [URL] = []
        var seen = Set<String>()
        if let local = OfflineManager.localMediaURL(forId: id), seen.insert(local.absoluteString).inserted {
            urls.append(local)
        }
        for c in [mediaUrl, posterUrl, thumbnailUrl] {
            if let s = c, !s.isEmpty, Self.isRenderableImageURLString(s),
               seen.insert(s).inserted, let u = URL(string: s) {
                urls.append(u)
            }
        }
        return urls
    }

    var posterURL: URL? {
        posterFallbackURLs.first
    }

    var posterFallbackURLs: [URL] {
        var urls: [URL] = []
        var seen = Set<String>()
        if let localThumb = OfflineManager.localThumbURL(forId: id), seen.insert(localThumb.absoluteString).inserted {
            urls.append(localThumb)
        }
        for c in [posterUrl, thumbnailUrl, mediaUrl] {
            if let s = c, !s.isEmpty, Self.isRenderableImageURLString(s),
               seen.insert(s).inserted, let u = URL(string: s) {
                urls.append(u)
            }
        }
        return urls
    }

    var thumbURL: URL? {
        if let localThumb = OfflineManager.localThumbURL(forId: id) {
            return localThumb
        }
        for c in [posterUrl, thumbnailUrl, mediaUrl] {
            if let s = c, !s.isEmpty, Self.isRenderableImageURLString(s), let u = URL(string: s) { return u }
        }
        return nil
    }

    var webURL: URL {
        if let p = permalink, let u = URL(string: p) { return u }
        if let s = sourceUrl, let u = URL(string: s) { return u }
        return URL(string: "https://gooned.app")!
    }

    private static let isoFmtLock = NSLock()
    private nonisolated(unsafe) static let isoFmtFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private nonisolated(unsafe) static let isoFmtPlain = ISO8601DateFormatter()

    var relativeTime: String {
        guard let createdUtc else { return "" }
        Self.isoFmtLock.lock()
        let date = Self.isoFmtFractional.date(from: createdUtc) ?? Self.isoFmtPlain.date(from: createdUtc)
        Self.isoFmtLock.unlock()
        guard let date else { return "" }
        let delta = max(0, Int(Date().timeIntervalSince(date)))
        if delta < 3600 { return "\(max(1, delta / 60))m" }
        if delta < 86_400 { return "\(delta / 3600)h" }
        if delta < 2_592_000 { return "\(delta / 86_400)d" }
        if delta < 31_536_000 { return "\(delta / 2_592_000)mo" }
        return "\(delta / 31_536_000)y"
    }
}

struct GoonedFeedResponse: Decodable, Sendable {
    var posts: [Gif]
    var after: String?

    enum CodingKeys: String, CodingKey { case posts, after }

    init(posts: [Gif], after: String?) {
        self.posts = posts
        self.after = after
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        posts = ((try? c.decode([Lossy<Gif>].self, forKey: .posts)) ?? []).compactMap { $0.value }
        after = try? c.decode(String.self, forKey: .after)
    }
}

struct GoonedSearchItem: Codable, Identifiable, Hashable {
    var name: String
    var subscribers: Int?
    var iconUrl: String?
    var id: String { name.lowercased() }
}

struct GoonedSearchResponse: Decodable {
    var subreddits: [GoonedSearchItem]
    var users: [GoonedSearchItem]

    enum CodingKeys: String, CodingKey { case subreddits, users }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        subreddits = ((try? c.decode([Lossy<GoonedSearchItem>].self, forKey: .subreddits)) ?? []).compactMap { $0.value }
        users = ((try? c.decode([Lossy<GoonedSearchItem>].self, forKey: .users)) ?? []).compactMap { $0.value }
    }
}

struct GoonedCategoriesResponse: Decodable {
    struct Entry: Decodable {
        var subreddits: [String]
        var subscribers: Int
    }
    var categories: [String: Entry]
}

func shortCount(_ n: Int?) -> String {
    guard let n else { return "0" }
    if n >= 1_000_000 { return String(format: "%.1fM", Double(n) / 1_000_000) }
    if n >= 1_000 { return String(format: "%.1fK", Double(n) / 1_000) }
    return "\(n)"
}

/// Thread-safe registry for auxiliary playback & fingerprinting metadata that avoids bloating persisted `Gif` JSON.
struct AlbumMediaItem: Identifiable, Hashable {
    let id: String
    let url: URL
    let posterURL: URL?
    let isVideo: Bool
}

enum MediaMetaRegistry {
    private static let lock = NSLock()
    private static var fingerprints: [String: String] = [:]
    private static var extraVideos: [String: [String]] = [:]
    private static var albumMedia: [String: [AlbumMediaItem]] = [:]
    private static var postTags: [String: [String]] = [:]
    private static var creatorClusterTags: [String: [String]] = [:]
    private static var postCreatorGender: [String: String] = [:]
    private static var postCreatorIds: [String: String] = [:]
    private static var postCreatorNames: [String: String] = [:]
    private static var creatorGenderByKey: [String: String] = [:]
    private static var viewerFollowsByKey: [String: Bool] = [:]
    private static var allRawPostTags: [String: [String]] = [:]
    private static var originalFileURLs: [String: String] = [:]
    private static var originalSourceLinks: [String: String] = [:]

    static let nonContentStopTags: Set<String> = [
        "onlyfans", "of", "rule34", "r34", "reddit", "x", "twitter",
        "eporner", "pornhub", "xhamster", "spankbang", "xvideos", "tiktok", "tiktok_nsfw",
        "snapchat", "snapchat_nsfw", "fyp", "foryou", "foryoupage", "viral", "trending",
        "new", "free", "ppv", "customs", "linkinbio", "dm", "dms", "announcements",
        "vip", "promo", "subscribe", "sub", "like", "repost", "rt", "video", "videos",
        "gif", "gifs", "hd", "4k", "1080p", "720p", "mp4", "nsfw", "xxx", "porn",
        "adult", "18+", "18plus", "explore", "reels", "reel", "shorts", "gooning", "gooned"
    ]

    static func isStopTag(_ raw: String) -> Bool {
        let norm = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "#", with: "")
        return norm.count < 2 || nonContentStopTags.contains(norm)
    }

    static func register(
        postId: String,
        fingerprint: String? = nil,
        extraVideoURLs: [String] = [],
        tags: [String] = [],
        creatorGender: String? = nil,
        creatorId: String? = nil,
        creatorName: String? = nil,
        followedByViewer: Bool? = nil
    ) {
        lock.lock()
        defer { lock.unlock() }
        if let fingerprint, !fingerprint.isEmpty {
            fingerprints[postId] = fingerprint
        }
        if !extraVideoURLs.isEmpty {
            extraVideos[postId] = extraVideoURLs
        }
        let cleanedTags = tags
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: "#", with: "") }
            .filter { !$0.isEmpty && !isStopTag($0) }
        if !cleanedTags.isEmpty {
            var merged = Set(postTags[postId] ?? [])
            for t in cleanedTags { merged.insert(t) }
            let arr = Array(merged)
            postTags[postId] = arr
            if let creatorId, !creatorId.isEmpty {
                let k = "id:\(creatorId.lowercased())"
                var cMerged = Set(creatorClusterTags[k] ?? [])
                for t in arr { cMerged.insert(t) }
                creatorClusterTags[k] = Array(cMerged.prefix(24))
            }
            if let creatorName, !creatorName.isEmpty {
                let k = "name:\(creatorName.lowercased())"
                var cMerged = Set(creatorClusterTags[k] ?? [])
                for t in arr { cMerged.insert(t) }
                creatorClusterTags[k] = Array(cMerged.prefix(24))
            }
        }
        if let creatorId, !creatorId.isEmpty {
            postCreatorIds[postId] = creatorId
        }
        if let creatorName, !creatorName.isEmpty {
            postCreatorNames[postId] = creatorName
        }
        if let creatorGender, !creatorGender.isEmpty {
            let norm = creatorGender.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            postCreatorGender[postId] = norm
            if let creatorId, !creatorId.isEmpty {
                creatorGenderByKey["id:\(creatorId.lowercased())"] = norm
            }
            if let creatorName, !creatorName.isEmpty {
                creatorGenderByKey["name:\(creatorName.lowercased())"] = norm
            }
        }
        if let followedByViewer {
            viewerFollowsByKey["post:\(postId)"] = followedByViewer
            if let creatorName, !creatorName.isEmpty {
                viewerFollowsByKey["user:\(creatorName.lowercased())"] = followedByViewer
            }
        }
        if fingerprints.count > 4000 {
            for k in fingerprints.keys.prefix(1200) { fingerprints.removeValue(forKey: k) }
        }
        if postTags.count > 4000 {
            for k in postTags.keys.prefix(1200) { postTags.removeValue(forKey: k) }
        }
        if extraVideos.count > 3000 {
            for k in extraVideos.keys.prefix(900) { extraVideos.removeValue(forKey: k) }
        }
        if albumMedia.count > 1000 {
            for k in albumMedia.keys.prefix(300) { albumMedia.removeValue(forKey: k) }
        }
        if postCreatorIds.count > 4000 {
            for k in postCreatorIds.keys.prefix(1200) { postCreatorIds.removeValue(forKey: k) }
        }
        if postCreatorNames.count > 4000 {
            for k in postCreatorNames.keys.prefix(1200) { postCreatorNames.removeValue(forKey: k) }
        }
        if postCreatorGender.count > 4000 {
            for k in postCreatorGender.keys.prefix(1200) { postCreatorGender.removeValue(forKey: k) }
        }
    }

    static func registerAlbumItems(postId: String, items: [AlbumMediaItem]) {
        guard !items.isEmpty else { return }
        lock.lock()
        albumMedia[postId] = items
        lock.unlock()
    }

    static func albumItems(for postId: String) -> [AlbumMediaItem] {
        lock.lock()
        let res = albumMedia[postId] ?? []
        lock.unlock()
        return res
    }

    static func registerCreatorGender(creatorId: String?, creatorName: String?, gender: String?, tags: [String] = []) {
        let cleanedTags = tags
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: "#", with: "") }
            .filter { !$0.isEmpty && !isStopTag($0) }
        lock.lock()
        defer { lock.unlock() }
        if let gender, !gender.isEmpty {
            let norm = gender.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let creatorId, !creatorId.isEmpty {
                creatorGenderByKey["id:\(creatorId.lowercased())"] = norm
            }
            if let creatorName, !creatorName.isEmpty {
                creatorGenderByKey["name:\(creatorName.lowercased())"] = norm
            }
        }
        if !cleanedTags.isEmpty {
            if let creatorId, !creatorId.isEmpty {
                let k = "id:\(creatorId.lowercased())"
                var cMerged = Set(creatorClusterTags[k] ?? [])
                for t in cleanedTags { cMerged.insert(t) }
                creatorClusterTags[k] = Array(cMerged.prefix(24))
            }
            if let creatorName, !creatorName.isEmpty {
                let k = "name:\(creatorName.lowercased())"
                var cMerged = Set(creatorClusterTags[k] ?? [])
                for t in cleanedTags { cMerged.insert(t) }
                creatorClusterTags[k] = Array(cMerged.prefix(24))
            }
        }
    }

    static func isFollowedByViewer(postId: String, author: String?) -> Bool? {
        lock.lock()
        defer { lock.unlock() }
        if let direct = viewerFollowsByKey["post:\(postId)"] { return direct }
        if let author, !author.isEmpty, let byUser = viewerFollowsByKey["user:\(author.lowercased())"] {
            return byUser
        }
        return nil
    }

    static func canonicalMediaFingerprint(for gif: Gif) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return fingerprints[gif.id]
    }

    static func extraVideoURLs(for postId: String) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return extraVideos[postId] ?? []
    }

    static func tags(for postId: String, author: String? = nil) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        if let direct = postTags[postId], !direct.isEmpty {
            return direct
        }
        // Creator-cluster inheritance for tagless videos (X / OF)
        if let cid = postCreatorIds[postId], let inherited = creatorClusterTags["id:\(cid.lowercased())"], !inherited.isEmpty {
            return inherited
        }
        if let author, !author.isEmpty, let inherited = creatorClusterTags["name:\(author.lowercased())"], !inherited.isEmpty {
            return inherited
        }
        return []
    }

    static func creatorId(for postId: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return postCreatorIds[postId]
    }

    static func creatorName(for postId: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return postCreatorNames[postId]
    }

    static func creatorGender(for postId: String, author: String? = nil) -> String? {
        lock.lock()
        defer { lock.unlock() }
        if let direct = postCreatorGender[postId] { return direct }
        if let cid = postCreatorIds[postId], let g = creatorGenderByKey["id:\(cid.lowercased())"] {
            return g
        }
        if let author, !author.isEmpty, let g = creatorGenderByKey["name:\(author.lowercased())"] {
            return g
        }
        return nil
    }

    static func registerRule34Meta(postId: String, allTags: [String], originalFileUrl: String? = nil, originalSourceUrl: String? = nil) {
        lock.lock()
        defer { lock.unlock() }
        if !allTags.isEmpty {
            allRawPostTags[postId] = allTags
        }
        if let f = originalFileUrl, !f.isEmpty {
            originalFileURLs[postId] = f
        }
        if let s = originalSourceUrl, !s.isEmpty {
            originalSourceLinks[postId] = s
        }
        if allRawPostTags.count > 4000 {
            for k in allRawPostTags.keys.prefix(1200) { allRawPostTags.removeValue(forKey: k) }
        }
        if originalFileURLs.count > 4000 {
            for k in originalFileURLs.keys.prefix(1200) { originalFileURLs.removeValue(forKey: k) }
        }
        if originalSourceLinks.count > 4000 {
            for k in originalSourceLinks.keys.prefix(1200) { originalSourceLinks.removeValue(forKey: k) }
        }
    }

    static func allTags(for postId: String) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return allRawPostTags[postId] ?? postTags[postId] ?? []
    }

    static func originalFileURL(for postId: String) -> URL? {
        lock.lock()
        let s = originalFileURLs[postId]
        lock.unlock()
        return s.flatMap { URL(string: $0) }
    }

    static func originalSourceURL(for postId: String) -> URL? {
        lock.lock()
        let s = originalSourceLinks[postId]
        lock.unlock()
        guard let s, s.hasPrefix("http://") || s.hasPrefix("https://") else { return nil }
        return URL(string: s)
    }
}
