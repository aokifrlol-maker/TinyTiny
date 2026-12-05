import SwiftUI
import WebKit
import Security

// MARK: - Rule34.xxx Credentials & Cached Keychain Store (R10)

private enum Rule34KeychainStore {
    private static let service = "tinytiny.r34.credentials"
    private static let lock = NSLock()
    private static var cache: [String: String?] = [:]

    static func save(_ value: String, account: String) {
        delete(account: account)
        guard let data = value.data(using: .utf8), !value.isEmpty else { return }
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        SecItemAdd(q as CFDictionary, nil)
        lock.lock()
        cache[account] = value
        lock.unlock()
    }

    static func read(account: String) -> String? {
        lock.lock()
        if let hit = cache[account] {
            lock.unlock()
            return hit
        }
        lock.unlock()

        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var out: AnyObject?
        let val: String?
        if SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
           let data = out as? Data {
            val = String(data: data, encoding: .utf8)
        } else {
            val = nil
        }
        lock.lock()
        cache[account] = val
        lock.unlock()
        return val
    }

    static func delete(account: String) {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(q as CFDictionary)
        lock.lock()
        cache[account] = .some(nil)
        lock.unlock()
    }
}

struct Rule34Credentials: Codable, Equatable {
    private static let uidAccount = "r34.custom.uid"
    private static let keyAccount = "r34.custom.key"
    private static let mask: [UInt8] = [0x5A, 0x3D, 0x71, 0xA4, 0x2F, 0x91, 0xC6, 0x18]

    private static let defaultUidBytes: [UInt8] = [
        0x6D, 0x0D, 0x45, 0x93, 0x17, 0xA4, 0xFF
    ]
    private static let defaultKeyBytes: [UInt8] = [
        0x3F, 0x5E, 0x12, 0xC7, 0x4D, 0xA7, 0xF4, 0x7A, 0x38, 0x5B, 0x17, 0x91, 0x19, 0xF0, 0xA5, 0x2D,
        0x38, 0x5F, 0x12, 0x90, 0x16, 0xF4, 0xFF, 0x2D, 0x6D, 0x5B, 0x17, 0x97, 0x16, 0xA1, 0xF3, 0x28,
        0x3F, 0x0A, 0x40, 0xC0, 0x4D, 0xF0, 0xA0, 0x7B, 0x6A, 0x59, 0x13, 0xC2, 0x17, 0xA0, 0xF3, 0x28,
        0x69, 0x08, 0x17, 0x97, 0x1E, 0xF5, 0xF6, 0x7B, 0x68, 0x0A, 0x49, 0x90, 0x1C, 0xF7, 0xA0, 0x2C,
        0x68, 0x59, 0x13, 0x95, 0x18, 0xF4, 0xF0, 0x29, 0x68, 0x58, 0x43, 0xC5, 0x4B, 0xF3, 0xF1, 0x20,
        0x6E, 0x0B, 0x46, 0xC1, 0x16, 0xA3, 0xA0, 0x7E, 0x38, 0x08, 0x14, 0x95, 0x1E, 0xA9, 0xA7, 0x29,
        0x6D, 0x0E, 0x15, 0xC1, 0x1E, 0xA7, 0xF3, 0x2D, 0x3C, 0x0D, 0x43, 0x96, 0x4D, 0xA3, 0xF0, 0x7E,
        0x62, 0x5F, 0x46, 0x90, 0x4B, 0xA8, 0xF4, 0x2D, 0x63, 0x04, 0x14, 0x96, 0x4C, 0xA9, 0xF5, 0x2B
    ]

    private static func decode(_ bytes: [UInt8]) -> String {
        let plain = bytes.enumerated().map { idx, b in
            b ^ mask[idx % mask.count]
        }
        return String(bytes: plain, encoding: .utf8) ?? ""
    }

    static var defaultUserId: String { decode(defaultUidBytes) }
    private static var defaultApiKey: String { decode(defaultKeyBytes) }

    // Only store non-secret override metadata in Codable UserData; secrets live in Keychain.
    var customUserId: String = ""
    var useCustomCredentials: Bool = false

    enum CodingKeys: String, CodingKey {
        case customUserId, useCustomCredentials, userId, apiKey
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let savedCustomUid = (try? c.decode(String.self, forKey: .customUserId)) ?? ""
        let savedUseCustom = (try? c.decode(Bool.self, forKey: .useCustomCredentials)) ?? false
        let legacyUid = ((try? c.decode(String.self, forKey: .userId)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let legacyKey = ((try? c.decode(String.self, forKey: .apiKey)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        if !legacyUid.isEmpty && !legacyKey.isEmpty {
            Rule34KeychainStore.save(legacyUid, account: Self.uidAccount)
            Rule34KeychainStore.save(legacyKey, account: Self.keyAccount)
            self.customUserId = legacyUid
            self.useCustomCredentials = true
        } else {
            self.customUserId = savedCustomUid
            self.useCustomCredentials = savedUseCustom
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(customUserId, forKey: .customUserId)
        try c.encode(useCustomCredentials, forKey: .useCustomCredentials)
    }

    var userId: String {
        let kc = (Rule34KeychainStore.read(account: Self.uidAccount) ?? customUserId).trimmingCharacters(in: .whitespacesAndNewlines)
        return kc
    }

    var apiKey: String {
        (Rule34KeychainStore.read(account: Self.keyAccount) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var hasCustomCredentials: Bool {
        useCustomCredentials && !userId.isEmpty && !apiKey.isEmpty
    }

    var effectiveUserId: String {
        hasCustomCredentials ? userId : Self.defaultUserId
    }

    var effectiveApiKey: String {
        hasCustomCredentials ? apiKey : Self.defaultApiKey
    }

    var isConnected: Bool {
        !effectiveUserId.isEmpty && !effectiveApiKey.isEmpty
    }

    mutating func setCustom(userId: String, apiKey: String) {
        let uid = userId.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !uid.isEmpty, !key.isEmpty else {
            resetToDefault()
            return
        }
        Rule34KeychainStore.save(uid, account: Self.uidAccount)
        Rule34KeychainStore.save(key, account: Self.keyAccount)
        customUserId = uid
        useCustomCredentials = true
    }

    mutating func resetToDefault() {
        Rule34KeychainStore.delete(account: Self.uidAccount)
        Rule34KeychainStore.delete(account: Self.keyAccount)
        customUserId = ""
        useCustomCredentials = false
    }
}

struct Rule34TagSuggestion: Codable, Identifiable, Hashable {
    var label: String
    var value: String
    var id: String { value }
}

enum Rule34SubChannel: String, CaseIterable, Identifiable, Hashable {
    case all
    case r34Video = "r34video"
    case videos
    case animated
    case images
    case savedTags

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "All"
        case .r34Video: return "R34Video"
        case .videos: return "Videos"
        case .animated: return "Animated"
        case .images: return "Images"
        case .savedTags: return "Saved"
        }
    }

    var icon: String {
        switch self {
        case .all: return "sparkles"
        case .r34Video: return "film.fill"
        case .videos: return "play.rectangle.fill"
        case .animated: return "waveform.path"
        case .images: return "photo.fill"
        case .savedTags: return "bookmark.fill"
        }
    }
}

// MARK: - Multi-Engine Rule34 Service (api.rule34.xxx + rule34video.com + Zero-Auth Boorus)

actor Rule34API {
    static let shared = Rule34API()

    /// R1: Client-side safety net for ~20 known AI tags (in addition to DAPI `-ai_generated -ai_assisted`).
    nonisolated static let aiBlockTags: Set<String> = [
        "ai_generated", "ai-generated", "ai_assisted", "ai_art", "ai_upscaled",
        "stable_diffusion", "novelai", "novelai_diffusion", "nai", "midjourney",
        "dalle", "dall-e", "pony_diffusion", "flux", "comfyui", "civitai",
        "niji_journey", "waifu_diffusion", "anything_v3", "anything_v4", "anything_v5",
        "img2img", "txt2img"
    ]

    /// R9: Curated quick-discovery tags for the Rule34 header strip (filtered dynamically against blocked tags).
    nonisolated static let curatedQuickTags: [String] = [
        "animated", "sound", "3d", "blender", "overwatch", "genshin_impact",
        "pokemon", "futanari", "femboy", "ahegao", "big_breasts", "creampie",
        "honkai:_star_rail", "zenless_zone_zero", "marvel", "nier:_automata"
    ]

    nonisolated static let vpsBase = "https://tinytiny-license.aokifrlol.workers.dev"

    nonisolated static let strictQueryValueAllowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))

    /// Unlocks `.webm` Rule34 videos on iOS via the VPS H.264 MP4 transcoder.
    nonisolated static func vpsWebmTranscodeURL(_ raw: String) -> String? {
        guard !raw.isEmpty,
              let encoded = raw.addingPercentEncoding(withAllowedCharacters: Self.strictQueryValueAllowed) else {
            return nil
        }
        return "\(Self.vpsBase)/v1/media/webm2mp4?url=\(encoded)"
    }

    /// Fast WebP grid thumbnail proxy via VPS (Redis-cached) for oversized non-preview thumbnails.
    nonisolated static func vpsThumbURL(_ raw: String, width: Int = 420) -> String {
        guard !raw.isEmpty,
              let encoded = raw.addingPercentEncoding(withAllowedCharacters: Self.strictQueryValueAllowed) else {
            return raw
        }
        return "\(Self.vpsBase)/v1/media/thumb?url=\(encoded)&w=\(width)"
    }

    private static let queryValueAllowed: CharacterSet = {
        var cs = CharacterSet.urlQueryAllowed
        cs.remove(charactersIn: "+&=#")
        return cs
    }()

    private var tasteTagPages: [String: Int] = [:]
    private var savedTagPages: [String: Int] = [:]

    private let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 16
        cfg.httpAdditionalHeaders = [
            "User-Agent": "GoonedR34Client/2.0 (iOS; Mobile)"
        ]
        return URLSession(configuration: cfg)
    }()

    /// R5: Decodes HTML entities (`&amp;`, `&#039;`, `&quot;`, `&lt;`, `&gt;`, etc.) in Rule34 tags & autocomplete.
    nonisolated static func decodeHTMLEntities(_ raw: String) -> String {
        guard raw.contains("&") else { return raw }
        var s = raw
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&#039;", with: "'")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&nbsp;", with: " ")
        // Numeric decimal entities like &#8217;
        if let regex = try? NSRegularExpression(pattern: #"&#(\d+);"#) {
            let matches = regex.matches(in: s, range: NSRange(s.startIndex..., in: s)).reversed()
            for m in matches {
                if let numRange = Range(m.range(at: 1), in: s),
                   let fullRange = Range(m.range, in: s),
                   let code = UInt32(s[numRange]),
                   let scalar = UnicodeScalar(code) {
                    s.replaceSubrange(fullRange, with: String(scalar))
                }
            }
        }
        return s
    }

    /// R5/R6: Parses user search into Rule34 tags: spaces and commas separate tags, underscores stay inside a tag.
    /// e.g. "solo, animated" -> ["solo", "animated"], "Hentai_Femboy" -> ["hentai_femboy"]
    nonisolated static func parseTags(_ raw: String) -> [String] {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: " ")
            .split(whereSeparator: { $0.isWhitespace })
            .map {
                decodeHTMLEntities(String($0))
                    .replacingOccurrences(of: "#", with: "")
                    .replacingOccurrences(of: "r34:", with: "", options: .caseInsensitive)
                    .trimmingCharacters(in: CharacterSet(charactersIn: ",;"))
                    .lowercased()
            }
            .filter { !$0.isEmpty }
    }

