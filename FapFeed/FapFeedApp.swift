import SwiftUI
import AVFoundation

final class OrientationDelegate: NSObject, UIApplicationDelegate {
    static var orientationLock: UIInterfaceOrientationMask = .allButUpsideDown

    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        Self.orientationLock
    }

    @MainActor
    static func setOrientation(_ targetMask: UIInterfaceOrientationMask, rotateTo: UIInterfaceOrientationMask? = nil) {
        orientationLock = targetMask
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
        for window in scene.windows {
            window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        }
        if let rotateTo {
            if #available(iOS 16.0, *) {
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: rotateTo)) { _ in }
            } else {
                let rawOrientation: Int = (rotateTo == .portrait)
                    ? UIInterfaceOrientation.portrait.rawValue
                    : UIInterfaceOrientation.landscapeRight.rawValue
                UIDevice.current.setValue(rawOrientation, forKey: "orientation")
                UIViewController.attemptRotationToDeviceOrientation()
            }
        }
    }
}

@main
struct FapFeedApp: App {
    @UIApplicationDelegateAdaptor(OrientationDelegate.self) private var orientationDelegate
    @StateObject private var app = AppState()
    @StateObject private var store = UserStore.shared

    init() {
        UserStore.configureAudioSession(muted: UserStore.shared.data.settings.muted)
        _ = SmartTasteEngine.shared
        URLCache.shared = URLCache(memoryCapacity: 64 * 1024 * 1024, diskCapacity: 400 * 1024 * 1024)
        UITabBar.appearance().isHidden = true
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(app)
                .environmentObject(store)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
        }
    }
}

struct RootView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var store: UserStore
    @ObservedObject private var license = LicenseManager.shared
    @Environment(\.scenePhase) private var phase
    @State private var directIGPayload: DirectIGDropPayload?
    @State private var pendingOpenURL: URL?

    var body: some View {
        ZStack {
            Theme.bg.ignoresSafeArea()
            if !app.ageConfirmed {
                AgeGateView()
                    .transition(.opacity.combined(with: .scale(scale: 0.97)))
            } else if !app.onboardingCompleted {
                WelcomeOnboardingView {
                    withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) {
                        app.onboardingCompleted = true
                    }
                }
                .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .move(edge: .leading).combined(with: .opacity)))
            } else if !app.licenseActivated {
                LicenseGateView {
                    withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) {
                        app.licenseActivated = true
                    }
                }
                .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .move(edge: .leading).combined(with: .opacity)))
            } else if !app.passcodeChoiceCompleted {
                PasscodeSetupView(mode: .create)
                    .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))
            } else {
                if app.hasUnlockedOnce || !app.requirePasscodeOnOpen {
                    GoonedMainShell()
                        .transition(.opacity)
                }
                if !license.isAdmin, let maint = license.remoteConfig?.maintenance, !maint.isEmpty {
                    RemoteGateOverlay(
                        icon: "wrench.and.screwdriver.fill",
                        title: "Maintenance",
                        message: maint,
                        tinted: store.data.settings.tintedGlass
                    ) {
                        await license.verifySilently()
                    }
                    .zIndex(9)
                } else if !license.isAdmin, license.isUpdateRequired {
                    RemoteGateOverlay(
                        icon: "arrow.down.app.fill",
                        title: "Update Required",
                        message: "Please install FapFeed v\(license.remoteConfig?.minVersion ?? "") or newer to continue.",
                        tinted: store.data.settings.tintedGlass
                    ) {
                        await license.verifySilently()
                    }
                    .zIndex(9)
                }
                if app.isLocked {
                    LockView().transition(.opacity).zIndex(10)
                }
            }
            if phase != .active && app.hasPasscode && app.requirePasscodeOnOpen {
                PrivacyCover().zIndex(20)
            }
        }
        .animation(.spring(response: 0.45, dampingFraction: 0.86), value: app.ageConfirmed)
        .animation(.spring(response: 0.45, dampingFraction: 0.86), value: app.onboardingCompleted)
        .animation(.spring(response: 0.45, dampingFraction: 0.86), value: app.licenseActivated)
        .animation(.spring(response: 0.45, dampingFraction: 0.86), value: app.passcodeChoiceCompleted)
        .animation(.easeInOut(duration: 0.2), value: app.isLocked)
        .task {
            if license.status.isActivated && !license.status.isExpiredOrRevoked {
                await license.verifySilently()
                app.licenseActivated = license.isValidAccess
            }
        }
        .onOpenURL { url in
            if app.ageConfirmed && app.onboardingCompleted && app.licenseActivated && app.passcodeChoiceCompleted && !app.isLocked {
                handleUnlockedOpenURL(url)
            } else {
                pendingOpenURL = url
            }
        }
        .onChange(of: app.isLocked) { _, locked in
            if !locked, let pending = pendingOpenURL,
               app.ageConfirmed && app.onboardingCompleted && app.licenseActivated && app.passcodeChoiceCompleted {
                pendingOpenURL = nil
                handleUnlockedOpenURL(pending)
            }
        }
        .sheet(item: $directIGPayload) { payload in
            IGDirectSendSheet(videoURL: payload.videoURL, title: payload.title, referer: payload.referer)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .onChange(of: phase) { _, p in
            if p == .active {
                license.startLiveAutoSync()
                if license.status.isActivated && !license.status.isExpiredOrRevoked {
                    Task {
                        await license.verifySilently()
                        app.licenseActivated = license.isValidAccess
                    }
                }
            } else if p == .background {
                license.stopLiveAutoSync()
                app.lock()
                directIGPayload = nil
                store.saveNow()
                SmartTasteEngine.shared.saveNow()
                var bgId: UIBackgroundTaskIdentifier = .invalid
                bgId = UIApplication.shared.beginBackgroundTask(withName: "FapFeedCloudSync") {
                    if bgId != .invalid {
                        UIApplication.shared.endBackgroundTask(bgId)
                        bgId = .invalid
                    }
                }
                Task { @MainActor in
                    if license.isValidAccess {
                        _ = await license.syncBidirectionalBackup()
                    }
                    if bgId != .invalid {
                        UIApplication.shared.endBackgroundTask(bgId)
                        bgId = .invalid
                    }
                }
            }
        }
    }

    private func handleUnlockedOpenURL(_ url: URL) {
        Task {
            if url.scheme?.lowercased() == "tinytiny",
               url.host?.lowercased() == "directig",
               let dropId = url.pathComponents.last(where: { $0 != "/" }),
               license.isAdmin,
               let payload = await DirectIGDropPayload.fetchFromWorker(dropId: dropId) {
                directIGPayload = payload
                return
            }
            _ = await ShareService.shared.handleIncomingShare(url.absoluteString)
        }
    }
}

// MARK: - Exact gooned.app Bottom Dock Tabs

enum GoonedDockTab: Int, CaseIterable {
    case home = 0
    case likes = 1
    case browse = 2
    case profile = 3
}

enum HomeChannel: Hashable {
    case following, forYou
    case xForYou, xFollowing, xBookmarks, xImages
    case redditHome, redditPopular, redditSaved, redditUpvoted
    case rule34
    case pixiv
    case igReels, igFollowing, igSaved
    case ofForYou, ofTrending, ofLatest, ofDMs
    case longAll, longEporner, longXVideos, longPornhub, longXHamster, longSpankBang, longErome
    case custom
}

private struct RemoteGateOverlay: View {
    let icon: String
    let title: String
    let message: String
    let tinted: Bool
    let onRetry: () async -> Void
    @State private var checking = false

    var body: some View {
        ZStack {
            Color.clear.liquidGlassBackground(tinted: tinted)
            VStack(spacing: 18) {
                Image(systemName: icon)
                    .font(.system(size: 32, weight: .bold))
                    .foregroundStyle(Theme.accentBright)
                    .frame(width: 68, height: 68)
                    .liquidGlassCircle()
                Text(title)
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                Text(message)
                    .font(.system(size: 14))
                    .foregroundStyle(.white.opacity(0.75))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                Button {
                    Task {
                        checking = true
                        await onRetry()
                        checking = false
                    }
                } label: {
                    Group {
                        if checking { ProgressView().tint(.white) }
                        else { Text("Check Again").font(.system(size: 15, weight: .bold)) }
                    }
                    .frame(maxWidth: 180)
                    .padding(.vertical, 12)
                    .liquidGlassCapsule(active: true)
                }
                .disabled(checking)
            }
            .padding(24)
            .liquidGlassCard(cornerRadius: 24, tinted: tinted)
            .padding(.horizontal, 24)
        }
    }
}

