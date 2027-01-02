import SwiftUI
import AVFoundation
import ImageIO

// MARK: - Native AVPlayer Layer (Properly Bounded & Clipped)

final class PlayerUIView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        clipsToBounds = true
        backgroundColor = .clear
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        playerLayer.frame = bounds
    }
}

struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer
    let fill: Bool
    var onReadyForDisplay: ((Bool) -> Void)? = nil

    final class Coordinator {
        var readyObservation: NSKeyValueObservation?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> PlayerUIView {
        let v = PlayerUIView()
        v.playerLayer.player = player
        v.playerLayer.videoGravity = fill ? .resizeAspectFill : .resizeAspect
        context.coordinator.readyObservation = v.playerLayer.observe(\.isReadyForDisplay, options: [.new, .initial]) { layer, _ in
            let ready = layer.isReadyForDisplay
            DispatchQueue.main.async {
                onReadyForDisplay?(ready)
            }
        }
        return v
    }

    func updateUIView(_ v: PlayerUIView, context: Context) {
        if v.playerLayer.player !== player { v.playerLayer.player = player }
        let targetGravity: AVLayerVideoGravity = fill ? .resizeAspectFill : .resizeAspect
        if v.playerLayer.videoGravity != targetGravity {
            v.playerLayer.videoGravity = targetGravity
        }
    }

    static func dismantleUIView(_ v: PlayerUIView, coordinator: Coordinator) {
        coordinator.readyObservation?.invalidate()
        coordinator.readyObservation = nil
        v.playerLayer.player = nil
    }
}

// MARK: - Source-Aware HTTP Headers & Fast Cached Image/Video Preloaders

enum MediaHeaders {
    static func headers(for url: URL, includeReferer: Bool = true) -> [String: String] {
        let host = url.host?.lowercased() ?? ""
        let lowerAbs = url.absoluteString.lowercased()
        var h: [String: String] = ["User-Agent": Config.userAgent]
        if host == URL(string: LicenseManager.defaultServerURL)?.host, url.path == "/v1/pixiv/ugoira" {
            let session = PixivSessionCache.phpSessId
            if !session.isEmpty { h["X-Pixiv-Session"] = session }
        }
        // Always forward Fanbox session cookie to our VPS proxy via X-Upstream-Cookie
        // (AVURLAsset strips Cookie from AVURLAssetHTTPHeaderFieldsKey, but preserves X-Upstream-Cookie)
        if lowerAbs.contains("/v1/media/proxy") && lowerAbs.contains("fanbox.cc") {
            let fbSess = PixivSessionCache.fanboxSessId
            if !fbSess.isEmpty {
                h["X-Upstream-Cookie"] = "FANBOXSESSID=\(fbSess)"
            }
        }
        guard includeReferer else { return h }
        if host.contains("redgifs.com") {
            h["Referer"] = "https://www.redgifs.com/"
        } else if host.contains("yande.re") {
            h["Referer"] = "https://yande.re/"
        } else if host.contains("hypnohub") {
            h["Referer"] = "https://hypnohub.net/"
        } else if host.contains("realbooru") {
            h["Referer"] = "https://realbooru.com/"
        } else if host.contains("gelbooru") {
            h["Referer"] = "https://gelbooru.com/"
        } else if host.contains("rule34video") || host.contains("boomio-cdn") {
            h["Referer"] = "https://rule34video.com/"
        } else if host.contains("rule34") || host.contains("r34.xxx") {
            h["Referer"] = "https://rule34.xxx/"
        } else if host.contains("twimg.com") || host.contains("x.com") || host.contains("twitter.com") {
            h["Referer"] = "https://x.com/"
        } else if host.contains("eporner") {
            h["Referer"] = "https://www.eporner.com/"
        } else if host.contains("xvideos") {
            h["Referer"] = "https://www.xvideos.com/"
        } else if host.contains("pornhub") || host.contains("phncdn") {
            h["Referer"] = "https://www.pornhub.com/"
        } else if host.contains("xhamster") || host.contains("xhcdn") {
            h["Referer"] = "https://xhamster.com/"
        } else if host.contains("spankbang") || host.contains("sb-cd") {
            h["Referer"] = "https://spankbang.com/"
        } else if host.contains("erome.com") {
            h["Referer"] = "https://www.erome.com/"
        } else if host.contains("cum.st") {
            h["Referer"] = "https://cum.st/"
        } else if host.contains("pximg.net") || host.contains("pixiv.net") {
            h["Referer"] = "https://www.pixiv.net/"
        } else if host.contains("fanbox.cc") {
            h["Referer"] = "https://www.fanbox.cc/"
            h["Origin"] = "https://www.fanbox.cc"
            let fbSess = PixivSessionCache.fanboxSessId
            if !fbSess.isEmpty {
                h["Cookie"] = "FANBOXSESSID=\(fbSess)"
            }
        } else if host.contains("redd.it") || host.contains("reddit.com") || host.contains("redditmedia.com") || host.contains("redditstatic.com") {
            h["Referer"] = "https://www.reddit.com/"
        }
        return h
    }
}

@MainActor
final class MediaImageLoader {
    static let shared = MediaImageLoader()
    private let cache = NSCache<NSString, UIImage>()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    private var inFlightWaiters: [String: Int] = [:]
    private let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 20
        cfg.urlCache = URLCache.shared
        return URLSession(configuration: cfg)
    }()

    init() {
        cache.countLimit = 140
        cache.totalCostLimit = 80 * 1024 * 1024
    }

    private func cacheKey(for url: URL, maxPixelSize: CGFloat?, staticOnly: Bool = false) -> String {
        var key = url.absoluteString
        if let maxPixelSize {
            key += "#w\(Int(maxPixelSize))"
        }
        if staticOnly {
            key += "#static"
        }
        return key
    }

    /// R4: Decodes both static images (with optional downsampling) AND multi-frame animated GIF/WebP images via CGImageSource.
    /// Caps animated GIFs to 60 frames at 540px (~40 MB max instead of ~560 MB Jetsam OOM).
    nonisolated private static func decodeImage(from data: Data, maxPixelSize: CGFloat?, staticOnly: Bool = false) -> UIImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else {
            return UIImage(data: data)
        }
        let frameCount = CGImageSourceGetCount(src)
        let allowAnimated = !staticOnly && (maxPixelSize == nil || (maxPixelSize ?? 0) >= 600)
        // Multi-frame animated GIF / WebP decoding when rendering full media (not grid thumbnails)
        if allowAnimated && frameCount > 1 {
            let maxFrames = min(frameCount, 60)
            let strideStep = max(1, frameCount / maxFrames)
            var frames: [UIImage] = []
            frames.reserveCapacity(maxFrames)
            var totalDuration: Double = 0
            let thumbOpts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 540
            ]
            var i = 0
            while i < frameCount && frames.count < maxFrames {
                if let cg = CGImageSourceCreateThumbnailAtIndex(src, i, thumbOpts as CFDictionary)
                    ?? CGImageSourceCreateImageAtIndex(src, i, nil) {
                    frames.append(UIImage(cgImage: cg))
                    var delay: Double = 0.08
                    if let props = CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [CFString: Any] {
                        if let gifProps = props[kCGImagePropertyGIFDictionary] as? [CFString: Any] {
                            delay = (gifProps[kCGImagePropertyGIFUnclampedDelayTime] as? Double)
                                ?? (gifProps[kCGImagePropertyGIFDelayTime] as? Double)
                                ?? 0.08
                        } else if let webpProps = props[kCGImagePropertyWebPDictionary] as? [CFString: Any] {
                            delay = (webpProps[kCGImagePropertyWebPUnclampedDelayTime] as? Double)
                                ?? (webpProps[kCGImagePropertyWebPDelayTime] as? Double)
                                ?? 0.08
                        }
                    }
                    totalDuration += max(delay, 0.02) * Double(strideStep)
                }
                i += strideStep
            }
            if frames.count > 1 {
                return UIImage.animatedImage(with: frames, duration: max(totalDuration, 0.1))
            }
            if let first = frames.first { return first }
        }
        if let maxPixelSize {
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
            ]
            if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) {
                return UIImage(cgImage: cg)
            }
        }
        if staticOnly && frameCount > 1,
           let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) {
            return UIImage(cgImage: cg)
        }
        return UIImage(data: data)
    }

    nonisolated private static func bitmapCost(of image: UIImage, fallback: Int) -> Int {
        if let frames = image.images, frames.count > 1 {
            var total = 0
            for frame in frames {
                if let cg = frame.cgImage {
                    total += cg.bytesPerRow * cg.height
                } else {
                    let w = Int(frame.size.width * frame.scale)
                    let h = Int(frame.size.height * frame.scale)
                    total += max(1, w * h * 4)
                }
            }
            return max(total, fallback)
        }
        if let cg = image.cgImage {
            return cg.bytesPerRow * cg.height
        }
        let w = Int(image.size.width * image.scale)
        let h = Int(image.size.height * image.scale)
        let estimated = w * h * 4
        return estimated > 0 ? estimated : fallback
    }

    func cached(_ url: URL, maxPixelSize: CGFloat? = nil, staticOnly: Bool = false) -> UIImage? {
        cache.object(forKey: cacheKey(for: url, maxPixelSize: maxPixelSize, staticOnly: staticOnly) as NSString)
    }

    func cancelLoad(for url: URL, maxPixelSize: CGFloat? = nil, staticOnly: Bool = false) {
        let key = cacheKey(for: url, maxPixelSize: maxPixelSize, staticOnly: staticOnly)
        guard let count = inFlightWaiters[key] else { return }
        if count <= 1 {
            inFlightWaiters.removeValue(forKey: key)
            inFlight[key]?.cancel()
            inFlight.removeValue(forKey: key)
        } else {
            inFlightWaiters[key] = count - 1
        }
    }

    func load(_ url: URL, maxPixelSize: CGFloat? = nil, staticOnly: Bool = false) async -> UIImage? {
        if Task.isCancelled { return nil }
        let key = cacheKey(for: url, maxPixelSize: maxPixelSize, staticOnly: staticOnly)
        if url.isFileURL {
            if let img = cache.object(forKey: key as NSString) { return img }
            let loaded: UIImage? = await Task.detached(priority: .utility) {
                if Task.isCancelled { return nil }
                guard let data = try? Data(contentsOf: url),
                      let rawImg = Self.decodeImage(from: data, maxPixelSize: maxPixelSize, staticOnly: staticOnly) else { return nil }
                if (rawImg.images?.count ?? 0) > 1 { return rawImg }
                return await rawImg.byPreparingForDisplay() ?? rawImg
            }.value
            if let loaded {
                cache.setObject(loaded, forKey: key as NSString, cost: Self.bitmapCost(of: loaded, fallback: 512 * 1024))
                return loaded
            }
            return nil
        }
        if let existing = cache.object(forKey: key as NSString) { return existing }

        let task: Task<UIImage?, Never>
        if let existingTask = inFlight[key] {
            task = existingTask
            inFlightWaiters[key, default: 0] += 1
        } else {
            let fetchURL = MediaRoutingPrefs.routeImageURL(url)
            let isProxied = (fetchURL != url)
            let created = Task.detached(priority: .utility) { [session, cache] () -> UIImage? in
                let refererAttempts = isProxied ? [false] : [true, false]
                for useReferer in refererAttempts {
                    if Task.isCancelled { return nil }
                    var req = URLRequest(url: fetchURL)
                    for (k, v) in await MediaHeaders.headers(for: fetchURL, includeReferer: useReferer) {
                        req.setValue(v, forHTTPHeaderField: k)
                    }
                    if let (data, resp) = try? await session.data(for: req),
                       !Task.isCancelled,
                       (resp as? HTTPURLResponse)?.statusCode ?? 200 < 400,
                       let rawImg = Self.decodeImage(from: data, maxPixelSize: maxPixelSize, staticOnly: staticOnly) {
                        // Preserve multi-frame animated UIImages (byPreparingForDisplay strips animation frames!)
                        let img: UIImage
                        if (rawImg.images?.count ?? 0) > 1 {
                            img = rawImg
                        } else {
                            img = await rawImg.byPreparingForDisplay() ?? rawImg
                        }
                        cache.setObject(img, forKey: key as NSString, cost: Self.bitmapCost(of: img, fallback: data.count))
                        return img
                    }
                }
                return nil
            }
            inFlight[key] = created
            inFlightWaiters[key] = 1
            task = created
        }

        let img = await task.value
        if let rem = inFlightWaiters[key] {
            if rem <= 1 {
                inFlightWaiters.removeValue(forKey: key)
                inFlight.removeValue(forKey: key)
            } else {
                inFlightWaiters[key] = rem - 1
            }
        } else {
            inFlight.removeValue(forKey: key)
        }
        return img
    }

    func clearCache() {
        for t in inFlight.values { t.cancel() }
        cache.removeAllObjects()
        inFlight.removeAll()
        inFlightWaiters.removeAll()
    }

    func prefetch(urls: [URL?]) {
        for u in urls.compactMap({ $0 }) where cached(u) == nil {
            Task.detached(priority: .utility) { _ = await MediaImageLoader.shared.load(u) }
        }
    }
}

struct AnimatedUIImageView: UIViewRepresentable {
    let image: UIImage
    var fill: Bool = false

    func makeUIView(context: Context) -> UIImageView {
        let iv = UIImageView()
        iv.contentMode = fill ? .scaleAspectFill : .scaleAspectFit
        iv.clipsToBounds = true
        iv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        iv.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        iv.image = image
        return iv
    }

    func updateUIView(_ uiView: UIImageView, context: Context) {
        uiView.contentMode = fill ? .scaleAspectFill : .scaleAspectFit
        if uiView.image !== image {
            uiView.image = image
        }
    }
}

struct RemoteImageView: View {
    let url: URL?
    var fallbackURLs: [URL] = []
    var fill: Bool = false
    var showSpinnerOnLoad: Bool = true
    var allowTallScroll: Bool = false
    var maxPixelSize: CGFloat? = nil
    var staticOnly: Bool = false
    var onFailed: (() -> Void)? = nil

    @State private var image: UIImage?
    @State private var loadedURL: URL?
    @State private var didFail = false
    @State private var reloadToken = 0

    private var candidateURLs: [URL] {
        var result: [URL] = []
        var seen = Set<String>()
        if let url, seen.insert(url.absoluteString).inserted {
            result.append(url)
        }
        for fb in fallbackURLs where seen.insert(fb.absoluteString).inserted {
            result.append(fb)
        }
        return result
    }

    var body: some View {
        Group {
            if let image {
                if (image.images?.count ?? 0) > 1 {
                    AnimatedUIImageView(image: image, fill: fill)
                } else {
                    GeometryReader { geo in
                        let targetW = max(geo.size.width, 1)
                        let targetH = image.size.width > 0
                            ? targetW * (image.size.height / image.size.width)
                            : geo.size.height
                        if !fill && allowTallScroll && image.size.width > 0 && targetH > geo.size.height * 1.08 {
                            ScrollView(.vertical, showsIndicators: true) {
                                Image(uiImage: image)
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .frame(width: targetW, height: targetH)
                                    .frame(minWidth: geo.size.width, minHeight: geo.size.height, alignment: .center)
                            }
                            .frame(width: geo.size.width, height: geo.size.height)
                        } else {
                            Image(uiImage: image)
                                .resizable()
                                .aspectRatio(contentMode: fill ? .fill : .fit)
                                .frame(width: geo.size.width, height: geo.size.height, alignment: .center)
                                .clipped()
                        }
                    }
                }
            } else if didFail {
                VStack(spacing: 10) {
                    Image(systemName: "photo.badge.exclamationmark")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(.white.opacity(0.45))
                    Button {
                        didFail = false
                        reloadToken += 1
                    } label: {
                        Text("Tap to retry")
                            .font(.caption.bold())
                            .foregroundStyle(.white.opacity(0.8))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .liquidGlassCapsule()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black)
            } else {
                ZStack {
                    Color.black
                    if showSpinnerOnLoad {
                        ProgressView()
                            .tint(Theme.accent.opacity(0.8))
                    }
                }
            }
        }
        .onChange(of: url) { _, newURL in
            guard loadedURL != newURL else { return }
            if let newURL,
               let cached = MediaImageLoader.shared.cached(newURL, maxPixelSize: maxPixelSize, staticOnly: staticOnly) {
                image = cached
                loadedURL = newURL
                didFail = false
            } else {
                image = nil
                loadedURL = nil
                didFail = false
            }
        }
        .task(id: "\(url?.absoluteString ?? "nil")_\(reloadToken)") {
            let targetURL = url
            if loadedURL != targetURL {
                image = nil
                loadedURL = nil
                didFail = false
            }
            let candidates = candidateURLs
            guard !candidates.isEmpty else {
                didFail = true
                onFailed?()
                return
            }
            for candidate in candidates {
                if let cached = MediaImageLoader.shared.cached(candidate, maxPixelSize: maxPixelSize, staticOnly: staticOnly) {
                    guard !Task.isCancelled, self.url == targetURL else { return }
                    image = cached
                    loadedURL = targetURL
                    didFail = false
                    return
                }
            }
            for candidate in candidates {
                if Task.isCancelled { return }
                if let loaded = await MediaImageLoader.shared.load(candidate, maxPixelSize: maxPixelSize, staticOnly: staticOnly) {
                    guard !Task.isCancelled, self.url == targetURL else { return }
                    image = loaded
                    loadedURL = targetURL
                    didFail = false
                    return
                }
            }
            if !Task.isCancelled && self.url == targetURL {
                didFail = true
                onFailed?()
            }
        }
        .onDisappear {
            if image == nil {
                for candidate in candidateURLs {
                    MediaImageLoader.shared.cancelLoad(for: candidate, maxPixelSize: maxPixelSize, staticOnly: staticOnly)
                }
            }
        }
    }
}

@MainActor
final class VideoPreloader {
    static let shared = VideoPreloader()
    private var cachedAssets: [String: AVURLAsset] = [:]
    private var preloadedItems: [String: AVPlayerItem] = [:]
    private var order: [String] = []
    private var itemOrder: [String] = []
    private var resolvedLongVideoIDs: Set<String> = []
    private var warmedKeys: Set<String> = []

    func clearCache() {
        cachedAssets.removeAll()
        preloadedItems.removeAll()
        order.removeAll()
        itemOrder.removeAll()
        resolvedLongVideoIDs.removeAll()
        warmedKeys.removeAll()
    }