    /// R1: Checks whether a post's raw tags satisfy the user's `r34AiFilterMode` (`"hide"`, `"all"`, `"only"`).
    nonisolated static func matchesAIFilter(tags: [String], mode: String) -> Bool {
        if mode == "all" { return true }
        let lowerSet = Set(tags.map { $0.lowercased() })
        let hasAI = !lowerSet.isDisjoint(with: aiBlockTags)
        if mode == "only" { return hasAI }
        return !hasAI
    }

    /// Live tag autocomplete from `https://api.rule34.xxx/autocomplete.php?q=...` (R5: proper percent-encoding + HTML entity decode).
    func autocomplete(_ rawQuery: String) async -> [Rule34TagSuggestion] {
        let tags = Self.parseTags(rawQuery)
        let activeWord = (tags.last ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        guard !activeWord.isEmpty,
              let encoded = activeWord.addingPercentEncoding(withAllowedCharacters: Self.queryValueAllowed),
              let url = URL(string: "https://api.rule34.xxx/autocomplete.php?q=\(encoded)") else {
            return []
        }
        do {
            let (data, _) = try await session.data(from: url)
            let decoded = (try? JSONDecoder().decode([Rule34TagSuggestion].self, from: data)) ?? []
            return decoded.map { item in
                Rule34TagSuggestion(
                    label: Self.decodeHTMLEntities(item.label),
                    value: Self.decodeHTMLEntities(item.value)
                )
            }
        } catch {
            return []
        }
    }

    /// R3: Fetches a specific Rule34 sub-channel (All, Videos, Animated, Images, Saved Tags) with optional extra tag filter.
    private func fetchRule34VideoWithTimeout(
        query: String?,
        sort: String,
        page: Int,
        seconds: Double = 2.0
    ) async -> [Gif] {
        await withTaskGroup(of: [Gif]?.self) { group in
            group.addTask {
                await Rule34VideoAPI.shared.fetchFeed(query: query, sort: sort, page: page)
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? []
        }
    }

    func fetchSubChannel(
        subChannel: Rule34SubChannel,
        tag: String?,
        sort: String,
        after: String?,
        credentials: Rule34Credentials
    ) async -> GoonedFeedResponse {
        let page = Int(after ?? "0") ?? 0
        if page == 0 {
            tasteTagPages.removeAll()
            savedTagPages.removeAll()
        }

        let cleanQuery = Self.parseTags(tag ?? "").joined(separator: " ")

        switch subChannel {
        case .all:
            if cleanQuery.isEmpty {
                // Blend Rule34.xxx + Rule34Video.com (capped at 2.0s so Rule34 All never stalls)
                async let r34Task = fetchFeed(tag: nil, sort: sort, after: after, credentials: credentials)
                async let vidTask = fetchRule34VideoWithTimeout(query: nil, sort: sort, page: page + 1, seconds: 2.0)
                let (r34Resp, vidPosts) = await (r34Task, vidTask)
                var merged: [Gif] = []
                var seen = Set<String>()
                let maxN = max(r34Resp.posts.count, vidPosts.count)
                for i in 0..<maxN {
                    if i < r34Resp.posts.count, seen.insert(r34Resp.posts[i].id).inserted {
                        merged.append(r34Resp.posts[i])
                    }
                    if i % 2 == 0, (i / 2) < vidPosts.count {
                        let v = vidPosts[i / 2]
                        if seen.insert(v.id).inserted { merged.append(v) }
                    }
                }
                for v in vidPosts where seen.insert(v.id).inserted { merged.append(v) }
                return GoonedFeedResponse(posts: merged, after: merged.isEmpty ? nil : "\(page + 1)")
            } else {
                // Specific search: run Rule34.xxx + Rule34Video search in parallel (2.0s cap on R34Video)
                async let r34Task = fetchFeed(tag: cleanQuery, sort: sort, after: after, credentials: credentials)
                async let vidTask = fetchRule34VideoWithTimeout(query: cleanQuery, sort: sort, page: page + 1, seconds: 2.0)
                let (r34Resp, vidPosts) = await (r34Task, vidTask)
                var merged: [Gif] = []
                var seen = Set<String>()
                for p in r34Resp.posts where seen.insert(p.id).inserted { merged.append(p) }
                for v in vidPosts where seen.insert(v.id).inserted { merged.append(v) }
                return GoonedFeedResponse(posts: merged, after: merged.isEmpty ? nil : "\(page + 1)")
            }

        case .r34Video:
            let vidPosts = await Rule34VideoAPI.shared.fetchFeed(
                query: cleanQuery.isEmpty ? nil : cleanQuery,
                sort: sort,
                page: page + 1
            )
            let prewarmSlice = Array(vidPosts.prefix(3))
            if !prewarmSlice.isEmpty {
                Task.detached(priority: .utility) {
                    for post in prewarmSlice {
                        _ = await Rule34VideoAPI.shared.resolveVideo(for: post, hd: true)
                    }
                }
            }
            return GoonedFeedResponse(posts: vidPosts, after: vidPosts.isEmpty ? nil : "\(page + 1)")

        case .videos:
            // Primary: rule34video.com HD MP4s (2.0s cap) + rule34.xxx .mp4 videos
            let mp4Query = cleanQuery.isEmpty ? "mp4" : "\(cleanQuery) mp4"
            async let vidTask = fetchRule34VideoWithTimeout(query: cleanQuery.isEmpty ? nil : cleanQuery, sort: sort, page: page + 1, seconds: 2.0)
            async let r34Mp4Task = fetchFeed(tag: mp4Query, sort: sort, after: after, credentials: credentials)
            let (vidPosts, r34Resp) = await (vidTask, r34Mp4Task)
            var merged: [Gif] = []
            var seen = Set<String>()
            let r34Videos = r34Resp.posts.filter { !$0.isImage }
            let maxN = max(vidPosts.count, r34Videos.count)
            for i in 0..<maxN {
                if i < vidPosts.count, seen.insert(vidPosts[i].id).inserted { merged.append(vidPosts[i]) }
                if i < r34Videos.count, seen.insert(r34Videos[i].id).inserted { merged.append(r34Videos[i]) }
            }
            return GoonedFeedResponse(posts: merged, after: merged.isEmpty ? nil : "\(page + 1)")

        case .animated:
            let animQuery = cleanQuery.isEmpty ? "animated" : "\(cleanQuery) animated"
            return await fetchFeed(tag: animQuery, sort: sort, after: after, credentials: credentials)

        case .images:
            let imgQuery = cleanQuery.isEmpty ? "-animated -video" : "\(cleanQuery) -animated -video"
            let resp = await fetchFeed(tag: imgQuery, sort: sort, after: after, credentials: credentials)
            let onlyImages = resp.posts.filter { $0.isImage && !$0.isAnimatedGif }
            return GoonedFeedResponse(posts: onlyImages, after: resp.posts.isEmpty ? nil : resp.after)

        case .savedTags:
            let savedTags = await MainActor.run { UserStore.shared.data.savedRule34Tags }
            guard !savedTags.isEmpty else {
                return GoonedFeedResponse(posts: [], after: nil)
            }
            let activeSaved = savedTags[page % savedTags.count]
            let tagPage = savedTagPages[activeSaved] ?? 0
            savedTagPages[activeSaved] = tagPage + 1
            let query = cleanQuery.isEmpty ? activeSaved : "\(activeSaved) \(cleanQuery)"
            let resp = await fetchFeed(tag: query, sort: sort, after: "\(tagPage)", credentials: credentials)
            return GoonedFeedResponse(posts: resp.posts, after: resp.posts.isEmpty ? nil : "\(page + 1)")
        }
    }

    /// Fetches Rule34 videos & high-res posts strictly from Rule34 / Booru APIs (never falls back to Reddit!).
    func fetchFeed(
        tag: String?,
        sort: String,
        after: String?,
        credentials: Rule34Credentials
    ) async -> GoonedFeedResponse {
        let page = Int(after ?? "0") ?? 0
        let tags = Self.parseTags(tag ?? "")
        let (blocked, tasteTags, aiMode) = await MainActor.run { () -> ([String], [String], String) in
            let algo = UserStore.shared.data.algorithm
            let engine = SmartTasteEngine.shared
            var combinedBlocked = Set(algo.blockedTags.map { $0.lowercased() }).union(engine.state.suppressedTags)
            let pinnedLower = Set(algo.boostedTags.map { $0.lowercased() })
            if (combinedBlocked.contains("gay") || combinedBlocked.contains("men") || combinedBlocked.contains("yaoi"))
                && !pinnedLower.contains("gay") && !pinnedLower.contains("yaoi") {
                combinedBlocked.formUnion(["gay", "yaoi", "bara", "male_only", "males_only"])
            }
            let activeTaste = engine.activeQueryTags(pinned: algo.boostedTags, blocked: algo.blockedTags, count: 6)
            return (Array(combinedBlocked), activeTaste, UserStore.shared.data.r34AiFilterMode)
        }
        let cleanTagString = tags.joined(separator: " ")

        var combined: [Gif] = []
        var seen = Set<String>()

        // 1. Direct api.rule34.xxx JSON API (+ Smart Personalization with per-tag page cursors when browsing default feed)
        if credentials.isConnected {
            let activeTasteTag: String? = {
                guard cleanTagString.isEmpty, !tasteTags.isEmpty else { return nil }
                return tasteTags[page % tasteTags.count].replacingOccurrences(of: " ", with: "_")
            }()

            if let tTag = activeTasteTag {
                let tPage = tasteTagPages[tTag] ?? 0
                tasteTagPages[tTag] = tPage + 1
                async let tasteFetch = fetchDirectRule34XXX(
                    tag: tTag,
                    blockedTags: blocked,
                    aiMode: aiMode,
                    sort: sort,
                    page: tPage,
                    credentials: credentials
                )
                async let mainFetch = fetchDirectRule34XXX(
                    tag: cleanTagString,
                    blockedTags: blocked,
                    aiMode: aiMode,
                    sort: sort,
                    page: page,
                    credentials: credentials
                )
                let (tastePosts, directPosts) = await (tasteFetch, mainFetch)
                let maxLen = max(tastePosts.count, directPosts.count)
                for idx in 0..<maxLen {
                    if idx < tastePosts.count, seen.insert(tastePosts[idx].id).inserted {
                        combined.append(tastePosts[idx])
                    }
                    if idx < directPosts.count, seen.insert(directPosts[idx].id).inserted {
                        combined.append(directPosts[idx])
                    }
                }
            } else {
                let directPosts = await fetchDirectRule34XXX(
                    tag: cleanTagString,
                    blockedTags: blocked,
                    aiMode: aiMode,
                    sort: sort,
                    page: page,
                    credentials: credentials
                )
                for p in directPosts where seen.insert(p.id).inserted {
                    combined.append(p)
                }
            }
        }

        // 2. Supplement ONLY from other explicit Booru engines (NEVER Reddit!)
        // Skip fallback boorus on specific tag searches if page > 0 and direct already returned 0 (prevents infinite empty-page spin!)
        if combined.count < 12 && (cleanTagString.isEmpty || page == 0) {
            let effectiveQuery = (combined.isEmpty && tags.count > 1) ? (tags.first ?? "") : cleanTagString
            let booruPosts = await fetchZeroAuthBooru(tag: effectiveQuery, blockedTags: blocked, aiMode: aiMode, sort: sort, page: page)
            for p in booruPosts where seen.insert(p.id).inserted {
                combined.append(p)
            }
        }

        if sort == "random" {
            combined.shuffle()
        }

        return GoonedFeedResponse(posts: combined, after: combined.isEmpty ? nil : "\(page + 1)")
    }

    // MARK: - Tier 1: Direct `api.rule34.xxx`

    private func fetchDirectRule34XXX(
        tag: String,
        blockedTags: [String] = [],
        aiMode: String = "hide",
        sort: String,
        page: Int,
        credentials: Rule34Credentials
    ) async -> [Gif] {
        var tagParts: [String] = []
        if !tag.isEmpty { tagParts.append(tag) }
        // Strictly explicit adult content only (-rating:safe -rating:questionable)
        tagParts.append("-rating:safe")
        tagParts.append("-rating:questionable")

        // R1: API-level AI filter
        let lowerTag = tag.lowercased()
        if aiMode == "hide" && !lowerTag.contains("ai_generated") {
            tagParts.append("-ai_generated")
            tagParts.append("-ai_assisted")
        } else if aiMode == "only" && !lowerTag.contains("ai_generated") {
            tagParts.append("ai_generated")
        }

        for b in blockedTags.prefix(8) where !b.isEmpty && !lowerTag.contains(b.lowercased()) {
            tagParts.append("-\(b.replacingOccurrences(of: " ", with: "_"))")
        }

        // Distinct sort behavior: Top (all-time score), Trending (recent high score), New (latest), Random
        switch sort {
        case "top":
            if !lowerTag.contains("sort:") { tagParts.append("sort:score:desc") }
        case "hot", "trending":
            if !lowerTag.contains("score:") { tagParts.append("score:>25") }
            if !lowerTag.contains("sort:") { tagParts.append("sort:id:desc") }
        case "random":
            if !lowerTag.contains("score:") { tagParts.append("score:>10") }
        default:
            break
        }
        let tagString = tagParts.joined(separator: " ")

        let effectivePage = sort == "random" ? Int.random(in: 0...40) : page
        var comps = URLComponents(string: "https://api.rule34.xxx/index.php")
        comps?.queryItems = [
            URLQueryItem(name: "page", value: "dapi"),
            URLQueryItem(name: "s", value: "post"),
            URLQueryItem(name: "q", value: "index"),
            URLQueryItem(name: "json", value: "1"),
            URLQueryItem(name: "limit", value: "40"),
            URLQueryItem(name: "pid", value: "\(effectivePage)"),
            URLQueryItem(name: "tags", value: tagString),
            URLQueryItem(name: "user_id", value: credentials.effectiveUserId),
            URLQueryItem(name: "api_key", value: credentials.effectiveApiKey)
        ]
        guard let url = comps?.url else { return [] }

        do {
            let (data, _) = try await session.data(from: url)
            return parseGelbooruStyleJSON(
                data: data,
                sourcePrefix: "r34",
                siteDomain: "rule34.xxx",
                basePermalink: "https://rule34.xxx/index.php?page=post&s=view&id=",
                aiMode: aiMode
            )
        } catch {
            return []
        }
    }

    // MARK: - Tier 2: Zero-Auth Explicit Booru JSON APIs (MP4 & High-Res Art, Parallel)

    private func fetchZeroAuthBooru(tag: String, blockedTags: [String] = [], aiMode: String = "hide", sort: String, page: Int) async -> [Gif] {
        let pageNum = page + 1
        var negs = blockedTags.prefix(5)
            .filter { !$0.isEmpty && !tag.lowercased().contains($0.lowercased()) }
            .map { "-\($0.replacingOccurrences(of: " ", with: "_"))" }
        if aiMode == "hide" {
            negs.append("-ai_generated")
        }
        let negBlock = negs.joined(separator: " ")
        let yandeTags = (tag.isEmpty ? "order:score rating:e" : "\(tag) rating:e") + (negBlock.isEmpty ? "" : " \(negBlock)")
        let gelTags = (tag.isEmpty ? "-rating:safe -rating:questionable" : "\(tag) -rating:safe -rating:questionable") + (negBlock.isEmpty ? "" : " \(negBlock)")

        async let yandeTask: [Gif] = {
            var comps = URLComponents(string: "https://yande.re/post.json")
            comps?.queryItems = [
                URLQueryItem(name: "limit", value: "20"),
                URLQueryItem(name: "page", value: "\(pageNum)"),
                URLQueryItem(name: "tags", value: yandeTags)
            ]
            guard let url = comps?.url,
                  let (data, _) = try? await self.session.data(from: url) else { return [] }
            return await self.parseMoebooruJSON(data: data, sourcePrefix: "r34y", aiMode: aiMode)
        }()

        async let hypTask: [Gif] = {
            var comps = URLComponents(string: "https://hypnohub.net/index.php")
            comps?.queryItems = [
                URLQueryItem(name: "page", value: "dapi"),
                URLQueryItem(name: "s", value: "post"),
                URLQueryItem(name: "q", value: "index"),
                URLQueryItem(name: "json", value: "1"),
                URLQueryItem(name: "limit", value: "20"),
                URLQueryItem(name: "pid", value: "\(page)"),
                URLQueryItem(name: "tags", value: gelTags)
            ]
            guard let url = comps?.url,
                  let (data, _) = try? await self.session.data(from: url) else { return [] }
            return await self.parseGelbooruStyleJSON(
                data: data,
                sourcePrefix: "r34h",
                siteDomain: "hypnohub.net",
                basePermalink: "https://hypnohub.net/index.php?page=post&s=view&id=",
                aiMode: aiMode
            )
        }()

        async let realTask: [Gif] = {
            var comps = URLComponents(string: "https://realbooru.com/index.php")
            comps?.queryItems = [
                URLQueryItem(name: "page", value: "dapi"),
                URLQueryItem(name: "s", value: "post"),
                URLQueryItem(name: "q", value: "index"),
                URLQueryItem(name: "json", value: "1"),
                URLQueryItem(name: "limit", value: "20"),
                URLQueryItem(name: "pid", value: "\(page)"),
                URLQueryItem(name: "tags", value: gelTags)
            ]
            guard let url = comps?.url,
                  let (data, _) = try? await self.session.data(from: url) else { return [] }
            return await self.parseGelbooruStyleJSON(
                data: data,
                sourcePrefix: "r34b",
                siteDomain: "realbooru.com",
                basePermalink: "https://realbooru.com/index.php?page=post&s=view&id=",
                aiMode: aiMode
            )
        }()

        let (y, h, r) = await (yandeTask, hypTask, realTask)
        return h + r + y
    }

    // MARK: - JSON Parsers (R1 AI Filter, R4 Fast Thumbnails & .webm Fix, R5 Entities & Empty URLs, R8 Full Tags)

    private func nonEmptyString(_ raw: Any?) -> String? {
        guard let s = raw as? String else { return nil }
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    private func parseGelbooruStyleJSON(
        data: Data,
        sourcePrefix: String,
        siteDomain: String,
        basePermalink: String,
        aiMode: String
    ) -> [Gif] {
        let rawArray: [[String: Any]]
        if let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            rawArray = arr
        } else if let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let arr = dict["post"] as? [[String: Any]] {
            rawArray = arr
        } else {
            return []
        }

        var posts: [Gif] = []
        for item in rawArray {
            if let rating = (item["rating"] as? String)?.lowercased(),
               rating == "s" || rating == "safe" || rating == "general" {
                continue
            }
            guard let rawFile = nonEmptyString(item["file_url"]) else { continue }
            let fileUrl = normalizeHTTPS(rawFile)
            let rawSample = nonEmptyString(item["sample_url"])
            let rawPreview = nonEmptyString(item["preview_url"])
            let sampleUrl = normalizeHTTPS(rawSample ?? fileUrl)
            let previewUrl = normalizeHTTPS(rawPreview ?? sampleUrl)

            let lower = fileUrl.lowercased().split(separator: "?").first.map(String.init) ?? fileUrl.lowercased()
            let sampleLower = sampleUrl.lowercased().split(separator: "?").first.map(String.init) ?? sampleUrl.lowercased()

            // R4 + VPS: Unlock 100% of .webm videos on iOS by routing through VPS H.264 MP4 transcoder!
            let isWebm = lower.hasSuffix(".webm")
            let isMp4 = lower.hasSuffix(".mp4") || lower.hasSuffix(".mov") || sampleLower.hasSuffix(".mp4")
            let transcodedWebmUrl: String? = (isWebm && !isMp4) ? Self.vpsWebmTranscodeURL(fileUrl) : nil
            let isVideo = isMp4 || (transcodedWebmUrl != nil)
            if isWebm && !isVideo {
                continue
            }
            let isGif = lower.hasSuffix(".gif")
            let isImage = !isWebm && (lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg") || lower.hasSuffix(".png") || lower.hasSuffix(".webp"))

            guard isVideo || isGif || isImage else { continue }

            let rawTags = Self.decodeHTMLEntities((item["tags"] as? String) ?? "")
            let allTags = rawTags
                .split(separator: " ")
                .map { String($0).lowercased() }
                .filter { !$0.isEmpty }

            // R1: Client-side AI safety net
            guard Self.matchesAIFilter(tags: allTags, mode: aiMode) else { continue }

            let splitTags = allTags.filter { !MediaMetaRegistry.isStopTag($0) }

            let playableVideoUrl: String?
            if isMp4 {
                playableVideoUrl = (lower.hasSuffix(".mp4") || lower.hasSuffix(".mov")) ? fileUrl : sampleUrl
            } else if let transcodedWebmUrl {
                playableVideoUrl = transcodedWebmUrl
            } else {
                playableVideoUrl = nil
            }
            let sampleIsFastImg = !isGif && !isVideo && (sampleLower.hasSuffix(".jpg") || sampleLower.hasSuffix(".jpeg") || sampleLower.hasSuffix(".png") || sampleLower.hasSuffix(".webp"))
            let preferredImageUrl = isGif ? fileUrl : (sampleIsFastImg ? sampleUrl : fileUrl)
            let effectiveThumbUrl = (previewUrl == fileUrl && !isVideo) ? Self.vpsThumbURL(previewUrl) : previewUrl

            let idVal: String
            if let i = item["id"] as? Int {
                idVal = "\(i)"
            } else if let s = item["id"] as? String, !s.isEmpty {
                idVal = s
            } else {
                idVal = UUID().uuidString
            }

            let score = (item["score"] as? Int) ?? Int((item["score"] as? String) ?? "0") ?? 0
            let width = (item["width"] as? Int) ?? Int((item["width"] as? String) ?? "0")
            let height = (item["height"] as? Int) ?? Int((item["height"] as? String) ?? "0")
            let owner = nonEmptyString(item["owner"]) ?? "rule34"
            let originalSource = nonEmptyString(item["source"])
            let postId = "\(sourcePrefix)_\(idVal)"

            if !splitTags.isEmpty {
                MediaMetaRegistry.register(postId: postId, tags: Array(splitTags.prefix(18)), creatorName: owner)
            }
            MediaMetaRegistry.registerRule34Meta(
                postId: postId,
                allTags: allTags,
                originalFileUrl: fileUrl,
                originalSourceUrl: originalSource
            )

            let topTags = splitTags.prefix(8).map { "#\($0)" }.joined(separator: " ")
            let mediaType: String = isVideo ? "video" : (isGif ? "gif" : "image")

            posts.append(
                Gif(
                    id: postId,
                    title: topTags,
                    author: owner,
                    subreddit: siteDomain,
                    upvotes: score,
                    duration: nil,
                    width: width,
                    height: height,
                    mediaType: mediaType,
                    mediaUrl: playableVideoUrl ?? preferredImageUrl,
                    muxedUrl: playableVideoUrl,
                    muxedUrlHd: playableVideoUrl,
                    hlsUrl: nil,
                    posterUrl: effectiveThumbUrl,
                    thumbnailUrl: effectiveThumbUrl,
                    sourceUrl: "\(basePermalink)\(idVal)",
                    permalink: "\(basePermalink)\(idVal)",
                    createdUtc: nil
                )
            )
        }
        return posts
    }

    private func parseMoebooruJSON(data: Data, sourcePrefix: String, aiMode: String) -> [Gif] {
        guard let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }
        var posts: [Gif] = []
        for item in arr {
            if let rating = (item["rating"] as? String)?.lowercased(),
               rating == "s" || rating == "safe" || rating == "general" {
                continue
            }
            guard let rawFile = nonEmptyString(item["file_url"]) ?? nonEmptyString(item["jpeg_url"]) ?? nonEmptyString(item["sample_url"]) else {
                continue
            }
            let fileUrl = normalizeHTTPS(rawFile)
            let sampleUrl = normalizeHTTPS(nonEmptyString(item["sample_url"]) ?? nonEmptyString(item["jpeg_url"]) ?? fileUrl)
            let previewUrl = normalizeHTTPS(nonEmptyString(item["preview_url"]) ?? sampleUrl)

            let lower = fileUrl.lowercased().split(separator: "?").first.map(String.init) ?? fileUrl.lowercased()
            let sampleLower = sampleUrl.lowercased().split(separator: "?").first.map(String.init) ?? sampleUrl.lowercased()
            let isWebm = lower.hasSuffix(".webm")
            let isMp4 = lower.hasSuffix(".mp4") || lower.hasSuffix(".mov") || sampleLower.hasSuffix(".mp4")
            let transcodedWebmUrl: String? = (isWebm && !isMp4) ? Self.vpsWebmTranscodeURL(fileUrl) : nil
            let isVideo = isMp4 || (transcodedWebmUrl != nil)
            if isWebm && !isVideo { continue }
            let isGif = lower.hasSuffix(".gif")
            let isImage = !isWebm && (isGif || lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg") || lower.hasSuffix(".png") || lower.hasSuffix(".webp"))
            guard isVideo || isImage else { continue }

            let rawTags = Self.decodeHTMLEntities((item["tags"] as? String) ?? "")
            let allTags = rawTags.split(separator: " ").map { String($0).lowercased() }.filter { !$0.isEmpty }
            guard Self.matchesAIFilter(tags: allTags, mode: aiMode) else { continue }

            let splitTags = allTags.filter { !MediaMetaRegistry.isStopTag($0) }
            let idVal = (item["id"] as? Int).map { "\($0)" } ?? UUID().uuidString
            let score = (item["score"] as? Int) ?? 0
            let width = item["width"] as? Int
            let height = item["height"] as? Int
            let author = nonEmptyString(item["author"]) ?? "yande.re"
            let originalSource = nonEmptyString(item["source"])
            let postId = "\(sourcePrefix)_\(idVal)"

            if !splitTags.isEmpty {
                MediaMetaRegistry.register(postId: postId, tags: Array(splitTags.prefix(18)), creatorName: author)
            }
            MediaMetaRegistry.registerRule34Meta(
                postId: postId,
                allTags: allTags,
                originalFileUrl: fileUrl,
                originalSourceUrl: originalSource
            )

            let topTags = splitTags.prefix(8).map { "#\($0)" }.joined(separator: " ")
            let preferredImage = isGif ? fileUrl : sampleUrl
            let playableVideoUrl: String?
            if isMp4 {
                playableVideoUrl = (lower.hasSuffix(".mp4") || lower.hasSuffix(".mov")) ? fileUrl : sampleUrl
            } else if let transcodedWebmUrl {
                playableVideoUrl = transcodedWebmUrl
            } else {
                playableVideoUrl = nil
            }
            let effectiveThumbUrl = (previewUrl == fileUrl && !isVideo) ? Self.vpsThumbURL(previewUrl) : previewUrl
            let mediaType: String = isVideo ? "video" : (isGif ? "gif" : "image")

            posts.append(
                Gif(
                    id: postId,
                    title: topTags,
                    author: author,
                    subreddit: "yande.re",
                    upvotes: score,
                    duration: nil,
                    width: width,
                    height: height,
                    mediaType: mediaType,
                    mediaUrl: playableVideoUrl ?? preferredImage,
                    muxedUrl: playableVideoUrl,
                    muxedUrlHd: playableVideoUrl,
                    hlsUrl: nil,
                    posterUrl: effectiveThumbUrl,
                    thumbnailUrl: effectiveThumbUrl,
                    sourceUrl: "https://yande.re/post/show/\(idVal)",
                    permalink: "https://yande.re/post/show/\(idVal)",
                    createdUtc: nil
                )
            )
        }
        return posts
    }

    /// R5: Normalizes protocol AND percent-encodes raw spaces / Unicode characters (e.g. yande.re URLs).
    private func normalizeHTTPS(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("//") { s = "https:\(s)" }
        else if s.hasPrefix("http://") { s = "https://" + s.dropFirst(7) }
        if URL(string: s) == nil, let escaped = s.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) {
            return escaped
        }
        return s
    }
}

// MARK: - R2: Rule34Video.com Native Engine (`Rule34VideoAPI`)

actor Rule34VideoAPI {
    static let shared = Rule34VideoAPI()

    private var resolvedCache: [String: URL] = [:]

    private struct VPSFeedResponse: Decodable {
        let ok: Bool?
        let items: [VPSFeedItem]?
    }

    private struct VPSFeedItem: Decodable {
        let id: String?
        let videoId: String?
        let title: String?
        let pageUrl: String?
        let thumbUrl: String?
        let durationText: String?
    }

    private struct VPSResolveResponse: Decodable {
        let ok: Bool?
        let mp4Url: String?
        let title: String?
        let duration: Double?
        let thumbUrl: String?
    }

    private let vpsSession: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 8
        cfg.timeoutIntervalForResource = 12
        cfg.httpAdditionalHeaders = [
            "User-Agent": "FapFeed-iOS/2.0",
            "Accept": "application/json"
        ]
        return URLSession(configuration: cfg)
    }()

    private let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 16
        cfg.httpAdditionalHeaders = [
            "User-Agent": Config.userAgent,
            "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
            "Accept-Language": "en-US,en;q=0.9",
            "Referer": "https://rule34video.com/"
        ]
        return URLSession(configuration: cfg)
    }()