/// Holds all channel FeedModels WITHOUT `@Published` properties so background feed updates
/// never trigger root `GoonedMainShell` re-renders, and instantiates non-primary channels lazily.
@MainActor
private final class FeedModelRegistry: ObservableObject {
    lazy var followingModel = FeedModel(source: .following)
    lazy var forYouModel = FeedModel(source: .forYou)
    lazy var xForYouModel = FeedModel(source: .xForYou)
    lazy var xFollowingModel = FeedModel(source: .xFollowing)
    lazy var xBookmarksModel = FeedModel(source: .xBookmarks)
    lazy var xImagesModel = FeedModel(source: .xImages)
    lazy var redditHomeModel = FeedModel(source: .redditHome)
    lazy var redditPopularModel = FeedModel(source: .redditPopular)
    lazy var redditSavedModel = FeedModel(source: .redditSaved)
    lazy var redditUpvotedModel = FeedModel(source: .redditUpvoted)
    lazy var r34Model = FeedModel(source: .rule34(""))
    lazy var pixivModel = FeedModel(source: .pixivSub(.forYou, ""))
    lazy var igReelsModel = FeedModel(source: .igReels)
    lazy var igFollowingModel = FeedModel(source: .igFollowing)
    lazy var igSavedModel = FeedModel(source: .igSaved)
    lazy var ofForYouModel = FeedModel(source: .ofForYou)
    lazy var ofTrendingModel = FeedModel(source: .ofTrending)
    lazy var ofLatestModel = FeedModel(source: .ofLatest)
    lazy var ofDMsModel = FeedModel(source: .ofDMs)
    lazy var longAllModel = FeedModel(source: .longVideos(.all))
    lazy var longEpornerModel = FeedModel(source: .longVideos(.eporner))
    lazy var longXVideosModel = FeedModel(source: .longVideos(.xvideos))
    lazy var longPornhubModel = FeedModel(source: .longVideos(.pornhub))
    lazy var longXHamsterModel = FeedModel(source: .longVideos(.xhamster))
    lazy var longSpankBangModel = FeedModel(source: .longVideos(.spankbang))
    lazy var longEromeModel = FeedModel(source: .longVideos(.erome))
    lazy var customModel = FeedModel(source: .forYou)
}

struct GoonedMainShell: View {
    @EnvironmentObject var store: UserStore
    @ObservedObject private var shareService = ShareService.shared
    @ObservedObject private var license = LicenseManager.shared
    @StateObject private var feeds = FeedModelRegistry()

    private var followingModel: FeedModel { feeds.followingModel }
    private var forYouModel: FeedModel { feeds.forYouModel }
    private var xForYouModel: FeedModel { feeds.xForYouModel }
    private var xFollowingModel: FeedModel { feeds.xFollowingModel }
    private var xBookmarksModel: FeedModel { feeds.xBookmarksModel }
    private var xImagesModel: FeedModel { feeds.xImagesModel }
    private var redditHomeModel: FeedModel { feeds.redditHomeModel }
    private var redditPopularModel: FeedModel { feeds.redditPopularModel }
    private var redditSavedModel: FeedModel { feeds.redditSavedModel }
    private var redditUpvotedModel: FeedModel { feeds.redditUpvotedModel }
    private var r34Model: FeedModel { feeds.r34Model }
    private var pixivModel: FeedModel { feeds.pixivModel }
    private var igReelsModel: FeedModel { feeds.igReelsModel }
    private var igFollowingModel: FeedModel { feeds.igFollowingModel }
    private var igSavedModel: FeedModel { feeds.igSavedModel }
    private var ofForYouModel: FeedModel { feeds.ofForYouModel }
    private var ofTrendingModel: FeedModel { feeds.ofTrendingModel }
    private var ofLatestModel: FeedModel { feeds.ofLatestModel }
    private var ofDMsModel: FeedModel { feeds.ofDMsModel }
    private var longAllModel: FeedModel { feeds.longAllModel }
    private var longEpornerModel: FeedModel { feeds.longEpornerModel }
    private var longXVideosModel: FeedModel { feeds.longXVideosModel }
    private var longPornhubModel: FeedModel { feeds.longPornhubModel }
    private var longXHamsterModel: FeedModel { feeds.longXHamsterModel }
    private var longSpankBangModel: FeedModel { feeds.longSpankBangModel }
    private var longEromeModel: FeedModel { feeds.longEromeModel }
    private var customModel: FeedModel { feeds.customModel }

    private struct CustomBackHistoryItem {
        let channel: HomeChannel
        let customSource: FeedSource?
        let customItems: [Gif]
        let customCursor: String?
        let customHasMore: Bool
        let postID: String?
        let returnTab: GoonedDockTab
        let creatorGridSource: FeedSource?
    }

    @ObservedObject private var taste = SmartTasteEngine.shared
    @State private var activeChannel: HomeChannel = .forYou
    @State private var lastXChannel: HomeChannel = .xForYou
    @State private var lastRedditChannel: HomeChannel = .redditHome
    @State private var lastIGChannel: HomeChannel = .igReels
    @State private var lastOFChannel: HomeChannel = .ofForYou
    @State private var lastLongChannel: HomeChannel = .longAll
    @State private var r34SubChannel: Rule34SubChannel = .all
    @State private var r34Query: String = ""
    @State private var r34Sort: String = "hot"
    @State private var r34GridMode: Bool = false
    @State private var showR34FilterBar: Bool = false
    @State private var pixivSubChannel: PixivSubChannel = .forYou
    @State private var followingPlatformFilter: FollowingPlatformFilter = .all
    @State private var showColdStartPicker: Bool = false
    @State private var slotPostIDs: [HomeChannel: String] = [:]
    @State private var customBackStack: [CustomBackHistoryItem] = []
    @State private var activeTab: GoonedDockTab = .home
    @State private var showSettingsModal = false
    @State private var showXLoginSheet = false
    @State private var showIGLoginSheet = false
    @State private var showRedditLoginSheet = false
    @State private var showPixivLoginSheet = false
    @State private var showR34KeySheet = false
    @State private var pendingFeedAfterLogin: FeedSource? = nil
    @State private var creatorGridSource: FeedSource? = nil
    @State private var didPrewarm = false

    private var tinted: Bool { store.data.settings.tintedGlass }

    private var isXChannel: Bool {
        activeChannel == .xForYou || activeChannel == .xFollowing || activeChannel == .xBookmarks || activeChannel == .xImages
    }

    private var isRedditChannel: Bool {
        activeChannel == .redditHome || activeChannel == .redditPopular || activeChannel == .redditSaved || activeChannel == .redditUpvoted
    }

    private var isIGChannel: Bool {
        activeChannel == .igReels || activeChannel == .igFollowing || activeChannel == .igSaved
    }

    private var isOFChannel: Bool {
        activeChannel == .ofForYou || activeChannel == .ofTrending || activeChannel == .ofLatest || activeChannel == .ofDMs
    }

    private var isLongChannel: Bool {
        activeChannel == .longAll || activeChannel == .longEporner || activeChannel == .longXVideos || activeChannel == .longPornhub || activeChannel == .longXHamster || activeChannel == .longSpankBang
    }

    private var activeModel: FeedModel {
        switch activeChannel {
        case .following: return followingModel
        case .forYou: return forYouModel
        case .xForYou: return xForYouModel
        case .xFollowing: return xFollowingModel
        case .xBookmarks: return xBookmarksModel
        case .xImages: return xImagesModel
        case .redditHome: return redditHomeModel
        case .redditPopular: return redditPopularModel
        case .redditSaved: return redditSavedModel
        case .redditUpvoted: return redditUpvotedModel
        case .rule34: return r34Model
        case .pixiv: return pixivModel
        case .igReels: return igReelsModel
        case .igFollowing: return igFollowingModel
        case .igSaved: return igSavedModel
        case .ofForYou: return ofForYouModel
        case .ofTrending: return ofTrendingModel
        case .ofLatest: return ofLatestModel
        case .ofDMs: return ofDMsModel
        case .longAll: return longAllModel
        case .longEporner: return longEpornerModel
        case .longXVideos: return longXVideosModel
        case .longPornhub: return longPornhubModel
        case .longXHamster: return longXHamsterModel
        case .longSpankBang: return longSpankBangModel
        case .longErome: return longEromeModel
        case .custom: return customModel
        }
    }

    private var currentPostIDBinding: Binding<String?> {
        Binding(
            get: { slotPostIDs[activeChannel] },
            set: { slotPostIDs[activeChannel] = $0 }
        )
    }

    private var isFollowingFeed: Bool {
        activeChannel == .following
    }

