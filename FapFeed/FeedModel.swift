import SwiftUI

/// Auto-healing source health cache backed by `/v1/health/sources`.
/// Fails open on any error or unknown source name.
final class SourceHealthRouter: @unchecked Sendable {
    static let shared = SourceHealthRouter()

    private let lock = NSLock()
    private var healthMap: [String: Bool] = [:]
    private var lastFetchedAt: TimeInterval = 0

    func refreshIfNeeded() async {
        let now = Date().timeIntervalSince1970
        let shouldFetch: Bool = {
            lock.lock()
            defer { lock.unlock() }
            guard now - lastFetchedAt >= 300 else { return false }
            lastFetchedAt = now
            return true
        }()
        guard shouldFetch,
              let url = URL(string: "\(LicenseManager.defaultServerURL)/v1/health/sources") else {
            return
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 4
        req.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }
        var updated: [String: Bool] = [:]
        if let list = json["sources"] as? [[String: Any]] {
            for item in list {
                if let name = item["name"] as? String, let ok = item["ok"] as? Bool {
                    updated[name.lowercased()] = ok
                }
            }
        } else if let dict = json["sources"] as? [String: Bool] {
            for (k, v) in dict {
                updated[k.lowercased()] = v
            }
        }
        guard !updated.isEmpty else { return }
        lock.lock()
        for (k, v) in updated {
            healthMap[k] = v
        }
        lock.unlock()
    }

    func isHealthy(_ name: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return healthMap[name.lowercased()] ?? true
    }
}

enum FeedSource: Hashable {
    case forYou
    case following
    case category(String)
    case subreddit(String)
    case user(String)
    case xForYou
    case xFollowing
    case xBookmarks
    case xLikes
    case xImages
    case xSearch(String)
    case xUser(String)
    case redditHome
    case redditPopular
    case redditSaved
    case redditUpvoted
    case rule34(String) // "" for general Rule34.xxx feed, or tag name
    case rule34Sub(Rule34SubChannel, String) // R3: Rule34 sub-channel (All / R34Video / Videos / Animated / Images / Saved) + optional tag query
    case rule34VideoMember(String, String) // memberId, uploaderName
    case pixivSub(PixivSubChannel, String)
    case pixivSearch(String)
    case pixivUser(String, String) // userId, name
    case fanboxCreator(String, String) // creatorId, name
    case ofForYou
    case ofTrending
    case ofLatest
    case ofDMs
    case ofCreator(id: String, handle: String, displayName: String?)
    case ofSearch(String)
    case longVideos(LongVideoSite)
    case longSearch(LongVideoSite, String)
    case eromeUser(String)
    case multiSearch(String)
    case list(title: String)

    var displayTitle: String {
        switch self {
        case .forYou: return "For You"
        case .following: return "Following"
        case .category(let c): return c == "BigTits" ? "Big Tits" : (c == "Rule34" ? "Rule 34" : c)
        case .subreddit(let s): return "r/\(s)"
        case .user(let u): return "u/\(u)"
        case .xForYou: return "𝕏 For You"
        case .xFollowing: return "𝕏 Following"
        case .xBookmarks: return "𝕏 Bookmarks"
        case .xLikes: return "𝕏 Likes"
        case .xImages: return "𝕏 Images"
        case .xSearch(let q): return "𝕏: \(q)"
        case .xUser(let u): return "@\(u.replacingOccurrences(of: "@", with: ""))"
        case .redditHome: return "Reddit Home"
        case .redditPopular: return "Reddit Following"
        case .redditSaved: return "Reddit Saved"
        case .redditUpvoted: return "Reddit Upvoted"
        case .rule34(let tag):
            let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { return "Rule34" }
            let parts = trimmed.split(separator: " ").map(String.init)
            if let userPart = parts.first(where: { $0.lowercased().hasPrefix("user:") }) {
                let artist = String(userPart.dropFirst(5))
                let extra = parts.filter { !$0.lowercased().hasPrefix("user:") }.joined(separator: " ")
                return extra.isEmpty ? "@\(artist)" : "@\(artist) · \(extra)"
            }
            return trimmed.replacingOccurrences(of: "_", with: " ")
        case .rule34Sub(let sub, let tag):
            let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed.replacingOccurrences(of: "_", with: " ") }
            return sub == .all ? "Rule34" : sub.title
        case .rule34VideoMember(_, let name):
            let clean = name.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "@", with: "")
            return "@\(clean.isEmpty ? "Uploader" : clean)"
        case .pixivSub(let sub, let query):
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return "Pixiv \(sub.title): \(trimmed)" }
            return sub == .fanbox ? "FANBOX" : "Pixiv \(sub.title)"
        case .pixivSearch(let q): return "Pixiv: \(q)"
        case .pixivUser(_, let name): return name.isEmpty ? "Pixiv Artist" : "Pixiv · \(name)"
        case .fanboxCreator(let cid, let name): return name.isEmpty ? "FANBOX @\(cid)" : "FANBOX · \(name)"
        case .ofForYou: return "OF For You"
        case .ofTrending: return "OF Trending"
        case .ofLatest: return "OF Latest"
        case .ofDMs: return "OF DMs"
        case .ofCreator(_, let handle, let displayName):
            let clean = handle.replacingOccurrences(of: "@", with: "")
            return (displayName?.isEmpty == false) ? "\(displayName!) (@\(clean))" : "OF @\(clean)"
        case .ofSearch(let q): return "OF: \(q)"
        case .longVideos(let site): return site == .all ? "Long Videos" : site.displayTitle
        case .longSearch(let site, let q): return site == .all ? "Long: \(q)" : "\(site.displayTitle): \(q)"
        case .eromeUser(let u): return "@\(u.replacingOccurrences(of: "@", with: ""))"
        case .multiSearch(let q): return "Search: \(q)"
        case .list(let t): return t
        }
    }

    var isXFeed: Bool {
        switch self {
        case .xForYou, .xFollowing, .xBookmarks, .xLikes, .xImages, .xSearch, .xUser:
            return true
        default:
            return false
        }
    }

    var isRedditPersonalFeed: Bool {
        switch self {
        case .redditHome, .redditPopular, .redditSaved, .redditUpvoted:
            return true
        default:
            return false
        }
    }

    var isRule34Feed: Bool {
        switch self {
        case .rule34, .rule34Sub, .rule34VideoMember:
            return true
        default:
            return false
        }
    }

    var isPixivFeed: Bool {
        switch self {
        case .pixivSub, .pixivSearch, .pixivUser, .fanboxCreator:
            return true
        default:
            return false
        }
    }

    var requiresPixivAuth: Bool {
        switch self {
        case .pixivSub(.following, _), .pixivSub(.bookmarks, _):
            return true
        default:
            return false
        }
    }

    var isOFFeed: Bool {
        switch self {
        case .ofForYou, .ofTrending, .ofLatest, .ofDMs, .ofCreator, .ofSearch:
            return true
        default:
            return false
        }
    }

    var isLongVideoFeed: Bool {
        switch self {
        case .longVideos, .longSearch:
            return true
        default:
            return false
        }
    }

    var isList: Bool {
        if case .list = self { return true }
        return false
    }

    var swipeKey: (kind: String, name: String) {
        switch self {
        case .forYou: return ("foryou", "foryou")
        case .following: return ("following", "following")
        case .category(let c): return ("category", c)
        case .subreddit(let s): return ("subreddit", s)
        case .user(let u): return ("user", u)
        case .xForYou: return ("xforyou", "xforyou")
        case .xFollowing: return ("xfollowing", "xfollowing")
        case .xBookmarks: return ("xbookmarks", "xbookmarks")
        case .xLikes: return ("xlikes", "xlikes")
        case .xImages: return ("ximages", "ximages")
        case .xSearch(let q): return ("xsearch", q)
        case .xUser(let u): return ("xuser", u)
        case .redditHome: return ("reddithome", "reddithome")
        case .redditPopular: return ("redditpopular", "redditpopular")
        case .redditSaved: return ("redditsaved", "redditsaved")
        case .redditUpvoted: return ("redditupvoted", "redditupvoted")
        case .rule34(let tag): return ("rule34", tag.isEmpty ? "all" : tag)
        case .rule34Sub(let sub, let tag): return ("rule34_\(sub.rawValue)", tag.isEmpty ? sub.rawValue : tag)
        case .rule34VideoMember(let memberId, let name): return ("r34vmember", "\(memberId)|\(name)")
        case .pixivSub(let sub, let query): return ("pixiv_\(sub.rawValue)", query.isEmpty ? sub.rawValue : query)
        case .pixivSearch(let q): return ("pixivsearch", q)
        case .pixivUser(let uid, let name): return ("pixivuser", "\(uid)|\(name)")
        case .fanboxCreator(let cid, let name): return ("fanboxcreator", "\(cid)|\(name)")
        case .ofForYou: return ("offoryou", "offoryou")
        case .ofTrending: return ("oftrending", "oftrending")
        case .ofLatest: return ("oflatest", "oflatest")
        case .ofDMs: return ("ofdms", "ofdms")
        case .ofCreator(let id, let handle, _): return ("ofcreator", "\(id)|\(handle)")
        case .ofSearch(let q): return ("ofsearch", q)
        case .longVideos(let site): return ("longvideos", site.rawValue)
        case .longSearch(let site, let q): return ("longsearch", "\(site.rawValue):\(q)")
        case .eromeUser(let u): return ("eromeuser", u)
        case .multiSearch(let q): return ("multisearch", q)
        case .list(let t): return ("list", t)
        }
    }
}

enum FeedSort: String, CaseIterable, Identifiable {
    case hot = "hot"
    case new = "new"
    case top = "top"
    case random = "random"

    var id: String { rawValue }
    var label: String {
        switch self {
        case .hot: return "Hot"
        case .new: return "New"
        case .top: return "Top"
        case .random: return "Random"
        }
    }
    var icon: String {
        switch self {
        case .hot: return "flame"
        case .new: return "sparkles"
        case .top: return "trophy"
        case .random: return "shuffle"
        }
    }
}

enum FollowingPlatformFilter: String, CaseIterable, Identifiable, Hashable {
    case all
    case x
    case reddit
    case rule34
    case onlyfans
    case pixiv

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: return "All"
        case .x: return "𝕏"
        case .reddit: return "r/"
        case .rule34: return "34"
        case .onlyfans: return "OF"
        case .pixiv: return "P"
        }
    }
}

@MainActor
final class FeedModel: ObservableObject {
    @Published var items: [Gif] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isSwitching = false
    @Published var errorText: String?
    @Published var source: FeedSource
    @Published var sort: FeedSort = .hot
    @Published var followingPlatformFilter: FollowingPlatformFilter = .all

    private var loadGeneration: Int = 0

