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

// MARK: - Pixiv & FANBOX API Client

enum PixivAPI {
    private static let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 30
        cfg.httpAdditionalHeaders = [
            "User-Agent": "FapFeed-iOS/2.2",
            "Accept": "application/json",
            "Content-Type": "application/json"
        ]
        return URLSession(configuration: cfg)
    }()

    private struct RequestContext {
        let phpSessId: String
        let fanboxSessId: String
        let userId: String
        let aiFilter: String
        let blockMale: Bool
    }

    private static func currentContext() async -> RequestContext {
        await MainActor.run {
            let store = UserStore.shared
            let sess = store.data.pixivSession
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
                phpSessId: sess.phpSessId,
                fanboxSessId: sess.fanboxSessId,
                userId: derivedUid,
                aiFilter: mappedAi,
                blockMale: SmartTasteEngine.shared.hasMaleOrDickSuppression
            )
        }
    }

    static func fetchSubChannel(
        _ sub: PixivSubChannel,
        query: String = "",
        after: String? = nil
    ) async -> GoonedFeedResponse {
        let ctx = await currentContext()
        let page = max(1, Int(after ?? "1") ?? 1)
        let cleanQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)

        if sub == .fanbox {
            var body: [String: Any] = [
                "op": ctx.fanboxSessId.isEmpty ? "discover" : "following",
                "fanboxSessId": ctx.fanboxSessId,
                "phpSessId": ctx.phpSessId,
                "page": page,
                "query": cleanQuery,
                "aiFilter": ctx.aiFilter,
                "blockMale": ctx.blockMale
            ]
            if let after, after.contains("|") {
                let parts = after.split(separator: "|", maxSplits: 1).map(String.init)
                if parts.count == 2 {
                    body["maxPublishedDatetime"] = parts[0]
                    body["maxId"] = parts[1]
                }
            }
            return await postFeed(path: "/v1/feed/fanbox", body: body, isFanbox: true)
        }

        let op = cleanQuery.isEmpty ? sub.apiOp : "search"
        let body: [String: Any] = [
            "op": op,
            "phpSessId": ctx.phpSessId,
            "fanboxSessId": ctx.fanboxSessId,
            "userId": ctx.userId,
            "page": page,
            "query": cleanQuery,
            "aiFilter": ctx.aiFilter,
            "blockMale": ctx.blockMale
        ]
        return await postFeed(path: "/v1/feed/pixiv", body: body, isFanbox: false)
    }

    static func search(_ query: String, after: String? = nil) async -> GoonedFeedResponse {
        let clean = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return GoonedFeedResponse(posts: [], after: nil) }
        let ctx = await currentContext()
        let page = max(1, Int(after ?? "1") ?? 1)
        let body: [String: Any] = [
            "op": "search",
            "phpSessId": ctx.phpSessId,
            "fanboxSessId": ctx.fanboxSessId,
            "userId": ctx.userId,
            "page": page,
            "query": clean,
            "aiFilter": ctx.aiFilter,
            "blockMale": ctx.blockMale
        ]
        return await postFeed(path: "/v1/feed/pixiv", body: body, isFanbox: false)
    }

    static func userWorks(userId: String, after: String? = nil) async -> GoonedFeedResponse {
        let cleanUid = userId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanUid.isEmpty else { return GoonedFeedResponse(posts: [], after: nil) }
        let ctx = await currentContext()
        let page = max(1, Int(after ?? "1") ?? 1)
        let body: [String: Any] = [
            "op": "user",
            "phpSessId": ctx.phpSessId,
            "fanboxSessId": ctx.fanboxSessId,
            "userId": cleanUid,
            "targetUserId": cleanUid,
            "page": page,
            "aiFilter": ctx.aiFilter,
            "blockMale": ctx.blockMale
        ]
        return await postFeed(path: "/v1/feed/pixiv", body: body, isFanbox: false)
    }

    static func fanboxCreator(creatorId: String, after: String? = nil) async -> GoonedFeedResponse {
        let cleanCid = creatorId.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "@", with: "")
        guard !cleanCid.isEmpty else { return GoonedFeedResponse(posts: [], after: nil) }
        let ctx = await currentContext()
        var body: [String: Any] = [
            "op": "creator",
            "fanboxSessId": ctx.fanboxSessId,
            "phpSessId": ctx.phpSessId,
            "creatorId": cleanCid,
            "aiFilter": ctx.aiFilter,
            "blockMale": ctx.blockMale
        ]
        if let after, after.contains("|") {
            let parts = after.split(separator: "|", maxSplits: 1).map(String.init)
            if parts.count == 2 {
                body["maxPublishedDatetime"] = parts[0]
                body["maxId"] = parts[1]
            }
        }
        return await postFeed(path: "/v1/feed/fanbox", body: body, isFanbox: true)
    }

    static func clearCookies() async {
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

    // MARK: - Internal Transport & Parsing

    private static func postFeed(path: String, body: [String: Any], isFanbox: Bool) async -> GoonedFeedResponse {
        guard let url = URL(string: "\(LicenseManager.defaultServerURL)\(path)"),
              let payload = try? JSONSerialization.data(withJSONObject: body) else {
            return GoonedFeedResponse(posts: [], after: nil)
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.httpBody = payload
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")

        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  (json["ok"] as? Bool) == true,
                  let rawPosts = json["posts"] as? [[String: Any]] else {
                return GoonedFeedResponse(posts: [], after: nil)
            }

            let gifs = rawPosts.compactMap { parsePost($0, isFanbox: isFanbox) }
            let nextCursor = (json["nextCursor"] as? String)
                ?? (json["nextPage"] as? String)
                ?? ((json["nextPage"] as? Int).map { "\($0)" })
            return GoonedFeedResponse(posts: gifs, after: nextCursor)
        } catch {
            return GoonedFeedResponse(posts: [], after: nil)
        }
    }

    private static func parsePost(_ item: [String: Any], isFanbox: Bool) -> Gif? {
        guard let rawId = item["id"] as? String, !rawId.isEmpty else { return nil }
        let mediaUrl = (item["mediaUrl"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let mediaUrl, !mediaUrl.isEmpty else { return nil }

        let title = (item["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let author = (item["author"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? (isFanbox ? "FANBOX" : "Pixiv")
        let authorId = (item["authorId"] as? String) ?? (item["creatorId"] as? String)
        let upvotes = item["upvotes"] as? Int
        let width = item["width"] as? Int
        let height = item["height"] as? Int
        let isUgoira = (item["isUgoira"] as? Bool) ?? false
        let mediaType = (item["mediaType"] as? String) ?? (isUgoira ? "video" : "image")
        let isVideo = mediaType == "video" || isUgoira
        let posterUrl = (item["posterUrl"] as? String) ?? (item["thumbnailUrl"] as? String) ?? (isVideo ? nil : mediaUrl)
        let thumbUrl = (item["thumbnailUrl"] as? String) ?? posterUrl
        let sourceUrl = (item["sourceUrl"] as? String) ?? (item["permalink"] as? String)
        let permalink = (item["permalink"] as? String) ?? sourceUrl
        let createdUtc = item["createdUtc"] as? String

        let tags = (item["tags"] as? [String]) ?? []
        if !tags.isEmpty || authorId != nil {
            MediaMetaRegistry.register(
                postId: rawId,
                tags: Array(tags.prefix(24)),
                creatorId: authorId,
                creatorName: author
            )
        }

        if let albumUrls = item["albumUrls"] as? [String], albumUrls.count > 1 {
            let albumItems: [AlbumMediaItem] = albumUrls.enumerated().compactMap { idx, raw in
                guard let u = URL(string: raw) else { return nil }
                let lower = raw.lowercased()
                let itemIsVideo = lower.contains(".mp4") || lower.contains(".mov") || lower.contains(".webm")
                return AlbumMediaItem(
                    id: "\(rawId)_\(idx)",
                    url: u,
                    posterURL: itemIsVideo ? posterUrl.flatMap(URL.init(string:)) : u,
                    isVideo: itemIsVideo
                )
            }
            if albumItems.count > 1 {
                MediaMetaRegistry.registerAlbumItems(postId: rawId, items: albumItems)
            }
        }

        return Gif(
            id: rawId,
            title: title,
            author: author,
            subreddit: isFanbox ? "FANBOX" : "Pixiv",
            upvotes: upvotes,
            duration: nil,
            width: width,
            height: height,
            mediaType: isVideo ? "video" : "image",
            mediaUrl: mediaUrl,
            muxedUrl: isVideo ? mediaUrl : nil,
            muxedUrlHd: isVideo ? mediaUrl : nil,
            hlsUrl: nil,
            posterUrl: posterUrl,
            thumbnailUrl: thumbUrl,
            sourceUrl: sourceUrl,
            permalink: permalink,
            createdUtc: createdUtc
        )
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