    /// Fetches Latest, Top Rated, Most Popular, or Search results from `rule34video.com` (VPS Redis cache first, direct scrape fallback).
    func fetchFeed(query: String?, sort: String, page: Int) async -> [Gif] {
        let p = max(1, page)
        let cleanedQuery = Self.cleanSearchQuery(query)
        let aiMode = await MainActor.run { UserStore.shared.data.r34AiFilterMode }

        // 1. Fast Redis-cached VPS scraper (<150ms, 5s timeout)
        let vpsSort: String
        switch sort {
        case "top": vpsSort = "top"
        case "hot", "trending": vpsSort = "popular"
        default: vpsSort = "latest"
        }
        var vpsComps = URLComponents(string: "\(Rule34API.vpsBase)/v1/scrape/rule34video")
        var qItems = [
            URLQueryItem(name: "sort", value: vpsSort),
            URLQueryItem(name: "page", value: "\(p)")
        ]
        if !cleanedQuery.isEmpty {
            qItems.append(URLQueryItem(name: "q", value: cleanedQuery))
        }
        vpsComps?.queryItems = qItems

        if let vpsUrl = vpsComps?.url {
            var req = URLRequest(url: vpsUrl)
            req.timeoutInterval = 5
            if let (data, resp) = try? await vpsSession.data(for: req),
               let http = resp as? HTTPURLResponse,
               http.statusCode == 200,
               let decoded = try? JSONDecoder().decode(VPSFeedResponse.self, from: data),
               decoded.ok == true,
               let items = decoded.items,
               !items.isEmpty {
                var seen = Set<String>()
                var posts: [Gif] = []
                for item in items {
                    guard let pageUrl = item.pageUrl, !pageUrl.isEmpty,
                          let thumb = item.thumbUrl, !thumb.isEmpty else { continue }
                    let vidId = (item.videoId?.isEmpty == false)
                        ? item.videoId!
                        : (item.id?.replacingOccurrences(of: "r34v_", with: "") ?? "")
                    guard !vidId.isEmpty, seen.insert(vidId).inserted else { continue }

                    let rawTitle = (item.title?.isEmpty == false) ? item.title! : "Rule34Video #\(vidId)"
                    let title = Rule34API.decodeHTMLEntities(rawTitle).trimmingCharacters(in: .whitespacesAndNewlines)

                    let titleLower = title.lowercased()
                    let titleTags = titleLower
                        .components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_")).inverted)
                        .filter { !$0.isEmpty }
                    if aiMode == "hide" && (titleLower.contains("[ai]") || titleLower.contains("ai generated") || !Set(titleTags).isDisjoint(with: Rule34API.aiBlockTags)) {
                        continue
                    }

                    let postId = (item.id?.isEmpty == false) ? item.id! : "r34v_\(vidId)"
                    if !titleTags.isEmpty {
                        MediaMetaRegistry.register(postId: postId, tags: Array(titleTags.prefix(12)), creatorName: "rule34video")
                    }

                    posts.append(
                        Gif(
                            id: postId,
                            title: title,
                            author: "rule34video",
                            subreddit: "rule34video.com",
                            upvotes: nil,
                            duration: parseDuration(item.durationText),
                            width: 1280,
                            height: 720,
                            mediaType: "video",
                            mediaUrl: nil,
                            muxedUrl: nil,
                            muxedUrlHd: nil,
                            hlsUrl: nil,
                            posterUrl: thumb,
                            thumbnailUrl: thumb,
                            sourceUrl: pageUrl,
                            permalink: pageUrl,
                            createdUtc: nil
                        )
                    )
                }
                if !posts.isEmpty {
                    return posts
                }
            }
        }

        // 2. Seamless fallback to direct rule34video.com HTML scraping
        let urlString: String
        if !cleanedQuery.isEmpty,
           let encoded = cleanedQuery.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) {
            let slug = encoded.replacingOccurrences(of: "%20", with: "-")
            urlString = p <= 1
                ? "https://rule34video.com/search/\(slug)/"
                : "https://rule34video.com/search/\(slug)/\(p)/"
        } else {
            switch sort {
            case "top":
                urlString = p <= 1 ? "https://rule34video.com/top-rated/" : "https://rule34video.com/top-rated/\(p)/"
            case "hot", "trending":
                urlString = p <= 1 ? "https://rule34video.com/most-popular/" : "https://rule34video.com/most-popular/\(p)/"
            default:
                urlString = p <= 1 ? "https://rule34video.com/latest-updates/" : "https://rule34video.com/latest-updates/\(p)/"
            }
        }
        guard let url = URL(string: urlString) else { return [] }
        do {
            let (data, _) = try await session.data(from: url)
            guard let html = String(data: data, encoding: .utf8) else { return [] }
            return parseListingHTML(html, aiMode: aiMode)
        } catch {
            return []
        }
    }