    var body: some View {
        ZStack {
            // 1. Main Full-Screen Feed Scroller (persistent per-channel models + instant horizontal swipe)
            FeedView(
                model: activeModel,
                isVisible: activeTab == .home && !showSettingsModal && !showXLoginSheet && !showIGLoginSheet && !showRedditLoginSheet && !showPixivLoginSheet && !showR34KeySheet && !showColdStartPicker && creatorGridSource == nil && !(activeChannel == .rule34 && r34GridMode),
                currentID: currentPostIDBinding,
                onOpenCategories: {
                    withAnimation(.spring(response: 0.22, dampingFraction: 0.88)) {
                        activeTab = .browse
                    }
                },
                onSelectSubreddit: { sub in
                    selectFeed(.subreddit(sub))
                },
                onSelectUser: { u in
                    selectFeed(.user(u))
                },
                onSelectXUser: { handle in
                    selectXFeedOrLogin(.xUser(handle))
                },
                onSelectIGUser: { handle in
                    selectIGFeedOrLogin(.igUser(handle))
                },
                onSelectRule34Tag: { tag in
                    selectFeed(.rule34(tag))
                },
                onSelectOFCreator: { creatorId, handle in
                    selectFeed(.ofCreator(id: creatorId, handle: handle, displayName: nil))
                },
                onConnectX: {
                    pendingFeedAfterLogin = activeModel.source.isXFeed ? activeModel.source : .xForYou
                    showXLoginSheet = true
                },
                onConnectIG: {
                    pendingFeedAfterLogin = activeModel.source.isIGFeed ? activeModel.source : .igReels
                    showIGLoginSheet = true
                },
                onConnectReddit: {
                    pendingFeedAfterLogin = activeModel.source.isRedditPersonalFeed ? activeModel.source : .redditHome
                    showRedditLoginSheet = true
                },
                onConnectPixiv: {
                    pendingFeedAfterLogin = activeModel.source.isPixivFeed ? activeModel.source : .pixivSub(pixivSubChannel, "")
                    showPixivLoginSheet = true
                }
            )
            .id(activeChannel)
            .background(
                HorizontalSwipeBridge(
                    isEnabled: activeTab == .home
                        && !showSettingsModal
                        && !showXLoginSheet
                        && !showIGLoginSheet
                        && !showRedditLoginSheet
                        && !showPixivLoginSheet
                        && !showR34KeySheet
                        && creatorGridSource == nil,
                    onSwipeLeft: { handleHorizontalFeedSwipe(dx: -100) },
                    onSwipeRight: { handleHorizontalFeedSwipe(dx: 100) }
                )
                .allowsHitTesting(false)
            )
            .opacity(activeTab == .home ? 1 : 0)
            .allowsHitTesting(activeTab == .home)

            // R7: Persistent Rule34 Gallery Grid View (opacity-toggled so scroll position is preserved on Back!)
            if activeChannel == .rule34 && activeTab == .home {
                ZStack {
                    Color.black.ignoresSafeArea()
                    Rule34MainGridView(model: r34Model) { tappedPost in
                        slotPostIDs[.rule34] = tappedPost.id
                        withAnimation(.easeInOut(duration: 0.2)) {
                            r34GridMode = false
                        }
                    }
                    .padding(.top, showR34FilterBar ? 235 : 108)
                }
                .opacity(r34GridMode ? 1 : 0)
                .allowsHitTesting(r34GridMode)
            }

            // 2. Top Bar on Home (auto-hides alongside bottom dock when controls are collapsed)
            if activeTab == .home && !store.data.settings.controlsCollapsed {
                VStack(spacing: 8) {
                    homeTopBar

                    // U5: Compact 10-second Cold-Start Taste Picker Banner when user has 0 signals
                    if activeChannel == .forYou,
                       store.data.algorithm.totalSignals == 0,
                       !store.data.algorithm.hasCompletedColdStart,
                       store.data.algorithm.boostedTags.isEmpty,
                       !showSettingsModal,
                       creatorGridSource == nil {
                        Button {
                            showColdStartPicker = true
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundStyle(Theme.accentBright)
                                Text("Personalize in 10s · Pick your favorite niches")
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(.white)
                                Spacer()
                                Text("Tune")
                                    .font(.caption.bold())
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .liquidGlassCapsule(active: true)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .liquidGlassCard(cornerRadius: 16, tinted: tinted)
                            .padding(.horizontal, 14)
                        }
                        .buttonStyle(ScalePressButtonStyle())
                    }
                    if activeChannel == .forYou,
                       !showSettingsModal,
                       !showXLoginSheet,
                       !showIGLoginSheet,
                       !showRedditLoginSheet,
                       !showPixivLoginSheet,
                       !showR34KeySheet,
                       creatorGridSource == nil,
                       let ann = license.activeAnnouncement {
                        HStack(spacing: 10) {
                            ZStack {
                                Circle()
                                    .fill(Theme.accent.opacity(0.24))
                                    .frame(width: 26, height: 26)
                                Image(systemName: "megaphone.fill")
                                    .font(.system(size: 11.5, weight: .bold))
                                    .foregroundStyle(Theme.accentBright)
                            }
                            Text(ann.text)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            Spacer(minLength: 4)
                            Button {
                                withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                                    license.dismissAnnouncement(ann.id)
                                }
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 10.5, weight: .bold))
                                    .foregroundStyle(.white.opacity(0.8))
                                    .frame(width: 24, height: 24)
                                    .background(Color.white.opacity(0.12), in: Circle())
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(Color(red: 0.14, green: 0.04, blue: 0.09).opacity(0.92))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                                        .stroke(Theme.accentBright.opacity(0.45), lineWidth: 1)
                                )
                        )
                        .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
                        .padding(.horizontal, 14)
                        .transition(.move(edge: .top).combined(with: .opacity))
                    }
                    Spacer()
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            }

