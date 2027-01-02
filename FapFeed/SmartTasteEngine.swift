import Foundation
import SwiftUI
import UIKit
import Vision

enum SourcePlatform: String, Codable, CaseIterable, Identifiable {
    case reddit
    case x
    case onlyfans
    case rule34
    case long

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .reddit: return "Reddit"
        case .x: return "𝕏"
        case .onlyfans: return "OnlyFans"
        case .rule34: return "Rule34"
        case .long: return "Long Videos"
        }
    }
}

enum TasteSessionMode: String, Codable, CaseIterable, Identifiable {
    case balanced
    case deepDive
    case explore
    case incognito

    var id: String { rawValue }

    var title: String {
        switch self {
        case .balanced: return "Balanced"
        case .deepDive: return "Deep Dive"
        case .explore: return "Explore"
        case .incognito: return "Incognito"
        }
    }

    var shortTitle: String {
        switch self {
        case .balanced: return "Balanced"
        case .deepDive: return "Deep Dive"
        case .explore: return "Explore"
        case .incognito: return "Incognito"
        }
    }

    var icon: String {
        switch self {
        case .balanced: return "sparkles"
        case .deepDive: return "target"
        case .explore: return "safari.fill"
        case .incognito: return "eye.slash.fill"
        }
    }
}

struct PostTasteBreakdown {
    let totalScore: Double
    let matchedTags: [(tag: String, weight: Double, isPinned: Bool)]
    let creatorName: String?
    let creatorScore: Double
    let subredditName: String?
    let subredditScore: Double
    let platform: SourcePlatform
    let sourceWeight: Double
    let visualScore: Double?
}

struct ForYouSourceSettings: Codable, Equatable, Sendable {
    var includeReddit: Bool = true
    var includeX: Bool = true
    var includeOnlyFans: Bool = true
    var includeRule34: Bool = false
    var includeRule34Video: Bool = false
    var includeErome: Bool = false
    var includeLongVideos: Bool = false
    var includePixiv: Bool = true
    var includeFanbox: Bool = true

    init(
        includeReddit: Bool = true,
        includeX: Bool = true,
        includeOnlyFans: Bool = true,
        includeRule34: Bool = false,
        includeRule34Video: Bool = false,
        includeErome: Bool = false,
        includeLongVideos: Bool = false,
        includePixiv: Bool = true,
        includeFanbox: Bool = true
    ) {
        self.includeReddit = includeReddit
        self.includeX = includeX
        self.includeOnlyFans = includeOnlyFans
        self.includeRule34 = includeRule34
        self.includeRule34Video = includeRule34Video
        self.includeErome = includeErome
        self.includeLongVideos = includeLongVideos
        self.includePixiv = includePixiv
        self.includeFanbox = includeFanbox
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        includeReddit = (try? c.decodeIfPresent(Bool.self, forKey: .includeReddit)) ?? true
        includeX = (try? c.decodeIfPresent(Bool.self, forKey: .includeX)) ?? true
        includeOnlyFans = (try? c.decodeIfPresent(Bool.self, forKey: .includeOnlyFans)) ?? true
        includeRule34 = (try? c.decodeIfPresent(Bool.self, forKey: .includeRule34)) ?? false
        includeRule34Video = (try? c.decodeIfPresent(Bool.self, forKey: .includeRule34Video)) ?? false
        includeErome = (try? c.decodeIfPresent(Bool.self, forKey: .includeErome)) ?? false
        includeLongVideos = (try? c.decodeIfPresent(Bool.self, forKey: .includeLongVideos)) ?? false
        includePixiv = (try? c.decodeIfPresent(Bool.self, forKey: .includePixiv)) ?? true
        includeFanbox = (try? c.decodeIfPresent(Bool.self, forKey: .includeFanbox)) ?? true
    }

    func allows(_ post: Gif, pixivConnected: Bool, fanboxConnected: Bool) -> Bool {
        if post.isFanboxPost { return includeFanbox && fanboxConnected }
        if post.isPixivPost { return includePixiv && pixivConnected }
        if post.isEromePost { return includeErome }
        if post.isRule34VideoPost { return includeRule34Video }
        if post.isRule34Post { return includeRule34 }
        if post.isLongVideoPost { return includeLongVideos }
        if post.isOnlyFansPost { return includeOnlyFans }
        if post.isXPost { return includeX }
        return includeReddit
    }

    @MainActor
    func allows(_ post: Gif, store: UserStore) -> Bool {
        let px = store.data.pixivSession
        return allows(
            post,
            pixivConnected: px.isConnected && px.mixIntoForYou,
            fanboxConnected: !px.fanboxSessId.isEmpty && px.mixIntoForYou
        )
    }
}

struct TasteV2Data: Codable {
    var dislikedIDs: [String] = []
    var dislikedMediaKeys: [String] = []
    var dislikedSimilarityKeys: [String] = []
    var seenSimilarityKeys: [String] = []
    var tagDislikeCounts: [String: Int] = [:]
    var suppressedTags: [String] = []
    var suppressedCreators: [String] = []
    var hiddenOFGenders: [String] = []
    var tagPenalties: [String: Double] = [:]
    var creatorLatentClusters: [String: [String: Double]] = [:]
    var creatorWatchStats: [String: Double] = [:]
    var positiveVisualPrints: [Data] = []
    var negativeVisualPrints: [Data] = []
    var sourceWeights: [String: Double] = [
        "reddit": 1.0,
        "x": 1.0,
        "onlyfans": 1.0,
        "rule34": 0.9,
        "long": 0.95
    ]
    var sourceSettings: ForYouSourceSettings = ForYouSourceSettings()
    var explorationRatio: Double = 0.18
    var lastDecayAt: TimeInterval = 0

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        dislikedIDs = (try? c.decodeIfPresent([String].self, forKey: .dislikedIDs)) ?? []
        dislikedMediaKeys = (try? c.decodeIfPresent([String].self, forKey: .dislikedMediaKeys)) ?? []
        dislikedSimilarityKeys = (try? c.decodeIfPresent([String].self, forKey: .dislikedSimilarityKeys)) ?? []
        seenSimilarityKeys = (try? c.decodeIfPresent([String].self, forKey: .seenSimilarityKeys)) ?? []
        tagDislikeCounts = (try? c.decodeIfPresent([String: Int].self, forKey: .tagDislikeCounts)) ?? [:]
        suppressedTags = (try? c.decodeIfPresent([String].self, forKey: .suppressedTags)) ?? []
        suppressedCreators = (try? c.decodeIfPresent([String].self, forKey: .suppressedCreators)) ?? []
        hiddenOFGenders = (try? c.decodeIfPresent([String].self, forKey: .hiddenOFGenders)) ?? []
        tagPenalties = (try? c.decodeIfPresent([String: Double].self, forKey: .tagPenalties)) ?? [:]
        creatorLatentClusters = (try? c.decodeIfPresent([String: [String: Double]].self, forKey: .creatorLatentClusters)) ?? [:]
        creatorWatchStats = (try? c.decodeIfPresent([String: Double].self, forKey: .creatorWatchStats)) ?? [:]
        positiveVisualPrints = (try? c.decodeIfPresent([Data].self, forKey: .positiveVisualPrints)) ?? []
        negativeVisualPrints = (try? c.decodeIfPresent([Data].self, forKey: .negativeVisualPrints)) ?? []
        sourceWeights = (try? c.decodeIfPresent([String: Double].self, forKey: .sourceWeights)) ?? [
            "reddit": 1.0, "x": 1.0, "onlyfans": 1.0, "rule34": 0.9, "long": 0.95
        ]
        sourceSettings = (try? c.decodeIfPresent(ForYouSourceSettings.self, forKey: .sourceSettings)) ?? ForYouSourceSettings()
        explorationRatio = min(max((try? c.decodeIfPresent(Double.self, forKey: .explorationRatio)) ?? 0.18, 0.0), 0.5)
        lastDecayAt = (try? c.decodeIfPresent(TimeInterval.self, forKey: .lastDecayAt)) ?? 0
    }
}

// MARK: - On-Device Neural Visual FeaturePrint & Semantic Vector Engine (Vision + NaturalLanguage)