    func shouldPreloadLongVideo(_ id: String) -> Bool {
        guard resolvedLongVideoIDs.insert(id).inserted else { return false }
        if resolvedLongVideoIDs.count > 120 { resolvedLongVideoIDs.removeAll() }
        return true
    }

    func preload(gifs: [Gif], hd: Bool) {
        MediaImageLoader.shared.prefetch(urls: gifs.prefix(6).map(\.posterURL))
        var preloadedVideoCount = 0
        for gif in gifs.prefix(5) {
            guard !gif.isImage, let rawURL = gif.videoURL(hd: hd) else { continue }
            let url = MediaRoutingPrefs.routeVideoURL(rawURL)
            let key = url.absoluteString
            let asset: AVURLAsset
            if let existing = cachedAssets[key] {
                asset = existing
            } else {
                asset = makeAsset(for: url, includeReferer: true)
                cachedAssets[key] = asset
                order.append(key)
                if order.count > 16, let oldest = order.first {
                    order.removeFirst()
                    cachedAssets.removeValue(forKey: oldest)
                }
            }
            // Preload AVPlayerItem (with 3.0s forward buffer) for the next 2 video reels
            if preloadedVideoCount < 2 {
                preloadedVideoCount += 1
                if !url.isFileURL && preloadedItems[key] == nil {
                    Task.detached(priority: .utility) {
                        _ = try? await asset.load(.isPlayable)
                        let item = AVPlayerItem(asset: asset)
                        item.preferredForwardBufferDuration = 3.0
                        await MainActor.run {
                            VideoPreloader.shared.storePreloadedItem(item, forKey: key)
                        }
                    }
                }
            }
        }
    }

    private func storePreloadedItem(_ item: AVPlayerItem, forKey key: String) {
        guard preloadedItems[key] == nil else { return }
        preloadedItems[key] = item
        itemOrder.append(key)
        while itemOrder.count > 4 {
            let oldest = itemOrder.removeFirst()
            preloadedItems.removeValue(forKey: oldest)
        }
    }

    /// Fire-and-forget VPS predictive pre-warmer: warms the next 2 video URLs (and Pixiv Ugoira IDs)
    /// into `/mnt/tt-ram` before the user swipes.
    func warmUpcomingOnVPS(gifs: [Gif], hd: Bool) {
        var warmURLs: [String] = []
        var ugoiraIds: [String] = []
        let videoGifs = gifs.filter { !$0.isImage }.prefix(2)

        for gif in videoGifs {
            guard let rawURL = gif.videoURL(hd: hd), !rawURL.isFileURL else { continue }
            let rawStr = rawURL.absoluteString
            let lower = rawStr.lowercased()

            if lower.contains("/v1/pixiv/ugoira"),
               let comps = URLComponents(url: rawURL, resolvingAgainstBaseURL: false),
               let idVal = comps.queryItems?.first(where: { $0.name == "id" })?.value,
               !idVal.isEmpty {
                if warmedKeys.insert("ugoira:\(idVal)").inserted {
                    ugoiraIds.append(idVal)
                }
                continue
            }

            // Unwrap Worker proxy/webm2mp4/faststart so the VPS warms the upstream URL directly
            var targetStr = rawStr
            if (lower.contains("/v1/media/webm2mp4") || lower.contains("/v1/media/faststart") || lower.contains("/v1/media/proxy")),
               let comps = URLComponents(url: rawURL, resolvingAgainstBaseURL: false),
               let inner = comps.queryItems?.first(where: { $0.name == "url" })?.value,
               inner.hasPrefix("http://") || inner.hasPrefix("https://") {
                targetStr = inner
            }
            let targetLower = targetStr.lowercased()
            if targetLower.contains(".m3u8") || targetLower.contains("fanbox.cc") { continue }
            if warmedKeys.insert(targetStr).inserted {
                warmURLs.append(targetStr)
            }
        }

        if warmedKeys.count > 240 {
            warmedKeys.removeAll()
        }
        guard !warmURLs.isEmpty || !ugoiraIds.isEmpty,
              let endpoint = URL(string: "\(LicenseManager.defaultServerURL)/v1/media/warm") else {
            return
        }

        let phpSess = PixivSessionCache.phpSessId
        var body: [String: Any] = ["urls": warmURLs, "ugoiraIds": ugoiraIds]
        if !phpSess.isEmpty { body["phpSessId"] = phpSess }
        guard let payload = try? JSONSerialization.data(withJSONObject: body) else { return }

        Task.detached(priority: .utility) {
            var req = URLRequest(url: endpoint)
            req.httpMethod = "POST"
            req.timeoutInterval = 8
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = payload
            _ = try? await URLSession.shared.data(for: req)
        }
    }

    func popPreloadedItem(for url: URL, includeReferer: Bool = true) -> AVPlayerItem? {
        guard includeReferer, !url.isFileURL else { return nil }
        let key = url.absoluteString
        guard let item = preloadedItems.removeValue(forKey: key) else { return nil }
        itemOrder.removeAll { $0 == key }
        return item
    }

    private func makeAsset(for url: URL, includeReferer: Bool) -> AVURLAsset {
        if url.isFileURL {
            return AVURLAsset(url: url)
        }
        var opts: [String: Any] = [
            "AVURLAssetHTTPHeaderFieldsKey": MediaHeaders.headers(for: url, includeReferer: includeReferer)
        ]
        if let host = url.host?.lowercased(), host.contains("fanbox.cc") {
            let fbSess = PixivSessionCache.fanboxSessId
            if !fbSess.isEmpty,
               let cookie = HTTPCookie(properties: [
                   .domain: ".fanbox.cc",
                   .path: "/",
                   .name: "FANBOXSESSID",
                   .value: fbSess,
                   .secure: "TRUE"
               ]) {
                opts[AVURLAssetHTTPCookiesKey] = [cookie]
            }
        }
        return AVURLAsset(url: url, options: opts)
    }

    func asset(for url: URL, includeReferer: Bool = true) -> AVURLAsset {
        if url.isFileURL {
            return AVURLAsset(url: url)
        }
        if includeReferer, let existing = cachedAssets[url.absoluteString] {
            return existing
        }
        return makeAsset(for: url, includeReferer: includeReferer)
    }
}

// MARK: - Resilient PlayerModel (Auto-Fallback URLs + Black-Screen/Stall Recovery + Lazy AVPlayer)

@MainActor
final class PlayerProgressState: ObservableObject {
    @Published var progress: Double = 0
    @Published var currentSeconds: Double = 0
    @Published var durationSeconds: Double = 0
}

@MainActor
final class PlayerModel: ObservableObject {
    private var _player: AVPlayer?
    private var pendingMuted: Bool = false

    /// Lazily instantiated only when a cell actually has video — avoids allocating idle AVPlayers for image-only cells.
    var player: AVPlayer {
        if let existing = _player { return existing }
        let p = AVPlayer()
        p.isMuted = pendingMuted
        _player = p
        return p
    }

    let progressState = PlayerProgressState()
    @Published var durationSeconds: Double = 0
    @Published var is2xSpeed: Bool = false
    @Published var detectedAspect: Double? = nil
    @Published var isReady: Bool = false
    @Published var allFailed: Bool = false
    @Published var scrubPreviewImage: UIImage? = nil

    private var previewGenerator: AVAssetImageGenerator?
    private var lastPreviewAssetURL: URL?
    private var lastPreviewRequestAt: Date = .distantPast
    private var lastSeekRequestAt: Date = .distantPast
    private var teardownGeneration: Int = 0
    private var loadItemTask: Task<Void, Never>?

    private var endObserver: NSObjectProtocol?
    private var failedToPlayObserver: NSObjectProtocol?
    private var timeObserver: Any?
    private var statusObservation: NSKeyValueObservation?
    private var sizeObservation: NSKeyValueObservation?
    private var timeControlObservation: NSKeyValueObservation?
    private var stallWatchdogTask: Task<Void, Never>?
    private var candidateEntries: [(url: URL, includeReferer: Bool)] = []
    private var currentURLIndex: Int = 0
    private var prepared = false
    private var wantsPlaying = false
    private var hasValidVideoSize = false
    private var layerReadyForDisplay = false
    var onClipEnded: (() -> Void)?
    var onBufferingChanged: ((Bool) -> Void)?
    var onFirstFrameRendered: (() -> Void)?
    var onPlaybackFailed: (() -> Void)?

    func prepare(urls: [URL]) {
        guard !prepared, !urls.isEmpty else { return }
        teardownGeneration += 1
        prepared = true
        allFailed = false
        isReady = false
        hasValidVideoSize = false
        layerReadyForDisplay = false
        candidateEntries = Self.buildCandidateEntries(from: urls)
        currentURLIndex = 0
        let activePlayer = self.player
        loadCandidate(at: 0)

        timeObserver = activePlayer.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, let item = self._player?.currentItem else { return }
                let d = item.duration.seconds
                guard d.isFinite, d > 0 else { return }
                let cur = max(0, time.seconds)
                if cur > 0.08 && self.hasValidVideoSize {
                    self.promoteReadyIfRenderable()
                }
                let ratio = min(max(cur / d, 0), 1)
                if abs(self.progressState.progress - ratio) >= 0.004 || abs(self.progressState.currentSeconds - cur) >= 0.24 {
                    self.progressState.currentSeconds = cur
                    self.progressState.durationSeconds = d
                    self.progressState.progress = ratio
                }
                if abs(self.durationSeconds - d) > 0.25 {
                    self.durationSeconds = d
                }
            }
        }
    }

    func updateCandidateURLs(_ urls: [URL], forceReload: Bool = false) {
        guard !urls.isEmpty else { return }
        let entries = Self.buildCandidateEntries(from: urls)
        let wasPlaying = wantsPlaying
        if !prepared {
            prepare(urls: urls)
            if wasPlaying { play() }
            return
        }
        // Hot-swap if forced, if the primary resolved stream changed, or if previous attempt failed
        let existingFirst = candidateEntries.first?.url
        if forceReload || existingFirst != entries.first?.url || allFailed {
            candidateEntries = entries
            currentURLIndex = 0
            allFailed = false
            isReady = false
            hasValidVideoSize = false
            layerReadyForDisplay = false
            loadCandidate(at: 0)
            if wasPlaying { play() }
        }
    }

    func updateLayerReadyForDisplay(_ ready: Bool) {
        layerReadyForDisplay = ready
        if ready { promoteReadyIfRenderable() }
    }

    private func promoteReadyIfRenderable() {
        guard !isReady else { return }
        if hasValidVideoSize && (layerReadyForDisplay || progressState.currentSeconds > 0.08) {
            isReady = true
            allFailed = false
            stallWatchdogTask?.cancel()
            stallWatchdogTask = nil
            onFirstFrameRendered?()
        }
    }

    private static func buildCandidateEntries(from urls: [URL]) -> [(url: URL, includeReferer: Bool)] {
        let routedURLs = urls.map { MediaRoutingPrefs.routeVideoURL($0) }
        var entries: [(URL, Bool)] = []
        var seen = Set<String>()
        for u in routedURLs {
            let k1 = "\(u.absoluteString)|ref1"
            if seen.insert(k1).inserted {
                entries.append((u, true))
            }
        }
        // Append no-Referer fallback for ANY non-local URL in routedURLs (CDNs that reject hotlink Referer headers)
        for u in routedURLs where !u.isFileURL {
            let k0 = "\(u.absoluteString)|ref0"
            if seen.insert(k0).inserted {
                entries.append((u, false))
            }
        }
        return entries
    }

    func retry() {
        let urls = candidateEntries.filter { $0.includeReferer }.map(\.url)
        let fallbackUrls = urls.isEmpty ? candidateEntries.map(\.url) : urls
        let wasPlaying = wantsPlaying
        teardown()
        prepare(urls: fallbackUrls)
        if wasPlaying { play() }
    }

    private func advanceToNextCandidate() {
        stallWatchdogTask?.cancel()
        stallWatchdogTask = nil
        if currentURLIndex + 1 < candidateEntries.count {
            currentURLIndex += 1
            isReady = false
            hasValidVideoSize = false
            layerReadyForDisplay = false
            loadCandidate(at: currentURLIndex)
        } else {
            allFailed = true
            onBufferingChanged?(false)
            onPlaybackFailed?()
        }
    }

    private func scheduleStallWatchdog(forGeneration gen: Int, urlIndex index: Int) {
        stallWatchdogTask?.cancel()
        stallWatchdogTask = Task { [weak self] in
            // 9.0s watchdog so non-faststart MP4s and VPS transcodes don't get killed mid-buffer
            try? await Task.sleep(nanoseconds: 9_000_000_000)
            guard !Task.isCancelled, let self else { return }
            guard self.teardownGeneration == gen,
                  self.wantsPlaying,
                  !self.isReady,
                  self.currentURLIndex == index else { return }
            self.advanceToNextCandidate()
        }
    }

    private func loadCandidate(at index: Int) {
        guard index < candidateEntries.count else {
            allFailed = true
            return
        }
        loadItemTask?.cancel()
        loadItemTask = nil

        let entry = candidateEntries[index]
        let url = entry.url
        let isHLS = url.absoluteString.lowercased().contains(".m3u8")
        let preloadedItem = VideoPreloader.shared.popPreloadedItem(for: url, includeReferer: entry.includeReferer)
        let asset = preloadedItem == nil ? VideoPreloader.shared.asset(for: url, includeReferer: entry.includeReferer) : nil
        let gen = teardownGeneration
        let urlIdx = index

        statusObservation?.invalidate()
        statusObservation = nil
        sizeObservation?.invalidate()
        sizeObservation = nil
        timeControlObservation?.invalidate()
        timeControlObservation = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        if let failedToPlayObserver {
            NotificationCenter.default.removeObserver(failedToPlayObserver)
            self.failedToPlayObserver = nil
        }

        // Consume preloaded AVPlayerItem immediately when available, or construct off-MainActor
        loadItemTask = Task { [weak self] in
            let item: AVPlayerItem
            if let preloadedItem {
                item = preloadedItem
            } else if let asset {
                item = await Task.detached(priority: .userInitiated) { () -> AVPlayerItem in
                    let built = AVPlayerItem(asset: asset)
                    built.preferredForwardBufferDuration = isHLS ? 3.0 : 2.5
                    return built
                }.value
            } else {
                return
            }
            guard !Task.isCancelled,
                  let self,
                  self.teardownGeneration == gen,
                  self.currentURLIndex == urlIdx else { return }

            let activePlayer = self.player
            activePlayer.automaticallyWaitsToMinimizeStalling = true
            activePlayer.actionAtItemEnd = .none
            activePlayer.replaceCurrentItem(with: item)

            self.endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: item,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self,
                          self.teardownGeneration == gen,
                          self.currentURLIndex == urlIdx else { return }
                    self.onClipEnded?()
                    self._player?.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                        Task { @MainActor [weak self] in
                            guard let self,
                                  self.teardownGeneration == gen,
                                  self.currentURLIndex == urlIdx,
                                  self.wantsPlaying else { return }
                            self._player?.play()
                            if self.is2xSpeed { self._player?.rate = 2.0 }
                        }
                    }
                }
            }

            self.failedToPlayObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemFailedToPlayToEndTime,
                object: item,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self,
                          self.teardownGeneration == gen,
                          self.currentURLIndex == urlIdx else { return }
                    self.advanceToNextCandidate()
                }
            }

            self.sizeObservation = activePlayer.observe(\.currentItem?.presentationSize, options: [.new, .initial]) { [weak self] p, _ in
                let sz = p.currentItem?.presentationSize ?? .zero
                guard sz.width > 0, sz.height > 0 else { return }
                Task { @MainActor [weak self] in
                    guard let self,
                          self.teardownGeneration == gen,
                          self.currentURLIndex == urlIdx else { return }
                    self.detectedAspect = Double(sz.width / sz.height)
                    self.hasValidVideoSize = true
                    self.promoteReadyIfRenderable()
                }
            }

            self.timeControlObservation = activePlayer.observe(\.timeControlStatus, options: [.new]) { [weak self] p, _ in
                let isWaiting = (p.timeControlStatus == .waitingToPlayAtSpecifiedRate)
                Task { @MainActor [weak self] in
                    guard let self,
                          self.teardownGeneration == gen,
                          self.currentURLIndex == urlIdx else { return }
                    self.onBufferingChanged?(isWaiting)
                }
            }

            self.statusObservation = activePlayer.observe(\.currentItem?.status, options: [.new]) { [weak self] p, _ in
                let status = p.currentItem?.status
                let sz = p.currentItem?.presentationSize ?? .zero
                Task { @MainActor [weak self] in
                    guard let self,
                          self.teardownGeneration == gen,
                          self.currentURLIndex == urlIdx else { return }
                    switch status {
                    case .readyToPlay:
                        self.allFailed = false
                        if sz.width > 0, sz.height > 0 {
                            self.detectedAspect = Double(sz.width / sz.height)
                            self.hasValidVideoSize = true
                        }
                        self.promoteReadyIfRenderable()
                    case .failed:
                        self.advanceToNextCandidate()
                    default:
                        break
                    }
                }
            }

            // If preloaded item is already readyToPlay before KVO attaches, promote immediately
            if item.status == .readyToPlay {
                self.allFailed = false
                let sz = item.presentationSize
                if sz.width > 0, sz.height > 0 {
                    self.detectedAspect = Double(sz.width / sz.height)
                    self.hasValidVideoSize = true
                }
                self.promoteReadyIfRenderable()
            } else if item.status == .failed {
                self.advanceToNextCandidate()
                return
            }

            if self.wantsPlaying {
                activePlayer.play()
                if self.is2xSpeed { activePlayer.rate = 2.0 }
                if !self.isReady {
                    self.scheduleStallWatchdog(forGeneration: gen, urlIndex: urlIdx)
                }
            }
        }
    }

    func play() {
        wantsPlaying = true
        guard let p = _player else { return }
        p.play()
        if is2xSpeed { p.rate = 2.0 }
        if !isReady && !allFailed {
            scheduleStallWatchdog(forGeneration: teardownGeneration, urlIndex: currentURLIndex)
        }
    }

    func pause() {
        wantsPlaying = false
        stallWatchdogTask?.cancel()
        stallWatchdogTask = nil
        _player?.pause()
    }

    func setMuted(_ m: Bool) {
        pendingMuted = m
        _player?.isMuted = m
    }

    func setFastForward(_ active: Bool) {
        is2xSpeed = active
        guard let p = _player else { return }
        guard p.timeControlStatus == .playing || active else { return }
        p.rate = active ? 2.0 : 1.0
    }

    func skip(by seconds: Double) {
        guard let p = _player, let item = p.currentItem else { return }
        let dur = item.duration.seconds
        let cur = p.currentTime().seconds
        guard dur.isFinite, dur > 0 else { return }
        let safeCur = cur.isFinite ? cur : dur
        let targetSec = min(max(safeCur + seconds, 0), max(dur - 0.1, 0))
        let target = CMTime(seconds: targetSec, preferredTimescale: 600)
        p.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.wantsPlaying, let pl = self._player else { return }
                if pl.rate == 0 {
                    pl.play()
                    if self.is2xSpeed { pl.rate = 2.0 }
                }
            }
        }
    }

    func seek(toProgress ratio: Double) {
        guard let p = _player, let item = p.currentItem else { return }
        let dur = item.duration.seconds
        guard dur.isFinite, dur > 0 else { return }
        let clamped = min(max(ratio, 0), 0.995)
        progressState.progress = clamped
        progressState.currentSeconds = dur * clamped
        progressState.durationSeconds = dur
        let now = Date()
        guard now.timeIntervalSince(lastSeekRequestAt) >= 0.075 else { return }
        lastSeekRequestAt = now
        let target = CMTime(seconds: dur * clamped, preferredTimescale: 600)
        p.seek(
            to: target,
            toleranceBefore: CMTime(seconds: 0.15, preferredTimescale: 600),
            toleranceAfter: CMTime(seconds: 0.15, preferredTimescale: 600)
        )
    }

    func generateScrubPreview(atSeconds seconds: Double) {
        let now = Date()
        guard now.timeIntervalSince(lastPreviewRequestAt) >= 0.11 else { return }
        lastPreviewRequestAt = now
        guard let asset = _player?.currentItem?.asset else { return }
        let urlAsset = asset as? AVURLAsset
        if previewGenerator == nil || urlAsset?.url != lastPreviewAssetURL {
            lastPreviewAssetURL = urlAsset?.url
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 240, height: 240)
            gen.requestedTimeToleranceBefore = CMTime(seconds: 0.35, preferredTimescale: 600)
            gen.requestedTimeToleranceAfter = CMTime(seconds: 0.35, preferredTimescale: 600)
            previewGenerator = gen
        }
        guard let gen = previewGenerator else { return }
        let target = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        gen.generateCGImageAsynchronously(for: target) { [weak self] cgImage, _, _ in
            guard let cgImage else { return }
            let uiImg = UIImage(cgImage: cgImage)
            Task { @MainActor [weak self] in
                self?.scrubPreviewImage = uiImg
            }
        }
    }

    func teardown() {
        wantsPlaying = false
        stallWatchdogTask?.cancel()
        stallWatchdogTask = nil
        _player?.pause()
        is2xSpeed = false
        isReady = false
        hasValidVideoSize = false
        layerReadyForDisplay = false
        allFailed = false
        onClipEnded = nil
        onBufferingChanged = nil
        onFirstFrameRendered = nil
        onPlaybackFailed = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        if let failedToPlayObserver {
            NotificationCenter.default.removeObserver(failedToPlayObserver)
            self.failedToPlayObserver = nil
        }
        statusObservation?.invalidate()
        statusObservation = nil
        sizeObservation?.invalidate()
        sizeObservation = nil
        timeControlObservation?.invalidate()
        timeControlObservation = nil
        loadItemTask?.cancel()
        loadItemTask = nil
        previewGenerator?.cancelAllCGImageGeneration()
        previewGenerator = nil
        lastPreviewAssetURL = nil
        scrubPreviewImage = nil
        if let o = timeObserver { _player?.removeTimeObserver(o); timeObserver = nil }
        teardownGeneration += 1
        _player?.replaceCurrentItem(with: nil)
        prepared = false
        progressState.progress = 0
        progressState.currentSeconds = 0
        progressState.durationSeconds = 0
        durationSeconds = 0
    }
}

