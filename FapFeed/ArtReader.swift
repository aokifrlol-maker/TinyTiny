import SwiftUI
import UIKit

// MARK: - Art / Doujinshi Models (Strict Swift 6 Sendable)

enum ArtReaderMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case vertical
    case rtl
    case ltr

    var id: String { rawValue }

    var title: String {
        switch self {
        case .vertical: return "Vertical"
        case .rtl: return "Right-to-Left"
        case .ltr: return "Left-to-Right"
        }
    }

    var shortTitle: String {
        switch self {
        case .vertical: return "Vertical"
        case .rtl: return "RTL"
        case .ltr: return "LTR"
        }
    }

    var icon: String {
        switch self {
        case .vertical: return "arrow.up.and.down.text.horizontal"
        case .rtl: return "arrow.left.to.line"
        case .ltr: return "arrow.right.to.line"
        }
    }
}

enum ArtLanguageOption: String, Codable, CaseIterable, Identifiable, Sendable {
    case all = "all"
    case en = "en"
    case ja = "ja"
    case zh = "zh"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "All"
        case .en: return "English"
        case .ja: return "Japanese"
        case .zh: return "Chinese"
        }
    }
}

enum ArtSortOption: String, CaseIterable, Identifiable, Sendable {
    case latest
    case popular

    var id: String { rawValue }

    var title: String {
        switch self {
        case .latest: return "Latest"
        case .popular: return "Popular"
        }
    }
}

struct ArtSourceInfo: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let version: String
    let languages: [String]
    let rating: String
    let accentHex: String
    let badge: String
    let subtitle: String
    var iconUrl: String? = nil

    static let defaults: [ArtSourceInfo] = [
        ArtSourceInfo(id: "nhentai", name: "nhentai", version: "v17", languages: ["All", "en", "ja", "zh"], rating: "18+", accentHex: "#ED2553", badge: "NH", subtitle: "Multi-Language · Doujinshi"),
        ArtSourceInfo(id: "ehentai", name: "E-Hentai", version: "v2", languages: ["All", "en", "ja", "zh"], rating: "18+", accentHex: "#B91C1C", badge: "E-H", subtitle: "Multi-Language · Galleries"),
        ArtSourceInfo(id: "hitomi", name: "Hitomi", version: "v2", languages: ["All", "en", "ja", "zh"], rating: "18+", accentHex: "#4F46E5", badge: "H", subtitle: "Multi-Language · HD Doujinshi"),
        ArtSourceInfo(id: "hentaifox", name: "HentaiFox", version: "v3", languages: ["All", "en", "ja"], rating: "18+", accentHex: "#EA580C", badge: "HF", subtitle: "English & JP · Fast CDN"),
        ArtSourceInfo(id: "asmhentai", name: "ASMHentai", version: "v2", languages: ["All", "en", "ja"], rating: "18+", accentHex: "#0EA5E9", badge: "ASM", subtitle: "Multi-Language · High-Res")
    ]
}

struct ArtGalleryItem: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let source: String
    let title: String
    let artist: String
    let coverUrl: String
    let pages: Int
    let language: String
    let tags: [String]

    var compositeKey: String { "\(source):\(id)" }
    var coverURL: URL? { URL(string: coverUrl) }

    init(
        id: String,
        source: String,
        title: String,
        artist: String = "",
        coverUrl: String = "",
        pages: Int = 0,
        language: String = "en",
        tags: [String] = []
    ) {
        self.id = id
        self.source = source
        self.title = title
        self.artist = artist
        self.coverUrl = coverUrl
        self.pages = pages
        self.language = language
        self.tags = tags
    }

    enum CodingKeys: String, CodingKey {
        case id, source, title, artist, coverUrl, pages, language, tags
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? ""
        source = (try? c.decode(String.self, forKey: .source)) ?? "nhentai"
        title = (try? c.decode(String.self, forKey: .title)) ?? "Untitled"
        artist = (try? c.decode(String.self, forKey: .artist)) ?? ""
        coverUrl = (try? c.decode(String.self, forKey: .coverUrl)) ?? ""
        pages = (try? c.decode(Int.self, forKey: .pages)) ?? 0
        language = (try? c.decode(String.self, forKey: .language)) ?? "en"
        tags = (try? c.decode([String].self, forKey: .tags)) ?? []
    }
}

struct ArtGalleryDetail: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let source: String
    let title: String
    let artist: String
    let coverUrl: String
    let pagesCount: Int
    let language: String
    let tags: [String]
    let pageUrls: [String]

    var compositeKey: String { "\(source):\(id)" }
    var coverURL: URL? { URL(string: coverUrl) }
    var parsedPageURLs: [URL] { pageUrls.compactMap(URL.init(string:)) }

    var asItem: ArtGalleryItem {
        ArtGalleryItem(
            id: id,
            source: source,
            title: title,
            artist: artist,
            coverUrl: coverUrl,
            pages: max(pagesCount, pageUrls.count),
            language: language,
            tags: tags
        )
    }

    enum CodingKeys: String, CodingKey {
        case id, source, title, artist, coverUrl, pagesCount, language, tags, pageUrls
    }

    init(
        id: String,
        source: String,
        title: String,
        artist: String,
        coverUrl: String,
        pagesCount: Int,
        language: String,
        tags: [String],
        pageUrls: [String]
    ) {
        self.id = id
        self.source = source
        self.title = title
        self.artist = artist
        self.coverUrl = coverUrl
        self.pagesCount = pagesCount
        self.language = language
        self.tags = tags
        self.pageUrls = pageUrls
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? ""
        source = (try? c.decode(String.self, forKey: .source)) ?? "nhentai"
        title = (try? c.decode(String.self, forKey: .title)) ?? "Untitled"
        artist = (try? c.decode(String.self, forKey: .artist)) ?? ""
        coverUrl = (try? c.decode(String.self, forKey: .coverUrl)) ?? ""
        let urls = (try? c.decode([String].self, forKey: .pageUrls)) ?? []
        pageUrls = urls
        pagesCount = (try? c.decode(Int.self, forKey: .pagesCount)) ?? urls.count
        language = (try? c.decode(String.self, forKey: .language)) ?? "en"
        tags = (try? c.decode([String].self, forKey: .tags)) ?? []
    }
}

struct ArtSearchGroup: Codable, Identifiable, Hashable, Sendable {
    let source: String
    let name: String
    let badge: String
    let accentHex: String
    let items: [ArtGalleryItem]

    var id: String { source }
}

struct ArtHistoryEntry: Codable, Identifiable, Hashable, Sendable {
    let id: String // compositeKey
    let item: ArtGalleryItem
    var lastPage: Int // 1-indexed
    var totalPages: Int
    var updatedAt: TimeInterval
}

// MARK: - Art Store (Persisted in UserDefaults JSON)

@MainActor
final class ArtStore: ObservableObject {
    static let shared = ArtStore()

    private struct PersistedState: Codable, Sendable {
        var library: [ArtGalleryItem] = []
        var history: [ArtHistoryEntry] = []
        var disabledSources: [String] = []
        var readerMode: ArtReaderMode = .vertical
        var preferredLang: ArtLanguageOption = .all
    }

    private static let storageKey = "feedfap.art.reader.state.v1"

    @Published var sources: [ArtSourceInfo] = ArtSourceInfo.defaults
    @Published var library: [ArtGalleryItem] = [] { didSet { persist() } }
    @Published var history: [ArtHistoryEntry] = [] { didSet { persist() } }
    @Published var disabledSources: Set<String> = [] { didSet { persist() } }
    @Published var readerMode: ArtReaderMode = .vertical { didSet { persist() } }
    @Published var preferredLang: ArtLanguageOption = .all { didSet { persist() } }

    private var isHydrating = false

    private init() {
        hydrate()
    }

    var enabledSources: [ArtSourceInfo] {
        sources.filter { !disabledSources.contains($0.id) }
    }

    func sourceMeta(for sourceId: String) -> ArtSourceInfo {
        sources.first { $0.id.caseInsensitiveCompare(sourceId) == .orderedSame }
            ?? ArtSourceInfo.defaults.first { $0.id.caseInsensitiveCompare(sourceId) == .orderedSame }
            ?? ArtSourceInfo(id: sourceId, name: sourceId.capitalized, version: "v1", languages: ["All"], rating: "18+", accentHex: "#E11D48", badge: String(sourceId.prefix(2)).uppercased(), subtitle: "Doujinshi")
    }