actor VisualTasteAnalyzer {
    static let shared = VisualTasteAnalyzer()

    private var positiveObs: [VNFeaturePrintObservation] = []
    private var negativeObs: [VNFeaturePrintObservation] = []
    private var postScoreCache: [String: Double] = [:]
    private var inFlightPosts = Set<String>()

    func hydrate(positiveData: [Data], negativeData: [Data]) {
        positiveObs = positiveData.compactMap {
            try? NSKeyedUnarchiver.unarchivedObject(ofClass: VNFeaturePrintObservation.self, from: $0)
        }
        negativeObs = negativeData.compactMap {
            try? NSKeyedUnarchiver.unarchivedObject(ofClass: VNFeaturePrintObservation.self, from: $0)
        }
        postScoreCache.removeAll()
    }

    func reset() {
        positiveObs.removeAll()
        negativeObs.removeAll()
        postScoreCache.removeAll()
        inFlightPosts.removeAll()
    }

    func cachedScore(for postId: String) -> Double? {
        postScoreCache[postId]
    }

    func extractFeaturePrint(from image: UIImage) -> (obs: VNFeaturePrintObservation, data: Data)? {
        guard let cg = image.cgImage else { return nil }
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        let req = VNGenerateImageFeaturePrintRequest()
        do {
            try handler.perform([req])
            guard let obs = req.results?.first as? VNFeaturePrintObservation,
                  let archived = try? NSKeyedArchiver.archivedData(withRootObject: obs, requiringSecureCoding: true) else {
                return nil
            }
            return (obs, archived)
        } catch {
            return nil
        }
    }

    func registerPrototype(from image: UIImage, isPositive: Bool) -> Data? {
        guard let res = extractFeaturePrint(from: image) else { return nil }
        if isPositive {
            positiveObs.insert(res.obs, at: 0)
            if positiveObs.count > 36 { positiveObs.removeLast(positiveObs.count - 36) }
        } else {
            negativeObs.insert(res.obs, at: 0)
            if negativeObs.count > 32 { negativeObs.removeLast(negativeObs.count - 32) }
        }
        return res.data
    }

    func evaluateCandidate(postId: String, image: UIImage) -> Double {
        if let existing = postScoreCache[postId] { return existing }
        guard (!positiveObs.isEmpty || !negativeObs.isEmpty),
              let res = extractFeaturePrint(from: image) else {
            return 0
        }
        let obs = res.obs
        var bestPosSim: Double = 0
        for p in positiveObs {
            var dist: Float = 999
            if (try? obs.computeDistance(&dist, to: p)) != nil {
                // Vision feature print distance typically spans 0.0 (identical) to ~25.0
                let sim = max(0, 1.0 - Double(dist) / 18.0)
                if sim > bestPosSim { bestPosSim = sim }
            }
        }
        var bestNegSim: Double = 0
        for n in negativeObs {
            var dist: Float = 999
            if (try? obs.computeDistance(&dist, to: n)) != nil {
                let sim = max(0, 1.0 - Double(dist) / 18.0)
                if sim > bestNegSim { bestNegSim = sim }
            }
        }
        // Strong hashtag-proof visual penalty when candidate closely matches a disliked clip's visual look
        let score: Double
        if bestNegSim >= 0.56 && bestNegSim > bestPosSim + 0.06 {
            score = -60.0
        } else {
            score = (bestPosSim * 26.0) - (bestNegSim * 36.0)
        }
        postScoreCache[postId] = score
        if postScoreCache.count > 1500, let k = postScoreCache.keys.first {
            postScoreCache.removeValue(forKey: k)
        }
        return score
    }
}

/// Multi-Signal Recommendation Engine:
/// - SimClusters Creator & Community Graph (recommends tagless videos via creator cluster inheritance + co-visitation)
/// - Orthogonal Micro-Identity & Coupling Separation (never conflating Femboy / Trans / Futa with Masc Gay / Yaoi)
/// - Contrastive Dislike Learning (protects tags/identities the user already likes while suppressing only the disliked dimension)
/// - On-Device Neural Vision FeaturePrint & NaturalLanguage Semantic Matching
@MainActor
final class SmartTasteEngine: ObservableObject {
    static let shared = SmartTasteEngine()

    @Published var state: TasteV2Data {
        didSet { scheduleSave() }
    }
    @Published var sessionMode: TasteSessionMode = .balanced {
        didSet {
            let incog = (sessionMode == .incognito)
            Task { await AlgoV3Engine.shared.setIncognito(incog) }
        }
    }

    var isIncognito: Bool { sessionMode == .incognito }

    var positiveVisualCount: Int { state.positiveVisualPrints.count }
    var negativeVisualCount: Int { state.negativeVisualPrints.count }

    func cachedVisualScore(for postId: String) -> Double? {
        visualScoreMirror[postId]
    }

    /// Posted whenever a batch of visual similarity scores finishes computing so FeedModel can re-rank the unviewed queue tail.
    static let visualScoresUpdatedNotification = Notification.Name("FapFeed.VisualScoresUpdated")

    private static let hiddenOFGendersDefaultsKey = "tinytiny.of.hidden_genders.v1"

    nonisolated static var currentHiddenOFGenders: [String] {
        UserDefaults.standard.stringArray(forKey: hiddenOFGendersDefaultsKey) ?? []
    }

    nonisolated static var currentHiddenOFGendersCSV: String? {
        let list = currentHiddenOFGenders
        return list.isEmpty ? nil : list.joined(separator: ",")
    }

    private var dislikedIDSet = Set<String>()
    private var dislikedMediaSet = Set<String>()
    private var dislikedSimSet = Set<String>()
    private var seenSimSet = Set<String>()
    private var suppressedTagSet = Set<String>()
    private var suppressedCreatorSet = Set<String>()
    private var hiddenOFGenderSet = Set<String>()
    private var visualScoreMirror: [String: Double] = [:]
    private var sessionContextTags: [String: Double] = [:] // Rolling co-visitation vector for tagless videos
    private var sessionContextUpdatedAt: TimeInterval = Date().timeIntervalSince1970
    private var saveTask: Task<Void, Never>?

    /// Broad anatomical / generic descriptors that can shift ranking weight slightly
    /// but must NEVER be auto-blocked by pressing Dislike on a video.
    static let protectedBroadTags: Set<String> = [
        "ass", "boobs", "tits", "pussy", "cum", "cumshot", "sex",
        "nude", "naked", "girl", "woman", "female", "babe", "hot", "sexy", "cute",
        "amateur", "homemade", "solo", "pov", "masturbation", "orgasm", "riding",
        "doggystyle", "missionary", "cowgirl", "blowjob", "handjob", "creampie",
        "curvy", "thick", "petite", "blonde", "brunette", "redhead", "big_tits",
        "natural_tits", "lingerie", "stockings", "thigh_highs"
    ]

    /// Distinct identity / coupling archetypes treated orthogonally so liking `femboy`, `trans`, or `futanari`
    /// never cross-contaminates with `gay` (Masc M/M) or `yaoi` / `bara`.
    static let immediateArchetypeTags: Set<String> = [
        "gay", "men", "yaoi", "bara", "femboy", "trans", "trans_woman", "trans_man",
        "futanari", "nonbinary", "lesbian"
    ]

    static let mascMaleOnlyTags: Set<String> = [
        "gay", "men", "m4m", "bara", "yaoi", "trans_man", "gaymen", "gaytwt", "gayporn",
        "twink", "bear", "dilf", "jock"
    ]

    static let dickFocusTags: Set<String> = [
        "cock", "dick", "penis", "bbc", "bwc"
    ]

    static let strongFemaleIndicatorTags: Set<String> = [
        "pussy", "boobs", "tits", "girl", "woman", "female", "lesbian",
        "femboy", "trans_woman", "futanari"
    ]

    static let femboyOrTransRescueTags: Set<String> = [
        "femboy", "sissy", "trap", "crossdresser", "crossdressing", "otokonoko", "josou",
        "boypussy", "bussy", "trans", "trans_woman", "tgirl", "shemale", "ladyboy", "mtf", "futanari", "futa"
    ]

    private static let saveQueue = DispatchQueue(label: "tinytiny.taste.save", qos: .utility)
    private var suppressSaveDueToDecryptError = false

