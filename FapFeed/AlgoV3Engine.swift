import Foundation

// MARK: - Algorithm v3 Signals & Dwell Tracking (Sendable)

enum AlgoV3Signal: Sendable {
    case download
    case follow
    case swipeBack
    case loop3Plus
    case loop2
    case scrubRewind
    case profileTap
    case like
    case longPressDescription
    case fullWatch(normalized: Double)
    case unmute
    case carouselCompleted
    case pinchZoom
    case searchTerm(String)
    case moreLikeThis
    case notInterested
    case instantSkip
    case fastSkip
    case mildSkip
    case leftAppEarly
    case dwellNeutral

    var rawWeight: Double {
        switch self {
        case .download: return 10.0
        case .follow: return 8.0
        case .swipeBack: return 7.0
        case .loop3Plus: return 7.0
        case .loop2: return 5.0
        case .scrubRewind: return 5.0
        case .profileTap: return 4.0
        case .like: return 4.0
        case .longPressDescription: return 3.0
        case .fullWatch(let norm): return 3.0 * min(max(norm, 0.0), 1.5)
        case .unmute: return 2.0
        case .carouselCompleted: return 2.0
        case .pinchZoom: return 2.0
        case .searchTerm: return 2.0
        case .moreLikeThis: return 10.0
        case .notInterested: return -12.0
        case .instantSkip: return -4.0
        case .fastSkip: return -2.0
        case .mildSkip: return -0.5
        case .leftAppEarly: return -1.0
        case .dwellNeutral: return 0.0
        }
    }

    var isHardSkip: Bool {
        switch self {
        case .instantSkip, .fastSkip: return true
        default: return false
        }
    }

    var isCompletionPositive: Bool {
        switch self {
        case .download, .follow, .swipeBack, .loop3Plus, .loop2, .scrubRewind, .like, .fullWatch, .moreLikeThis:
            return true
        default:
            return false
        }
    }
}

/// Stall-corrected dwell session tracked on MainActor per visible reel.
struct AlgoV3DwellSession: Sendable {
    var postId: String
    var firstFrameAt: Date? = nil
    var bufferingStartedAt: Date? = nil
    var bufferingSec: TimeInterval = 0
    var backgroundedStartedAt: Date? = nil
    var backgroundedSec: TimeInterval = 0
    var pausedStartedAt: Date? = nil
    var pausedSec: TimeInterval = 0
    var failedLoad: Bool = false
    var isImage: Bool = false
    var duration: Double? = nil
    var loopCount: Int = 0
    var didRecordScrub: Bool = false
    var didRecordLongPress: Bool = false
    var didRecordCarouselComplete: Bool = false
    var didRecordPinchZoom: Bool = false

    mutating func markFirstFrame(now: Date = Date()) {
        if firstFrameAt == nil {
            firstFrameAt = now
        }
    }

    mutating func setBuffering(_ buffering: Bool, now: Date = Date()) {
        if buffering {
            if bufferingStartedAt == nil { bufferingStartedAt = now }
        } else if let start = bufferingStartedAt {
            bufferingSec += max(0, now.timeIntervalSince(start))
            bufferingStartedAt = nil
        }
    }

    mutating func setBackgrounded(_ bg: Bool, now: Date = Date()) {
        if bg {
            if backgroundedStartedAt == nil { backgroundedStartedAt = now }
        } else if let start = backgroundedStartedAt {
            backgroundedSec += max(0, now.timeIntervalSince(start))
            backgroundedStartedAt = nil
        }
    }

    mutating func setPaused(_ paused: Bool, now: Date = Date()) {
        if paused {
            if pausedStartedAt == nil { pausedStartedAt = now }
        } else if let start = pausedStartedAt {
            pausedSec += max(0, now.timeIntervalSince(start))
            pausedStartedAt = nil
        }
    }

    mutating func markFailedLoad() {
        failedLoad = true
    }

    mutating func finalizeEffectiveWatch(now: Date = Date()) -> TimeInterval {
        setBuffering(false, now: now)
        setBackgrounded(false, now: now)
        setPaused(false, now: now)
        guard let start = firstFrameAt else { return 0 }
        let wall = max(0, now.timeIntervalSince(start))
        return max(0, wall - bufferingSec - backgroundedSec - pausedSec)
    }

    static func normalizedWatchScore(effectiveWatch: TimeInterval, duration: Double?) -> Double {
        let capDur = min(max(duration ?? 12.0, 2.0), 30.0)
        return min(1.5, max(0.0, effectiveWatch / capDur))
    }
}

// MARK: - Bloom Filter (4096 bytes / 32768 bits, 3 hashes: FNV-1a, DJB2, combined)

struct AlgoV3BloomFilter: Sendable {
    static let byteCount = 4096
    static let bitMask: UInt32 = 32767

    private var bytes: [UInt8]

    init(keys: [String]) {
        var buf = [UInt8](repeating: 0, count: Self.byteCount)
        for rawKey in keys {
            let clean = rawKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !clean.isEmpty else { continue }
            let h1 = Self.fnv1a32(clean)
            let h2 = Self.djb2(clean)
            let b0 = h1 & Self.bitMask
            let b1 = (h1 &+ h2) & Self.bitMask
            let b2 = (h1 &+ (2 &* h2)) & Self.bitMask
            Self.setBit(Int(b0), in: &buf)
            Self.setBit(Int(b1), in: &buf)
            Self.setBit(Int(b2), in: &buf)
        }
        self.bytes = buf
    }

    var base64String: String {
        Data(bytes).base64EncodedString()
    }

    private static func setBit(_ bit: Int, in buf: inout [UInt8]) {
        let idx = bit >> 3
        if idx >= 0 && idx < buf.count {
            buf[idx] |= UInt8(1 << (bit & 7))
        }
    }

    private static func fnv1a32(_ s: String) -> UInt32 {
        var hash: UInt32 = 2166136261
        for b in s.utf8 {
            hash ^= UInt32(b)
            hash = hash &* 16777619
        }
        return hash
    }

    private static func djb2(_ s: String) -> UInt32 {
        var hash: UInt32 = 5381
        for b in s.utf8 {
            hash = ((hash << 5) &+ hash) &+ UInt32(b)
        }
        return hash
    }
}

// MARK: - Persistent State Models (All Codable + Sendable)

struct AlgoV3RateStat: Codable, Sendable {
    var hits: Double = 0
    var total: Double = 0
    var rate: Double { total > 0.5 ? (hits / total) : 0.5 }
}

struct AlgoV3SessionEvent: Codable, Sendable {
    var tags: [String]
    var creator: String?
    var formatKey: String
    var weight: Double
    var timestamp: TimeInterval
}

struct AlgoV3Centroid: Codable, Sendable {
    var vec: [Float]
    var count: Int
    var updatedAt: TimeInterval
}

struct AlgoV3SeenVisual: Codable, Sendable {
    var id: String
    var clipB64: String?
    var dhash: String?
    var seenAt: TimeInterval
}

struct AlgoV3BetaArm: Codable, Sendable {
    var alpha: Double = 1.5
    var beta: Double = 1.5
}

struct AlgoV3State: Codable, Sendable {
    // Layer 1: Long-Term Profile
    var tagWeights: [String: Double] = [:]
    var creatorWeights: [String: Double] = [:]
    var creatorCompletions: [String: AlgoV3RateStat] = [:]
    var sourceWeights: [String: Double] = [
        "x": 1.0, "reddit": 1.0, "r34": 0.9, "r34video": 0.9, "erome": 0.9, "onlyfans": 1.0, "long": 0.9
    ]
    var formatPrefs: [String: Double] = [
        "video": 0.75, "gif": 0.5, "image": 0.35, "carousel": 0.5,
        "len_lt10": 0.55, "len_10_30": 0.65, "len_30_90": 0.45, "len_long": 0.35,
        "style_2d": 0.5, "style_3d": 0.5, "style_irl": 0.5, "style_cosplay": 0.5,
        "orient_vert": 0.6, "orient_horiz": 0.4
    ]
    var dayTagWeights: [String: Double] = [:]
    var nightTagWeights: [String: Double] = [:]
    var lastDecayAt: TimeInterval = 0

    // Layer 2: Session Mood Vector
    var sessionEvents: [AlgoV3SessionEvent] = []
    var sessionLastActiveAt: TimeInterval = 0
    var sessionSwipeCount: Int = 0
    var lastTopUpSessionVec: [String: Double] = [:]

    // Layer 3: Separate Negative Model
    var skipCreatorPenalties: [String: Double] = [:]
    var skipTagPenalties: [String: Double] = [:]
    var skipTagCreators: [String: [String]] = [:]
    var notInterestedCreators: [String: TimeInterval] = [:]
    var notInterestedTags: [String: Double] = [:]
    var sessionCooldownUntil: [String: TimeInterval] = [:]
    var consecutiveFastSkipTag: String? = nil
    var consecutiveFastSkipTagCount: Int = 0
    var consecutiveFastSkipCreator: String? = nil
    var consecutiveFastSkipCreatorCount: Int = 0
    var consecutiveFastSkipsTotal: Int = 0
    var recentPositiveVibeTag: String? = nil
    var recentPositiveVibeCount: Int = 0
    var recentCompletionsWindow: [Bool] = []

    // Layer 4: Personal Tag Co-Occurrence Graph
    var tagCoOccurrence: [String: [String: Double]] = [:]