    func refreshSources() async {
        let fetched = await ArtAPI.fetchSources()
        if !fetched.isEmpty {
            sources = fetched
        }
    }

    func isBookmarked(_ item: ArtGalleryItem) -> Bool {
        library.contains { $0.compositeKey == item.compositeKey }
    }

    func toggleBookmark(_ item: ArtGalleryItem) {
        if let idx = library.firstIndex(where: { $0.compositeKey == item.compositeKey }) {
            library.remove(at: idx)
        } else {
            library.insert(item, at: 0)
        }
    }

    func historyEntry(for compositeKey: String) -> ArtHistoryEntry? {
        history.first { $0.id == compositeKey }
    }

    func recordHistory(item: ArtGalleryItem, page: Int, totalPages: Int) {
        let key = item.compositeKey
        let entry = ArtHistoryEntry(
            id: key,
            item: item,
            lastPage: max(1, page),
            totalPages: max(totalPages, item.pages),
            updatedAt: Date().timeIntervalSince1970
        )
        history.removeAll { $0.id == key }
        history.insert(entry, at: 0)
        if history.count > 200 {
            history = Array(history.prefix(200))
        }
    }

    func removeHistory(id: String) {
        history.removeAll { $0.id == id }
    }

    func clearHistory() {
        history.removeAll()
    }

    func isSourceEnabled(_ sourceId: String) -> Bool {
        !disabledSources.contains(sourceId)
    }

    func setSourceEnabled(_ sourceId: String, enabled: Bool) {
        if enabled {
            disabledSources.remove(sourceId)
        } else {
            disabledSources.insert(sourceId)
        }
    }

    private func hydrate() {
        isHydrating = true
        defer { isHydrating = false }
        guard let data = UserDefaults.standard.data(forKey: Self.storageKey),
              let state = try? JSONDecoder().decode(PersistedState.self, from: data) else {
            return
        }
        library = state.library
        history = state.history
        disabledSources = Set(state.disabledSources)
        readerMode = state.readerMode
        preferredLang = state.preferredLang
    }

    private func persist() {
        guard !isHydrating else { return }
        let state = PersistedState(
            library: library,
            history: history,
            disabledSources: Array(disabledSources),
            readerMode: readerMode,
            preferredLang: preferredLang
        )
        if let data = try? JSONEncoder().encode(state) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }
}

// MARK: - Art API (VPS /v1/art/* Endpoints)

enum ArtAPI {
    private struct SourcesResponse: Codable, Sendable {
        let ok: Bool?
        let sources: [ArtSourceInfo]?
    }

    private struct BrowseResponse: Codable, Sendable {
        let ok: Bool?
        let items: [ArtGalleryItem]?
        let nextPage: Int?
    }

    private struct SearchResponse: Codable, Sendable {
        let ok: Bool?
        let groups: [ArtSearchGroup]?
    }

    private static let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 16
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: cfg)
    }()

    static func fetchSources() async -> [ArtSourceInfo] {
        guard let url = URL(string: "\(LicenseManager.defaultServerURL)/v1/art/sources") else {
            return ArtSourceInfo.defaults
        }
        do {
            let (data, resp) = try await session.data(from: url)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { return ArtSourceInfo.defaults }
            let decoded = try JSONDecoder().decode(SourcesResponse.self, from: data)
            if let list = decoded.sources, !list.isEmpty {
                return list
            }
        } catch {}
        return ArtSourceInfo.defaults
    }

    static func browse(
        source: String,
        sort: ArtSortOption = .latest,
        page: Int = 1,
        lang: ArtLanguageOption = .all,
        query: String = ""
    ) async -> (items: [ArtGalleryItem], nextPage: Int?) {
        guard var comps = URLComponents(string: "\(LicenseManager.defaultServerURL)/v1/art/browse") else {
            return ([], nil)
        }
        var items: [URLQueryItem] = [
            URLQueryItem(name: "source", value: source),
            URLQueryItem(name: "sort", value: sort.rawValue),
            URLQueryItem(name: "page", value: "\(max(1, page))"),
            URLQueryItem(name: "lang", value: lang.rawValue)
        ]
        let cleanQ = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanQ.isEmpty {
            items.append(URLQueryItem(name: "q", value: cleanQ))
        }
        comps.queryItems = items
        guard let url = comps.url else { return ([], nil) }
        do {
            let (data, resp) = try await session.data(from: url)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { return ([], nil) }
            let decoded = try JSONDecoder().decode(BrowseResponse.self, from: data)
            return (decoded.items ?? [], decoded.nextPage)
        } catch {
            return ([], nil)
        }
    }

    static func search(
        query: String,
        sources: [String],
        lang: ArtLanguageOption = .all
    ) async -> [ArtSearchGroup] {
        guard var comps = URLComponents(string: "\(LicenseManager.defaultServerURL)/v1/art/search") else {
            return []
        }
        var qItems: [URLQueryItem] = [
            URLQueryItem(name: "q", value: query.trimmingCharacters(in: .whitespacesAndNewlines)),
            URLQueryItem(name: "lang", value: lang.rawValue)
        ]
        if !sources.isEmpty {
            qItems.append(URLQueryItem(name: "sources", value: sources.joined(separator: ",")))
        }
        comps.queryItems = qItems
        guard let url = comps.url else { return [] }
        do {
            let (data, resp) = try await session.data(from: url)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { return [] }
            let decoded = try JSONDecoder().decode(SearchResponse.self, from: data)
            return decoded.groups ?? []
        } catch {
            return []
        }
    }

    static func fetchDetail(source: String, id: String) async -> ArtGalleryDetail? {
        guard var comps = URLComponents(string: "\(LicenseManager.defaultServerURL)/v1/art/detail") else {
            return nil
        }
        comps.queryItems = [
            URLQueryItem(name: "source", value: source),
            URLQueryItem(name: "id", value: id)
        ]
        guard let url = comps.url else { return nil }
        do {
            let (data, resp) = try await session.data(from: url)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            let decoded = try JSONDecoder().decode(ArtGalleryDetail.self, from: data)
            return decoded.id.isEmpty ? nil : decoded
        } catch {
            return nil
        }
    }
}

// MARK: - Navigation & Shared Visual Components

private enum ArtTab: String, CaseIterable, Identifiable, Sendable {
    case library
    case browse
    case history
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .library: return "Library"
        case .browse: return "Home"
        case .history: return "History"
        case .settings: return "Settings"
        }
    }

    var icon: String {
        switch self {
        case .library: return "books.vertical"
        case .browse: return "house"
        case .history: return "clock"
        case .settings: return "gearshape"
        }
    }

    var activeIcon: String {
        switch self {
        case .library: return "books.vertical.fill"
        case .browse: return "house.fill"
        case .history: return "clock.fill"
        case .settings: return "gearshape.fill"
        }
    }
}

private enum ArtRoute: Hashable, Sendable {
    case sourceBrowse(sourceId: String, initialQuery: String)
    case detail(ArtGalleryItem)
    case globalSearch(initialQuery: String)
}

private struct ArtReaderLaunch: Identifiable, Hashable, Sendable {
    let id = UUID()
    let detail: ArtGalleryDetail
    let startPage: Int // 1-indexed
}

private struct ArtCoverImage: View {
    let urlString: String
    var aspectRatio: CGFloat = 0.70
    var cornerRadius: CGFloat = 10

    var body: some View {
        Color.white.opacity(0.05)
            .aspectRatio(aspectRatio, contentMode: .fit)
            .overlay(
                RemoteImageView(
                    url: URL(string: urlString),
                    fill: true,
                    showSpinnerOnLoad: false,
                    maxPixelSize: 640,
                    staticOnly: true
                )
            )
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(Color.white.opacity(0.09), lineWidth: 0.6)
            )
    }
}

private struct ArtSourceBadgeIcon: View {
    let source: ArtSourceInfo
    var size: CGFloat = 44

