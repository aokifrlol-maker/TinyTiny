import SwiftUI
import WebKit

// MARK: - Pixiv & Pixiv FANBOX Session

struct PixivSession: Codable, Equatable {
    var phpSessId: String = ""
    var fanboxSessId: String = ""
    var userId: String = ""
    var screenName: String = ""
    var mixIntoForYou: Bool = true

    var isConnected: Bool {
        !phpSessId.isEmpty || !fanboxSessId.isEmpty
    }

    enum CodingKeys: String, CodingKey {
        case phpSessId, fanboxSessId, userId, screenName, mixIntoForYou
    }

    init(
        phpSessId: String = "",
        fanboxSessId: String = "",
        userId: String = "",
        screenName: String = "",
        mixIntoForYou: Bool = true
    ) {
        self.phpSessId = phpSessId
        self.fanboxSessId = fanboxSessId
        self.userId = userId
        self.screenName = screenName
        self.mixIntoForYou = mixIntoForYou
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        phpSessId = (try? c.decodeIfPresent(String.self, forKey: .phpSessId)) ?? ""
        fanboxSessId = (try? c.decodeIfPresent(String.self, forKey: .fanboxSessId)) ?? ""
        userId = (try? c.decodeIfPresent(String.self, forKey: .userId)) ?? ""
        screenName = (try? c.decodeIfPresent(String.self, forKey: .screenName)) ?? ""
        mixIntoForYou = (try? c.decodeIfPresent(Bool.self, forKey: .mixIntoForYou)) ?? true
    }
}

// MARK: - Pixiv Sub-Channels

enum PixivSubChannel: String, CaseIterable, Identifiable, Hashable {
    case forYou = "foryou"
    case following = "following"
    case ranking = "ranking"
    case fanbox = "fanbox"
    case bookmarks = "bookmarks"
    case ugoira = "ugoira"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .forYou: return "For You"
        case .following: return "Following"
        case .ranking: return "Ranking"
        case .fanbox: return "FANBOX"
        case .bookmarks: return "Bookmarks"
        case .ugoira: return "Ugoira"
        }
    }

    var apiOp: String {
        switch self {
        case .forYou: return "recommended"
        case .following: return "following"
        case .ranking: return "ranking"
        case .fanbox: return "discover"
        case .bookmarks: return "bookmarks"
        case .ugoira: return "ugoira"
        }
    }
}

// MARK: - Thread-Safe Session Cookie Cache (for nonisolated MediaHeaders)

final class PixivSessionCache: @unchecked Sendable {
    static let shared = PixivSessionCache()

    private let lock = NSLock()
    private var _phpSessId: String = ""
    private var _fanboxSessId: String = ""

    private init() {}

    static var phpSessId: String {
        shared.lock.lock()
        defer { shared.lock.unlock() }
        return shared._phpSessId
    }

    static var fanboxSessId: String {
        shared.lock.lock()
        defer { shared.lock.unlock() }
        return shared._fanboxSessId
    }

    static func update(phpSessId: String, fanboxSessId: String) {
        shared.lock.lock()
        shared._phpSessId = phpSessId.trimmingCharacters(in: .whitespacesAndNewlines)
        shared._fanboxSessId = fanboxSessId.trimmingCharacters(in: .whitespacesAndNewlines)
        shared.lock.unlock()
    }
}

private final class PixivUserIdsCache: @unchecked Sendable {
    static let shared = PixivUserIdsCache()

    private let lock = NSLock()
    private var entries: [String: (ids: [String], expiresAt: TimeInterval)] = [:]

    private init() {}

    func get(_ userId: String) -> [String]? {
        let now = Date().timeIntervalSince1970
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries[userId] else { return nil }
        if entry.expiresAt <= now {
            entries.removeValue(forKey: userId)
            return nil
        }
        return entry.ids
    }

    func set(_ userId: String, ids: [String], ttl: TimeInterval = 300) {
        let exp = Date().timeIntervalSince1970 + ttl
        lock.lock()
        if entries.count >= 64 {
            entries.removeAll(keepingCapacity: true)
        }
        entries[userId] = (ids, exp)
        lock.unlock()
    }
}

// MARK: - Pixiv & FANBOX Direct On-Device API Client