    // Phase 3: Multi-Centroid CLIP & Cross-Source Dedupe
    var clipCentroids: [AlgoV3Centroid] = []
    var negClipPrototypes: [[Float]] = []
    var seenVisualHistory: [AlgoV3SeenVisual] = []
    var resurfaceEligible: [String: TimeInterval] = [:]

    // Phase 3: On-Device Tiny SGD Logistic Ranker (28 features)
    var rankerWeights: [Double] = Array(repeating: 0.0, count: 28)
    var rankerBias: Double = 0.0
    var rankerImpressions: Int = 0

    // Exploration: Thompson Sampling Beta arms
    var exploreArms: [String: AlgoV3BetaArm] = [:]

    // Cold-start counter
    var totalInteractions: Int = 0

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tagWeights = (try? c.decodeIfPresent([String: Double].self, forKey: .tagWeights)) ?? [:]
        creatorWeights = (try? c.decodeIfPresent([String: Double].self, forKey: .creatorWeights)) ?? [:]
        creatorCompletions = (try? c.decodeIfPresent([String: AlgoV3RateStat].self, forKey: .creatorCompletions)) ?? [:]
        sourceWeights = (try? c.decodeIfPresent([String: Double].self, forKey: .sourceWeights)) ?? [
            "x": 1.0, "reddit": 1.0, "r34": 0.9, "r34video": 0.9, "erome": 0.9, "onlyfans": 1.0, "long": 0.9
        ]
        formatPrefs = (try? c.decodeIfPresent([String: Double].self, forKey: .formatPrefs)) ?? [:]
        dayTagWeights = (try? c.decodeIfPresent([String: Double].self, forKey: .dayTagWeights)) ?? [:]
        nightTagWeights = (try? c.decodeIfPresent([String: Double].self, forKey: .nightTagWeights)) ?? [:]
        lastDecayAt = (try? c.decodeIfPresent(TimeInterval.self, forKey: .lastDecayAt)) ?? 0
        sessionEvents = (try? c.decodeIfPresent([AlgoV3SessionEvent].self, forKey: .sessionEvents)) ?? []
        sessionLastActiveAt = (try? c.decodeIfPresent(TimeInterval.self, forKey: .sessionLastActiveAt)) ?? 0
        sessionSwipeCount = (try? c.decodeIfPresent(Int.self, forKey: .sessionSwipeCount)) ?? 0
        lastTopUpSessionVec = (try? c.decodeIfPresent([String: Double].self, forKey: .lastTopUpSessionVec)) ?? [:]
        skipCreatorPenalties = (try? c.decodeIfPresent([String: Double].self, forKey: .skipCreatorPenalties)) ?? [:]
        skipTagPenalties = (try? c.decodeIfPresent([String: Double].self, forKey: .skipTagPenalties)) ?? [:]
        skipTagCreators = (try? c.decodeIfPresent([String: [String]].self, forKey: .skipTagCreators)) ?? [:]
        notInterestedCreators = (try? c.decodeIfPresent([String: TimeInterval].self, forKey: .notInterestedCreators)) ?? [:]
        notInterestedTags = (try? c.decodeIfPresent([String: Double].self, forKey: .notInterestedTags)) ?? [:]
        sessionCooldownUntil = (try? c.decodeIfPresent([String: TimeInterval].self, forKey: .sessionCooldownUntil)) ?? [:]
        consecutiveFastSkipTag = try? c.decodeIfPresent(String.self, forKey: .consecutiveFastSkipTag)
        consecutiveFastSkipTagCount = (try? c.decodeIfPresent(Int.self, forKey: .consecutiveFastSkipTagCount)) ?? 0
        consecutiveFastSkipCreator = try? c.decodeIfPresent(String.self, forKey: .consecutiveFastSkipCreator)
        consecutiveFastSkipCreatorCount = (try? c.decodeIfPresent(Int.self, forKey: .consecutiveFastSkipCreatorCount)) ?? 0
        consecutiveFastSkipsTotal = (try? c.decodeIfPresent(Int.self, forKey: .consecutiveFastSkipsTotal)) ?? 0
        recentPositiveVibeTag = try? c.decodeIfPresent(String.self, forKey: .recentPositiveVibeTag)
        recentPositiveVibeCount = (try? c.decodeIfPresent(Int.self, forKey: .recentPositiveVibeCount)) ?? 0
        recentCompletionsWindow = (try? c.decodeIfPresent([Bool].self, forKey: .recentCompletionsWindow)) ?? []
        tagCoOccurrence = (try? c.decodeIfPresent([String: [String: Double]].self, forKey: .tagCoOccurrence)) ?? [:]
        clipCentroids = (try? c.decodeIfPresent([AlgoV3Centroid].self, forKey: .clipCentroids)) ?? []
        negClipPrototypes = (try? c.decodeIfPresent([[Float]].self, forKey: .negClipPrototypes)) ?? []
        seenVisualHistory = (try? c.decodeIfPresent([AlgoV3SeenVisual].self, forKey: .seenVisualHistory)) ?? []
        resurfaceEligible = (try? c.decodeIfPresent([String: TimeInterval].self, forKey: .resurfaceEligible)) ?? [:]
        let w = (try? c.decodeIfPresent([Double].self, forKey: .rankerWeights)) ?? Array(repeating: 0.0, count: 28)
        rankerWeights = w.count == 28 ? w : Array(repeating: 0.0, count: 28)
        rankerBias = (try? c.decodeIfPresent(Double.self, forKey: .rankerBias)) ?? 0.0
        rankerImpressions = (try? c.decodeIfPresent(Int.self, forKey: .rankerImpressions)) ?? 0
        exploreArms = (try? c.decodeIfPresent([String: AlgoV3BetaArm].self, forKey: .exploreArms)) ?? [:]
        totalInteractions = (try? c.decodeIfPresent(Int.self, forKey: .totalInteractions)) ?? 0
    }
}

/// Snapshot of user/store preferences passed into the actor for pure off-main-thread scoring.
struct AlgoV3RankingContext: Sendable {
    var pinnedTags: [String]
    var blockedTags: [String]
    var followedCreators: Set<String>
    var followedSubreddits: Set<String>
    var enabledSources: Set<String>
    var visualFallbackScores: [String: Double]
    var isSessionStart: Bool
    var sessionPositionOffset: Int
}

struct AlgoV3CandidateInput: Sendable {
    var post: Gif
    var tags: [String]
    var isCarousel: Bool
}

// MARK: - Algorithm v3 Background Actor