    var body: some View {
        let assetName = "art_\(source.id.lowercased())"
        let base = Theme.color(forHex: source.accentHex)
        Group {
            if UIImage(named: assetName) != nil {
                Image(assetName)
                    .resizable()
                    .scaledToFill()
            } else if let rawIcon = source.iconUrl, !rawIcon.isEmpty, let url = URL(string: rawIcon) {
                ZStack {
                    base.opacity(0.22)
                    RemoteImageView(
                        url: url,
                        fill: true,
                        showSpinnerOnLoad: false,
                        maxPixelSize: 256,
                        staticOnly: true
                    )
                }
            } else {
                ZStack {
                    LinearGradient(
                        colors: [base.opacity(0.95), base.opacity(0.65)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    Text(source.badge)
                        .font(.system(size: size * 0.34, weight: .black, design: .rounded))
                        .foregroundStyle(.white)
                        .minimumScaleFactor(0.6)
                        .lineLimit(1)
                        .padding(.horizontal, 4)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.white.opacity(0.16), lineWidth: 0.7)
        )
    }
}

private struct ArtGalleryCoverCard: View {
    let item: ArtGalleryItem

    @ObservedObject private var artStore = ArtStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.white.opacity(0.05)
                .aspectRatio(0.70, contentMode: .fit)
                .overlay(
                    RemoteImageView(
                        url: URL(string: item.coverUrl),
                        fill: true,
                        showSpinnerOnLoad: false,
                        maxPixelSize: 640,
                        staticOnly: true
                    )
                )
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.white.opacity(0.09), lineWidth: 0.6)
                )
                .overlay(alignment: .topTrailing) {
                    if artStore.isBookmarked(item) {
                        Image(systemName: "bookmark.fill")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(5)
                            .background(Theme.accent.opacity(0.92), in: Circle())
                            .padding(6)
                    }
                }

            Text(item.title)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.94))
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, minHeight: 32, maxHeight: 32, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
    }
}

// MARK: - Root View (`ArtReaderRootView`)

struct ArtReaderRootView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var artStore = ArtStore.shared
    @State private var selectedTab: ArtTab = .browse
    @State private var path: [ArtRoute] = []
    @State private var activeReader: ArtReaderLaunch?

    private let bg = Color(red: 0.05, green: 0.05, blue: 0.06)

    var body: some View {
        NavigationStack(path: $path) {
            ZStack(alignment: .bottom) {
                bg.ignoresSafeArea()

                Group {
                    switch selectedTab {
                    case .library:
                        ArtLibraryView(
                            onBackToFeed: { dismiss() },
                            onOpenDetail: { path.append(.detail($0)) },
                            onGoBrowse: { selectedTab = .browse }
                        )
                    case .browse:
                        ArtBrowseView(
                            onBackToFeed: { dismiss() },
                            onOpenSource: { srcId in
                                path.append(.sourceBrowse(sourceId: srcId, initialQuery: ""))
                            }
                        )
                    case .history:
                        ArtHistoryView(
                            onBackToFeed: { dismiss() },
                            onOpenDetail: { path.append(.detail($0)) },
                            onResumeEntry: { entry in
                                Task {
                                    if let detail = await ArtAPI.fetchDetail(source: entry.item.source, id: entry.item.id),
                                       !detail.pageUrls.isEmpty {
                                        activeReader = ArtReaderLaunch(detail: detail, startPage: entry.lastPage)
                                    } else {
                                        path.append(.detail(entry.item))
                                    }
                                }
                            }
                        )
                    case .settings:
                        ArtSettingsView(onBackToFeed: { dismiss() })
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                // Sleek Aidoku-style Floating Bottom Dock + Separate Circular Search Orb
                artFloatingDock
                    .padding(.horizontal, 18)
                    .padding(.bottom, 10)
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: ArtRoute.self) { route in
                switch route {
                case .sourceBrowse(let sourceId, let initialQuery):
                    ArtSourceBrowseView(
                        sourceId: sourceId,
                        initialQuery: initialQuery,
                        onOpenDetail: { path.append(.detail($0)) }
                    )
                case .detail(let item):
                    ArtGalleryDetailView(
                        item: item,
                        onTapTag: { tag in
                            path.append(.globalSearch(initialQuery: tag))
                        },
                        onTapSource: { srcId in
                            path.append(.sourceBrowse(sourceId: srcId, initialQuery: ""))
                        },
                        onStartReading: { detail, startPage in
                            activeReader = ArtReaderLaunch(detail: detail, startPage: startPage)
                        }
                    )
                case .globalSearch(let initialQuery):
                    ArtGlobalSearchView(
                        initialQuery: initialQuery,
                        onOpenDetail: { path.append(.detail($0)) },
                        onOpenSourceMore: { srcId, query in
                            path.append(.sourceBrowse(sourceId: srcId, initialQuery: query))
                        }
                    )
                }
            }
        }
        .preferredColorScheme(.dark)
        .task {
            await artStore.refreshSources()
        }
        .fullScreenCover(item: $activeReader) { launch in
            ArtGalleryReaderView(detail: launch.detail, initialPage: launch.startPage)
        }
    }

    private var artFloatingDock: some View {
        HStack(spacing: 10) {
            HStack(spacing: 2) {
                ForEach(ArtTab.allCases) { tab in
                    let active = selectedTab == tab
                    Button {
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.84)) {
                            selectedTab = tab
                        }
                    } label: {
                        VStack(spacing: 2.5) {
                            Image(systemName: active ? tab.activeIcon : tab.icon)
                                .font(.system(size: 16, weight: active ? .semibold : .regular))
                            Text(tab.title)
                                .font(.system(size: 9.5, weight: active ? .semibold : .medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(active ? Theme.accentBright : .white.opacity(0.68))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6.5)
                        .padding(.horizontal, 4)
                        .background(
                            Capsule()
                                .fill(active ? Theme.accent.opacity(0.18) : Color.clear)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(
                Capsule()
                    .fill(Color.black.opacity(0.32))
                    .allowsHitTesting(false)
            )
            .overlay(
                Capsule()
                    .stroke(Color.white.opacity(0.16), lineWidth: 0.8)
            )
            .shadow(color: .black.opacity(0.45), radius: 14, y: 6)

            Button {
                path.append(.globalSearch(initialQuery: ""))
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 48, height: 48)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(
                        Circle()
                            .fill(Color.black.opacity(0.28))
                            .allowsHitTesting(false)
                    )
                    .overlay(
                        Circle()
                            .stroke(Color.white.opacity(0.18), lineWidth: 0.8)
                    )
                    .shadow(color: .black.opacity(0.45), radius: 14, y: 6)
            }
            .buttonStyle(ScalePressButtonStyle())
        }
    }
}

// MARK: - Top Header Helper (`← Feed` + Title)

private struct ArtRootHeader: View {
    let title: String
    var subtitle: String? = nil
    let onBackToFeed: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button(action: onBackToFeed) {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 12, weight: .bold))
                        Text("Feed")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .foregroundStyle(.white.opacity(0.88))
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.09), in: Capsule())
                    .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 0.7))
                }
                .buttonStyle(ScalePressButtonStyle())

                Spacer()
            }

            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.system(size: 30, weight: .bold))
                    .foregroundStyle(.white)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white.opacity(0.48))
                        .padding(.leading, 4)
                }
                Spacer()
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 8)
        .padding(.bottom, 6)
    }
}

// MARK: - 1. Library Tab

private struct ArtLibraryView: View {
    let onBackToFeed: () -> Void
    let onOpenDetail: (ArtGalleryItem) -> Void
    let onGoBrowse: () -> Void

    @ObservedObject private var artStore = ArtStore.shared
    @State private var filterText = ""