enum PixivAPI {
    private static let pixivUserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    private static let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 25
        cfg.httpShouldSetCookies = false
        cfg.httpCookieAcceptPolicy = .never
        return URLSession(configuration: cfg)
    }()

    private static let uriComponentAllowed: CharacterSet = {
        var cs = CharacterSet.alphanumerics
        cs.insert(charactersIn: "-_.~")
        return cs
    }()

    // MARK: - EN <-> JP Tag Translation Bridge

    private static let enToJpTags: [String: String] = [
        "milf": "熟女",
        "mature": "人妻",
        "housewife": "人妻",
        "mom": "母親",
        "big_breasts": "巨乳",
        "boobs": "巨乳",
        "tits": "巨乳",
        "huge_breasts": "爆乳",
        "busty": "巨乳",
        "paizuri": "パイズリ",
        "titfuck": "パイズリ",
        "ass": "お尻",
        "big_ass": "巨尻",
        "booty": "巨尻",
        "thick": "むちむち",
        "thighs": "太もも",
        "curvy": "むちむち",
        "bbw": "ぽっちゃり",
        "petite": "貧乳",
        "flat_chest": "貧乳",
        "futanari": "ふたなり",
        "futa": "ふたなり",
        "femboy": "男の娘",
        "trap": "男の娘",
        "trans": "ニューハーフ",
        "yuri": "百合",
        "lesbian": "百合",
        "anal": "アナル",
        "blowjob": "フェラ",
        "oral": "フェラ",
        "deepthroat": "イラマチオ",
        "handjob": "手コキ",
        "footjob": "足コキ",
        "feet": "足裏",
        "creampie": "中出し",
        "cum": "精液",
        "bukkake": "ぶっかけ",
        "facial": "顔射",
        "ahegao": "アヘ顔",
        "orgasm": "絶頂",
        "masturbation": "オナニー",
        "solo": "ソロ",
        "threesome": "3P",
        "group": "乱交",
        "gangbang": "輪姦",
        "harem": "ハーレム",
        "bondage": "拘束",
        "bdsm": "SM",
        "tentacles": "触手",
        "monster": "モンスター",
        "elf": "エルフ",
        "catgirl": "猫耳",
        "neko": "猫耳",
        "bunny_girl": "バニーガール",
        "maid": "メイド",
        "nurse": "ナース",
        "teacher": "女教師",
        "office_lady": "OL",
        "swimsuit": "水着",
        "bikini": "ビキニ",
        "lingerie": "下着",
        "stockings": "ストッキング",
        "pantyhose": "タイツ",
        "cosplay": "コスプレ",
        "schoolgirl": "制服",
        "uniform": "制服",
        "gym": "ブルマ",
        "latex": "ラテックス",
        "pov": "主観",
        "doggy": "後背位",
        "cowgirl": "騎乗位",
        "missionary": "正常位",
        "pregnant": "妊婦",
        "lactation": "母乳",
        "hypnosis": "催眠",
        "mind_break": "堕ち",
        "netorare": "NTR",
        "ntr": "NTR",
        "cheating": "浮気",
        "public": "露出",
        "outdoor": "野外",
        "beach": "ビーチ",
        "bath": "お風呂",
        "onsen": "温泉",
        "blonde": "金髪",
        "redhead": "赤髪",
        "brunette": "黒髪",
        "silver_hair": "銀髪",
        "pink_hair": "ピンク髪",
        "dark_skin": "褐色",
        "tan": "日焼け",
        "gyaru": "ギャル",
        "goth": "ゴスロリ",
        "demon": "悪魔",
        "succubus": "サキュバス",
        "angel": "天使",
        "vampire": "吸血鬼",
        "witch": "魔女",
        "genshin": "原神",
        "pokemon": "ポケモン",
        "zelda": "ゼルダの伝説",
        "overwatch": "オーバーウォッチ",
        "naruto": "NARUTO",
        "one_piece": "ワンピース",
        "bleach": "BLEACH",
        "blue_archive": "ブルーアーカイブ",
        "azur_lane": "アズールレーン",
        "fate": "FGO",
        "nikke": "NIKKE",
        "honkai": "崩壊スターレイル",
        "hololive": "ホロライブ",
        "vtuber": "バーチャルYouTuber",
        "hentai": "R-18",
        "nsfw": "R-18",
        "ecchi": "エッチ",
        "uncensored": "無修正",
        "gif": "うごイラ",
        "animated": "うごイラ",
        "gay": "ゲイ",
        "yaoi": "BL",
        "bara": "ゲイ",
        "dick": "ちんこ",
        "cock": "ちんこ"
    ]

    private static let jpToEnTags: [String: String] = {
        var map: [String: String] = [:]
        for (en, jp) in enToJpTags {
            if map[jp] == nil {
                map[jp] = en
            }
        }
        let overrides: [String: String] = [
            "R-18": "nsfw",
            "R-18G": "guro",
            "AI生成": "ai_generated",
            "AIイラスト": "ai_generated",
            "StableDiffusion": "ai_generated",
            "NovelAI": "ai_generated",
            "うごイラ": "animated",
            "漫画": "comic",
            "マンガ": "comic",
            "女の子": "female",
            "美少女": "female",
            "男の子": "male",
            "ホモ": "gay",
            "腐向け": "gay",
            "男のみ": "solo_male",
            "ちんぽ": "dick",
            "ペニス": "dick",
            "爆乳": "big_breasts",
            "超乳": "big_breasts",
            "巨尻": "big_ass",
            "美脚": "legs",
            "黒タイツ": "pantyhose",
            "白タイツ": "pantyhose",
            "ニーソ": "stockings",
            "エロ": "nsfw",
            "セックス": "sex",
            "騎乗位": "cowgirl",
            "後背位": "doggy",
            "正常位": "missionary",
            "ふたなり": "futanari"
        ]
        for (jp, en) in overrides {
            map[jp] = en
        }
        return map
    }()

    private struct RequestContext: Sendable {
        let phpSessId: String
        let fanboxSessId: String
        let userId: String
        let aiFilter: String
        let blockMale: Bool
    }

    private struct NormalizedPixivItem {
        let gif: Gif
        let tags: [String]
        let authorId: String
        let authorName: String
        let aiType: Int
        let isUgoira: Bool
    }

    private struct NormalizedFanboxItem {
        let gif: Gif
        let tags: [String]
        let creatorId: String
        let authorName: String
        let albumItems: [AlbumMediaItem]
        let isRestricted: Bool
    }

    private static func currentContext() async -> RequestContext {
        await MainActor.run {
            let store = UserStore.shared
            let sess = store.data.pixivSession
            PixivSessionCache.update(phpSessId: sess.phpSessId, fanboxSessId: sess.fanboxSessId)
            let rawAi = store.data.r34AiFilterMode
            let mappedAi: String
            switch rawAi {
            case "hide": mappedAi = "no_ai"
            case "only": mappedAi = "only_ai"
            default: mappedAi = "all"
            }
            let derivedUid: String = {
                if !sess.userId.isEmpty { return sess.userId }
                if sess.phpSessId.contains("_") {
                    return String(sess.phpSessId.split(separator: "_").first ?? "")
                }
                return ""
            }()
            return RequestContext(
                phpSessId: sess.phpSessId.trimmingCharacters(in: .whitespacesAndNewlines),
                fanboxSessId: sess.fanboxSessId.trimmingCharacters(in: .whitespacesAndNewlines),
                userId: derivedUid.trimmingCharacters(in: .whitespacesAndNewlines),
                aiFilter: mappedAi,
                blockMale: SmartTasteEngine.shared.hasMaleOrDickSuppression
            )
        }
    }

    // MARK: - Public API

    static func fetchSubChannel(
        _ sub: PixivSubChannel,
        query: String = "",
        after: String? = nil
    ) async -> GoonedFeedResponse {
        let ctx = await currentContext()
        let page = max(1, Int(after ?? "1") ?? 1)
        let cleanQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)

        if sub == .fanbox {
            let op = ctx.fanboxSessId.isEmpty ? "discover" : "following"
            return await fetchFanboxFeed(op: op, creatorId: "", after: after, ctx: ctx)
        }

        let op = cleanQuery.isEmpty ? sub.apiOp : "search"
        return await fetchPixivFeed(
            op: op,
            query: cleanQuery,
            page: page,
            targetUserId: "",
            order: "date_d",
            ctx: ctx
        )
    }

    static func search(_ query: String, after: String? = nil) async -> GoonedFeedResponse {
        let clean = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return GoonedFeedResponse(posts: [], after: nil) }
        let ctx = await currentContext()
        let page = max(1, Int(after ?? "1") ?? 1)
        return await fetchPixivFeed(
            op: "search",
            query: clean,
            page: page,
            targetUserId: "",
            order: "date_d",
            ctx: ctx
        )
    }

    static func userWorks(userId: String, after: String? = nil) async -> GoonedFeedResponse {
        let cleanUid = userId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanUid.isEmpty else { return GoonedFeedResponse(posts: [], after: nil) }
        let ctx = await currentContext()
        let page = max(1, Int(after ?? "1") ?? 1)
        return await fetchPixivFeed(
            op: "user",
            query: "",
            page: page,
            targetUserId: cleanUid,
            order: "date_d",
            ctx: ctx
        )
    }

    static func fanboxCreator(creatorId: String, after: String? = nil) async -> GoonedFeedResponse {
        let cleanCid = creatorId
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "@", with: "")
        guard !cleanCid.isEmpty else { return GoonedFeedResponse(posts: [], after: nil) }
        let ctx = await currentContext()
        return await fetchFanboxFeed(op: "creator", creatorId: cleanCid, after: after, ctx: ctx)
    }

    static func clearCookies() async {
        PixivSessionCache.update(phpSessId: "", fanboxSessId: "")
        await MainActor.run {
            let store = WKWebsiteDataStore.default().httpCookieStore
            store.getAllCookies { cookies in
                for cookie in cookies {
                    let dom = cookie.domain.lowercased()
                    if dom.contains("pixiv.net") || dom.contains("fanbox.cc") || dom.contains("pximg.net") {
                        store.delete(cookie)
                    }
                }
            }
        }
    }

    // MARK: - Tag Translation & Normalization Helpers

    private static func containsJapanese(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (0x3040...0x30FF).contains(v) || (0x4E00...0x9FAF).contains(v) {
                return true
            }
        }
        return false
    }

    private static func translateQueryEnToJp(_ rawQuery: String) -> String {
        let clean = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return "" }
        if containsJapanese(clean) { return clean }

        let normalized = clean
            .lowercased()
            .replacingOccurrences(of: ",", with: " ")
            .replacingOccurrences(of: "+", with: " ")
        let tokens = normalized.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        var mapped: [String] = []
        mapped.reserveCapacity(tokens.count)
        for tok in tokens {
            if tok.hasPrefix("-") {
                let inner = String(tok.dropFirst()).replacingOccurrences(of: "-", with: "_")
                if let jp = enToJpTags[inner] {
                    mapped.append("-\(jp)")
                } else {
                    mapped.append(tok)
                }
            } else {
                let key = tok.replacingOccurrences(of: "-", with: "_")
                mapped.append(enToJpTags[key] ?? tok)
            }
        }
        return mapped.joined(separator: " ")
    }

    private static func sanitizeEnglishTag(_ raw: String) -> String {
        var out = ""
        var prevUnderscore = false
        for scalar in raw.lowercased().unicodeScalars {
            let v = scalar.value
            let isAlnum = (0x61...0x7A).contains(v) || (0x30...0x39).contains(v) || v == 0x5F
            if isAlnum {
                if v == 0x5F {
                    if !prevUnderscore && !out.isEmpty {
                        out.append("_")
                        prevUnderscore = true
                    }
                } else {
                    out.unicodeScalars.append(scalar)
                    prevUnderscore = false
                }
            } else if !prevUnderscore && !out.isEmpty {
                out.append("_")
                prevUnderscore = true
            }
        }
        while out.hasSuffix("_") { out.removeLast() }
        return out
    }

    private static func isAsciiTag(_ s: String) -> Bool {
        guard !s.isEmpty else { return false }
        for scalar in s.unicodeScalars {
            let v = scalar.value
            let ok = (0x41...0x5A).contains(v)
                || (0x61...0x7A).contains(v)
                || (0x30...0x39).contains(v)
                || v == 0x5F || v == 0x2D || v == 0x20
            if !ok { return false }
        }
        return true
    }

    private static func normalizePixivTagsToEn(_ rawTags: [String], tagTranslations: [String: Any] = [:]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for raw in rawTags {
            let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !s.isEmpty else { continue }
            let candidate: String
            if let mapped = jpToEnTags[s] {
                candidate = mapped
            } else if let ttObj = tagTranslations[s] as? [String: Any],
                      let enRaw = ttObj["en"] as? String {
                candidate = sanitizeEnglishTag(enRaw)
            } else if isAsciiTag(s) {
                candidate = sanitizeEnglishTag(s)
            } else {
                continue
            }
            if !candidate.isEmpty && seen.insert(candidate).inserted {
                out.append(candidate)
            }
        }
        return out
    }

    // MARK: - Low-Level Direct HTTP Helpers

    private static func percentEncodeURIComponent(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: uriComponentAllowed) ?? value
    }

    private static func pixivHeaders(phpSessId: String) -> [String: String] {
        var h: [String: String] = [
            "User-Agent": pixivUserAgent,
            "Referer": "https://www.pixiv.net/",
            "Accept": "application/json",
            "Accept-Language": "en-US,en;q=0.9,ja;q=0.8"
        ]
        if !phpSessId.isEmpty {
            h["Cookie"] = "PHPSESSID=\(phpSessId)"
        }
        return h
    }

    private static func fanboxHeaders(fanboxSessId: String) -> [String: String] {
        var h: [String: String] = [
            "User-Agent": pixivUserAgent,
            "Origin": "https://www.fanbox.cc",
            "Referer": "https://www.fanbox.cc/",
            "Accept": "application/json, text/plain, */*"
        ]
        if !fanboxSessId.isEmpty {
            h["Cookie"] = "FANBOXSESSID=\(fanboxSessId)"
        }
        return h
    }

    private static func fetchJSON(urlString: String, headers: [String: String]) async -> [String: Any]? {
        guard let url = URL(string: urlString) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        for (k, v) in headers {
            req.setValue(v, forHTTPHeaderField: k)
        }
        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse,
                  (200...299).contains(http.statusCode) else {
                return nil
            }
            let root = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            return root?["error"] as? Bool == true ? nil : root
        } catch {
            return nil
        }
    }

    private static func stringValue(_ raw: Any?) -> String {
        if let s = raw as? String {
            return s.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let n = raw as? NSNumber {
            return n.stringValue
        }
        return ""
    }

    private static func intValue(_ raw: Any?) -> Int? {
        if let i = raw as? Int { return i }
        if let n = raw as? NSNumber { return n.intValue }
        if let s = raw as? String { return Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    // MARK: - Pixiv Direct Endpoints

    private static func normalizePixivIllust(
        _ item: [String: Any],
        tagTranslations: [String: Any] = [:]
    ) -> NormalizedPixivItem? {
        let id = stringValue(item["id"] ?? item["illustId"] ?? item["illust_id"])
        guard !id.isEmpty else { return nil }

        let isUgoira = (intValue(item["illustType"] ?? item["illust_type"]) ?? 0) == 2
        let aiType = intValue(item["aiType"] ?? item["ai_type"]) ?? 0

        let urlsObj = item["urls"] as? [String: Any]
        let imageUrlsObj = item["image_urls"] as? [String: Any]
        let rawThumb: String? = (item["url"] as? String)
            ?? (urlsObj?["regular"] as? String)
            ?? (urlsObj?["small"] as? String)
            ?? (urlsObj?["thumb"] as? String)
            ?? (imageUrlsObj?["large"] as? String)
            ?? (imageUrlsObj?["medium"] as? String)

        var highRes = (urlsObj?["original"] as? String)
            ?? (urlsObj?["regular"] as? String)
            ?? rawThumb
        if let hr = highRes, !hr.contains("/custom-thumb/") {
            var upgraded = hr.replacingOccurrences(of: "/c/240x480/", with: "/")
            if upgraded.contains("/c/250x250_80_a2/") {
                upgraded = upgraded.replacingOccurrences(of: "/c/250x250_80_a2/", with: "/")
            }
            if upgraded.contains("/c/360x360_70/") {
                upgraded = upgraded.replacingOccurrences(of: "/c/360x360_70/", with: "/")
            }
            if upgraded.contains("_square1200.") {
                upgraded = upgraded.replacingOccurrences(of: "_square1200.", with: "_master1200.")
            }
            highRes = upgraded
        }

        guard let bestImg = (highRes?.isEmpty == false ? highRes : rawThumb),
              !bestImg.isEmpty else {
            return nil
        }
        let thumbUrl = (rawThumb?.isEmpty == false ? rawThumb : bestImg) ?? bestImg

        var rawTags: [String] = []
        if let arr = item["tags"] as? [Any] {
            for elem in arr {
                if let s = elem as? String, !s.isEmpty {
                    rawTags.append(s)
                } else if let obj = elem as? [String: Any], let t = obj["tag"] as? String, !t.isEmpty {
                    rawTags.append(t)
                }
            }
        }
        var tags = normalizePixivTagsToEn(rawTags, tagTranslations: tagTranslations)
        if aiType == 2 && !tags.contains("ai_generated") {
            tags.append("ai_generated")
        }
        if isUgoira && !tags.contains("animated") {
            tags.append("animated")
        }

        let rawAuthor = stringValue(item["userName"] ?? item["user_name"])
        let author = rawAuthor.isEmpty ? "pixiv_artist" : rawAuthor
        let userId = stringValue(item["userId"] ?? item["user_id"])
        let title = stringValue(item["title"])
        let rawW = intValue(item["width"]) ?? 0
        let rawH = intValue(item["height"]) ?? 0
        let upvotes = intValue(item["bookmarkCount"] ?? item["likeCount"] ?? item["total_bookmarks"]) ?? 0
        let createdRaw = stringValue(item["createDate"] ?? item["updateDate"] ?? item["date"])
        let rawId = "pixiv_\(id)"
        let sourceUrl = "https://www.pixiv.net/artworks/\(id)"

        // Ugoira returned as still image (first frame)
        let gif = Gif(
            id: rawId,
            title: title.isEmpty ? nil : title,
            author: author,
            subreddit: "Pixiv",
            upvotes: upvotes,
            duration: nil,
            width: rawW > 0 ? rawW : nil,
            height: rawH > 0 ? rawH : nil,
            mediaType: isUgoira ? "video" : "image",
            mediaUrl: isUgoira ? "\(LicenseManager.defaultServerURL)/v1/pixiv/ugoira?id=\(id)" : bestImg,
            muxedUrl: nil,
            muxedUrlHd: nil,
            hlsUrl: nil,
            posterUrl: bestImg,
            thumbnailUrl: thumbUrl,
            sourceUrl: sourceUrl,
            permalink: sourceUrl,
            createdUtc: createdRaw.isEmpty ? nil : createdRaw
        )
        return NormalizedPixivItem(
            gif: gif,
            tags: tags,
            authorId: userId,
            authorName: author,
            aiType: aiType,
            isUgoira: isUgoira
        )
    }

    private static func applyPixivFilters(
        _ items: [NormalizedPixivItem],
        ctx: RequestContext
    ) -> [NormalizedPixivItem] {
        items.filter { it in
            if ctx.aiFilter == "no_ai" && (it.aiType == 2 || it.tags.contains("ai_generated")) {
                return false
            }
            if ctx.aiFilter == "only_ai" && it.aiType != 2 && !it.tags.contains("ai_generated") {
                return false
            }
            if ctx.blockMale && (it.tags.contains("gay") || it.tags.contains("solo_male") || it.tags.contains("yaoi")) {
                return false
            }
            return true
        }
    }

    private static func registerPixivMeta(_ items: [NormalizedPixivItem]) -> [Gif] {
        for it in items {
            if !it.tags.isEmpty || !it.authorId.isEmpty {
                MediaMetaRegistry.register(
                    postId: it.gif.id,
                    tags: Array(it.tags.prefix(24)),
                    creatorId: it.authorId.isEmpty ? nil : it.authorId,
                    creatorName: it.authorName
                )
            }
        }
        return items.map(\.gif)
    }

    private static func fetchPixivRanking(
        useR18: Bool,
        page: Int,
        ctx: RequestContext
    ) async -> [Gif]? {
        let mode = useR18 ? "daily_r18" : "daily"
        let url = "https://www.pixiv.net/ranking.php?mode=\(mode)&content=illust&format=json&p=\(page)"
        guard let json = await fetchJSON(urlString: url, headers: pixivHeaders(phpSessId: ctx.phpSessId)) else {
            return nil
        }
        let contents = (json["contents"] as? [[String: Any]]) ?? []
        let normalized: [NormalizedPixivItem] = contents.compactMap { c in
            let contentType = c["illust_content_type"] as? [String: Any]
            let isAI = (contentType?["ai"] as? Bool == true) || (intValue(contentType?["ai"]) == 1)
            let mapped: [String: Any] = [
                "id": c["illust_id"] ?? "",
                "title": c["title"] ?? "",
                "userName": c["user_name"] ?? "",
                "userId": c["user_id"] ?? "",
                "url": c["url"] ?? "",
                "width": c["width"] ?? 0,
                "height": c["height"] ?? 0,
                "tags": c["tags"] ?? [],
                "pageCount": c["illust_page_count"] ?? 1,
                "illustType": c["illust_type"] ?? 0,
                "aiType": isAI ? 2 : 1,
                "bookmarkCount": c["rating_count"] ?? 0,
                "createDate": c["date"] ?? ""
            ]
            return normalizePixivIllust(mapped)
        }
        let filtered = applyPixivFilters(normalized, ctx: ctx)
        return registerPixivMeta(filtered)
    }

    private static func fetchPixivFeed(
        op rawOp: String,
        query: String,
        page: Int,
        targetUserId: String,
        order: String,
        ctx: RequestContext
    ) async -> GoonedFeedResponse {
        let op = rawOp.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let r18 = !ctx.phpSessId.isEmpty
        let headers = pixivHeaders(phpSessId: ctx.phpSessId)

        if op == "ranking" || (op == "recommended" && page > 1) || (!r18 && op != "search" && op != "user" && op != "ugoira") {
            var posts = await fetchPixivRanking(useR18: r18, page: page, ctx: ctx)
            if (posts == nil || posts?.isEmpty == true) && r18 {
                posts = await fetchPixivRanking(useR18: false, page: page, ctx: ctx)
            }
            let list = posts ?? []
            return GoonedFeedResponse(posts: list, after: list.count >= 10 ? "\(page + 1)" : nil)
        }

        if op == "recommended" || op == "ugoira" {
            let modeParam = r18 ? "r18" : (op == "ugoira" ? "safe" : "all")
            let url: String
            if op == "ugoira" {
                let enc = percentEncodeURIComponent("うごイラ")
                url = "https://www.pixiv.net/ajax/search/artworks/\(enc)?word=\(enc)&order=date_d&mode=\(modeParam)&p=\(page)&s_mode=s_tag&type=ugoira&lang=en"
            } else {
                url = "https://www.pixiv.net/ajax/illust/discovery?mode=\(modeParam)&limit=40&lang=en"
            }

            var posts: [Gif] = []
            if let json = await fetchJSON(urlString: url, headers: headers),
               let body = json["body"] as? [String: Any] {
                let tt = (body["tagTranslation"] as? [String: Any]) ?? [:]
                let rawList: [[String: Any]]
                if op == "ugoira" {
                    rawList = ((body["illustManga"] as? [String: Any])?["data"] as? [[String: Any]]) ?? []
                } else {
                    rawList = ((body["thumbnails"] as? [String: Any])?["illust"] as? [[String: Any]]) ?? []
                }
                var normalized = rawList.compactMap { normalizePixivIllust($0, tagTranslations: tt) }
                normalized = applyPixivFilters(normalized, ctx: ctx)
                if op == "ugoira" {
                    normalized = normalized.filter(\.isUgoira)
                }
                posts = registerPixivMeta(normalized)
            }

            if posts.isEmpty && op == "recommended" {
                if let fallback = await fetchPixivRanking(useR18: r18, page: page, ctx: ctx), !fallback.isEmpty {
                    posts = fallback
                } else if let safeFallback = await fetchPixivRanking(useR18: false, page: page, ctx: ctx) {
                    posts = safeFallback
                }
            }
            return GoonedFeedResponse(posts: posts, after: posts.count >= 8 ? "\(page + 1)" : nil)
        }

        if op == "following" {
            guard r18 else { return GoonedFeedResponse(posts: [], after: nil) }
            let url = "https://www.pixiv.net/ajax/follow_latest/illust?p=\(page)&mode=r18&lang=en"
            guard let json = await fetchJSON(urlString: url, headers: headers),
                  let body = json["body"] as? [String: Any] else {
                return GoonedFeedResponse(posts: [], after: nil)
            }
            let tt = (body["tagTranslation"] as? [String: Any]) ?? [:]
            let rawList = ((body["thumbnails"] as? [String: Any])?["illust"] as? [[String: Any]]) ?? []
            let normalized = applyPixivFilters(
                rawList.compactMap { normalizePixivIllust($0, tagTranslations: tt) },
                ctx: ctx
            )
            let posts = registerPixivMeta(normalized)
            return GoonedFeedResponse(posts: posts, after: rawList.count >= 10 ? "\(page + 1)" : nil)
        }

        if op == "bookmarks" {
            guard r18, !ctx.userId.isEmpty else { return GoonedFeedResponse(posts: [], after: nil) }
            let offset = (page - 1) * 32
            let encUid = percentEncodeURIComponent(ctx.userId)
            let url = "https://www.pixiv.net/ajax/user/\(encUid)/illusts/bookmarks?tag=&offset=\(offset)&limit=32&rest=show&lang=en"
            guard let json = await fetchJSON(urlString: url, headers: headers),
                  let body = json["body"] as? [String: Any] else {
                return GoonedFeedResponse(posts: [], after: nil)
            }
            let rawList = (body["works"] as? [[String: Any]]) ?? []
            let total = intValue(body["total"]) ?? 0
            let normalized = rawList.compactMap { normalizePixivIllust($0) }
            let posts = registerPixivMeta(normalized)
            return GoonedFeedResponse(posts: posts, after: (offset + rawList.count < total) ? "\(page + 1)" : nil)
        }

        if op == "search" {
            var jpQuery = translateQueryEnToJp(query.isEmpty ? "R-18" : query)
            if ctx.blockMale && !jpQuery.contains("-BL") {
                jpQuery += " -BL -ゲイ -ホモ"
            }
            if ctx.aiFilter == "no_ai" && !jpQuery.contains("-AI") {
                jpQuery += " -AI生成"
            }
            let modeParam = r18 ? "r18" : "safe"
            let enc = percentEncodeURIComponent(jpQuery)
            let encOrder = percentEncodeURIComponent(order)
            let url = "https://www.pixiv.net/ajax/search/artworks/\(enc)?word=\(enc)&order=\(encOrder)&mode=\(modeParam)&p=\(page)&s_mode=s_tag&type=all&lang=en"
            guard let json = await fetchJSON(urlString: url, headers: headers),
                  let body = json["body"] as? [String: Any] else {
                return GoonedFeedResponse(posts: [], after: nil)
            }
            let tt = (body["tagTranslation"] as? [String: Any]) ?? [:]
            let rawList = ((body["illustManga"] as? [String: Any])?["data"] as? [[String: Any]]) ?? []
            let normalized = applyPixivFilters(
                rawList.compactMap { normalizePixivIllust($0, tagTranslations: tt) },
                ctx: ctx
            )
            let posts = registerPixivMeta(normalized)
            return GoonedFeedResponse(posts: posts, after: rawList.count >= 10 ? "\(page + 1)" : nil)
        }

        if op == "user" {
            let candidateUid = targetUserId.isEmpty ? ctx.userId : targetUserId
            let targetUid = String(candidateUid.unicodeScalars.filter { CharacterSet.decimalDigits.contains($0) })
            guard !targetUid.isEmpty else { return GoonedFeedResponse(posts: [], after: nil) }

            let allIds: [String]
            if let cached = PixivUserIdsCache.shared.get(targetUid) {
                allIds = cached
            } else {
                let profileUrl = "https://www.pixiv.net/ajax/user/\(targetUid)/profile/all?lang=en"
                guard let json = await fetchJSON(urlString: profileUrl, headers: headers),
                      let body = json["body"] as? [String: Any] else {
                    return GoonedFeedResponse(posts: [], after: nil)
                }
                let illustObj = (body["illusts"] as? [String: Any]) ?? [:]
                let mangaObj = (body["manga"] as? [String: Any]) ?? [:]
                var combined = Array(illustObj.keys)
                combined.append(contentsOf: mangaObj.keys)
                combined.sort { (Int($0) ?? 0) > (Int($1) ?? 0) }
                allIds = combined
                PixivUserIdsCache.shared.set(targetUid, ids: allIds)
            }

            let pageSize = 24
            let startIdx = (page - 1) * pageSize
            guard startIdx < allIds.count else {
                return GoonedFeedResponse(posts: [], after: nil)
            }
            let endIdx = min(allIds.count, startIdx + pageSize)
            let slice = Array(allIds[startIdx..<endIdx])
            let qs = slice.map { "ids[]=\(percentEncodeURIComponent($0))" }.joined(separator: "&")
            let illustsUrl = "https://www.pixiv.net/ajax/user/\(targetUid)/profile/illusts?\(qs)&work_category=illustManga&is_first_page=\(page == 1 ? 1 : 0)&lang=en"
            guard let dj = await fetchJSON(urlString: illustsUrl, headers: headers),
                  let dbody = dj["body"] as? [String: Any],
                  let works = dbody["works"] as? [String: Any] else {
                return GoonedFeedResponse(posts: [], after: nil)
            }
            let normalized: [NormalizedPixivItem] = slice.compactMap { id in
                guard let work = works[id] as? [String: Any] else { return nil }
                return normalizePixivIllust(work)
            }
            let posts = registerPixivMeta(normalized)
            let hasMore = page * pageSize < allIds.count
            return GoonedFeedResponse(posts: posts, after: hasMore ? "\(page + 1)" : nil)
        }

        return GoonedFeedResponse(posts: [], after: nil)
    }

    // MARK: - FANBOX Direct Endpoints

    private static func normalizeFanboxPost(_ p: [String: Any]) -> NormalizedFanboxItem? {
        let id = stringValue(p["id"])
        guard !id.isEmpty else { return nil }

        let coverObj = p["cover"] as? [String: Any]
        let rawCover = (coverObj?["url"] as? String) ?? (p["coverImageUrl"] as? String)
        let isRestricted = (p["isRestricted"] as? Bool) ?? false
        if isRestricted && (rawCover == nil || rawCover?.isEmpty == true) {
            return nil
        }

        let bodyObj = (p["body"] as? [String: Any]) ?? [:]
        var videoUrl: String? = nil
        var images: [String] = []

        if let files = bodyObj["files"] as? [[String: Any]] {
            for f in files {
                let ext = ((f["extension"] as? String) ?? "").lowercased()
                if (ext == "mp4" || ext == "mov" || ext == "webm"),
                   let u = f["url"] as? String, !u.isEmpty, videoUrl == nil {
                    videoUrl = u
                }
            }
        }
        if let rawImages = bodyObj["images"] as? [[String: Any]] {
            for img in rawImages {
                if let u = (img["originalUrl"] as? String) ?? (img["thumbnailUrl"] as? String), !u.isEmpty {
                    images.append(u)
                }
            }
        }
        if let imageMap = bodyObj["imageMap"] as? [String: Any] {
            for val in imageMap.values {
                if let img = val as? [String: Any],
                   let u = (img["originalUrl"] as? String) ?? (img["thumbnailUrl"] as? String), !u.isEmpty {
                    images.append(u)
                }
            }
        }

        let cover = (rawCover?.isEmpty == false ? rawCover : nil) ?? images.first
        guard let primaryMedia = videoUrl ?? images.first ?? cover, !primaryMedia.isEmpty else {
            return nil
        }

        let rawTags = (p["tags"] as? [String]) ?? []
        var tags = normalizePixivTagsToEn(rawTags)
        if !tags.contains("fanbox") {
            tags.append("fanbox")
        }

        let userObj = p["user"] as? [String: Any]
        let rawCid = stringValue(p["creatorId"] ?? userObj?["userId"])
        let cid = rawCid.isEmpty ? "fanbox_creator" : rawCid
        let rawAuthor = stringValue(userObj?["name"])
        let author = rawAuthor.isEmpty ? cid : rawAuthor
        let rawId = "fanbox_\(id)"
        let title = stringValue(p["title"])
        let upvotes = intValue(p["likeCount"]) ?? 0
        let isVideo = videoUrl != nil
        let posterUrl = cover ?? primaryMedia
        let sourceUrl = "https://\(cid).fanbox.cc/posts/\(id)"
        let createdRaw = stringValue(p["publishedDatetime"])

        let albumItems: [AlbumMediaItem] = images.prefix(20).enumerated().compactMap { idx, raw in
            guard let u = URL(string: raw) else { return nil }
            let lower = raw.lowercased()
            let itemIsVideo = lower.contains(".mp4") || lower.contains(".mov") || lower.contains(".webm")
            return AlbumMediaItem(
                id: "\(rawId)_\(idx)",
                url: u,
                posterURL: itemIsVideo ? URL(string: posterUrl) : u,
                isVideo: itemIsVideo
            )
        }

        let gif = Gif(
            id: rawId,
            title: title.isEmpty ? nil : title,
            author: author,
            subreddit: "FANBOX",
            upvotes: upvotes,
            duration: nil,
            width: nil,
            height: nil,
            mediaType: isVideo ? "video" : "image",
            mediaUrl: primaryMedia,
            muxedUrl: isVideo ? primaryMedia : nil,
            muxedUrlHd: isVideo ? primaryMedia : nil,
            hlsUrl: nil,
            posterUrl: posterUrl,
            thumbnailUrl: posterUrl,
            sourceUrl: sourceUrl,
            permalink: sourceUrl,
            createdUtc: createdRaw.isEmpty ? nil : createdRaw
        )
        return NormalizedFanboxItem(
            gif: gif,
            tags: tags,
            creatorId: cid,
            authorName: author,
            albumItems: albumItems,
            isRestricted: isRestricted
        )
    }

    private static func registerFanboxMeta(_ items: [NormalizedFanboxItem]) -> [Gif] {
        for it in items {
            MediaMetaRegistry.register(
                postId: it.gif.id,
                tags: Array(it.tags.prefix(24)),
                creatorId: it.creatorId,
                creatorName: it.authorName
            )
            if it.albumItems.count > 1 {
                MediaMetaRegistry.registerAlbumItems(postId: it.gif.id, items: it.albumItems)
            }
        }
        return items.map(\.gif)
    }

    private static func extractFanboxItems(from json: [String: Any]) -> [[String: Any]] {
        if let bodyDict = json["body"] as? [String: Any] {
            if let posts = bodyDict["posts"] as? [[String: Any]] { return posts }
            if let items = bodyDict["items"] as? [[String: Any]] { return items }
        }
        if let bodyArr = json["body"] as? [[String: Any]] {
            return bodyArr
        }
        return []
    }

    private static func fetchFanboxFromVPS(
        op: String,
        creatorId: String,
        page: Int,
        ctx: RequestContext
    ) async -> GoonedFeedResponse? {
        let safePage = max(1, page)
        guard let url = URL(string: "\(LicenseManager.defaultServerURL)/v1/feed/fanbox") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 18
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        var bodyObj: [String: Any] = [
            "op": op,
            "page": safePage,
            "blockMale": ctx.blockMale,
            "aiFilter": ctx.aiFilter
        ]
        if !creatorId.isEmpty {
            bodyObj["creatorId"] = creatorId
        }
        req.httpBody = try? JSONSerialization.data(withJSONObject: bodyObj)
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawPosts = json["posts"] as? [[String: Any]], !rawPosts.isEmpty else {
            return nil
        }
        var gifs: [Gif] = []
        for p in rawPosts {
            let id = stringValue(p["id"])
            let mediaUrl = stringValue(p["mediaUrl"])
            guard !id.isEmpty, !mediaUrl.isEmpty else { continue }
            let isVid = stringValue(p["mediaType"]) == "video"
            let poster = stringValue(p["posterUrl"]).isEmpty ? mediaUrl : stringValue(p["posterUrl"])
            let cid = stringValue(p["creatorId"])
            let author = stringValue(p["author"]).isEmpty ? (cid.isEmpty ? "FANBOX" : cid) : stringValue(p["author"])
            let albumUrls = (p["albumUrls"] as? [String]) ?? []
            let albumItems: [AlbumMediaItem] = albumUrls.enumerated().compactMap { idx, uStr in
                guard let u = URL(string: uStr) else { return nil }
                return AlbumMediaItem(id: "\(id)_\(idx)", url: u, posterURL: u, isVideo: false)
            }
            let rawTags = (p["tags"] as? [String]) ?? []
            let cleanTags = rawTags.isEmpty ? ["fanbox", "r18", "nsfw"] : Array(rawTags.prefix(24))
            MediaMetaRegistry.register(
                postId: id,
                tags: cleanTags,
                creatorId: cid.isEmpty ? nil : cid,
                creatorName: author
            )
            if albumItems.count > 1 {
                MediaMetaRegistry.registerAlbumItems(postId: id, items: albumItems)
            }
            gifs.append(Gif(
                id: id,
                title: stringValue(p["title"]).isEmpty ? "FANBOX R-18" : stringValue(p["title"]),
                author: author,
                subreddit: "FANBOX",
                upvotes: intValue(p["upvotes"]) ?? 0,
                duration: nil,
                width: nil,
                height: nil,
                mediaType: isVid ? "video" : "image",
                mediaUrl: mediaUrl,
                muxedUrl: isVid ? mediaUrl : nil,
                muxedUrlHd: isVid ? mediaUrl : nil,
                hlsUrl: nil,
                posterUrl: poster,
                thumbnailUrl: poster,
                sourceUrl: stringValue(p["sourceUrl"]).isEmpty ? nil : stringValue(p["sourceUrl"]),
                permalink: stringValue(p["permalink"]).isEmpty ? nil : stringValue(p["permalink"]),
                createdUtc: stringValue(p["createdUtc"]).isEmpty ? nil : stringValue(p["createdUtc"])
            ))
        }
        guard !gifs.isEmpty else { return nil }
        let next = stringValue(json["nextCursor"]).isEmpty ? stringValue(json["nextPage"]) : stringValue(json["nextCursor"])
        return GoonedFeedResponse(posts: gifs, after: next.isEmpty ? nil : next)
    }

    private static func fetchFanboxDiscover(page: Int, ctx: RequestContext) async -> GoonedFeedResponse {
        if let vps = await fetchFanboxFromVPS(op: "discover", creatorId: "", page: page, ctx: ctx) {
            return vps
        }

        let headers = fanboxHeaders(fanboxSessId: ctx.fanboxSessId)
        guard let cj = await fetchJSON(urlString: "https://api.fanbox.cc/creator.listRecommended", headers: headers) else {
            return GoonedFeedResponse(posts: [], after: nil)
        }
        let rawCreators: [[String: Any]]
        if let bodyDict = cj["body"] as? [String: Any],
           let list = bodyDict["creators"] as? [[String: Any]] {
            rawCreators = list
        } else if let list = cj["body"] as? [[String: Any]] {
            rawCreators = list
        } else {
            rawCreators = []
        }

        let sortedCreators = rawCreators.sorted { a, b in
            let aAdult = (a["hasAdultContent"] as? Bool) == true ? 1 : 0
            let bAdult = (b["hasAdultContent"] as? Bool) == true ? 1 : 0
            return aAdult > bAdult
        }
        guard !sortedCreators.isEmpty else {
            return GoonedFeedResponse(posts: [], after: nil)
        }

        let sliceStart = min((page - 1) * 6, sortedCreators.count)
        let sliceEnd = min(sortedCreators.count, sliceStart + 6)
        let chosen: [String] = sortedCreators[sliceStart..<sliceEnd].compactMap { c in
            let cid = stringValue(c["creatorId"])
            return cid.isEmpty ? nil : cid
        }

        let allPosts: [Gif] = await withTaskGroup(of: [Gif].self) { group in
            for cid in chosen {
                group.addTask {
                    let encCid = percentEncodeURIComponent(cid)
                    let url = "https://api.fanbox.cc/post.listCreator?creatorId=\(encCid)&limit=8"
                    guard let pj = await fetchJSON(urlString: url, headers: headers) else { return [] }
                    let items = extractFanboxItems(from: pj)
                    let normalized = items.compactMap { normalizeFanboxPost($0) }
                    return registerFanboxMeta(normalized)
                }
            }
            var collected: [Gif] = []
            for await chunk in group {
                collected.append(contentsOf: chunk)
            }
            return collected
        }

        let nextCursor = sortedCreators.count > sliceStart + 6 ? "\(page + 1)" : nil
        return GoonedFeedResponse(posts: allPosts, after: nextCursor)
    }

    private static func fetchFanboxCursorEndpoint(
        _ endpointPath: String,
        op: String,
        creatorId: String,
        maxPublishedDatetime: String,
        maxId: String,
        headers: [String: String]
    ) async -> (rawItems: [[String: Any]], body: [String: Any])? {
        var comps = URLComponents(string: "https://api.fanbox.cc/\(endpointPath)")
        var queryItems = [URLQueryItem(name: "limit", value: "20")]
        if op == "creator" && !creatorId.isEmpty {
            queryItems.append(URLQueryItem(name: "creatorId", value: creatorId))
        }
        if !maxPublishedDatetime.isEmpty {
            queryItems.append(URLQueryItem(name: "maxPublishedDatetime", value: maxPublishedDatetime))
        }
        if !maxId.isEmpty {
            queryItems.append(URLQueryItem(name: "maxId", value: maxId))
        }
        comps?.queryItems = queryItems
        let encodedQuery = comps?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        comps?.percentEncodedQuery = encodedQuery
        guard let urlStr = comps?.url?.absoluteString,
              let json = await fetchJSON(urlString: urlStr, headers: headers) else {
            return nil
        }
        let rawItems = extractFanboxItems(from: json)
        let body = (json["body"] as? [String: Any]) ?? [:]
        return (rawItems, body)
    }

    private static func fanboxDetails(_ items: [[String: Any]], headers: [String: String]) async -> [[String: Any]] {
        var result = items
        let indicesToFetch = items.enumerated()
            .filter { $0.element["body"] as? [String: Any] == nil && $0.element["isRestricted"] as? Bool != true }
            .prefix(8)
            .map { ($0.offset, stringValue($0.element["id"])) }
            .filter { !$0.1.isEmpty }
        guard !indicesToFetch.isEmpty else { return result }
        await withTaskGroup(of: (Int, [String: Any]?).self) { group in
            for (idx, id) in indicesToFetch {
                group.addTask {
                    let json = await fetchJSON(urlString: "https://api.fanbox.cc/post.info?postId=\(id)", headers: headers)
                    return (idx, json?["body"] as? [String: Any])
                }
            }
            for await (idx, detail) in group {
                if let detail { result[idx] = detail }
            }
        }
        return result
    }

    private static func fetchFanboxFeed(
        op rawOp: String,
        creatorId: String,
        after: String?,
        ctx: RequestContext
    ) async -> GoonedFeedResponse {
        let op = rawOp.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        var maxPublishedDatetime = ""
        var maxId = ""
        var page = 1
        if let after, after.contains("|") {
            let parts = after.split(separator: "|", maxSplits: 1).map(String.init)
            if parts.count == 2 {
                maxPublishedDatetime = parts[0]
                maxId = parts[1]
            }
        } else {
            page = max(1, Int(after ?? "1") ?? 1)
        }

        // Route main FANBOX tab directly to our pre-curated Strictly-NSFW VPS pool (bypassing SFW public post.listHome teasers)
        if op != "creator" {
            return await fetchFanboxDiscover(page: page, ctx: ctx)
        }

        let headers = fanboxHeaders(fanboxSessId: ctx.fanboxSessId)
        var res: (rawItems: [[String: Any]], body: [String: Any])? = nil

        if page > 1 { return await fetchFanboxDiscover(page: page, ctx: ctx) }
        if op == "supporting" || op == "following" {
            let primary = op == "supporting" ? "post.listSupporting" : "post.listHome"
            let secondary = op == "supporting" ? "post.listHome" : "post.listSupporting"
            res = await fetchFanboxCursorEndpoint(
                primary,
                op: op,
                creatorId: creatorId,
                maxPublishedDatetime: maxPublishedDatetime,
                maxId: maxId,
                headers: headers
            )
            if res == nil || res?.rawItems.isEmpty == true {
                if let alt = await fetchFanboxCursorEndpoint(
                    secondary,
                    op: op,
                    creatorId: creatorId,
                    maxPublishedDatetime: maxPublishedDatetime,
                    maxId: maxId,
                    headers: headers
                ), !alt.rawItems.isEmpty {
                    res = alt
                }
            }
        } else if op == "creator" {
            guard !creatorId.isEmpty else { return GoonedFeedResponse(posts: [], after: nil) }
            let stripped = creatorId
                .replacingOccurrences(of: "creator_", with: "")
                .replacingOccurrences(of: "artist_", with: "")
            if !stripped.isEmpty && stripped.allSatisfy(\.isNumber) {
                if let vps = await fetchFanboxFromVPS(op: "creator", creatorId: stripped, page: page, ctx: ctx) {
                    return vps
                }
            }
            res = await fetchFanboxCursorEndpoint(
                "post.listCreator",
                op: op,
                creatorId: creatorId,
                maxPublishedDatetime: maxPublishedDatetime,
                maxId: maxId,
                headers: headers
            )
            if res == nil || res?.rawItems.isEmpty == true {
                if let vps = await fetchFanboxFromVPS(op: "creator", creatorId: creatorId, page: page, ctx: ctx) {
                    return vps
                }
            }
        } else {
            return await fetchFanboxDiscover(page: page, ctx: ctx)
        }

        guard let res else {
            guard maxId.isEmpty else { return GoonedFeedResponse(posts: [], after: nil) }
            if op == "following" || op == "supporting" {
                return await fetchFanboxDiscover(page: page, ctx: ctx)
            }
            return GoonedFeedResponse(posts: [], after: nil)
        }

        let details = await fanboxDetails(res.rawItems, headers: headers)
        let normalized = details
            .compactMap { normalizeFanboxPost($0) }
            .filter { op == "creator" || !$0.isRestricted }
        let posts = registerFanboxMeta(normalized)

        if posts.isEmpty && maxId.isEmpty && (op == "following" || op == "supporting") {
            return await fetchFanboxDiscover(page: page, ctx: ctx)
        }

        var nextCursor: String? = nil
        if let nextUrlStr = res.body["nextUrl"] as? String,
           let nu = URLComponents(string: nextUrlStr) {
            let mp = nu.queryItems?.first(where: { $0.name == "maxPublishedDatetime" })?.value ?? ""
            let mi = nu.queryItems?.first(where: { $0.name == "maxId" })?.value ?? ""
            if !mp.isEmpty && !mi.isEmpty {
                nextCursor = "\(mp)|\(mi)"
            }
        } else if res.rawItems.count >= 15, let last = res.rawItems.last {
            let dt = stringValue(last["publishedDatetime"])
            let lid = stringValue(last["id"])
            if !dt.isEmpty && !lid.isEmpty {
                nextCursor = "\(dt)|\(lid)"
            }
        }

        return GoonedFeedResponse(posts: posts, after: nextCursor == after ? nil : nextCursor)
    }
}

// MARK: - Unified Pixiv & FANBOX Login Sheet (WKWebView + Manual Cookie Paste)

struct PixivLoginSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: UserStore
    var onSuccess: () -> Void

    @State private var statusText = "Sign in to Pixiv to auto-capture PHPSESSID & FANBOXSESSID"
    @State private var webViewRef: WKWebView? = nil
    @State private var showManualPaste = false
    @State private var manualPhpSessId = ""
    @State private var manualFanboxSessId = ""

    private func saveAndFinish(phpSessId: String, fanboxSessId: String, screenName: String = "") {
        let cleanPhp = phpSessId.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanFanbox = fanboxSessId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanPhp.isEmpty || !cleanFanbox.isEmpty else {
            statusText = "Enter at least PHPSESSID or FANBOXSESSID"
            return
        }
        let extractedUid: String = {
            if cleanPhp.contains("_") {
                return String(cleanPhp.split(separator: "_").first ?? "")
            }
            return store.data.pixivSession.userId
        }()
        let keepMix = store.data.pixivSession.mixIntoForYou
        let session = PixivSession(
            phpSessId: cleanPhp,
            fanboxSessId: cleanFanbox,
            userId: extractedUid,
            screenName: screenName.isEmpty ? store.data.pixivSession.screenName : screenName,
            mixIntoForYou: keepMix
        )
        store.updatePixivSession(session)
        onSuccess()
        dismiss()
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if showManualPaste {
                    VStack(spacing: 10) {
                        TextField("PHPSESSID (from pixiv.net cookies)", text: $manualPhpSessId)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.system(size: 13))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                            .foregroundStyle(.white)

                        TextField("FANBOXSESSID (optional, from fanbox.cc)", text: $manualFanboxSessId)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.system(size: 13))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                            .foregroundStyle(.white)

                        HStack(spacing: 10) {
                            Button("Save Cookies") {
                                saveAndFinish(phpSessId: manualPhpSessId, fanboxSessId: manualFanboxSessId)
                            }
                            .font(.system(size: 13.5, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                            .background(Color(red: 0.0, green: 0.588, blue: 0.98), in: Capsule())

                            Spacer()

                            Button("Back to Web Login") {
                                withAnimation { showManualPaste = false }
                            }
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.75))
                        }
                    }
                    .padding(14)
                    .background(Color(red: 0.04, green: 0.09, blue: 0.16))
                }

                ZStack(alignment: .bottom) {
                    PixivLoginWebView(webViewRef: $webViewRef) { phpSess, fanboxSess, name in
                        Task { @MainActor in
                            saveAndFinish(phpSessId: phpSess, fanboxSessId: fanboxSess, screenName: name)
                        }
                    } onStatus: { msg in
                        statusText = msg
                    }

                    HStack(spacing: 8) {
                        Image(systemName: "lock.shield.fill")
                            .foregroundStyle(Color(red: 0.0, green: 0.588, blue: 0.98))
                        Text(statusText)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.horizontal, 12)
                    .padding(.bottom, 16)
                }
            }
            .onAppear {
                manualPhpSessId = store.data.pixivSession.phpSessId
                manualFanboxSessId = store.data.pixivSession.fanboxSessId
            }
            .navigationTitle("Connect Pixiv & FANBOX")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(showManualPaste ? "Web" : "Paste Cookies") {
                        withAnimation { showManualPaste.toggle() }
                    }
                }
            }
        }
    }
}