            // 3. Likes & Offline Vault Overlay
            if activeTab == .likes {
                GoonedLikesView(
                    onOpenSettings: { showSettingsModal = true },
                    onStartStash: {
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                            activeTab = .home
                        }
                    },
                    onPlayLikedPost: { post in
                        pushCustomBackHistory(returnTab: .likes)
                        customModel.switchSource(.list(title: "Liked"), initialItems: store.data.liked)
                        slotPostIDs[.custom] = post.id
                        activeChannel = .custom
                        withAnimation(.spring(response: 0.22, dampingFraction: 0.88)) {
                            activeTab = .home
                        }
                    },
                    onPlayOfflinePost: { post in
                        pushCustomBackHistory(returnTab: .likes)
                        customModel.switchSource(.list(title: "Offline Vault"), initialItems: store.data.downloaded)
                        slotPostIDs[.custom] = post.id
                        activeChannel = .custom
                        withAnimation(.spring(response: 0.22, dampingFraction: 0.88)) {
                            activeTab = .home
                        }
                    }
                )
                .transition(.opacity)
            }

            // 4. Browse / Search / Categories / X / Instagram / Rule34 Fullscreen Overlay
            if activeTab == .browse {
                let defaultScope: GoonedBrowseOverlay.SearchScope = {
                    switch activeChannel {
                    case .longErome: return .erome
                    case .xForYou, .xFollowing, .xBookmarks, .xImages: return .x
                    case .redditHome, .redditPopular, .redditSaved, .redditUpvoted: return .reddit
                    case .igReels, .igFollowing, .igSaved: return .ig
                    case .ofForYou, .ofTrending, .ofLatest, .ofDMs: return .of
                    case .rule34: return .rule34
                    case .pixiv: return .pixiv
                    case .longAll, .longEporner, .longXVideos, .longPornhub, .longXHamster, .longSpankBang: return .long
                    default: return .all
                    }
                }()
                GoonedBrowseOverlay(
                    initialScope: defaultScope,
                    onClose: {
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                            activeTab = .home
                        }
                    },
                    onSelectFeed: { src in
                        if src.isXFeed {
                            selectXFeedOrLogin(src)
                        } else if src.isIGFeed {
                            selectIGFeedOrLogin(src)
                        } else if src.isRedditPersonalFeed {
                            selectRedditFeedOrLogin(src)
                        } else {
                            selectFeed(src)
                        }
                    },
                    onOpenPost: { post in
                        openSharedPost(post)
                    },
                    onConnectX: {
                        pendingFeedAfterLogin = .xForYou
                        showXLoginSheet = true
                    },
                    onConnectIG: {
                        pendingFeedAfterLogin = .igReels
                        showIGLoginSheet = true
                    },
                    onSetupR34Key: {
                        showR34KeySheet = true
                    }
                )
                .transition(.opacity)
            }

            // 5. Profile / Follows Overlay
            if activeTab == .profile {
                GoonedFollowsView(
                    onOpenSettings: { showSettingsModal = true },
                    onSelectFeed: { src in
                        if src.isXFeed {
                            selectXFeedOrLogin(src)
                        } else if src.isIGFeed {
                            selectIGFeedOrLogin(src)
                        } else if src.isRedditPersonalFeed {
                            selectRedditFeedOrLogin(src)
                        } else {
                            selectFeed(src)
                        }
                    },
                    onConnectX: {
                        pendingFeedAfterLogin = .xForYou
                        showXLoginSheet = true
                    },
                    onConnectIG: {
                        pendingFeedAfterLogin = .igReels
                        showIGLoginSheet = true
                    }
                )
                .transition(.opacity)
            }

            // 6. Floating Liquid Glass Bottom Dock
            if activeTab != .browse && !(activeTab == .home && store.data.settings.controlsCollapsed) {
                VStack {
                    Spacer()
                    goonedBottomDock
                        .padding(.horizontal, 28)
                        .padding(.bottom, 14)
                        .gesture(
                            DragGesture(minimumDistance: 12)
                                .onEnded { val in
                                    if val.translation.height > 16 && activeTab == .home {
                                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                        withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                                            store.data.settings.controlsCollapsed = true
                                        }
                                    }
                                }
                        )
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            // 7. Liquid Glass Settings Modal
            if showSettingsModal {
                GoonedSettingsModal(
                    isPresented: $showSettingsModal,
                    onConnectX: {
                        showSettingsModal = false
                        pendingFeedAfterLogin = nil
                        showXLoginSheet = true
                    },
                    onConnectIG: {
                        showSettingsModal = false
                        pendingFeedAfterLogin = nil
                        showIGLoginSheet = true
                    },
                    onConnectReddit: {
                        showSettingsModal = false
                        pendingFeedAfterLogin = nil
                        showRedditLoginSheet = true
                    },
                    onConnectPixiv: {
                        showSettingsModal = false
                        pendingFeedAfterLogin = nil
                        showPixivLoginSheet = true
                    },
                    onSetupR34Key: {
                        showSettingsModal = false
                        showR34KeySheet = true
                    }
                )
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
                .zIndex(30)
            }

            // 8. Creator / Tag Grid Overlay (tap any post to launch scroller from that item)
            if let gridSrc = creatorGridSource {
                CreatorProfileGridView(
                    source: gridSrc,
                    onClose: {
                        withAnimation(.easeOut(duration: 0.16)) {
                            creatorGridSource = nil
                        }
                    },
                    onSelectPost: { post, loadedItems, cursor, canLoadMore in
                        pushCustomBackHistory(returnTab: activeTab, creatorGridSource: gridSrc)
                        customModel.switchSource(
                            gridSrc,
                            initialItems: loadedItems,
                            cursor: cursor,
                            allowLoadMore: canLoadMore
                        )
                        slotPostIDs[.custom] = post.id
                        activeChannel = .custom
                        withAnimation(.easeOut(duration: 0.16)) {
                            creatorGridSource = nil
                            activeTab = .home
                        }
                    }
                )
                .id(gridSrc.displayTitle)
                .transition(.move(edge: .trailing).combined(with: .opacity))
                .zIndex(25)
            }
        }
        .animation(.easeOut(duration: 0.14), value: activeTab)
        .animation(.easeOut(duration: 0.14), value: showSettingsModal)
        .animation(.spring(response: 0.25, dampingFraction: 0.85), value: store.data.settings.controlsCollapsed)
        .task {
            // Channels load lazily on first visit to keep cold launch & scrolling 100% freeze-free
            didPrewarm = true
        }
        .sheet(isPresented: $showXLoginSheet) {
            XLoginSheet {
                let target = pendingFeedAfterLogin ?? .xForYou
                pendingFeedAfterLogin = nil
                selectFeed(target, forceReload: true)
            }
            .environmentObject(store)
        }
        .sheet(isPresented: $showIGLoginSheet) {
            InstagramLoginSheet {
                let target = pendingFeedAfterLogin ?? .igReels
                pendingFeedAfterLogin = nil
                selectFeed(target, forceReload: true)
            }
            .environmentObject(store)
        }
        .sheet(isPresented: $showRedditLoginSheet) {
            RedditLoginSheet {
                let target = pendingFeedAfterLogin ?? .redditHome
                pendingFeedAfterLogin = nil
                selectFeed(target, forceReload: true)
            }
            .environmentObject(store)
        }
        .sheet(isPresented: $showPixivLoginSheet) {
            PixivLoginSheet {
                let target = pendingFeedAfterLogin ?? .pixivSub(pixivSubChannel, "")
                pendingFeedAfterLogin = nil
                selectFeed(target, forceReload: true)
            }
            .environmentObject(store)
        }
        .sheet(isPresented: $showR34KeySheet) {
            Rule34KeySheet()
                .environmentObject(store)
        }
        .sheet(isPresented: $showColdStartPicker) {
            ColdStartTastePickerSheet {
                forYouModel.refreshTailForUpdatedTaste(currentID: slotPostIDs[.forYou])
            }
            .environmentObject(store)
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .onChange(of: shareService.pendingReceivedPost) { _, post in
            if let post {
                openSharedPost(post)
                shareService.pendingReceivedPost = nil
            }
        }
        .onChange(of: shareService.pendingReceivedPosts) { _, posts in
            if let posts, !posts.isEmpty {
                openSharedCollection(posts, title: shareService.pendingReceivedTitle ?? "Shared Collection")
                shareService.pendingReceivedPosts = nil
                shareService.pendingReceivedTitle = nil
            }
        }
        .onChange(of: activeChannel) { _, _ in syncOrientationLock() }
        .onChange(of: activeTab) { _, _ in syncOrientationLock() }
        .onChange(of: customModel.source) { _, _ in syncOrientationLock() }
        .onChange(of: store.data.algorithm.boostedTags) { _, _ in
            forYouModel.refreshTailForUpdatedTaste(currentID: slotPostIDs[.forYou])
            if store.data.xSession.isConnected {
                xForYouModel.refreshTailForUpdatedTaste(currentID: slotPostIDs[.xForYou])
            }
            ofForYouModel.refreshTailForUpdatedTaste(currentID: slotPostIDs[.ofForYou])
            r34Model.refreshTailForUpdatedTaste(currentID: slotPostIDs[.rule34])
            if store.data.pixivSession.isConnected {
                pixivModel.refreshTailForUpdatedTaste(currentID: slotPostIDs[.pixiv])
            }
            longEromeModel.refreshTailForUpdatedTaste(currentID: slotPostIDs[.longErome])
            longAllModel.refreshTailForUpdatedTaste(currentID: slotPostIDs[.longAll])
        }
        .onChange(of: store.data.algorithm.blockedTags) { _, _ in
            forYouModel.purgeSuppressedItems(afterCurrentID: slotPostIDs[.forYou], purgeUpcomingOF: false)
            xForYouModel.purgeSuppressedItems(afterCurrentID: slotPostIDs[.xForYou], purgeUpcomingOF: false)
            ofForYouModel.purgeSuppressedItems(afterCurrentID: slotPostIDs[.ofForYou], purgeUpcomingOF: false)
            r34Model.purgeSuppressedItems(afterCurrentID: slotPostIDs[.rule34], purgeUpcomingOF: false)
            pixivModel.purgeSuppressedItems(afterCurrentID: slotPostIDs[.pixiv], purgeUpcomingOF: false)
            longEromeModel.purgeSuppressedItems(afterCurrentID: slotPostIDs[.longErome], purgeUpcomingOF: false)
            longAllModel.purgeSuppressedItems(afterCurrentID: slotPostIDs[.longAll], purgeUpcomingOF: false)
        }
    }

    private func openSharedPost(_ post: Gif) {
        pushCustomBackHistory(returnTab: activeTab)
        customModel.switchSource(.list(title: "Shared Drop"), initialItems: [post])
        slotPostIDs[.custom] = post.id
        activeChannel = .custom
        withAnimation(.spring(response: 0.22, dampingFraction: 0.88)) {
            activeTab = .home
        }
    }

    private func openSharedCollection(_ posts: [Gif], title: String) {
        pushCustomBackHistory(returnTab: activeTab)
        customModel.switchSource(.list(title: title), initialItems: posts)
        slotPostIDs[.custom] = posts.first?.id
        activeChannel = .custom
        withAnimation(.spring(response: 0.22, dampingFraction: 0.88)) {
            activeTab = .home
        }
    }

    private func syncOrientationLock() {
        let allowLandscape = (activeTab == .home)
        let target: UIInterfaceOrientationMask = allowLandscape ? .allButUpsideDown : .portrait
        guard OrientationDelegate.orientationLock != target else { return }
        if allowLandscape {
            OrientationDelegate.setOrientation(.allButUpsideDown)
        } else {
            OrientationDelegate.setOrientation(.portrait, rotateTo: .portrait)
        }
    }

    private func pushCustomBackHistory(returnTab: GoonedDockTab = .home, creatorGridSource: FeedSource? = nil) {
        let item = CustomBackHistoryItem(
            channel: activeChannel,
            customSource: activeChannel == .custom ? customModel.source : nil,
            customItems: activeChannel == .custom ? customModel.items : [],
            customCursor: activeChannel == .custom ? customModel.currentAfterCursor : nil,
            customHasMore: activeChannel == .custom ? customModel.canLoadMore : true,
            postID: slotPostIDs[activeChannel],
            returnTab: returnTab,
            creatorGridSource: creatorGridSource
        )
        customBackStack.append(item)
        if customBackStack.count > 16 {
            customBackStack.removeFirst(customBackStack.count - 16)
        }
    }

    private func popCustomFeed() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if let prev = customBackStack.popLast() {
            if prev.channel == .custom {
                customModel.switchSource(
                    prev.customSource ?? .forYou,
                    initialItems: prev.customItems,
                    cursor: prev.customCursor,
                    allowLoadMore: prev.customHasMore
                )
                slotPostIDs[.custom] = prev.postID
                activeChannel = .custom
            } else {
                activeChannel = prev.channel
                if let pid = prev.postID {
                    slotPostIDs[prev.channel] = pid
                }
            }
            if activeTab != prev.returnTab {
                withAnimation(.easeOut(duration: 0.16)) {
                    activeTab = prev.returnTab
                }
            }
            if let gridSrc = prev.creatorGridSource {
                withAnimation(.easeOut(duration: 0.16)) {
                    creatorGridSource = gridSrc
                }
            }
        } else {
            selectFeed(.forYou)
        }
    }

    private func isCreatorProfileSource(_ src: FeedSource) -> Bool {
        switch src {
        case .user, .xUser, .igUser, .ofCreator, .subreddit, .pixivUser, .fanboxCreator:
            return true
        case .rule34(let tag):
            return !tag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        default:
            return false
        }
    }

    private func selectFeed(_ src: FeedSource, forceReload: Bool = false) {
        if !forceReload && isCreatorProfileSource(src) {
            withAnimation(.easeOut(duration: 0.16)) {
                creatorGridSource = src
            }
            return
        }
        switch src {
        case .following:
            customBackStack.removeAll()
            activeChannel = .following
            if forceReload {
                slotPostIDs[.following] = nil
                Task { await followingModel.refresh(rotateCursor: true) }
            }
        case .forYou:
            customBackStack.removeAll()
            activeChannel = .forYou
            if forceReload {
                slotPostIDs[.forYou] = nil
                Task { await forYouModel.refresh(rotateCursor: true) }
            }
        case .xForYou:
            customBackStack.removeAll()
            activeChannel = .xForYou
            lastXChannel = .xForYou
            if forceReload {
                slotPostIDs[.xForYou] = nil
                Task { await xForYouModel.refresh(rotateCursor: true) }
            }
        case .xFollowing:
            customBackStack.removeAll()
            activeChannel = .xFollowing
            lastXChannel = .xFollowing
            if forceReload {
                slotPostIDs[.xFollowing] = nil
                Task { await xFollowingModel.refresh(rotateCursor: true) }
            }
        case .xBookmarks:
            customBackStack.removeAll()
            activeChannel = .xBookmarks
            lastXChannel = .xBookmarks
            if forceReload {
                slotPostIDs[.xBookmarks] = nil
                Task { await xBookmarksModel.refresh(rotateCursor: true) }
            }
        case .xImages:
            customBackStack.removeAll()
            activeChannel = .xImages
            lastXChannel = .xImages
            if forceReload {
                slotPostIDs[.xImages] = nil
                Task { await xImagesModel.refresh(rotateCursor: true) }
            }
        case .redditHome:
            customBackStack.removeAll()
            activeChannel = .redditHome
            lastRedditChannel = .redditHome
            if forceReload {
                slotPostIDs[.redditHome] = nil
                Task { await redditHomeModel.refresh(rotateCursor: true) }
            }
        case .redditPopular:
            customBackStack.removeAll()
            activeChannel = .redditPopular
            lastRedditChannel = .redditPopular
            if forceReload {
                slotPostIDs[.redditPopular] = nil
                Task { await redditPopularModel.refresh(rotateCursor: true) }
            }
        case .redditSaved:
            customBackStack.removeAll()
            activeChannel = .redditSaved
            lastRedditChannel = .redditSaved
            if forceReload {
                slotPostIDs[.redditSaved] = nil
                Task { await redditSavedModel.refresh(rotateCursor: true) }
            }
        case .redditUpvoted:
            customBackStack.removeAll()
            activeChannel = .redditUpvoted
            lastRedditChannel = .redditUpvoted
            if forceReload {
                slotPostIDs[.redditUpvoted] = nil
                Task { await redditUpvotedModel.refresh(rotateCursor: true) }
            }
        case .rule34(let tag) where tag.isEmpty:
            customBackStack.removeAll()
            activeChannel = .rule34
            if r34Model.source != .rule34Sub(r34SubChannel, r34Query) {
                r34Model.switchSource(.rule34Sub(r34SubChannel, r34Query))
            } else if forceReload {
                slotPostIDs[.rule34] = nil
                Task { await r34Model.refresh(rotateCursor: true) }
            }
        case .rule34Sub(let sub, let q):
            customBackStack.removeAll()
            activeChannel = .rule34
            r34SubChannel = sub
            r34Query = q
            slotPostIDs[.rule34] = nil
            r34Model.switchSource(.rule34Sub(sub, q))
        case .pixivSub(let sub, let q):
            customBackStack.removeAll()
            activeChannel = .pixiv
            pixivSubChannel = sub
            if pixivModel.source != .pixivSub(sub, q) {
                slotPostIDs[.pixiv] = nil
                pixivModel.switchSource(.pixivSub(sub, q))
            } else if forceReload || pixivModel.items.isEmpty {
                slotPostIDs[.pixiv] = nil
                Task { await pixivModel.refresh(rotateCursor: forceReload) }
            }
        case .igReels:
            customBackStack.removeAll()
            activeChannel = .igReels
            lastIGChannel = .igReels
            if forceReload {
                slotPostIDs[.igReels] = nil
                Task { await igReelsModel.refresh(rotateCursor: true) }
            }
        case .igFollowing:
            customBackStack.removeAll()
            activeChannel = .igFollowing
            lastIGChannel = .igFollowing
            if forceReload {
                slotPostIDs[.igFollowing] = nil
                Task { await igFollowingModel.refresh(rotateCursor: true) }
            }
        case .igSaved:
            customBackStack.removeAll()
            activeChannel = .igSaved
            lastIGChannel = .igSaved
            if forceReload {
                slotPostIDs[.igSaved] = nil
                Task { await igSavedModel.refresh(rotateCursor: true) }
            }
        case .ofForYou:
            customBackStack.removeAll()
            activeChannel = .ofForYou
            lastOFChannel = .ofForYou
            if forceReload {
                slotPostIDs[.ofForYou] = nil
                Task { await ofForYouModel.refresh(rotateCursor: true) }
            }
        case .ofTrending:
            customBackStack.removeAll()
            activeChannel = .ofTrending
            lastOFChannel = .ofTrending
            if forceReload {
                slotPostIDs[.ofTrending] = nil
                Task { await ofTrendingModel.refresh(rotateCursor: true) }
            }
        case .ofLatest:
            customBackStack.removeAll()
            activeChannel = .ofLatest
            lastOFChannel = .ofLatest
            if forceReload {
                slotPostIDs[.ofLatest] = nil
                Task { await ofLatestModel.refresh(rotateCursor: true) }
            }
        case .ofDMs:
            customBackStack.removeAll()
            activeChannel = .ofDMs
            lastOFChannel = .ofDMs
            if forceReload {
                slotPostIDs[.ofDMs] = nil
                Task { await ofDMsModel.refresh(rotateCursor: true) }
            }
        case .longVideos(let site):
            customBackStack.removeAll()
            let mapped: HomeChannel
            let model: FeedModel
            switch site {
            case .all: mapped = .longAll; model = longAllModel
            case .eporner: mapped = .longEporner; model = longEpornerModel
            case .xvideos: mapped = .longXVideos; model = longXVideosModel
            case .pornhub: mapped = .longPornhub; model = longPornhubModel
            case .xhamster: mapped = .longXHamster; model = longXHamsterModel
            case .spankbang: mapped = .longSpankBang; model = longSpankBangModel
            case .erome: mapped = .longErome; model = longEromeModel
            }
            activeChannel = mapped
            lastLongChannel = mapped
            if forceReload {
                slotPostIDs[mapped] = nil
                Task { await model.refresh(rotateCursor: true) }
            }
        default:
            if activeChannel != .custom || customModel.source != src || activeTab != .home {
                pushCustomBackHistory(returnTab: activeTab)
            }
            activeChannel = .custom
            if customModel.source != src || forceReload {
                slotPostIDs[.custom] = nil
                customModel.switchSource(src)
            }
        }

        if activeTab != .home {
            withAnimation(.easeOut(duration: 0.16)) {
                activeTab = .home
            }
        }
    }

    private func selectXFeedOrLogin(_ src: FeedSource) {
        if store.data.xSession.isConnected {
            selectFeed(src)
        } else {
            if !isCreatorProfileSource(src) { selectFeed(src) }
            pendingFeedAfterLogin = src
            showXLoginSheet = true
        }
    }

    private func selectIGFeedOrLogin(_ src: FeedSource) {
        if store.data.igSession.isConnected {
            selectFeed(src)
        } else {
            if !isCreatorProfileSource(src) { selectFeed(src) }
            pendingFeedAfterLogin = src
            showIGLoginSheet = true
        }
    }

    private func selectRedditFeedOrLogin(_ src: FeedSource) {
        if store.data.redditSession.isConnected {
            selectFeed(src)
        } else {
            if !isCreatorProfileSource(src) { selectFeed(src) }
            pendingFeedAfterLogin = src
            showRedditLoginSheet = true
        }
    }

    private var homeChannelIndex: Int {
        switch activeChannel {
        case .following: return 0
        case .forYou, .custom: return 1
        case .xForYou, .xFollowing, .xBookmarks, .xImages: return 2
        case .redditHome, .redditPopular, .redditSaved, .redditUpvoted: return 3
        case .rule34: return 4
        case .pixiv: return 5
        case .igReels, .igFollowing, .igSaved: return 6
        case .ofForYou, .ofTrending, .ofLatest, .ofDMs: return 7
        case .longAll, .longEporner, .longXVideos, .longPornhub, .longXHamster, .longSpankBang: return 8
        case .longErome: return 9
        }
    }

    private func handleHorizontalFeedSwipe(dx: CGFloat) {
        if let pid = slotPostIDs[activeChannel], MediaMetaRegistry.albumItems(for: pid).count > 1 {
            return
        }
        let channels: [FeedSource] = [.following, .forYou, .xForYou, .redditHome, .rule34(""), .pixivSub(pixivSubChannel, ""), .igReels, .ofForYou, .longVideos(.all), .longVideos(.erome)]
        let cur = homeChannelIndex
        // Swipe left (dx < 0) moves forward: Following -> For You -> X -> Reddit -> R34 -> IG -> OF -> Long Videos
        // Swipe right (dx > 0) moves backward
        let nextIdx = dx < 0 ? cur + 1 : cur - 1
        guard channels.indices.contains(nextIdx) else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let target = channels[nextIdx]
        if target.isXFeed {
            selectXFeedOrLogin(target)
        } else if target.isRedditPersonalFeed {
            selectRedditFeedOrLogin(target)
        } else if target.isIGFeed {
            selectIGFeedOrLogin(target)
        } else {
            selectFeed(target)
        }
    }

    // MARK: - Home Top Bar (`🔍` | Auto-Centered Channel Rail | `⚙️`)

    private var homeTopBar: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                // Left: Search Circle Button
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    activeTab = .browse
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 38, height: 38)
                        .liquidGlassCircle(tinted: tinted)
                }
                .buttonStyle(ScalePressButtonStyle())
                .fixedSize()

                if activeChannel == .custom {
                    Spacer(minLength: 4)
                    customFeedTitlePill
                    Spacer(minLength: 4)
                } else {
                    channelRail
                }

                // Right: Gear Settings Circle Button
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    showSettingsModal = true
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 38, height: 38)
                        .liquidGlassCircle(tinted: tinted)
                }
                .buttonStyle(ScalePressButtonStyle())
                .fixedSize()
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)

            // Secondary sub-feed switcher directly beneath the centered channel
            if activeChannel == .following {
                followingPlatformFilterBar
            } else if activeChannel == .forYou {
                forYouSessionModeBar
            } else if activeChannel == .rule34 {
                rule34SubChannelBar
            } else if activeChannel == .pixiv {
                pixivSubChannelBar
            } else if isXChannel {
                subChannelBar([
                    (.xForYou, "For You", .xForYou),
                    (.xFollowing, "Following", .xFollowing),
                    (.xBookmarks, "Bookmarks", .xBookmarks),
                    (.xImages, "Image Only", .xImages)
                ]) { selectXFeedOrLogin($0) }
            } else if isRedditChannel {
                subChannelBar([
                    (.redditHome, "Home", .redditHome),
                    (.redditPopular, "Following", .redditPopular),
                    (.redditSaved, "Saved", .redditSaved),
                    (.redditUpvoted, "Upvoted", .redditUpvoted)
                ]) { selectRedditFeedOrLogin($0) }
            } else if isIGChannel {
                subChannelBar([
                    (.igReels, "Reels", .igReels),
                    (.igFollowing, "Following", .igFollowing),
                    (.igSaved, "Saved", .igSaved)
                ]) { selectIGFeedOrLogin($0) }
            } else if isOFChannel {
                subChannelBar([
                    (.ofForYou, "For You", .ofForYou),
                    (.ofTrending, "Trending", .ofTrending),
                    (.ofLatest, "Latest", .ofLatest),
                    (.ofDMs, "DMs", .ofDMs)
                ]) { selectFeed($0) }
            } else if isLongChannel {
                subChannelBar([
                    (.longVideos(.all), "All", .longAll),
                    (.longVideos(.eporner), "Eporner", .longEporner),
                    (.longVideos(.xvideos), "XVideos", .longXVideos),
                    (.longVideos(.pornhub), "Pornhub", .longPornhub),
                    (.longVideos(.xhamster), "xHamster", .longXHamster),
                    (.longVideos(.spankbang), "SpankBang", .longSpankBang)
                ]) { selectFeed($0) }
            }
        }
    }

    /// Horizontally scrollable channel rail that smoothly glides the active channel to center.
    private var channelRail: some View {
        GeometryReader { geo in
            let edgePad = max(12, (geo.size.width - 72) / 2)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        Color.clear.frame(width: edgePad, height: 1)

                        textChannelButton(
                            id: 0,
                            title: "Following",
                            active: isFollowingFeed
                        ) {
                            selectFeed(.following, forceReload: activeChannel == .following)
                        }

                        textChannelButton(
                            id: 1,
                            title: "For You",
                            active: activeChannel == .forYou
                        ) {
                            selectFeed(.forYou, forceReload: activeChannel == .forYou)
                        }

                        brandChannelButton(id: 2, active: isXChannel) {
                            if isXChannel && store.data.xSession.isConnected {
                                selectFeed(activeModel.source, forceReload: true)
                            } else {
                                let target: FeedSource = lastXChannel == .xFollowing ? .xFollowing : (lastXChannel == .xBookmarks ? .xBookmarks : (lastXChannel == .xImages ? .xImages : .xForYou))
                                selectXFeedOrLogin(target)
                            }
                        } label: {
                            BrandLogoX(active: isXChannel, connected: store.data.xSession.isConnected)
                        }

                        brandChannelButton(id: 3, active: isRedditChannel) {
                            if isRedditChannel && store.data.redditSession.isConnected {
                                selectFeed(activeModel.source, forceReload: true)
                            } else {
                                let target: FeedSource
                                switch lastRedditChannel {
                                case .redditPopular: target = .redditPopular
                                case .redditSaved: target = .redditSaved
                                case .redditUpvoted: target = .redditUpvoted
                                default: target = .redditHome
                                }
                                selectRedditFeedOrLogin(target)
                            }
                        } label: {
                            BrandLogoReddit(active: isRedditChannel, connected: store.data.redditSession.isConnected)
                        }

                        brandChannelButton(id: 4, active: activeChannel == .rule34) {
                            selectFeed(.rule34(""), forceReload: activeChannel == .rule34)
                        } label: {
                            BrandLogoRule34(active: activeChannel == .rule34)
                        }

                        brandChannelButton(id: 5, active: activeChannel == .pixiv) {
                            selectFeed(.pixivSub(pixivSubChannel, ""), forceReload: activeChannel == .pixiv)
                        } label: {
                            BrandLogoPixiv(active: activeChannel == .pixiv, connected: store.data.pixivSession.isConnected)
                        }

                        brandChannelButton(id: 6, active: isIGChannel) {
                            if isIGChannel && store.data.igSession.isConnected {
                                selectFeed(activeModel.source, forceReload: true)
                            } else {
                                let target: FeedSource = lastIGChannel == .igFollowing ? .igFollowing : (lastIGChannel == .igSaved ? .igSaved : .igReels)
                                selectIGFeedOrLogin(target)
                            }
                        } label: {
                            BrandLogoInstagram(active: isIGChannel, connected: store.data.igSession.isConnected)
                        }

                        brandChannelButton(id: 7, active: isOFChannel) {
                            if isOFChannel {
                                selectFeed(activeModel.source, forceReload: true)
                            } else {
                                let target: FeedSource
                                switch lastOFChannel {
                                case .ofTrending: target = .ofTrending
                                case .ofLatest: target = .ofLatest
                                case .ofDMs: target = .ofDMs
                                default: target = .ofForYou
                                }
                                selectFeed(target)
                            }
                        } label: {
                            BrandLogoOnlyFans(active: isOFChannel)
                        }

                        brandChannelButton(id: 8, active: isLongChannel) {
                            if isLongChannel {
                                selectFeed(activeModel.source, forceReload: true)
                            } else {
                                let targetSite: LongVideoSite
                                switch lastLongChannel {
                                case .longEporner: targetSite = .eporner
                                case .longXVideos: targetSite = .xvideos
                                case .longPornhub: targetSite = .pornhub
                                case .longXHamster: targetSite = .xhamster
                                case .longSpankBang: targetSite = .spankbang
                                default: targetSite = .all
                                }
                                selectFeed(.longVideos(targetSite))
                            }
                        } label: {
                            BrandLogoLongVideos(active: isLongChannel)
                        }

                        brandChannelButton(id: 9, active: activeChannel == .longErome) {
                            selectFeed(.longVideos(.erome), forceReload: activeChannel == .longErome)
                        } label: {
                            BrandLogoErome(active: activeChannel == .longErome)
                        }

                        Color.clear.frame(width: edgePad, height: 1)
                    }
                    .frame(minHeight: 38)
                    .shadow(color: .black.opacity(0.6), radius: 4)
                }
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0.0),
                            .init(color: .black, location: 0.09),
                            .init(color: .black, location: 0.91),
                            .init(color: .clear, location: 1.0)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .onAppear {
                    proxy.scrollTo(homeChannelIndex, anchor: .center)
                    DispatchQueue.main.async {
                        proxy.scrollTo(homeChannelIndex, anchor: .center)
                    }
                }
                .onChange(of: activeChannel) { _, _ in
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                        proxy.scrollTo(homeChannelIndex, anchor: .center)
                    }
                }
            }
        }
        .frame(height: 38)
    }

    private func textChannelButton(id: Int, title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            VStack(spacing: 3) {
                Text(title)
                    .font(.system(size: active ? 15 : 13.5, weight: active ? .bold : .medium))
                    .foregroundStyle(active ? .white : .white.opacity(0.60))
                    .fixedSize()
                Capsule()
                    .fill(active ? Color.white : Color.clear)
                    .frame(width: 16, height: 2.5)
            }
            .padding(.horizontal, 2)
        }
        .buttonStyle(ScalePressButtonStyle())
        .id(id)
    }

    private func brandChannelButton<Content: View>(
        id: Int,
        active: Bool,
        action: @escaping () -> Void,
        @ViewBuilder label: () -> Content
    ) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            label()
                .scaleEffect(active ? 1.08 : 0.90)
                .opacity(active ? 1.0 : 0.70)
                .animation(.easeOut(duration: 0.16), value: active)
        }
        .buttonStyle(ScalePressButtonStyle())
        .id(id)
    }

    private var availableFollowingPlatforms: [FollowingPlatformFilter] {
        var platforms: [FollowingPlatformFilter] = []
        if !store.data.followedXUsers.isEmpty || store.data.xSession.isConnected {
            platforms.append(.x)
        }
        if !store.data.followedSubreddits.isEmpty || !store.data.followedUsers.isEmpty || store.data.redditSession.isConnected {
            platforms.append(.reddit)
        }
        if !store.data.savedRule34Tags.isEmpty {
            platforms.append(.rule34)
        }
        if !store.data.followedIGUsers.isEmpty || store.data.igSession.isConnected {
            platforms.append(.instagram)
        }
        if !store.data.followedOFCreators.isEmpty {
            platforms.append(.onlyfans)
        }
        if store.data.pixivSession.isConnected {
            platforms.append(.pixiv)
        }
        return platforms
    }

    /// Dynamic Following Platform Filter Bar — shows All + only platforms where the user follows creators or is connected.
    @ViewBuilder
    private var followingPlatformFilterBar: some View {
        let platforms = availableFollowingPlatforms
        if !platforms.isEmpty {
            let options: [FollowingPlatformFilter] = [.all] + platforms
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(options) { filter in
                        let active = followingPlatformFilter == filter
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            followingPlatformFilter = filter
                            slotPostIDs[.following] = nil
                            followingModel.setFollowingPlatformFilter(filter)
                        } label: {
                            Text(filter.label)
                                .font(.system(size: filter == .all ? 12.5 : 13, weight: active ? .bold : .semibold, design: filter == .all ? .default : .rounded))
                                .foregroundStyle(active ? .white : .white.opacity(0.66))
                                .padding(.horizontal, filter == .all ? 12 : 10)
                                .padding(.vertical, 5)
                                .background(
                                    Capsule()
                                        .fill(active ? Color.white.opacity(0.22) : Color.clear)
                                        .overlay(
                                            Capsule()
                                                .stroke(active ? Color.white.opacity(0.45) : Color.clear, lineWidth: 1)
                                        )
                                )
                        }
                        .buttonStyle(ScalePressButtonStyle())
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
            }
            .liquidGlassCapsule(tinted: tinted)
            .padding(.horizontal, 14)
        }
    }

    /// U3: Compact Session Mode / Vibe Switcher Pill in For You header (Incognito pauses learning).
    private var forYouSessionModeBar: some View {
        HStack(spacing: 10) {
            ForEach(TasteSessionMode.allCases) { mode in
                let active = taste.sessionMode == mode
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    taste.sessionMode = mode
                    forYouModel.rerankUnviewedTail()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: mode.icon)
                            .font(.system(size: 10, weight: .bold))
                        Text(mode.shortTitle)
                            .font(.system(size: 11.5, weight: active ? .bold : .medium))
                    }
                    .foregroundStyle(active ? (mode == .incognito ? Color.orange : .white) : .white.opacity(0.62))
                    .fixedSize()
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 5)
        .liquidGlassCapsule(tinted: tinted)
    }

    /// R3 / R6 / R7: Rule34 Sub-Channel Switcher (All · R34Video · Videos · Animated · Images · Saved) + Feed↔Grid & Tag Search toggles.
    private var rule34SubChannelBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        ForEach(Rule34SubChannel.allCases) { sub in
                            let active = r34SubChannel == sub
                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                r34SubChannel = sub
                                slotPostIDs[.rule34] = nil
                                r34Model.switchSource(.rule34Sub(sub, r34Query))
                            } label: {
                                Text(sub.title)
                                    .font(.system(size: 12.5, weight: active ? .bold : .medium))
                                    .foregroundStyle(active ? .white : .white.opacity(0.62))
                                    .padding(.horizontal, active ? 10 : 2)
                                    .padding(.vertical, 4)
                                    .background(
                                        Capsule().fill(active ? Color.white.opacity(0.18) : Color.clear)
                                    )
                                    .fixedSize()
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                }
                .frame(maxWidth: .infinity)
                .liquidGlassCapsule(tinted: tinted)

                // R6: In-section Tag Search & Filter toggle (pinned neatly on right)
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                        showR34FilterBar.toggle()
                    }
                } label: {
                    Image(systemName: showR34FilterBar || !r34Query.isEmpty ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(showR34FilterBar || !r34Query.isEmpty ? Theme.accentBright : .white)
                        .frame(width: 32, height: 32)
                        .liquidGlassCircle(tinted: tinted)
                }
                .fixedSize()

                // R7: Feed <-> Grid toggle pinned neatly on right
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.easeInOut(duration: 0.2)) {
                        r34GridMode.toggle()
                    }
                } label: {
                    Image(systemName: r34GridMode ? "rectangle.portrait.fill" : "square.grid.2x2.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(r34GridMode ? Theme.accentBright : .white)
                        .frame(width: 32, height: 32)
                        .liquidGlassCircle(tinted: tinted)
                }
                .fixedSize()
            }
            .padding(.horizontal, 14)

            if showR34FilterBar {
                Rule34SearchFilterBar(activeQuery: $r34Query, activeSort: $r34Sort) { newQ, newSort in
                    r34Query = newQ
                    r34Sort = newSort
                    let mappedSort: FeedSort = newSort == "top" ? .top : (newSort == "new" ? .new : .hot)
                    r34Model.sort = mappedSort
                    slotPostIDs[.rule34] = nil
                    r34Model.switchSource(.rule34Sub(r34SubChannel, newQ))
                }
                .padding(.horizontal, 14)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
    }

    /// Pixiv & FANBOX Sub-Channel Switcher (For You · Following · Ranking · FANBOX · Bookmarks · Ugoira) + Connect pill if unconnected.
    private var pixivSubChannelBar: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(PixivSubChannel.allCases) { sub in
                        let active = pixivSubChannel == sub
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            pixivSubChannel = sub
                            slotPostIDs[.pixiv] = nil
                            pixivModel.switchSource(.pixivSub(sub, ""))
                        } label: {
                            Text(sub.title)
                                .font(.system(size: 12.5, weight: active ? .bold : .medium))
                                .foregroundStyle(active ? .white : .white.opacity(0.62))
                                .padding(.horizontal, active ? 10 : 2)
                                .padding(.vertical, 4)
                                .background(
                                    Capsule().fill(active ? Color(red: 0.0, green: 0.588, blue: 0.98).opacity(0.32) : Color.clear)
                                )
                                .fixedSize()
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
            }
            .frame(maxWidth: .infinity)
            .liquidGlassCapsule(tinted: tinted)

            if !store.data.pixivSession.isConnected {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    pendingFeedAfterLogin = .pixivSub(pixivSubChannel, "")
                    showPixivLoginSheet = true
                } label: {
                    Text("Connect")
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                        .background(Color(red: 0.0, green: 0.588, blue: 0.98), in: Capsule())
                }
                .buttonStyle(ScalePressButtonStyle())
                .fixedSize()
            }
        }
        .padding(.horizontal, 14)
    }

    private func subChannelBar(
        _ items: [(FeedSource, String, HomeChannel)],
        onSelect: @escaping (FeedSource) -> Void
    ) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: items.count > 3 ? 12 : 14) {
                ForEach(items, id: \.1) { src, label, chan in
                    let active = activeChannel == chan
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onSelect(src)
                    } label: {
                        Text(label)
                            .font(.system(size: 12, weight: active ? .bold : .medium))
                            .foregroundStyle(active ? .white : .white.opacity(0.60))
                            .fixedSize()
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 5)
        }
        .fixedSize(horizontal: items.count <= 4, vertical: true)
        .liquidGlassCapsule(tinted: tinted)
        .padding(.horizontal, items.count > 4 ? 16 : 0)
    }

    private var customFeedTitlePill: some View {
        Button {
            popCustomFeed()
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(.white.opacity(0.9))

                Text(customModel.source.displayTitle)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }
            .padding(.horizontal, 15)
            .padding(.vertical, 8)
            .contentShape(Capsule())
            .liquidGlassCapsule(tinted: tinted)
        }
        .buttonStyle(ScalePressButtonStyle())
    }

    // MARK: - Floating Liquid Glass Bottom Dock (`🏠` `🤍` `🧭` `👤`)

    private var goonedBottomDock: some View {
        HStack(spacing: 6) {
            dockButton(tab: .home, icon: "house", activeIcon: "house.fill")
            dockButton(tab: .likes, icon: "heart", activeIcon: "heart.fill")
            dockButton(tab: .browse, icon: "safari", activeIcon: "safari.fill")
            dockButton(tab: .profile, icon: "person", activeIcon: "person.fill")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(height: 58)
        .liquidGlassCapsule(tinted: tinted)
        .shadow(color: .black.opacity(0.45), radius: 16, y: 6)
    }

    private func dockButton(tab: GoonedDockTab, icon: String, activeIcon: String) -> some View {
        let isSelected = activeTab == tab
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            if isSelected && tab == .home {
                if activeChannel == .forYou {
                    slotPostIDs[.forYou] = nil
                    Task { await forYouModel.refresh(rotateCursor: true) }
                } else {
                    selectFeed(.forYou)
                }
            } else {
                activeTab = tab
            }
        } label: {
            ZStack {
                if isSelected {
                    Circle()
                        .fill(Color.white.opacity(0.20))
                        .overlay(Circle().stroke(Color.white.opacity(0.32), lineWidth: 0.9))
                        .frame(width: 46, height: 46)
                }
                Image(systemName: isSelected ? activeIcon : icon)
                    .font(.system(size: 20, weight: isSelected ? .bold : .medium))
                    .foregroundStyle(.white)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Compact Brand Logos for Top Bar

struct BrandLogoReddit: View {
    var active: Bool
    var connected: Bool

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Circle()
                .fill(
                    LinearGradient(
                        colors: [Color(red: 1.0, green: 0.34, blue: 0.08), Color(red: 0.92, green: 0.20, blue: 0.0)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: 26, height: 26)
                .overlay(
                    Circle().stroke(active ? Color.white : Color.white.opacity(0.28), lineWidth: active ? 1.5 : 0.8)
                )
                .overlay(
                    Text("r/")
                        .font(.system(size: 12.5, weight: .black, design: .rounded))
                        .foregroundStyle(.white)
                )

            if connected {
                Circle()
                    .fill(Theme.accentBright)
                    .frame(width: 6, height: 6)
                    .overlay(Circle().stroke(Color.black, lineWidth: 1))
                    .offset(x: 1, y: -1)
            }
        }
        .frame(width: 26, height: 26)
    }
}

struct BrandLogoX: View {
    var active: Bool
    var connected: Bool

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Circle()
                .fill(active ? Color.white : Color.black.opacity(0.55))
                .frame(width: 26, height: 26)
                .overlay(
                    Circle().stroke(active ? Color.white : Color.white.opacity(0.28), lineWidth: active ? 1.5 : 0.8)
                )
                .overlay(
                    Text("𝕏")
                        .font(.system(size: 13.5, weight: .black))
                        .foregroundStyle(active ? Color.black : Color.white)
                )

            if connected {
                Circle()
                    .fill(Theme.accentBright)
                    .frame(width: 6, height: 6)
                    .overlay(Circle().stroke(Color.black, lineWidth: 1))
                    .offset(x: 1, y: -1)
            }
        }
        .frame(width: 26, height: 26)
    }
}

struct BrandLogoRule34: View {
    var active: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(
                LinearGradient(
                    colors: [Color(red: 0.69, green: 0.92, blue: 0.65), Color(red: 0.45, green: 0.77, blue: 0.42)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .frame(width: 26, height: 26)
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(active ? Color.white : Color.white.opacity(0.28), lineWidth: active ? 1.8 : 0.7)
            )
            .overlay(
                Text("34")
                    .font(.system(size: 12, weight: .black, design: .rounded))
                    .foregroundStyle(Color(red: 0.06, green: 0.22, blue: 0.06))
            )
            .opacity(active ? 1.0 : 0.88)
            .frame(width: 26, height: 26)
    }
}

struct BrandLogoPixiv: View {
    var active: Bool
    var connected: Bool

    var body: some View {
        ZStack(alignment: .topTrailing) {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(red: 0.0, green: 0.588, blue: 0.98), Color(red: 0.0, green: 0.44, blue: 0.85)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: 26, height: 26)
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(active ? Color.white : Color.white.opacity(0.28), lineWidth: active ? 1.8 : 0.7)
                )
                .overlay(
                    Text("P")
                        .font(.system(size: 13.5, weight: .black, design: .rounded))
                        .foregroundStyle(.white)
                )

            if connected {
                Circle()
                    .fill(Theme.accentBright)
                    .frame(width: 6, height: 6)
                    .overlay(Circle().stroke(Color.black, lineWidth: 1))
                    .offset(x: 1, y: -1)
            }
        }
        .opacity(active ? 1.0 : 0.90)
        .frame(width: 26, height: 26)
    }
}