// MARK: - gooned.app Vertical Scroller FeedView

struct FeedView: View {
    @ObservedObject var model: FeedModel
    var isVisible: Bool = true
    @Binding var currentID: String?
    var onOpenCategories: () -> Void
    var onSelectSubreddit: (String) -> Void
    var onSelectUser: (String) -> Void
    var onSelectXUser: (String) -> Void
    var onSelectRule34Tag: (String) -> Void
    var onSelectOFCreator: (String, String) -> Void
    var onSelectPixivUser: (String, String) -> Void = { _, _ in }
    var onSelectFanboxCreator: (String, String) -> Void = { _, _ in }
    var onSelectEromeUser: (String) -> Void = { _ in }
    var onSelectRule34VideoArtist: (String) -> Void = { _ in }
    var onSelectRule34VideoMember: (String, String) -> Void = { _, _ in }
    var onConnectX: () -> Void
    var onConnectReddit: () -> Void = {}
    var onConnectPixiv: () -> Void = {}

    @EnvironmentObject var store: UserStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var onScreen = false
    @State private var autoScrollTask: Task<Void, Never>?
    @State private var dwellActiveStart: Date? = Date()
    @State private var dwellAccumulated: TimeInterval = 0
    @State private var dwellSession: AlgoV3DwellSession? = nil
    @State private var lastVisitedIndex: Int? = nil
    @State private var isCurrentCellPaused: Bool = false
    @State private var shareTarget: Gif?
    @State private var notInterestedTarget: Gif?
    @State private var dislikeToast: (tag: String?, autoBlocked: Bool)?
    @State private var dislikeToastTask: Task<Void, Never>?
    @State private var moreLikeThisToast: Bool = false

    private func pauseDwellTimer() {
        if let start = dwellActiveStart {
            dwellAccumulated += max(0, Date().timeIntervalSince(start))
            dwellActiveStart = nil
        }
        dwellSession?.setPaused(true)
    }

    private func resumeDwellTimer() {
        guard onScreen, isVisible, scenePhase == .active,
              shareTarget == nil, notInterestedTarget == nil, !isCurrentCellPaused else { return }
        if dwellActiveStart == nil {
            dwellActiveStart = Date()
        }
        dwellSession?.setPaused(false)
    }

    private func consumeAndResetDwell(nextPost: Gif?) -> (wallDwell: TimeInterval, effectiveWatch: TimeInterval, firstFrameRendered: Bool, failedLoad: Bool) {
        pauseDwellTimer()
        let total = dwellAccumulated
        dwellAccumulated = 0
        isCurrentCellPaused = false

        var effWatch = total
        var firstFrame = false
        var failed = false
        if var sess = dwellSession {
            effWatch = sess.finalizeEffectiveWatch()
            firstFrame = (sess.firstFrameAt != nil)
            failed = sess.failedLoad
        }
        if let nextPost {
            var nextSess = AlgoV3DwellSession(postId: nextPost.id, isImage: nextPost.isImage, duration: nextPost.duration)
            if nextPost.isImage { nextSess.markFirstFrame() }
            dwellSession = nextSess
        } else {
            dwellSession = nil
        }
        resumeDwellTimer()
        return (total, effWatch, firstFrame, failed)
    }

    var body: some View {
        ZStack(alignment: .top) {
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 0) {
                    ForEach(model.items) { gif in
                        GoonedReelCell(
                            gif: gif,
                            isActive: onScreen && isVisible && shareTarget == nil && notInterestedTarget == nil && currentID == gif.id,
                            isCurrentPage: currentID == gif.id,
                            sort: model.sort,
                            onSelectSort: { model.setSort($0) },
                            onOpenCategories: onOpenCategories,
                            onShuffle: {
                                model.shuffleItems()
                                currentID = model.items.first?.id
                            },
                            onSelectSubreddit: { sub in
                                store.recordProfileVisitSignal(for: gif)
                                onSelectSubreddit(sub)
                            },
                            onSelectUser: { u in
                                store.recordProfileVisitSignal(for: gif)
                                onSelectUser(u)
                            },
                            onSelectXUser: { u in
                                store.recordProfileVisitSignal(for: gif)
                                onSelectXUser(u)
                            },
                            onSelectRule34Tag: onSelectRule34Tag,
                            onSelectOFCreator: { cid, handle in
                                store.recordProfileVisitSignal(for: gif)
                                onSelectOFCreator(cid, handle)
                            },
                            onSelectPixivUser: { uid, name in
                                store.recordProfileVisitSignal(for: gif)
                                onSelectPixivUser(uid, name)
                            },
                            onSelectFanboxCreator: { cid, name in
                                store.recordProfileVisitSignal(for: gif)
                                onSelectFanboxCreator(cid, name)
                            },
                            onSelectEromeUser: { u in
                                store.recordProfileVisitSignal(for: gif)
                                onSelectEromeUser(u)
                            },
                            onSelectRule34VideoArtist: { slug in
                                store.recordProfileVisitSignal(for: gif)
                                onSelectRule34VideoArtist(slug)
                            },
                            onSelectRule34VideoMember: { mid, name in
                                store.recordProfileVisitSignal(for: gif)
                                onSelectRule34VideoMember(mid, name)
                            },
                            onClipFinished: {
                                if store.data.settings.autoScroll && store.data.settings.playVideosToEnd {
                                    advanceToNext(from: gif.id)
                                }
                            },
                            onLoopCounted: { loopCount in
                                store.recordLoopV3(for: gif, loopCount: loopCount)
                            },
                            onFirstFrameRendered: {
                                if currentID == gif.id {
                                    if dwellSession?.postId != gif.id {
                                        dwellSession = AlgoV3DwellSession(postId: gif.id, isImage: gif.isImage, duration: gif.duration)
                                    }
                                    dwellSession?.markFirstFrame()
                                }
                            },
                            onBufferingChanged: { buffering in
                                if currentID == gif.id {
                                    dwellSession?.setBuffering(buffering)
                                }
                            },
                            onPlaybackFailed: {
                                if currentID == gif.id {
                                    dwellSession?.markFailedLoad()
                                }
                            },
                            onScrubRewind: {
                                store.recordScrubRewindSignal(for: gif)
                            },
                            onLongPressDescription: {
                                store.recordLongPressDescriptionSignal(for: gif)
                            },
                            onCarouselCompleted: {
                                store.recordCarouselCompletedSignal(for: gif)
                            },
                            onPinchZoom: {
                                store.recordPinchZoomSignal(for: gif)
                            },
                            onDislike: {
                                handleDislike(gif)
                            },
                            onTuneFeed: {
                                notInterestedTarget = gif
                            },
                            onMoreLikeThis: {
                                handleMoreLikeThis(gif)
                            },
                            onPauseStateChanged: { paused in
                                if currentID == gif.id {
                                    isCurrentCellPaused = paused
                                    if paused { pauseDwellTimer() } else { resumeDwellTimer() }
                                }
                            },
                            onShare: {
                                store.recordShareSignal(for: gif)
                                shareTarget = gif
                            }
                        )
                        .containerRelativeFrame([.horizontal, .vertical])
                        .id(gif.id)
                        .onAppear { model.onItemAppear(gif) }
                    }

                    if model.items.isEmpty || (!model.canLoadMore && !model.isLoading) {
                        FeedStateView(
                            model: model,
                            onOpenCategories: onOpenCategories,
                            onConnectX: onConnectX,
                            onConnectReddit: onConnectReddit,
                            onConnectPixiv: onConnectPixiv
                        )
                        .containerRelativeFrame([.horizontal, .vertical])
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $currentID)
            .background(Color.black)
            .ignoresSafeArea()

            if let toast = dislikeToast {
                HStack(spacing: 10) {
                    Image(systemName: "hand.thumbsdown.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Theme.accentBright)
                    if let tag = toast.tag, toast.autoBlocked {
                        Text(Self.blockedCategoryLabel(for: tag))
                            .font(.system(size: 13, weight: .semibold))
                    } else {
                        Text("Not interested · Tuning feed down")
                            .font(.system(size: 13, weight: .semibold))
                        if let tag = toast.tag {
                            Button {
                                SmartTasteEngine.shared.blockDislikedTag(tag)
                                model.purgeSuppressedItems(afterCurrentID: currentID, purgeUpcomingOF: tag == "gay" || tag == "men" || tag == "trans_man")
                                dislikeToast = (tag: tag, autoBlocked: true)
                            } label: {
                                Text("Hide #\(tag)")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(Theme.accentBright)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .liquidGlassCapsule(tinted: true, active: true)
                            }
                        }
                    }
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .liquidGlassCapsule(tinted: store.data.settings.tintedGlass)
                .padding(.top, 128)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
            if moreLikeThisToast {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Theme.accentBright)
                    Text("More like this · Tuning your upcoming feed")
                        .font(.system(size: 13, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .liquidGlassCapsule(tinted: store.data.settings.tintedGlass)
                .padding(.top, 128)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .sheet(item: $shareTarget) { post in
            ShareItemSheet(gif: post)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $notInterestedTarget) { post in
            GranularNotInterestedSheet(
                gif: post,
                onMoreLikeThis: {
                    notInterestedTarget = nil
                    handleMoreLikeThis(post)
                },
                onLessTag: { tag in
                    notInterestedTarget = nil
                    SmartTasteEngine.shared.blockDislikedTag(tag)
                    model.purgeSuppressedItems(afterCurrentID: currentID, purgeUpcomingOF: tag == "gay" || tag == "men" || tag == "trans_man")
                    showDislikeToast(tag: tag, autoBlocked: true)
                    advanceToNext(from: post.id)
                },
                onHideCreator: { creator in
                    notInterestedTarget = nil
                    SmartTasteEngine.shared.muteCreatorOnly(creator)
                    model.removeDisliked(post)
                    showDislikeToast(tag: "@\(creator)", autoBlocked: true)
                },
                onSkipClip: {
                    notInterestedTarget = nil
                    handleDislike(post)
                }
            )
            .presentationDetents([.medium])
            .presentationDragIndicator(.visible)
            .environmentObject(store)
        }
        .onChange(of: shareTarget != nil) { _, open in
            if open { pauseDwellTimer() } else { resumeDwellTimer() }
        }
        .onChange(of: notInterestedTarget != nil) { _, open in
            if open { pauseDwellTimer() } else { resumeDwellTimer() }
        }
        .onChange(of: scenePhase) { _, p in
            if p == .active {
                dwellSession?.setBackgrounded(false)
                resumeDwellTimer()
            } else {
                // Phase 2: Save Instant-Start Snapshot (next 8 ranked ForYou posts) on background
                model.saveInstantStartSnapshot(currentID: currentID)
                // Phase 1: Left the app < 2s after first frame (-1 weak signal)
                if var sess = dwellSession, sess.firstFrameAt != nil, !sess.failedLoad,
                   let curID = currentID, let curPost = model.items.first(where: { $0.id == curID }) {
                    let eff = sess.finalizeEffectiveWatch()
                    if eff < 2.0 {
                        store.recordLeftAppEarlySignal(for: curPost)
                    }
                }
                dwellSession?.setBackgrounded(true)
                pauseDwellTimer()
            }
        }
        .onChange(of: isVisible) { _, vis in
            if vis { resumeDwellTimer() } else { pauseDwellTimer() }
        }
        .onAppear {
            onScreen = true
            resumeDwellTimer()
            scheduleAutoScrollTimer()
        }
        .onDisappear {
            onScreen = false
            pauseDwellTimer()
            autoScrollTask?.cancel()
        }
        .task {
            if model.items.isEmpty { await model.loadMore() }
            fixCurrent()
        }
        .onChange(of: model.items.count) { _, _ in
            fixCurrent()
            preloadUpcoming()
        }
        .onChange(of: store.data.settings.autoScroll) { _, _ in scheduleAutoScrollTimer() }
        .onChange(of: store.data.settings.autoScrollDelay) { _, _ in scheduleAutoScrollTimer() }
        .onChange(of: store.data.settings.playVideosToEnd) { _, _ in scheduleAutoScrollTimer() }
        .onChange(of: currentID) { old, new in
            let newPost = new.flatMap { nid in model.items.first(where: { $0.id == nid }) }
            let dwellInfo = consumeAndResetDwell(nextPost: newPost)
            let wasAutoScrolling = store.data.settings.autoScroll
            let prevVisitedIdx = lastVisitedIndex
            let newIdx = new.flatMap { nid in model.items.firstIndex(where: { $0.id == nid }) }
            if let newIdx { lastVisitedIndex = newIdx }

            preloadUpcoming()
            scheduleAutoScrollTimer()
            model.prefetchIfNeeded(currentID: new)
            Task { @MainActor in
                // Yield briefly so scroll-snap animation completes before mutating UserStore
                try? await Task.sleep(nanoseconds: 50_000_000)
                if let old {
                    if let oldPost = model.items.first(where: { $0.id == old }) {
                        store.markSeen(oldPost)
                        // Phase 1: Stall-corrected dwell (never penalizes failed loads or unrendered black frames)
                        store.recordStallCorrectedDwell(
                            for: oldPost,
                            effectiveWatch: dwellInfo.effectiveWatch,
                            firstFrameRendered: dwellInfo.firstFrameRendered,
                            failedLoad: dwellInfo.failedLoad,
                            isAutoScroll: wasAutoScrolling
                        )
                    } else {
                        store.markSeen(old)
                    }
                }
                if let new {
                    if let newPost {
                        store.markSeen(newPost)
                        // Phase 1: Swipe-Back detection (+7 strongest scroll intent signal!)
                        if let prevIdx = prevVisitedIdx, let curIdx = newIdx, curIdx < prevIdx {
                            store.recordSwipeBackSignal(for: newPost)
                        }
                    } else {
                        store.markSeen(new)
                    }
                    if old != nil {
                        let key = model.source.swipeKey
                        store.recordSwipe(kind: key.kind, name: key.name, displayTitle: model.source.displayTitle, postID: new)
                    }
                }
            }
        }
    }

    private func showDislikeToast(tag: String?, autoBlocked: Bool) {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
            dislikeToast = (tag: tag, autoBlocked: autoBlocked)
        }
        dislikeToastTask?.cancel()
        dislikeToastTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_800_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) { dislikeToast = nil }
        }
    }

    private func handleMoreLikeThis(_ gif: Gif) {
        store.recordMoreLikeThisSignal(for: gif)
        if LicenseManager.shared.algoConfig.enabled {
            model.injectMoreLikeThis(anchor: gif, currentID: currentID)
        } else {
            model.refreshTailForUpdatedTaste(currentID: currentID)
        }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
            moreLikeThisToast = true
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_400_000_000)
            withAnimation(.easeOut(duration: 0.2)) { moreLikeThisToast = false }
        }
    }

    private func preloadUpcoming() {
        guard let curID = currentID,
              let idx = model.items.firstIndex(where: { $0.id == curID }),
              idx + 1 < model.items.count else { return }
        let upcoming = Array(model.items[(idx + 1)...].prefix(5))
        let hd = store.data.settings.hd
        VideoPreloader.shared.preload(gifs: upcoming, hd: hd)
        VideoPreloader.shared.warmUpcomingOnVPS(gifs: upcoming, hd: hd)
        for item in upcoming.prefix(3) {
            if item.isLongVideoPost && VideoPreloader.shared.shouldPreloadLongVideo(item.id) {
                Task.detached(priority: .utility) {
                    _ = await LongVideoAPI.shared.resolvePlayableURLs(for: item)
                }
            } else if item.isRule34VideoPost {
                Task.detached(priority: .utility) {
                    _ = await Rule34VideoAPI.shared.resolveVideo(for: item, hd: hd)
                }
            }
        }
    }

    private static func blockedCategoryLabel(for tag: String) -> String {
        switch tag.lowercased() {
        case "gay", "men", "man":
            return "Blocked Men / Gay from feeds"
        case "trans_man":
            return "Blocked Trans Men from feeds"
        case "trans_woman":
            return "Blocked Trans Women from feeds"
        case "nonbinary":
            return "Blocked Nonbinary from feeds"
        default:
            return "Blocked #\(tag) from feeds"
        }
    }

    private func handleDislike(_ gif: Gif) {
        let outcome = store.dislike(gif)
        let purgeUpcomingOF = !outcome.newlyHiddenGenders.isEmpty
        let currentIdx = model.items.firstIndex(where: { $0.id == gif.id })
        withAnimation(.easeInOut(duration: 0.22)) {
            model.removeDisliked(gif, purgeUpcomingOF: purgeUpcomingOF)
            if let currentIdx, currentIdx < model.items.count {
                currentID = model.items[currentIdx].id
            } else {
                currentID = model.items.first?.id
            }
        }
        if model.items.count < 10 && model.canLoadMore {
            Task { await model.loadMore() }
        }
        dislikeToastTask?.cancel()
        withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
            if let autoTag = outcome.autoSuppressedTag {
                dislikeToast = (tag: autoTag, autoBlocked: true)
            } else {
                dislikeToast = (tag: outcome.primaryTag, autoBlocked: false)
            }
        }

        // For OnlyFans posts (where cum.st omits creator gender from /posts), resolve creator gender live
        // so male / gay / other categories are hidden immediately and purged from the upcoming queue.
        if gif.isOnlyFansPost {
            Task {
                if let creator = await OnlyFansAPI.shared.lookupCreator(
                    creatorId: MediaMetaRegistry.creatorId(for: gif.id),
                    creatorName: gif.author
                ) {
                    let res = store.applyCreatorDislikeResolution(
                        for: gif,
                        gender: creator.gender,
                        creatorTags: creator.creatorTags ?? []
                    )
                    let newlyHidGender = !res.newlyHiddenGenders.isEmpty
                    if newlyHidGender || res.autoSuppressedTag != nil {
                        if newlyHidGender,
                           let cur = currentID,
                           let curItem = model.items.first(where: { $0.id == cur }),
                           curItem.isOnlyFansPost {
                            if let curCreator = await OnlyFansAPI.shared.lookupCreator(
                                creatorId: MediaMetaRegistry.creatorId(for: curItem.id),
                                creatorName: curItem.author
                            ) {
                                MediaMetaRegistry.register(
                                    postId: curItem.id,
                                    tags: curCreator.creatorTags ?? [],
                                    creatorGender: curCreator.gender,
                                    creatorId: curCreator.id,
                                    creatorName: curCreator.name
                                )
                            }
                        }
                        withAnimation(.easeInOut(duration: 0.2)) {
                            let curIdxBefore = currentID.flatMap { id in model.items.firstIndex(where: { $0.id == id }) }
                            model.purgeSuppressedItems(afterCurrentID: currentID, purgeUpcomingOF: newlyHidGender)
                            if let cur = currentID, !model.items.contains(where: { $0.id == cur }) {
                                if let curIdxBefore, curIdxBefore < model.items.count {
                                    currentID = model.items[curIdxBefore].id
                                } else {
                                    currentID = model.items.last?.id ?? model.items.first?.id
                                }
                            }
                        }
                        if model.items.count < 10 && model.canLoadMore {
                            await model.loadMore()
                        }
                        if let autoTag = res.autoSuppressedTag {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                                dislikeToast = (tag: autoTag, autoBlocked: true)
                            }
                        }
                    }
                }
            }
        }

        dislikeToastTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_600_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                dislikeToast = nil
            }
        }
    }

    private func scheduleAutoScrollTimer() {
        autoScrollTask?.cancel()
        guard onScreen, isVisible, store.data.settings.autoScroll else { return }
        guard let curID = currentID, let curGif = model.items.first(where: { $0.id == curID }) else { return }
        if store.data.settings.playVideosToEnd && !curGif.isImage { return }

        let delay = max(3, store.data.settings.autoScrollDelay)
        autoScrollTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000_000)
            guard !Task.isCancelled else { return }
            advanceToNext(from: curID)
        }
    }

    private func advanceToNext(from id: String) {
        guard let idx = model.items.firstIndex(where: { $0.id == id }),
              idx + 1 < model.items.count else { return }
        withAnimation(.easeInOut(duration: 0.28)) {
            currentID = model.items[idx + 1].id
        }
    }

    private func fixCurrent() {
        if currentID == nil || !model.items.contains(where: { $0.id == currentID }) {
            if let firstID = model.items.first?.id {
                currentID = firstID
                store.markSeen(firstID)
            }
        }
    }
}

struct FeedStateView: View {
    @ObservedObject var model: FeedModel
    var onOpenCategories: () -> Void
    var onConnectX: () -> Void
    var onConnectReddit: () -> Void = {}
    var onConnectPixiv: () -> Void = {}
    @EnvironmentObject var store: UserStore

    var body: some View {
        VStack(spacing: 16) {
            if model.source.isXFeed && !store.data.xSession.isConnected {
                ZStack {
                    Circle()
                        .fill(Color.white.opacity(0.14))
                        .frame(width: 68, height: 68)
                        .overlay(Circle().stroke(Color.white.opacity(0.28), lineWidth: 1))
                    Text("𝕏")
                        .font(.system(size: 32, weight: .black))
                }
                Text("Connect Personal X")
                    .font(.title3.bold())
                Text("Sign in once to stream your X For You, Following, Bookmarks, and 18+ creator videos.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 36)
                Button(action: onConnectX) {
                    Text("Sign in with X")
                        .font(.subheadline.bold())
                        .padding(.horizontal, 26)
                        .padding(.vertical, 12)
                        .liquidGlassCapsule(tinted: true, active: true)
                }
            } else if model.source.isRedditPersonalFeed && !store.data.redditSession.isConnected {
                ZStack {
                    Circle()
                        .fill(Color(red: 1.0, green: 0.27, blue: 0.0))
                        .frame(width: 68, height: 68)
                    Text("r/")
                        .font(.system(size: 28, weight: .black, design: .rounded))
                        .foregroundStyle(.white)
                }
                Text("Connect Personal Reddit")
                    .font(.title3.bold())
                Text("Sign in once to browse your personal Reddit Home, Popular, Saved & Upvoted feeds without affecting your regular For You.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 36)
                Button(action: onConnectReddit) {
                    Text("Sign in with Reddit")
                        .font(.subheadline.bold())
                        .padding(.horizontal, 26)
                        .padding(.vertical, 12)
                        .liquidGlassCapsule(tinted: true, active: true)
                }
            } else if model.isSwitching || model.isLoading {
                ProgressView()
                    .tint(Theme.accent)
                    .controlSize(.large)
                if model.source.isXFeed || model.source.isRule34Feed || model.source.isPixivFeed {
                    Text("Loading \(model.source.displayTitle)...")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.6))
                }
            } else if model.source.requiresPixivAuth && !store.data.pixivSession.isConnected {
                ZStack {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(Color(red: 0.0, green: 0.588, blue: 0.98))
                        .frame(width: 68, height: 68)
                    Text("P")
                        .font(.system(size: 32, weight: .black, design: .rounded))
                        .foregroundStyle(.white)
                }
                Text("Connect Pixiv & FANBOX")
                    .font(.title3.bold())
                Text("Sign in once to unlock R-18 Pixiv illustrations, Ugoira animations, Following, Bookmarks, and FANBOX.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 36)
                Button(action: onConnectPixiv) {
                    Text("Sign in with Pixiv")
                        .font(.subheadline.bold())
                        .padding(.horizontal, 26)
                        .padding(.vertical, 12)
                        .liquidGlassCapsule(tinted: true, active: true)
                }
            } else if let err = model.errorText {
                Image(systemName: "wifi.exclamationmark")
                    .font(.system(size: 36, weight: .light))
                    .foregroundStyle(Theme.accent)
                Text(err)
                    .font(.subheadline)
                    .foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
                Button {
                    Task { await model.refresh(rotateCursor: true) }
                } label: {
                    Text("Retry")
                        .font(.subheadline.bold())
                        .padding(.horizontal, 24)
                        .padding(.vertical, 11)
                        .liquidGlassCapsule(tinted: true, active: true)
                }
            } else {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 38))
                    .foregroundStyle(Theme.accent)
                Text("Rotate More Videos")
                    .font(.headline)
                HStack(spacing: 10) {
                    Button {
                        Task { await model.refresh(rotateCursor: true) }
                    } label: {
                        Text("Load Fresh Batch")
                            .font(.subheadline.bold())
                            .padding(.horizontal, 20)
                            .padding(.vertical, 11)
                            .liquidGlassCapsule(tinted: true, active: true)
                    }
                    Button {
                        onOpenCategories()
                    } label: {
                        Text("Browse")
                            .font(.subheadline.bold())
                            .padding(.horizontal, 22)
                            .padding(.vertical, 11)
                            .liquidGlassCapsule(tinted: true)
                    }
                }
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
        .onAppear { Task { await model.loadMore() } }
    }
}

// MARK: - Exact gooned.app Reel Cell (Collapsible Controls, Proper Video Fit, Offline Download, Hold for Details)

struct GoonedReelCell: View {
    let gif: Gif
    let isActive: Bool
    var isCurrentPage: Bool = true
    let sort: FeedSort
    var onSelectSort: (FeedSort) -> Void
    var onOpenCategories: () -> Void
    var onShuffle: () -> Void
    var onSelectSubreddit: (String) -> Void
    var onSelectUser: (String) -> Void
    var onSelectXUser: (String) -> Void
    var onSelectRule34Tag: (String) -> Void
    var onSelectOFCreator: (String, String) -> Void
    var onSelectPixivUser: (String, String) -> Void = { _, _ in }
    var onSelectFanboxCreator: (String, String) -> Void = { _, _ in }
    var onSelectEromeUser: (String) -> Void = { _ in }
    var onSelectRule34VideoArtist: (String) -> Void = { _ in }
    var onSelectRule34VideoMember: (String, String) -> Void = { _, _ in }
    var onClipFinished: () -> Void
    var onLoopCounted: (Int) -> Void = { _ in }
    var onFirstFrameRendered: () -> Void = {}
    var onBufferingChanged: (Bool) -> Void = { _ in }
    var onPlaybackFailed: () -> Void = {}
    var onScrubRewind: () -> Void = {}
    var onLongPressDescription: () -> Void = {}
    var onCarouselCompleted: () -> Void = {}
    var onPinchZoom: () -> Void = {}
    var onDislike: () -> Void = {}
    var onTuneFeed: () -> Void = {}
    var onMoreLikeThis: () -> Void = {}
    var onPauseStateChanged: (Bool) -> Void = { _ in }
    var onShare: () -> Void = {}

    @EnvironmentObject var store: UserStore
    @EnvironmentObject var app: AppState
    @ObservedObject private var offline = OfflineManager.shared
    @StateObject private var player = PlayerModel()
    @State private var userPaused = false
    @State private var showHeart = false
    @State private var skipIndicator: Int? = nil // -5 or +5
    @State private var isHolding = false
    @State private var speedLocked2x = false
    @State private var showMoreSheet = false
    @State private var isScrubbing = false
    @State private var isBarScrubbing = false
    @State private var scrubStartSeconds: Double = 0
    @State private var scrubTargetSeconds: Double = 0
    @State private var scrubDuration: Double = 0
    @State private var scrubWasPlaying = false
    @State private var localFitOverride: Bool? = nil
    @State private var albumItems: [AlbumMediaItem] = []
    @State private var albumIndex: Int = 0
    @State private var albumScrollIndex: Int? = 0
    @State private var activateTask: Task<Void, Never>? = nil
    @State private var cellLoopCount: Int = 0
    @State private var didEmitScrub: Bool = false
    @State private var didEmitLongPress: Bool = false
    @State private var didEmitCarouselDone: Bool = false
    @State private var didEmitPinchZoom: Bool = false

    private var shouldPlay: Bool { isActive && !app.isLocked && !userPaused && !showMoreSheet }
    private var isShowingImage: Bool {
        if albumItems.indices.contains(albumIndex) {
            return !albumItems[albumIndex].isVideo
        }
        return gif.isImage
    }
    private var activeDownloadGif: Gif {
        guard albumItems.count > 1, albumItems.indices.contains(albumIndex) else { return gif }
        let item = albumItems[albumIndex]
        return Gif(
            id: "\(gif.id)_item_\(albumIndex)",
            title: "\(gif.title ?? "Erome") (\(albumIndex + 1)/\(albumItems.count))",
            author: gif.author,
            subreddit: gif.subreddit,
            upvotes: gif.upvotes,
            duration: nil,
            width: gif.width,
            height: gif.height,
            mediaType: item.isVideo ? "video" : "image",
            mediaUrl: item.url.absoluteString,
            muxedUrl: nil,
            muxedUrlHd: nil,
            hlsUrl: nil,
            posterUrl: (item.posterURL ?? gif.posterURL)?.absoluteString,
            thumbnailUrl: (item.posterURL ?? gif.thumbURL)?.absoluteString,
            sourceUrl: gif.sourceUrl,
            permalink: gif.permalink,
            createdUtc: gif.createdUtc
        )
    }
    private var liked: Bool { store.isLiked(gif) }
    private var downloaded: Bool { offline.isDownloaded(activeDownloadGif) }
    private var downloadProgress: Double? { offline.activeDownloads[activeDownloadGif.id] }
    private var tinted: Bool { store.data.settings.tintedGlass }
    private var collapsed: Bool { store.data.settings.controlsCollapsed }

    private var fill: Bool {
        let fitMode = localFitOverride ?? store.data.settings.videoFitScreen
        if fitMode { return false }
        let ratio = player.detectedAspect ?? gif.knownAspect
        guard let ratio else { return false }
        return ratio < 0.68
    }

    private var isFanboxPost: Bool {
        gif.id.hasPrefix("fanbox_") || (gif.subreddit?.lowercased() == "fanbox") || (gif.sourceUrl?.contains("fanbox.cc") == true)
    }

    private var isEromePost: Bool {
        gif.id.hasPrefix("lv_er_")
    }

    private var eromeUsername: String? {
        guard isEromePost, let raw = gif.author?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty, raw.caseInsensitiveCompare("Erome") != .orderedSame else { return nil }
        return raw.replacingOccurrences(of: "@", with: "")
    }

    private var r34VideoArtistSlug: String? {
        guard gif.isRule34VideoPost else { return nil }
        guard let slug = MediaMetaRegistry.creatorId(for: gif.id)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !slug.isEmpty else { return nil }
        return slug
    }

    private var r34VideoDisplayName: String? {
        guard gif.isRule34VideoPost else { return nil }
        if let name = MediaMetaRegistry.creatorName(for: gif.id)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !name.isEmpty, name.lowercased() != "rule34video" {
            return name
        }
        return r34VideoArtistSlug
    }

    private func openRule34VideoCreator() {
        guard let cid = r34VideoArtistSlug else {
            showMoreSheet = true
            return
        }
        if cid.allSatisfy(\.isNumber) {
            onSelectRule34VideoMember(cid, r34VideoDisplayName ?? "Uploader")
        } else {
            onSelectRule34VideoArtist(cid)
        }
    }

    private static var windowSafeAreaInsets: UIEdgeInsets {
        for scene in UIApplication.shared.connectedScenes {
            if let ws = scene as? UIWindowScene,
               let win = ws.windows.first(where: \.isKeyWindow) ?? ws.windows.first {
                return win.safeAreaInsets
            }
        }
        return .zero
    }

    private var isFollowed: Bool {
        if gif.isPixivPost || gif.isRule34Post {
            return false
        }
        if gif.isOnlyFansPost {
            return store.isFollowingOFCreator(id: gif.onlyFansCreatorId, handle: gif.author)
        }
        if gif.isXPost, let u = gif.author {
            return store.isFollowingXUser(u)
        }
        if let sub = gif.subreddit, store.isFollowingSubreddit(sub) { return true }
        if let u = gif.author, store.isFollowingUser(u) { return true }
        return false
    }