private struct PixivLoginWebView: UIViewRepresentable {
    @Binding var webViewRef: WKWebView?
    var onCaptured: (String, String, String) -> Void
    var onStatus: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onCaptured: onCaptured, onStatus: onStatus)
    }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()
        cfg.allowsInlineMediaPlayback = true
        cfg.preferences.javaScriptCanOpenWindowsAutomatically = true
        cfg.defaultWebpagePreferences.allowsContentJavaScript = true

        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.customUserAgent = Config.userAgent
        wv.isOpaque = false
        wv.backgroundColor = .black
        wv.uiDelegate = context.coordinator
        wv.navigationDelegate = context.coordinator
        context.coordinator.parentWebView = wv

        if let url = URL(string: "https://accounts.pixiv.net/login") {
            wv.load(URLRequest(url: url))
        }
        context.coordinator.startPolling(webView: wv)
        DispatchQueue.main.async {
            self.webViewRef = wv
        }
        return wv
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        coordinator.stopPolling()
        coordinator.dismissPopup()
        uiView.uiDelegate = nil
        uiView.navigationDelegate = nil
    }

    final class Coordinator: NSObject, WKUIDelegate, WKNavigationDelegate {
        let onCaptured: (String, String, String) -> Void
        let onStatus: (String) -> Void
        weak var parentWebView: WKWebView?
        private var popupWebView: WKWebView?
        private var closeButton: UIButton?
        private var pollTask: Task<Void, Never>?
        private var capturedPhpSessId: String = ""
        private var navigatedToFanbox = false
        private var fanboxWaitTicks = 0
        private var didFinish = false
        private var isCheckingCookies = false

        init(onCaptured: @escaping (String, String, String) -> Void, onStatus: @escaping (String) -> Void) {
            self.onCaptured = onCaptured
            self.onStatus = onStatus
        }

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
                closeBtn.backgroundColor = UIColor.black.withAlphaComponent(0.65)
                closeBtn.layer.cornerRadius = 16
                closeBtn.frame = CGRect(x: max(12, webView.bounds.width - 46), y: 12, width: 32, height: 32)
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
                if let parent = parentWebView {
                    Task { @MainActor [weak self, weak parent] in
                        guard let self, let parent else { return }
                        await self.checkCookies(in: parent)
                    }
                }
            }
        }

        @objc func dismissPopup() {
            popupWebView?.stopLoading()
            popupWebView?.removeFromSuperview()
            popupWebView = nil
            closeButton?.removeFromSuperview()
            closeButton = nil
        }

        func startPolling(webView: WKWebView) {
            stopPolling()
            pollTask = Task { @MainActor [weak self, weak webView] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    guard let self, let webView, !self.didFinish else { break }
                    await self.checkCookies(in: webView)
                }
            }
        }

        func stopPolling() {
            pollTask?.cancel()
            pollTask = nil
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            Task { @MainActor [weak self, weak webView] in
                guard let self, let webView, !self.didFinish else { return }
                await self.checkCookies(in: webView)
            }
        }

        @MainActor
        private func checkCookies(in webView: WKWebView) async {
            guard !didFinish, !isCheckingCookies else { return }
            isCheckingCookies = true
            defer { isCheckingCookies = false }

            let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
            var phpSess = ""
            var fanboxSess = ""

            for c in cookies {
                let dom = c.domain.lowercased()
                if c.name == "PHPSESSID" && dom.contains("pixiv.net") && !c.value.isEmpty {
                    phpSess = c.value
                } else if c.name == "FANBOXSESSID" && dom.contains("fanbox.cc") && !c.value.isEmpty {
                    fanboxSess = c.value
                }
            }

            if !phpSess.isEmpty && phpSess.contains("_") {
                capturedPhpSessId = phpSess
                if !fanboxSess.isEmpty {
                    didFinish = true
                    stopPolling()
                    onStatus("Connected to Pixiv & FANBOX!")
                    onCaptured(phpSess, fanboxSess, "")
                    return
                }
                if !navigatedToFanbox {
                    navigatedToFanbox = true
                    fanboxWaitTicks = 0
                    onStatus("Pixiv connected! Capturing FANBOX session...")
                    if let fbUrl = URL(string: "https://www.fanbox.cc/") {
                        webView.load(URLRequest(url: fbUrl))
                    }
                    return
                }
                fanboxWaitTicks += 1
                // After ~5 seconds on fanbox.cc, finish with PHPSESSID even if user doesn't use FANBOX
                if fanboxWaitTicks >= 4 {
                    didFinish = true
                    stopPolling()
                    onStatus("Pixiv connected!")
                    onCaptured(capturedPhpSessId, fanboxSess, "")
                }
            }
        }
    }
}