struct BrandLogoInstagram: View {
    var active: Bool
    var connected: Bool

    var body: some View {
        ZStack(alignment: .topTrailing) {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.99, green: 0.76, blue: 0.28),
                            Color(red: 0.96, green: 0.27, blue: 0.34),
                            Color(red: 0.76, green: 0.16, blue: 0.65),
                            Color(red: 0.38, green: 0.24, blue: 0.88)
                        ],
                        startPoint: .bottomLeading,
                        endPoint: .topTrailing
                    )
                )
                .frame(width: 26, height: 26)
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(active ? Color.white : Color.white.opacity(0.28), lineWidth: active ? 1.8 : 0.7)
                )
                .overlay(
                    ZStack {
                        RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                            .stroke(Color.white, lineWidth: 1.5)
                            .frame(width: 15, height: 15)
                        Circle()
                            .stroke(Color.white, lineWidth: 1.5)
                            .frame(width: 7, height: 7)
                        Circle()
                            .fill(Color.white)
                            .frame(width: 2.2, height: 2.2)
                            .offset(x: 4.4, y: -4.4)
                    }
                )

            if connected {
                Circle()
                    .fill(Theme.accentBright)
                    .frame(width: 6, height: 6)
                    .overlay(Circle().stroke(Color.black, lineWidth: 1))
                    .offset(x: 1, y: -1)
            }
        }
        .opacity(active ? 1.0 : 0.90)
        .frame(width: 26, height: 26)
    }
}