    var body: some View {
        GeometryReader { geo in
            let isLandscape = geo.size.width > geo.size.height
            let winInsets = Self.windowSafeAreaInsets
            let safeBottom = max(geo.safeAreaInsets.bottom, winInsets.bottom)
            let safeTop = max(geo.safeAreaInsets.top, winInsets.top)
            ZStack {
                Color.black
                mediaView(geo.size, safeTop: safeTop)
                    .simultaneousGesture(
                        TapGesture(count: 2).onEnded {
                            if isShowingImage { triggerDoubleTapLike() }
                        }
                    )
                    .simultaneousGesture(
                        MagnificationGesture().onEnded { scale in
                            if isShowingImage && scale > 1.15 && !didEmitPinchZoom {
                                didEmitPinchZoom = true
                                onPinchZoom()
                            }
                        }
                    )
                    .onLongPressGesture(minimumDuration: 0.25, maximumDistance: 24, pressing: { pressing in
                        guard isShowingImage else { return }
                        if pressing {
                            if !isHolding {
                                withAnimation(.easeInOut(duration: 0.14)) { isHolding = true }
                            }
                        } else if isHolding {
                            withAnimation(.easeInOut(duration: 0.14)) { isHolding = false }
                        }
                    }, perform: {})

                if !isShowingImage {
                    gestureZones(size: geo.size)
                }

                if userPaused && !isHolding {
                    Circle()
                        .fill(.black.opacity(0.42))
                        .frame(width: 68, height: 68)
                        .overlay(
                            Image(systemName: "play.fill")
                                .font(.system(size: 28))
                                .foregroundStyle(.white)
                                .offset(x: 2)
                        )
                        .allowsHitTesting(false)
                }

                if showHeart {
                    Image(systemName: "heart.fill")
                        .font(.system(size: 104))
                        .foregroundStyle(Theme.accent)
                        .shadow(color: Theme.accent.opacity(0.6), radius: 18)
                        .transition(.scale.combined(with: .opacity))
                        .allowsHitTesting(false)
                }

                if let skip = skipIndicator {
                    HStack {
                        if skip > 0 { Spacer() }
                        VStack(spacing: 4) {
                            let stepMag = abs(skip)
                            Image(systemName: skip < 0 ? (stepMag >= 10 ? "gobackward.10" : "gobackward.5") : (stepMag >= 10 ? "goforward.10" : "goforward.5"))
                                .font(.system(size: 28, weight: .bold))
                            Text(skip < 0 ? "-\(stepMag)s" : "+\(stepMag)s")
                                .font(.caption.bold())
                        }
                        .foregroundStyle(.white)
                        .padding(18)
                        .background(.black.opacity(0.50), in: Circle())
                        .padding(.horizontal, 42)
                        if skip < 0 { Spacer() }
                    }
                    .transition(.scale.combined(with: .opacity))
                    .allowsHitTesting(false)
                }

                if speedLocked2x && !gif.isImage && !isHolding {
                    VStack {
                        HStack(spacing: 6) {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 11, weight: .bold))
                            Text("2x Locked · Tap to Unlock")
                                .font(.system(size: 12.5, weight: .bold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .liquidGlassCapsule(tinted: true, active: true)
                        .padding(.top, max(safeTop + 68, 124))
                        Spacer()
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }

                if isScrubbing && !isShowingImage {
                    VStack(spacing: 12) {
                        Spacer()
                        VStack(spacing: 8) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .fill(Color.black.opacity(0.65))
                                if let preview = player.scrubPreviewImage {
                                    Image(uiImage: preview)
                                        .resizable()
                                        .aspectRatio(contentMode: .fill)
                                        .frame(width: 112, height: 156)
                                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                } else if let poster = gif.posterURL {
                                    RemoteImageView(url: poster, fallbackURLs: gif.posterFallbackURLs, fill: true, showSpinnerOnLoad: false, maxPixelSize: 240)
                                        .frame(width: 112, height: 156)
                                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                } else {
                                    Image(systemName: "film")
                                        .font(.system(size: 28))
                                        .foregroundStyle(.white.opacity(0.6))
                                }
                            }
                            .frame(width: 112, height: 156)
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(Color.white.opacity(0.35), lineWidth: 1)
                            )

                            let delta = Int((scrubTargetSeconds - scrubStartSeconds).rounded())
                            let deltaStr = delta == 0 ? "" : (delta > 0 ? "  +\(delta)s" : "  \(delta)s")
                            Text("\(formatTime(scrubTargetSeconds)) / \(formatTime(scrubDuration))\(deltaStr)")
                                .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5)
                                .liquidGlassCapsule(tinted: tinted)
                        }
                        .padding(10)
                        .liquidGlassCard(cornerRadius: 18, tinted: tinted)

                        GeometryReader { barGeo in
                            let ratio = scrubDuration > 0 ? min(max(scrubTargetSeconds / scrubDuration, 0), 1) : 0
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.28)).frame(height: 6)
                                Capsule().fill(Theme.accentBright).frame(width: max(6, barGeo.size.width * ratio), height: 6)
                            }
                        }
                        .frame(height: 6)
                        .padding(.horizontal, 22)
                        .padding(.bottom, safeBottom + 92)
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity)
                } else if isHolding {
                    holdDetailsHUD(safeTop: safeTop, safeBottom: safeBottom)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                } else if collapsed {
                    // Collapsed Clean View: Bottom UI pushed down out of the way
                    VStack(spacing: 6) {
                        Spacer()

                        HStack(spacing: 8) {
                            Button {
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                                    store.data.settings.controlsCollapsed = false
                                }
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "chevron.up")
                                        .font(.system(size: 11, weight: .bold))
                                    Text("Controls")
                                        .font(.system(size: 12, weight: .semibold))
                                }
                                .foregroundStyle(.white.opacity(0.85))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .liquidGlassCapsule(tinted: tinted)
                            }
                            .buttonStyle(ScalePressButtonStyle())

                            if isLandscape || gif.isLongVideoPost || ((player.detectedAspect ?? gif.knownAspect ?? 0) > 1.15) {
                                Button {
                                    toggleLongOrientation(currentlyLandscape: isLandscape)
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: isLandscape ? "iphone" : "iphone.landscape")
                                            .font(.system(size: 11, weight: .bold))
                                        Text(isLandscape ? "Portrait" : "Full Wide")
                                            .font(.system(size: 12, weight: .semibold))
                                    }
                                    .foregroundStyle(.white.opacity(0.9))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .liquidGlassCapsule(tinted: tinted, active: isLandscape)
                                }
                                .buttonStyle(ScalePressButtonStyle())
                            }

                            Spacer()

                            HStack(spacing: 8) {
                                Button {
                                    offline.toggleDownload(activeDownloadGif)
                                } label: {
                                    Image(systemName: downloaded ? "checkmark.circle.fill" : "arrow.down.to.line")
                                        .font(.system(size: 13, weight: .bold))
                                        .foregroundStyle(downloaded ? Theme.accentBright : .white.opacity(0.85))
                                        .frame(width: 34, height: 34)
                                        .liquidGlassCircle(tinted: tinted)
                                }

                                Button {
                                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                    store.toggleLike(gif)
                                } label: {
                                    Image(systemName: "heart.fill")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(liked ? Theme.accent : .white.opacity(0.85))
                                        .frame(width: 34, height: 34)
                                        .liquidGlassCircle(tinted: tinted)
                                }

                                Button {
                                    store.data.settings.muted.toggle()
                                    UserStore.configureAudioSession(muted: store.data.settings.muted)
                                    if !store.data.settings.muted {
                                        store.recordUnmuteSignal(for: gif)
                                    }
                                } label: {
                                    Image(systemName: store.data.settings.muted ? "speaker.slash" : "speaker.wave.2")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(.white.opacity(0.85))
                                        .frame(width: 34, height: 34)
                                        .liquidGlassCircle(tinted: tinted)
                                }
                            }
                        }
                        .padding(.horizontal, isLandscape ? 24 : 14)

                        scrubberBar(width: geo.size.width)
                    }
                    .padding(.bottom, isLandscape ? 10 : max(safeBottom + 8, 18))
                    .foregroundStyle(.white)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                } else {
                    VStack(spacing: 10) {
                        Spacer()

                        HStack(alignment: .bottom) {
                            VStack(alignment: .leading, spacing: 8) {
                                if gif.isLongVideoPost || isLandscape || ((player.detectedAspect ?? gif.knownAspect ?? 0) > 1.15) {
                                    HStack(spacing: 8) {
                                        if gif.isLongVideoPost {
                                            HStack(spacing: 5) {
                                                Image(systemName: "play.rectangle.fill")
                                                    .font(.system(size: 11, weight: .bold))
                                                    .foregroundStyle(Theme.accentBright)
                                                Text(gif.longVideoSiteLabel ?? "LONG")
                                                    .font(.system(size: 11, weight: .black, design: .rounded))
                                                let dur = gif.duration ?? (player.durationSeconds > 0 ? player.durationSeconds : nil)
                                                if let dur, dur > 0 {
                                                    Text("· \(formatTime(dur))")
                                                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                                        .foregroundStyle(.white.opacity(0.75))
                                                }
                                            }
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 6)
                                            .liquidGlassCapsule(tinted: tinted)
                                        }

                                        Button {
                                            toggleLongOrientation(currentlyLandscape: isLandscape)
                                        } label: {
                                            HStack(spacing: 4) {
                                                Image(systemName: isLandscape ? "iphone" : "iphone.landscape")
                                                    .font(.system(size: 11, weight: .bold))
                                                Text(isLandscape ? "Portrait" : "Full Wide")
                                                    .font(.system(size: 11, weight: .semibold))
                                            }
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 6)
                                            .liquidGlassCapsule(tinted: tinted, active: isLandscape)
                                        }
                                        .buttonStyle(ScalePressButtonStyle())
                                    }
                                }
                                if let eromeUser = eromeUsername {
                                    Button {
                                        onSelectEromeUser(eromeUser)
                                    } label: {
                                        HStack(spacing: 5) {
                                            Image(systemName: "person.circle.fill")
                                                .font(.system(size: 11, weight: .bold))
                                                .foregroundStyle(Theme.accentBright)
                                            Text("@\(eromeUser)")
                                                .font(.system(size: 12, weight: .bold))
                                                .lineLimit(1)
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .liquidGlassCapsule(tinted: tinted)
                                    }
                                    .buttonStyle(ScalePressButtonStyle())
                                } else if let displayName = r34VideoDisplayName {
                                    Button {
                                        openRule34VideoCreator()
                                    } label: {
                                        HStack(spacing: 5) {
                                            Image(systemName: "person.circle.fill")
                                                .font(.system(size: 11, weight: .bold))
                                                .foregroundStyle(Theme.accentBright)
                                            Text("@\(displayName)")
                                                .font(.system(size: 12, weight: .bold))
                                                .lineLimit(1)
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .liquidGlassCapsule(tinted: tinted)
                                    }
                                    .buttonStyle(ScalePressButtonStyle())
                                }
                                leftControlCluster
                            }
                            Spacer()
                            rightActionStack
                        }
                        .padding(.horizontal, isLandscape ? 28 : 14)

                        scrubberBar(width: geo.size.width)
                    }
                    .padding(.bottom, isLandscape ? 14 : safeBottom + 84)
                    .foregroundStyle(.white)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .onChange(of: isLandscape) { _, nowLandscape in
                guard isActive else { return }
                withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) {
                    store.data.settings.controlsCollapsed = nowLandscape
                }
            }
        }
        .sheet(isPresented: $showMoreSheet) {
            PostMoreSheet(
                gif: gif,
                onSelectSubreddit: { sub in
                    showMoreSheet = false
                    onSelectSubreddit(sub)
                },
                onSelectUser: { u in
                    showMoreSheet = false
                    onSelectUser(u)
                },
                onSelectXUser: { u in
                    showMoreSheet = false
                    onSelectXUser(u)
                },
                onSelectRule34Tag: { tag in
                    showMoreSheet = false
                    onSelectRule34Tag(tag)
                },
                onSelectOFCreator: { cid, handle in
                    showMoreSheet = false
                    onSelectOFCreator(cid, handle)
                },
                onSelectPixivUser: { uid, name in
                    showMoreSheet = false
                    onSelectPixivUser(uid, name)
                },
                onSelectFanboxCreator: { cid, name in
                    showMoreSheet = false
                    onSelectFanboxCreator(cid, name)
                },
                onSelectEromeUser: { u in
                    showMoreSheet = false
                    onSelectEromeUser(u)
                },
                onSelectRule34VideoArtist: { slug in
                    showMoreSheet = false
                    onSelectRule34VideoArtist(slug)
                },
                onSelectRule34VideoMember: { mid, name in
                    showMoreSheet = false
                    onSelectRule34VideoMember(mid, name)
                },
                onDislike: {
                    showMoreSheet = false
                    onDislike()
                },
                onMoreLikeThis: {
                    showMoreSheet = false
                    onMoreLikeThis()
                },
                onShare: {
                    showMoreSheet = false
                    onShare()
                }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .onAppear {
            attachPlayerCallbacks()
            let preloadedAlbum = MediaMetaRegistry.albumItems(for: gif.id)
            if !preloadedAlbum.isEmpty {
                albumItems = preloadedAlbum
            }
            if isCurrentPage {
                scheduleActivePrepare()
                if isShowingImage { onFirstFrameRendered() }
            }
        }
        .onDisappear {
            activateTask?.cancel()
            activateTask = nil
            player.teardown()
            userPaused = false
            isHolding = false
            speedLocked2x = false
            localFitOverride = nil
            albumItems = []
            albumIndex = 0
            albumScrollIndex = 0
            cellLoopCount = 0
            didEmitScrub = false
            didEmitLongPress = false
            didEmitCarouselDone = false
            didEmitPinchZoom = false
        }
        .onChange(of: isCurrentPage) { _, nowCurrent in
            if nowCurrent {
                cellLoopCount = 0
                didEmitScrub = false
                didEmitLongPress = false
                didEmitCarouselDone = false
                didEmitPinchZoom = false
                scheduleActivePrepare()
                if isShowingImage { onFirstFrameRendered() }
            } else {
                activateTask?.cancel()
                activateTask = nil
                speedLocked2x = false
                player.teardown()
            }
        }
        .onChange(of: isActive) { _, nowActive in
            if nowActive && !player.isReady && activateTask == nil {
                scheduleActivePrepare()
            } else if !nowActive {
                speedLocked2x = false
                player.pause()
            }
        }
        .onChange(of: shouldPlay) { _, _ in
            if !isActive { speedLocked2x = false }
            syncPlayback()
        }
        .onChange(of: store.data.settings.muted) { _, m in
            player.setMuted(m)
        }
        .onChange(of: userPaused) { _, p in
            onPauseStateChanged(p || showMoreSheet)
        }
        .onChange(of: showMoreSheet) { _, open in
            onPauseStateChanged(userPaused || open)
            if open && !didEmitLongPress {
                didEmitLongPress = true
                onLongPressDescription()
            }
        }
    }

    private func attachPlayerCallbacks() {
        player.onClipEnded = { [onLoopCounted, onClipFinished] in
            cellLoopCount += 1
            onLoopCounted(cellLoopCount)
            onClipFinished()
        }
        player.onFirstFrameRendered = onFirstFrameRendered
        player.onBufferingChanged = onBufferingChanged
        player.onPlaybackFailed = onPlaybackFailed
    }

    private func scheduleActivePrepare(forceRefresh: Bool = false) {
        activateTask?.cancel()
        activateTask = Task { @MainActor in
            defer {
                if !Task.isCancelled { activateTask = nil }
            }
            guard !Task.isCancelled, isActive else { return }
            if forceRefresh {
                player.teardown()
            }
            attachPlayerCallbacks()
            player.setMuted(store.data.settings.muted)
            if !gif.isImage {
                let urls = forceRefresh && (gif.isLongVideoPost || gif.isRule34VideoPost)
                    ? []
                    : gif.allVideoURLs(hd: store.data.settings.hd)
                if !urls.isEmpty {
                    player.prepare(urls: urls)
                    syncPlayback()
                }
                if gif.isLongVideoPost {
                    let resolved = await LongVideoAPI.shared.resolvePlayableURLs(for: gif, forceRefresh: forceRefresh)
                    guard !Task.isCancelled, isActive else { return }
                    let album = MediaMetaRegistry.albumItems(for: gif.id)
                    if !album.isEmpty {
                        albumItems = album
                    }
                    if album.indices.contains(albumIndex), !album[albumIndex].isVideo {
                        player.pause()
                        player.allFailed = false
                    } else if album.count > 1, album.indices.contains(albumIndex), album[albumIndex].isVideo {
                        player.updateCandidateURLs([album[albumIndex].url], forceReload: forceRefresh)
                        if shouldPlay { player.play() }
                    } else if album.first?.isVideo == false {
                        player.pause()
                        player.allFailed = false
                    } else if !resolved.isEmpty {
                        player.updateCandidateURLs(resolved, forceReload: forceRefresh)
                        if shouldPlay { player.play() }
                    } else if !album.isEmpty {
                        player.allFailed = false
                    } else if urls.isEmpty {
                        player.allFailed = true
                    }
                } else if gif.isRule34VideoPost {
                    if let resolvedURL = await Rule34VideoAPI.shared.resolveVideo(for: gif, hd: store.data.settings.hd, forceRefresh: forceRefresh) {
                        guard !Task.isCancelled, isActive else { return }
                        var all = [resolvedURL]
                        for extra in MediaMetaRegistry.extraVideoURLs(for: gif.id) {
                            if let u = URL(string: extra), !all.contains(u) { all.append(u) }
                        }
                        player.updateCandidateURLs(all, forceReload: forceRefresh)
                        if shouldPlay { player.play() }
                    } else if urls.isEmpty {
                        player.allFailed = true
                    }
                } else if urls.isEmpty {
                    player.allFailed = true
                }
            }
            syncPlayback()
        }
    }

    // MARK: - Left Control Cluster (`🔥 Hot` pill + Fit/Fill + `⌄` Collapse Down + `⊞` `🔀` `︾` `+` circles)

    private var leftControlCluster: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Menu {
                    ForEach(FeedSort.allCases) { s in
                        Button {
                            onSelectSort(s)
                        } label: {
                            Label(s.label, systemImage: s.icon)
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: sort.icon)
                            .font(.system(size: 13, weight: .semibold))
                        Text(sort.label)
                            .font(.system(size: 14, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 15)
                    .padding(.vertical, 9)
                    .liquidGlassCapsule(tinted: tinted)
                }

                // Fit / Fill Aspect Ratio Quick Button
                Button {
                    let currentFit = localFitOverride ?? store.data.settings.videoFitScreen
                    localFitOverride = !currentFit
                } label: {
                    Image(systemName: fill ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .liquidGlassCircle(tinted: tinted)
                }
                .buttonStyle(ScalePressButtonStyle())

                // Collapse Down (`⌄`) Button
                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                        store.data.settings.controlsCollapsed = true
                    }
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .liquidGlassCircle(tinted: tinted)
                }
                .buttonStyle(ScalePressButtonStyle())
            }

            HStack(spacing: 10) {
                Button(action: onOpenCategories) {
                    Image(systemName: "square.grid.2x2")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(width: 42, height: 42)
                        .liquidGlassCircle(tinted: tinted)
                }
                .buttonStyle(ScalePressButtonStyle())

                Button(action: onShuffle) {
                    Image(systemName: "shuffle")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(width: 42, height: 42)
                        .liquidGlassCircle(tinted: tinted)
                }
                .buttonStyle(ScalePressButtonStyle())

                Button {
                    store.data.settings.autoScroll.toggle()
                } label: {
                    Image(systemName: "chevron.down.2")
                        .font(.system(size: 15, weight: .bold))
                        .frame(width: 42, height: 42)
                        .liquidGlassCircle(tinted: tinted, active: store.data.settings.autoScroll)
                }
                .buttonStyle(ScalePressButtonStyle())

                Button {
                    store.toggleFollowAndSync(for: gif)
                } label: {
                    Image(systemName: isFollowed ? "checkmark" : "plus")
                        .font(.system(size: 16, weight: .bold))
                        .frame(width: 42, height: 42)
                        .liquidGlassCircle(tinted: tinted, active: isFollowed)
                }
                .buttonStyle(ScalePressButtonStyle())
            }
        }
    }

    // MARK: - Right Action Stack (Source Badge, Heart, Dislike, Mute, Offline Download, Share, `•••`)

    private var rightActionStack: some View {
        VStack(spacing: 9) {
            // Source Badge Circle
            Button {
                if gif.isOnlyFansPost, let cid = gif.onlyFansCreatorId {
                    onSelectOFCreator(cid, gif.author ?? cid)
                } else if gif.isXPost, let u = gif.author {
                    onSelectXUser(u)
                } else if gif.isPixivPost {
                    let cid = MediaMetaRegistry.creatorId(for: gif.id) ?? gif.author ?? ""
                    let name = gif.author ?? ""
                    if isFanboxPost {
                        if !cid.isEmpty { onSelectFanboxCreator(cid, name) }
                    } else {
                        if !cid.isEmpty { onSelectPixivUser(cid, name) }
                    }
                } else if gif.isRule34VideoPost {
                    openRule34VideoCreator()
                } else if gif.isRule34Post {
                    if let u = gif.author, !u.isEmpty, u.lowercased() != "rule34", u.lowercased() != "rule34video" {
                        onSelectRule34Tag(u.hasPrefix("user:") ? u : "user:\(u)")
                    } else {
                        onSelectRule34Tag("")
                    }
                } else if isEromePost {
                    if let u = eromeUsername {
                        onSelectEromeUser(u)
                    } else {
                        showMoreSheet = true
                    }
                } else if gif.isLongVideoPost {
                    showMoreSheet = true
                } else if let sub = gif.subreddit {
                    onSelectSubreddit(sub)
                } else if let u = gif.author {
                    onSelectUser(u)
                }
            } label: {
                if gif.isLongVideoPost {
                    ZStack {
                        Circle()
                            .fill(
                                LinearGradient(
                                    colors: [Color(red: 1.0, green: 0.56, blue: 0.14), Color(red: 0.90, green: 0.24, blue: 0.44)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .frame(width: 40, height: 40)
                            .overlay(Circle().stroke(Color.white.opacity(0.45), lineWidth: 1))
                        Image(systemName: "play.fill")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(.white)
                            .offset(x: 1)
                    }
                } else if gif.isOnlyFansPost {
                    ZStack {
                        Circle()
                            .fill(
                                LinearGradient(
                                    colors: [Color(red: 0.0, green: 0.72, blue: 0.96), Color(red: 0.0, green: 0.54, blue: 0.84)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .frame(width: 40, height: 40)
                            .overlay(Circle().stroke(Color.white.opacity(0.45), lineWidth: 1))
                        Text("OF")
                            .font(.system(size: 13, weight: .black, design: .rounded))
                            .foregroundStyle(.white)
                    }
                } else if gif.isXPost {
                    ZStack {
                        Circle()
                            .fill(LinearGradient(colors: [Color(white: 0.18), Color.black], startPoint: .top, endPoint: .bottom))
                            .frame(width: 40, height: 40)
                            .overlay(Circle().stroke(Color.white.opacity(0.42), lineWidth: 1))
                        Text("𝕏")
                            .font(.system(size: 17, weight: .black))
                            .foregroundStyle(.white)
                    }
                } else if gif.isPixivPost {
                    ZStack {
                        Circle()
                            .fill(
                                LinearGradient(
                                    colors: isFanboxPost
                                        ? [Color(red: 1.0, green: 0.72, blue: 0.18), Color(red: 0.95, green: 0.48, blue: 0.12)]
                                        : [Color(red: 0.0, green: 0.588, blue: 0.98), Color(red: 0.0, green: 0.42, blue: 0.86)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .frame(width: 40, height: 40)
                            .overlay(Circle().stroke(Color.white.opacity(0.42), lineWidth: 1))
                        Text(isFanboxPost ? "FB" : "P")
                            .font(.system(size: isFanboxPost ? 13 : 16, weight: .black, design: .rounded))
                            .foregroundStyle(.white)
                    }
                } else if gif.isRule34Post {
                    ZStack {
                        Circle()
                            .fill(
                                LinearGradient(
                                    colors: [Color(red: 0.67, green: 0.90, blue: 0.64), Color(red: 0.42, green: 0.72, blue: 0.40)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            .frame(width: 40, height: 40)
                            .overlay(Circle().stroke(Color.white.opacity(0.42), lineWidth: 1))
                        Text("34")
                            .font(.system(size: 14, weight: .black, design: .rounded))
                            .foregroundStyle(Color(red: 0.08, green: 0.24, blue: 0.08))
                    }
                } else {
                    ZStack {
                        Circle()
                            .fill(
                                LinearGradient(
                                    colors: [ Color(red: 0.96, green: 0.65, blue: 0.74), Color(red: 0.85, green: 0.42, blue: 0.56) ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            .frame(width: 40, height: 40)
                            .overlay(Circle().stroke(Color.white.opacity(0.35), lineWidth: 1))
                        Text("r/")
                            .font(.system(size: 14, weight: .black, design: .rounded))
                            .foregroundStyle(Color(red: 0.45, green: 0.12, blue: 0.22))
                    }
                }
            }
            .buttonStyle(ScalePressButtonStyle())

            // Heart Circle + Upvote Count (Tap = Like, Hold ~1.5s = Tune Feed)
            VStack(spacing: 2) {
                Image(systemName: "heart.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(liked ? Theme.accent : .white)
                    .frame(width: 40, height: 40)
                    .liquidGlassCircle(tinted: tinted)
                    .contentShape(Circle())
                    .onTapGesture {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        store.toggleLike(gif)
                    }
                    .onLongPressGesture(minimumDuration: 1.5) {
                        onTuneFeed()
                    }

                Text(shortCount((gif.upvotes ?? 0) + (liked ? 1 : 0)))
                    .font(.system(size: 10, weight: .semibold))
            }

            // Dislike / Not Interested Circle
            Button {
                onDislike()
            } label: {
                Image(systemName: "hand.thumbsdown.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                    .frame(width: 40, height: 40)
                    .liquidGlassCircle(tinted: tinted)
            }
            .buttonStyle(ScalePressButtonStyle())

            // Mute Circle + Label
            VStack(spacing: 2) {
                Button {
                    store.data.settings.muted.toggle()
                    UserStore.configureAudioSession(muted: store.data.settings.muted)
                } label: {
                    Image(systemName: store.data.settings.muted ? "speaker.slash" : "speaker.wave.2")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(width: 40, height: 40)
                        .liquidGlassCircle(tinted: tinted)
                }
                .buttonStyle(ScalePressButtonStyle())

                Text(store.data.settings.muted ? "Muted" : "Sound")
                    .font(.system(size: 10, weight: .semibold))
            }

            // Offline Download Circle
            Button {
                offline.toggleDownload(activeDownloadGif)
            } label: {
                ZStack {
                    if let prog = downloadProgress {
                        Circle()
                            .stroke(Color.white.opacity(0.25), lineWidth: 2.5)
                            .frame(width: 34, height: 34)
                        Circle()
                            .trim(from: 0, to: prog)
                            .stroke(Theme.accentBright, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .frame(width: 34, height: 34)
                        Image(systemName: "arrow.down")
                            .font(.system(size: 12, weight: .bold))
                    } else {
                        Image(systemName: downloaded ? "checkmark" : "arrow.down.to.line")
                            .font(.system(size: 15, weight: .bold))
                    }
                }
                .frame(width: 40, height: 40)
                .liquidGlassCircle(tinted: tinted, active: downloaded)
            }
            .buttonStyle(ScalePressButtonStyle())

            // Share / Encrypted Drop Circle
            Button {
                onShare()
            } label: {
                Image(systemName: "paperplane.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 40, height: 40)
                    .liquidGlassCircle(tinted: tinted)
            }
            .buttonStyle(ScalePressButtonStyle())

            // More (`•••`) Circle
            Button {
                showMoreSheet = true
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 16, weight: .bold))
                    .frame(width: 40, height: 40)
                    .liquidGlassCircle(tinted: tinted)
            }
            .buttonStyle(ScalePressButtonStyle())
        }
    }

    // MARK: - Hold Overlay (2x Speed + Video Details HUD)

    private func holdDetailsHUD(safeTop: CGFloat, safeBottom: CGFloat) -> some View {
        VStack {
            HStack(spacing: 6) {
                Image(systemName: speedLocked2x ? "lock.fill" : "forward.fill")
                    .font(.system(size: 11, weight: .bold))
                Text(gif.isImage ? "Post Details" : (speedLocked2x ? "2x Locked" : "2x Speed · Pull down to lock"))
                    .font(.system(size: 13, weight: .bold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .liquidGlassCapsule(tinted: true, active: true)
            .padding(.top, max(safeTop + 68, 124))

            Spacer()

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    if let author = gif.author {
                        Button {
                            if gif.isOnlyFansPost, let cid = gif.onlyFansCreatorId {
                                onSelectOFCreator(cid, author)
                            } else if gif.isXPost {
                                onSelectXUser(author)
                            } else if gif.isPixivPost {
                                let cid = MediaMetaRegistry.creatorId(for: gif.id) ?? author
                                if isFanboxPost {
                                    if !cid.isEmpty { onSelectFanboxCreator(cid, author) }
                                } else {
                                    if !cid.isEmpty { onSelectPixivUser(cid, author) }
                                }
                            } else if gif.isRule34VideoPost {
                                openRule34VideoCreator()
                            } else if gif.isRule34Post {
                                if !author.isEmpty, author.lowercased() != "rule34", author.lowercased() != "rule34video" {
                                    onSelectRule34Tag(author.hasPrefix("user:") ? author : "user:\(author)")
                                } else {
                                    onSelectRule34Tag("")
                                }
                            } else if isEromePost, let u = eromeUsername {
                                onSelectEromeUser(u)
                            } else if !gif.isLongVideoPost {
                                onSelectUser(author)
                            }
                        } label: {
                            let authorDisplay: String = {
                                if gif.isRule34VideoPost {
                                    return r34VideoDisplayName.map { "@\($0)" } ?? "Rule34Video"
                                }
                                if let u = eromeUsername {
                                    return "@\(u)"
                                }
                                return (gif.isXPost || gif.isOnlyFansPost) ? "@\(author)" : author
                            }()
                            Text(authorDisplay)
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                    }
                    if gif.isOnlyFansPost {
                        Text("·").foregroundStyle(.white.opacity(0.65))
                        Text("OnlyFans").font(.system(size: 14, weight: .bold)).foregroundStyle(Color(red: 0.25, green: 0.80, blue: 1.0))
                    } else if gif.isXPost {
                        Text("·").foregroundStyle(.white.opacity(0.65))
                        Text("𝕏").font(.system(size: 14, weight: .black)).foregroundStyle(.white.opacity(0.9))
                    } else if gif.isPixivPost {
                        Text("·").foregroundStyle(.white.opacity(0.65))
                        Text(isFanboxPost ? "FANBOX" : "Pixiv")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(isFanboxPost ? Color(red: 1.0, green: 0.76, blue: 0.24) : Color(red: 0.25, green: 0.76, blue: 1.0))
                    } else if gif.isRule34VideoPost {
                        Text("·").foregroundStyle(.white.opacity(0.65))
                        Text("Rule34Video").font(.system(size: 14, weight: .semibold)).foregroundStyle(Color(red: 0.67, green: 0.90, blue: 0.64))
                    } else if gif.isRule34Post {
                        Text("·").foregroundStyle(.white.opacity(0.65))
                        Text("rule34.xxx").font(.system(size: 14, weight: .semibold)).foregroundStyle(Color(red: 0.67, green: 0.90, blue: 0.64))
                    } else if let sub = gif.subreddit {
                        Text("·").foregroundStyle(.white.opacity(0.65))
                        Text("/r/\(sub)").font(.system(size: 15, weight: .medium)).foregroundStyle(.white.opacity(0.85))
                    }
                    if !gif.relativeTime.isEmpty {
                        Text("·").foregroundStyle(.white.opacity(0.65))
                        Text(gif.relativeTime).font(.system(size: 14)).foregroundStyle(.white.opacity(0.75))
                    }
                }

                if let title = gif.title, !title.isEmpty {
                    Text(title)
                        .font(.system(size: 15))
                        .foregroundStyle(.white.opacity(0.95))
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 14) {
                    Label("\(shortCount(gif.upvotes)) likes", systemImage: "heart.fill")
                    if let d = gif.duration ?? (player.durationSeconds > 0 ? player.durationSeconds : nil) {
                        Label("\(Int(d))s", systemImage: "clock")
                    }
                    if let w = gif.width, let h = gif.height {
                        Text("\(w)×\(h)")
                    }
                    if downloaded {
                        Label("Offline", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(Theme.accentBright)
                    }
                }
                .font(.caption.bold())
                .foregroundStyle(Theme.textSecondary)
                .padding(.top, 2)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .liquidGlassCard(cornerRadius: 20, tinted: tinted)
            .padding(.horizontal, 14)
            .padding(.bottom, safeBottom + 92)
        }
    }

    // MARK: - Gesture Zones

    private func gestureZones(size: CGSize) -> some View {
        let step = gif.isLongVideoPost ? 10 : 5
        return ReelGestureOverlay(
            onSingleTap: {
                if speedLocked2x {
                    withAnimation(.easeOut(duration: 0.15)) { speedLocked2x = false }
                    player.setFastForward(false)
                    return
                }
                if !isHolding { userPaused.toggle() }
            },
            onDoubleTapLeft: { triggerSkip(-step) },
            onDoubleTapCenter: { triggerDoubleTapLike() },
            onDoubleTapRight: { triggerSkip(step) },
            onHoldStart: {
                withAnimation(.easeInOut(duration: 0.14)) { isHolding = true }
                if !gif.isImage {
                    userPaused = false
                    player.setFastForward(true)
                }
            },
            onPullDown2xLock: {
                if !gif.isImage && !speedLocked2x {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                        speedLocked2x = true
                    }
                }
            },
            onHoldEnd: {
                withAnimation(.easeOut(duration: 0.14)) { isHolding = false }
                if !speedLocked2x {
                    player.setFastForward(false)
                }
            },
            onScrubStart: !isShowingImage ? {
                isHolding = false
                player.setFastForward(false)
                let dur = max(player.durationSeconds, player.progressState.durationSeconds, 1)
                scrubDuration = dur
                scrubStartSeconds = player.progressState.currentSeconds
                scrubTargetSeconds = scrubStartSeconds
                scrubWasPlaying = !userPaused
                player.pause()
                player.generateScrubPreview(atSeconds: scrubStartSeconds)
                withAnimation(.easeOut(duration: 0.14)) { isScrubbing = true }
            } : nil,
            onScrubDrag: !isShowingImage ? { dx, width in
                let span = min(scrubDuration, 90.0)
                let delta = Double(dx / max(width, 1)) * span
                scrubTargetSeconds = min(max(scrubStartSeconds + delta, 0), scrubDuration)
                player.generateScrubPreview(atSeconds: scrubTargetSeconds)
            } : nil,
            onScrubEnd: !isShowingImage ? {
                let ratio = scrubDuration > 0 ? (scrubTargetSeconds / scrubDuration) : 0
                if scrubWasPlaying {
                    userPaused = false
                    player.play()
                }
                player.seek(toProgress: ratio)
                player.scrubPreviewImage = nil
                withAnimation(.easeOut(duration: 0.15)) { isScrubbing = false }
                if !didEmitScrub {
                    didEmitScrub = true
                    onScrubRewind()
                }
            } : nil,
            onSwipeLeft: albumItems.count > 1 ? {
                if albumIndex + 1 < albumItems.count {
                    withAnimation(.easeOut(duration: 0.2)) { albumIndex += 1 }
                }
            } : nil,
            onSwipeRight: albumItems.count > 1 ? {
                if albumIndex > 0 {
                    withAnimation(.easeOut(duration: 0.2)) { albumIndex -= 1 }
                }
            } : nil
        )
        .frame(width: size.width, height: size.height)
    }

    private func toggleLongOrientation(currentlyLandscape: Bool) {
        if currentlyLandscape {
            withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) {
                store.data.settings.controlsCollapsed = false
            }
            OrientationDelegate.setOrientation(.allButUpsideDown, rotateTo: .portrait)
        } else {
            localFitOverride = true
            withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) {
                store.data.settings.controlsCollapsed = true
            }
            OrientationDelegate.setOrientation(.allButUpsideDown, rotateTo: .landscapeRight)
        }
    }

    private func triggerSkip(_ seconds: Int) {
        guard !gif.isImage else {
            triggerDoubleTapLike()
            return
        }
        player.skip(by: Double(seconds))
        if seconds < 0 && !didEmitScrub {
            didEmitScrub = true
            onScrubRewind()
        }
        withAnimation(.spring(response: 0.22, dampingFraction: 0.7)) { skipIndicator = seconds }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) {
            withAnimation(.easeOut(duration: 0.18)) { skipIndicator = nil }
        }
    }

    private func triggerDoubleTapLike() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        store.like(gif)
        withAnimation(.spring(response: 0.26, dampingFraction: 0.55)) { showHeart = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.70) {
            withAnimation(.easeOut(duration: 0.2)) { showHeart = false }
        }
    }

    private func syncPlayback() {
        if shouldPlay { player.play() } else { player.pause() }
    }

    @ViewBuilder
    private func mediaView(_ size: CGSize, safeTop: CGFloat) -> some View {
        if albumItems.count > 1 {
            ZStack(alignment: .top) {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 0) {
                        ForEach(Array(albumItems.enumerated()), id: \.offset) { idx, item in
                            let slideKey = "\(gif.id)_\(item.id)_\(idx)"
                            Group {
                                if item.isVideo {
                                    ZStack {
                                        Color.black
                                        if idx == albumIndex {
                                            PlayerLayerView(
                                                player: player.player,
                                                fill: fill,
                                                onReadyForDisplay: { ready in
                                                    player.updateLayerReadyForDisplay(ready)
                                                }
                                            )
                                            .frame(width: size.width, height: size.height)
                                            .clipped()
                                            .opacity(player.isReady ? 1 : 0.01)
                                        }
                                        if (idx != albumIndex || !player.isReady),
                                           let slidePoster = item.posterURL ?? (idx == 0 ? gif.posterURL : nil) {
                                            RemoteImageView(
                                                url: slidePoster,
                                                fallbackURLs: idx == 0 ? gif.posterFallbackURLs : [],
                                                fill: fill,
                                                showSpinnerOnLoad: false,
                                                maxPixelSize: 2048
                                            )
                                            .id("poster_\(slideKey)")
                                            .frame(width: size.width, height: size.height)
                                            .clipped()
                                        }
                                        if idx == albumIndex {
                                            if !player.isReady && !player.allFailed {
                                                ProgressView()
                                                    .tint(Theme.accent.opacity(0.85))
                                                    .controlSize(.regular)
                                            } else if player.allFailed {
                                                VStack(spacing: 10) {
                                                    Image(systemName: "play.slash")
                                                        .font(.system(size: 28, weight: .light))
                                                        .foregroundStyle(.white.opacity(0.5))
                                                    Button {
                                                        if gif.isRule34VideoPost || gif.isLongVideoPost {
                                                            player.allFailed = false
                                                            scheduleActivePrepare(forceRefresh: true)
                                                        } else {
                                                            player.updateCandidateURLs([item.url], forceReload: true)
                                                            if shouldPlay { player.play() }
                                                        }
                                                    } label: {
                                                        Text("Tap to retry")
                                                            .font(.caption.bold())
                                                            .foregroundStyle(.white.opacity(0.85))
                                                            .padding(.horizontal, 14)
                                                            .padding(.vertical, 7)
                                                            .liquidGlassCapsule(tinted: tinted)
                                                    }
                                                }
                                            }
                                        }
                                    }
                                } else {
                                    RemoteImageView(
                                        url: item.url,
                                        fill: fill,
                                        showSpinnerOnLoad: true,
                                        allowTallScroll: false,
                                        maxPixelSize: 2048
                                    )
                                    .id("img_\(slideKey)")
                                }
                            }
                            .frame(width: size.width, height: size.height)
                            .containerRelativeFrame(.horizontal)
                            .clipped()
                            .id(idx)
                        }
                    }
                    .scrollTargetLayout()
                }
                .id("album_\(gif.id)")
                .scrollTargetBehavior(.paging)
                .scrollPosition(id: $albumScrollIndex)
                .onChange(of: albumScrollIndex) { _, newScroll in
                    if let newScroll, newScroll != albumIndex, albumItems.indices.contains(newScroll) {
                        albumIndex = newScroll
                    }
                }
                .onChange(of: albumIndex) { _, newIdx in
                    if albumScrollIndex != newIdx {
                        withAnimation(.easeOut(duration: 0.2)) {
                            albumScrollIndex = newIdx
                        }
                    }
                    guard albumItems.indices.contains(newIdx) else { return }
                    if albumItems.count > 1 && newIdx == albumItems.count - 1 && !didEmitCarouselDone {
                        didEmitCarouselDone = true
                        onCarouselCompleted()
                    }
                    player.pause()
                    player.player.replaceCurrentItem(with: nil)
                    player.isReady = false
                    let item = albumItems[newIdx]
                    if item.isVideo {
                        player.allFailed = false
                        player.updateCandidateURLs([item.url], forceReload: true)
                        if shouldPlay { player.play() }
                    }
                }

                if !collapsed {
                    HStack(spacing: 10) {
                        Button {
                            if albumIndex > 0 {
                                withAnimation(.easeOut(duration: 0.2)) { albumIndex -= 1 }
                            }
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(.white.opacity(albumIndex > 0 ? 0.95 : 0.3))
                        }
                        .disabled(albumIndex <= 0)

                        Text("\(albumIndex + 1) / \(albumItems.count)")
                            .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(.white)

                        Button {
                            if albumIndex + 1 < albumItems.count {
                                withAnimation(.easeOut(duration: 0.2)) { albumIndex += 1 }
                            }
                        } label: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(.white.opacity(albumIndex + 1 < albumItems.count ? 0.95 : 0.3))
                        }
                        .disabled(albumIndex + 1 >= albumItems.count)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .liquidGlassCapsule(tinted: tinted)
                    .padding(.top, max(safeTop + 66, 120))
                }
            }
            .frame(width: size.width, height: size.height)
        } else if let single = albumItems.first, !single.isVideo {
            RemoteImageView(
                url: single.url,
                fill: fill,
                showSpinnerOnLoad: true,
                allowTallScroll: true,
                maxPixelSize: 2048
            )
            .frame(width: size.width, height: size.height)
            .clipped()
        } else if gif.isImage {
            RemoteImageView(
                url: gif.imageURL,
                fallbackURLs: gif.imageFallbackURLs,
                fill: fill,
                showSpinnerOnLoad: true,
                allowTallScroll: true,
                maxPixelSize: 2048,
                onFailed: { onPlaybackFailed() }
            )
            .frame(width: size.width, height: size.height)
            .clipped()
        } else {
            ZStack {
                Color.black

                // Keep PlayerLayerView at opacity 0.01 (never 0) under the poster overlay
                // so CoreAnimation always composites the layer and fires isReadyForDisplay.
                PlayerLayerView(
                    player: player.player,
                    fill: fill,
                    onReadyForDisplay: { ready in
                        player.updateLayerReadyForDisplay(ready)
                    }
                )
                .frame(width: size.width, height: size.height)
                .clipped()
                .opacity(player.isReady ? 1 : 0.01)

                if !player.isReady, let poster = gif.posterURL {
                    RemoteImageView(
                        url: poster,
                        fallbackURLs: gif.posterFallbackURLs,
                        fill: fill,
                        showSpinnerOnLoad: false,
                        maxPixelSize: 2048
                    )
                    .frame(width: size.width, height: size.height)
                    .clipped()
                }

                if !player.isReady && !player.allFailed {
                    ProgressView()
                        .tint(Theme.accent.opacity(0.85))
                        .controlSize(.regular)
                } else if player.allFailed {
                    VStack(spacing: 10) {
                        Image(systemName: "play.slash")
                            .font(.system(size: 28, weight: .light))
                            .foregroundStyle(.white.opacity(0.5))
                        Button {
                            if gif.isRule34VideoPost || gif.isLongVideoPost {
                                player.allFailed = false
                                scheduleActivePrepare(forceRefresh: true)
                            } else {
                                player.retry()
                            }
                        } label: {
                            Text("Tap to retry")
                                .font(.caption.bold())
                                .foregroundStyle(.white.opacity(0.85))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .liquidGlassCapsule(tinted: tinted)
                        }
                    }
                }
            }
            .frame(width: size.width, height: size.height)
            .clipped()
        }
    }

    private func scrubberBar(width: CGFloat) -> some View {
        PlayerScrubberBar(
            player: player,
            progressState: player.progressState,
            isScrubbing: $isBarScrubbing,
            isImage: isShowingImage,
            width: width,
            onScrubCompleted: {
                if !didEmitScrub {
                    didEmitScrub = true
                    onScrubRewind()
                }
            }
        )
    }

    private func formatTime(_ sec: Double) -> String {
        guard sec.isFinite, sec >= 0 else { return "0:00" }
        let total = Int(sec)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

private struct PlayerScrubberBar: View {
    let player: PlayerModel
    @ObservedObject var progressState: PlayerProgressState
    @Binding var isScrubbing: Bool
    let isImage: Bool
    let width: CGFloat
    var onScrubCompleted: () -> Void = {}

    var body: some View {
        VStack(spacing: 4) {
            if isScrubbing && progressState.durationSeconds > 0 {
                Text("\(formatTime(progressState.currentSeconds)) / \(formatTime(progressState.durationSeconds))")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.black.opacity(0.65), in: Capsule())
            }

            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.18))
                Capsule().fill(Theme.accent)
                    .frame(width: max(0, width * progressState.progress))
            }
            .frame(height: isScrubbing ? 5 : 2.5)
            .padding(.horizontal, 14)
            .frame(height: 36)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { val in
                        isScrubbing = true
                        let ratio = Double(val.location.x / max(width, 1))
                        player.seek(toProgress: ratio)
                    }
                    .onEnded { _ in
                        isScrubbing = false
                        onScrubCompleted()
                    }
            )
        }
        .opacity(isImage ? 0 : 1)
    }

    private func formatTime(_ sec: Double) -> String {
        guard sec.isFinite, sec >= 0 else { return "0:00" }
        let total = Int(sec)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - U1: Granular "Not Interested" & "More Like This" Sheet

struct GranularNotInterestedSheet: View {
    let gif: Gif
    var onMoreLikeThis: () -> Void
    var onLessTag: (String) -> Void
    var onHideCreator: (String) -> Void
    var onSkipClip: () -> Void

    @EnvironmentObject var store: UserStore
    @Environment(\.dismiss) private var dismiss

    private var actionableTags: [String] {
        let raw = SmartTasteEngine.extractExtendedTags(from: gif, categories: store.categories)
        return Array(raw.filter { !MediaMetaRegistry.isStopTag($0) && !SmartTasteEngine.protectedBroadTags.contains($0) }.prefix(6))
    }

    private var creatorName: String? {
        guard let a = gif.author?.trimmingCharacters(in: .whitespacesAndNewlines),
              !a.isEmpty,
              !["x_user", "rule34", "rule34video", "eporner", "pornhub", "xhamster", "spankbang", "xvideos"].contains(a.lowercased()) else {
            return nil
        }
        return a
    }

    var body: some View {
        ZStack {
            Color.clear.liquidGlassBackground(tinted: store.data.settings.tintedGlass)
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Tune Feed")
                            .font(.title3.bold())
                        Spacer()
                        Button { dismiss() } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 13, weight: .bold))
                                .frame(width: 32, height: 32)
                                .liquidGlassCircle()
                        }
                    }

                    Button {
                        onMoreLikeThis()
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 18, weight: .bold))
                                .foregroundStyle(Theme.accentBright)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("More like this")
                                    .font(.subheadline.bold())
                                Text("Boost these tags & refresh your upcoming queue")
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.68))
                            }
                            Spacer()
                        }
                        .padding(14)
                        .liquidGlassCard(cornerRadius: 16)
                    }
                    .buttonStyle(ScalePressButtonStyle())

                    if !actionableTags.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("SHOW LESS OF A SPECIFIC TAG")
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.6))
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 8)], spacing: 8) {
                                ForEach(actionableTags, id: \.self) { tag in
                                    Button {
                                        onLessTag(tag)
                                    } label: {
                                        Label("Less #\(tag)", systemImage: "minus.circle.fill")
                                            .font(.caption.bold())
                                            .lineLimit(1)
                                            .foregroundStyle(.orange)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 8)
                                            .frame(maxWidth: .infinity)
                                            .liquidGlassCapsule()
                                    }
                                }
                            }
                        }
                        .padding(12)
                        .liquidGlassCard(cornerRadius: 16)
                    }

                    if let creator = creatorName {
                        Button {
                            onHideCreator(creator)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "person.slash.fill")
                                    .foregroundStyle(.red.opacity(0.9))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Hide @\(creator)")
                                        .font(.subheadline.bold())
                                    Text("Mute this creator from discovery feeds (reversible in Studio)")
                                        .font(.caption)
                                        .foregroundStyle(.white.opacity(0.68))
                                }
                                Spacer()
                            }
                            .padding(14)
                            .liquidGlassCard(cornerRadius: 16)
                        }
                        .buttonStyle(ScalePressButtonStyle())
                    }

                    Button {
                        onSkipClip()
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "hand.thumbsdown.fill")
                                .foregroundStyle(.orange)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Just skip this clip")
                                    .font(.subheadline.bold())
                                Text("Remove this post & apply smart dislike learning")
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.68))
                            }
                            Spacer()
                        }
                        .padding(14)
                        .liquidGlassCard(cornerRadius: 16)
                    }
                    .buttonStyle(ScalePressButtonStyle())
                }
                .padding(18)
                .foregroundStyle(.white)
            }
        }
    }
}