    private static var fileURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("gooned_taste_v2.json")
    }

    private init() {
        var decryptFailed = false
        if FileManager.default.fileExists(atPath: Self.fileURL.path),
           let raw = try? Data(contentsOf: Self.fileURL), !raw.isEmpty {
            if let decoded = CryptoBox.openCodable(TasteV2Data.self, from: raw) {
                self.state = decoded
            } else {
                let bak = Self.fileURL.appendingPathExtension("bak")
                if !FileManager.default.fileExists(atPath: bak.path) {
                    try? raw.write(to: bak, options: [.atomic, .completeFileProtection])
                }
                decryptFailed = true
                self.state = TasteV2Data()
            }
        } else {
            self.state = TasteV2Data()
        }
        self.suppressSaveDueToDecryptError = decryptFailed
        rebuildSets()
        let pos = state.positiveVisualPrints
        let neg = state.negativeVisualPrints
        Task { @MainActor [weak self] in
            self?.sanitizeStopTagsFromState()
            self?.applyWallClockDecayIfNeeded()
        }
        Task.detached(priority: .utility) {
            await VisualTasteAnalyzer.shared.hydrate(positiveData: pos, negativeData: neg)
        }
    }

    /// A3: Exponential wall-clock half-life decay (14-day half-life for long-term taste signals).
    func applyWallClockDecayIfNeeded() {
        let now = Date().timeIntervalSince1970
        if state.lastDecayAt <= 0 {
            state.lastDecayAt = now
            return
        }
        let elapsed = now - state.lastDecayAt
        guard elapsed >= 3600 else { return }
        let days = elapsed / 86_400.0
        let factor = pow(0.5, days / 14.0)

        var next = state
        next.creatorWatchStats = next.creatorWatchStats
            .mapValues { $0 * factor }
            .filter { abs($0.value) >= 0.15 }
        next.tagPenalties = next.tagPenalties
            .mapValues { $0 * factor }
            .filter { abs($0.value) >= 0.5 }
        next.sourceWeights = next.sourceWeights.mapValues { 1.0 + ($0 - 1.0) * factor }
        var decayedClusters: [String: [String: Double]] = [:]
        for (ck, map) in next.creatorLatentClusters {
            let trimmed = map.mapValues { $0 * factor }.filter { $0.value >= 0.2 }
            if !trimmed.isEmpty { decayedClusters[ck] = trimmed }
        }
        next.creatorLatentClusters = decayedClusters
        next.lastDecayAt = now
        state = next
    }

    /// A3: 2-hour half-life decay for rolling `sessionContextTags`.
    private func decaySessionContextIfNeeded() {
        let now = Date().timeIntervalSince1970
        let elapsed = max(0, now - sessionContextUpdatedAt)
        guard elapsed >= 60 else { return }
        let hours = elapsed / 3600.0
        let factor = pow(0.5, hours / 2.0)
        sessionContextTags = sessionContextTags
            .mapValues { $0 * factor }
            .filter { $0.value > 0.2 }
        sessionContextUpdatedAt = now
    }

    /// Word-boundary matcher so blocked/niche terms like "anal" never match "canal".
    nonisolated static func matchesWordBoundary(_ keyword: String, in text: String, wordSet: Set<String>) -> Bool {
        let kw = keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !kw.isEmpty else { return false }
        if wordSet.contains(kw) { return true }
        let spaced = kw.replacingOccurrences(of: "_", with: " ")
        if spaced != kw {
            let padded = " " + text.lowercased().components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_")).inverted).joined(separator: " ") + " "
            return padded.contains(" " + spaced + " ")
        }
        return false
    }

    /// Cleans out any previously polluted stop-tags (like `#onlyfans`, `#rule34`, `#ass`) from auto-suppressed lists.
    private func sanitizeStopTagsFromState() {
        state.suppressedTags.removeAll { MediaMetaRegistry.isStopTag($0) || Self.protectedBroadTags.contains($0.lowercased()) }
        for k in state.tagPenalties.keys where MediaMetaRegistry.isStopTag(k) {
            state.tagPenalties.removeValue(forKey: k)
        }
        for k in state.tagDislikeCounts.keys where MediaMetaRegistry.isStopTag(k) {
            state.tagDislikeCounts.removeValue(forKey: k)
        }
    }

    private func rebuildSets() {
        dislikedIDSet = Set(state.dislikedIDs)
        dislikedMediaSet = Set(state.dislikedMediaKeys)
        dislikedSimSet = Set(state.dislikedSimilarityKeys)
        seenSimSet = Set(state.seenSimilarityKeys)
        suppressedTagSet = Set(state.suppressedTags.map { $0.lowercased() }.filter { !MediaMetaRegistry.isStopTag($0) })
        suppressedCreatorSet = Set(state.suppressedCreators.map { $0.lowercased() })
        let normGenders = Array(Set(state.hiddenOFGenders.map { $0.lowercased() })).sorted()
        hiddenOFGenderSet = Set(normGenders)
        UserDefaults.standard.set(normGenders, forKey: Self.hiddenOFGendersDefaultsKey)
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    func saveNow() {
        guard !suppressSaveDueToDecryptError else { return }
        let snapshot = state
        let url = Self.fileURL
        Self.saveQueue.async {
            if let data = CryptoBox.sealCodable(snapshot) {
                try? data.write(to: url, options: [.atomic, .completeFileProtection])
            }
        }
    }

    // MARK: - Platform Classification

    nonisolated static func platform(for post: Gif) -> SourcePlatform {
        if post.isLongVideoPost { return .long }
        if post.isOnlyFansPost { return .onlyfans }
        if post.isXPost { return .x }
        if post.isRule34Post { return .rule34 }
        return .reddit
    }

    // MARK: - Creator Latent Cluster Graph (`SimClusters` Co-Visitation for Tagless Videos)

    private static func creatorClusterKey(for post: Gif) -> String? {
        if let cid = post.onlyFansCreatorId ?? MediaMetaRegistry.creatorId(for: post.id), !cid.isEmpty {
            return "of:\(cid.lowercased())"
        }
        if let author = post.author?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !author.isEmpty,
           !["x_user", "rule34", "eporner", "pornhub", "xhamster", "spankbang", "xvideos"].contains(author) {
            return "creator:\(author)"
        }
        if let sub = post.subreddit?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !sub.isEmpty,
           !["rule34.xxx", "onlyfans", "eporner", "pornhub", "xhamster", "spankbang", "xvideos"].contains(sub) {
            return "sub:\(sub)"
        }
        return nil
    }

    /// Observes a post's metadata and updates its creator's latent cluster vector so future tagless posts
    /// from the same creator or co-engaged cluster automatically inherit those taste dimensions.
    func ingestPostIntoCreatorGraph(_ post: Gif, categories: [GoonedCategory]) {
        ingestPostsIntoCreatorGraph([post], categories: categories)
    }

    /// Batched creator-graph ingestion: updates all posts in a single state assignment so SwiftUI
    /// does not re-render once per post during feed pagination.
    func ingestPostsIntoCreatorGraph(_ posts: [Gif], categories: [GoonedCategory]) {
        var nextClusters = state.creatorLatentClusters
        var changed = false
        for post in posts {
            guard let cKey = Self.creatorClusterKey(for: post) else { continue }
            let directTags = Self.extractDirectTagsOnly(from: post, categories: categories)
            guard !directTags.isEmpty else { continue }
            var cluster = nextClusters[cKey] ?? [:]
            for tag in directTags where !MediaMetaRegistry.isStopTag(tag) {
                cluster[tag] = min(25.0, (cluster[tag] ?? 0) + 1.0)
            }
            if cluster.count > 16 {
                let top = cluster.sorted { $0.value > $1.value }.prefix(16)
                cluster = Dictionary(uniqueKeysWithValues: top.map { ($0.key, $0.value) })
            }
            nextClusters[cKey] = cluster
            if nextClusters.count > 800, let oldest = nextClusters.keys.first {
                nextClusters.removeValue(forKey: oldest)
            }
            changed = true
        }
        if changed {
            state.creatorLatentClusters = nextClusters
        }
    }

    /// Called when the user positively engages (Like, Loop, Full Watch >= 8s, Bookmark, Download).
    /// Performs Co-Visitation transfer onto tagless posts & extracts Neural Vision FeaturePrint prototype.
    func recordPositiveEngagement(for post: Gif, intensity: Double, categories: [GoonedCategory]) {
        guard !isIncognito else { return }
        applyWallClockDecayIfNeeded()
        decaySessionContextIfNeeded()
        recordPositivePlatformSignal(post, boost: min(0.22, intensity * 0.03))
        let directTags = Self.extractDirectTagsOnly(from: post, categories: categories)

        // Decay rolling session context vector slightly, then inject current post's tags
        sessionContextTags = sessionContextTags.mapValues { $0 * 0.88 }.filter { $0.value > 0.25 }
        for t in directTags where !MediaMetaRegistry.isStopTag(t) {
            sessionContextTags[t] = min(15.0, (sessionContextTags[t] ?? 0) + intensity)
        }
        sessionContextUpdatedAt = Date().timeIntervalSince1970

        if let cKey = Self.creatorClusterKey(for: post) {
            state.creatorWatchStats[cKey] = min(50.0, (state.creatorWatchStats[cKey] ?? 0) + intensity * 1.4)
            var cluster = state.creatorLatentClusters[cKey] ?? [:]
            if !directTags.isEmpty {
                for t in directTags where !MediaMetaRegistry.isStopTag(t) {
                    cluster[t] = min(30.0, (cluster[t] ?? 0) + intensity * 0.9)
                }
            } else if !sessionContextTags.isEmpty {
                // TAGLESS VIDEO CO-VISITATION: bind active session taste vector to this tagless creator!
                for (sTag, sWeight) in sessionContextTags.sorted(by: { $0.value > $1.value }).prefix(5) {
                    cluster[sTag] = min(20.0, (cluster[sTag] ?? 0) + min(intensity, sWeight) * 0.45)
                }
            }
            state.creatorLatentClusters[cKey] = cluster
        }

        // Register positive Visual FeaturePrint prototype from thumbnail in background
        if intensity >= 2.2, let thumbURL = post.thumbURL ?? post.posterURL {
            captureVisualPrototype(postId: post.id, thumbURL: thumbURL, isPositive: true)
        }
    }

    func recordFastSkip(for post: Gif, categories: [GoonedCategory]) {
        guard !isIncognito else { return }
        if let cKey = Self.creatorClusterKey(for: post) {
            let cur = state.creatorWatchStats[cKey] ?? 0
            state.creatorWatchStats[cKey] = max(-18.0, cur - 1.1)
        }
    }

    private func captureVisualPrototype(postId: String, thumbURL: URL, isPositive: Bool) {
        Task {
            let img: UIImage?
            if let cached = MediaImageLoader.shared.cached(thumbURL, maxPixelSize: 320) {
                img = cached
            } else {
                img = await MediaImageLoader.shared.load(thumbURL, maxPixelSize: 320)
            }
            guard let img else { return }
            if let archived = await VisualTasteAnalyzer.shared.registerPrototype(from: img, isPositive: isPositive) {
                if isPositive {
                    state.positiveVisualPrints.insert(archived, at: 0)
                    if state.positiveVisualPrints.count > 36 {
                        state.positiveVisualPrints.removeLast(state.positiveVisualPrints.count - 36)
                    }
                } else {
                    state.negativeVisualPrints.insert(archived, at: 0)
                    if state.negativeVisualPrints.count > 32 {
                        state.negativeVisualPrints.removeLast(state.negativeVisualPrints.count - 32)
                    }
                }
            }
        }
    }

    /// A5: Pre-evaluates visual feature-print similarity for a batch of candidate posts in background,
    /// then notifies observers so the unviewed queue tail can be re-ranked asynchronously.
    func precomputeVisualSimilarity(for posts: [Gif], onBatchComplete: (() -> Void)? = nil) {
        guard !state.positiveVisualPrints.isEmpty || !state.negativeVisualPrints.isEmpty else { return }
        let candidates: [(String, URL)] = posts.prefix(16).compactMap { post in
            guard visualScoreMirror[post.id] == nil,
                  let thumbURL = post.thumbURL ?? post.posterURL else { return nil }
            return (post.id, thumbURL)
        }
        guard !candidates.isEmpty else { return }
        Task.detached(priority: .utility) {
            var updatedAny = false
            for (pid, thumbURL) in candidates {
                let img: UIImage?
                if let cached = await MediaImageLoader.shared.cached(thumbURL, maxPixelSize: 320) {
                    img = cached
                } else {
                    img = await MediaImageLoader.shared.load(thumbURL, maxPixelSize: 320)
                }
                guard let img else { continue }
                let s = await VisualTasteAnalyzer.shared.evaluateCandidate(postId: pid, image: img)
                await MainActor.run {
                    if self.visualScoreMirror.count >= 4000 {
                        for key in Array(self.visualScoreMirror.keys.prefix(500)) { self.visualScoreMirror.removeValue(forKey: key) }
                    }
                    self.visualScoreMirror[pid] = s
                }
                updatedAny = true
                await Task.yield()
            }
            if updatedAny {
                await MainActor.run {
                    onBatchComplete?()
                    NotificationCenter.default.post(name: Self.visualScoresUpdatedNotification, object: nil)
                }
            }
        }
    }

    // MARK: - Fuzzy Similarity & Seen Deduplication

    func isSeenOrDuplicate(_ post: Gif) -> Bool {
        if isDisliked(post) { return true }
        if let sim = post.contentSimilarityKey, seenSimSet.contains(sim) {
            return true
        }
        return false
    }

    func markSeenSimilarity(_ post: Gif) {
        guard let sim = post.contentSimilarityKey, seenSimSet.insert(sim).inserted else { return }
        state.seenSimilarityKeys.append(sim)
        if state.seenSimilarityKeys.count > 6000 {
            let drop = state.seenSimilarityKeys.count - 5000
            for k in state.seenSimilarityKeys.prefix(drop) { seenSimSet.remove(k) }
            state.seenSimilarityKeys.removeFirst(drop)
        }
    }

    // MARK: - Dislike / "Not Interested" Contrastive Learning & Orthogonal Suppression

    func isDisliked(_ post: Gif) -> Bool {
        if dislikedIDSet.contains(post.id) { return true }
        if dislikedMediaSet.contains(post.canonicalDedupeKey) { return true }
        if let sim = post.contentSimilarityKey, dislikedSimSet.contains(sim) { return true }
        return false
    }

    /// A3: Checks whether the user has strong positive affinity for a tag/archetype (via explicit Pin or weight >= 6.0).
    /// Protected tags are NEVER auto-blocked or penalized when the user dislikes a mixed-tag video.
    func isUserLikedOrPinnedTag(_ tag: String) -> Bool {
        let lower = tag.lowercased()
        let algo = UserStore.shared.data.algorithm
        if algo.boostedTags.contains(where: { $0.caseInsensitiveCompare(lower) == .orderedSame }) {
            return true
        }
        if (algo.tagWeights[lower] ?? 0) >= 6.0 {
            return true
        }
        return false
    }

    /// Detects solo-male or dick-focused posts (including spam-tagged posts like dick videos tagged `#milf`)
    /// that lack strong female/femboy/trans indicators.
    func isSoloMaleOrDickFocused(post: Gif, tags: Set<String>) -> Bool {
        if !tags.isDisjoint(with: Self.strongFemaleIndicatorTags)
            || !tags.isDisjoint(with: Self.femboyOrTransRescueTags) {
            return false
        }
        if !tags.isDisjoint(with: Self.mascMaleOnlyTags)
            || !tags.isDisjoint(with: Self.dickFocusTags) {
            return true
        }
        let blob = "\(post.title ?? "") \(post.subreddit ?? "") \(post.author ?? "")"
            .lowercased()
            .replacingOccurrences(of: "#", with: " ")
        let words = Set(
            blob.components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_")).inverted)
                .filter { !$0.isEmpty }
        )
        if !words.isDisjoint(with: Self.strongFemaleIndicatorTags)
            || !words.isDisjoint(with: Self.femboyOrTransRescueTags) {
            return false
        }
        if !words.isDisjoint(with: Self.mascMaleOnlyTags)
            || !words.isDisjoint(with: Self.dickFocusTags) {
            return true
        }
        return false
    }

    /// Whether the user has suppressed solo-male / dick-focused content (used by both local filter and VPS CLIP AI).
    var hasMaleOrDickSuppression: Bool {
        suppressedTagSet.contains("gay")
            || suppressedTagSet.contains("men")
            || suppressedTagSet.contains("cock")
            || suppressedTagSet.contains("dick")
            || (state.tagPenalties["gay"] ?? 0) <= -4.0
            || (state.tagPenalties["cock"] ?? 0) <= -4.0
            || hiddenOFGenderSet.contains("man")
    }

    /// Whether the user has positive affinity for femboy / trans / futanari content.
    var prefersFemboyOrTrans: Bool {
        isUserLikedOrPinnedTag("femboy")
            || isUserLikedOrPinnedTag("trans")
            || isUserLikedOrPinnedTag("trans_woman")
            || isUserLikedOrPinnedTag("futanari")
    }

    func isSuppressedInDiscovery(_ post: Gif, categories: [GoonedCategory]) -> Bool {
        if isDisliked(post) { return true }
        // Hard-drop visually disliked clips even if they spam your favorite #tags!
        if let vScore = visualScoreMirror[post.id], vScore <= -35.0 {
            return true
        }
        if let author = post.author?.lowercased(), !author.isEmpty,
           !["x_user", "rule34", "eporner", "pornhub", "xhamster", "spankbang", "xvideos"].contains(author),
           suppressedCreatorSet.contains(author) {
            return true
        }

        let tags = Set(Self.extractExtendedTags(from: post, categories: categories).map { $0.lowercased() })
        let hasFemboyOrTransRescue = !tags.isDisjoint(with: Self.femboyOrTransRescueTags)

        // Solo-Male / Dick-Focus Guard against spam tags (e.g., dick video spam-tagged #milf)
        if hasMaleOrDickSuppression && isSoloMaleOrDickFocused(post: post, tags: tags) {
            return true
        }

        // Check creator gender on OnlyFans / cum.st, WITH Femboy/Trans cross-protection:
        // If `man` is hidden because the user disliked Masc Gay (M/M), do NOT suppress a post
        // that is actually Femboy or Trans Woman unless the user also suppressed femboy/trans!
        if let gender = MediaMetaRegistry.creatorGender(for: post.id, author: post.author)?.lowercased() {
            if hiddenOFGenderSet.contains(gender) {
                if (gender == "man" || gender == "nonbinary") && hasFemboyOrTransRescue {
                    let femboyBlocked = suppressedTagSet.contains("femboy")
                    let transBlocked = suppressedTagSet.contains("trans") || suppressedTagSet.contains("trans_woman")
                    if (tags.contains("femboy") && !femboyBlocked) || ((tags.contains("trans") || tags.contains("trans_woman")) && !transBlocked) {
                        // Rescued! User likes/allows Femboy or Trans, only blocked Masc Male-on-Male.
                    } else {
                        return true
                    }
                } else {
                    return true
                }
            }
        }

        for tag in tags where suppressedTagSet.contains(tag) {
            // If a post was tagged `gay`/`men` solely from raw gender metadata, rescue it if it's Femboy/Trans and user likes Femboy/Trans
            if (tag == "gay" || tag == "men") && hasFemboyOrTransRescue && (isUserLikedOrPinnedTag("femboy") || isUserLikedOrPinnedTag("trans")) {
                continue
            }
            return true
        }
        return false
    }

    struct DislikeOutcome {
        let primaryTag: String?
        let autoSuppressedTag: String?
        let newlyHiddenGenders: [String]
    }

    @discardableResult
    func recordDislike(_ post: Gif, categories: [GoonedCategory]) -> DislikeOutcome {
        if dislikedIDSet.insert(post.id).inserted {
            state.dislikedIDs.append(post.id)
        }
        let dedupe = post.canonicalDedupeKey
        if dislikedMediaSet.insert(dedupe).inserted {
            state.dislikedMediaKeys.append(dedupe)
        }
        if let sim = post.contentSimilarityKey, dislikedSimSet.insert(sim).inserted {
            state.dislikedSimilarityKeys.append(sim)
        }

        if state.dislikedIDs.count > 4000 {
            state.dislikedIDs = Array(state.dislikedIDs.suffix(3500))
            dislikedIDSet = Set(state.dislikedIDs)
        }
        if state.dislikedMediaKeys.count > 4000 {
            state.dislikedMediaKeys = Array(state.dislikedMediaKeys.suffix(3500))
            dislikedMediaSet = Set(state.dislikedMediaKeys)
        }
        if state.dislikedSimilarityKeys.count > 4000 {
            state.dislikedSimilarityKeys = Array(state.dislikedSimilarityKeys.suffix(3500))
            dislikedSimSet = Set(state.dislikedSimilarityKeys)
        }

        // Mute this specific creator from unrequested discovery feeds
        if let author = post.author?.lowercased(), !author.isEmpty,
           !["x_user", "rule34", "eporner", "pornhub", "xhamster", "spankbang", "xvideos"].contains(author),
           suppressedCreatorSet.insert(author).inserted {
            state.suppressedCreators.append(author)
        }
        if let cKey = Self.creatorClusterKey(for: post) {
            state.creatorWatchStats[cKey] = -30.0
        }

        // Record negative visual prototype from thumbnail
        if let thumbURL = post.thumbURL ?? post.posterURL {
            captureVisualPrototype(postId: post.id, thumbURL: thumbURL, isPositive: false)
        }

        let plat = Self.platform(for: post).rawValue
        let curSourceW = state.sourceWeights[plat] ?? 1.0
        state.sourceWeights[plat] = max(0.35, curSourceW * 0.93)

        let rawTags = Self.extractExtendedTags(from: post, categories: categories)
            .map { $0.lowercased() }
            .filter { !MediaMetaRegistry.isStopTag($0) }
        let knownGender = MediaMetaRegistry.creatorGender(for: post.id, author: post.author)

        var newlySuppressed: String? = nil
        var newlyHiddenGenders: [String] = []

        // 1. Orthogonal Gender / Archetype Resolution (protecting Femboy / Trans / Futa from Masc Gay blocks)
        if let gender = knownGender {
            let gRes = applyGenderSuppressionRules(gender: gender, extraTags: rawTags)
            newlyHiddenGenders.append(contentsOf: gRes.newlyHiddenGenders)
            if newlySuppressed == nil { newlySuppressed = gRes.autoTag }
        }

        // 2. Contrastive Dislike Learning:
        //    Separate tags into (a) unliked/divergent tags vs (b) tags the user already loves.
        let rawTagSet = Set(rawTags)
        let blobLower = "\(post.title ?? "") \(post.subreddit ?? "") \(post.author ?? "")"
            .lowercased()
            .replacingOccurrences(of: "#", with: " ")
        let blobWords = Set(
            blobLower.components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_")).inverted)
                .filter { !$0.isEmpty }
        )
        let hasMaleOrDickTrigger = !rawTagSet.isDisjoint(with: Self.mascMaleOnlyTags)
            || !rawTagSet.isDisjoint(with: Self.dickFocusTags)
            || !blobWords.isDisjoint(with: Self.mascMaleOnlyTags)
            || !blobWords.isDisjoint(with: Self.dickFocusTags)
        let isFemboyOrTransPost = !rawTagSet.isDisjoint(with: Self.femboyOrTransRescueTags)

        var offendingTagsToPurge = Set<String>()

        if hasMaleOrDickTrigger && !isFemboyOrTransPost {
            for target in ["cock", "dick", "gay", "men"] {
                if !isUserLikedOrPinnedTag(target) {
                    let curPen = state.tagPenalties[target] ?? 0
                    state.tagPenalties[target] = max(-45.0, curPen - 14.0)
                    let nextCount = (state.tagDislikeCounts[target] ?? 0) + 1
                    state.tagDislikeCounts[target] = nextCount
                    if nextCount >= 2 && suppressedTagSet.insert(target).inserted {
                        state.suppressedTags.append(target)
                        if newlySuppressed == nil { newlySuppressed = target }
                    }
                    offendingTagsToPurge.insert(target)
                }
            }
            for extra in ["yaoi", "bara"] {
                offendingTagsToPurge.insert(extra)
            }
            if !hiddenOFGenderSet.contains("man") {
                hideOFGender("man")
                newlyHiddenGenders.append("man")
            }
        }

        for tag in rawTags {
            // Never penalize or auto-block a tag/archetype the user has already liked/pinned!
            if isUserLikedOrPinnedTag(tag) {
                continue
            }
            // Broad anatomy words (`ass`, `boobs`, `pussy`) get a tiny nudge (-2.0) and NEVER auto-block
            if Self.protectedBroadTags.contains(tag) {
                let curPen = state.tagPenalties[tag] ?? 0
                state.tagPenalties[tag] = max(-8.0, curPen - 2.0)
                continue
            }

            let isImmediateArchetype = Self.immediateArchetypeTags.contains(tag)
            let isDickTag = Self.dickFocusTags.contains(tag)
            let curPen = state.tagPenalties[tag] ?? 0
            // Non-archetype regular hashtags get a gentle nudge so mis-tagged X posts don't ruin good #tags;
            // creator suppression + visual negative fingerprint handle the heavy lifting!
            state.tagPenalties[tag] = max(-45.0, curPen - (isImmediateArchetype ? 18.0 : (isDickTag ? 14.0 : 4.5)))

            let nextCount = (state.tagDislikeCounts[tag] ?? 0) + 1
            state.tagDislikeCounts[tag] = nextCount

            let suppressThreshold = isImmediateArchetype ? 1 : (isDickTag ? 2 : 3)
            if nextCount >= suppressThreshold && suppressedTagSet.insert(tag).inserted {
                state.suppressedTags.append(tag)
                if newlySuppressed == nil { newlySuppressed = tag }
            } else if isImmediateArchetype && newlySuppressed == nil {
                newlySuppressed = tag
            }
            if isImmediateArchetype || isDickTag || suppressedTagSet.contains(tag) {
                offendingTagsToPurge.insert(tag)
            }

            // Only hide `man` / `trans_man` on OnlyFans if the disliked tag is Masc Male-on-Male (`gay`, `men`, `yaoi`, `bara`)
            if Self.mascMaleOnlyTags.contains(tag) && !rawTags.contains("femboy") {
                for g in ["man", "trans_man"] where !hiddenOFGenderSet.contains(g) {
                    hideOFGender(g)
                    newlyHiddenGenders.append(g)
                }
            }
        }

        if !offendingTagsToPurge.isEmpty {
            for t in offendingTagsToPurge {
                UserStore.shared.data.algorithm.tagWeights.removeValue(forKey: t)
            }
        }

        if state.dislikedIDs.count > 4000 {
            state.dislikedIDs.removeFirst(state.dislikedIDs.count - 3500)
            dislikedIDSet = Set(state.dislikedIDs)
        }

        let actionableTags = rawTags.filter { !Self.protectedBroadTags.contains($0) && !isUserLikedOrPinnedTag($0) }
        let preferredPrimary = newlySuppressed
            ?? actionableTags.first(where: { Self.immediateArchetypeTags.contains($0) })
            ?? actionableTags.first

        return DislikeOutcome(
            primaryTag: preferredPrimary,
            autoSuppressedTag: newlySuppressed,
            newlyHiddenGenders: newlyHiddenGenders
        )
    }

    /// Called right after resolving creator metadata on cum.st for an OnlyFans post.
    @discardableResult
    func applyCreatorDislikeResolution(
        for post: Gif,
        gender: String?,
        creatorTags: [String],
        categories: [GoonedCategory]
    ) -> DislikeOutcome {
        let lowerTags = creatorTags
            .map { $0.lowercased().replacingOccurrences(of: "#", with: "") }
            .filter { !MediaMetaRegistry.isStopTag($0) }
        var newlySuppressed: String? = nil
        var newlyHiddenGenders: [String] = []

        if let gender, !gender.isEmpty {
            let res = applyGenderSuppressionRules(gender: gender, extraTags: lowerTags)
            newlyHiddenGenders.append(contentsOf: res.newlyHiddenGenders)
            if newlySuppressed == nil { newlySuppressed = res.autoTag }
        }

        for t in lowerTags {
            if isUserLikedOrPinnedTag(t) || Self.protectedBroadTags.contains(t) { continue }
            let curPen = state.tagPenalties[t] ?? 0
            state.tagPenalties[t] = max(-45.0, curPen - 16.0)
            if Self.immediateArchetypeTags.contains(t) && suppressedTagSet.insert(t).inserted {
                state.suppressedTags.append(t)
                if newlySuppressed == nil { newlySuppressed = t }
            }
            if Self.mascMaleOnlyTags.contains(t) && !lowerTags.contains("femboy") {
                for g in ["man", "trans_man"] where !hiddenOFGenderSet.contains(g) {
                    hideOFGender(g)
                    newlyHiddenGenders.append(g)
                }
            }
        }

        let actionable = lowerTags.filter { !Self.protectedBroadTags.contains($0) && !isUserLikedOrPinnedTag($0) }
        let primary = newlySuppressed
            ?? actionable.first(where: { Self.immediateArchetypeTags.contains($0) })
            ?? actionable.first
        return DislikeOutcome(
            primaryTag: primary,
            autoSuppressedTag: newlySuppressed,
            newlyHiddenGenders: newlyHiddenGenders
        )
    }

    private func applyGenderSuppressionRules(gender: String, extraTags: [String]) -> (autoTag: String?, newlyHiddenGenders: [String]) {
        let g = gender.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let tagSet = Set(extraTags.map { $0.lowercased() })
        var newlyHidden: [String] = []
        var autoTag: String? = nil

        switch g {
        case "man":
            // Crucial Orthogonal Separation:
            // On cum.st, some Femboy creators have `gender == "man"`.
            // Check whether this creator is actually a Femboy (`#femboy`, `#sissy`, `#trap`, etc.):
            let isFemboyPost = !tagSet.isDisjoint(with: ["femboy", "sissy", "trap", "crossdresser", "crossdressing", "boypussy", "bussy"])
            if isFemboyPost {
                if !isUserLikedOrPinnedTag("femboy") {
                    _ = blockDislikedTag("femboy")
                    autoTag = "femboy"
                }
            } else {
                for target in ["man", "trans_man"] where !hiddenOFGenderSet.contains(target) {
                    hideOFGender(target)
                    newlyHidden.append(target)
                }
                for t in ["gay", "men", "yaoi", "bara"] {
                    _ = blockDislikedTag(t)
                }
                autoTag = "gay"
            }
        case "trans_man":
            if !hiddenOFGenderSet.contains("trans_man") {
                hideOFGender("trans_man")
                newlyHidden.append("trans_man")
            }
            _ = blockDislikedTag("trans_man")
            autoTag = "trans_man"
        case "trans_woman":
            if !isUserLikedOrPinnedTag("trans") && !isUserLikedOrPinnedTag("trans_woman") {
                if !hiddenOFGenderSet.contains("trans_woman") {
                    hideOFGender("trans_woman")
                    newlyHidden.append("trans_woman")
                }
                _ = blockDislikedTag("trans_woman")
                autoTag = "trans_woman"
            }
        case "nonbinary":
            let isFemboyPost = !tagSet.isDisjoint(with: ["femboy", "sissy", "trap"])
            if isFemboyPost && isUserLikedOrPinnedTag("femboy") {
                break
            }
            if !hiddenOFGenderSet.contains("nonbinary") {
                hideOFGender("nonbinary")
                newlyHidden.append("nonbinary")
            }
            _ = blockDislikedTag("nonbinary")
            autoTag = "nonbinary"
        default:
            break
        }
        return (autoTag, newlyHidden)
    }

    func hideOFGender(_ gender: String) {
        let norm = gender.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !norm.isEmpty else { return }
        if hiddenOFGenderSet.insert(norm).inserted {
            state.hiddenOFGenders.append(norm)
            let sorted = Array(hiddenOFGenderSet).sorted()
            UserDefaults.standard.set(sorted, forKey: Self.hiddenOFGendersDefaultsKey)
        }
    }

    func unhideOFGender(_ gender: String) {
        let norm = gender.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        hiddenOFGenderSet.remove(norm)
        state.hiddenOFGenders.removeAll { $0.lowercased() == norm }
        let sorted = Array(hiddenOFGenderSet).sorted()
        UserDefaults.standard.set(sorted, forKey: Self.hiddenOFGendersDefaultsKey)
        if norm == "man" || norm == "trans_man" {
            unblockTag("gay")
            unblockTag("men")
            unblockTag("yaoi")
            unblockTag("bara")
        } else if norm == "trans_woman" {
            unblockTag("trans")
            unblockTag("trans_woman")
        }
    }

    @discardableResult
    func blockDislikedTag(_ tag: String) -> String {
        let lower = tag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: "#", with: "")
        guard !lower.isEmpty, !MediaMetaRegistry.isStopTag(lower) else { return lower }
        if suppressedTagSet.insert(lower).inserted {
            state.suppressedTags.append(lower)
        }
        state.tagPenalties[lower] = -45.0
        UserStore.shared.data.algorithm.tagWeights.removeValue(forKey: lower)
        return lower
    }

    func unblockTag(_ tag: String) {
        let lower = tag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: "#", with: "")
        suppressedTagSet.remove(lower)
        state.suppressedTags.removeAll { $0.lowercased() == lower }
        state.tagDislikeCounts.removeValue(forKey: lower)
        state.tagPenalties.removeValue(forKey: lower)
    }

    func muteCreatorOnly(_ creator: String) {
        let lower = creator.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: "@", with: "")
        guard !lower.isEmpty,
              !["x_user", "rule34", "eporner", "pornhub", "xhamster", "spankbang", "xvideos"].contains(lower) else { return }
        if suppressedCreatorSet.insert(lower).inserted {
            state.suppressedCreators.append(lower)
        }
        state.creatorWatchStats["creator:\(lower)"] = -20.0
    }

    func unmuteCreator(_ creator: String) {
        let lower = creator.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: "@", with: "")
        suppressedCreatorSet.remove(lower)
        state.suppressedCreators.removeAll { $0.lowercased() == lower }
        state.creatorWatchStats.removeValue(forKey: "creator:\(lower)")
    }

    func clearVisualTaste() {
        var next = state
        next.positiveVisualPrints.removeAll()
        next.negativeVisualPrints.removeAll()
        state = next
        visualScoreMirror.removeAll()
        VPSVisualAI.shared.clear()
        Task.detached(priority: .utility) {
            await VisualTasteAnalyzer.shared.reset()
        }
    }

    func visualScore(for postId: String) -> Double? {
        visualScoreMirror[postId]
    }

    func vpsVisualScore(for postId: String) -> Double? {
        VPSVisualAI.shared.score(for: postId)
    }

    /// U2: Generates a human-readable breakdown of why a post was ranked for the user.
    func explainScore(for post: Gif, store: UserStore) -> PostTasteBreakdown {
        let algo = store.data.algorithm
        let tags = Self.extractExtendedTags(from: post, categories: store.categories)
        let pinnedSet = Set(algo.boostedTags.map { (PornTagCatalog.normalize($0, categories: store.categories) ?? $0).lowercased() })
        let matchedTags: [(tag: String, weight: Double, isPinned: Bool)] = tags.map { t in
            let w = (algo.tagWeights[t] ?? 0) + (state.tagPenalties[t] ?? 0)
            let isPinned = pinnedSet.contains(t)
            return (tag: t, weight: w, isPinned: isPinned)
        }
        .sorted { abs($0.weight) + ($0.isPinned ? 20 : 0) > abs($1.weight) + ($1.isPinned ? 20 : 0) }

        let authorLower = post.author?.lowercased() ?? ""
        let creatorScore = authorLower.isEmpty ? 0 : (algo.creatorWeights[authorLower] ?? 0)
        let subLower = post.subreddit?.lowercased() ?? ""
        let subScore = subLower.isEmpty ? 0 : (algo.subredditWeights[subLower] ?? 0)
        let plat = Self.platform(for: post)
        let sw = state.sourceWeights[plat.rawValue] ?? 1.0
        return PostTasteBreakdown(
            totalScore: store.scorePost(post),
            matchedTags: matchedTags,
            creatorName: post.author,
            creatorScore: creatorScore,
            subredditName: post.subreddit,
            subredditScore: subScore,
            platform: plat,
            sourceWeight: sw,
            visualScore: visualScoreMirror[post.id]
        )
    }

    func recordPositivePlatformSignal(_ post: Gif, boost: Double = 0.08) {
        let plat = Self.platform(for: post).rawValue
        let cur = state.sourceWeights[plat] ?? 1.0
        state.sourceWeights[plat] = min(2.4, cur + boost)
    }

    // MARK: - Multi-Head Heavy Ranker Score Adjustment

    func scoreAdjustment(for post: Gif, categories: [GoonedCategory]) -> Double {
        if isDisliked(post) { return -1000.0 }
        decaySessionContextIfNeeded()
        var adj = 0.0

        // 1. Direct + Inherited Creator-Cluster Tags (`SimClusters`)
        let tags = Self.extractExtendedTags(from: post, categories: categories)
        let algoWeights = UserStore.shared.data.algorithm.tagWeights

        for t in tags {
            let lower = t.lowercased()
            if let pen = state.tagPenalties[lower] {
                adj += pen
            }
            if suppressedTagSet.contains(lower) {
                adj -= 40.0
            }
        }

        // 2. Tagless Video Recovery via Creator Latent Cluster & Session Co-Visitation
        // A2: Avoid creator triple-counting (UserStore already scores creatorWeights * 1.6).
        if let cKey = Self.creatorClusterKey(for: post) {
            if let watchScore = state.creatorWatchStats[cKey] {
                let authorLower = post.author?.lowercased() ?? ""
                let hasDirectCreatorWeight = !authorLower.isEmpty && (UserStore.shared.data.algorithm.creatorWeights[authorLower] ?? 0) != 0
                let factor = hasDirectCreatorWeight ? 0.35 : 0.85
                adj += min(max(watchScore * factor, -16.0), 10.0)
            }
            if let cluster = state.creatorLatentClusters[cKey] {
                var clusterMatch = 0.0
                for (cTag, cStrength) in cluster {
                    let userW = algoWeights[cTag] ?? 0
                    if userW > 0 {
                        clusterMatch += min(userW * (cStrength / 12.0), 6.0)
                    } else if suppressedTagSet.contains(cTag) {
                        clusterMatch -= 18.0
                    }
                    if let sW = sessionContextTags[cTag] {
                        clusterMatch += min(sW * 0.40, 4.0)
                    }
                }
                // Dampen cluster bonus when post already has direct tags to prevent double-counting
                let directTagDampen = tags.count >= 2 ? 0.5 : 1.0
                adj += min(max(clusterMatch * directTagDampen, -24.0), 14.0)
            }
        }

        // 3. On-Device Neural Vision FeaturePrint Similarity (matches visual aesthetic even with 0 text/tags)
        if let visScore = visualScoreMirror[post.id] {
            adj += visScore
        }
        // 3B. VPS CLIP Visual AI Score
        if let vpsScore = vpsVisualScore(for: post.id) {
            adj += vpsScore
        }

        if let author = post.author?.lowercased(), suppressedCreatorSet.contains(author) {
            adj -= 35.0
        }
        let plat = Self.platform(for: post).rawValue
        let sw = state.sourceWeights[plat] ?? 1.0
        adj += (sw - 1.0) * 3.5
        return adj
    }

    func reset() {
        suppressSaveDueToDecryptError = false
        state = TasteV2Data()
        saveTask?.cancel()
        saveTask = nil
        sessionContextTags.removeAll()
        visualScoreMirror.removeAll()
        VPSVisualAI.shared.clear()
        ExtendedTagsCache.shared.clear()
        rebuildSets()
        let url = Self.fileURL
        Self.saveQueue.async {
            try? FileManager.default.removeItem(at: url)
        }
        Task.detached(priority: .utility) {
            await VisualTasteAnalyzer.shared.reset()
        }
    }

    func mergeImportedBackup(_ imported: TasteV2Data, isLocalEmpty: Bool = false) {
        suppressSaveDueToDecryptError = false
        if isLocalEmpty {
            state = imported
        } else {
            var merged = state
            func unionArray(_ local: [String], _ remote: [String], maxCount: Int) -> [String] {
                var seen = Set<String>()
                var out: [String] = []
                for item in local + remote where !item.isEmpty && seen.insert(item).inserted {
                    out.append(item)
                }
                if out.count > maxCount { out = Array(out.suffix(maxCount)) }
                return out
            }
            merged.dislikedIDs = unionArray(merged.dislikedIDs, imported.dislikedIDs, maxCount: 4000)
            merged.dislikedMediaKeys = unionArray(merged.dislikedMediaKeys, imported.dislikedMediaKeys, maxCount: 4000)
            merged.dislikedSimilarityKeys = unionArray(merged.dislikedSimilarityKeys, imported.dislikedSimilarityKeys, maxCount: 4000)
            merged.seenSimilarityKeys = unionArray(merged.seenSimilarityKeys, imported.seenSimilarityKeys, maxCount: 6000)
            merged.suppressedTags = unionArray(merged.suppressedTags, imported.suppressedTags, maxCount: 1000)
            merged.suppressedCreators = unionArray(merged.suppressedCreators, imported.suppressedCreators, maxCount: 1000)
            merged.hiddenOFGenders = unionArray(merged.hiddenOFGenders, imported.hiddenOFGenders, maxCount: 32)
            for (k, v) in imported.tagPenalties {
                if abs(v) > abs(merged.tagPenalties[k] ?? 0) { merged.tagPenalties[k] = v }
            }
            for (k, v) in imported.tagDislikeCounts {
                merged.tagDislikeCounts[k] = max(merged.tagDislikeCounts[k] ?? 0, v)
            }
            for (k, v) in imported.creatorWatchStats {
                let cur = merged.creatorWatchStats[k] ?? 0
                if abs(v) > abs(cur) { merged.creatorWatchStats[k] = v }
            }
            for (k, v) in imported.creatorLatentClusters {
                if merged.creatorLatentClusters[k] == nil {
                    merged.creatorLatentClusters[k] = v
                } else {
                    for (tk, tv) in v {
                        let cur = merged.creatorLatentClusters[k]?[tk] ?? 0
                        if abs(tv) > abs(cur) { merged.creatorLatentClusters[k]?[tk] = tv }
                    }
                }
            }
            // Preserve local Apple Vision prints when syncing from Android (which sends empty visual print arrays)
            if !imported.positiveVisualPrints.isEmpty {
                var seen = Set(merged.positiveVisualPrints)
                for p in imported.positiveVisualPrints where seen.insert(p).inserted {
                    merged.positiveVisualPrints.append(p)
                }
                if merged.positiveVisualPrints.count > 24 {
                    merged.positiveVisualPrints = Array(merged.positiveVisualPrints.suffix(24))
                }
            }
            if !imported.negativeVisualPrints.isEmpty {
                var seen = Set(merged.negativeVisualPrints)
                for p in imported.negativeVisualPrints where seen.insert(p).inserted {
                    merged.negativeVisualPrints.append(p)
                }
                if merged.negativeVisualPrints.count > 24 {
                    merged.negativeVisualPrints = Array(merged.negativeVisualPrints.suffix(24))
                }
            }
            for (k, v) in imported.sourceWeights {
                if merged.sourceWeights[k] == nil { merged.sourceWeights[k] = v }
            }
            state = merged
        }
        visualScoreMirror.removeAll()
        sanitizeStopTagsFromState()
        rebuildSets()
        let pos = state.positiveVisualPrints
        let neg = state.negativeVisualPrints
        Task.detached(priority: .utility) {
            await VisualTasteAnalyzer.shared.hydrate(positiveData: pos, negativeData: neg)
        }
        saveNow()
    }

    func applyImportedBackup(_ imported: TasteV2Data) {
        mergeImportedBackup(imported, isLocalEmpty: false)
    }

    // MARK: - Richer Tag & Semantic Detection (With Orthogonal Femboy / Trans / Futa / Gay Separation)

    private static let extraOrientationAndNicheRules: [(canonical: String, keywords: [String])] = [
        ("femboy", ["femboy", "femboys", "sissy", "sissies", "trap", "traps", "boypussy", "bussy", "crossdresser", "crossdressing", "otokonoko", "josou", "femboyfriday"]),
        ("trans_woman", ["trans", "tgirl", "tgirls", "shemale", "ladyboy", "ts", "transwoman", "transgirl", "trans_woman", "mtf", "transfeminine", "girlcock", "gock"]),
        ("trans_man", ["trans_man", "transman", "ftm", "transguy", "cuntboy"]),
        ("futanari", ["futa", "futanari", "dickgirl", "futanarigifs", "futadom"]),
        ("yaoi", ["yaoi", "bara", "boyslove", "shounenai"]),
        ("gay", ["gay", "gayporn", "gaytwt", "gaysex", "gaycouple", "gaymen", "menonly", "menfuckingmen", "dudeondude", "cockoncock", "boyonboy", "gaybros", "twink", "twinks", "daddybear", "hunk", "gaymer", "gaynsfw", "dilf", "gayonlyfans", "malecreator", "m4m"]),
        ("lesbian", ["lesbian", "wlw", "girlsonly", "scissoring", "girlkissing", "yuri"]),
        ("ebony", ["ebony", "blackgirl", "darkskin", "chocolate"]),
        ("latina", ["latina", "mexicana", "colombiana", "mamacita", "brazilian"]),
        ("asian", ["asian", "jav", "japanese", "korean", "filipina", "chinese"]),
        ("hentai", ["hentai", "anime", "ecchi", "doujin"]),
        ("goth", ["goth", "gothgirl", "gothgf", "altgirl", "emo", "egirl", "fishnets"]),
        ("cosplay", ["cosplay", "cosplayer", "costume", "bunnygirl", "maidoutfit"]),
        ("milf", ["milf", "mommy", "mature", "cougar", "stepmom"]),
        ("bdsm", ["bdsm", "bondage", "submissive", "collar", "choking", "shibari"]),
        ("femdom", ["femdom", "findom", "mistress", "pegging", "cuckold", "sissification", "domme"]),
        ("feet", ["feet", "footjob", "toes", "soles", "pedicure"]),
        ("bbw", ["bbw", "ssbbw", "chubby", "plussize"])
    ]

    /// Extracts tags directly present on the post (without creator-cluster fallback) for graph ingestion.
    nonisolated static func extractDirectTagsOnly(from post: Gif, categories: [GoonedCategory]) -> [String] {
        return extractTagsInternal(from: post, categories: categories, includeCreatorClusterFallback: false)
    }

    /// Extracts all explicit + semantic + creator-cluster inherited tags for a post.
    nonisolated static func extractExtendedTags(from post: Gif, categories: [GoonedCategory]) -> [String] {
        if let cached = ExtendedTagsCache.shared.get(post.id) {
            return cached
        }
        let computed = extractTagsInternal(from: post, categories: categories, includeCreatorClusterFallback: true)
        ExtendedTagsCache.shared.set(post.id, tags: computed)
        return computed
    }

    nonisolated private static func extractTagsInternal(
        from post: Gif,
        categories: [GoonedCategory],
        includeCreatorClusterFallback: Bool
    ) -> [String] {
        var tags: [String] = []
        var seen = Set<String>()
        func add(_ raw: String) {
            let norm = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
                .replacingOccurrences(of: "#", with: "")
            guard !norm.isEmpty, !MediaMetaRegistry.isStopTag(norm) else { return }
            if seen.insert(norm).inserted { tags.append(norm) }
        }

        // 1. Registry tags (including creator-cluster inheritance when enabled for tagless posts!)
        let registryTags = MediaMetaRegistry.tags(for: post.id, author: includeCreatorClusterFallback ? post.author : nil)
        for t in registryTags { add(t) }

        // 2. Text / Handle / Subreddit keyword & semantic matching
        let tagStr = registryTags.joined(separator: " ")
        let blob = "\(post.title ?? "") \(post.subreddit ?? "") \(post.author ?? "") \(tagStr)"
            .lowercased()
            .replacingOccurrences(of: "#", with: " ")
        let words = Set(
            blob.components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_")).inverted)
                .filter { !$0.isEmpty }
        )
        for rule in extraOrientationAndNicheRules {
            for kw in rule.keywords {
                if Self.matchesWordBoundary(kw, in: blob, wordSet: words) {
                    add(rule.canonical)
                    break
                }
            }
        }

        for t in PornTagCatalog.extractRecognizedTags(from: post, categories: categories) {
            add(t)
        }

        // 4. Orthogonal Creator Gender Resolution (ONLY label `man` as `gay`/`men` if NOT `femboy` or `trans_woman`!)
        let currentSet = Set(tags)
        let isFemboyOrTrans = !currentSet.isDisjoint(with: femboyOrTransRescueTags)
        if let g = MediaMetaRegistry.creatorGender(for: post.id, author: post.author)?.lowercased() {
            switch g {
            case "man":
                if !isFemboyOrTrans {
                    add("gay")
                    add("men")
                }
            case "trans_man":
                add("trans_man")
                if !isFemboyOrTrans { add("gay") }
            case "trans_woman":
                add("trans_woman")
            case "nonbinary":
                if !isFemboyOrTrans { add("nonbinary") }
            default:
                break
            }
        }

        // If the post has explicit `femboy` or `trans_woman` tags, strip any accidental `gay`/`men` conflation
        // unless the post explicitly contained `gay` or `yaoi` or `m4m` in its text!
        if isFemboyOrTrans && !words.contains("gay") && !words.contains("yaoi") && !words.contains("m4m") && !words.contains("bara") {
            tags.removeAll { $0 == "gay" || $0 == "men" }
        }

        return tags
    }

    /// A2: Blends pinned tags (60%) + learned/session tags (40%) so pinning tags never starves learned taste.
    func activeQueryTags(pinned: [String], blocked: [String], count: Int = 6) -> [String] {
        decaySessionContextIfNeeded()
        let blockedLower = Set(blocked.map { $0.lowercased() }).union(suppressedTagSet)
        var result: [String] = []
        var seen = Set<String>()

        func appendIfValid(_ raw: String) -> Bool {
            let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
                .replacingOccurrences(of: " ", with: "_")
            guard !clean.isEmpty,
                  !seen.contains(clean),
                  !blockedLower.contains(clean),
                  !MediaMetaRegistry.isStopTag(clean) else { return false }
            seen.insert(clean)
            result.append(clean)
            return true
        }

        let weighted = UserStore.shared.data.algorithm.tagWeights
            .filter { $0.value > 0.35 }
            .sorted { $0.value > $1.value }
            .map(\.key)
        let sessionSorted = sessionContextTags
            .filter { $0.value > 0.25 }
            .sorted { $0.value > $1.value }
            .map(\.key)
        let learnedPool = weighted + sessionSorted

        // Reserve 60% for pinned tags when learned tags exist; otherwise fill freely
        let pinnedLimit = learnedPool.isEmpty ? count : max(1, Int(round(Double(count) * 0.6)))
        var pinnedAdded = 0
        for p in pinned {
            if pinnedAdded >= pinnedLimit || result.count >= count { break }
            if appendIfValid(p) { pinnedAdded += 1 }
        }

        for t in learnedPool {
            if result.count >= count { return result }
            _ = appendIfValid(t)
        }

        // Top up from any remaining pinned tags if learned pool didn't fill all slots
        for p in pinned {
            if result.count >= count { return result }
            _ = appendIfValid(p)
        }

        return result
    }

    /// A4: Strictly emits ONLY valid OnlyFans creator IDs (`of:` watch stats + followed OF creators),
    /// never leaking Reddit/X `creator:` or `sub:` keys into `/similar` API calls!
    func topOnlyFansSeedHandles(limit: Int = 8) -> [String] {
        var scores: [String: Double] = [:]
        for (raw, w) in state.creatorWatchStats where w > 0.3 {
            let lower = raw.lowercased()
            guard lower.hasPrefix("of:") else { continue }
            let clean = String(raw.dropFirst(3)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty, !suppressedCreatorSet.contains(clean.lowercased()) else { continue }
            scores[clean, default: 0] += w
        }
        for creator in UserStore.shared.data.followedOFCreators {
            let cleanId = creator.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanId.isEmpty, !suppressedCreatorSet.contains(cleanId.lowercased()) else { continue }
            scores[cleanId, default: 0] += 8.0
        }
        return scores
            .sorted { $0.value > $1.value }
            .prefix(limit)
            .map(\.key)
    }
}