struct BrandLogoErome: View {
    var active: Bool

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(red: 0.94, green: 0.24, blue: 0.56), Color(red: 0.64, green: 0.14, blue: 0.42)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: 26, height: 26)
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(active ? Color.white : Color.white.opacity(0.28), lineWidth: active ? 1.8 : 0.7)
                )
            Text("E")
                .font(.system(size: 14, weight: .black, design: .rounded))
                .foregroundStyle(.white)
        }
        .opacity(active ? 1.0 : 0.90)
        .frame(width: 26, height: 26)
    }
}

struct BrandLogoLongVideos: View {
    var active: Bool

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(red: 1.0, green: 0.56, blue: 0.14), Color(red: 0.90, green: 0.24, blue: 0.44)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: 26, height: 26)
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(active ? Color.white : Color.white.opacity(0.28), lineWidth: active ? 1.8 : 0.7)
                )
            Image(systemName: "play.fill")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white)
                .offset(x: 0.5)
        }
        .opacity(active ? 1.0 : 0.90)
        .frame(width: 26, height: 26)
    }
}

struct BrandLogoOnlyFans: View {
    var active: Bool

    var body: some View {
        Circle()
            .fill(
                LinearGradient(
                    colors: [Color(red: 0.0, green: 0.72, blue: 0.96), Color(red: 0.0, green: 0.52, blue: 0.84)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .frame(width: 26, height: 26)
            .overlay(
                Circle().stroke(active ? Color.white : Color.white.opacity(0.28), lineWidth: active ? 1.8 : 0.7)
            )
            .overlay(
                Text("OF")
                    .font(.system(size: 10.5, weight: .black, design: .rounded))
                    .foregroundStyle(.white)
            )
            .opacity(active ? 1.0 : 0.90)
            .frame(width: 26, height: 26)
    }
}

// MARK: - Horizontal Swipe Bridge (Zero Vertical ScrollView Conflict)

private struct HorizontalSwipeBridge: UIViewRepresentable {
    let isEnabled: Bool
    let onSwipeLeft: () -> Void
    let onSwipeRight: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> BridgeView {
        let view = BridgeView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.onAttached = { [weak coordinator = context.coordinator] host in
            coordinator?.attach(to: host)
        }
        return view
    }

    func updateUIView(_ uiView: BridgeView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.updateEnabled(isEnabled)
        if let host = uiView.superview {
            context.coordinator.attach(to: host)
        }
    }

    static func dismantleUIView(_ uiView: BridgeView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class BridgeView: UIView {
        var onAttached: ((UIView) -> Void)?
        override func didMoveToSuperview() {
            super.didMoveToSuperview()
            if let superview { onAttached?(superview) }
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: HorizontalSwipeBridge
        private weak var attachedHost: UIView?
        private var leftSwipe: UISwipeGestureRecognizer?
        private var rightSwipe: UISwipeGestureRecognizer?

        init(_ parent: HorizontalSwipeBridge) {
            self.parent = parent
        }

        func detach() {
            if let leftSwipe { attachedHost?.removeGestureRecognizer(leftSwipe) }
            if let rightSwipe { attachedHost?.removeGestureRecognizer(rightSwipe) }
            leftSwipe = nil
            rightSwipe = nil
            attachedHost = nil
        }

        func attach(to host: UIView) {
            guard attachedHost !== host else { return }
            detach()

            let left = UISwipeGestureRecognizer(target: self, action: #selector(handleSwipe(_:)))
            left.direction = .left
            left.cancelsTouchesInView = false
            left.delaysTouchesBegan = false
            left.delegate = self

            let right = UISwipeGestureRecognizer(target: self, action: #selector(handleSwipe(_:)))
            right.direction = .right
            right.cancelsTouchesInView = false
            right.delaysTouchesBegan = false
            right.delegate = self

            host.addGestureRecognizer(left)
            host.addGestureRecognizer(right)
            attachedHost = host
            leftSwipe = left
            rightSwipe = right
            updateEnabled(parent.isEnabled)
        }

        func updateEnabled(_ enabled: Bool) {
            leftSwipe?.isEnabled = enabled
            rightSwipe?.isEnabled = enabled
        }

        @objc func handleSwipe(_ gesture: UISwipeGestureRecognizer) {
            guard gesture.state == .ended else { return }
            if gesture.direction == .left {
                parent.onSwipeLeft()
            } else if gesture.direction == .right {
                parent.onSwipeRight()
            }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            if otherGestureRecognizer is UILongPressGestureRecognizer {
                return false
            }
            if let scroll = otherGestureRecognizer.view as? UIScrollView,
               scroll.contentSize.width > scroll.bounds.width + 2 {
                return false
            }
            return true
        }
    }
}