// MARK: - U2: "Why Am I Seeing This?" Taste Inspector Card

private struct PostTasteInspectorCard: View {
    let gif: Gif
    @EnvironmentObject var store: UserStore
    @State private var expanded = false

    var body: some View {
        let info = SmartTasteEngine.shared.explainScore(for: gif, store: store)
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                    expanded.toggle()
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "questionmark.circle.fill")
                        .foregroundStyle(Theme.accentBright)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Why Am I Seeing This?")
                            .font(.subheadline.bold())
                        Text("Score \(String(format: "%.1f", info.totalScore)) · \(info.platform.displayName) (\(String(format: "%.2fx", info.sourceWeight)))")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.68))
                    }
                    Spacer()
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.caption.bold())
                        .foregroundStyle(.white.opacity(0.7))
                }
            }

            if expanded {
                VStack(alignment: .leading, spacing: 8) {
                    if let c = info.creatorName, !c.isEmpty, info.creatorScore != 0 {
                        Text("Creator affinity (@\(c)): \(String(format: "%+.1f", info.creatorScore))")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.82))
                    }
                    if let s = info.subredditName, !s.isEmpty, info.subredditScore != 0 {
                        Text("Source affinity (\(s)): \(String(format: "%+.1f", info.subredditScore))")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.82))
                    }
                    if let v = info.visualScore, abs(v) >= 0.5 {
                        Text("Visual taste match: \(String(format: "%+.1f", v))")
                            .font(.caption)
                            .foregroundStyle(v > 0 ? .green : .orange)
                    }

                    if !info.matchedTags.isEmpty {
                        Text("MATCHED TAGS (TAP TO BOOST OR BLOCK)")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.55))
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 115), spacing: 6)], spacing: 6) {
                            ForEach(info.matchedTags.prefix(10), id: \.tag) { item in
                                Menu {
                                    Button {
                                        store.addBoostedTags(item.tag)
                                    } label: {
                                        Label("Boost #\(item.tag)", systemImage: "plus.circle.fill")
                                    }
                                    Button {
                                        SmartTasteEngine.shared.blockDislikedTag(item.tag)
                                    } label: {
                                        Label("Mute #\(item.tag)", systemImage: "speaker.slash")
                                    }
                                    Button(role: .destructive) {
                                        store.addBlockedTags(item.tag)
                                    } label: {
                                        Label("Block #\(item.tag)", systemImage: "nosign")
                                    }
                                } label: {
                                    HStack(spacing: 4) {
                                        if item.isPinned {
                                            Image(systemName: "pin.fill")
                                                .font(.system(size: 9))
                                                .foregroundStyle(Theme.accentBright)
                                        }
                                        Text("#\(item.tag)")
                                            .lineLimit(1)
                                        if abs(item.weight) >= 0.5 {
                                            Text(String(format: "%+.0f", item.weight))
                                                .foregroundStyle(item.weight >= 0 ? .green : .orange)
                                        }
                                    }
                                    .font(.caption2.bold())
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 6)
                                    .frame(maxWidth: .infinity)
                                    .liquidGlassCapsule(active: item.isPinned)
                                }
                            }
                        }
                    } else {
                        Text("Matched via platform discovery or creator cluster.")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.65))
                    }
                }
                .padding(.top, 4)
            }
        }
        .padding(14)
        .liquidGlassCard(cornerRadius: 16)
    }
}