    /// Auto-converts Rule34 underscore tags (`overwatch_mercy`) to spaces and strips `-neg` / `score:` operators.
    nonisolated static func cleanSearchQuery(_ raw: String?) -> String {
        guard let raw else { return "" }
        let tokens = Rule34API.parseTags(raw).filter { tok in
            !tok.hasPrefix("-") && !tok.contains(":") && tok != "mp4" && tok != "video" && tok != "animated"
        }
        return tokens
            .map { $0.replacingOccurrences(of: "_", with: " ") }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func parseListingHTML(_ html: String, aiMode: String) -> [Gif] {
        // Match video cards linking to https://rule34video.com/video/{id}/{slug}/
        guard let cardRegex = try? NSRegularExpression(
            pattern: #"<a[^>]+href="(https://rule34video\.com/video/(\d+)/[^"]*)"[^>]*>([\s\S]*?)</a>"#,
            options: [.caseInsensitive]
        ) else { return [] }

        let ns = html as NSString
        let matches = cardRegex.matches(in: html, range: NSRange(location: 0, length: ns.length))
        var seen = Set<String>()
        var posts: [Gif] = []

        for m in matches {
            let pageUrl = ns.substring(with: m.range(at: 1))
            let vidId = ns.substring(with: m.range(at: 2))
            guard seen.insert(vidId).inserted else { continue }
            let inner = ns.substring(with: m.range(at: 3))

            // Title from title="..." or alt="..."
            let fullMatchStr = ns.substring(with: m.range)
            let rawTitle = firstCapture(#"title="([^"]+)""#, in: fullMatchStr)
                ?? firstCapture(#"alt="([^"]+)""#, in: inner)
                ?? "Rule34Video #\(vidId)"
            let title = Rule34API.decodeHTMLEntities(rawTitle).trimmingCharacters(in: .whitespacesAndNewlines)

            // AI filter check on title
            let titleLower = title.lowercased()
            let titleTags = titleLower.components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_")).inverted).filter { !$0.isEmpty }
            if aiMode == "hide" && (titleLower.contains("[ai]") || titleLower.contains("ai generated") || !Set(titleTags).isDisjoint(with: Rule34API.aiBlockTags)) {
                continue
            }

            // Poster image from data-original / data-webp / src
            let rawThumb = firstCapture(#"data-original="(https?://[^"]+)""#, in: inner)
                ?? firstCapture(#"data-webp="(https?://[^"]+)""#, in: inner)
                ?? firstCapture(#"<img[^>]+src="(https?://[^"]+)""#, in: inner)
            guard let thumb = rawThumb, !thumb.isEmpty else { continue }

            // Duration e.g. <div class="time">02:45</div>
            let durStr = firstCapture(#"class="[^"]*(?:time|duration)[^"]*"[^>]*>\s*([0-9:]+)\s*<"#, in: inner)
            let duration = parseDuration(durStr)

            // Views / score if present
            let viewsStr = firstCapture(#"class="[^"]*views[^"]*"[^>]*>\s*([0-9.,KkMm]+)"#, in: inner)
            let upvotes = parseCompactInt(viewsStr)

            let postId = "r34v_\(vidId)"
            if !titleTags.isEmpty {
                MediaMetaRegistry.register(postId: postId, tags: Array(titleTags.prefix(12)), creatorName: "rule34video")
            }

            posts.append(
                Gif(
                    id: postId,
                    title: title,
                    author: "rule34video",
                    subreddit: "rule34video.com",
                    upvotes: upvotes,
                    duration: duration,
                    width: 1280,
                    height: 720,
                    mediaType: "video",
                    mediaUrl: nil, // Lazy resolved via Rule34VideoAPI.shared.resolveVideo(for:)
                    muxedUrl: nil,
                    muxedUrlHd: nil,
                    hlsUrl: nil,
                    posterUrl: thumb,
                    thumbnailUrl: thumb,
                    sourceUrl: pageUrl,
                    permalink: pageUrl,
                    createdUtc: nil
                )
            )
        }
        return posts
    }

    /// Lazy MP4 resolution: tries 15-min Redis-cached VPS resolver first, then falls back to direct `flashvars` + KVS de-obfuscation.
    func resolveVideo(for post: Gif, hd: Bool = true) async -> URL? {
        if let cached = resolvedCache[post.id] { return cached }
        guard let pageStr = post.permalink ?? post.sourceUrl,
              let url = URL(string: pageStr) else { return nil }

        // 1. Try Redis-cached VPS resolver first
        if let encodedPage = pageStr.addingPercentEncoding(withAllowedCharacters: Rule34API.strictQueryValueAllowed),
           let vpsUrl = URL(string: "\(Rule34API.vpsBase)/v1/scrape/rule34video/resolve?url=\(encodedPage)") {
            var req = URLRequest(url: vpsUrl)
            req.timeoutInterval = 8
            if let (data, resp) = try? await vpsSession.data(for: req),
               let http = resp as? HTTPURLResponse,
               http.statusCode == 200,
               let decoded = try? JSONDecoder().decode(VPSResolveResponse.self, from: data),
               decoded.ok == true,
               let mp4Str = decoded.mp4Url?.trimmingCharacters(in: .whitespacesAndNewlines),
               mp4Str.hasPrefix("http"),
               let bestURL = URL(string: mp4Str) {
                resolvedCache[post.id] = bestURL
                if resolvedCache.count > 300, let firstKey = resolvedCache.keys.first {
                    resolvedCache.removeValue(forKey: firstKey)
                }
                return bestURL
            }
        }

        // 2. Seamless fallback to direct HTML flashvars parsing
        do {
            let (data, _) = try await session.data(from: url)
            guard let html = String(data: data, encoding: .utf8) else { return nil }

            let licenseCode = firstCapture(#"license_code\s*:\s*['"]([^'"]+)['"]"#, in: html) ?? ""
            var candidates: [(quality: Int, url: String)] = []

            let flashKeys = [
                ("video_alt_url3", 2160),
                ("video_alt_url2", 1080),
                ("video_alt_url", 720),
                ("video_url", 480)
            ]
            for (key, q) in flashKeys {
                if let rawVal = firstCapture("\(key)\\s*:\\s*['\"]([^'\"]+)['\"]", in: html) {
                    let decoded = decodeKVSUrl(rawVal, licenseCode: licenseCode)
                    if decoded.hasPrefix("http") {
                        candidates.append((q, decoded))
                    }
                }
            }

            // Fallback: direct get_file / .mp4 links in HTML (download buttons or <source>)
            if let mp4Regex = try? NSRegularExpression(pattern: #"(https://rule34video\.com/get_file/[^"'<\s]+\.mp4[^"'<\s]*)"#, options: [.caseInsensitive]) {
                let ns = html as NSString
                for m in mp4Regex.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
                    let u = ns.substring(with: m.range(at: 1)).replacingOccurrences(of: "&amp;", with: "&")
                    let q = u.contains("2160") ? 2160 : (u.contains("1080") ? 1080 : (u.contains("720") ? 720 : 480))
                    candidates.append((q, u))
                }
            }

            // Also extract page tags for the rich inspector (R8)
            if let tagRegex = try? NSRegularExpression(pattern: #"https://rule34video\.com/tags/([^/"']+)/"#, options: [.caseInsensitive]) {
                let ns = html as NSString
                var extractedTags: [String] = []
                var seenT = Set<String>()
                for m in tagRegex.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
                    let t = ns.substring(with: m.range(at: 1)).replacingOccurrences(of: "-", with: "_").lowercased()
                    if !t.isEmpty && seenT.insert(t).inserted { extractedTags.append(t) }
                }
                if !extractedTags.isEmpty {
                    MediaMetaRegistry.register(postId: post.id, tags: Array(extractedTags.prefix(18)))
                    MediaMetaRegistry.registerRule34Meta(postId: post.id, allTags: extractedTags)
                }
            }

            // Dedupe & sort by quality preference
            var seenURLs = Set<String>()
            let unique = candidates
                .filter { seenURLs.insert($0.url).inserted }
                .sorted { hd ? ($0.quality > $1.quality) : ($0.quality < $1.quality) }

            let allStrings = unique.map(\.url)
            if allStrings.count > 1 {
                MediaMetaRegistry.register(postId: post.id, extraVideoURLs: Array(allStrings.dropFirst()))
            }

            if let bestStr = allStrings.first, let bestURL = URL(string: bestStr) {
                resolvedCache[post.id] = bestURL
                if resolvedCache.count > 300, let firstKey = resolvedCache.keys.first {
                    resolvedCache.removeValue(forKey: firstKey)
                }
                return bestURL
            }
        } catch {
            return nil
        }
        return nil
    }

    /// Standard KVS `function/0/` URL de-obfuscation algorithm.
    private func decodeKVSUrl(_ raw: String, licenseCode: String) -> String {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.hasPrefix("function/0/") else { return cleaned }
        let stripped = String(cleaned.dropFirst("function/0/".count))
        guard !licenseCode.isEmpty else { return stripped }

        let parts = stripped.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 6 else { return stripped }

        var hash = Array(parts[5])
        guard hash.count >= 32 else { return stripped }

        // Derive permutation digits from licenseCode
        let digits = licenseCode.filter { $0.isNumber }
        var nums: [Int] = []
        for ch in digits {
            let v = Int(String(ch)) ?? 0
            nums.append(v == 0 ? 1 : v)
        }
        guard !nums.isEmpty else { return stripped }

        let half = max(1, nums.count / 2)
        let firstHalf = nums.prefix(half).map(String.init).joined()
        let secondHalf = nums.dropFirst(half).map(String.init).joined()
        let diff = abs((Int(firstHalf) ?? 0) - (Int(secondHalf) ?? 0)) * 2
        let diffChars = Array(String(diff))
        var perm: [Int] = []
        for i in 0..<16 {
            let dVal = Int(String(diffChars[i % diffChars.count])) ?? 0
            let nVal = nums[i % nums.count]
            perm.append((dVal + nVal) % 16)
        }

        // Unshuffle first 32 characters in reverse
        for i in stride(from: 31, through: 0, by: -1) {
            var j = i
            for k in i..<32 {
                j += perm[k % perm.count]
            }
            j %= 32
            hash.swapAt(i, j)
        }

        var rebuilt = parts
        rebuilt[5] = String(hash)
        return rebuilt.joined(separator: "/")
    }

    private func firstCapture(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let ns = text as NSString
        guard let m = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges > 1, m.range(at: 1).location != NSNotFound else { return nil }
        return ns.substring(with: m.range(at: 1))
    }

    private func parseDuration(_ str: String?) -> Double? {
        guard let str else { return nil }
        let parts = str.split(separator: ":").compactMap { Double($0) }
        if parts.count == 2 { return parts[0] * 60 + parts[1] }
        if parts.count == 3 { return parts[0] * 3600 + parts[1] * 60 + parts[2] }
        return nil
    }

    private func parseCompactInt(_ str: String?) -> Int? {
        guard let str else { return nil }
        let clean = str.trimmingCharacters(in: .whitespacesAndNewlines).uppercased().replacingOccurrences(of: ",", with: "")
        if clean.hasSuffix("M"), let v = Double(clean.dropLast()) { return Int(v * 1_000_000) }
        if clean.hasSuffix("K"), let v = Double(clean.dropLast()) { return Int(v * 1_000) }
        return Int(clean)
    }
}

// MARK: - Optional Rule34.xxx API Key Sheet (`Rule34KeySheet`)

struct Rule34KeySheet: View {
    @EnvironmentObject var store: UserStore
    @Environment(\.dismiss) private var dismiss

    @State private var userId: String = ""
    @State private var apiKey: String = ""
    @State private var showWebAccount = false

    var body: some View {
        NavigationStack {
            ZStack {
                Color.clear.liquidGlassBackground(tinted: store.data.settings.tintedGlass)

                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text("Rule34.xxx API Setup")
                            .font(.system(size: 20, weight: .bold))
                        Spacer()
                        Button { dismiss() } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 14, weight: .bold))
                                .frame(width: 34, height: 34)
                                .liquidGlassCircle()
                        }
                    }

                    Text("Direct authenticated rule34.xxx DAPI is enabled by default. Sign in below to auto-fill your custom User ID & API Key, or enter them manually.")
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.75))

                    HStack(spacing: 10) {
                        Circle()
                            .fill(store.data.r34Credentials.hasCustomCredentials ? Color.cyan : Color(red: 0.45, green: 0.92, blue: 0.55))
                            .frame(width: 8, height: 8)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(store.data.r34Credentials.hasCustomCredentials ? "Custom Credentials Active" : "Built-In Default Credentials Active")
                                .font(.system(size: 13.5, weight: .bold))
                            Text("User ID: \(store.data.r34Credentials.effectiveUserId) · Stored in iOS Keychain")
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.66))
                        }
                        Spacer()
                        if store.data.r34Credentials.hasCustomCredentials {
                            Button {
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                store.data.r34Credentials.resetToDefault()
                                userId = ""
                                apiKey = ""
                            } label: {
                                Text("Use Default")
                                    .font(.caption.bold())
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .liquidGlassCapsule()
                            }
                        }
                    }
                    .padding(12)
                    .liquidGlassCard(cornerRadius: 16)

                    VStack(alignment: .leading, spacing: 10) {
                        TextField("Custom User ID (leave blank for default)", text: $userId)
                            .keyboardType(.asciiCapable)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .font(.system(size: 14, design: .monospaced))
                            .padding(12)
                            .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))