    private var afterCursor: String? = nil
    private var xMixAfterCursor: String? = nil
    private var ofMixAfterCursor: String? = nil
    private var redditMixAfterCursor: String? = nil
    private var r34MixAfterCursor: String? = nil
    private var pixivMixAfterCursor: String? = nil
    private var fanboxMixAfterCursor: String? = nil
    private var longMixAfterCursor: String? = nil
    private var ofMixOffset: Int = 0
    private var hasMore = true
    private var ids = Set<String>()
    private var mediaKeys = Set<String>()
    private var seenSimKeys = Set<String>()
    private var activeLoadTask: Task<Void, Never>?
    private var rerankTask: Task<Void, Never>?
    private var liveRerankTask: Task<Void, Never>?
    private var moodTopUpTask: Task<Void, Never>?
    private var emptyPageStreak = 0
    private var lastAppearedIndex = 0
    private var lastBatchAppendCount = 30
    private var followingRoundRobin = 0
    private var followingCursors: [String: String] = [:]
    private var tasteCursors: [String: String] = [:]
    private var visualObserver: NSObjectProtocol?
    private var strongSignalObserver: NSObjectProtocol?
    private var moodDriftObserver: NSObjectProtocol?

    init(source: FeedSource = .forYou, items: [Gif] = []) {
        self.source = source
        self.items = items
        self.ids = Set(self.items.map(\.id))
        self.mediaKeys = Set(self.items.map(\.canonicalDedupeKey))
        self.seenSimKeys = Set(self.items.compactMap(\.contentSimilarityKey))
        if case .list = source { hasMore = false }

        // A5: Asynchronously re-rank unviewed queue tail when visual similarity scores finish computing
        visualObserver = NotificationCenter.default.addObserver(
            forName: SmartTasteEngine.visualScoresUpdatedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.rerankUnviewedTail()
            }
        }