    private var filtered: [ArtGalleryItem] {
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return artStore.library }
        return artStore.library.filter {
            $0.title.localizedCaseInsensitiveContains(q)
                || $0.artist.localizedCaseInsensitiveContains(q)
                || $0.tags.contains(where: { $0.localizedCaseInsensitiveContains(q) })
        }
    }

    private let columns = [
        GridItem(.flexible(), spacing: 11),
        GridItem(.flexible(), spacing: 11),
        GridItem(.flexible(), spacing: 11)
    ]

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                ArtRootHeader(
                    title: "Library",
                    subtitle: artStore.library.isEmpty ? nil : "\(artStore.library.count)",
                    onBackToFeed: onBackToFeed
                )

                if !artStore.library.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.white.opacity(0.45))
                        TextField("Filter library...", text: $filterText)
                            .font(.system(size: 14.5))
                            .foregroundStyle(.white)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                        if !filterText.isEmpty {
                            Button { filterText = "" } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.white.opacity(0.45))
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 38)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .padding(.horizontal, 18)

                    LazyVGrid(columns: columns, spacing: 14) {
                        ForEach(filtered) { item in
                            Button {
                                onOpenDetail(item)
                            } label: {
                                ArtGalleryCoverCard(item: item)
                            }
                            .buttonStyle(ScalePressButtonStyle())
                        }
                    }
                    .padding(.horizontal, 18)
                } else {
                    VStack(spacing: 14) {
                        Image(systemName: "books.vertical")
                            .font(.system(size: 40, weight: .light))
                            .foregroundStyle(.white.opacity(0.35))
                        Text("Your Library is Empty")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(.white)
                        Text("Bookmark any gallery while browsing to keep it here for quick reading.")
                            .font(.system(size: 13.5))
                            .foregroundStyle(.white.opacity(0.55))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 36)
                        Button(action: onGoBrowse) {
                            Text("Browse Sources")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 20)
                                .padding(.vertical, 10)
                                .background(Theme.accent, in: Capsule())
                        }
                        .buttonStyle(ScalePressButtonStyle())
                        .padding(.top, 4)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 96)
                }
            }
            .padding(.bottom, 100)
        }
    }
}

// MARK: - 2. Browse Tab (Aidoku-style Source List)

private struct ArtBrowseView: View {
    let onBackToFeed: () -> Void
    let onOpenSource: (String) -> Void

    @ObservedObject private var artStore = ArtStore.shared

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                ArtRootHeader(
                    title: "Home",
                    subtitle: "\(artStore.enabledSources.count) Sources",
                    onBackToFeed: onBackToFeed
                )

                Text("INSTALLED SOURCES")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .tracking(1.1)
                    .foregroundStyle(.white.opacity(0.45))
                    .padding(.horizontal, 18)
                    .padding(.top, 4)

                VStack(spacing: 0) {
                    ForEach(Array(artStore.enabledSources.enumerated()), id: \.element.id) { idx, src in
                        Button {
                            onOpenSource(src.id)
                        } label: {
                            HStack(spacing: 13) {
                                ArtSourceBadgeIcon(source: src, size: 46)

                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text(src.name)
                                            .font(.system(size: 16.5, weight: .bold))
                                            .foregroundStyle(.white)

                                        Text(src.version)
                                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                            .foregroundStyle(.white.opacity(0.55))
                                    }

                                    Text(src.subtitle)
                                        .font(.system(size: 13))
                                        .foregroundStyle(.white.opacity(0.55))
                                        .lineLimit(1)
                                }

                                Spacer()

                                Image(systemName: "chevron.right")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.32))
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if idx + 1 < artStore.enabledSources.count {
                            Divider()
                                .overlay(Color.white.opacity(0.08))
                                .padding(.leading, 72)
                        }
                    }
                }
                .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(Color.white.opacity(0.09), lineWidth: 0.7)
                )
                .padding(.horizontal, 18)

                if artStore.enabledSources.isEmpty {
                    Text("All sources are disabled in Settings. Enable at least one source to browse.")
                        .font(.system(size: 13.5))
                        .foregroundStyle(.white.opacity(0.55))
                        .padding(.horizontal, 22)
                        .padding(.top, 12)
                }
            }
            .padding(.bottom, 100)
        }
    }
}

// MARK: - Source Paginated 3-Column Grid (`ArtSourceBrowseView`)

private struct ArtSourceBrowseView: View {
    let sourceId: String
    let initialQuery: String
    let onOpenDetail: (ArtGalleryItem) -> Void

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var artStore = ArtStore.shared

    @State private var sort: ArtSortOption = .latest
    @State private var lang: ArtLanguageOption = .all
    @State private var query: String = ""
    @State private var items: [ArtGalleryItem] = []
    @State private var page: Int = 1
    @State private var nextPage: Int? = 1
    @State private var isLoading = false
    @State private var didInit = false
    @State private var searchTask: Task<Void, Never>?
    @State private var searchNonce: Int = 0

    private let columns = [
        GridItem(.flexible(), spacing: 11),
        GridItem(.flexible(), spacing: 11),
        GridItem(.flexible(), spacing: 11)
    ]

    private var meta: ArtSourceInfo { artStore.sourceMeta(for: sourceId) }

    var body: some View {
        ZStack {
            Color(red: 0.05, green: 0.05, blue: 0.06).ignoresSafeArea()

            VStack(spacing: 10) {
                // Top Bar
                HStack(spacing: 10) {
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .background(Color.white.opacity(0.09), in: Circle())
                    }
                    .buttonStyle(ScalePressButtonStyle())

                    ArtSourceBadgeIcon(source: meta, size: 30)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(meta.name)
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(.white)
                        Text(meta.subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.5))
                    }

                    Spacer()

                    Menu {
                        ForEach(ArtLanguageOption.allCases) { opt in
                            Button {
                                lang = opt
                                reload()
                            } label: {
                                if lang == opt {
                                    Label(opt.title, systemImage: "checkmark")
                                } else {
                                    Text(opt.title)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "globe")
                                .font(.system(size: 12, weight: .semibold))
                            Text(lang.title)
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .foregroundStyle(.white.opacity(0.88))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.white.opacity(0.09), in: Capsule())
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)

                // Search + Sort Row
                HStack(spacing: 8) {
                    HStack(spacing: 7) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.45))
                        TextField("Search \(meta.name)...", text: $query)
                            .font(.system(size: 14))
                            .foregroundStyle(.white)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .submitLabel(.search)
                            .onSubmit { reload() }
                        if !query.isEmpty {
                            Button {
                                query = ""
                                reload()
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.white.opacity(0.45))
                            }
                        }
                    }
                    .padding(.horizontal, 11)
                    .frame(height: 36)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                    HStack(spacing: 2) {
                        ForEach(ArtSortOption.allCases) { opt in
                            let active = sort == opt
                            Button {
                                if sort != opt {
                                    sort = opt
                                    reload()
                                }
                            } label: {
                                Text(opt.title)
                                    .font(.system(size: 12, weight: active ? .bold : .medium))
                                    .foregroundStyle(active ? .white : .white.opacity(0.55))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .background(active ? Theme.accent.opacity(0.85) : Color.clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(2)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .padding(.horizontal, 16)

                ScrollView(.vertical, showsIndicators: false) {
                    if items.isEmpty && isLoading {
                        ProgressView()
                            .tint(Theme.accentBright)
                            .padding(.top, 90)
                    } else if items.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "doc.text.magnifyingglass")
                                .font(.system(size: 32, weight: .light))
                                .foregroundStyle(.white.opacity(0.35))
                            Text("No galleries found")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.7))
                            Button("Retry") { reload() }
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(Theme.accentBright)
                        }
                        .padding(.top, 90)
                    } else {
                        LazyVGrid(columns: columns, spacing: 14) {
                            ForEach(items) { item in
                                Button {
                                    onOpenDetail(item)
                                } label: {
                                    ArtGalleryCoverCard(item: item)
                                }
                                .buttonStyle(ScalePressButtonStyle())
                                .onAppear {
                                    if item.id == items.last?.id, nextPage != nil, !isLoading {
                                        loadMore()
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 4)

                        if isLoading {
                            ProgressView()
                                .tint(Theme.accentBright)
                                .padding(.vertical, 20)
                        }
                    }
                }
                .refreshable {
                    searchTask?.cancel()
                    searchNonce += 1
                    let nonce = searchNonce
                    page = 1
                    nextPage = 1
                    isLoading = false
                    await fetchPage(reset: true, nonce: nonce)
                }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .onAppear {
            if !didInit {
                didInit = true
                lang = artStore.preferredLang
                query = initialQuery
                reload()
            }
        }
        .onDisappear {
            searchTask?.cancel()
        }
    }

    private func reload() {
        searchTask?.cancel()
        searchNonce += 1
        let nonce = searchNonce
        page = 1
        nextPage = 1
        items = []
        isLoading = false
        searchTask = Task {
            await fetchPage(reset: true, nonce: nonce)
        }
    }

    private func loadMore() {
        guard !isLoading, nextPage != nil else { return }
        let nonce = searchNonce
        searchTask = Task {
            await fetchPage(reset: false, nonce: nonce)
        }
    }

    private func fetchPage(reset: Bool, nonce: Int) async {
        if !reset && isLoading { return }
        let targetPage: Int
        if reset {
            targetPage = 1
        } else if let np = nextPage {
            targetPage = np
        } else {
            return
        }
        isLoading = true
        let activeQuery = query
        let activeSort = sort
        let activeLang = lang
        let res = await ArtAPI.browse(
            source: sourceId,
            sort: activeSort,
            page: targetPage,
            lang: activeLang,
            query: activeQuery
        )
        guard !Task.isCancelled, nonce == searchNonce else { return }
        if reset {
            items = res.items
        } else {
            let existing = Set(items.map(\.compositeKey))
            let fresh = res.items.filter { !existing.contains($0.compositeKey) }
            items.append(contentsOf: fresh)
        }
        page = targetPage
        nextPage = res.nextPage
        isLoading = false
    }
}