                        SecureField("Custom API Key (stored securely in Keychain)", text: $apiKey)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .font(.system(size: 14, design: .monospaced))
                            .padding(12)
                            .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))

                        HStack(spacing: 10) {
                            Button {
                                let cleanUid = userId.trimmingCharacters(in: .whitespacesAndNewlines)
                                let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
                                if cleanUid.isEmpty && cleanKey.isEmpty {
                                    store.data.r34Credentials.resetToDefault()
                                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                                    dismiss()
                                } else if !cleanUid.isEmpty && !cleanKey.isEmpty {
                                    store.data.r34Credentials.setCustom(userId: cleanUid, apiKey: cleanKey)
                                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                                    dismiss()
                                } else {
                                    UINotificationFeedbackGenerator().notificationOccurred(.warning)
                                }
                            } label: {
                                Text(userId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Use Default API" : "Save Custom API")
                                    .font(.system(size: 14, weight: .bold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 11)
                                    .liquidGlassCapsule(active: true)
                            }

                            Button {
                                withAnimation { showWebAccount.toggle() }
                            } label: {
                                Text(showWebAccount ? "Hide Web" : "Open rule34.xxx")
                                    .font(.system(size: 14, weight: .bold))
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 11)
                                    .liquidGlassCapsule()
                            }
                        }
                    }
                    .padding(14)
                    .liquidGlassCard(cornerRadius: 18)

                    if showWebAccount {
                        Rule34AccountWebView(userId: $userId, apiKey: $apiKey)
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    } else {
                        Spacer()
                    }
                }
                .padding(16)
                .foregroundStyle(.white)
            }
            .onAppear {
                userId = store.data.r34Credentials.userId
                apiKey = store.data.r34Credentials.apiKey
            }
        }
    }
}