// MARK: - R8: Rich Rule34 Post Metadata & Full Tag Drawer

private struct Rule34InspectorCard: View {
    let gif: Gif
    var onSelectRule34Tag: (String) -> Void
    @EnvironmentObject var store: UserStore
    @State private var showAllTags = false
    @State private var showOriginalHD = false

    private var allTags: [String] {
        let reg = MediaMetaRegistry.allTags(for: gif.id)
        if !reg.isEmpty { return reg }
        return (gif.title ?? "")
            .split(separator: " ")
            .map { $0.replacingOccurrences(of: "#", with: "") }
            .filter { !$0.isEmpty }
    }

    private var fileTypeBadge: String {
        if gif.isRule34VideoPost { return "MP4 HD" }
        if gif.isAnimatedGif { return "GIF" }
        if !gif.isImage { return "MP4" }
        let ext = URL(string: MediaMetaRegistry.originalFileURL(for: gif.id)?.absoluteString ?? gif.mediaUrl ?? "")?.pathExtension.uppercased() ?? "IMG"
        return ext.isEmpty ? "IMG" : ext
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Metadata strip: Resolution · File Type · Score · Domain
            HStack(spacing: 8) {
                Text(fileTypeBadge)
                    .font(.caption2.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Theme.accent.opacity(0.32), in: Capsule())
                if let w = gif.width, let h = gif.height, w > 0, h > 0 {
                    Text("\(w)×\(h)")
                        .font(.caption.monospaced())
                        .foregroundStyle(.white.opacity(0.8))
                }
                if let up = gif.upvotes {
                    Text("★ \(up)")
                        .font(.caption.bold())
                        .foregroundStyle(.yellow.opacity(0.9))
                }
                Spacer()
                Text(gif.subreddit ?? "rule34.xxx")
                    .font(.caption2.bold())
                    .foregroundStyle(.white.opacity(0.65))
            }

            // R4: Load Original Uncompressed HD button when sample != original
            if gif.isImage,
               let origURL = MediaMetaRegistry.originalFileURL(for: gif.id),
               origURL.absoluteString != gif.mediaUrl {
                Button {
                    showOriginalHD = true
                } label: {
                    Label("Load Original Uncompressed HD", systemImage: "sparkles.rectangle.stack.fill")
                        .font(.caption.bold())
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .liquidGlassCapsule(active: true)
                }
                .sheet(isPresented: $showOriginalHD) {
                    ZStack(alignment: .topTrailing) {
                        Color.black.ignoresSafeArea()
                        RemoteImageView(url: origURL, fill: false, showSpinnerOnLoad: true, allowTallScroll: true)
                        Button { showOriginalHD = false } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 36, height: 36)
                                .liquidGlassCircle()
                        }
                        .padding(18)
                    }
                }
            }

            // R8: Original external source link (Pixiv/Twitter/Patreon)
            if let srcURL = MediaMetaRegistry.originalSourceURL(for: gif.id) {
                Link(destination: srcURL) {
                    HStack(spacing: 8) {
                        Image(systemName: "link")
                            .foregroundStyle(Theme.accentBright)
                        Text("Original Source: \(srcURL.host ?? srcURL.absoluteString)")
                            .font(.caption.bold())
                            .lineLimit(1)
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .font(.caption2.bold())
                    }
                    .padding(10)
                    .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
                }
            }

            // R8: Full clickable tag drawer (+Include / -Exclude / Search / Bookmark)
            if !allTags.isEmpty {
                HStack {
                    Text("ALL TAGS (\(allTags.count))")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.6))
                    Spacer()
                    if allTags.count > 12 {
                        Button {
                            withAnimation { showAllTags.toggle() }
                        } label: {
                            Text(showAllTags ? "Show Less" : "Show All \(allTags.count)")
                                .font(.caption2.bold())
                                .foregroundStyle(Theme.accentBright)
                        }
                    }
                }
                let visibleTags = showAllTags ? allTags : Array(allTags.prefix(12))
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 108), spacing: 6)], spacing: 6) {
                    ForEach(visibleTags, id: \.self) { tag in
                        Menu {
                            Button {
                                onSelectRule34Tag(tag)
                            } label: {
                                Label("Search #\(tag)", systemImage: "magnifyingglass")
                            }
                            Button {
                                store.toggleSavedRule34Tag(tag)
                            } label: {
                                Label(store.isSavedRule34Tag(tag) ? "Unsave Tag" : "Follow / Save Tag", systemImage: store.isSavedRule34Tag(tag) ? "bookmark.slash" : "bookmark.fill")
                            }
                            Button {
                                store.addBoostedTags(tag)
                            } label: {
                                Label("+Include in Taste", systemImage: "plus.circle.fill")
                            }
                            Button(role: .destructive) {
                                store.addBlockedTags(tag)
                            } label: {
                                Label("-Exclude / Block Tag", systemImage: "minus.circle.fill")
                            }
                        } label: {
                            HStack(spacing: 4) {
                                if store.isSavedRule34Tag(tag) {
                                    Image(systemName: "bookmark.fill")
                                        .font(.system(size: 9))
                                        .foregroundStyle(Theme.accentBright)
                                }
                                Text("#\(tag)")
                                    .font(.caption.bold())
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .frame(maxWidth: .infinity)
                            .liquidGlassCapsule(active: store.isSavedRule34Tag(tag))
                        }
                    }
                }
            }
        }
        .padding(14)
        .liquidGlassCard(cornerRadius: 16)
    }
}