private final class ExtendedTagsCache: @unchecked Sendable {
    static let shared = ExtendedTagsCache()
    private let lock = NSLock()
    private var storage: [String: [String]] = [:]

    func get(_ id: String) -> [String]? {
        lock.lock()
        defer { lock.unlock() }
        return storage[id]
    }

    func set(_ id: String, tags: [String]) {
        lock.lock()
        defer { lock.unlock() }
        if storage.count > 500 {
            storage.removeAll(keepingCapacity: true)
        }
        storage[id] = tags
    }

    func remove(_ id: String) {
        lock.lock()
        defer { lock.unlock() }
        storage.removeValue(forKey: id)
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        storage.removeAll()
    }
}

// MARK: - VPS CLIP Visual AI & Cross-Source Perceptual Deduplication

final class VPSVisualAI: @unchecked Sendable {
    static let shared = VPSVisualAI()

    private let lock = NSLock()
    private var seenHashes: [String] = []
    private var vpsVisualScores: [String: Double] = [:]

    private init() {}

    func score(for postId: String) -> Double? {
        lock.lock()
        defer { lock.unlock() }
        return vpsVisualScores[postId]
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        seenHashes.removeAll()
        vpsVisualScores.removeAll()
    }

    private func recentSeenHashes() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return Array(seenHashes.suffix(250))
    }

    private func recordBatchResults(dhashes: [String], scores: [(String, Double)]) {
        lock.lock()
        defer { lock.unlock() }
        for h in dhashes where !h.isEmpty {
            seenHashes.append(h)
        }
        if seenHashes.count > 250 {
            seenHashes.removeFirst(seenHashes.count - 250)
        }
        for (id, s) in scores {
            vpsVisualScores[id] = s
        }
        if vpsVisualScores.count > 2000 {
            let overflow = vpsVisualScores.count - 1500
            for k in Array(vpsVisualScores.keys.prefix(overflow)) {
                vpsVisualScores.removeValue(forKey: k)
            }
        }
    }

    func filterAndScore(
        posts: [Gif],
        blockSoloMale: Bool,
        preferFemale: Bool,
        allowFemboy: Bool
    ) async -> [Gif] {
        var items: [[String: String]] = []
        items.reserveCapacity(min(24, posts.count))
        for post in posts {
            if items.count >= 24 { break }
            guard let thumb = (post.posterUrl ?? post.thumbnailUrl)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                  thumb.hasPrefix("http") else {
                continue
            }
            items.append(["id": post.id, "thumbUrl": thumb])
        }
        guard !items.isEmpty,
              let url = URL(string: "\(LicenseManager.defaultServerURL)/v1/ai/rank") else {
            return posts
        }

        let recentHashes = recentSeenHashes()
        let payload: [String: Any] = [
            "items": items,
            "prefs": [
                "blockSoloMale": blockSoloMale,
                "preferFemale": preferFemale,
                "allowFemboy": allowFemboy,
                "seenHashes": recentHashes
            ]
        ]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: payload) else {
            return posts
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 3.2
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("FapFeed/1.8.0", forHTTPHeaderField: "User-Agent")
        req.httpBody = bodyData

        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              http.statusCode == 200,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = root["results"] as? [String: Any] else {
            return posts
        }

        var newHashes: [String] = []
        var newScores: [(String, Double)] = []
        var droppedIDs = Set<String>()
        var autoTagsByPost: [(String, [String])] = []

        for (postId, rawVal) in results {
            guard let entry = rawVal as? [String: Any] else { continue }
            if let dhash = entry["dhash"] as? String, !dhash.isEmpty {
                newHashes.append(dhash)
            }
            if let s = (entry["score"] as? Double) ?? (entry["score"] as? Int).map(Double.init) {
                newScores.append((postId, s))
            }
            if (entry["drop"] as? Bool) == true {
                droppedIDs.insert(postId)
            }
            if let tags = entry["autoTags"] as? [String], !tags.isEmpty {
                autoTagsByPost.append((postId, tags))
            }
        }

        recordBatchResults(dhashes: newHashes, scores: newScores)
        for (postId, tags) in autoTagsByPost {
            MediaMetaRegistry.register(postId: postId, tags: tags)
            ExtendedTagsCache.shared.remove(postId)
        }

        guard !droppedIDs.isEmpty else { return posts }
        return posts.filter { !droppedIDs.contains($0.id) }
    }
}