actor AlgoV3Engine {
    static let shared = AlgoV3Engine()

    static let strongSignalNotification = Notification.Name("FapFeed.AlgoV3StrongSignal")
    static let moodDriftNotification = Notification.Name("FapFeed.AlgoV3MoodDrift")

    private var state: AlgoV3State
    private var remoteConfig: AlgoV3RemoteConfig
    private var postCumulativeWeight: [String: Double] = [:]
    private var lastPostFeatures: [String: [Double]] = [:]
    private var saveTask: Task<Void, Never>?
    private var lastResurfaceCounter: Int = 0
    private var isIncognito: Bool = false
    private let isoFormatter = ISO8601DateFormatter()

    private let urlSession: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 2.2
        cfg.timeoutIntervalForResource = 2.2
        return URLSession(configuration: cfg)
    }()

    private static var stateFileURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("gooned_algo_v3.json")
    }

    private static var snapshotFileURL: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("gooned_algo_v3_snapshot_v2.json")
    }

    private init() {
        if let raw = try? Data(contentsOf: Self.stateFileURL),
           let decoded = CryptoBox.openCodable(AlgoV3State.self, from: raw) {
            self.state = decoded
        } else {
            self.state = AlgoV3State()
        }
        if let rawCfg = UserDefaults.standard.data(forKey: "tinytiny.algo_v3.remote_config.v1"),
           let decodedCfg = try? JSONDecoder().decode(AlgoV3RemoteConfig.self, from: rawCfg) {
            self.remoteConfig = decodedCfg
        } else {
            self.remoteConfig = AlgoV3RemoteConfig()
        }
    }

    // MARK: - Config & Lifecycle

    func updateRemoteConfig(_ cfg: AlgoV3RemoteConfig) {
        remoteConfig = cfg
    }

    func currentConfig() -> AlgoV3RemoteConfig {
        remoteConfig
    }

    func setIncognito(_ incognito: Bool) {
        isIncognito = incognito
    }

    func reset() {
        state = AlgoV3State()
        postCumulativeWeight.removeAll()
        lastPostFeatures.removeAll()
        saveTask?.cancel()
        try? FileManager.default.removeItem(at: Self.stateFileURL)
        try? FileManager.default.removeItem(at: Self.snapshotFileURL)
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled, let self else { return }
            await self.saveNow()
        }
    }

    func saveNow() {
        let snap = state
        let url = Self.stateFileURL
        if let sealed = CryptoBox.sealCodable(snap) {
            try? sealed.write(to: url, options: [.atomic, .completeFileProtection])
        }
    }

    // MARK: - Instant-Start Snapshot (Phase 2: Next 8 Ranked ForYou Posts)

    func saveInstantSnapshot(_ posts: [Gif]) {
        let slice = Array(posts.prefix(8))
        guard !slice.isEmpty else { return }
        if let sealed = CryptoBox.sealCodable(slice) {
            try? sealed.write(to: Self.snapshotFileURL, options: [.atomic])
        }
    }

    func loadInstantSnapshot() -> [Gif] {
        guard let raw = try? Data(contentsOf: Self.snapshotFileURL),
              let decoded = CryptoBox.openCodable([Gif].self, from: raw) else {
            return []
        }
        return decoded
    }

    func clearInstantSnapshot() {
        try? FileManager.default.removeItem(at: Self.snapshotFileURL)
    }

    // MARK: - Wall-Clock Multi-Half-Life Decay

    private func applyDecayIfNeeded(now: TimeInterval = Date().timeIntervalSince1970) {
        if state.lastDecayAt <= 0 {
            state.lastDecayAt = now
            return
        }
        let elapsed = now - state.lastDecayAt
        guard elapsed >= 3600 else { return }
        let days = elapsed / 86_400.0

        let tagFactor = pow(0.5, days / 21.0)
        let creatorFactor = pow(0.5, days / 30.0)
        let sourceFactor = pow(0.5, days / 14.0)
        let skipNegFactor = pow(0.5, days / 3.0)
        let hardNegFactor = pow(0.5, days / 60.0)

        state.tagWeights = state.tagWeights.mapValues { $0 * tagFactor }.filter { abs($0.value) >= 0.1 }
        state.dayTagWeights = state.dayTagWeights.mapValues { $0 * tagFactor }.filter { abs($0.value) >= 0.1 }
        state.nightTagWeights = state.nightTagWeights.mapValues { $0 * tagFactor }.filter { abs($0.value) >= 0.1 }
        state.creatorWeights = state.creatorWeights.mapValues { $0 * creatorFactor }.filter { abs($0.value) >= 0.1 }
        state.sourceWeights = state.sourceWeights.mapValues { 1.0 + ($0 - 1.0) * sourceFactor }
        state.formatPrefs = state.formatPrefs.mapValues { 0.5 + ($0 - 0.5) * sourceFactor }
        state.skipCreatorPenalties = state.skipCreatorPenalties.mapValues { $0 * skipNegFactor }.filter { $0.value <= -0.1 }
        state.skipTagPenalties = state.skipTagPenalties.mapValues { $0 * skipNegFactor }.filter { $0.value <= -0.1 }
        state.notInterestedTags = state.notInterestedTags.mapValues { $0 * hardNegFactor }.filter { $0.value <= -0.2 }

        // Expire 60d creator not-interested & 14d visual history & 45m session cooldowns
        let sixtyDaysAgo = now - 60.0 * 86_400.0
        state.notInterestedCreators = state.notInterestedCreators.filter { $0.value > sixtyDaysAgo }
        let fourteenDaysAgo = now - 14.0 * 86_400.0
        state.seenVisualHistory = state.seenVisualHistory.filter { $0.seenAt > fourteenDaysAgo }
        state.sessionCooldownUntil = state.sessionCooldownUntil.filter { $0.value > now }

        // Centroid 30d half-life staleness pruning
        state.clipCentroids = state.clipCentroids.filter { (now - $0.updatedAt) < 120.0 * 86_400.0 }

        // Session resume check: after 30 min idle, fade session events toward long-term
        if state.sessionLastActiveAt > 0 && (now - state.sessionLastActiveAt) > 1800.0 {
            state.sessionEvents = state.sessionEvents.compactMap { ev in
                var copy = ev
                copy.weight *= 0.25
                return abs(copy.weight) >= 0.5 ? copy : nil
            }
            state.consecutiveFastSkipsTotal = 0
            state.recentPositiveVibeCount = 0
        }

        state.lastDecayAt = now
    }

    // MARK: - Helpers (Source, Creator, Format, Style, Time of Day)

    nonisolated static func sourceKey(for post: Gif) -> String {
        if post.isFanboxPost { return "fanbox" }
        if post.isPixivPost { return "pixiv" }
        if post.isEromePost { return "erome" }
        if post.isRule34VideoPost { return "r34video" }
        if post.isRule34Post { return "r34" }
        if post.isLongVideoPost { return "long" }
        if post.isOnlyFansPost { return "onlyfans" }
        if post.isXPost { return "x" }
        return "reddit"
    }

    nonisolated static func creatorKey(for post: Gif) -> String? {
        let generic: Set<String> = ["x_user", "rule34", "rule34video", "eporner", "pornhub", "xhamster", "spankbang", "xvideos", "erome", ""]
        if post.isOnlyFansPost, let cid = post.onlyFansCreatorId, !cid.isEmpty {
            return "of:\(cid.lowercased())"
        }
        if let author = post.author?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !generic.contains(author) {
            if post.isXPost { return "x:@\(author)" }
            if post.isRule34Post { return "r34:\(author)" }
            return "\(sourceKey(for: post)):\(author)"
        }
        return nil
    }

    nonisolated static func mediaFormatKey(for post: Gif, isCarousel: Bool) -> String {
        if isCarousel { return "carousel" }
        if post.isAnimatedGif { return "gif" }
        if post.isImage { return "image" }
        return "video"
    }

    nonisolated static func lengthBucketKey(for post: Gif) -> String? {
        guard !post.isImage, let d = post.duration, d > 0 else { return nil }
        if d < 10 { return "len_lt10" }
        if d < 30 { return "len_10_30" }
        if d < 90 { return "len_30_90" }
        return "len_long"
    }

    nonisolated static func styleKey(for post: Gif, tags: [String]) -> String {
        let combined = Set(tags.map { $0.lowercased() } + (post.styleTags ?? []).map { $0.lowercased() })
        if combined.contains("cosplay") { return "style_cosplay" }
        if combined.contains("3d") || combined.contains("sfm") || combined.contains("blender") || combined.contains("cgi") || post.isRule34VideoPost {
            return "style_3d"
        }
        if combined.contains("2d") || combined.contains("hentai") || combined.contains("anime") || combined.contains("rule34") || post.isRule34Post || post.isPixivPost {
            return "style_2d"
        }
        return "style_irl"
    }

    nonisolated static func isLateNight(date: Date = Date()) -> Bool {
        let hour = Calendar.current.component(.hour, from: date)
        return hour >= 22 || hour < 5
    }

    // MARK: - Signal Ingestion (Phase 1 + Phase 3 SGD & CLIP Centroids)

    func recordSignal(
        _ signal: AlgoV3Signal,
        post: Gif,
        tags: [String],
        isCarousel: Bool = false,
        isAutoScroll: Bool = false
    ) {
        guard !isIncognito else { return }
        let now = Date().timeIntervalSince1970
        applyDecayIfNeeded(now: now)

        // Check session resume (>30 min idle fades session vector)
        if state.sessionLastActiveAt > 0 && (now - state.sessionLastActiveAt) > 1800.0 {
            state.sessionEvents = state.sessionEvents.compactMap { ev in
                var copy = ev
                copy.weight *= 0.25
                return abs(copy.weight) >= 0.5 ? copy : nil
            }
            state.consecutiveFastSkipsTotal = 0
        }
        state.sessionLastActiveAt = now

        if case .searchTerm(let raw) = signal {
            let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !clean.isEmpty {
                state.tagWeights[clean] = min(45.0, (state.tagWeights[clean] ?? 0) + 2.0)
                state.sessionEvents.append(AlgoV3SessionEvent(tags: [clean], creator: nil, formatKey: "video", weight: 2.0, timestamp: now))
                trimSessionEvents()
                scheduleSave()
            }
            return
        }

        if case .dwellNeutral = signal { return }

        var rawW = signal.rawWeight
        if isAutoScroll { rawW *= 0.3 }
        // Cold-start 3× learning rate for first 50 interactions
        let coldMult = state.totalInteractions < 50 ? 3.0 : 1.0

        // Per-post cumulative cap [-12, +15]
        let prevCum = postCumulativeWeight[post.id] ?? 0.0
        let nextCum = min(15.0, max(-12.0, prevCum + rawW))
        let effectiveDelta = nextCum - prevCum
        guard abs(effectiveDelta) >= 0.05 else { return }
        postCumulativeWeight[post.id] = nextCum
        if postCumulativeWeight.count > 1200 {
            for k in Array(postCumulativeWeight.keys.prefix(300)) {
                postCumulativeWeight.removeValue(forKey: k)
            }
        }

        state.totalInteractions += 1
        state.sessionSwipeCount += 1

        let allTags = Array(Set(tags.map { $0.lowercased() } + (post.styleTags ?? []).map { $0.lowercased() }))
        let creator = Self.creatorKey(for: post)
        let src = Self.sourceKey(for: post)
        let fmt = Self.mediaFormatKey(for: post, isCarousel: isCarousel)
        let lenKey = Self.lengthBucketKey(for: post)
        let style = Self.styleKey(for: post, tags: allTags)
        let orient = (post.knownAspect ?? 1.0) < 1.0 ? "orient_vert" : "orient_horiz"
        let night = Self.isLateNight()

        let scaledDelta = effectiveDelta * coldMult

        // Update completion window (Boredom Guard)
        if signal.isCompletionPositive || signal.isHardSkip || effectiveDelta <= -0.5 {
            state.recentCompletionsWindow.append(signal.isCompletionPositive)
            if state.recentCompletionsWindow.count > 10 {
                state.recentCompletionsWindow.removeFirst(state.recentCompletionsWindow.count - 10)
            }
        }

        // Update Thompson Sampling exploration arm if post came from exploration
        if let ch = post.retrievalChannel, ch == "adjacent" || ch == "explore" || ch == "hot" {
            let armKey = "ch:\(ch)"
            var arm = state.exploreArms[armKey] ?? AlgoV3BetaArm()
            if effectiveDelta > 0 {
                arm.alpha = min(50.0, arm.alpha + min(2.0, effectiveDelta * 0.35))
            } else {
                arm.beta = min(50.0, arm.beta + min(2.0, abs(effectiveDelta) * 0.35))
            }
            state.exploreArms[armKey] = arm
        }
        if let primaryTag = allTags.first {
            let armKey = "tag:\(primaryTag)"
            if state.exploreArms[armKey] != nil {
                var arm = state.exploreArms[armKey]!
                if effectiveDelta > 0 { arm.alpha = min(50.0, arm.alpha + 0.8) }
                else { arm.beta = min(50.0, arm.beta + 0.8) }
                state.exploreArms[armKey] = arm
            }
        }

        if effectiveDelta > 0 {
            // Positive signal updates Layer 1 (Long-term), Layer 2 (Session), Layer 4 (Co-Occurrence), Phase 3 (CLIP Centroids)
            state.consecutiveFastSkipsTotal = 0
            state.consecutiveFastSkipTagCount = 0
            state.consecutiveFastSkipCreatorCount = 0

            // Track Ride-the-Wave streak
            if effectiveDelta >= 3.0, let pTag = allTags.first {
                if state.recentPositiveVibeTag == pTag {
                    state.recentPositiveVibeCount += 1
                } else {
                    state.recentPositiveVibeTag = pTag
                    state.recentPositiveVibeCount = 1
                }
            }

            let tagStep = scaledDelta * 0.35
            for t in allTags {
                state.tagWeights[t] = min(45.0, (state.tagWeights[t] ?? 0) + tagStep)
                if night {
                    state.nightTagWeights[t] = min(30.0, (state.nightTagWeights[t] ?? 0) + tagStep * 0.6)
                } else {
                    state.dayTagWeights[t] = min(30.0, (state.dayTagWeights[t] ?? 0) + tagStep * 0.6)
                }
            }
            if let creator {
                state.creatorWeights[creator] = min(50.0, (state.creatorWeights[creator] ?? 0) + scaledDelta * 0.55)
                var stat = state.creatorCompletions[creator] ?? AlgoV3RateStat()
                stat.hits += 1.0
                stat.total += 1.0
                state.creatorCompletions[creator] = stat
            }

            // Source & Format & Context prefs (EMA toward 1.0)
            let curSrc = state.sourceWeights[src] ?? 1.0
            state.sourceWeights[src] = min(2.2, curSrc + min(0.15, effectiveDelta * 0.018))
            updateFormatPref(fmt, positive: true, strength: min(0.12, effectiveDelta * 0.015))
            if let lenKey { updateFormatPref(lenKey, positive: true, strength: 0.08) }
            updateFormatPref(style, positive: true, strength: 0.08)
            updateFormatPref(orient, positive: true, strength: 0.06)

            // Personal tag co-occurrence graph
            if effectiveDelta >= 3.0 && allTags.count >= 2 {
                let limited = Array(allTags.prefix(6))
                for i in 0..<limited.count {
                    for j in (i + 1)..<limited.count {
                        let a = limited[i], b = limited[j]
                        var mapA = state.tagCoOccurrence[a] ?? [:]
                        mapA[b] = min(20.0, (mapA[b] ?? 0) + 1.0)
                        state.tagCoOccurrence[a] = pruneTopDict(mapA, maxCount: 10)
                        var mapB = state.tagCoOccurrence[b] ?? [:]
                        mapB[a] = min(20.0, (mapB[a] ?? 0) + 1.0)
                        state.tagCoOccurrence[b] = pruneTopDict(mapB, maxCount: 10)
                    }
                }
                if state.tagCoOccurrence.count > 90 {
                    let drop = state.tagCoOccurrence.count - 80
                    for k in Array(state.tagCoOccurrence.keys.prefix(drop)) {
                        state.tagCoOccurrence.removeValue(forKey: k)
                    }
                }
            }

            // Resurface eligibility for saved/looped posts (21d throwback)
            switch signal {
            case .download, .loop2, .loop3Plus:
                state.resurfaceEligible[post.id] = now
                if state.resurfaceEligible.count > 400 {
                    let oldest = state.resurfaceEligible.sorted { $0.value < $1.value }.prefix(100)
                    for (k, _) in oldest { state.resurfaceEligible.removeValue(forKey: k) }
                }
            default: break
            }

            // Phase 3: Multi-centroid CLIP incremental k-means (k = 3..6)
            if effectiveDelta >= 4.0, let vec = Self.decodeClipVec(post.clipVec) {
                ingestPositiveClipCentroid(vec, now: now)
            }
        } else {
            // Negative signal updates Layer 3 (Separate Negative Model — Narrow First!)
            state.recentPositiveVibeCount = 0

            if case .notInterested = signal {
                if let creator {
                    state.notInterestedCreators[creator] = now
                    state.sessionCooldownUntil["creator:\(creator)"] = now + 2700.0
                }
                for t in allTags.prefix(4) {
                    state.notInterestedTags[t] = max(-25.0, (state.notInterestedTags[t] ?? 0) - 4.0)
                }
                if let vec = Self.decodeClipVec(post.clipVec) {
                    state.negClipPrototypes.insert(vec, at: 0)
                    if state.negClipPrototypes.count > 16 {
                        state.negClipPrototypes.removeLast(state.negClipPrototypes.count - 16)
                    }
                }
            } else {
                // Narrow-first skip suppression: creator cools immediately; tag only cools after skips across 3+ distinct creators!
                if let creator {
                    state.skipCreatorPenalties[creator] = max(-18.0, (state.skipCreatorPenalties[creator] ?? 0) + effectiveDelta * 0.9)
                    var stat = state.creatorCompletions[creator] ?? AlgoV3RateStat()
                    stat.total += 1.0
                    state.creatorCompletions[creator] = stat
                }
                for t in allTags.prefix(4) {
                    var distinctCreators = state.skipTagCreators[t] ?? []
                    let cToken = creator ?? post.id
                    if !distinctCreators.contains(cToken) {
                        distinctCreators.append(cToken)
                        if distinctCreators.count > 12 { distinctCreators.removeFirst() }
                        state.skipTagCreators[t] = distinctCreators
                    }
                    if distinctCreators.count >= 3 {
                        state.skipTagPenalties[t] = max(-16.0, (state.skipTagPenalties[t] ?? 0) + effectiveDelta * 0.65)
                    }
                }
                if signal.isHardSkip {
                    state.consecutiveFastSkipsTotal += 1
                    if let creator {
                        if state.consecutiveFastSkipCreator == creator {
                            state.consecutiveFastSkipCreatorCount += 1
                        } else {
                            state.consecutiveFastSkipCreator = creator
                            state.consecutiveFastSkipCreatorCount = 1
                        }
                        if state.consecutiveFastSkipCreatorCount >= 3 {
                            state.sessionCooldownUntil["creator:\(creator)"] = now + 2700.0 // 45 min
                        }
                    }
                    if let pTag = allTags.first {
                        if state.consecutiveFastSkipTag == pTag {
                            state.consecutiveFastSkipTagCount += 1
                        } else {
                            state.consecutiveFastSkipTag = pTag
                            state.consecutiveFastSkipTagCount = 1
                        }
                        if state.consecutiveFastSkipTagCount >= 3 {
                            state.sessionCooldownUntil["tag:\(pTag)"] = now + 2700.0 // 45 min
                        }
                    }
                    if let vec = Self.decodeClipVec(post.clipVec), case .instantSkip = signal {
                        state.negClipPrototypes.insert(vec, at: 0)
                        if state.negClipPrototypes.count > 16 {
                            state.negClipPrototypes.removeLast(state.negClipPrototypes.count - 16)
                        }
                    }
                }
            }

            let curSrc = state.sourceWeights[src] ?? 1.0
            state.sourceWeights[src] = max(0.30, curSrc - min(0.08, abs(effectiveDelta) * 0.01))
            updateFormatPref(fmt, positive: false, strength: 0.05)
        }

        // Layer 2: Session Mood Vector (only strong interactions |weight| >= 2.0)
        if abs(effectiveDelta) >= 2.0 {
            state.sessionEvents.append(AlgoV3SessionEvent(
                tags: Array(allTags.prefix(6)),
                creator: creator,
                formatKey: fmt,
                weight: effectiveDelta,
                timestamp: now
            ))
            trimSessionEvents()
        }

        // Phase 3: On-Device Tiny SGD Logistic Update
        if let feats = lastPostFeatures[post.id], feats.count == 28 {
            let label: Double = effectiveDelta > 0 ? 1.0 : 0.0
            updateSGDRanker(features: feats, label: label)
        }

        // Record visual history for 14d cross-source duplicate killer
        recordSeenVisualInternal(post: post, now: now)

        scheduleSave()

        // Notify live queue re-ranker on |weight| >= 3
        if abs(effectiveDelta) >= 3.0 {
            let drift = checkMoodDrift()
            Task { @MainActor in
                NotificationCenter.default.post(name: Self.strongSignalNotification, object: nil)
                if drift {
                    NotificationCenter.default.post(name: Self.moodDriftNotification, object: nil)
                }
            }
        }
    }

    func recordSeenVisual(for post: Gif) {
        recordSeenVisualInternal(post: post, now: Date().timeIntervalSince1970)
    }

    private func recordSeenVisualInternal(post: Gif, now: TimeInterval) {
        guard post.clipVec != nil || post.dhash != nil else { return }
        if state.seenVisualHistory.contains(where: { $0.id == post.id }) { return }
        state.seenVisualHistory.append(AlgoV3SeenVisual(id: post.id, clipB64: post.clipVec, dhash: post.dhash, seenAt: now))
        if state.seenVisualHistory.count > 650 {
            state.seenVisualHistory.removeFirst(state.seenVisualHistory.count - 550)
        }
    }

    private func updateFormatPref(_ key: String, positive: Bool, strength: Double) {
        let cur = state.formatPrefs[key] ?? 0.5
        let target: Double = positive ? 1.0 : 0.0
        state.formatPrefs[key] = min(0.98, max(0.05, cur + (target - cur) * strength))
    }

    private func trimSessionEvents() {
        if state.sessionEvents.count > 12 {
            state.sessionEvents.removeFirst(state.sessionEvents.count - 12)
        }
    }

    private func pruneTopDict(_ d: [String: Double], maxCount: Int) -> [String: Double] {
        guard d.count > maxCount else { return d }
        let sorted = d.sorted { $0.value > $1.value }.prefix(maxCount)
        return Dictionary(uniqueKeysWithValues: sorted.map { ($0.key, $0.value) })
    }

    // MARK: - Session Mood Vector & Mood-Shift Detection

    private func computeSessionTagVector() -> [String: Double] {
        guard !state.sessionEvents.isEmpty else { return [:] }
        var vec: [String: Double] = [:]
        let total = state.sessionEvents.count
        for (idx, ev) in state.sessionEvents.enumerated() {
            let swipesAgo = Double(total - 1 - idx)
            let decay = pow(0.5, swipesAgo / 6.0) // half-life 6 swipes
            let w = ev.weight * decay
            for t in ev.tags {
                vec[t, default: 0] += w
            }
        }
        return vec
    }

    private func computeSessionCreatorVector() -> [String: Double] {
        guard !state.sessionEvents.isEmpty else { return [:] }
        var vec: [String: Double] = [:]
        let total = state.sessionEvents.count
        for (idx, ev) in state.sessionEvents.enumerated() {
            guard let c = ev.creator else { continue }
            let swipesAgo = Double(total - 1 - idx)
            let decay = pow(0.5, swipesAgo / 6.0)
            vec[c, default: 0] += ev.weight * decay
        }
        return vec
    }

    private static func dictCosine(_ a: [String: Double], _ b: [String: Double]) -> Double {
        guard !a.isEmpty, !b.isEmpty else { return 1.0 }
        var dot = 0.0, normA = 0.0, normB = 0.0
        for (k, va) in a where va > 0 {
            normA += va * va
            if let vb = b[k], vb > 0 { dot += va * vb }
        }
        for (_, vb) in b where vb > 0 { normB += vb * vb }
        guard normA > 1e-6, normB > 1e-6 else { return 1.0 }
        return dot / (sqrt(normA) * sqrt(normB))
    }

    private func effectiveSessionWeight(sessionVec: [String: Double]) -> Double {
        guard state.sessionEvents.count >= 3 else { return remoteConfig.sessionWeight }
        let cos = Self.dictCosine(sessionVec, state.tagWeights)
        return cos < 0.55 ? remoteConfig.moodShiftWeight : remoteConfig.sessionWeight
    }

    private func checkMoodDrift() -> Bool {
        let cur = computeSessionTagVector().filter { $0.value > 0.5 }
        guard cur.count >= 2 else { return false }
        if state.lastTopUpSessionVec.isEmpty {
            state.lastTopUpSessionVec = cur
            return false
        }
        let cos = Self.dictCosine(cur, state.lastTopUpSessionVec)
        if (1.0 - cos) > 0.25 {
            state.lastTopUpSessionVec = cur
            return true
        }
        return false
    }

    // MARK: - Phase 3: CLIP Vector Math & Multi-Centroid Incremental K-Means

    nonisolated static func decodeClipVec(_ b64: String?) -> [Float]? {
        guard let b64, !b64.isEmpty, let data = Data(base64Encoded: b64), data.count >= 64 else { return nil }
        var out = [Float](repeating: 0, count: data.count)
        var normSq: Float = 0
        for i in 0..<data.count {
            let signed = Int8(bitPattern: data[i])
            let f = Float(signed) / 127.0
            out[i] = f
            normSq += f * f
        }
        let norm = sqrt(normSq)
        guard norm > 1e-5 else { return nil }
        for i in 0..<out.count { out[i] /= norm }
        return out
    }

    nonisolated static func encodeClipVec(_ vec: [Float]) -> String {
        var bytes = [UInt8](repeating: 0, count: vec.count)
        for i in 0..<vec.count {
            let clamped = max(-1.0, min(1.0, vec[i]))
            let q = Int8(clamping: Int((clamped * 127.0).rounded()))
            bytes[i] = UInt8(bitPattern: q)
        }
        return Data(bytes).base64EncodedString()
    }

    nonisolated static func cosine(_ a: [Float], _ b: [Float]) -> Double {
        let n = min(a.count, b.count)
        guard n > 0 else { return 0 }
        var dot: Float = 0
        for i in 0..<n { dot += a[i] * b[i] }
        return Double(dot)
    }

    nonisolated static func dhashHamming(_ a: String?, _ b: String?) -> Int {
        guard let a, let b, !a.isEmpty, !b.isEmpty,
              let ua = UInt64(a, radix: 16),
              let ub = UInt64(b, radix: 16) else { return 64 }
        return (ua ^ ub).nonzeroBitCount
    }

    private func ingestPositiveClipCentroid(_ vec: [Float], now: TimeInterval) {
        let maxK = 6
        if state.clipCentroids.isEmpty {
            state.clipCentroids.append(AlgoV3Centroid(vec: vec, count: 1, updatedAt: now))
            return
        }
        var bestIdx = 0
        var bestSim = -1.0
        for i in state.clipCentroids.indices {
            let sim = Self.cosine(vec, state.clipCentroids[i].vec)
            if sim > bestSim {
                bestSim = sim
                bestIdx = i
            }
        }
        if bestSim < 0.72 && state.clipCentroids.count < maxK {
            state.clipCentroids.append(AlgoV3Centroid(vec: vec, count: 1, updatedAt: now))
        } else {
            var c = state.clipCentroids[bestIdx]
            let lr = Float(1.0 / Double(min(c.count + 1, 20)))
            var updated = [Float](repeating: 0, count: min(c.vec.count, vec.count))
            var normSq: Float = 0
            for i in 0..<updated.count {
                let v = c.vec[i] * (1.0 - lr) + vec[i] * lr
                updated[i] = v
                normSq += v * v
            }
            let norm = max(sqrt(normSq), 1e-5)
            for i in 0..<updated.count { updated[i] /= norm }
            c.vec = updated
            c.count += 1
            c.updatedAt = now
            state.clipCentroids[bestIdx] = c
        }
    }

    // MARK: - Phase 3: Cross-Source Duplicate Killer

    func filterCrossSourceDuplicates(_ posts: [Gif]) -> [Gif] {
        guard !posts.isEmpty else { return posts }
        let now = Date().timeIntervalSince1970
        let fourteenDaysAgo = now - 14.0 * 86_400.0
        let recentHistory = state.seenVisualHistory.filter { $0.seenAt > fourteenDaysAgo }
        let histVecs: [[Float]] = recentHistory.compactMap { Self.decodeClipVec($0.clipB64) }
        let histDhashes: [String] = recentHistory.compactMap { $0.dhash }

        var accepted: [Gif] = []
        accepted.reserveCapacity(posts.count)
        var batchVecs: [[Float]] = []
        var batchDhashes: [String] = []

        for post in posts {
            // Throwback exception: saved/looped posts may resurface after 21d, max 1 per 50
            if let eligibleAt = state.resurfaceEligible[post.id],
               (now - eligibleAt) >= 21.0 * 86_400.0,
               lastResurfaceCounter >= 50 {
                lastResurfaceCounter = 0
                accepted.append(post)
                continue
            }

            let vec = Self.decodeClipVec(post.clipVec)
            let dh = post.dhash
            var isDup = false

            if let vec {
                for hv in histVecs where Self.cosine(vec, hv) >= 0.97 { isDup = true; break }
                if !isDup {
                    for bv in batchVecs where Self.cosine(vec, bv) >= 0.97 { isDup = true; break }
                }
            }
            if !isDup, let dh, !dh.isEmpty {
                for hd in histDhashes where Self.dhashHamming(dh, hd) <= 7 { isDup = true; break }
                if !isDup {
                    for bd in batchDhashes where Self.dhashHamming(dh, bd) <= 7 { isDup = true; break }
                }
            }

            if !isDup {
                accepted.append(post)
                if let vec { batchVecs.append(vec) }
                if let dh, !dh.isEmpty { batchDhashes.append(dh) }
                lastResurfaceCounter += 1
            }
        }
        return accepted
    }

    // MARK: - Phase 2: Backend Retrieval (`POST /v1/foryou/v2`)

    private struct ForYouV2Post: Decodable, Sendable {
        let id: String
        let title: String?
        let url: String?
        let videoUrl: String?
        let mediaUrl: String?
        let muxedUrl: String?
        let muxedUrlHd: String?
        let hlsUrl: String?
        let posterUrl: String?
        let thumbUrl: String?
        let thumbnailUrl: String?
        let sourceUrl: String?
        let permalink: String?
        let width: Int?
        let height: Int?
        let duration: Double?
        let author: String?
        let subreddit: String?
        let source: String?
        let tags: [String]?
        let score: Int?
        let upvotes: Int?
        let createdAt: Double?
        let createdUtc: String?
        let clipVec: String?
        let dhash: String?
        let styleTags: [String]?
        let mediaType: String?
        let channel: String?
        let retrievalChannel: String?
    }

    private struct ForYouV2Response: Decodable, Sendable {
        let posts: [ForYouV2Post]

        enum CodingKeys: String, CodingKey { case posts }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            posts = ((try? c.decode([Lossy<ForYouV2Post>].self, forKey: .posts)) ?? []).compactMap { $0.value }
        }
    }

    func fetchForYouV2(
        seenKeys: [String],
        pinnedTags: [String],
        blockedTags: [String],
        enabledSources: [String: Bool],
        limit: Int = 70
    ) async -> [Gif]? {
        guard remoteConfig.enabled else { return nil }
        guard let url = URL(string: "\(LicenseManager.defaultServerURL)/v1/foryou/v2") else { return nil }

        let now = Date().timeIntervalSince1970
        applyDecayIfNeeded(now: now)

        // Build tags [[tag, normWeight]] top 10
        var combinedTags = state.tagWeights
        for p in pinnedTags {
            let clean = p.lowercased()
            combinedTags[clean] = max(combinedTags[clean] ?? 0, 18.0)
        }
        let maxTagW = max(1.0, combinedTags.values.max() ?? 1.0)
        let topTags: [[Any]] = combinedTags
            .filter { $0.value > 0.3 }
            .sorted { $0.value > $1.value }
            .prefix(10)
            .map { [$0.key, min(1.0, max(0.05, $0.value / maxTagW))] }

        // Build session [[tag, normWeight]] top 5
        let sessVec = computeSessionTagVector().filter { $0.value > 0.3 }
        let maxSessW = max(1.0, sessVec.values.max() ?? 1.0)
        let topSession: [[Any]] = sessVec
            .sorted { $0.value > $1.value }
            .prefix(5)
            .map { [$0.key, min(1.0, max(0.05, $0.value / maxSessW))] }

        // Top 12 creators
        let topCreators: [String] = state.creatorWeights
            .filter { $0.value > 1.0 }
            .sorted { $0.value > $1.value }
            .prefix(12)
            .map(\.key)

        // Normalized enabled sources
        let candidateSources = ["x", "reddit", "redgifs", "r34", "r34video", "erome"]
        var srcWeights: [String: Double] = [:]
        var srcSum = 0.0
        for s in candidateSources {
            let isEnabled: Bool
            if s == "redgifs" {
                isEnabled = enabledSources["redgifs"] ?? enabledSources["reddit"] ?? false
            } else {
                isEnabled = enabledSources[s] ?? false
            }
            guard isEnabled else { continue }
            let weightKey = (s == "redgifs") ? "reddit" : s
            let w = max(0.05, state.sourceWeights[weightKey] ?? 0.8)
            srcWeights[s] = w
            srcSum += w
        }
        guard srcSum > 0 else { return nil }
        for k in srcWeights.keys { srcWeights[k] = (srcWeights[k] ?? 0) / srcSum }

        // Format summary
        let formatDict: [String: Double] = [
            "video": state.formatPrefs["video"] ?? 0.75,
            "short": state.formatPrefs["len_lt10"] ?? 0.55,
            "style2d": state.formatPrefs["style_2d"] ?? 0.5
        ]

        // Avoid list (blocked + notInterested + active cooldowns)
        var avoidSet = Set(blockedTags.map { $0.lowercased() })
        for (t, w) in state.notInterestedTags where w <= -4.0 { avoidSet.insert(t) }
        for (k, until) in state.sessionCooldownUntil where until > now {
            if k.hasPrefix("tag:") { avoidSet.insert(String(k.dropFirst(4))) }
            else if k.hasPrefix("creator:") { avoidSet.insert(String(k.dropFirst(8))) }
        }

        // Seen bloom filter (last ~3000 keys)
        let bloom = AlgoV3BloomFilter(keys: Array(seenKeys.suffix(3000)))

        // Centroids (compressed base64 int8)
        let centroidsB64 = state.clipCentroids.prefix(6).map { Self.encodeClipVec($0.vec) }

        let payload: [String: Any] = [
            "tags": topTags,
            "session": topSession,
            "creators": topCreators,
            "sources": srcWeights,
            "format": formatDict,
            "avoid": Array(avoidSet.prefix(30)),
            "seenBloom": bloom.base64String,
            "centroids": centroidsB64,
            "limit": limit
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return nil }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 2.2
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("FapFeed/2.4.0", forHTTPHeaderField: "User-Agent")
        req.httpBody = body

        do {
            let (data, resp) = try await urlSession.data(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            let decoded = try JSONDecoder().decode(ForYouV2Response.self, from: data)
            guard !decoded.posts.isEmpty else { return nil }

            var mapped: [Gif] = []
            mapped.reserveCapacity(decoded.posts.count)
            for post in decoded.posts {
                let srcLower = (post.source ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let isLazyResolver = srcLower == "r34video"
                    || post.id.hasPrefix("r34v_")
                    || srcLower == "erome"
                    || post.id.hasPrefix("lv_er_")

                let mediaUrl: String?
                let muxedUrl: String?
                let muxedUrlHd: String?
                let hlsUrl: String?
                let sourceUrl: String?
                let permalink: String?

                if isLazyResolver {
                    mediaUrl = nil
                    muxedUrl = nil
                    muxedUrlHd = nil
                    hlsUrl = nil
                    sourceUrl = post.sourceUrl ?? post.url
                    permalink = post.permalink ?? post.url
                } else {
                    let isDirectVideo = post.videoUrl.map { Gif.isPlayableVideoURLString($0) } ?? false
                    mediaUrl = post.mediaUrl ?? post.videoUrl ?? post.url
                    muxedUrl = post.muxedUrl ?? (isDirectVideo ? post.videoUrl : nil)
                    muxedUrlHd = post.muxedUrlHd ?? (isDirectVideo && !(post.videoUrl?.contains("v.redd.it") ?? false) ? post.videoUrl : nil)
                    hlsUrl = post.hlsUrl ?? (post.videoUrl?.lowercased().contains(".m3u8") == true ? post.videoUrl : nil)
                    sourceUrl = post.sourceUrl ?? post.url
                    permalink = post.permalink ?? post.url
                }

                let gif = Gif(
                    id: post.id,
                    title: post.title,
                    author: post.author,
                    subreddit: post.subreddit,
                    upvotes: post.upvotes ?? post.score,
                    duration: (post.duration ?? 0) > 0 ? post.duration : nil,
                    width: (post.width ?? 0) > 0 ? post.width : nil,
                    height: (post.height ?? 0) > 0 ? post.height : nil,
                    mediaType: post.mediaType,
                    mediaUrl: mediaUrl,
                    muxedUrl: muxedUrl,
                    muxedUrlHd: muxedUrlHd,
                    hlsUrl: hlsUrl,
                    posterUrl: post.posterUrl ?? post.thumbUrl ?? post.thumbnailUrl,
                    thumbnailUrl: post.thumbnailUrl ?? post.thumbUrl ?? post.posterUrl,
                    sourceUrl: sourceUrl,
                    permalink: permalink,
                    createdUtc: post.createdUtc ?? post.createdAt.map { isoFormatter.string(from: Date(timeIntervalSince1970: $0)) },
                    clipVec: post.clipVec,
                    dhash: post.dhash,
                    styleTags: post.styleTags,
                    retrievalChannel: post.retrievalChannel ?? post.channel
                )
                if let rawTags = post.tags, !rawTags.isEmpty {
                    MediaMetaRegistry.register(postId: post.id, tags: rawTags, creatorName: post.author)
                }
                mapped.append(gif)
            }
            return mapped.isEmpty ? nil : mapped
        } catch {
            return nil
        }
    }

    // MARK: - Feature Extraction & On-Device SGD Logistic Ranker (Phase 1 + Phase 3)

    private func sigmoid(_ z: Double) -> Double {
        let clamped = min(20.0, max(-20.0, z))
        return 1.0 / (1.0 + exp(-clamped))
    }

    private func updateSGDRanker(features: [Double], label: Double) {
        guard features.count == 28, state.rankerWeights.count == 28 else { return }
        var z = state.rankerBias
        for i in 0..<28 { z += state.rankerWeights[i] * features[i] }
        let pred = sigmoid(z)
        let err = label - pred
        let lr = 0.03
        let l2 = 0.001
        state.rankerBias = min(3.0, max(-3.0, state.rankerBias + lr * err))
        for i in 0..<28 {
            let w = state.rankerWeights[i]
            let updated = w + lr * (err * features[i] - l2 * w)
            state.rankerWeights[i] = min(4.0, max(-4.0, updated))
        }
        state.rankerImpressions += 1
    }

    private func extractFeaturesAndScore(
        input: AlgoV3CandidateInput,
        ctx: AlgoV3RankingContext,
        sessionTagVec: [String: Double],
        sessionCreatorVec: [String: Double],
        sessionW: Double,
        now: TimeInterval
    ) -> (score: Double, features: [Double], isExplore: Bool, isAdjacent: Bool) {
        let post = input.post
        let tags = Array(Set(input.tags.map { $0.lowercased() } + (post.styleTags ?? []).map { $0.lowercased() }))
        let creator = Self.creatorKey(for: post)
        let src = Self.sourceKey(for: post)
        let fmt = Self.mediaFormatKey(for: post, isCarousel: input.isCarousel)
        let lenKey = Self.lengthBucketKey(for: post)
        let style = Self.styleKey(for: post, tags: tags)
        let orient = (post.knownAspect ?? 1.0) < 1.0 ? "orient_vert" : "orient_horiz"
        let night = Self.isLateNight()

        // 1. Tag matches (long-term, session, negative, co-occurrence, pinned)
        var ltTagSum = 0.0
        var sessTagSum = 0.0
        var negTagSum = 0.0
        var coOccSum = 0.0
        var todTagSum = 0.0
        var pinnedHit = 0.0
        var cooldownHit = 0.0
        let pinnedSet = Set(ctx.pinnedTags.map { $0.lowercased() })

        for t in tags {
            ltTagSum += (state.tagWeights[t] ?? 0)
            sessTagSum += (sessionTagVec[t] ?? 0)
            negTagSum += (state.skipTagPenalties[t] ?? 0) + (state.notInterestedTags[t] ?? 0)
            todTagSum += night ? (state.nightTagWeights[t] ?? 0) : (state.dayTagWeights[t] ?? 0)
            if pinnedSet.contains(t) { pinnedHit = 1.0 }
            if let until = state.sessionCooldownUntil["tag:\(t)"], until > now { cooldownHit = 1.0 }
            if let neighbors = state.tagCoOccurrence[t] {
                for (nb, w) in neighbors where (state.tagWeights[nb] ?? 0) > 2.0 {
                    coOccSum += min(3.0, w * 0.25)
                }
            }
        }
        let tagDiv = sqrt(Double(max(1, tags.count)))
        let ltTagFeat = tanh((ltTagSum / tagDiv) / 10.0)
        let sessTagFeat = tanh((sessTagSum / tagDiv) / 6.0)
        let negTagFeat = tanh((negTagSum / tagDiv) / 8.0) // <= 0
        let coOccFeat = tanh(coOccSum / 6.0)
        let todFeat = tanh((todTagSum / tagDiv) / 8.0)

        // 2. Creator features
        let creatorAff = creator.map { tanh((state.creatorWeights[$0] ?? 0) / 12.0) } ?? 0.0
        let creatorSess = creator.map { tanh((sessionCreatorVec[$0] ?? 0) / 6.0) } ?? 0.0
        let creatorComp = creator.map { state.creatorCompletions[$0]?.rate ?? 0.5 } ?? 0.5
        var creatorNeg = creator.map { tanh((state.skipCreatorPenalties[$0] ?? 0) / 8.0) } ?? 0.0
        if let c = creator, state.notInterestedCreators[c] != nil { creatorNeg = -1.0 }
        if let c = creator, let until = state.sessionCooldownUntil["creator:\(c)"], until > now { cooldownHit = 1.0 }
        let isFollowed: Double = {
            if let a = post.author?.lowercased(), ctx.followedCreators.contains(a) { return 1.0 }
            if let s = post.subreddit?.lowercased(), ctx.followedSubreddits.contains(s) { return 1.0 }
            return 0.0
        }()

        // 3. Source, Format, Length, Style, Orientation
        let srcWeight = min(1.5, max(0.2, state.sourceWeights[src] ?? 1.0)) / 1.5
        let fmtFit = state.formatPrefs[fmt] ?? 0.5
        let lenFit = lenKey.map { state.formatPrefs[$0] ?? 0.5 } ?? 0.5
        let styleFit = state.formatPrefs[style] ?? 0.5
        let orientFit = state.formatPrefs[orient] ?? 0.5

        // 4. Visual similarity (CLIP multi-centroid + negative prototypes; fallback to Vision)
        var bestClipSim = 0.0
        var worstNegClip = 0.0
        if let vec = Self.decodeClipVec(post.clipVec) {
            for c in state.clipCentroids {
                let s = Self.cosine(vec, c.vec)
                if s > bestClipSim { bestClipSim = s }
            }
            for n in state.negClipPrototypes {
                let s = Self.cosine(vec, n)
                if s > worstNegClip { worstNegClip = s }
            }
        }
        let fallbackVis = tanh((ctx.visualFallbackScores[post.id] ?? 0.0) / 25.0)

        // 5. Retrieval channel indicators
        let ch = post.retrievalChannel ?? ""
        let chSession = ch == "session" ? 1.0 : 0.0
        let chCore = ch == "core" ? 1.0 : 0.0
        let chCreator = ch == "creator" ? 1.0 : 0.0
        let chVisual = ch == "visual" ? 1.0 : 0.0
        let chAdjacent = ch == "adjacent" ? 1.0 : 0.0
        let chHot = ch == "hot" ? 1.0 : 0.0

        // 6. Freshness & Popularity
        let freshness: Double = {
            guard let iso = post.createdUtc, !iso.isEmpty else { return 0.5 }
            if let d = isoFormatter.date(from: iso) {
                let days = max(0, now - d.timeIntervalSince1970) / 86_400.0
                return exp(-days / 14.0)
            }
            return 0.5
        }()
        let popularity = min(1.0, log10(Double(max(1, (post.upvotes ?? 10) + 1))) / 4.0)

        // 7. Ride-the-Wave streak boost
        var streakBoost = 0.0
        if state.recentPositiveVibeCount >= 2, let vibe = state.recentPositiveVibeTag, tags.contains(vibe) {
            streakBoost = 1.0
        }

        let features: [Double] = [
            ltTagFeat, sessTagFeat, negTagFeat, coOccFeat, todFeat,
            pinnedHit, creatorAff, creatorSess, creatorComp, creatorNeg,
            isFollowed, srcWeight, fmtFit, lenFit, styleFit,
            orientFit, bestClipSim, worstNegClip, fallbackVis, cooldownHit,
            chSession, chCore, chCreator, chVisual, chAdjacent,
            chHot, freshness, popularity
        ]

        // Hand-tuned probabilities (§7.1)
        let ltBlend = 1.0 - sessionW
        let tasteSignal = ltBlend * (ltTagFeat * 0.65 + creatorAff * 0.35) + sessionW * (sessTagFeat * 0.7 + creatorSess * 0.3)
        let visualSignal = bestClipSim > 0 ? (bestClipSim - worstNegClip * 1.35) : fallbackVis * 0.4

        let pComplete = sigmoid(1.4 * tasteSignal + 0.6 * fmtFit + 0.4 * lenFit + 0.4 * styleFit + 0.5 * creatorComp + 0.5 * visualSignal + 0.3 * todFeat)
        let pLoopSave = sigmoid(1.6 * tasteSignal + 0.8 * isFollowed + 0.7 * pinnedHit + 0.8 * visualSignal + 0.6 * streakBoost)
        let pLike = sigmoid(1.2 * tasteSignal + 0.5 * popularity + 0.5 * visualSignal + 0.4 * coOccFeat)
        let pFastSkip = sigmoid(-1.5 * tasteSignal - 1.8 * negTagFeat - 2.0 * creatorNeg + 1.8 * worstNegClip + 2.2 * cooldownHit - 0.5 * fmtFit)

        let handScore = 3.0 * pComplete + 4.0 * pLoopSave + 2.0 * pLike - 5.0 * pFastSkip + 0.6 * freshness + 0.4 * popularity + 0.5 * srcWeight

        // Phase 3: Blend with on-device tiny SGD logistic ranker (20% -> 70% over 500 impressions)
        let finalScore: Double
        if state.rankerImpressions >= 15 {
            var z = state.rankerBias
            for i in 0..<28 { z += state.rankerWeights[i] * features[i] }
            let learnedScore = sigmoid(z) * 10.0 - 2.0
            let blend = min(0.70, 0.20 + 0.50 * (Double(state.rankerImpressions) / 500.0))
            finalScore = (1.0 - blend) * handScore + blend * learnedScore
        } else {
            finalScore = handScore
        }

        let isAdjacent = chAdjacent > 0.5 || (coOccFeat > 0.25 && ltTagFeat < 0.2)
        let isExplore = chHot > 0.5 || chAdjacent > 0.5 || (ltTagFeat <= 0.05 && sessTagFeat <= 0.05 && pinnedHit < 0.5)
        return (finalScore, features, isExplore, isAdjacent)
    }

    // MARK: - Thompson Sampling Helper

    private func sampleBeta(alpha: Double, beta: Double) -> Double {
        let a = max(0.5, alpha)
        let b = max(0.5, beta)
        let x = sampleGamma(shape: a)
        let y = sampleGamma(shape: b)
        let sum = x + y
        return sum > 1e-9 ? (x / sum) : (a / (a + b))
    }

    private func sampleGamma(shape: Double) -> Double {
        if shape < 1.0 {
            let u = max(1e-9, Double.random(in: 0.0...1.0))
            return sampleGamma(shape: shape + 1.0) * pow(u, 1.0 / shape)
        }
        let d = shape - 1.0 / 3.0
        let c = 1.0 / sqrt(9.0 * d)
        for _ in 0..<32 {
            let u1 = max(1e-9, Double.random(in: 0.0...1.0))
            let u2 = Double.random(in: 0.0...1.0)
            let z = sqrt(-2.0 * log(u1)) * cos(2.0 * Double.pi * u2)
            let vRaw = 1.0 + c * z
            if vRaw <= 0 { continue }
            let v = vRaw * vRaw * vRaw
            let u = max(1e-9, Double.random(in: 0.0...1.0))
            if u < 1.0 - 0.0331 * z * z * z * z { return d * v }
            if log(u) < 0.5 * z * z + d * (1.0 - v + log(v)) { return d * v }
        }
        return d
    }

    // MARK: - Slate Composer (Hook, 6-Slot Rhythm, Spacing, Streak Reactions, Cold-Start Probe)

    func rankAndCompose(
        candidates: [AlgoV3CandidateInput],
        context: AlgoV3RankingContext
    ) -> [Gif] {
        guard !candidates.isEmpty else { return [] }
        let now = Date().timeIntervalSince1970
        applyDecayIfNeeded(now: now)

        // Step 0: Enforce enabledSources filter when non-empty
        let sourceFiltered = context.enabledSources.isEmpty
            ? candidates
            : candidates.filter { context.enabledSources.contains(Self.sourceKey(for: $0.post)) }
        guard !sourceFiltered.isEmpty else { return [] }

        // Step 1: Cross-source duplicate killer
        let allowedIDs = Set(filterCrossSourceDuplicates(sourceFiltered.map(\.post)).map(\.id))
        let deduped = sourceFiltered.filter { allowedIDs.contains($0.post.id) }
        guard !deduped.isEmpty else { return [] }

        // Step 2: Cold-start taste probe (first 20 posts diverse high-popularity)
        if state.totalInteractions < 20 && context.isSessionStart {
            return composeColdStartProbe(deduped)
        }

        // Step 3: Score all candidates
        let sessTagVec = computeSessionTagVector()
        let sessCreatorVec = computeSessionCreatorVector()
        let sessionW = effectiveSessionWeight(sessionVec: sessTagVec)

        struct ScoredItem {
            let input: AlgoV3CandidateInput
            let score: Double
            let isExplore: Bool
            let isAdjacent: Bool
            let primaryTag: String
            let creator: String?
            let source: String
            let isStaticImage: Bool
        }

        var scored: [ScoredItem] = []
        scored.reserveCapacity(deduped.count)

        for cand in deduped {
            let res = extractFeaturesAndScore(
                input: cand,
                ctx: context,
                sessionTagVec: sessTagVec,
                sessionCreatorVec: sessCreatorVec,
                sessionW: sessionW,
                now: now
            )
            lastPostFeatures[cand.post.id] = res.features
            if lastPostFeatures.count > 600 {
                for k in Array(lastPostFeatures.keys.prefix(150)) { lastPostFeatures.removeValue(forKey: k) }
            }
            scored.append(ScoredItem(
                input: cand,
                score: res.score,
                isExplore: res.isExplore,
                isAdjacent: res.isAdjacent,
                primaryTag: cand.tags.first ?? "",
                creator: Self.creatorKey(for: cand.post),
                source: Self.sourceKey(for: cand.post),
                isStaticImage: cand.post.isImage && !cand.post.isAnimatedGif
            ))
        }

        // Detect streak states
        let isRescue = state.consecutiveFastSkipsTotal >= 3
        let isRidingWave = state.recentPositiveVibeCount >= 2
        let isBored: Bool = {
            guard state.recentCompletionsWindow.count >= 10 else { return false }
            let rate = Double(state.recentCompletionsWindow.filter { $0 }.count) / Double(state.recentCompletionsWindow.count)
            return rate < 0.30 && state.consecutiveFastSkipsTotal == 0
        }()

        let creatorWindow = isRidingWave ? 4 : max(2, remoteConfig.creatorSpacing)
        let maxSourceRun = max(2, remoteConfig.maxSameSourceRun)
        let videoRatio = state.formatPrefs["video"] ?? 0.75

        // Thompson sampling bonus for exploration pool
        var remaining = scored.sorted { $0.score > $1.score }
        var slate: [ScoredItem] = []
        slate.reserveCapacity(remaining.count)

        func violatesSpacing(_ item: ScoredItem, prevSlate: [ScoredItem]) -> Bool {
            // Same creator max 1 per creatorWindow
            if let c = item.creator {
                if prevSlate.suffix(creatorWindow - 1).contains(where: { $0.creator == c }) { return true }
            }
            // Same primary tag max 3 in a row
            if !item.primaryTag.isEmpty && prevSlate.count >= 3 {
                if prevSlate.suffix(3).allSatisfy({ $0.primaryTag == item.primaryTag }) { return true }
            }
            // Same source max maxSourceRun in a row
            if prevSlate.count >= maxSourceRun {
                if prevSlate.suffix(maxSourceRun).allSatisfy({ $0.source == item.source }) { return true }
            }
            // Never 2 exploration posts back-to-back
            if item.isExplore && (prevSlate.last?.isExplore == true) { return true }
            // Never 3 static images in a row if video ratio > 70%
            if videoRatio > 0.70 && item.isStaticImage && prevSlate.count >= 2 {
                if prevSlate.suffix(2).allSatisfy({ $0.isStaticImage }) { return true }
            }
            return false
        }

        func pickBest(where predicate: (ScoredItem) -> Bool, thompson: Bool = false) -> ScoredItem? {
            var bestIdx: Int? = nil
            var bestVal = -Double.infinity
            for (idx, item) in remaining.enumerated() {
                guard predicate(item), !violatesSpacing(item, prevSlate: slate) else { continue }
                var val = item.score
                if thompson {
                    let armKey = "tag:\(item.primaryTag)"
                    let arm = state.exploreArms[armKey] ?? AlgoV3BetaArm()
                    val = sampleBeta(alpha: arm.alpha, beta: arm.beta) * 5.0 + item.score * 0.25
                }
                if val > bestVal {
                    bestVal = val
                    bestIdx = idx
                }
                if !thompson && bestIdx != nil && idx > 12 { break }
            }
            if let idx = bestIdx {
                return remaining.remove(at: idx)
            }
            return nil
        }

        let totalCount = remaining.count
        for slot in 0..<totalCount {
            let absSlot = slot + context.sessionPositionOffset
            var chosen: ScoredItem? = nil

            // Rescue: top-confidence pick immediately, zero exploration for 5 posts
            if isRescue && slot < 5 {
                chosen = pickBest(where: { !$0.isExplore })
            }
            // Session Hook: first 3 posts of session = highest confidence
            else if context.isSessionStart && absSlot < 3 {
                chosen = pickBest(where: { !$0.isExplore })
            }
            // 6-slot rhythm: [Strong, Strong, Adjacent, Strong, Format, Explore/Hot]
            else {
                let phase = absSlot % 6
                switch phase {
                case 0, 1, 3:
                    chosen = pickBest(where: { !$0.isExplore })
                case 2: // Adjacent twist
                    chosen = pickBest(where: { $0.isAdjacent || (slate.last?.creator != $0.creator && slate.last?.source != $0.source) })
                case 4: // Format change (or novelty if bored)
                    let lastWasImg = slate.last?.isStaticImage ?? false
                    chosen = pickBest(where: { $0.isStaticImage != lastWasImg })
                case 5: // Explore / Hot via Thompson Sampling (unless explore rate == 0)
                    if remoteConfig.explorationRate > 0.01 || isBored {
                        chosen = pickBest(where: { $0.isExplore || isBored }, thompson: true)
                    } else {
                        chosen = pickBest(where: { _ in true })
                    }
                default:
                    chosen = pickBest(where: { _ in true })
                }
            }

            if let c = chosen {
                slate.append(c)
            } else if let fallback = pickBest(where: { _ in true }) {
                slate.append(fallback)
            } else if !remaining.isEmpty {
                slate.append(remaining.removeFirst())
            }
        }

        return slate.map(\.input.post)
    }

    private func composeColdStartProbe(_ candidates: [AlgoV3CandidateInput]) -> [Gif] {
        // Diverse across sources, styles, formats, sorted by popularity
        var bySource: [String: [AlgoV3CandidateInput]] = [:]
        for c in candidates {
            bySource[Self.sourceKey(for: c.post), default: []].append(c)
        }
        for k in bySource.keys {
            bySource[k]?.sort { ($0.post.upvotes ?? 0) > ($1.post.upvotes ?? 0) }
        }
        var result: [Gif] = []
        let keys = Array(bySource.keys).sorted()
        var round = 0
        while result.count < candidates.count && round < 40 {
            var added = false
            for k in keys {
                if let list = bySource[k], round < list.count {
                    result.append(list[round].post)
                    added = true
                }
            }
            if !added { break }
            round += 1
        }
        return result
    }

    // MARK: - "More Like This" Matcher (Top 5 Closest Tag + Visual Matches)

    func findMoreLikeThisMatches(
        anchor: Gif,
        anchorTags: [String],
        pool: [AlgoV3CandidateInput],
        limit: Int = 5
    ) -> [Gif] {
        let anchorTagSet = Set(anchorTags.map { $0.lowercased() } + (anchor.styleTags ?? []).map { $0.lowercased() })
        let anchorVec = Self.decodeClipVec(anchor.clipVec)
        let anchorCreator = Self.creatorKey(for: anchor)
        let anchorStyle = Self.styleKey(for: anchor, tags: anchorTags)

        var scored: [(Gif, Double)] = []
        for cand in pool where cand.post.id != anchor.id {
            let cTags = Set(cand.tags.map { $0.lowercased() } + (cand.post.styleTags ?? []).map { $0.lowercased() })
            let inter = anchorTagSet.intersection(cTags).count
            let union = max(1, anchorTagSet.union(cTags).count)
            let jaccard = Double(inter) / Double(union)

            var visSim = 0.0
            if let aVec = anchorVec, let cVec = Self.decodeClipVec(cand.post.clipVec) {
                visSim = max(0.0, Self.cosine(aVec, cVec))
            }
            let sameCreator = (anchorCreator != nil && Self.creatorKey(for: cand.post) == anchorCreator) ? 0.35 : 0.0
            let sameStyle = Self.styleKey(for: cand.post, tags: cand.tags) == anchorStyle ? 0.2 : 0.0

            let total = jaccard * 3.0 + visSim * 4.0 + sameCreator + sameStyle
            scored.append((cand.post, total))
        }
        scored.sort { $0.1 > $1.1 }
        return Array(scored.prefix(limit).map(\.0))
    }
}