// MARK: - 3. Global Search View (Search Orb)

private struct ArtGlobalSearchView: View {
    let initialQuery: String
    let onOpenDetail: (ArtGalleryItem) -> Void
    let onOpenSourceMore: (String, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var artStore = ArtStore.shared

    @State private var query = ""
    @State private var selectedLang: ArtLanguageOption = .all
    @State private var selectedSources: Set<String> = []
    @State private var groups: [ArtSearchGroup] = []
    @State private var isSearching = false
    @State private var hasSearched = false
    @State private var didInit = false
    @State private var searchTask: Task<Void, Never>?
    @State private var searchNonce: Int = 0

    var body: some View {
        ZStack {
            Color(red: 0.05, green: 0.05, blue: 0.06).ignoresSafeArea()

            VStack(spacing: 12) {
                // Top Search Bar
                HStack(spacing: 10) {
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .background(Color.white.opacity(0.09), in: Circle())
                    }
                    .buttonStyle(ScalePressButtonStyle())

                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.45))
                        TextField("Search tags, artists, titles...", text: $query)
                            .font(.system(size: 15))
                            .foregroundStyle(.white)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .submitLabel(.search)
                            .onSubmit { runSearch() }
                        if !query.isEmpty {
                            Button {
                                searchTask?.cancel()
                                searchNonce += 1
                                query = ""
                                groups = []
                                isSearching = false
                                hasSearched = false
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.white.opacity(0.45))
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 40)
                    .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)

                // Filter Pills Row (`Languages` & `Sources`)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        Menu {
                            ForEach(ArtLanguageOption.allCases) { opt in
                                Button {
                                    selectedLang = opt
                                    if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { runSearch() }
                                } label: {
                                    if selectedLang == opt {
                                        Label(opt.title, systemImage: "checkmark")
                                    } else {
                                        Text(opt.title)
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "globe")
                                    .font(.system(size: 11.5, weight: .semibold))
                                Text("Language: \(selectedLang.title)")
                                    .font(.system(size: 12.5, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(Color.white.opacity(0.10), in: Capsule())
                        }

                        Menu {
                            Button {
                                selectedSources = Set(artStore.enabledSources.map(\.id))
                                if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { runSearch() }
                            } label: {
                                Text("All Enabled Sources")
                            }
                            Divider()
                            ForEach(artStore.enabledSources) { src in
                                Button {
                                    if selectedSources.contains(src.id) {
                                        if selectedSources.count > 1 { selectedSources.remove(src.id) }
                                    } else {
                                        selectedSources.insert(src.id)
                                    }
                                    if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { runSearch() }
                                } label: {
                                    if selectedSources.contains(src.id) {
                                        Label(src.name, systemImage: "checkmark")
                                    } else {
                                        Text(src.name)
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "square.stack.3d.up")
                                    .font(.system(size: 11.5, weight: .semibold))
                                Text("Sources (\(selectedSources.count))")
                                    .font(.system(size: 12.5, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(Color.white.opacity(0.10), in: Capsule())
                        }
                    }
                    .padding(.horizontal, 16)
                }

                // Results Grouped by Source (Horizontal Carousels + View More >)
                ScrollView(.vertical, showsIndicators: false) {
                    if isSearching {
                        VStack(spacing: 12) {
                            ProgressView().tint(Theme.accentBright)
                            Text("Searching across \(selectedSources.count) sources...")
                                .font(.system(size: 13))
                                .foregroundStyle(.white.opacity(0.55))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 90)
                    } else if !groups.isEmpty {
                        VStack(alignment: .leading, spacing: 22) {
                            ForEach(groups) { group in
                                VStack(alignment: .leading, spacing: 10) {
                                    HStack {
                                        let meta = artStore.sourceMeta(for: group.source)
                                        ArtSourceBadgeIcon(source: meta, size: 24)
                                        Text(group.name)
                                            .font(.system(size: 16.5, weight: .bold))
                                            .foregroundStyle(.white)
                                        Spacer()
                                        Button {
                                            onOpenSourceMore(group.source, query)
                                        } label: {
                                            HStack(spacing: 3) {
                                                Text("View More")
                                                    .font(.system(size: 12.5, weight: .semibold))
                                                Image(systemName: "chevron.right")
                                                    .font(.system(size: 11, weight: .bold))
                                            }
                                            .foregroundStyle(Theme.accentBright)
                                        }
                                    }
                                    .padding(.horizontal, 16)

                                    ScrollView(.horizontal, showsIndicators: false) {
                                        HStack(spacing: 11) {
                                            ForEach(group.items) { item in
                                                Button {
                                                    onOpenDetail(item)
                                                } label: {
                                                    ArtGalleryCoverCard(item: item)
                                                        .frame(width: 112)
                                                }
                                                .buttonStyle(ScalePressButtonStyle())
                                            }
                                        }
                                        .padding(.horizontal, 16)
                                    }
                                }
                            }
                        }
                        .padding(.top, 6)
                        .padding(.bottom, 40)
                    } else if hasSearched {
                        VStack(spacing: 10) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 32, weight: .light))
                                .foregroundStyle(.white.opacity(0.3))
                            Text("No matches found")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.7))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 90)
                    } else {
                        VStack(spacing: 10) {
                            Image(systemName: "books.vertical")
                                .font(.system(size: 32, weight: .light))
                                .foregroundStyle(.white.opacity(0.3))
                            Text("Search Across All Art Sources")
                                .font(.system(size: 15.5, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.78))
                            Text("Enter a title, tag, or artist and press Search.")
                                .font(.system(size: 13))
                                .foregroundStyle(.white.opacity(0.45))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 90)
                    }
                }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .onAppear {
            if !didInit {
                didInit = true
                selectedLang = artStore.preferredLang
                selectedSources = Set(artStore.enabledSources.map(\.id))
                query = initialQuery
                if !initialQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    runSearch()
                }
            }
        }
        .onDisappear {
            searchTask?.cancel()
        }
    }

    private func runSearch() {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        searchTask?.cancel()
        searchNonce += 1
        let nonce = searchNonce
        let sourcesList = Array(selectedSources)
        let lang = selectedLang
        groups = []
        isSearching = true
        hasSearched = true
        searchTask = Task {
            let res = await ArtAPI.search(query: q, sources: sourcesList, lang: lang)
            guard !Task.isCancelled, nonce == searchNonce else { return }
            groups = res
            isSearching = false
        }
    }
}

// MARK: - 4. Gallery Detail View (Aidoku-style Hero + Tags + CTA + 1 Chapter)

private struct ArtTagFlowLayout: Layout {
    var spacing: CGFloat = 7

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var lineHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > 0 && currentX + size.width > maxWidth {
                currentX = 0
                currentY += lineHeight + spacing
                lineHeight = 0
            }
            currentX += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        return CGSize(width: maxWidth.isFinite ? maxWidth : currentX, height: currentY + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var currentX = bounds.minX
        var currentY = bounds.minY
        var lineHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > bounds.minX && currentX + size.width > bounds.maxX {
                currentX = bounds.minX
                currentY += lineHeight + spacing
                lineHeight = 0
            }
            subview.place(at: CGPoint(x: currentX, y: currentY), proposal: ProposedViewSize(size))
            currentX += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}

private struct ArtGalleryDetailView: View {
    let item: ArtGalleryItem
    let onTapTag: (String) -> Void
    let onTapSource: (String) -> Void
    let onStartReading: (ArtGalleryDetail, Int) -> Void

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var artStore = ArtStore.shared

    @State private var detail: ArtGalleryDetail?
    @State private var isLoading = true
    @State private var loadError = false
    @State private var showAllTags = false