// MARK: - More (`•••`) Sheet (Offline Download, Creator Links, Taste Inspector, Rule34 Inspector, File Share)

struct PostMoreSheet: View {
    let gif: Gif
    var onSelectSubreddit: (String) -> Void
    var onSelectUser: (String) -> Void
    var onSelectXUser: (String) -> Void
    var onSelectRule34Tag: (String) -> Void
    var onSelectOFCreator: (String, String) -> Void
    var onSelectPixivUser: (String, String) -> Void = { _, _ in }
    var onSelectFanboxCreator: (String, String) -> Void = { _, _ in }
    var onSelectEromeUser: (String) -> Void = { _ in }
    var onSelectRule34VideoArtist: (String) -> Void = { _ in }
    var onSelectRule34VideoMember: (String, String) -> Void = { _, _ in }
    var onDislike: () -> Void = {}
    var onTuneFeed: () -> Void = {}
    var onMoreLikeThis: () -> Void = {}
    var onPauseStateChanged: (Bool) -> Void = { _ in }
    var onShare: () -> Void = {}
    @EnvironmentObject var store: UserStore
    @ObservedObject private var offline = OfflineManager.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            Color.clear.liquidGlassBackground(tinted: UserStore.shared.data.settings.tintedGlass)
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text("Post Info & Offline")
                            .font(.title3.bold())
                        Spacer()
                        Button { dismiss() } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 14, weight: .bold))
                                .frame(width: 34, height: 34)
                                .liquidGlassCircle()
                        }
                    }

                    if let title = gif.title, !title.isEmpty {
                        Text(title)
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.92))
                    }

                    // Algo v3: Two sleek, non-crowded action buttons (More like this & Not interested)
                    HStack(spacing: 10) {
                        Button {
                            onMoreLikeThis()
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 15, weight: .bold))
                                    .foregroundStyle(Theme.accentBright)
                                Text("More like this")
                                    .font(.system(size: 14, weight: .bold))
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .liquidGlassCard(cornerRadius: 16)
                        }
                        .buttonStyle(ScalePressButtonStyle())

                        Button {
                            onDislike()
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "hand.thumbsdown.fill")
                                    .font(.system(size: 14, weight: .bold))
                                    .foregroundStyle(.orange)
                                Text("Not interested")
                                    .font(.system(size: 14, weight: .bold))
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .liquidGlassCard(cornerRadius: 16)
                        }
                        .buttonStyle(ScalePressButtonStyle())
                    }

                    // U2: "Why Am I Seeing This?" Taste Inspector
                    PostTasteInspectorCard(gif: gif)

                    // Offline Download Action Card
                    let isSaved = offline.isDownloaded(gif)
                    let isSaving = offline.isDownloading(gif)
                    Button {
                        offline.toggleDownload(gif)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: isSaved ? "checkmark.circle.fill" : (isSaving ? "arrow.down.circle" : "arrow.down.to.line.circle.fill"))
                                .font(.system(size: 22))
                                .foregroundStyle(isSaved ? Theme.accentBright : .white)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(isSaved ? "Saved in Offline Vault" : (isSaving ? "Downloading for Offline View..." : "Download for Offline View"))
                                    .font(.system(size: 15, weight: .bold))
                                Text(isSaved ? "Tap to remove from offline storage" : "Watch anytime without internet connection")
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.68))
                            }
                            Spacer()
                        }
                        .padding(14)
                        .liquidGlassCard(cornerRadius: 16)
                    }
                    .buttonStyle(ScalePressButtonStyle())

                    // Export local file if downloaded
                    if let localFile = offline.localMediaURL(for: gif) {
                        ShareLink(item: localFile) {
                            HStack(spacing: 12) {
                                Image(systemName: "folder.badge.plus")
                                    .font(.system(size: 18))
                                Text("Export Downloaded File to Files / Photos")
                                    .font(.subheadline.bold())
                                Spacer()
                            }
                            .padding(14)
                            .liquidGlassCard(cornerRadius: 16)
                        }
                    }

                    // R4 & R8: Rich Rule34 Metadata & Full Tag Drawer
                    if gif.isRule34Post {
                        Rule34InspectorCard(gif: gif, onSelectRule34Tag: onSelectRule34Tag)
                    }

                    if let sub = gif.subreddit, !gif.isRule34Post, !gif.isPixivPost {
                        HStack {
                            Button {
                                onSelectSubreddit(sub)
                            } label: {
                                HStack(spacing: 8) {
                                    Text("/r/\(sub)")
                                        .font(.headline)
                                    Image(systemName: "chevron.right")
                                        .font(.caption.bold())
                                }
                            }
                            Spacer()
                            Button {
                                store.toggleFollowSubreddit(sub)
                            } label: {
                                Text(store.isFollowingSubreddit(sub) ? "Joined" : "Join")
                                    .font(.subheadline.bold())
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 8)
                                    .liquidGlassCapsule(active: store.isFollowingSubreddit(sub))
                            }
                        }
                        .padding(14)
                        .liquidGlassCard(cornerRadius: 16)
                    }

                    if let u = gif.author, !u.isEmpty {
                        let isFanbox = gif.id.hasPrefix("fanbox_") || (gif.subreddit?.lowercased() == "fanbox") || (gif.sourceUrl?.contains("fanbox.cc") == true)
                        let isErome = gif.id.hasPrefix("lv_er_")
                        let eromeAuthor = (isErome && u.caseInsensitiveCompare("Erome") != .orderedSame) ? u.replacingOccurrences(of: "@", with: "") : nil
                        let r34vArtist = gif.isRule34VideoPost ? MediaMetaRegistry.creatorId(for: gif.id) : nil
                        let r34vName = gif.isRule34VideoPost ? (MediaMetaRegistry.creatorName(for: gif.id) ?? r34vArtist) : nil
                        let canTapAuthor = !gif.isRule34VideoPost || (r34vArtist != nil && !(r34vArtist?.isEmpty ?? true))
                        HStack {
                            Button {
                                if gif.isOnlyFansPost, let cid = gif.onlyFansCreatorId {
                                    onSelectOFCreator(cid, u)
                                } else if gif.isXPost {
                                    onSelectXUser(u)
                                } else if gif.isPixivPost {
                                    let cid = MediaMetaRegistry.creatorId(for: gif.id) ?? u
                                    if isFanbox {
                                        if !cid.isEmpty { onSelectFanboxCreator(cid, u) }
                                    } else {
                                        if !cid.isEmpty { onSelectPixivUser(cid, u) }
                                    }
                                } else if gif.isRule34VideoPost {
                                    if let cid = r34vArtist, !cid.isEmpty {
                                        if cid.allSatisfy(\.isNumber) {
                                            onSelectRule34VideoMember(cid, r34vName ?? "Uploader")
                                        } else {
                                            onSelectRule34VideoArtist(cid)
                                        }
                                    }
                                } else if gif.isRule34Post {
                                    if u.lowercased() != "rule34" && u.lowercased() != "rule34video" {
                                        onSelectRule34Tag(u.hasPrefix("user:") ? u : "user:\(u)")
                                    } else {
                                        onSelectRule34Tag("")
                                    }
                                } else if let eu = eromeAuthor {
                                    onSelectEromeUser(eu)
                                } else if !gif.isLongVideoPost {
                                    onSelectUser(u)
                                }
                            } label: {
                                HStack(spacing: 8) {
                                    let labelText: String = {
                                        if gif.isOnlyFansPost { return "OF  @\(u)" }
                                        if gif.isXPost { return "𝕏  @\(u)" }
                                        if gif.isPixivPost { return isFanbox ? "FANBOX · \(u)" : "Pixiv · \(u)" }
                                        if gif.isRule34VideoPost {
                                            if let name = r34vName, !name.isEmpty { return "R34Video · @\(name)" }
                                            return "Rule34Video"
                                        }
                                        if let eu = eromeAuthor { return "Erome · @\(eu)" }
                                        // R8: Fix u/owner mislabeling on Rule34 posts
                                        if gif.isRule34Post { return "Uploader: \(u)" }
                                        return "u/\(u)"
                                    }()
                                    Text(labelText)
                                        .font(.headline)
                                    if canTapAuthor && (!gif.isLongVideoPost || eromeAuthor != nil) {
                                        Image(systemName: "chevron.right")
                                            .font(.caption.bold())
                                    }
                                }
                            }
                            Spacer()
                            // R8: Do not follow Rule34 uploaders, Pixiv/FANBOX artists, or LongVideo sites as Reddit users!
                            if !gif.isRule34Post && !gif.isPixivPost && !gif.isLongVideoPost {
                                Button {
                                    store.toggleFollowAndSync(for: gif)
                                } label: {
                                    let following = gif.isOnlyFansPost
                                        ? store.isFollowingOFCreator(id: gif.onlyFansCreatorId, handle: u)
                                        : (gif.isXPost ? store.isFollowingXUser(u) : store.isFollowingUser(u))
                                    Text(following ? "Following" : "Follow")
                                        .font(.subheadline.bold())
                                        .padding(.horizontal, 16)
                                        .padding(.vertical, 8)
                                        .liquidGlassCapsule(active: following)
                                }
                            }
                        }
                        .padding(14)
                        .liquidGlassCard(cornerRadius: 16)
                    }

                    Button {
                        onShare()
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "paperplane.fill")
                                .foregroundStyle(Theme.accentBright)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Share Encrypted Drop")
                                    .font(.subheadline.bold())
                                Text("AES-256-GCM end-to-end encrypted link or code")
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.68))
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.bold())
                        }
                        .padding(14)
                        .liquidGlassCard(cornerRadius: 16)
                    }
                    .buttonStyle(ScalePressButtonStyle())

                    Button {
                        onDislike()
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "hand.thumbsdown.fill")
                                .foregroundStyle(.orange)
                            Text("Not Interested · Tune Feed")
                                .font(.subheadline.bold())
                            Spacer()
                        }
                        .padding(14)
                        .liquidGlassCard(cornerRadius: 16)
                    }
                    .buttonStyle(ScalePressButtonStyle())

                    ShareLink(item: gif.webURL) {
                        HStack {
                            Image(systemName: "square.and.arrow.up")
                            Text("Share Original Post Link")
                                .font(.subheadline.bold())
                            Spacer()
                        }
                        .padding(14)
                        .liquidGlassCard(cornerRadius: 16)
                    }
                }
                .padding(20)
                .foregroundStyle(.white)
            }
        }
    }
}

// MARK: - UIKit Gesture Overlay (Zero ScrollView Conflict)

private struct ReelGestureOverlay: UIViewRepresentable {
    let onSingleTap: () -> Void
    let onDoubleTapLeft: () -> Void
    let onDoubleTapCenter: () -> Void
    let onDoubleTapRight: () -> Void
    let onHoldStart: () -> Void
    let onPullDown2xLock: () -> Void
    let onHoldEnd: () -> Void
    var onScrubStart: (() -> Void)? = nil
    var onScrubDrag: ((_ dx: CGFloat, _ width: CGFloat) -> Void)? = nil
    var onScrubEnd: (() -> Void)? = nil
    var onSwipeLeft: (() -> Void)? = nil
    var onSwipeRight: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isMultipleTouchEnabled = false

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.cancelsTouchesInView = false
        doubleTap.delegate = context.coordinator

        let singleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSingleTap(_:)))
        singleTap.numberOfTapsRequired = 1
        singleTap.cancelsTouchesInView = false
        singleTap.require(toFail: doubleTap)
        singleTap.delegate = context.coordinator

        let longPress = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleLongPress(_:)))
        longPress.minimumPressDuration = 0.22
        longPress.allowableMovement = 10
        longPress.cancelsTouchesInView = false
        longPress.delaysTouchesBegan = false
        longPress.delegate = context.coordinator

        context.coordinator.longPress = longPress

        let swipeLeft = UISwipeGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSwipeLeft))
        swipeLeft.direction = .left
        swipeLeft.cancelsTouchesInView = false
        swipeLeft.delaysTouchesBegan = false
        swipeLeft.delegate = context.coordinator

        let swipeRight = UISwipeGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSwipeRight))
        swipeRight.direction = .right
        swipeRight.cancelsTouchesInView = false
        swipeRight.delaysTouchesBegan = false
        swipeRight.delegate = context.coordinator

        view.addGestureRecognizer(doubleTap)
        view.addGestureRecognizer(singleTap)
        view.addGestureRecognizer(longPress)
        view.addGestureRecognizer(swipeLeft)
        view.addGestureRecognizer(swipeRight)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.parent = self
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: ReelGestureOverlay
        weak var longPress: UILongPressGestureRecognizer?
        private var holdStartX: CGFloat = 0
        private var holdStartY: CGFloat = 0
        private var isCurrentlyHolding = false
        private var didLockDuringHold = false
        private var didStartScrub = false

        init(_ parent: ReelGestureOverlay) {
            self.parent = parent
        }

        @objc func handleSingleTap(_ gesture: UITapGestureRecognizer) {
            guard gesture.state == .ended else { return }
            parent.onSingleTap()
        }

        @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard gesture.state == .ended, let view = gesture.view else { return }
            let x = gesture.location(in: view).x
            let w = max(view.bounds.width, 1)
            if x < w * 0.30 {
                parent.onDoubleTapLeft()
            } else if x > w * 0.70 {
                parent.onDoubleTapRight()
            } else {
                parent.onDoubleTapCenter()
            }
        }

        @objc func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
            guard let view = gesture.view else { return }
            switch gesture.state {
            case .began:
                holdStartX = gesture.location(in: view).x
                holdStartY = gesture.location(in: view).y
                isCurrentlyHolding = true
                didLockDuringHold = false
                didStartScrub = false
                parent.onHoldStart()
            case .changed:
                guard isCurrentlyHolding else { return }
                let loc = gesture.location(in: view)
                let dx = loc.x - holdStartX
                let dy = loc.y - holdStartY
                if didStartScrub {
                    parent.onScrubDrag?(dx, max(view.bounds.width, 1))
                } else if !didLockDuringHold {
                    if abs(dx) > 14 && abs(dx) > abs(dy) && parent.onScrubStart != nil {
                        didStartScrub = true
                        parent.onScrubStart?()
                        parent.onScrubDrag?(dx, max(view.bounds.width, 1))
                    } else if dy > 28 {
                        didLockDuringHold = true
                        parent.onPullDown2xLock()
                    }
                }
            case .ended, .cancelled, .failed:
                if didStartScrub {
                    didStartScrub = false
                    isCurrentlyHolding = false
                    didLockDuringHold = false
                    parent.onScrubEnd?()
                } else if isCurrentlyHolding {
                    isCurrentlyHolding = false
                    didLockDuringHold = false
                    parent.onHoldEnd()
                }
            default:
                break
            }
        }

        @objc func handleSwipeLeft() {
            parent.onSwipeLeft?()
        }

        @objc func handleSwipeRight() {
            parent.onSwipeRight?()
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            if gestureRecognizer === longPress && (gestureRecognizer.state == .began || gestureRecognizer.state == .changed) {
                return false
            }
            return true
        }
    }
}