        // Algo v3: Live queue re-ranking (debounced 300ms, locked window current+2)
        strongSignalObserver = NotificationCenter.default.addObserver(
            forName: AlgoV3Engine.strongSignalNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.scheduleLiveQueueRerank()
            }
        }

        // Algo v3: Mood drift top-up (15 fresh candidates when session vector shifts > 0.25 cosine)
        moodDriftObserver = NotificationCenter.default.addObserver(
            forName: AlgoV3Engine.moodDriftNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.triggerMoodDriftTopUp()
            }
        }

        if items.isEmpty && !source.isList {
            let key = "\(source.swipeKey.kind):\(source.swipeKey.name.lowercased()):\(FeedSort.hot.rawValue)"
            let isForYou = (source == .forYou)
            let keepSeen: Bool = {
                switch source {
                case .xUser, .xBookmarks, .xLikes, .redditSaved, .redditUpvoted, .ofCreator, .user, .pixivUser, .fanboxCreator, .pixivSub(.bookmarks, _), .eromeUser, .rule34VideoMember:
                    return true
                default:
                    return false
                }
            }()
            Task { @MainActor [weak self] in
                // Phase 2 Instant-Start Snapshot: restore next 8 ranked ForYou posts immediately on cold launch
                var rawCached: [Gif] = []
                if isForYou && LicenseManager.shared.algoConfig.enabled {
                    rawCached = await AlgoV3Engine.shared.loadInstantSnapshot()
                }
                if rawCached.isEmpty {
                    rawCached = await Self.loadDiskCacheAsync(for: key)
                }
                guard let self, self.loadGeneration == 0, self.items.isEmpty, !self.isLoading else { return }
                let store = UserStore.shared
                let sourceSettings = SmartTasteEngine.shared.state.sourceSettings
                let cached = rawCached.filter { post in
                    guard keepSeen || !store.isSeen(post) else { return false }
                    if isForYou {
                        return post.hasPlayableMedia
                            && !store.isBlockedByAlgorithm(post)
                            && sourceSettings.allows(post, store: store)
                    }
                    return true
                }
                guard !cached.isEmpty else { return }
                self.items = cached
                self.ids = Set(cached.map(\.id))
                self.mediaKeys = Set(cached.map(\.canonicalDedupeKey))
                self.seenSimKeys = Set(cached.compactMap(\.contentSimilarityKey))
            }
        }
    }

    deinit {
        if let obs = visualObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        if let obs = strongSignalObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        if let obs = moodDriftObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    private var isAlgoV3EligibleSource: Bool {
        guard !source.isList, !isProfileOrSavedSource, !source.isPixivFeed else { return false }
        switch source {
        case .forYou, .xForYou, .redditHome, .category, .rule34, .rule34Sub, .ofForYou, .ofTrending, .ofLatest, .longVideos:
            return true
        default:
            return false
        }
    }

    /// Phase 1: Live Queue Re-Ranking with Locked Window (`0...(current+2)` untouched), debounced 300ms.
    func scheduleLiveQueueRerank() {
        guard isAlgoV3EligibleSource,
              LicenseManager.shared.algoConfig.enabled,
              UserStore.shared.data.settings.algorithmEnabled else { return }
        liveRerankTask?.cancel()
        let generation = loadGeneration
        liveRerankTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled, let self, self.loadGeneration == generation else { return }
            let lockedEnd = min(self.items.count, self.lastAppearedIndex + 3)
            guard self.items.count - lockedEnd >= 4 else { return }
            let head = Array(self.items.prefix(lockedEnd))
            let tail = Array(self.items.suffix(from: lockedEnd))
            let store = UserStore.shared
            let ss = SmartTasteEngine.shared.state.sourceSettings
            let isForYou = (self.source == .forYou)
            let filteredTail = tail.filter { !store.isBlockedByAlgorithm($0) && (!isForYou || ss.allows($0, store: store)) }
            let built = store.buildAlgoV3Context(
                for: filteredTail,
                isSessionStart: false,
                sessionPositionOffset: lockedEnd,
                enforceForYouSources: isForYou
            )
            let capturedIdx = self.lastAppearedIndex
            let recomposed = await AlgoV3Engine.shared.rankAndCompose(
                candidates: built.candidates,
                context: built.context
            )
            guard !Task.isCancelled,
                  self.loadGeneration == generation,
                  self.lastAppearedIndex == capturedIdx,
                  self.items.count == head.count + tail.count,
                  self.items.suffix(from: lockedEnd).elementsEqual(tail) else { return }
            self.items = head + recomposed
            if self.source == .forYou {
                self.saveInstantStartSnapshot(currentID: self.items.indices.contains(capturedIdx) ? self.items[capturedIdx].id : nil)
            }
        }
    }

    /// Phase 1/2: Mood Drift Top-Up (fetch 15 fresh candidates tuned to new mood and merge after `current + 2`).
    func triggerMoodDriftTopUp() {
        guard source == .forYou,
              LicenseManager.shared.algoConfig.enabled,
              UserStore.shared.data.settings.algorithmEnabled else { return }
        moodTopUpTask?.cancel()
        let generation = loadGeneration
        moodTopUpTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let store = UserStore.shared
            let taste = SmartTasteEngine.shared.state
            let ss = taste.sourceSettings
            let enabledMap: [String: Bool] = [
                "x": ss.includeX && store.data.xSession.isConnected && store.data.xSession.mixIntoForYou,
                "reddit": ss.includeReddit,
                "redgifs": ss.includeReddit,
                "r34": ss.includeRule34,
                "r34video": ss.includeRule34Video,
                "erome": ss.includeErome
            ]
            guard let fresh = await AlgoV3Engine.shared.fetchForYouV2(
                seenKeys: store.allSeenKeysForBloom,
                pinnedTags: store.data.algorithm.boostedTags,
                blockedTags: store.data.algorithm.blockedTags + taste.suppressedTags,
                enabledSources: enabledMap,
                limit: 15
            ), !fresh.isEmpty else { return }
            guard !Task.isCancelled, self.loadGeneration == generation else { return }
            var added: [Gif] = []
            for p in fresh where p.hasPlayableMedia && !store.isBlockedByAlgorithm(p) && !store.isSeen(p) && ss.allows(p, store: store) {
                if self.ids.insert(p.id).inserted && self.mediaKeys.insert(p.canonicalDedupeKey).inserted {
                    added.append(p)
                }
            }
            guard !added.isEmpty else { return }
            let lockedEnd = min(self.items.count, self.lastAppearedIndex + 3)
            let head = Array(self.items.prefix(lockedEnd))
            let tail = Array(self.items.suffix(from: lockedEnd))
            let mergedPool = added + tail
            let built = store.buildAlgoV3Context(
                for: mergedPool,
                isSessionStart: false,
                sessionPositionOffset: lockedEnd,
                enforceForYouSources: true
            )
            let recomposed = await AlgoV3Engine.shared.rankAndCompose(
                candidates: built.candidates,
                context: built.context
            )
            guard !Task.isCancelled, self.loadGeneration == generation else { return }
            let currentLocked = min(self.items.count, self.lastAppearedIndex + 3)
            let currentHead = Array(self.items.prefix(currentLocked))
            let headIDs = Set(currentHead.map(\.id))
            let cleanTail = recomposed.filter { !headIDs.contains($0.id) }
            self.items = currentHead + cleanTail
        }
    }

    /// Phase 2: Persist next 8 ranked ForYou posts for instant cold launch (< 300ms).
    func saveInstantStartSnapshot(currentID: String?) {
        guard source == .forYou, LicenseManager.shared.algoConfig.enabled, !items.isEmpty else { return }
        let startIdx: Int
        if let currentID, let idx = items.firstIndex(where: { $0.id == currentID }) {
            startIdx = min(items.count, idx + 1)
        } else {
            startIdx = 0
        }
        let next8 = Array(items.suffix(from: startIdx).prefix(8))
        guard !next8.isEmpty else { return }
        Task {
            await AlgoV3Engine.shared.saveInstantSnapshot(next8)
        }
    }

    /// Phase 1: "More like this" — boosts session mood and injects 5 closest tag+visual matches at `current + 3...`.
    func injectMoreLikeThis(anchor: Gif, currentID: String?) {
        guard !source.isList, !items.isEmpty else { return }
        let generation = loadGeneration
        let store = UserStore.shared
        let curIdx = currentID.flatMap { id in items.firstIndex(where: { $0.id == id }) } ?? lastAppearedIndex
        let lockedEnd = min(items.count, curIdx + 3)
        let anchorTags = SmartTasteEngine.extractExtendedTags(from: anchor, categories: store.categories)

        Task { @MainActor [weak self] in
            guard let self, self.loadGeneration == generation else { return }
            let tail = Array(self.items.suffix(from: min(self.items.count, lockedEnd)))
            var pool = tail
            // If tail is short, try fetching 15 fresh candidates from /v1/foryou/v2
            if pool.count < 10 && LicenseManager.shared.algoConfig.enabled {
                let taste = SmartTasteEngine.shared.state
                let ss = taste.sourceSettings
                let isForYou = (self.source == .forYou)
                let enabledMap: [String: Bool] = [
                    "x": ss.includeX && store.data.xSession.isConnected && store.data.xSession.mixIntoForYou,
                    "reddit": ss.includeReddit,
                    "redgifs": ss.includeReddit,
                    "r34": ss.includeRule34,
                    "r34video": ss.includeRule34Video,
                    "erome": ss.includeErome
                ]
                if let fetched = await AlgoV3Engine.shared.fetchForYouV2(
                    seenKeys: store.allSeenKeysForBloom,
                    pinnedTags: Array(Set(anchorTags.prefix(4) + store.data.algorithm.boostedTags)),
                    blockedTags: store.data.algorithm.blockedTags + taste.suppressedTags,
                    enabledSources: enabledMap,
                    limit: 15
                ) {
                    for p in fetched where p.hasPlayableMedia && !store.isBlockedByAlgorithm(p) && !store.isSeen(p) && (!isForYou || ss.allows(p, store: store)) {
                        if self.ids.insert(p.id).inserted && self.mediaKeys.insert(p.canonicalDedupeKey).inserted {
                            pool.append(p)
                        }
                    }
                }
            }
            guard self.loadGeneration == generation else { return }
            let built = store.buildAlgoV3Context(
                for: pool,
                isSessionStart: false,
                sessionPositionOffset: lockedEnd,
                enforceForYouSources: self.source == .forYou
            )
            let matches = await AlgoV3Engine.shared.findMoreLikeThisMatches(
                anchor: anchor,
                anchorTags: anchorTags,
                pool: built.candidates,
                limit: 5
            )
            guard self.loadGeneration == generation, !matches.isEmpty else { return }
            let freshCurIdx = currentID.flatMap { id in self.items.firstIndex(where: { $0.id == id }) } ?? self.lastAppearedIndex
            let safeLocked = min(self.items.count, freshCurIdx + 3)
            let head = Array(self.items.prefix(safeLocked))
            let headIDs = Set(head.map(\.id))
            let cleanMatches = matches.filter { !headIDs.contains($0.id) }
            let matchIDs = Set(cleanMatches.map(\.id))
            let remainder = self.items.suffix(from: safeLocked).filter { !matchIDs.contains($0.id) }
            self.items = head + cleanMatches + remainder
        }
    }

    /// A5 / U3: Re-ranks unviewed tail (`index > currentIndex + 1`) cleanly without interrupting playback.
    func rerankUnviewedTail() {
        guard !source.isList, !isProfileOrSavedSource else { return }
        let startIdx = min(items.count, lastAppearedIndex + 2)
        guard items.count - startIdx >= 4 else { return }
        let head = Array(items.prefix(startIdx))
        let tail = Array(items.suffix(from: startIdx))
        let store = UserStore.shared
        let filteredTail = tail.filter { !store.isBlockedByAlgorithm($0) }
        let generation = loadGeneration
        let index = lastAppearedIndex
        rerankTask?.cancel()
        rerankTask = Task { [weak self] in
            let reranked = await store.rankForFeed(filteredTail, triggerVisualPrecompute: false)
            guard !Task.isCancelled, let self, self.loadGeneration == generation, self.lastAppearedIndex == index,
                  self.items.count == head.count + tail.count, self.items.suffix(from: startIdx).elementsEqual(tail) else { return }
            self.items = head + reranked
        }
    }

    var currentAfterCursor: String? { afterCursor }

    var canLoadMore: Bool {
        if case .list = source { return false }
        return hasMore
    }

    private var isInfiniteSource: Bool {
        if case .list = source { return false }
        if isProfileOrSavedSource { return false }
        // R5: Never spin endlessly on specific Rule34 tag searches or empty Saved Tags
        if case .rule34(let tag) = source, !tag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return false
        }
        if case .rule34Sub(let sub, let tag) = source {
            if !tag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
            if sub == .savedTags { return false }
        }
        if case .pixivSub(let sub, let q) = source {
            if !q.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
            if sub == .bookmarks { return false }
        }
        if case .pixivSearch = source { return false }
        return true
    }

    /// Creator profiles and personal bookmarks/likes/saved should ALWAYS start from page 1
    /// and ALWAYS show all posts (even ones you already watched while scrolling feeds).
    private var isProfileOrSavedSource: Bool {
        switch source {
        case .xUser, .xBookmarks, .xLikes, .redditSaved, .redditUpvoted, .ofCreator, .user, .pixivUser, .fanboxCreator, .pixivSub(.bookmarks, _), .eromeUser, .rule34VideoMember:
            return true
        default:
            return false
        }
    }

    private static var cacheDirectory: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("FeedCache", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private static func cacheFileURL(for key: String) -> URL {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-"))
        let safe = String(key.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }.prefix(80))
        return cacheDirectory.appendingPathComponent("\(safe).json")
    }

    private static func loadDiskCacheAsync(for key: String) async -> [Gif] {
        let url = cacheFileURL(for: key)
        return await Task.detached(priority: .utility) {
            guard let data = try? Data(contentsOf: url),
                  let decoded = CryptoBox.openCodable([Gif].self, from: data) else {
                return []
            }
            return decoded
        }.value
    }

    private static func loadDiskCache(for key: String) -> [Gif] {
        let url = cacheFileURL(for: key)
        guard let data = try? Data(contentsOf: url),
              let decoded = CryptoBox.openCodable([Gif].self, from: data) else {
            return []
        }
        return decoded
    }

    private static func saveDiskCache(_ posts: [Gif], for key: String) {
        let slice = Array(posts.prefix(30))
        let url = cacheFileURL(for: key)
        Task.detached(priority: .utility) {
            if let data = CryptoBox.sealCodable(slice) {
                try? data.write(to: url, options: [.atomic])
            }
        }
    }

    private var cursorKey: String {
        let k = source.swipeKey
        return "\(k.kind):\(k.name.lowercased()):\(sort.rawValue)"
    }

    var currentCursor: String? { afterCursor }

    func switchSource(
        _ newSource: FeedSource,
        initialItems: [Gif] = [],
        cursor: String? = nil,
        allowLoadMore: Bool = false
    ) {
        guard newSource != source || !initialItems.isEmpty else {
            Task { await refresh(rotateCursor: true) }
            return
        }
        activeLoadTask?.cancel()
        loadGeneration += 1
        isLoading = false
        source = newSource
        emptyPageStreak = 0
        lastAppearedIndex = 0
        followingRoundRobin = 0
        followingCursors = [:]
        tasteCursors = [:]
        if !initialItems.isEmpty {
            items = initialItems
            ids = Set(initialItems.map(\.id))
            mediaKeys = Set(initialItems.map(\.canonicalDedupeKey))
            hasMore = allowLoadMore
            isSwitching = false
            afterCursor = cursor
            xMixAfterCursor = nil
            ofMixAfterCursor = nil
            redditMixAfterCursor = nil
            r34MixAfterCursor = nil
            pixivMixAfterCursor = nil
            fanboxMixAfterCursor = nil
            longMixAfterCursor = nil
            ofMixOffset = 0
            errorText = nil
        } else {
            items = []
            ids = []
            mediaKeys = []
            seenSimKeys = []
            hasMore = true
            isSwitching = true
            isLoading = false
            errorText = nil
            afterCursor = isProfileOrSavedSource ? nil : UserStore.shared.savedCursor(for: cursorKey)
            activeLoadTask = Task {
                await refresh(keepSavedCursor: !isProfileOrSavedSource)
            }
        }
    }

    func setSort(_ newSort: FeedSort) {
        guard sort != newSort else { return }
        activeLoadTask?.cancel()
        loadGeneration += 1
        sort = newSort
        isSwitching = true
        isLoading = false
        afterCursor = isProfileOrSavedSource ? nil : UserStore.shared.savedCursor(for: cursorKey)
        activeLoadTask = Task {
            await refresh(keepSavedCursor: !isProfileOrSavedSource)
        }
    }

    func setFollowingPlatformFilter(_ filter: FollowingPlatformFilter) {
        guard followingPlatformFilter != filter else { return }
        activeLoadTask?.cancel()
        loadGeneration += 1
        followingPlatformFilter = filter
        isSwitching = true
        isLoading = false
        activeLoadTask = Task {
            await refresh(keepSavedCursor: false)
        }
    }

    func shuffleItems() {
        let store = UserStore.shared
        if items.count > 2 {
            let unseen = items.filter { !store.isSeen($0) }.shuffled()
            if !unseen.isEmpty {
                items = unseen
            } else {
                items = items.shuffled()
            }
        }
        Task { await loadMore() }
    }

    func onItemAppear(_ g: Gif) {
        if let idx = items.firstIndex(where: { $0.id == g.id }) {
            lastAppearedIndex = max(lastAppearedIndex, idx)
        }
        if items.suffix(20).contains(where: { $0.id == g.id }) {
            Task { await loadMore() }
        }
    }

    func prefetchIfNeeded(currentID: String?) {
        if let currentID,
           let idx = items.firstIndex(where: { $0.id == currentID }) {
            if items.count > 600 && idx > 400 && !isProfileOrSavedSource && isInfiniteSource {
                let removed = idx - 150
                items.removeFirst(removed)
                ids = Set(items.map(\.id))
                mediaKeys = Set(items.map(\.canonicalDedupeKey))
                seenSimKeys = Set(items.compactMap(\.contentSimilarityKey))
                lastAppearedIndex = 150
                return
            }
            lastAppearedIndex = max(lastAppearedIndex, idx)
            guard !isLoading, canLoadMore else { return }
            // Phase 2: Prefetch trigger at 60% buffer consumed (<= 40% remaining or < 18 items)
            let remainingBuffer = max(0, items.count - 1 - idx)
            let prefetchThreshold = max(18, Int(Double(lastBatchAppendCount) * 0.40))
            if items.count < 24 || remainingBuffer <= prefetchThreshold {
                Task { await loadMore() }
            }
            return
        }
        guard !isLoading, canLoadMore else { return }
        if items.count < 24 {
            Task { await loadMore() }
        }
    }

    func refresh(keepSavedCursor: Bool = false, rotateCursor: Bool = false) async {
        loadGeneration += 1
        isLoading = false
        items = []
        ids = []
        mediaKeys = []
        seenSimKeys = []
        emptyPageStreak = 0
        lastAppearedIndex = 0
        followingRoundRobin = 0
        followingCursors = [:]
        tasteCursors = [:]
        if isProfileOrSavedSource {
            afterCursor = nil
        } else if rotateCursor {
            if case .forYou = source {
                afterCursor = GoonedAPI.randomForYouCursor(offset: Int.random(in: 0...6) * 25)
            } else if afterCursor == nil {
                afterCursor = UserStore.shared.savedCursor(for: cursorKey)
            }
        } else if !keepSavedCursor {
            afterCursor = UserStore.shared.savedCursor(for: cursorKey)
        }
        xMixAfterCursor = nil
        ofMixAfterCursor = nil
        redditMixAfterCursor = nil
        r34MixAfterCursor = nil
        pixivMixAfterCursor = nil
        fanboxMixAfterCursor = nil
        longMixAfterCursor = nil
        ofMixOffset = 0
        hasMore = true
        errorText = nil
        if case .list = source { hasMore = false; isSwitching = false; return }
        await loadMore()
    }

    func removeDisliked(_ post: Gif, purgeUpcomingOF: Bool = false) {
        let dedupe = post.canonicalDedupeKey
        let sim = post.contentSimilarityKey
        let curIdx = items.firstIndex(where: { $0.id == post.id }) ?? -1
        let store = UserStore.shared
        var nextItems: [Gif] = []
        nextItems.reserveCapacity(items.count)
        for (i, item) in items.enumerated() {
            if item.id == post.id || item.canonicalDedupeKey == dedupe { continue }
            if let sim, let itemSim = item.contentSimilarityKey, sim == itemSim { continue }
            if store.isBlockedByAlgorithm(item) { continue }
            if purgeUpcomingOF && i > curIdx && item.isOnlyFansPost {
                ids.remove(item.id)
                mediaKeys.remove(item.canonicalDedupeKey)
                continue
            }
            nextItems.append(item)
        }
        items = nextItems
        ids.insert(post.id)
        mediaKeys.insert(dedupe)
        if let sim { seenSimKeys.insert(sim) }
    }

    /// Trims unviewed tail items after the current reel and immediately fetches a fresh batch matching updated `#Tags & Taste`.
    func refreshTailForUpdatedTaste(currentID: String?) {
        guard !source.isList, !items.isEmpty else { return }
        loadGeneration += 1
        isLoading = false
        if let currentID, let curIdx = items.firstIndex(where: { $0.id == currentID }) {
            let keepCount = min(items.count, curIdx + 2)
            let dropped = items.suffix(from: keepCount)
            for d in dropped {
                ids.remove(d.id)
                mediaKeys.remove(d.canonicalDedupeKey)
            }
            items = Array(items.prefix(keepCount))
        } else {
            items.removeAll()
            ids.removeAll()
            mediaKeys.removeAll()
        }
        emptyPageStreak = 0
        hasMore = true
        Task { await loadMore() }
    }

    func purgeSuppressedItems(afterCurrentID currentID: String?, purgeUpcomingOF: Bool) {
        let curIdx = currentID.flatMap { id in items.firstIndex(where: { $0.id == id }) } ?? -1
        let store = UserStore.shared
        var nextItems: [Gif] = []
        nextItems.reserveCapacity(items.count)
        for (i, item) in items.enumerated() {
            if store.isBlockedByAlgorithm(item) { continue }
            if purgeUpcomingOF && i > curIdx && item.isOnlyFansPost {
                ids.remove(item.id)
                mediaKeys.remove(item.canonicalDedupeKey)
                continue
            }
            nextItems.append(item)
        }
        items = nextItems
    }

    func loadMore() async {
        guard !isLoading, canLoadMore else { return }
        let generation = loadGeneration
        isLoading = true
        defer {
            if generation == loadGeneration {
                isLoading = false
                isSwitching = false
            }
        }

        Task.detached {
            await SourceHealthRouter.shared.refreshIfNeeded()
        }

        let api = GoonedAPI.shared
        let store = UserStore.shared
        do {
            var totalAddedThisCall = 0
            var attempts = 0
            var fallbackSeen: [Gif] = []
            // Only creator profiles & personal bookmarks/likes/saved should show already-watched videos.
            // Searches (xSearch, ofSearch, longSearch, multiSearch, rule34, subreddit) MUST skip watched videos!
            let isProfileOrSaved: Bool = {
                switch source {
                case .xUser, .xBookmarks, .xLikes, .redditSaved, .redditUpvoted, .ofCreator, .user, .pixivUser, .fanboxCreator, .pixivSub(.bookmarks, _), .eromeUser, .rule34VideoMember:
                    return true
                default:
                    return false
                }
            }()
            let isSearchOrSubreddit: Bool = {
                switch source {
                case .xSearch, .ofSearch, .longSearch, .multiSearch, .subreddit, .pixivSearch:
                    return true
                case .rule34(let tag):
                    return !tag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                case .rule34Sub(_, let tag):
                    return !tag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                case .pixivSub(_, let q):
                    return !q.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                default:
                    return false
                }
            }()
            let maxAttempts = isProfileOrSaved || isSearchOrSubreddit || source == .following ? 5 : (source.isXFeed ? 3 : 4)

            while totalAddedThisCall < 8 && attempts < maxAttempts && hasMore {
                if Task.isCancelled || generation != loadGeneration { return }
                if source.isXFeed && XWebEngine.isRateLimitedNow { break }
                attempts += 1
                let requestedCursor = afterCursor
                let requestedPage = Int(requestedCursor ?? "0") ?? 0
                let resp = try await fetchPage(api: api, store: store, cursor: requestedCursor)
                guard generation == loadGeneration, !Task.isCancelled else { return }

                afterCursor = resp.after
                if !isProfileOrSavedSource {
                    store.setSavedCursor(resp.after, for: cursorKey)
                }

                let isDiscoverySource: Bool = {
                    switch source {
                    case .forYou, .redditHome, .xForYou, .category, .rule34, .rule34Sub, .pixivSub, .ofForYou, .ofTrending, .ofLatest, .ofDMs, .longVideos:
                        return true
                    default:
                        return false
                    }
                }()

                let categories = store.categories
                let pagePosts = resp.posts
                await Task.detached(priority: .userInitiated) {
                    for post in pagePosts { _ = SmartTasteEngine.extractExtendedTags(from: post, categories: categories) }
                }.value
                guard generation == loadGeneration, !Task.isCancelled else { return }
                let playablePosts = resp.posts.filter { post in
                    guard post.hasPlayableMedia else { return false }
                    if isProfileOrSaved { return true }
                    if SmartTasteEngine.shared.isDisliked(post) { return false }
                    if isDiscoverySource && store.isBlockedByAlgorithm(post) { return false }
                    return AdultContentClassifier.isEligible(post, source: source, categories: store.categories, store: store)
                }

                if playablePosts.isEmpty && (resp.after == nil || resp.after?.isEmpty == true) {
                    if isInfiniteSource {
                        emptyPageStreak += 1
                        if emptyPageStreak >= 5 { hasMore = false; break }
                        if case .forYou = source {
                            afterCursor = GoonedAPI.randomForYouCursor(offset: Int.random(in: 0...12) * 25)
                        } else if source.isRule34Feed {
                            if emptyPageStreak >= 4 {
                                hasMore = false
                                break
                            }
                            afterCursor = "\(requestedPage + 1)"
                        } else if case .longVideos = source {
                            let nextP = (Int(requestedCursor ?? "1") ?? 1) + 1
                            afterCursor = "\(nextP)"
                        } else {
                            store.setSavedCursor(nil, for: cursorKey)
                            afterCursor = nil
                        }
                        continue
                    } else if attempts == 1 && store.savedCursor(for: cursorKey) != nil {
                        store.setSavedCursor(nil, for: cursorKey)
                        afterCursor = nil
                        continue
                    } else {
                        hasMore = false
                    }
                }

                var batchUnseen: [Gif] = []
                for post in playablePosts {
                    guard ids.insert(post.id).inserted else { continue }
                    guard mediaKeys.insert(post.canonicalDedupeKey).inserted else { continue }
                    if !isProfileOrSaved, let sim = post.contentSimilarityKey, !seenSimKeys.insert(sim).inserted { continue }
                    if !isProfileOrSaved && store.isSeen(post) {
                        fallbackSeen.append(post)
                    } else {
                        batchUnseen.append(post)
                    }
                }

                let visualStrictness = store.data.settings.visualAIStrictness
                let shouldRunVisualAI = visualStrictness > 0 && !isProfileOrSavedSource && !source.isList && !batchUnseen.isEmpty
                let visualBlockSoloMale = (visualStrictness >= 2) ? true : SmartTasteEngine.shared.hasMaleOrDickSuppression
                let visualAllowFemboy = SmartTasteEngine.shared.prefersFemboyOrTrans
                let currentGen = self.loadGeneration

                switch source {
                case .forYou:
                    // fetchBalancedForYou already ranks/composes via Algo v3 or balanced fallback; preserve order!
                    SmartTasteEngine.shared.ingestPostsIntoCreatorGraph(batchUnseen, categories: store.categories)
                    SmartTasteEngine.shared.precomputeVisualSimilarity(for: batchUnseen)
                case .redditHome, .xForYou, .category, .rule34, .rule34Sub, .ofForYou, .ofTrending, .ofLatest, .ofDMs, .longVideos:
                    if LicenseManager.shared.algoConfig.enabled && store.data.settings.algorithmEnabled {
                        SmartTasteEngine.shared.ingestPostsIntoCreatorGraph(batchUnseen, categories: store.categories)
                        SmartTasteEngine.shared.precomputeVisualSimilarity(for: batchUnseen)
                        let built = store.buildAlgoV3Context(
                            for: batchUnseen,
                            isSessionStart: items.isEmpty,
                            sessionPositionOffset: items.count
                        )
                        batchUnseen = await AlgoV3Engine.shared.rankAndCompose(
                            candidates: built.candidates,
                            context: built.context
                        )
                    } else {
                        batchUnseen = await store.rankForFeed(batchUnseen)
                    }
                    guard generation == loadGeneration, !Task.isCancelled else { return }
                case .pixivSub:
                    // Leave FANBOX / Pixiv untouched by Algo v3 (existing behavior preserved)
                    batchUnseen = await store.rankForFeed(batchUnseen)
                    guard generation == loadGeneration, !Task.isCancelled else { return }
                default:
                    break
                }

                // Stream unseen items into the feed immediately (non-blocking visual AI runs in background)
                if !batchUnseen.isEmpty {
                    emptyPageStreak = 0
                    lastBatchAppendCount = max(lastBatchAppendCount, batchUnseen.count)
                    items.append(contentsOf: batchUnseen)
                    totalAddedThisCall += batchUnseen.count
                    isSwitching = false
                    Self.saveDiskCache(isProfileOrSaved ? Array(items.prefix(30)) : Array(items.suffix(18)), for: cursorKey)
                    if source == .forYou {
                        saveInstantStartSnapshot(currentID: items.indices.contains(lastAppearedIndex) ? items[lastAppearedIndex].id : nil)
                    }

                    if shouldRunVisualAI {
                        let batchSnapshot = batchUnseen
                        Task { @MainActor [weak self] in
                            let scored = await VPSVisualAI.shared.filterAndScore(
                                posts: batchSnapshot,
                                blockSoloMale: visualBlockSoloMale,
                                preferFemale: true,
                                allowFemboy: visualAllowFemboy
                            )
                            guard let self, self.loadGeneration == currentGen else { return }
                            let batchIDSet = Set(batchSnapshot.map(\.id))
                            let survivingRank: [String: Int] = Dictionary(
                                uniqueKeysWithValues: scored.enumerated().map { ($0.element.id, $0.offset) }
                            )
                            let protectedCount = min(self.items.count, self.lastAppearedIndex + 2)
                            guard self.items.count > protectedCount else { return }
                            let head = Array(self.items.prefix(protectedCount))
                            let tail = Array(self.items.suffix(from: protectedCount))
                            var keptTail: [Gif] = []
                            keptTail.reserveCapacity(tail.count)
                            var batchIndices: [Int] = []
                            var batchKept: [Gif] = []
                            for post in tail {
                                if batchIDSet.contains(post.id) {
                                    if survivingRank[post.id] != nil {
                                        batchIndices.append(keptTail.count)
                                        batchKept.append(post)
                                        keptTail.append(post)
                                    }
                                } else {
                                    keptTail.append(post)
                                }
                            }
                            if batchKept.count > 1 {
                                let sortedBatch = batchKept.sorted {
                                    (survivingRank[$0.id] ?? Int.max) < (survivingRank[$1.id] ?? Int.max)
                                }
                                for (slotIdx, post) in zip(batchIndices, sortedBatch) {
                                    keptTail[slotIdx] = post
                                }
                            }
                            if keptTail.count != tail.count || zip(keptTail, tail).contains(where: { $0.id != $1.id }) {
                                self.items = head + keptTail
                            }
                        }
                    }
                } else {
                    emptyPageStreak += 1
                    if isInfiniteSource && emptyPageStreak >= 5 { hasMore = false; break }
                    if !isInfiniteSource {
                        if isProfileOrSaved {
                            if (resp.after == nil || resp.after?.isEmpty == true) || emptyPageStreak >= 5 {
                                hasMore = false
                            }
                        } else if emptyPageStreak >= 3 {
                            hasMore = false
                        }
                    }
                    if isInfiniteSource {
                        if case .forYou = source {
                            afterCursor = GoonedAPI.randomForYouCursor(offset: Int.random(in: 0...16) * 25)
                        } else if source.isRule34Feed {
                            if emptyPageStreak >= 4 {
                                hasMore = false
                                break
                            }
                            if resp.after == nil || resp.after?.isEmpty == true {
                                afterCursor = "\(requestedPage + 1)"
                            }
                        } else if case .longVideos = source {
                            if resp.after == nil || resp.after?.isEmpty == true {
                                let nextP = (Int(requestedCursor ?? "1") ?? 1) + 1
                                afterCursor = "\(nextP)"
                            }
                        } else if case .longSearch = source {
                            if resp.after == nil || resp.after?.isEmpty == true {
                                let nextP = (Int(requestedCursor ?? "1") ?? 1) + 1
                                afterCursor = "\(nextP)"
                            }
                        } else if case .multiSearch = source {
                            if resp.after == nil || resp.after?.isEmpty == true {
                                let nextP = (Int(requestedCursor ?? "1") ?? 1) + 1
                                afterCursor = "\(nextP)"
                            }
                        } else if case .ofSearch = source {
                            if resp.after == nil || resp.after?.isEmpty == true {
                                let nextOff = (Int(requestedCursor ?? "0") ?? 0) + 20
                                afterCursor = "\(nextOff)"
                            }
                        } else if source == .xForYou && store.data.xSession.isConnected && emptyPageStreak >= 2 {
                            let blocked = Set(store.data.algorithm.blockedTags + SmartTasteEngine.shared.state.suppressedTags)
                            let fallbackTag = store.data.algorithm.tagWeights
                                .filter { $0.value > 0 && !blocked.contains($0.key.lowercased()) }
                                .sorted { $0.value > $1.value }
                                .randomElement()?.key
                            let q = fallbackTag.map { "nsfw \($0)" } ?? "nsfw"
                            let xFallback = await XAPI.search(q, sort: sort.rawValue, after: nil)
                            let extra = xFallback.posts.filter {
                                $0.hasPlayableMedia
                                && !store.isBlockedByAlgorithm($0)
                                && AdultContentClassifier.isEligible($0, source: source, categories: store.categories, store: store)
                                && !store.isSeen($0)
                                && ids.insert($0.id).inserted
                                && mediaKeys.insert($0.canonicalDedupeKey).inserted
                            }
                            guard generation == loadGeneration, !Task.isCancelled else { return }
                            if !extra.isEmpty {
                                emptyPageStreak = 0
                                items.append(contentsOf: extra)
                                totalAddedThisCall += extra.count
                                isSwitching = false
                                Self.saveDiskCache(isProfileOrSaved ? Array(items.prefix(30)) : Array(items.suffix(18)), for: cursorKey)
                            }
                        } else if resp.after == nil || resp.after?.isEmpty == true {
                            afterCursor = nil
                        }
                    }
                }

                if source.isXFeed && !batchUnseen.isEmpty && (!isProfileOrSaved || totalAddedThisCall >= 6) { break }
                if resp.after == nil || resp.after?.isEmpty == true {
                    if !isInfiniteSource { break }
                }
            }

            // Never fall back to seen items on discovery / For You / main feeds (prevents repeating videos)
            if items.isEmpty && !fallbackSeen.isEmpty && (isProfileOrSaved || isSearchOrSubreddit || source == .following) && !source.isXFeed {
                items.append(contentsOf: fallbackSeen.shuffled())
            }

            if items.isEmpty && source.isXFeed && !store.data.xSession.isConnected {
                errorText = "Connect your personal X account to load X videos."
            } else if items.isEmpty && source.isXFeed && XWebEngine.isRateLimitedNow {
                errorText = "X rate limit reached — wait ~30s and tap Retry."
            } else if items.isEmpty && source.isRedditPersonalFeed && !store.data.redditSession.isConnected {
                errorText = "Connect your personal Reddit account to load your Reddit feeds."
            } else if items.isEmpty && source.requiresPixivAuth && !store.data.pixivSession.isConnected {
                errorText = "Connect your Pixiv account to unlock Pixiv Following & Bookmarks."
            } else if items.isEmpty && (source == .xFollowing || source == .following) {
                errorText = "No recent videos from accounts you follow yet. Follow creators in For You or tap Retry."
            } else if items.isEmpty {
                errorText = "Couldn't load \(source.displayTitle) yet. Tap Retry."
                LicenseManager.shared.reportError(source: source.displayTitle, detail: "Empty feed load (\(source.swipeKey.kind))")
            } else {
                errorText = nil
            }

            let needsMoreSoon = (items.count < 16 && emptyPageStreak == 0)
                || (isInfiniteSource && lastAppearedIndex >= max(0, items.count - 6) && emptyPageStreak < 5)
                || (isProfileOrSaved && lastAppearedIndex >= max(0, items.count - 12) && emptyPageStreak < 3)
            if !Task.isCancelled && canLoadMore && needsMoreSoon {
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 280_000_000)
                    guard let self, self.loadGeneration == generation else { return }
                    await self.loadMore()
                }
            }
        } catch {
            guard generation == loadGeneration, !Task.isCancelled else { return }
            // Keep existing playable items visible on transient errors; only show an error card if feed is empty
            if items.isEmpty {
                if !store.data.downloaded.isEmpty {
                    errorText = "Offline — tap Likes/Vault tab to watch your \(store.data.downloaded.count) downloaded videos."
                } else {
                    errorText = "Couldn't load posts. Tap to retry."
                }
            }
        }
    }

    private func fetchPage(api: GoonedAPI, store: UserStore, cursor: String?) async throws -> GoonedFeedResponse {
        switch source {
        case .forYou:
            return await fetchBalancedForYou(api: api, store: store, cursor: cursor)
        case .following:
            return await fetchMultiFollowing(api: api, store: store)
        case .category(let name):
            let recentSeen = store.recentSeenIDs
            let resp = try await api.category(
                name,
                sort: sort.rawValue,
                after: cursor,
                excludedHead: recentSeen,
                limit: 25
            )
            if resp.posts.isEmpty,
               let cat = store.categories.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }),
               let randomSub = cat.subreddits.randomElement() {
                return try await api.subreddit(randomSub, sort: sort.rawValue, after: nil, limit: 25)
            }
            return resp
        case .subreddit(let sub):
            return try await api.subreddit(sub, sort: sort.rawValue, after: cursor, limit: 25)
        case .user(let u):
            return try await api.user(u, sort: sort.rawValue, after: cursor, limit: 25)
        case .xForYou:
            return await XAPI.forYou(after: cursor)
        case .xFollowing:
            return await XAPI.following(after: cursor)
        case .xBookmarks:
            return await XAPI.bookmarks(after: cursor)
        case .xLikes:
            return await XAPI.likes(after: cursor)
        case .xImages:
            return await XAPI.images(after: cursor)
        case .xSearch(let query):
            return await XAPI.search(query, sort: sort.rawValue, after: cursor)
        case .xUser(let handle):
            return await XAPI.userMedia(handle, after: cursor)
        case .redditHome:
            return await fetchTailoredRedditHome(api: api, store: store, cursor: cursor)
        case .redditPopular:
            return try await RedditPersonalAPI.shared.followingFeed(after: cursor)
        case .redditSaved:
            return try await RedditPersonalAPI.shared.savedFeed(after: cursor)
        case .redditUpvoted:
            return try await RedditPersonalAPI.shared.upvotedFeed(after: cursor)
        case .rule34(let tag):
            return await Rule34API.shared.fetchFeed(
                tag: tag,
                sort: sort.rawValue,
                after: cursor,
                credentials: store.data.r34Credentials
            )
        case .rule34Sub(let subChannel, let tag):
            return await Rule34API.shared.fetchSubChannel(
                subChannel: subChannel,
                tag: tag.isEmpty ? nil : tag,
                sort: sort.rawValue,
                after: cursor,
                credentials: store.data.r34Credentials
            )
        case .rule34VideoMember(let memberId, _):
            return await Rule34VideoAPI.shared.fetchRule34VideoMember(memberId: memberId, after: cursor)
        case .pixivSub(let sub, let query):
            return await PixivAPI.fetchSubChannel(sub, query: query, after: cursor)
        case .pixivSearch(let query):
            return await PixivAPI.search(query, after: cursor)
        case .pixivUser(let userId, _):
            return await PixivAPI.userWorks(userId: userId, after: cursor)
        case .fanboxCreator(let creatorId, _):
            return await PixivAPI.fanboxCreator(creatorId: creatorId, after: cursor)
        case .ofForYou:
            var seeds: [String] = []
            for ofc in store.data.followedOFCreators {
                if !ofc.name.isEmpty { seeds.append(ofc.name) }
                if !ofc.id.isEmpty && !seeds.contains(ofc.id) { seeds.append(ofc.id) }
            }
            for s in SmartTasteEngine.shared.topOnlyFansSeedHandles(limit: 8) where !seeds.contains(s) {
                seeds.append(s)
            }
            let tasteTags = SmartTasteEngine.shared.activeQueryTags(
                pinned: store.data.algorithm.boostedTags,
                blocked: store.data.algorithm.blockedTags,
                count: 6
            )
            return await OnlyFansAPI.shared.forYou(
                after: cursor,
                seedCreatorIds: seeds,
                tasteTags: tasteTags
            )
        case .ofTrending:
            return await OnlyFansAPI.shared.trending(after: cursor)
        case .ofLatest:
            return await OnlyFansAPI.shared.latest(after: cursor)
        case .ofDMs:
            return await OnlyFansAPI.shared.dms(after: cursor)
        case .ofCreator(let id, let handle, let displayName):
            return await OnlyFansAPI.shared.creatorFeed(
                id: id,
                handle: handle,
                displayName: displayName,
                sort: sort.rawValue,
                after: cursor
            )
        case .ofSearch(let query):
            return await OnlyFansAPI.shared.searchPosts(query, after: cursor)
        case .longVideos(let site):
            return await LongVideoAPI.shared.fetchFeed(site: site, sort: sort.rawValue, query: nil, after: cursor)
        case .longSearch(let site, let query):
            return await LongVideoAPI.shared.fetchFeed(site: site, sort: sort.rawValue, query: query, after: cursor)
        case .eromeUser(let username):
            return await LongVideoAPI.shared.fetchEromeUser(username: username, after: cursor)
        case .multiSearch(let query):
            return await fetchMultiSearch(query: query, after: cursor, api: api, store: store)
        case .list:
            return GoonedFeedResponse(posts: [], after: nil)
        }
    }

    /// Tailored Reddit Home: blends General NSFW Reddit discovery, taste-matched subreddits/categories,
    /// and the user's personal Reddit home feed — ranked & personalized by UserStore + SmartTasteEngine.
    private func fetchTailoredRedditHome(
        api: GoonedAPI,
        store: UserStore,
        cursor: String?
    ) async -> GoonedFeedResponse {
        let algo = store.data.algorithm
        let activeTasteTags = SmartTasteEngine.shared.activeQueryTags(
            pinned: algo.boostedTags,
            blocked: algo.blockedTags,
            count: 6
        )
        let generation = loadGeneration
        let topSubs = Array(store.topAlgorithmSubreddits.prefix(4))
        let rot = self.ofMixOffset
        self.ofMixOffset += 1

        let curPR = self.redditMixAfterCursor
        let tagPickForHome: String? = !activeTasteTags.isEmpty
            ? activeTasteTags[rot % activeTasteTags.count].replacingOccurrences(of: "_", with: "")
            : nil
        let subPickForHome: String? = !topSubs.isEmpty ? topSubs[rot % topSubs.count] : nil
        let catCursor = tagPickForHome.flatMap { tasteCursors["cat:\($0)"] }
        let tagSubCursor = tagPickForHome.flatMap { tasteCursors["tsub:\($0)"] }
        let subCursor = subPickForHome.flatMap { tasteCursors["sub:\($0)"] }

        let sortValue = sort.rawValue
        async let personalTask: GoonedFeedResponse? = store.data.redditSession.isConnected
            ? await withTimeoutOrNil(seconds: 4.5) { try? await RedditPersonalAPI.shared.homeFeed(after: curPR) }
            : nil
        async let generalNsfwTask: GoonedFeedResponse? = withTimeoutOrNil(seconds: 4.5) {
            try? await api.forYou(sort: sortValue, after: cursor, limit: 24)
        }
        async let tasteTask: (posts: [Gif], nextCat: String?, nextTagSub: String?, nextSub: String?) = {
            var batch: [Gif] = []
            var outCat: String? = nil
            var outTagSub: String? = nil
            var outSub: String? = nil
            if let pick = tagPickForHome {
                if let cat = try? await api.category(pick, sort: self.sort.rawValue, after: catCursor, limit: 16), !cat.posts.isEmpty {
                    batch.append(contentsOf: cat.posts)
                    outCat = cat.after
                } else if let sub = try? await api.subreddit(pick, sort: self.sort.rawValue, after: tagSubCursor, limit: 16) {
                    batch.append(contentsOf: sub.posts)
                    outTagSub = sub.after
                }
            }
            if let subPick = subPickForHome {
                if let subResp = try? await api.subreddit(subPick, sort: self.sort.rawValue, after: subCursor, limit: 14) {
                    batch.append(contentsOf: subResp.posts)
                    outSub = subResp.after
                }
            }
            return (batch, outCat, outTagSub, outSub)
        }()

        let (pResp, gResp, tRes) = await (personalTask, generalNsfwTask, tasteTask)
        guard generation == loadGeneration else { return GoonedFeedResponse(posts: [], after: nil) }
        if let pa = pResp?.after { self.redditMixAfterCursor = pa }
        if let pick = tagPickForHome {
            if let c = tRes.nextCat { tasteCursors["cat:\(pick)"] = c }
            if let ts = tRes.nextTagSub { tasteCursors["tsub:\(pick)"] = ts }
        }
        if let subPick = subPickForHome, let s = tRes.nextSub {
            tasteCursors["sub:\(subPick)"] = s
        }

        var combined: [Gif] = []
        var seen = Set<String>()
        let buckets = [pResp?.posts ?? [], tRes.posts, gResp?.posts ?? []]
        let maxLen = buckets.map(\.count).max() ?? 0
        for i in 0..<maxLen {
            for b in buckets where i < b.count {
                let g = b[i]
                if seen.insert(g.id).inserted { combined.append(g) }
            }
        }
        let nextCursor = gResp?.after ?? GoonedAPI.randomForYouCursor(offset: Int.random(in: 1...10) * 25)
        return GoonedFeedResponse(posts: combined, after: nextCursor)
    }

    private nonisolated func withTimeoutOrNil<T: Sendable>(
        seconds: Double,
        operation: @escaping @Sendable () async -> T?
    ) async -> T? {
        await withTaskGroup(of: T?.self) { group in
            group.addTask {
                await operation()
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    private func fetchMultiFollowing(
        api: GoonedAPI,
        store: UserStore
    ) async -> GoonedFeedResponse {
        let filter = followingPlatformFilter
        let subs = store.data.followedSubreddits
        let users = store.data.followedUsers
        let xUsers = store.data.followedXUsers
        let ofCreators = store.data.followedOFCreators
        let r34Tags = store.data.savedRule34Tags
        let r34Creds = store.data.r34Credentials
        let sortRaw = sort.rawValue

        var poolKeys: [String] = []
        if filter == .all || filter == .reddit {
            if !subs.isEmpty || !users.isEmpty { poolKeys.append("reddit") }
            if store.data.redditSession.isConnected { poolKeys.append("reddit_personal") }
        }
        if filter == .all || filter == .x {
            if store.data.xSession.isConnected { poolKeys.append("x_following") }
            for xu in xUsers { poolKeys.append("x_user:\(xu)") }
        }
        if filter == .all || filter == .onlyfans {
            for ofc in ofCreators { poolKeys.append("of_creator:\(ofc.id)|\(ofc.name)") }
        }
        if filter == .all || filter == .rule34 {
            for tag in r34Tags {
                let clean = tag.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty { poolKeys.append("r34_tag:\(clean)") }
            }
        }
        if filter == .all || filter == .pixiv {
            if !store.data.pixivSession.phpSessId.isEmpty { poolKeys.append("pixiv_following") }
            if !store.data.pixivSession.fanboxSessId.isEmpty { poolKeys.append("fanbox_following") }
        }

        guard !poolKeys.isEmpty else {
            hasMore = false
            return GoonedFeedResponse(posts: [], after: nil)
        }

        // Fetch up to 4 distinct pools in parallel on each scroll batch
        var selectedPools: [(key: String, cursor: String?)] = []
        let batchCount = min(4, poolKeys.count)
        for _ in 0..<batchCount {
            let k = poolKeys[followingRoundRobin % poolKeys.count]
            followingRoundRobin += 1
            if !selectedPools.contains(where: { $0.key == k }) {
                selectedPools.append((key: k, cursor: followingCursors[k]))
            }
        }

        var collected: [Gif] = []
        let generation = loadGeneration
        var nextCursors: [String: String] = [:]

        await withTaskGroup(of: (String, GoonedFeedResponse).self) { group in
            for entry in selectedPools {
                let poolKey = entry.key
                let poolCursor = entry.cursor
                group.addTask {
                    let resp = await self.withTimeoutOrNil(seconds: 4.5) { () -> GoonedFeedResponse? in
                    let resp: GoonedFeedResponse
                    if poolKey == "reddit" {
                        resp = (try? await api.following(subreddits: subs, users: users, after: poolCursor)) ?? GoonedFeedResponse(posts: [], after: nil)
                    } else if poolKey == "reddit_personal" {
                        resp = (try? await RedditPersonalAPI.shared.followingFeed(after: poolCursor)) ?? GoonedFeedResponse(posts: [], after: nil)
                    } else if poolKey == "x_following" {
                        resp = await XAPI.following(after: poolCursor)
                    } else if poolKey == "pixiv_following" {
                        resp = await PixivAPI.fetchSubChannel(.following, query: "", after: poolCursor)
                    } else if poolKey == "fanbox_following" {
                        resp = await PixivAPI.fetchSubChannel(.fanbox, query: "", after: poolCursor)
                    } else if poolKey.hasPrefix("x_user:") {
                        let handle = String(poolKey.dropFirst("x_user:".count))
                        resp = await XAPI.userMedia(handle, after: poolCursor)
                    } else if poolKey.hasPrefix("r34_tag:") {
                        let tag = String(poolKey.dropFirst("r34_tag:".count))
                        resp = await Rule34API.shared.fetchFeed(tag: tag, sort: sortRaw, after: poolCursor, credentials: r34Creds)
                    } else {
                        let raw = String(poolKey.dropFirst("of_creator:".count))
                        let parts = raw.split(separator: "|", maxSplits: 1).map(String.init)
                        let cid = parts.first ?? raw
                        let chandle = parts.count > 1 ? parts[1] : cid
                        resp = await OnlyFansAPI.shared.creatorFeed(id: cid, handle: chandle, sort: sortRaw, after: poolCursor)
                    }
                    return resp
                    } ?? GoonedFeedResponse(posts: [], after: nil)
                    return (poolKey, resp)
                }
            }
            for await (poolKey, resp) in group {
                if let next = resp.after, !next.isEmpty {
                    nextCursors[poolKey] = next
                }
                collected.append(contentsOf: resp.posts)
            }
        }

        guard generation == loadGeneration else { return GoonedFeedResponse(posts: [], after: nil) }
        for (k, v) in nextCursors {
            followingCursors[k] = v
        }

        return GoonedFeedResponse(posts: collected.shuffled(), after: "following_\(followingRoundRobin)")
    }

    // MARK: - Balanced Multi-Source General For You

    private func fetchBalancedForYou(
        api: GoonedAPI,
        store: UserStore,
        cursor: String?
    ) async -> GoonedFeedResponse {
        let generation = loadGeneration
        let taste = SmartTasteEngine.shared.state
        let settings = taste.sourceSettings
        let rawWeights = taste.sourceWeights
        let algoV3Enabled = LicenseManager.shared.algoConfig.enabled && store.data.settings.algorithmEnabled

        let health = SourceHealthRouter.shared
        let wantReddit = settings.includeReddit && health.isHealthy("reddit")
        let wantOF = settings.includeOnlyFans
        let wantX = settings.includeX && store.data.xSession.isConnected && store.data.xSession.mixIntoForYou
        let wantRule34 = (settings.includeRule34 || settings.includeRule34Video) && health.isHealthy("rule34video")
        let wantPixiv = settings.includePixiv && store.data.pixivSession.isConnected && store.data.pixivSession.mixIntoForYou
        let wantFanbox = settings.includeFanbox && !store.data.pixivSession.fanboxSessId.isEmpty && store.data.pixivSession.mixIntoForYou
        let wantLong = (settings.includeLongVideos || settings.includeErome) && health.isHealthy("eporner")
        let wantPersonalReddit = settings.includeReddit && store.data.redditSession.isConnected && store.data.redditSession.mixIntoForYou
        let wantV2 = algoV3Enabled && (settings.includeReddit || settings.includeRule34 || settings.includeRule34Video || settings.includeErome)

        let enabledV2Map: [String: Bool] = [
            "x": wantX,
            "reddit": settings.includeReddit,
            "redgifs": settings.includeReddit,
            "r34": settings.includeRule34,
            "r34video": settings.includeRule34Video,
            "erome": settings.includeErome
        ]
        let seenForBloom = wantV2 ? store.allSeenKeysForBloom : []
        let pinnedTags = store.data.algorithm.boostedTags
        let blockedTags = store.data.algorithm.blockedTags + taste.suppressedTags

        let curX = self.xMixAfterCursor
        let curOFCursor = self.ofMixAfterCursor
        let curR34Cursor = self.r34MixAfterCursor
        let curPixivCursor = self.pixivMixAfterCursor
        let curFanboxCursor = self.fanboxMixAfterCursor
        let curLongCursor = self.longMixAfterCursor
        let curOF = self.ofMixOffset

        let algo = store.data.algorithm
        let activeTasteTags = SmartTasteEngine.shared.activeQueryTags(
            pinned: algo.boostedTags,
            blocked: algo.blockedTags,
            count: 6
        )
        let topLearnedSubs = Array(store.topAlgorithmSubreddits.prefix(4))
        var ofSeeds: [String] = []
        for ofc in store.data.followedOFCreators {
            if !ofc.name.isEmpty { ofSeeds.append(ofc.name) }
            if !ofc.id.isEmpty && !ofSeeds.contains(ofc.id) { ofSeeds.append(ofc.id) }
        }
        for s in SmartTasteEngine.shared.topOnlyFansSeedHandles(limit: 6) where !ofSeeds.contains(s) {
            ofSeeds.append(s)
        }

        // A4: Per-tag / per-sub pagination cursors so Reddit Taste never repeats Page 1
        let tagPickForYou: String? = !activeTasteTags.isEmpty
            ? activeTasteTags[curOF % activeTasteTags.count].replacingOccurrences(of: "_", with: "")
            : nil
        let subPickForYou: String? = !topLearnedSubs.isEmpty ? topLearnedSubs[curOF % topLearnedSubs.count] : nil
        let fyCatCursor = tagPickForYou.flatMap { tasteCursors["fycat:\($0)"] }
        let fyTagSubCursor = tagPickForYou.flatMap { tasteCursors["fytsub:\($0)"] }
        let fySubCursor = subPickForYou.flatMap { tasteCursors["fysub:\($0)"] }
        let r34Creds = store.data.r34Credentials
        let sortRaw = self.sort.rawValue
        let r34SubChannel: Rule34SubChannel = (!settings.includeRule34 && settings.includeRule34Video) ? .r34Video : .all
        let longSite: LongVideoSite = (!settings.includeLongVideos && settings.includeErome) ? .erome : .all

        struct TasteBatchResult: Sendable {
            let posts: [Gif]
            let nextCat: String?
            let nextTagSub: String?
            let nextSub: String?
        }

        // Run VPS /v1/foryou/v2 in parallel with OnlyFans, X, Pixiv, FANBOX, Long Videos, and Personal Reddit
        async let v2Task: [Gif]? = wantV2
            ? await AlgoV3Engine.shared.fetchForYouV2(
                seenKeys: seenForBloom,
                pinnedTags: pinnedTags,
                blockedTags: blockedTags,
                enabledSources: enabledV2Map,
                limit: 55
            )
            : nil
        async let ofTask: GoonedFeedResponse? = wantOF
            ? await withTimeoutOrNil(seconds: 2.8) {
                await OnlyFansAPI.shared.forYou(
                    after: curOFCursor,
                    seedCreatorIds: ofSeeds,
                    tasteTags: activeTasteTags
                )
            }
            : nil
        async let xTask: GoonedFeedResponse? = wantX
            ? await withTimeoutOrNil(seconds: 2.8) {
                await XAPI.forYou(after: curX)
            }
            : nil
        async let pixivTask: GoonedFeedResponse? = wantPixiv
            ? await withTimeoutOrNil(seconds: 2.8) {
                await PixivAPI.fetchSubChannel(.forYou, query: "", after: curPixivCursor)
            }
            : nil
        async let fanboxTask: GoonedFeedResponse? = wantFanbox
            ? await withTimeoutOrNil(seconds: 2.8) {
                await PixivAPI.fetchSubChannel(.fanbox, query: "", after: curFanboxCursor)
            }
            : nil
        async let longTask: GoonedFeedResponse? = wantLong
            ? await withTimeoutOrNil(seconds: 2.8) {
                await LongVideoAPI.shared.fetchFeed(site: longSite, sort: sortRaw, query: nil, after: curLongCursor)
            }
            : nil
        let curPRForYou = self.redditMixAfterCursor
        async let personalRedditTask: GoonedFeedResponse? = wantPersonalReddit
            ? await withTimeoutOrNil(seconds: 2.8) {
                try? await RedditPersonalAPI.shared.homeFeed(after: curPRForYou)
            }
            : nil

        // Await v2 first (while OF/X/Pixiv/FANBOX/Long/PersonalReddit are already in flight)
        // so we only run generic Reddit/R34 fallback when v2 did not already supply them.
        let v2Posts = (await v2Task) ?? []
        let v2HasReddit = v2Posts.contains { !$0.isXPost && !$0.isOnlyFansPost && !$0.isRule34Post && !$0.isRule34VideoPost && !$0.isLongVideoPost && !$0.isEromePost && !$0.isPixivPost && !$0.isFanboxPost }
        let v2HasR34 = v2Posts.contains { $0.isRule34Post || $0.isRule34VideoPost }
        let needFallbackReddit = wantReddit && !v2HasReddit
        let needFallbackR34 = wantRule34 && !v2HasR34

        async let redditTask: GoonedFeedResponse? = needFallbackReddit
            ? await withTimeoutOrNil(seconds: 2.8) {
                try? await api.forYou(sort: sortRaw, after: cursor, limit: 20)
            }
            : nil
        async let redditTasteTask: TasteBatchResult = {
            guard needFallbackReddit else { return TasteBatchResult(posts: [], nextCat: nil, nextTagSub: nil, nextSub: nil) }
            return await withTimeoutOrNil(seconds: 2.8) {
                var tasteBatch: [Gif] = []
                var outCat: String? = nil
                var outTagSub: String? = nil
                var outSub: String? = nil
                if let tagPick = tagPickForYou {
                    if let catResp = try? await api.category(tagPick, sort: sortRaw, after: fyCatCursor, limit: 14),
                       !catResp.posts.isEmpty {
                        tasteBatch.append(contentsOf: catResp.posts)
                        outCat = catResp.after
                    } else if let subResp = try? await api.subreddit(tagPick, sort: sortRaw, after: fyTagSubCursor, limit: 14) {
                        tasteBatch.append(contentsOf: subResp.posts)
                        outTagSub = subResp.after
                    }
                }
                if let subPick = subPickForYou {
                    if let subResp = try? await api.subreddit(subPick, sort: sortRaw, after: fySubCursor, limit: 12) {
                        tasteBatch.append(contentsOf: subResp.posts)
                        outSub = subResp.after
                    }
                }
                return TasteBatchResult(posts: tasteBatch, nextCat: outCat, nextTagSub: outTagSub, nextSub: outSub)
            } ?? TasteBatchResult(posts: [], nextCat: nil, nextTagSub: nil, nextSub: nil)
        }()
        async let r34Task: GoonedFeedResponse? = needFallbackR34
            ? await withTimeoutOrNil(seconds: 2.8) {
                await Rule34API.shared.fetchSubChannel(subChannel: r34SubChannel, tag: nil, sort: sortRaw, after: curR34Cursor, credentials: r34Creds)
            }
            : nil

        let (rResp, rTasteRes, ofResp, xResp, r34Resp, pixivResp, fanboxResp, longResp, prResp) = await (
            redditTask, redditTasteTask, ofTask, xTask, r34Task, pixivTask, fanboxTask, longTask, personalRedditTask
        )

        guard generation == loadGeneration else { return GoonedFeedResponse(posts: [], after: nil) }
        if let xa = xResp?.after { self.xMixAfterCursor = xa }
        if let ofa = ofResp?.after { self.ofMixAfterCursor = ofa }
        if let r34a = r34Resp?.after { self.r34MixAfterCursor = r34a }
        if let pxa = pixivResp?.after { self.pixivMixAfterCursor = pxa }
        if let fba = fanboxResp?.after { self.fanboxMixAfterCursor = fba }
        if let lga = longResp?.after { self.longMixAfterCursor = lga }
        if let pra = prResp?.after { self.redditMixAfterCursor = pra }
        if let tagPick = tagPickForYou {
            if let c = rTasteRes.nextCat { tasteCursors["fycat:\(tagPick)"] = c }
            if let ts = rTasteRes.nextTagSub { tasteCursors["fytsub:\(tagPick)"] = ts }
        }
        if let subPick = subPickForYou, let s = rTasteRes.nextSub {
            tasteCursors["fysub:\(subPick)"] = s
        }
        self.ofMixOffset += 1

        func filterAllowed(_ posts: [Gif]?) -> [Gif] {
            guard let posts else { return [] }
            return posts.filter { post in
                post.hasPlayableMedia
                    && !store.isBlockedByAlgorithm(post)
                    && settings.allows(post, store: store)
            }
        }

        let cleanV2 = filterAllowed(v2Posts)
        let cleanReddit = filterAllowed(rTasteRes.posts + (rResp?.posts ?? []))
        let cleanOF = filterAllowed(ofResp?.posts)
        let cleanX = filterAllowed(xResp?.posts)
        let cleanR34 = filterAllowed(r34Resp?.posts)
        let cleanPixiv = filterAllowed(pixivResp?.posts)
        let cleanFanbox = filterAllowed(fanboxResp?.posts)
        let cleanLong = filterAllowed(longResp?.posts)
        let cleanPersonal = filterAllowed(prResp?.posts)

        // When Algo v3 is enabled, merge every enabled source into one deduplicated pool and compose via AlgoV3Engine
        if algoV3Enabled {
            var mergedPool: [Gif] = []
            var seenBatchIDs = Set<String>()
            var seenBatchMedia = Set<String>()
            let allBatches = [cleanV2, cleanOF, cleanX, cleanPixiv, cleanFanbox, cleanLong, cleanPersonal, cleanReddit, cleanR34]
            for batch in allBatches {
                for post in batch {
                    if seenBatchIDs.insert(post.id).inserted && seenBatchMedia.insert(post.canonicalDedupeKey).inserted {
                        mergedPool.append(post)
                    }
                }
            }
            guard !mergedPool.isEmpty else {
                let nextCursor = rResp?.after ?? GoonedAPI.randomForYouCursor(offset: Int.random(in: 1...8) * 25)
                return GoonedFeedResponse(posts: [], after: nextCursor)
            }
            let built = store.buildAlgoV3Context(
                for: mergedPool,
                isSessionStart: items.isEmpty,
                sessionPositionOffset: items.count,
                enforceForYouSources: true
            )
            let composed = await AlgoV3Engine.shared.rankAndCompose(
                candidates: built.candidates,
                context: built.context
            )
            guard generation == loadGeneration else { return GoonedFeedResponse(posts: [], after: nil) }
            let nextCursor = rResp?.after ?? GoonedAPI.randomForYouCursor(offset: Int.random(in: 1...8) * 25)
            return GoonedFeedResponse(posts: composed, after: nextCursor)
        }

        func prep(_ posts: [Gif]) async -> [Gif] {
            guard !posts.isEmpty else { return [] }
            return await store.rankForFeed(posts, triggerVisualPrecompute: false)
        }

        async let rankedReddit = prep(cleanReddit + cleanV2)
        async let rankedOF = prep(cleanOF)
        async let rankedX = prep(cleanX)
        async let rankedR34 = prep(cleanR34)
        async let rankedPixiv = prep(cleanPixiv + cleanFanbox)
        async let rankedLong = prep(cleanLong)
        async let rankedPersonal = prep(cleanPersonal)

        guard generation == loadGeneration else { return GoonedFeedResponse(posts: [], after: nil) }
        let (rPosts, ofPosts, xPosts, r34Posts, pixivPosts, longPosts, prPosts) = await (rankedReddit, rankedOF, rankedX, rankedR34, rankedPixiv, rankedLong, rankedPersonal)
        guard generation == loadGeneration else { return GoonedFeedResponse(posts: [], after: nil) }
        var rawActive: [(key: String, weight: Double, posts: [Gif])] = []
        if !rPosts.isEmpty { rawActive.append(("reddit", max(0.20, rawWeights["reddit"] ?? 1.0), rPosts)) }
        if !ofPosts.isEmpty { rawActive.append(("onlyfans", max(0.20, rawWeights["onlyfans"] ?? 1.0), ofPosts)) }
        if !xPosts.isEmpty { rawActive.append(("x", max(0.20, rawWeights["x"] ?? 1.0), xPosts)) }
        if !r34Posts.isEmpty { rawActive.append(("rule34", max(0.20, rawWeights["rule34"] ?? 0.9), r34Posts)) }
        if !pixivPosts.isEmpty { rawActive.append(("pixiv", max(0.20, rawWeights["pixiv"] ?? 0.75), pixivPosts)) }
        if !longPosts.isEmpty { rawActive.append(("long", max(0.20, rawWeights["long"] ?? 0.9), longPosts)) }
        if !prPosts.isEmpty { rawActive.append(("reddit_personal", 0.55, prPosts)) }

        let totalW = max(0.1, rawActive.reduce(0.0) { $0 + $1.weight })
        var buckets = rawActive.map { (key: $0.key, weight: $0.weight / totalW, posts: $0.posts, index: 0) }

        // Deficit round-robin interleaving so every enabled source gets fair proportional visibility
        var mixed: [Gif] = []
        var credits = Array(repeating: 0.0, count: buckets.count)
        var remaining = buckets.reduce(0) { $0 + $1.posts.count }
        let targetCount = min(remaining, 36)

        while mixed.count < targetCount && remaining > 0 {
            var pickedAny = false
            for i in buckets.indices {
                guard buckets[i].index < buckets[i].posts.count else { continue }
                credits[i] += buckets[i].weight
                if credits[i] >= 0.24 {
                    credits[i] -= 0.24
                    mixed.append(buckets[i].posts[buckets[i].index])
                    buckets[i].index += 1
                    remaining -= 1
                    pickedAny = true
                    if mixed.count >= targetCount { break }
                }
            }
            if !pickedAny {
                for i in buckets.indices where buckets[i].index < buckets[i].posts.count {
                    credits[i] += buckets[i].weight
                }
            }
        }

        let diversified = store.applyDiversityReranker(mixed)
        let nextCursor = rResp?.after ?? GoonedAPI.randomForYouCursor(offset: Int.random(in: 1...8) * 25)
        return GoonedFeedResponse(posts: diversified, after: nextCursor)
    }

    // MARK: - Unified Multi-Platform Search

    private func withSearchTimeout<T: Sendable>(
        seconds: Double = 3.5,
        fallback: T,
        operation: @escaping @Sendable () async -> T
    ) async -> T {
        await withTaskGroup(of: T.self) { group in
            group.addTask { await operation() }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                return fallback
            }
            let first = await group.next() ?? fallback
            group.cancelAll()
            return first
        }
    }

    private func fetchMultiSearch(
        query: String,
        after cursor: String?,
        api: GoonedAPI,
        store: UserStore
    ) async -> GoonedFeedResponse {
        let clean = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else {
            return GoonedFeedResponse(posts: [], after: nil)
        }
        let tokens = clean.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 2 }
        // R6: Keep space-separated multi-tags intact for Rule34 ("overwatch mercy" -> "overwatch mercy", not "overwatch_mercy")
        let r34Tag = Rule34API.parseTags(clean).joined(separator: " ")
        let pageNum = max(1, Int(cursor ?? "1") ?? 1)
        let xConnected = store.data.xSession.isConnected
        let pixivConnected = store.data.pixivSession.isConnected
        let r34Creds = store.data.r34Credentials
        let categories = store.categories
        let sortVal = sort.rawValue

        // Fire all platform searches in parallel with a strict 3.5s per-source timeout so slow scrapers never stall All-search
        async let ofPostsTask = withSearchTimeout(seconds: 3.5, fallback: GoonedFeedResponse(posts: [], after: nil)) {
            await OnlyFansAPI.shared.searchPosts(clean, after: pageNum > 1 ? "\((pageNum - 1) * 20)" : nil)
        }
        async let r34PostsTask = withSearchTimeout(seconds: 3.5, fallback: GoonedFeedResponse(posts: [], after: nil)) {
            await Rule34API.shared.fetchFeed(tag: r34Tag, sort: sortVal, after: pageNum > 1 ? "\(pageNum - 1)" : nil, credentials: r34Creds)
        }
        async let longPostsTask = withSearchTimeout(seconds: 3.5, fallback: GoonedFeedResponse(posts: [], after: nil)) {
            await LongVideoAPI.shared.fetchFeed(site: .all, sort: sortVal, query: clean, after: "\(pageNum)")
        }
        async let xPostsTask: GoonedFeedResponse = xConnected
            ? await withSearchTimeout(seconds: 3.5, fallback: GoonedFeedResponse(posts: [], after: nil)) {
                await XAPI.search(clean, sort: sortVal, after: pageNum > 1 ? "\(pageNum)" : nil)
            }
            : GoonedFeedResponse(posts: [], after: nil)
        async let pixivPostsTask: GoonedFeedResponse = pixivConnected
            ? await withSearchTimeout(seconds: 3.5, fallback: GoonedFeedResponse(posts: [], after: nil)) {
                await PixivAPI.search(clean, after: "\(pageNum)")
            }
            : GoonedFeedResponse(posts: [], after: nil)
        async let redditSearchTask: [Gif] = withSearchTimeout(seconds: 3.5, fallback: [Gif]()) {
            var collected: [Gif] = []
            if let sr = try? await api.search(clean) {
                let topSubs = sr.subreddits.prefix(3).map(\.name)
                await withTaskGroup(of: [Gif].self) { group in
                    for sub in topSubs {
                        group.addTask {
                            let subCursor = pageNum > 1 ? "\((pageNum - 1) * 10)" : nil
                            return (try? await api.subreddit(sub, sort: sortVal, after: subCursor, limit: 10))?.posts ?? []
                        }
                    }
                    for await batch in group { collected.append(contentsOf: batch) }
                }
            }
            if collected.isEmpty {
                let catMatch = categories.first {
                    $0.name.localizedCaseInsensitiveContains(clean) || clean.localizedCaseInsensitiveContains($0.name)
                }
                if let cat = catMatch, let resp = try? await api.category(cat.name, sort: sortVal, after: cursor, limit: 15) {
                    collected = resp.posts
                }
            }
            return collected
        }

        let (ofResp, r34Resp, longResp, xResp, pixivResp, redditPosts) = await (
            ofPostsTask, r34PostsTask, longPostsTask, xPostsTask, pixivPostsTask, redditSearchTask
        )

        let inputs = [xResp.posts, ofResp.posts, r34Resp.posts, pixivResp.posts, redditPosts, longResp.posts]
        await Task.detached(priority: .userInitiated) {
            for post in inputs.joined() { _ = SmartTasteEngine.extractExtendedTags(from: post, categories: categories) }
        }.value
        var scoreCache: [String: Double] = [:]
        let cleanLower = clean.lowercased()
        func relevanceScore(_ g: Gif) -> Double {
            if let cached = scoreCache[g.id] { return cached }
            let val: Double
            if store.isBlockedByAlgorithm(g) {
                val = -9999
            } else {
                let hay = [
                    g.title ?? "",
                    g.subreddit ?? "",
                    g.author ?? "",
                    g.permalink ?? ""
                ].joined(separator: " ").lowercased()

                var score = 0.0
                if hay.contains(cleanLower) { score += 12.0 }
                for tok in tokens where hay.contains(tok) {
                    score += 4.5
                }
                score += store.scorePost(g) * 0.25
                val = score
            }
            scoreCache[g.id] = val
            return val
        }

        for post in inputs.joined() { _ = relevanceScore(post) }
        let scores = scoreCache
        let buckets = await Task.detached(priority: .userInitiated) {
            inputs.map { $0.sorted { (scores[$0.id] ?? 0) > (scores[$1.id] ?? 0) } }
        }.value
        var combined: [Gif] = []
        let maxLen = buckets.map(\.count).max() ?? 0
        for i in 0..<maxLen {
            for b in buckets where i < b.count {
                let item = b[i]
                if (scoreCache[item.id] ?? relevanceScore(item)) > -500 {
                    combined.append(item)
                }
            }
        }
        return GoonedFeedResponse(posts: combined, after: combined.isEmpty ? nil : "\(pageNum + 1)")
    }
}