/// R10: Wired `WKNavigationDelegate` + JS auto-extraction of `user_id` & `api_key` on `rule34.xxx`.
struct Rule34AccountWebView: UIViewRepresentable {
    @Binding var userId: String
    @Binding var apiKey: String

    func makeCoordinator() -> Coordinator {
        Coordinator(userId: $userId, apiKey: $apiKey)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let wv = WKWebView(frame: .zero, configuration: config)
        wv.customUserAgent = Config.userAgent
        wv.navigationDelegate = context.coordinator
        if let url = URL(string: "https://rule34.xxx/index.php?page=account&s=options") {
            wv.load(URLRequest(url: url))
        }
        return wv
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        @Binding var userId: String
        @Binding var apiKey: String

        init(userId: Binding<String>, apiKey: Binding<String>) {
            _userId = userId
            _apiKey = apiKey
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            let js = """
            (function() {
                var txt = document.body ? document.body.innerText : '';
                var html = document.documentElement ? document.documentElement.innerHTML : '';
                var uidMatch = (txt + ' ' + html).match(/user_id=(\\d+)/i);
                var keyMatch = (txt + ' ' + html).match(/api_key=([a-zA-Z0-9]{20,})/i);
                return {
                    uid: uidMatch ? uidMatch[1] : '',
                    key: keyMatch ? keyMatch[1] : ''
                };
            })();
            """
            webView.evaluateJavaScript(js) { [weak self] result, _ in
                guard let self, let dict = result as? [String: Any] else { return }
                let uid = (dict["uid"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let key = (dict["key"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !uid.isEmpty, !key.isEmpty else { return }
                DispatchQueue.main.async {
                    self.userId = uid
                    self.apiKey = key
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                }
            }
        }
    }
}