    private var activeItem: ArtGalleryItem { detail?.asItem ?? item }
    private var meta: ArtSourceInfo { artStore.sourceMeta(for: activeItem.source) }
    private var history: ArtHistoryEntry? { artStore.historyEntry(for: activeItem.compositeKey) }
    private var isSaved: Bool { artStore.isBookmarked(activeItem) }

    var body: some View {
        ZStack {
            Color(red: 0.05, green: 0.05, blue: 0.06).ignoresSafeArea()

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    // Top Bar: Circular `<` Back + `...` Menu
                    HStack {
                        Button { dismiss() } label: {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 38, height: 38)
                                .background(Color.white.opacity(0.10), in: Circle())
                        }
                        .buttonStyle(ScalePressButtonStyle())

                        Spacer()

                        Menu {
                            Button {
                                UIPasteboard.general.string = "#\(activeItem.id)"
                            } label: {
                                Label("Copy Gallery ID", systemImage: "doc.on.doc")
                            }
                            Button {
                                Task { await loadDetail() }
                            } label: {
                                Label("Refresh Metadata", systemImage: "arrow.clockwise")
                            }
                            Button {
                                onTapSource(activeItem.source)
                            } label: {
                                Label("Open \(meta.name)", systemImage: "globe")
                            }
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 38, height: 38)
                                .background(Color.white.opacity(0.10), in: Circle())
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)

                    // Hero: Left 115x165 Cover + Right Metadata & Action Buttons
                    HStack(alignment: .top, spacing: 15) {
                        ArtCoverImage(urlString: activeItem.coverUrl, aspectRatio: 115.0 / 165.0, cornerRadius: 12)
                            .frame(width: 115, height: 165)

                        VStack(alignment: .leading, spacing: 7) {
                            Text(activeItem.title)
                                .font(.system(size: 18, weight: .bold))
                                .foregroundStyle(.white)
                                .lineLimit(4)

                            if !activeItem.artist.isEmpty {
                                Text(activeItem.artist)
                                    .font(.system(size: 13.5, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.58))
                                    .lineLimit(1)
                            }

                            HStack(spacing: 6) {
                                Text("Completed")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.85))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3.5)
                                    .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                            .padding(.top, 2)

                            Spacer(minLength: 4)

                            // Rounded Square Action Buttons: Bookmark + Source
                            HStack(spacing: 9) {
                                Button {
                                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                    artStore.toggleBookmark(activeItem)
                                } label: {
                                    Image(systemName: isSaved ? "bookmark.fill" : "bookmark")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(isSaved ? .white : .white.opacity(0.85))
                                        .frame(width: 40, height: 36)
                                        .background(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .fill(isSaved ? Theme.accent : Color.white.opacity(0.10))
                                        )
                                }
                                .buttonStyle(ScalePressButtonStyle())

                                Button {
                                    onTapSource(activeItem.source)
                                } label: {
                                    HStack(spacing: 6) {
                                        ArtSourceBadgeIcon(source: meta, size: 18)
                                        Text(meta.name)
                                            .font(.system(size: 12.5, weight: .semibold))
                                    }
                                    .foregroundStyle(.white.opacity(0.88))
                                    .padding(.horizontal, 10)
                                    .frame(height: 36)
                                    .background(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill(Color.white.opacity(0.10))
                                    )
                                }
                                .buttonStyle(ScalePressButtonStyle())
                            }
                        }
                    }
                    .padding(.horizontal, 16)

                    // Metadata Block (`#id` + `Pages: N`)
                    HStack(spacing: 14) {
                        Text("#\(activeItem.id)")
                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.75))
                        Text("·")
                            .foregroundStyle(.white.opacity(0.35))
                        let pageTotal = detail?.pagesCount ?? activeItem.pages
                        Text(pageTotal > 0 ? "Pages: \(pageTotal)" : (isLoading ? "Loading pages..." : "Pages: —"))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.white.opacity(0.75))
                        if !activeItem.language.isEmpty {
                            Text("·")
                                .foregroundStyle(.white.opacity(0.35))
                            Text(activeItem.language.uppercased())
                                .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.65))
                        }
                    }
                    .padding(.horizontal, 16)

                    // Tags: First 5 inline + collapsible "All Tags (N)" dropdown when > 5
                    let tags = detail?.tags.isEmpty == false ? (detail?.tags ?? []) : activeItem.tags
                    if !tags.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 7) {
                                    ForEach(Array(tags.prefix(5)), id: \.self) { tag in
                                        Button {
                                            onTapTag(tag)
                                        } label: {
                                            Text(tag)
                                                .font(.system(size: 12.5, weight: .medium))
                                                .foregroundStyle(.white.opacity(0.86))
                                                .padding(.horizontal, 12)
                                                .padding(.vertical, 6.5)
                                                .background(Color.white.opacity(0.09), in: Capsule())
                                                .overlay(Capsule().stroke(Color.white.opacity(0.10), lineWidth: 0.6))
                                        }
                                        .buttonStyle(ScalePressButtonStyle())
                                    }
                                }
                                .padding(.horizontal, 16)
                            }

                            if tags.count > 5 {
                                Button {
                                    withAnimation(.spring(response: 0.25, dampingFraction: 0.86)) {
                                        showAllTags.toggle()
                                    }
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: "tag.fill")
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(.white.opacity(0.65))
                                        Text("All Tags (\(tags.count))")
                                            .font(.system(size: 12.5, weight: .semibold))
                                            .foregroundStyle(.white.opacity(0.86))
                                        Spacer()
                                        Image(systemName: "chevron.down")
                                            .font(.system(size: 11.5, weight: .bold))
                                            .foregroundStyle(.white.opacity(0.55))
                                            .rotationEffect(.degrees(showAllTags ? 180 : 0))
                                    }
                                    .padding(.horizontal, 13)
                                    .padding(.vertical, 9)
                                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                                            .stroke(Color.white.opacity(0.09), lineWidth: 0.6)
                                    )
                                }
                                .buttonStyle(.plain)
                                .padding(.horizontal, 16)

                                if showAllTags {
                                    ArtTagFlowLayout(spacing: 7) {
                                        ForEach(tags, id: \.self) { tag in
                                            Button {
                                                onTapTag(tag)
                                            } label: {
                                                Text(tag)
                                                    .font(.system(size: 12, weight: .medium))
                                                    .foregroundStyle(.white.opacity(0.88))
                                                    .padding(.horizontal, 11)
                                                    .padding(.vertical, 6)
                                                    .background(Color.white.opacity(0.09), in: Capsule())
                                                    .overlay(Capsule().stroke(Color.white.opacity(0.11), lineWidth: 0.6))
                                            }
                                            .buttonStyle(ScalePressButtonStyle())
                                        }
                                    }
                                    .padding(.horizontal, 16)
                                    .transition(.opacity.combined(with: .move(edge: .top)))
                                }
                            }
                        }
                    }

                    // Full-width Rounded Accent CTA Button
                    Button {
                        if let detail, !detail.pageUrls.isEmpty {
                            let start = history?.lastPage ?? 1
                            onStartReading(detail, start)
                        }
                    } label: {
                        HStack(spacing: 8) {
                            if isLoading {
                                ProgressView()
                                    .tint(.white)
                                    .controlSize(.small)
                                Text("Loading Gallery...")
                                    .font(.system(size: 15.5, weight: .bold))
                            } else if let history, history.lastPage > 1 {
                                Image(systemName: "book.fill")
                                    .font(.system(size: 14, weight: .bold))
                                Text("Continue Reading · Page \(history.lastPage)")
                                    .font(.system(size: 15.5, weight: .bold))
                            } else {
                                Image(systemName: "book.fill")
                                    .font(.system(size: 14, weight: .bold))
                                Text(loadError ? "Unable to Load Pages" : "Start Reading")
                                    .font(.system(size: 15.5, weight: .bold))
                            }
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .background(
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .fill(detail?.pageUrls.isEmpty == false ? Theme.accent : Color.white.opacity(0.14))
                        )
                    }
                    .disabled(detail?.pageUrls.isEmpty != false)
                    .buttonStyle(ScalePressButtonStyle())
                    .padding(.horizontal, 16)

                    // Clean `1 chapter` Section
                    VStack(alignment: .leading, spacing: 10) {
                        Text("1 chapter")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)

                        Button {
                            if let detail, !detail.pageUrls.isEmpty {
                                onStartReading(detail, history?.lastPage ?? 1)
                            }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("Chapter 1")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(.white)
                                    let pStr = history.map { "Page \($0.lastPage)" } ?? "Page 1"
                                    let total = detail?.pagesCount ?? activeItem.pages
                                    let countStr = total > 0 ? " of \(total)" : ""
                                    Text("\(pStr)\(countStr) · \(activeItem.language.uppercased())")
                                        .font(.system(size: 12.5))
                                        .foregroundStyle(.white.opacity(0.5))
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.35))
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .stroke(Color.white.opacity(0.08), lineWidth: 0.7)
                            )
                            .padding(.horizontal, 16)
                        }
                        .disabled(detail?.pageUrls.isEmpty != false)
                        .buttonStyle(.plain)
                    }
                }
                .padding(.bottom, 40)
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .task {
            await loadDetail()
        }
    }

    private func loadDetail() async {
        isLoading = true
        loadError = false
        let fetched = await ArtAPI.fetchDetail(source: item.source, id: item.id)
        if let fetched {
            detail = fetched
            if fetched.pageUrls.isEmpty {
                loadError = true
            }
        } else {
            loadError = true
        }
        isLoading = false
    }
}

// MARK: - 5. Flagship Reader View (Vertical Long-Strip + Horizontal Paged LTR/RTL + Zoom + Preload)

private struct ArtReaderPageView: View {
    let pageUrl: String
    let fitWidth: Bool

    @State private var retryKey: Int = 0
    @State private var failed: Bool = false
    @State private var zoomScale: CGFloat = 1.0
    @State private var lastZoomScale: CGFloat = 1.0

    var body: some View {
        Group {
            if fitWidth {
                Color.black
                    .aspectRatio(0.70, contentMode: .fit)
                    .overlay(pageImageContent)
                    .clipped()
            } else {
                pageImageContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .scaleEffect(zoomScale)
        .gesture(magnifyGesture)
        .highPriorityGesture(
            TapGesture(count: 2).onEnded {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                    zoomScale = zoomScale > 1.1 ? 1.0 : 2.0
                    lastZoomScale = zoomScale
                }
            }
        )
    }

    @ViewBuilder
    private var pageImageContent: some View {
        if failed {
            VStack(spacing: 10) {
                Image(systemName: "photo.badge.exclamationmark")
                    .font(.system(size: 26, weight: .light))
                    .foregroundStyle(.white.opacity(0.45))
                Button {
                    failed = false
                    retryKey += 1
                } label: {
                    Text("Tap to retry")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(Theme.accent.opacity(0.85), in: Capsule())
                }
                .buttonStyle(ScalePressButtonStyle())
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black)
        } else {
            RemoteImageView(
                url: URL(string: pageUrl),
                fill: false,
                showSpinnerOnLoad: true,
                maxPixelSize: 2200,
                staticOnly: true,
                onFailed: {
                    failed = true
                }
            )
            .id("\(pageUrl)_\(retryKey)")
        }
    }

    private var magnifyGesture: some Gesture {
        MagnificationGesture()
            .onChanged { value in
                let next = lastZoomScale * value
                zoomScale = min(max(next, 1.0), 4.0)
            }
            .onEnded { _ in
                if zoomScale < 1.05 {
                    withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                        zoomScale = 1.0
                    }
                }
                lastZoomScale = zoomScale
            }
    }
}

private struct ArtGalleryReaderView: View {
    let detail: ArtGalleryDetail
    let initialPage: Int // 1-indexed

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var artStore = ArtStore.shared

    @State private var mode: ArtReaderMode = .vertical
    @State private var currentPage: Int = 1 // 1-indexed
    @State private var scrollPageID: Int? = 1
    @State private var sliderValue: Double = 1
    @State private var showHUD = true
    @State private var didInit = false

    private var urls: [URL] { detail.parsedPageURLs }
    private var totalPages: Int { max(urls.count, 1) }

    /// Ordered (pageNumber 1-indexed, url) for current reading direction
    private var orderedPages: [(page: Int, url: URL)] {
        let base = urls.enumerated().map { (page: $0.offset + 1, url: $0.element) }
        return mode == .rtl ? base.reversed() : base
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if mode == .vertical {
                verticalReader
            } else {
                horizontalPagedReader
            }

            if showHUD {
                hudOverlay
                    .transition(.opacity)
            }
        }
        .statusBarHidden(!showHUD)
        .preferredColorScheme(.dark)
        .onAppear {
            if !didInit {
                didInit = true
                mode = artStore.readerMode
                let clamped = min(max(initialPage, 1), totalPages)
                currentPage = clamped
                scrollPageID = clamped
                sliderValue = Double(clamped)
                recordAndPreload(page: clamped)
            }
        }
        .onChange(of: currentPage) { _, newPage in
            sliderValue = Double(newPage)
            recordAndPreload(page: newPage)
        }
    }

    private var verticalReader: some View {
        ScrollView(.vertical, showsIndicators: false) {
            LazyVStack(spacing: 4) {
                ForEach(Array(urls.enumerated()), id: \.offset) { idx, pageURL in
                    let pageNum = idx + 1
                    ArtReaderPageView(pageUrl: pageURL.absoluteString, fitWidth: true)
                        .id(pageNum)
                        .onAppear {
                            if currentPage != pageNum {
                                currentPage = pageNum
                            }
                        }
                }
            }
            .scrollTargetLayout()
        }
        .scrollPosition(id: $scrollPageID)
        .onChange(of: scrollPageID) { _, newID in
            if let newID, newID != currentPage {
                currentPage = newID
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.easeInOut(duration: 0.18)) {
                showHUD.toggle()
            }
        }
    }

    private var horizontalPagedReader: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 0) {
                ForEach(orderedPages, id: \.page) { entry in
                    ArtReaderPageView(pageUrl: entry.url.absoluteString, fitWidth: false)
                        .containerRelativeFrame([.horizontal, .vertical])
                        .id(entry.page)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $scrollPageID)
        .onChange(of: scrollPageID) { _, newID in
            if let newID, newID != currentPage {
                currentPage = newID
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.easeInOut(duration: 0.18)) {
                showHUD.toggle()
            }
        }
    }

    private var hudOverlay: some View {
        VStack {
            // Top Minimal Dark HUD
            HStack(spacing: 12) {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(Color.white.opacity(0.12), in: Circle())
                }
                .buttonStyle(ScalePressButtonStyle())

                VStack(alignment: .leading, spacing: 1) {
                    Text(detail.title)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text("Page \(currentPage) of \(totalPages) · \(mode.shortTitle)")
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.65))
                }

                Spacer()

                Menu {
                    ForEach(ArtReaderMode.allCases) { m in
                        Button {
                            mode = m
                            artStore.readerMode = m
                            scrollPageID = currentPage
                        } label: {
                            if mode == m {
                                Label(m.title, systemImage: "checkmark")
                            } else {
                                Label(m.title, systemImage: m.icon)
                            }
                        }
                    }
                } label: {
                    Image(systemName: mode.icon)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(Color.white.opacity(0.12), in: Circle())
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(
                LinearGradient(
                    colors: [.black.opacity(0.86), .black.opacity(0.55), .clear],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea(edges: .top)
            )

            Spacer()

            // Bottom Page Slider HUD
            VStack(spacing: 8) {
                HStack {
                    Text("Page \(currentPage) / \(totalPages)")
                        .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                    Spacer()
                    Text(mode.title)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.6))
                }

                if totalPages > 1 {
                    Slider(
                        value: $sliderValue,
                        in: 1...Double(totalPages),
                        step: 1
                    ) { editing in
                        if !editing {
                            let target = min(max(Int(sliderValue.rounded()), 1), totalPages)
                            currentPage = target
                            scrollPageID = target
                        }
                    }
                    .tint(Theme.accentBright)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 16)
            .background(
                LinearGradient(
                    colors: [.clear, .black.opacity(0.68), .black.opacity(0.92)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea(edges: .bottom)
            )
        }
    }

    private func recordAndPreload(page: Int) {
        artStore.recordHistory(item: detail.asItem, page: page, totalPages: totalPages)
        let startIdx = min(page, urls.count)
        let endIdx = min(page + 3, urls.count)
        if startIdx < endIdx {
            let upcoming: [URL?] = (startIdx..<endIdx).map { urls[$0] }
            MediaImageLoader.shared.prefetch(urls: upcoming)
        }
    }
}

// MARK: - 6. History Tab (Grouped by Today / Yesterday / Earlier)

private struct ArtHistoryView: View {
    let onBackToFeed: () -> Void
    let onOpenDetail: (ArtGalleryItem) -> Void
    let onResumeEntry: (ArtHistoryEntry) -> Void

    @ObservedObject private var artStore = ArtStore.shared

    private static let timeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.timeStyle = .short
        df.dateStyle = .none
        return df
    }()

    private var groupedSections: [(title: String, entries: [ArtHistoryEntry])] {
        let cal = Calendar.current
        var today: [ArtHistoryEntry] = []
        var yesterday: [ArtHistoryEntry] = []
        var earlier: [ArtHistoryEntry] = []
        for entry in artStore.history {
            let d = Date(timeIntervalSince1970: entry.updatedAt)
            if cal.isDateInToday(d) {
                today.append(entry)
            } else if cal.isDateInYesterday(d) {
                yesterday.append(entry)
            } else {
                earlier.append(entry)
            }
        }
        var out: [(String, [ArtHistoryEntry])] = []
        if !today.isEmpty { out.append(("Today", today)) }
        if !yesterday.isEmpty { out.append(("Yesterday", yesterday)) }
        if !earlier.isEmpty { out.append(("Earlier", earlier)) }
        return out
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                ArtRootHeader(
                    title: "History",
                    subtitle: artStore.history.isEmpty ? nil : "\(artStore.history.count)",
                    onBackToFeed: onBackToFeed
                )

                if groupedSections.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "clock")
                            .font(.system(size: 40, weight: .light))
                            .foregroundStyle(.white.opacity(0.32))
                        Text("No Reading History Yet")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(.white)
                        Text("Galleries you read will automatically appear here with your last page.")
                            .font(.system(size: 13.5))
                            .foregroundStyle(.white.opacity(0.55))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 36)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 96)
                } else {
                    ForEach(groupedSections, id: \.title) { section in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(section.title.uppercased())
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .tracking(1.1)
                                .foregroundStyle(.white.opacity(0.45))
                                .padding(.horizontal, 18)

                            VStack(spacing: 0) {
                                ForEach(Array(section.entries.enumerated()), id: \.element.id) { idx, entry in
                                    HStack(spacing: 12) {
                                        Button {
                                            onOpenDetail(entry.item)
                                        } label: {
                                            ArtCoverImage(urlString: entry.item.coverUrl, aspectRatio: 0.72, cornerRadius: 8)
                                                .frame(width: 48, height: 66)
                                        }
                                        .buttonStyle(.plain)

                                        Button {
                                            onResumeEntry(entry)
                                        } label: {
                                            VStack(alignment: .leading, spacing: 4) {
                                                Text(entry.item.title)
                                                    .font(.system(size: 14.5, weight: .semibold))
                                                    .foregroundStyle(.white)
                                                    .lineLimit(2)
                                                    .multilineTextAlignment(.leading)

                                                let timeStr = Self.timeFormatter.string(from: Date(timeIntervalSince1970: entry.updatedAt))
                                                Text("Ch. 1 · Page \(entry.lastPage) · \(timeStr)")
                                                    .font(.system(size: 12, weight: .medium))
                                                    .foregroundStyle(.white.opacity(0.52))
                                            }
                                            Spacer(minLength: 4)
                                        }
                                        .buttonStyle(.plain)

                                        Button {
                                            artStore.removeHistory(id: entry.id)
                                        } label: {
                                            Image(systemName: "xmark")
                                                .font(.system(size: 11, weight: .bold))
                                                .foregroundStyle(.white.opacity(0.35))
                                                .frame(width: 28, height: 28)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 10)

                                    if idx + 1 < section.entries.count {
                                        Divider()
                                            .overlay(Color.white.opacity(0.08))
                                            .padding(.leading, 74)
                                    }
                                }
                            }
                            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .stroke(Color.white.opacity(0.08), lineWidth: 0.7)
                            )
                            .padding(.horizontal, 18)
                        }
                    }
                }
            }
            .padding(.bottom, 100)
        }
    }
}

// MARK: - 7. Art Settings Tab (Sources Toggles + Reader Mode + Preferred Language + Clear History)

private struct ArtSettingsView: View {
    let onBackToFeed: () -> Void

    @ObservedObject private var artStore = ArtStore.shared
    @State private var showClearConfirm = false

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 18) {
                ArtRootHeader(title: "Settings", onBackToFeed: onBackToFeed)

                // Sources Section
                VStack(alignment: .leading, spacing: 8) {
                    Text("SOURCES")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .tracking(1.1)
                        .foregroundStyle(.white.opacity(0.45))
                        .padding(.horizontal, 18)

                    VStack(spacing: 0) {
                        ForEach(Array(artStore.sources.enumerated()), id: \.element.id) { idx, src in
                            Toggle(isOn: Binding(
                                get: { artStore.isSourceEnabled(src.id) },
                                set: { artStore.setSourceEnabled(src.id, enabled: $0) }
                            )) {
                                HStack(spacing: 11) {
                                    ArtSourceBadgeIcon(source: src, size: 32)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(src.name)
                                            .font(.system(size: 15, weight: .semibold))
                                            .foregroundStyle(.white)
                                        Text(src.version)
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(.white.opacity(0.5))
                                    }
                                }
                            }
                            .tint(Theme.accent)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)

                            if idx + 1 < artStore.sources.count {
                                Divider()
                                    .overlay(Color.white.opacity(0.08))
                                    .padding(.leading, 56)
                            }
                        }
                    }
                    .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(Color.white.opacity(0.08), lineWidth: 0.7)
                    )
                    .padding(.horizontal, 18)
                }

                // Reader Preferences Section
                VStack(alignment: .leading, spacing: 8) {
                    Text("READER")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .tracking(1.1)
                        .foregroundStyle(.white.opacity(0.45))
                        .padding(.horizontal, 18)

                    VStack(spacing: 0) {
                        HStack {
                            Text("Default Reading Mode")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(.white)
                            Spacer()
                            Picker("Mode", selection: $artStore.readerMode) {
                                ForEach(ArtReaderMode.allCases) { m in
                                    Text(m.title).tag(m)
                                }
                            }
                            .pickerStyle(.menu)
                            .tint(Theme.accentBright)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)

                        Divider()
                            .overlay(Color.white.opacity(0.08))
                            .padding(.leading, 14)

                        HStack {
                            Text("Preferred Language")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(.white)
                            Spacer()
                            Picker("Language", selection: $artStore.preferredLang) {
                                ForEach(ArtLanguageOption.allCases) { l in
                                    Text(l.title).tag(l)
                                }
                            }
                            .pickerStyle(.menu)
                            .tint(Theme.accentBright)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                    }
                    .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(Color.white.opacity(0.08), lineWidth: 0.7)
                    )
                    .padding(.horizontal, 18)
                }

                // Data Management Section
                VStack(alignment: .leading, spacing: 8) {
                    Text("DATA")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .tracking(1.1)
                        .foregroundStyle(.white.opacity(0.45))
                        .padding(.horizontal, 18)

                    Button {
                        showClearConfirm = true
                    } label: {
                        HStack {
                            Image(systemName: "trash")
                                .font(.system(size: 14, weight: .semibold))
                            Text("Clear Reading History")
                                .font(.system(size: 15, weight: .semibold))
                            Spacer()
                            Text("\(artStore.history.count)")
                                .font(.system(size: 13, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.45))
                        }
                        .foregroundStyle(Color(red: 1.0, green: 0.36, blue: 0.45))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 13)
                        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .stroke(Color.white.opacity(0.08), lineWidth: 0.7)
                        )
                        .padding(.horizontal, 18)
                    }
                    .disabled(artStore.history.isEmpty)
                    .opacity(artStore.history.isEmpty ? 0.5 : 1)
                }
            }
            .padding(.bottom, 100)
        }
        .confirmationDialog("Clear Reading History?", isPresented: $showClearConfirm, titleVisibility: .visible) {
            Button("Clear All History", role: .destructive) {
                artStore.clearHistory()
            }
            Button("Cancel", role: .cancel) {}
        }
    }
}
