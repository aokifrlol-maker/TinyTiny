package com.bella.tinytiny

import android.app.Activity
import android.content.Intent
import android.content.pm.ActivityInfo
import android.os.Bundle
import android.view.WindowManager
import android.widget.FrameLayout
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowLeft
import androidx.compose.material.icons.filled.*
import androidx.compose.material.icons.outlined.Explore
import androidx.compose.material.icons.outlined.FavoriteBorder
import androidx.compose.material.icons.outlined.Home
import androidx.compose.material.icons.outlined.Person
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.fragment.app.FragmentActivity
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

enum class GoonedDockTab { HOME, LIKES, BROWSE, PROFILE }

enum class HomeChannel {
    FOLLOWING, FOR_YOU,
    X_FOR_YOU, X_FOLLOWING, X_BOOKMARKS, X_LIKES, X_IMAGES,
    REDDIT_HOME, REDDIT_POPULAR, REDDIT_SAVED, REDDIT_UPVOTED,
    RULE34, RULE34_R34VIDEO, RULE34_VIDEOS, RULE34_ANIMATED, RULE34_IMAGES, RULE34_SAVED,
    PIXIV_FOR_YOU, PIXIV_FOLLOWING, PIXIV_RANKING, PIXIV_FANBOX, PIXIV_BOOKMARKS, PIXIV_UGOIRA,
    IG_REELS, IG_FOLLOWING, IG_SAVED,
    OF_FOR_YOU, OF_TRENDING, OF_LATEST, OF_DMS,
    LONG_ALL, LONG_EPORNER, LONG_XVIDEOS, LONG_PORNHUB, LONG_XHAMSTER, LONG_SPANKBANG, LONG_EROME,
    CUSTOM
}

class MainActivity : FragmentActivity() {
    private val bgScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        syncFlagSecure()
        handleIntent(intent)
        setContent {
            androidx.compose.material3.MaterialTheme(
                colorScheme = androidx.compose.material3.darkColorScheme(
                    primary = Theme.accent,
                    onPrimary = Color.White,
                    secondary = Theme.accentBright,
                    background = Theme.bg,
                    surface = Theme.surface,
                    onBackground = Color.White,
                    onSurface = Color.White
                )
            ) {
                RootView()
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handleIntent(intent)
    }

    override fun onStart() {
        super.onStart()
        RootDeepLinkState.isAppForeground.value = true
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        syncFlagSecure()
        // L2: Skip verifySilently() when already expired/revoked and track job in LicenseManager
        val s = LicenseManager.status.value
        if (s.isActivated && !s.isExpiredOrRevoked) {
            LicenseManager.launchVerifyOnStart()
        }
    }

    override fun onStop() {
        super.onStop()
        RootDeepLinkState.isAppForeground.value = false
        LicenseManager.stopLiveAutoSync()
        window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        AppState.lock()
        UserStore.shared.saveNow()
        SmartTasteEngine.shared.saveNow()
        bgScope.launch {
            if (LicenseManager.isValidAccess) {
                LicenseManager.syncBidirectionalBackup()
            }
        }
    }

    private fun syncFlagSecure() {
        if (AppState.hasPasscode.value && AppState.requirePasscodeOnOpen.value) {
            window.setFlags(WindowManager.LayoutParams.FLAG_SECURE, WindowManager.LayoutParams.FLAG_SECURE)
        } else {
            window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
        }
    }

    private fun handleIntent(intent: Intent?) {
        val data = intent?.data ?: return
        if (data.scheme?.lowercase() == "tinytiny") {
            val host = data.host?.lowercase()
            if (host == "directig") {
                val dropId = data.lastPathSegment
                if (!dropId.isNullOrEmpty() && LicenseManager.isAdmin) {
                    RootDeepLinkState.pendingDirectIGDropId.value = dropId
                    return
                }
            }
            RootDeepLinkState.pendingShareUri.value = data.toString()
        }
    }
}

object RootDeepLinkState {
    val pendingDirectIGDropId = kotlinx.coroutines.flow.MutableStateFlow<String?>(null)
    val pendingShareUri = kotlinx.coroutines.flow.MutableStateFlow<String?>(null)
    val isAppForeground = kotlinx.coroutines.flow.MutableStateFlow(true)
}

@Composable
fun RootView() {
    val ageConfirmed by AppState.ageConfirmed.collectAsState()
    val onboardingCompleted by AppState.onboardingCompleted.collectAsState()
    val licenseActivated by AppState.licenseActivated.collectAsState()
    val passcodeChoiceCompleted by AppState.passcodeChoiceCompleted.collectAsState()
    val isLocked by AppState.isLocked.collectAsState()
    val hasUnlockedOnce by AppState.hasUnlockedOnce.collectAsState()
    val hasPasscode by AppState.hasPasscode.collectAsState()
    val requirePasscodeOnOpen by AppState.requirePasscodeOnOpen.collectAsState()
    val remoteConfig by LicenseManager.remoteConfig.collectAsState()
    val dismissedAnn by LicenseManager.dismissedAnnouncementId.collectAsState()
    val userData by UserStore.shared.data.collectAsState()
    val isAppForeground by RootDeepLinkState.isAppForeground.collectAsState()

    val directIGId by RootDeepLinkState.pendingDirectIGDropId.collectAsState()
    val shareUri by RootDeepLinkState.pendingShareUri.collectAsState()
    var directIGPayload by remember { mutableStateOf<DirectIGDropPayload?>(null) }
    val canHandleDeepLinks = ageConfirmed && onboardingCompleted && licenseActivated && passcodeChoiceCompleted && !isLocked

    LaunchedEffect(isLocked) {
        if (isLocked) directIGPayload = null
    }

    LaunchedEffect(directIGId, canHandleDeepLinks) {
        if (!canHandleDeepLinks) return@LaunchedEffect
        val id = directIGId ?: return@LaunchedEffect
        RootDeepLinkState.pendingDirectIGDropId.value = null
        directIGPayload = ShareService.fetchDirectIGDrop(id)
    }

    LaunchedEffect(shareUri, canHandleDeepLinks) {
        if (!canHandleDeepLinks) return@LaunchedEffect
        val uri = shareUri ?: return@LaunchedEffect
        RootDeepLinkState.pendingShareUri.value = null
        ShareService.handleIncomingShare(uri)
    }

    Box(modifier = Modifier.fillMaxSize().background(Theme.bg)) {
        when {
            !ageConfirmed -> AgeGateView()
            !onboardingCompleted -> WelcomeOnboardingView { AppState.completeOnboarding() }
            !licenseActivated -> LicenseGateView { AppState.markLicenseActivated(true) }
            !passcodeChoiceCompleted -> PasscodeSetupView(isOnboarding = true) {}
            else -> {
                if (hasUnlockedOnce || !requirePasscodeOnOpen) {
                    GoonedMainShell()
                }
                val maint = remoteConfig?.maintenance?.takeIf { it.isNotEmpty() }
                if (!LicenseManager.isAdmin && maint != null) {
                    RemoteGateOverlay("Maintenance", maint, Icons.Default.Build, userData.settings.tintedGlass) { LicenseManager.verifySilently() }
                } else if (!LicenseManager.isAdmin && LicenseManager.isUpdateRequired) {
                    RemoteGateOverlay("Update Required", "Please install FapFeed v${remoteConfig?.minVersion ?: ""} or newer.", Icons.Default.SystemUpdate, userData.settings.tintedGlass) {
                        LicenseManager.verifySilently()
                    }
                }
                if (isLocked) LockView()
                // PrivacyCover ONLY when passcode lock is enabled (exact iOS parity)
                if (!isAppForeground && hasPasscode && requirePasscodeOnOpen) {
                    Box(
                        modifier = Modifier.fillMaxSize().background(Theme.bg),
                        contentAlignment = Alignment.Center
                    ) {
                        Icon(Icons.Default.Lock, contentDescription = null, tint = Theme.accentBright, modifier = Modifier.size(48.dp))
                    }
                }
            }
        }
    }

    if (canHandleDeepLinks) {
        directIGPayload?.let { payload ->
            IGDirectSendSheet(payload = payload, onDismiss = { directIGPayload = null })
        }
    }
}

@Composable
private fun RemoteGateOverlay(title: String, message: String, icon: ImageVector, tinted: Boolean, onRetry: suspend () -> Unit) {
    val scope = rememberCoroutineScope()
    var checking by remember { mutableStateOf(false) }
    Box(modifier = Modifier.fillMaxSize().liquidGlassBackground(tinted).padding(24.dp), contentAlignment = Alignment.Center) {
        Column(
            modifier = Modifier.fillMaxWidth().liquidGlassCard(24.dp, tinted).padding(24.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            Box(modifier = Modifier.size(68.dp).liquidGlassCircle(tinted), contentAlignment = Alignment.Center) {
                Icon(icon, contentDescription = null, tint = Theme.accentBright, modifier = Modifier.size(30.dp))
            }
            Text(title, color = Color.White, fontSize = 22.sp, fontWeight = FontWeight.Bold)
            Text(message, color = Theme.textSecondary, fontSize = 14.sp, textAlign = TextAlign.Center)
            Box(
                modifier = Modifier
                    .liquidGlassCapsule(tinted, active = true)
                    .clickable(enabled = !checking) { scope.launch { checking = true; onRetry(); checking = false } }
                    .padding(horizontal = 24.dp, vertical = 12.dp)
            ) {
                if (checking) CircularProgressIndicator(color = Color.White, modifier = Modifier.size(18.dp), strokeWidth = 2.dp)
                else Text("Check Again", color = Color.White, fontWeight = FontWeight.Bold)
            }
        }
    }
}

private data class CustomBackHistoryItem(
    val channel: HomeChannel,
    val customSource: FeedSource?,
    val customItems: List<Gif>,
    val customCursor: String?,
    val customHasMore: Boolean,
    val postID: String?,
    val returnTab: GoonedDockTab,
    val creatorGridSource: FeedSource?
)

@Composable
fun GoonedMainShell() {
    val ctx = LocalContext.current
    val activity = ctx as? Activity
    val haptic = LocalHapticFeedback.current
    val userData by UserStore.shared.data.collectAsState()
    val tinted = userData.settings.tintedGlass
    val isLandscape = androidx.compose.ui.platform.LocalConfiguration.current.orientation == android.content.res.Configuration.ORIENTATION_LANDSCAPE
    val scope = rememberCoroutineScope()

    val followingModel = remember { FeedModel(FeedSource.Following) }
    val forYouModel = remember { FeedModel(FeedSource.ForYou) }
    val xForYouModel = remember { FeedModel(FeedSource.XForYou) }
    val xFollowingModel = remember { FeedModel(FeedSource.XFollowing) }
    val xBookmarksModel = remember { FeedModel(FeedSource.XBookmarks) }
    val xLikesModel = remember { FeedModel(FeedSource.XLikes) }
    val xImagesModel = remember { FeedModel(FeedSource.XImages) }
    val redditHomeModel = remember { FeedModel(FeedSource.RedditHome) }
    val redditPopularModel = remember { FeedModel(FeedSource.RedditPopular) }
    val redditSavedModel = remember { FeedModel(FeedSource.RedditSaved) }
    val redditUpvotedModel = remember { FeedModel(FeedSource.RedditUpvoted) }
    val r34Model = remember { FeedModel(FeedSource.Rule34("", Rule34SubTab.ALL)) }
    val r34VideoModel = remember { FeedModel(FeedSource.Rule34("", Rule34SubTab.R34_VIDEO)) }
    val r34VideosModel = remember { FeedModel(FeedSource.Rule34("", Rule34SubTab.VIDEOS)) }
    val r34AnimatedModel = remember { FeedModel(FeedSource.Rule34("", Rule34SubTab.ANIMATED)) }
    val r34ImagesModel = remember { FeedModel(FeedSource.Rule34("", Rule34SubTab.IMAGES)) }
    val r34SavedModel = remember { FeedModel(FeedSource.Rule34("", Rule34SubTab.SAVED)) }
    val pixivForYouModel = remember { FeedModel(FeedSource.PixivSub(PixivSubTab.FOR_YOU)) }
    val pixivFollowingModel = remember { FeedModel(FeedSource.PixivSub(PixivSubTab.FOLLOWING)) }
    val pixivRankingModel = remember { FeedModel(FeedSource.PixivSub(PixivSubTab.RANKING)) }
    val pixivFanboxModel = remember { FeedModel(FeedSource.PixivSub(PixivSubTab.FANBOX)) }
    val pixivBookmarksModel = remember { FeedModel(FeedSource.PixivSub(PixivSubTab.BOOKMARKS)) }
    val pixivUgoiraModel = remember { FeedModel(FeedSource.PixivSub(PixivSubTab.UGOIRA)) }
    val igReelsModel = remember { FeedModel(FeedSource.IGReels) }
    val igFollowingModel = remember { FeedModel(FeedSource.IGFollowing) }
    val igSavedModel = remember { FeedModel(FeedSource.IGSaved) }
    val ofForYouModel = remember { FeedModel(FeedSource.OFForYou) }
    val ofTrendingModel = remember { FeedModel(FeedSource.OFTrending) }
    val ofLatestModel = remember { FeedModel(FeedSource.OFLatest) }
    val ofDMsModel = remember { FeedModel(FeedSource.OFDMs) }
    // 7 persistent LongVideo FeedModels matching iOS (preserves scroll position per site!)
    val longAllModel = remember { FeedModel(FeedSource.LongVideos(LongVideoSite.ALL)) }
    val longEpornerModel = remember { FeedModel(FeedSource.LongVideos(LongVideoSite.EPORNER)) }
    val longXVideosModel = remember { FeedModel(FeedSource.LongVideos(LongVideoSite.XVIDEOS)) }
    val longPornhubModel = remember { FeedModel(FeedSource.LongVideos(LongVideoSite.PORNHUB)) }
    val longXHamsterModel = remember { FeedModel(FeedSource.LongVideos(LongVideoSite.XHAMSTER)) }
    val longSpankBangModel = remember { FeedModel(FeedSource.LongVideos(LongVideoSite.SPANKBANG)) }
    val longEromeModel = remember { FeedModel(FeedSource.LongVideos(LongVideoSite.EROME)) }
    val customModel = remember { FeedModel(FeedSource.ForYou) }

    var activeChannel by remember { mutableStateOf(HomeChannel.FOR_YOU) }
    var lastXChannel by remember { mutableStateOf(HomeChannel.X_FOR_YOU) }
    var lastRedditChannel by remember { mutableStateOf(HomeChannel.REDDIT_HOME) }
    var lastR34Channel by remember { mutableStateOf(HomeChannel.RULE34) }
    var lastPixivChannel by remember { mutableStateOf(HomeChannel.PIXIV_FOR_YOU) }
    var lastIGChannel by remember { mutableStateOf(HomeChannel.IG_REELS) }
    var lastOFChannel by remember { mutableStateOf(HomeChannel.OF_FOR_YOU) }
    var lastLongChannel by remember { mutableStateOf(HomeChannel.LONG_ALL) }
    var showR34GridMode by remember { mutableStateOf(false) }
    val r34GridState = androidx.compose.foundation.lazy.grid.rememberLazyGridState()
    val vibeMode by SmartTasteEngine.shared.vibeMode.collectAsState()

    var activeTab by remember { mutableStateOf(GoonedDockTab.HOME) }
    val slotPostIDs = remember { mutableStateMapOf<HomeChannel, String?>() }
    val backStack = remember { mutableStateListOf<CustomBackHistoryItem>() }
    var creatorGridSource by remember { mutableStateOf<FeedSource?>(null) }
    var showSettingsModal by remember { mutableStateOf(false) }
    var showXLogin by remember { mutableStateOf(false) }
    var showIGLogin by remember { mutableStateOf(false) }
    var showRedditLogin by remember { mutableStateOf(false) }
    var showPixivLogin by remember { mutableStateOf(false) }
    var showR34Key by remember { mutableStateOf(false) }
    var pendingFeedAfterLogin by remember { mutableStateOf<FeedSource?>(null) }

    val receivedPost by ShareService.pendingReceivedPost.collectAsState()
    val receivedPosts by ShareService.pendingReceivedPosts.collectAsState()
    val receivedTitle by ShareService.pendingReceivedTitle.collectAsState()
    val isAppForeground by RootDeepLinkState.isAppForeground.collectAsState()

    // Dynamic orientation lock: allow landscape on Home feed, force portrait on Likes/Browse/Profile
    LaunchedEffect(activeTab) {
        activity?.requestedOrientation = if (activeTab == GoonedDockTab.HOME) {
            ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
        } else {
            ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
        }
    }

    // Live taste-change observers: immediately re-rank, purge suppressed items & fetch fresh candidates (A6)
    LaunchedEffect(userData.algorithm.boostedTags, userData.algorithm.blockedTags) {
        for (m in listOf(forYouModel, xForYouModel, r34Model, igReelsModel, ofForYouModel, longAllModel)) {
            m.purgeSuppressedItems()
            m.refreshTailForUpdatedTaste(fetchFresh = true)
        }
    }

    val activeModel = when (activeChannel) {
        HomeChannel.FOLLOWING -> followingModel
        HomeChannel.FOR_YOU -> forYouModel
        HomeChannel.X_FOR_YOU -> xForYouModel
        HomeChannel.X_FOLLOWING -> xFollowingModel
        HomeChannel.X_BOOKMARKS -> xBookmarksModel
        HomeChannel.X_LIKES -> xLikesModel
        HomeChannel.X_IMAGES -> xImagesModel
        HomeChannel.REDDIT_HOME -> redditHomeModel
        HomeChannel.REDDIT_POPULAR -> redditPopularModel
        HomeChannel.REDDIT_SAVED -> redditSavedModel
        HomeChannel.REDDIT_UPVOTED -> redditUpvotedModel
        HomeChannel.RULE34 -> r34Model
        HomeChannel.RULE34_R34VIDEO -> r34VideoModel
        HomeChannel.RULE34_VIDEOS -> r34VideosModel
        HomeChannel.RULE34_ANIMATED -> r34AnimatedModel
        HomeChannel.RULE34_IMAGES -> r34ImagesModel
        HomeChannel.RULE34_SAVED -> r34SavedModel
        HomeChannel.PIXIV_FOR_YOU -> pixivForYouModel
        HomeChannel.PIXIV_FOLLOWING -> pixivFollowingModel
        HomeChannel.PIXIV_RANKING -> pixivRankingModel
        HomeChannel.PIXIV_FANBOX -> pixivFanboxModel
        HomeChannel.PIXIV_BOOKMARKS -> pixivBookmarksModel
        HomeChannel.PIXIV_UGOIRA -> pixivUgoiraModel
        HomeChannel.IG_REELS -> igReelsModel
        HomeChannel.IG_FOLLOWING -> igFollowingModel
        HomeChannel.IG_SAVED -> igSavedModel
        HomeChannel.OF_FOR_YOU -> ofForYouModel
        HomeChannel.OF_TRENDING -> ofTrendingModel
        HomeChannel.OF_LATEST -> ofLatestModel
        HomeChannel.OF_DMS -> ofDMsModel
        HomeChannel.LONG_ALL -> longAllModel
        HomeChannel.LONG_EPORNER -> longEpornerModel
        HomeChannel.LONG_XVIDEOS -> longXVideosModel
        HomeChannel.LONG_PORNHUB -> longPornhubModel
        HomeChannel.LONG_XHAMSTER -> longXHamsterModel
        HomeChannel.LONG_SPANKBANG -> longSpankBangModel
        HomeChannel.LONG_EROME -> longEromeModel
        HomeChannel.CUSTOM -> customModel
    }

    fun pushBack(returnTab: GoonedDockTab = activeTab, gridSrc: FeedSource? = null) {
        if (backStack.size >= 16) backStack.removeAt(0)
        backStack.add(
            CustomBackHistoryItem(
                channel = activeChannel,
                customSource = if (activeChannel == HomeChannel.CUSTOM) customModel.source.value else null,
                customItems = if (activeChannel == HomeChannel.CUSTOM) customModel.items.value else emptyList(),
                customCursor = if (activeChannel == HomeChannel.CUSTOM) customModel.currentCursor else null,
                customHasMore = if (activeChannel == HomeChannel.CUSTOM) customModel.canLoadMore else true,
                postID = slotPostIDs[activeChannel],
                returnTab = returnTab,
                creatorGridSource = gridSrc
            )
        )
    }

    fun popBack() {
        val prev = backStack.removeLastOrNull()
        if (prev != null) {
            if (prev.channel == HomeChannel.CUSTOM) {
                customModel.switchSource(
                    prev.customSource ?: FeedSource.ForYou,
                    initialItems = prev.customItems,
                    cursor = prev.customCursor,
                    allowLoadMore = prev.customHasMore
                )
                slotPostIDs[HomeChannel.CUSTOM] = prev.postID
                activeChannel = HomeChannel.CUSTOM
            } else {
                activeChannel = prev.channel
                prev.postID?.let { slotPostIDs[prev.channel] = it }
            }
            activeTab = prev.returnTab
            if (prev.creatorGridSource != null) creatorGridSource = prev.creatorGridSource
        } else {
            activeChannel = HomeChannel.FOR_YOU
            activeTab = GoonedDockTab.HOME
        }
    }

    val hasAnyOverlayOrBack = showSettingsModal || showXLogin || showIGLogin || showRedditLogin || showPixivLogin || showR34Key ||
        showR34GridMode || creatorGridSource != null || activeTab != GoonedDockTab.HOME || activeChannel == HomeChannel.CUSTOM

    BackHandler(enabled = hasAnyOverlayOrBack) {
        when {
            showXLogin -> showXLogin = false
            showIGLogin -> showIGLogin = false
            showRedditLogin -> showRedditLogin = false
            showPixivLogin -> showPixivLogin = false
            showR34Key -> showR34Key = false
            showSettingsModal -> showSettingsModal = false
            showR34GridMode -> showR34GridMode = false
            creatorGridSource != null -> creatorGridSource = null
            activeTab != GoonedDockTab.HOME -> activeTab = GoonedDockTab.HOME
            activeChannel == HomeChannel.CUSTOM -> popBack()
        }
    }

    fun isCreatorProfile(src: FeedSource): Boolean = when (src) {
        is FeedSource.User, is FeedSource.XUser, is FeedSource.IGUser, is FeedSource.OFCreator, is FeedSource.Subreddit -> true
        is FeedSource.Rule34 -> src.tag.trim().isNotEmpty()
        else -> false
    }

    fun switchToChannel(target: HomeChannel, model: FeedModel, forceReload: Boolean) {
        val alreadyHere = activeChannel == target && activeTab == GoonedDockTab.HOME
        backStack.clear()
        activeChannel = target
        when (target) {
            HomeChannel.X_FOR_YOU, HomeChannel.X_FOLLOWING, HomeChannel.X_BOOKMARKS, HomeChannel.X_LIKES, HomeChannel.X_IMAGES -> lastXChannel = target
            HomeChannel.RULE34, HomeChannel.RULE34_R34VIDEO, HomeChannel.RULE34_VIDEOS, HomeChannel.RULE34_ANIMATED, HomeChannel.RULE34_IMAGES, HomeChannel.RULE34_SAVED -> lastR34Channel = target
            HomeChannel.PIXIV_FOR_YOU, HomeChannel.PIXIV_FOLLOWING, HomeChannel.PIXIV_RANKING, HomeChannel.PIXIV_FANBOX, HomeChannel.PIXIV_BOOKMARKS, HomeChannel.PIXIV_UGOIRA -> lastPixivChannel = target
            HomeChannel.IG_REELS, HomeChannel.IG_FOLLOWING, HomeChannel.IG_SAVED -> lastIGChannel = target
            HomeChannel.OF_FOR_YOU, HomeChannel.OF_TRENDING, HomeChannel.OF_LATEST, HomeChannel.OF_DMS -> lastOFChannel = target
            HomeChannel.LONG_ALL, HomeChannel.LONG_EPORNER, HomeChannel.LONG_XVIDEOS, HomeChannel.LONG_PORNHUB, HomeChannel.LONG_XHAMSTER, HomeChannel.LONG_SPANKBANG -> lastLongChannel = target
            else -> {}
        }
        if (forceReload || alreadyHere) {
            slotPostIDs[target] = null
            scope.launch { model.refresh(rotateCursor = true) }
        }
    }

    fun selectFeed(src: FeedSource, forceReload: Boolean = false) {
        if (!forceReload && isCreatorProfile(src)) {
            creatorGridSource = src
            return
        }
        when (src) {
            FeedSource.Following -> switchToChannel(HomeChannel.FOLLOWING, followingModel, forceReload)
            FeedSource.ForYou -> switchToChannel(HomeChannel.FOR_YOU, forYouModel, forceReload)
            FeedSource.XForYou -> switchToChannel(HomeChannel.X_FOR_YOU, xForYouModel, forceReload)
            FeedSource.XFollowing -> switchToChannel(HomeChannel.X_FOLLOWING, xFollowingModel, forceReload)
            FeedSource.XBookmarks -> switchToChannel(HomeChannel.X_BOOKMARKS, xBookmarksModel, forceReload)
            FeedSource.XLikes -> switchToChannel(HomeChannel.X_LIKES, xLikesModel, forceReload)
            FeedSource.XImages -> switchToChannel(HomeChannel.X_IMAGES, xImagesModel, forceReload)
            FeedSource.RedditHome -> { lastRedditChannel = HomeChannel.REDDIT_HOME; switchToChannel(HomeChannel.REDDIT_HOME, redditHomeModel, forceReload) }
            FeedSource.RedditPopular -> { lastRedditChannel = HomeChannel.REDDIT_POPULAR; switchToChannel(HomeChannel.REDDIT_POPULAR, redditPopularModel, forceReload) }
            FeedSource.RedditSaved -> { lastRedditChannel = HomeChannel.REDDIT_SAVED; switchToChannel(HomeChannel.REDDIT_SAVED, redditSavedModel, forceReload) }
            FeedSource.RedditUpvoted -> { lastRedditChannel = HomeChannel.REDDIT_UPVOTED; switchToChannel(HomeChannel.REDDIT_UPVOTED, redditUpvotedModel, forceReload) }
            FeedSource.IGReels -> switchToChannel(HomeChannel.IG_REELS, igReelsModel, forceReload)
            FeedSource.IGFollowing -> switchToChannel(HomeChannel.IG_FOLLOWING, igFollowingModel, forceReload)
            FeedSource.IGSaved -> switchToChannel(HomeChannel.IG_SAVED, igSavedModel, forceReload)
            FeedSource.OFForYou -> switchToChannel(HomeChannel.OF_FOR_YOU, ofForYouModel, forceReload)
            FeedSource.OFTrending -> switchToChannel(HomeChannel.OF_TRENDING, ofTrendingModel, forceReload)
            FeedSource.OFLatest -> switchToChannel(HomeChannel.OF_LATEST, ofLatestModel, forceReload)
            FeedSource.OFDMs -> switchToChannel(HomeChannel.OF_DMS, ofDMsModel, forceReload)
            is FeedSource.Rule34 -> if (src.tag.isEmpty()) {
                when (src.subTab) {
                    Rule34SubTab.ALL -> switchToChannel(HomeChannel.RULE34, r34Model, forceReload)
                    Rule34SubTab.R34_VIDEO -> switchToChannel(HomeChannel.RULE34_R34VIDEO, r34VideoModel, forceReload)
                    Rule34SubTab.VIDEOS -> switchToChannel(HomeChannel.RULE34_VIDEOS, r34VideosModel, forceReload)
                    Rule34SubTab.ANIMATED -> switchToChannel(HomeChannel.RULE34_ANIMATED, r34AnimatedModel, forceReload)
                    Rule34SubTab.IMAGES -> switchToChannel(HomeChannel.RULE34_IMAGES, r34ImagesModel, forceReload)
                    Rule34SubTab.SAVED -> switchToChannel(HomeChannel.RULE34_SAVED, r34SavedModel, forceReload)
                }
            } else {
                pushBack(activeTab)
                activeChannel = HomeChannel.CUSTOM
                customModel.switchSource(src)
            }
            is FeedSource.PixivSub -> when (src.subTab) {
                PixivSubTab.FOR_YOU -> switchToChannel(HomeChannel.PIXIV_FOR_YOU, pixivForYouModel, forceReload)
                PixivSubTab.FOLLOWING -> switchToChannel(HomeChannel.PIXIV_FOLLOWING, pixivFollowingModel, forceReload)
                PixivSubTab.RANKING -> switchToChannel(HomeChannel.PIXIV_RANKING, pixivRankingModel, forceReload)
                PixivSubTab.FANBOX -> switchToChannel(HomeChannel.PIXIV_FANBOX, pixivFanboxModel, forceReload)
                PixivSubTab.BOOKMARKS -> switchToChannel(HomeChannel.PIXIV_BOOKMARKS, pixivBookmarksModel, forceReload)
                PixivSubTab.UGOIRA -> switchToChannel(HomeChannel.PIXIV_UGOIRA, pixivUgoiraModel, forceReload)
            }
            is FeedSource.LongVideos -> when (src.site) {
                LongVideoSite.ALL -> switchToChannel(HomeChannel.LONG_ALL, longAllModel, forceReload)
                LongVideoSite.EPORNER -> switchToChannel(HomeChannel.LONG_EPORNER, longEpornerModel, forceReload)
                LongVideoSite.XVIDEOS -> switchToChannel(HomeChannel.LONG_XVIDEOS, longXVideosModel, forceReload)
                LongVideoSite.PORNHUB -> switchToChannel(HomeChannel.LONG_PORNHUB, longPornhubModel, forceReload)
                LongVideoSite.XHAMSTER -> switchToChannel(HomeChannel.LONG_XHAMSTER, longXHamsterModel, forceReload)
                LongVideoSite.SPANKBANG -> switchToChannel(HomeChannel.LONG_SPANKBANG, longSpankBangModel, forceReload)
                LongVideoSite.EROME -> switchToChannel(HomeChannel.LONG_EROME, longEromeModel, forceReload)
            }
            else -> {
                if (activeChannel != HomeChannel.CUSTOM || customModel.source.value != src || activeTab != GoonedDockTab.HOME) {
                    pushBack(activeTab)
                }
                activeChannel = HomeChannel.CUSTOM
                if (customModel.source.value != src || forceReload) {
                    slotPostIDs[HomeChannel.CUSTOM] = null
                    customModel.switchSource(src)
                }
            }
        }
        activeTab = GoonedDockTab.HOME
    }

    fun selectXOrLogin(src: FeedSource) {
        if (UserStore.shared.data.value.xSession.isConnected) {
            selectFeed(src)
        } else {
            if (!isCreatorProfile(src)) selectFeed(src)
            pendingFeedAfterLogin = src
            showXLogin = true
        }
    }

    fun selectIGOrLogin(src: FeedSource) {
        if (UserStore.shared.data.value.igSession.isConnected) {
            selectFeed(src)
        } else {
            if (!isCreatorProfile(src)) selectFeed(src)
            pendingFeedAfterLogin = src
            showIGLogin = true
        }
    }

    fun selectRedditOrLogin(src: FeedSource) {
        if (UserStore.shared.data.value.redditSession.isConnected) {
            selectFeed(src)
        } else {
            if (!isCreatorProfile(src)) selectFeed(src)
            pendingFeedAfterLogin = src
            showRedditLogin = true
        }
    }

    LaunchedEffect(receivedPost) {
        receivedPost?.let { p ->
            pushBack(activeTab)
            customModel.switchSource(FeedSource.CustomList("Shared Drop"), initialItems = listOf(p))
            slotPostIDs[HomeChannel.CUSTOM] = p.id
            activeChannel = HomeChannel.CUSTOM
            activeTab = GoonedDockTab.HOME
            ShareService.pendingReceivedPost.value = null
        }
    }

    LaunchedEffect(receivedPosts) {
        receivedPosts?.takeIf { it.isNotEmpty() }?.let { list ->
            pushBack(activeTab)
            customModel.switchSource(FeedSource.CustomList(receivedTitle ?: "Shared Collection"), initialItems = list)
            slotPostIDs[HomeChannel.CUSTOM] = list.first().id
            activeChannel = HomeChannel.CUSTOM
            activeTab = GoonedDockTab.HOME
            ShareService.pendingReceivedPosts.value = null
            ShareService.pendingReceivedTitle.value = null
        }
    }

    // Feeds and headless WebViews load lazily on tab selection to keep cold-launch fast and jank-free.

    val isXGroup = activeChannel in setOf(HomeChannel.X_FOR_YOU, HomeChannel.X_FOLLOWING, HomeChannel.X_BOOKMARKS, HomeChannel.X_LIKES, HomeChannel.X_IMAGES)
    val isRedditGroup = activeChannel in setOf(HomeChannel.REDDIT_HOME, HomeChannel.REDDIT_POPULAR, HomeChannel.REDDIT_SAVED, HomeChannel.REDDIT_UPVOTED)
    val isRule34Group = activeChannel in setOf(HomeChannel.RULE34, HomeChannel.RULE34_R34VIDEO, HomeChannel.RULE34_VIDEOS, HomeChannel.RULE34_ANIMATED, HomeChannel.RULE34_IMAGES, HomeChannel.RULE34_SAVED)
    val isPixivGroup = activeChannel in setOf(HomeChannel.PIXIV_FOR_YOU, HomeChannel.PIXIV_FOLLOWING, HomeChannel.PIXIV_RANKING, HomeChannel.PIXIV_FANBOX, HomeChannel.PIXIV_BOOKMARKS, HomeChannel.PIXIV_UGOIRA)
    val isIGGroup = activeChannel in setOf(HomeChannel.IG_REELS, HomeChannel.IG_FOLLOWING, HomeChannel.IG_SAVED)
    val isOFGroup = activeChannel in setOf(HomeChannel.OF_FOR_YOU, HomeChannel.OF_TRENDING, HomeChannel.OF_LATEST, HomeChannel.OF_DMS)
    val isLongGroup = activeChannel in setOf(HomeChannel.LONG_ALL, HomeChannel.LONG_EPORNER, HomeChannel.LONG_XVIDEOS, HomeChannel.LONG_PORNHUB, HomeChannel.LONG_XHAMSTER, HomeChannel.LONG_SPANKBANG)

    Box(modifier = Modifier.fillMaxSize().background(Color.Black)) {
        // Attached invisible WebView host so Android Chromium runs XWebEngine & InstagramWebEngine unthrottled
        AndroidView(
            factory = { ctx2 ->
                FrameLayout(ctx2).apply {
                    XWebEngine.attachHost(this)
                    InstagramWebEngine.attachHost(this)
                }
            },
            modifier = Modifier.size(1.dp).alpha(0.01f)
        )

        val primaryChannels = listOf(
            HomeChannel.FOLLOWING,
            HomeChannel.FOR_YOU,
            HomeChannel.X_FOR_YOU,
            HomeChannel.REDDIT_HOME,
            HomeChannel.RULE34,
            HomeChannel.PIXIV_FOR_YOU,
            HomeChannel.IG_REELS,
            HomeChannel.OF_FOR_YOU,
            HomeChannel.LONG_ALL,
            HomeChannel.LONG_EROME
        )

        Box(
            modifier = Modifier
                .fillMaxSize()
                .pointerInput(activeChannel, activeTab) {
                    if (activeTab == GoonedDockTab.HOME) {
                        var accumDx = 0f
                        detectHorizontalDragGestures(
                            onDragStart = { accumDx = 0f },
                            onHorizontalDrag = { _, dragAmount -> accumDx += dragAmount },
                            onDragEnd = {
                                // Skip channel swipe if current post is a multi-slide Erome album!
                                val curPostId = slotPostIDs[activeChannel]
                                if (curPostId != null && MediaMetaRegistry.albumItems(curPostId).size > 1) {
                                    accumDx = 0f
                                    return@detectHorizontalDragGestures
                                }
                                if (activeChannel == HomeChannel.CUSTOM && accumDx > 120f) {
                                    popBack()
                                    accumDx = 0f
                                    return@detectHorizontalDragGestures
                                }
                                val curBase = when {
                                    isXGroup -> HomeChannel.X_FOR_YOU
                                    isRedditGroup -> HomeChannel.REDDIT_HOME
                                    isRule34Group -> HomeChannel.RULE34
                                    isPixivGroup -> HomeChannel.PIXIV_FOR_YOU
                                    isIGGroup -> HomeChannel.IG_REELS
                                    isOFGroup -> HomeChannel.OF_FOR_YOU
                                    isLongGroup -> HomeChannel.LONG_ALL
                                    else -> activeChannel
                                }
                                val curIdx = primaryChannels.indexOf(curBase)
                                if (curIdx >= 0 && kotlin.math.abs(accumDx) > 120f) {
                                    val nextIdx = (curIdx + if (accumDx < 0) 1 else -1).coerceIn(0, primaryChannels.lastIndex)
                                    if (nextIdx != curIdx) {
                                        when (primaryChannels[nextIdx]) {
                                            HomeChannel.FOLLOWING -> selectFeed(FeedSource.Following)
                                            HomeChannel.FOR_YOU -> selectFeed(FeedSource.ForYou)
                                            HomeChannel.X_FOR_YOU -> selectXOrLogin(FeedSource.XForYou)
                                            HomeChannel.REDDIT_HOME -> selectRedditOrLogin(FeedSource.RedditHome)
                                            HomeChannel.RULE34 -> selectFeed(FeedSource.Rule34(""))
                                            HomeChannel.PIXIV_FOR_YOU -> selectFeed(FeedSource.PixivSub(PixivSubTab.FOR_YOU))
                                            HomeChannel.IG_REELS -> selectIGOrLogin(FeedSource.IGReels)
                                            HomeChannel.OF_FOR_YOU -> selectFeed(FeedSource.OFForYou)
                                            HomeChannel.LONG_ALL -> selectFeed(FeedSource.LongVideos(LongVideoSite.ALL))
                                            HomeChannel.LONG_EROME -> selectFeed(FeedSource.LongVideos(LongVideoSite.EROME))
                                            else -> {}
                                        }
                                    }
                                }
                                accumDx = 0f
                            }
                        )
                    }
                }
        ) {
            // CRITICAL FIX: key(activeChannel) so switching channels NEVER inherits a stale pagerState.currentPage!
            key(activeChannel) {
                FeedView(
                    model = activeModel,
                    isVisible = isAppForeground && activeTab == GoonedDockTab.HOME && !showSettingsModal && !showXLogin && !showIGLogin && !showRedditLogin && !showPixivLogin && !showR34Key && !showR34GridMode && creatorGridSource == null,
                    targetPostId = slotPostIDs[activeChannel],
                    onCurrentPostChanged = { slotPostIDs[activeChannel] = it },
                    onOpenCategories = { activeTab = GoonedDockTab.BROWSE },
                    onSelectSubreddit = { selectFeed(FeedSource.Subreddit(it)) },
                    onSelectUser = { selectFeed(FeedSource.User(it)) },
                    onSelectXUser = { selectXOrLogin(FeedSource.XUser(it)) },
                    onSelectIGUser = { selectIGOrLogin(FeedSource.IGUser(it)) },
                    onSelectRule34Tag = { selectFeed(FeedSource.Rule34(it)) },
                    onSelectOFCreator = { id, h -> selectFeed(FeedSource.OFCreator(id, h, null)) },
                    onConnectX = { pendingFeedAfterLogin = if (activeModel.source.value.isXFeed) activeModel.source.value else FeedSource.XForYou; showXLogin = true },
                    onConnectIG = { pendingFeedAfterLogin = if (activeModel.source.value.isIGFeed) activeModel.source.value else FeedSource.IGReels; showIGLogin = true },
                    onConnectReddit = { pendingFeedAfterLogin = if (activeModel.source.value.isRedditPersonalFeed) activeModel.source.value else FeedSource.RedditHome; showRedditLogin = true },
                    onConnectPixiv = { pendingFeedAfterLogin = if (activeModel.source.value.isPixivFeed) activeModel.source.value else FeedSource.PixivSub(PixivSubTab.FOR_YOU); showPixivLogin = true }
                )
            }
        }

        // Top Channel Rail & Single Centered Glass Sub-Channel Pill
        if (activeTab == GoonedDockTab.HOME && !userData.settings.controlsCollapsed && !isLandscape && !showR34GridMode && creatorGridSource == null) {
            Column(
                modifier = Modifier
                    .align(Alignment.TopCenter)
                    .statusBarsPadding()
                    .fillMaxWidth(),
                horizontalAlignment = Alignment.CenterHorizontally
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier
                        .padding(horizontal = 12.dp, vertical = 8.dp)
                        .fillMaxWidth()
                ) {
                    IconButton(onClick = { activeTab = GoonedDockTab.BROWSE }, modifier = Modifier.size(34.dp).liquidGlassCircle(tinted)) {
                        Icon(Icons.Default.Search, contentDescription = "Explore", tint = Color.White, modifier = Modifier.size(18.dp))
                    }
                    Spacer(Modifier.width(8.dp))
                    if (activeChannel == HomeChannel.CUSTOM) {
                        Spacer(Modifier.weight(1f))
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            modifier = Modifier
                                .liquidGlassCapsule(tinted)
                                .clickable { popBack() }
                                .padding(horizontal = 14.dp, vertical = 8.dp)
                        ) {
                            Icon(Icons.AutoMirrored.Filled.KeyboardArrowLeft, contentDescription = "Back", tint = Color.White, modifier = Modifier.size(18.dp))
                            Text(customModel.source.value.displayTitle, color = Color.White, fontSize = 13.sp, fontWeight = FontWeight.Bold, maxLines = 1)
                        }
                        Spacer(Modifier.weight(1f))
                    } else {
                        Row(
                            modifier = Modifier.weight(1f).horizontalScroll(rememberScrollState()),
                            horizontalArrangement = Arrangement.spacedBy(14.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            ChannelTextTab("Following", activeChannel == HomeChannel.FOLLOWING) { selectFeed(FeedSource.Following) }
                            ChannelTextTab("For You", activeChannel == HomeChannel.FOR_YOU) { selectFeed(FeedSource.ForYou) }
                            ChannelIconTab(active = isXGroup, onClick = {
                                val target = when (lastXChannel) {
                                    HomeChannel.X_FOLLOWING -> FeedSource.XFollowing
                                    HomeChannel.X_BOOKMARKS -> FeedSource.XBookmarks
                                    HomeChannel.X_LIKES -> FeedSource.XLikes
                                    HomeChannel.X_IMAGES -> FeedSource.XImages
                                    else -> FeedSource.XForYou
                                }
                                selectXOrLogin(target)
                            }) {
                                BrandLogoX(26.dp, active = isXGroup, connected = userData.xSession.isConnected)
                            }
                            ChannelIconTab(active = isRedditGroup, onClick = {
                                val target = when (lastRedditChannel) {
                                    HomeChannel.REDDIT_POPULAR -> FeedSource.RedditPopular
                                    HomeChannel.REDDIT_SAVED -> FeedSource.RedditSaved
                                    HomeChannel.REDDIT_UPVOTED -> FeedSource.RedditUpvoted
                                    else -> FeedSource.RedditHome
                                }
                                selectRedditOrLogin(target)
                            }) {
                                BrandLogoReddit(26.dp, active = isRedditGroup, connected = userData.redditSession.isConnected)
                            }
                            ChannelIconTab(active = isRule34Group, onClick = {
                                val subTab = when (lastR34Channel) {
                                    HomeChannel.RULE34_R34VIDEO -> Rule34SubTab.R34_VIDEO
                                    HomeChannel.RULE34_VIDEOS -> Rule34SubTab.VIDEOS
                                    HomeChannel.RULE34_ANIMATED -> Rule34SubTab.ANIMATED
                                    HomeChannel.RULE34_IMAGES -> Rule34SubTab.IMAGES
                                    HomeChannel.RULE34_SAVED -> Rule34SubTab.SAVED
                                    else -> Rule34SubTab.ALL
                                }
                                selectFeed(FeedSource.Rule34("", subTab))
                            }) {
                                BrandLogoRule34(26.dp, active = isRule34Group)
                            }
                            ChannelIconTab(active = isPixivGroup, onClick = {
                                val subTab = when (lastPixivChannel) {
                                    HomeChannel.PIXIV_FOLLOWING -> PixivSubTab.FOLLOWING
                                    HomeChannel.PIXIV_RANKING -> PixivSubTab.RANKING
                                    HomeChannel.PIXIV_FANBOX -> PixivSubTab.FANBOX
                                    HomeChannel.PIXIV_BOOKMARKS -> PixivSubTab.BOOKMARKS
                                    HomeChannel.PIXIV_UGOIRA -> PixivSubTab.UGOIRA
                                    else -> PixivSubTab.FOR_YOU
                                }
                                selectFeed(FeedSource.PixivSub(subTab))
                            }) {
                                BrandLogoPixiv(26.dp, active = isPixivGroup, connected = userData.pixivSession.isConnected)
                            }
                            ChannelIconTab(active = isIGGroup, onClick = {
                                val target = when (lastIGChannel) {
                                    HomeChannel.IG_FOLLOWING -> FeedSource.IGFollowing
                                    HomeChannel.IG_SAVED -> FeedSource.IGSaved
                                    else -> FeedSource.IGReels
                                }
                                selectIGOrLogin(target)
                            }) {
                                BrandLogoInstagram(26.dp, active = isIGGroup, connected = userData.igSession.isConnected)
                            }
                            ChannelIconTab(active = isOFGroup, onClick = {
                                val target = when (lastOFChannel) {
                                    HomeChannel.OF_TRENDING -> FeedSource.OFTrending
                                    HomeChannel.OF_LATEST -> FeedSource.OFLatest
                                    HomeChannel.OF_DMS -> FeedSource.OFDMs
                                    else -> FeedSource.OFForYou
                                }
                                selectFeed(target)
                            }) {
                                BrandLogoOnlyFans(26.dp, active = isOFGroup)
                            }
                            ChannelIconTab(active = isLongGroup, onClick = {
                                val site = when (lastLongChannel) {
                                    HomeChannel.LONG_EPORNER -> LongVideoSite.EPORNER
                                    HomeChannel.LONG_XVIDEOS -> LongVideoSite.XVIDEOS
                                    HomeChannel.LONG_PORNHUB -> LongVideoSite.PORNHUB
                                    HomeChannel.LONG_XHAMSTER -> LongVideoSite.XHAMSTER
                                    HomeChannel.LONG_SPANKBANG -> LongVideoSite.SPANKBANG
                                    else -> LongVideoSite.ALL
                                }
                                selectFeed(FeedSource.LongVideos(site))
                            }) {
                                BrandLogoLongVideos(26.dp, active = isLongGroup)
                            }
                            ChannelIconTab(active = activeChannel == HomeChannel.LONG_EROME, onClick = { selectFeed(FeedSource.LongVideos(LongVideoSite.EROME)) }) {
                                BrandLogoErome(26.dp, active = activeChannel == HomeChannel.LONG_EROME)
                            }
                        }
                    }
                    Spacer(Modifier.width(8.dp))
                    IconButton(onClick = { showSettingsModal = true }, modifier = Modifier.size(34.dp).liquidGlassCircle(tinted)) {
                        Icon(Icons.Default.Settings, contentDescription = "Settings", tint = Color.White, modifier = Modifier.size(18.dp))
                    }
                }

                // Single centered liquidGlassCapsule sub-channel switcher (exact iOS parity!)
                val subChannels: List<Triple<String, Boolean, () -> Unit>> = when {
                    isXGroup -> listOf(
                        Triple("For You", activeChannel == HomeChannel.X_FOR_YOU, { selectXOrLogin(FeedSource.XForYou) }),
                        Triple("Following", activeChannel == HomeChannel.X_FOLLOWING, { selectXOrLogin(FeedSource.XFollowing) }),
                        Triple("Bookmarks", activeChannel == HomeChannel.X_BOOKMARKS, { selectXOrLogin(FeedSource.XBookmarks) }),
                        Triple("Image Only", activeChannel == HomeChannel.X_IMAGES, { selectXOrLogin(FeedSource.XImages) }),
                        Triple("Likes", activeChannel == HomeChannel.X_LIKES, { selectXOrLogin(FeedSource.XLikes) })
                    )
                    isRedditGroup -> listOf(
                        Triple("Home", activeChannel == HomeChannel.REDDIT_HOME, { selectRedditOrLogin(FeedSource.RedditHome) }),
                        Triple("Following", activeChannel == HomeChannel.REDDIT_POPULAR, { selectRedditOrLogin(FeedSource.RedditPopular) }),
                        Triple("Saved", activeChannel == HomeChannel.REDDIT_SAVED, { selectRedditOrLogin(FeedSource.RedditSaved) }),
                        Triple("Upvoted", activeChannel == HomeChannel.REDDIT_UPVOTED, { selectRedditOrLogin(FeedSource.RedditUpvoted) })
                    )
                    // R3: Rule34 Sub-Channel Switcher (6 tabs, scrollable inside frosted capsule)
                    isRule34Group -> listOf(
                        Triple("All", activeChannel == HomeChannel.RULE34, { selectFeed(FeedSource.Rule34("", Rule34SubTab.ALL)) }),
                        Triple("R34Video", activeChannel == HomeChannel.RULE34_R34VIDEO, { selectFeed(FeedSource.Rule34("", Rule34SubTab.R34_VIDEO)) }),
                        Triple("Videos", activeChannel == HomeChannel.RULE34_VIDEOS, { selectFeed(FeedSource.Rule34("", Rule34SubTab.VIDEOS)) }),
                        Triple("Animated", activeChannel == HomeChannel.RULE34_ANIMATED, { selectFeed(FeedSource.Rule34("", Rule34SubTab.ANIMATED)) }),
                        Triple("Images", activeChannel == HomeChannel.RULE34_IMAGES, { selectFeed(FeedSource.Rule34("", Rule34SubTab.IMAGES)) }),
                        Triple("Saved", activeChannel == HomeChannel.RULE34_SAVED, { selectFeed(FeedSource.Rule34("", Rule34SubTab.SAVED)) })
                    )
                    isPixivGroup -> listOf(
                        Triple("For You", activeChannel == HomeChannel.PIXIV_FOR_YOU, { selectFeed(FeedSource.PixivSub(PixivSubTab.FOR_YOU)) }),
                        Triple("Following", activeChannel == HomeChannel.PIXIV_FOLLOWING, { selectFeed(FeedSource.PixivSub(PixivSubTab.FOLLOWING)) }),
                        Triple("Ranking", activeChannel == HomeChannel.PIXIV_RANKING, { selectFeed(FeedSource.PixivSub(PixivSubTab.RANKING)) }),
                        Triple("FANBOX", activeChannel == HomeChannel.PIXIV_FANBOX, { selectFeed(FeedSource.PixivSub(PixivSubTab.FANBOX)) }),
                        Triple("Bookmarks", activeChannel == HomeChannel.PIXIV_BOOKMARKS, { selectFeed(FeedSource.PixivSub(PixivSubTab.BOOKMARKS)) }),
                        Triple("Ugoira", activeChannel == HomeChannel.PIXIV_UGOIRA, { selectFeed(FeedSource.PixivSub(PixivSubTab.UGOIRA)) })
                    )
                    isIGGroup -> listOf(
                        Triple("Reels", activeChannel == HomeChannel.IG_REELS, { selectIGOrLogin(FeedSource.IGReels) }),
                        Triple("Following", activeChannel == HomeChannel.IG_FOLLOWING, { selectIGOrLogin(FeedSource.IGFollowing) }),
                        Triple("Saved", activeChannel == HomeChannel.IG_SAVED, { selectIGOrLogin(FeedSource.IGSaved) })
                    )
                    isOFGroup -> listOf(
                        Triple("For You", activeChannel == HomeChannel.OF_FOR_YOU, { selectFeed(FeedSource.OFForYou) }),
                        Triple("Trending", activeChannel == HomeChannel.OF_TRENDING, { selectFeed(FeedSource.OFTrending) }),
                        Triple("Latest", activeChannel == HomeChannel.OF_LATEST, { selectFeed(FeedSource.OFLatest) }),
                        Triple("DMs", activeChannel == HomeChannel.OF_DMS, { selectFeed(FeedSource.OFDMs) })
                    )
                    isLongGroup -> listOf(
                        Triple("All", activeChannel == HomeChannel.LONG_ALL, { selectFeed(FeedSource.LongVideos(LongVideoSite.ALL)) }),
                        Triple("Eporner", activeChannel == HomeChannel.LONG_EPORNER, { selectFeed(FeedSource.LongVideos(LongVideoSite.EPORNER)) }),
                        Triple("XVideos", activeChannel == HomeChannel.LONG_XVIDEOS, { selectFeed(FeedSource.LongVideos(LongVideoSite.XVIDEOS)) }),
                        Triple("Pornhub", activeChannel == HomeChannel.LONG_PORNHUB, { selectFeed(FeedSource.LongVideos(LongVideoSite.PORNHUB)) }),
                        Triple("xHamster", activeChannel == HomeChannel.LONG_XHAMSTER, { selectFeed(FeedSource.LongVideos(LongVideoSite.XHAMSTER)) }),
                        Triple("SpankBang", activeChannel == HomeChannel.LONG_SPANKBANG, { selectFeed(FeedSource.LongVideos(LongVideoSite.SPANKBANG)) })
                    )
                    else -> emptyList()
                }
                if (subChannels.isNotEmpty()) {
                    Row(
                        modifier = Modifier
                            .padding(horizontal = 14.dp, vertical = 2.dp)
                            .liquidGlassCapsule(tinted = tinted)
                            .horizontalScroll(rememberScrollState())
                            .padding(horizontal = 6.dp, vertical = 4.dp),
                        horizontalArrangement = Arrangement.spacedBy(4.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        subChannels.forEach { (lbl, isAct, act) ->
                            Box(
                                modifier = Modifier
                                    .clip(CircleShape)
                                    .background(if (isAct) Color.White.copy(0.22f) else Color.Transparent)
                                    .clickable { act() }
                                    .padding(horizontal = 11.dp, vertical = 4.dp)
                            ) {
                                Text(
                                    lbl,
                                    color = if (isAct) Color.White else Color.White.copy(0.68f),
                                    fontSize = 11.5.sp,
                                    fontWeight = if (isAct) FontWeight.Bold else FontWeight.Medium,
                                    maxLines = 1,
                                    softWrap = false
                                )
                            }
                        }
                    }
                }

                // Following Platform Filter Bar (All + only platforms where user follows >= 1 creator or has connected account)
                if (activeChannel == HomeChannel.FOLLOWING && !hasAnyOverlayOrBack) {
                    FollowingPlatformFilterBar(
                        userData = userData,
                        followingModel = followingModel,
                        tinted = tinted
                    )
                }

                // U3: Session Mode / Vibe Switcher pill in For You header
                if (activeChannel == HomeChannel.FOR_YOU && !hasAnyOverlayOrBack) {
                    Row(
                        modifier = Modifier
                            .padding(horizontal = 14.dp, vertical = 2.dp)
                            .liquidGlassCapsule(tinted = tinted)
                            .horizontalScroll(rememberScrollState())
                            .padding(horizontal = 6.dp, vertical = 4.dp),
                        horizontalArrangement = Arrangement.spacedBy(4.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        FeedVibeMode.entries.forEach { mode ->
                            val isAct = vibeMode == mode
                            Box(
                                modifier = Modifier
                                    .clip(CircleShape)
                                    .background(if (isAct) (if (mode == FeedVibeMode.INCOGNITO) Color(0xFF7C3AED).copy(0.65f) else Color.White.copy(0.22f)) else Color.Transparent)
                                    .clickable {
                                        SmartTasteEngine.shared.setVibeMode(mode)
                                        forYouModel.refreshTailForUpdatedTaste()
                                    }
                                    .padding(horizontal = 10.dp, vertical = 3.5.dp)
                            ) {
                                Text(
                                    mode.shortLabel,
                                    color = if (isAct) Color.White else Color.White.copy(0.68f),
                                    fontSize = 11.sp,
                                    fontWeight = if (isAct) FontWeight.Bold else FontWeight.Medium
                                )
                            }
                        }
                    }
                }

                // R1 + R6 + R7: Rule34 Quick Action Bar (Feed <-> Grid toggle, AI Filter pill, Search Tags)
                if (isRule34Group && !hasAnyOverlayOrBack) {
                    val aiMode = userData.r34AiFilterMode
                    val aiLbl = when (aiMode) { "hide" -> "No AI"; "only" -> "AI Only"; else -> "All AI" }
                    Row(
                        modifier = Modifier.padding(top = 4.dp),
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Box(
                            modifier = Modifier
                                .liquidGlassCapsule(tinted, active = showR34GridMode)
                                .clickable { showR34GridMode = true }
                                .padding(horizontal = 10.dp, vertical = 4.dp)
                        ) { Text("⊞ Grid & Search", color = Color.White, fontSize = 11.sp, fontWeight = FontWeight.Bold) }
                        Box(
                            modifier = Modifier
                                .liquidGlassCapsule(tinted, active = aiMode == "hide")
                                .clickable {
                                    val next = when (aiMode) { "hide" -> "all"; "all" -> "only"; else -> "hide" }
                                    UserStore.shared.setR34AiFilterMode(next)
                                    scope.launch { activeModel.refresh() }
                                }
                                .padding(horizontal = 10.dp, vertical = 4.dp)
                        ) { Text(aiLbl, color = if (aiMode == "hide") Color(0xFF9EE493) else Color.White, fontSize = 11.sp, fontWeight = FontWeight.Bold) }
                    }
                }

                // Pixiv Connect Banner when unconnected
                if (isPixivGroup && !userData.pixivSession.isConnected && !hasAnyOverlayOrBack) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        modifier = Modifier
                            .padding(top = 4.dp, start = 14.dp, end = 14.dp)
                            .liquidGlassCapsule(tinted, active = false)
                            .clickable {
                                pendingFeedAfterLogin = activeModel.source.value
                                showPixivLogin = true
                            }
                            .padding(horizontal = 12.dp, vertical = 6.dp)
                    ) {
                        BrandLogoPixiv(18.dp, active = true)
                        Spacer(Modifier.width(8.dp))
                        Text(
                            "Connect Pixiv & FANBOX for R-18 feeds",
                            color = Color.White,
                            fontSize = 11.5.sp,
                            fontWeight = FontWeight.Bold
                        )
                        Spacer(Modifier.width(6.dp))
                        Text("Connect", color = Color(0xFF38BDF8), fontSize = 11.5.sp, fontWeight = FontWeight.ExtraBold)
                    }
                }

                // Polished Announcement Pill — ONLY visible on General "For You"
                val remoteCfg by LicenseManager.remoteConfig.collectAsState()
                val dismissedAnnId by LicenseManager.dismissedAnnouncementId.collectAsState()
                val activeAnn = remember(remoteCfg, dismissedAnnId) { LicenseManager.activeAnnouncement }
                if (activeChannel == HomeChannel.FOR_YOU && !hasAnyOverlayOrBack && activeAnn != null) {
                    Row(
                        modifier = Modifier
                            .padding(top = 6.dp, start = 14.dp, end = 14.dp)
                            .fillMaxWidth()
                            .clip(androidx.compose.foundation.shape.RoundedCornerShape(16.dp))
                            .background(Color(0xEB240A17))
                            .border(1.dp, Theme.accentBright.copy(alpha = 0.48f), androidx.compose.foundation.shape.RoundedCornerShape(16.dp))
                            .padding(horizontal = 12.dp, vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Box(
                            modifier = Modifier
                                .size(26.dp)
                                .clip(CircleShape)
                                .background(Theme.accent.copy(alpha = 0.24f)),
                            contentAlignment = Alignment.Center
                        ) {
                            Icon(Icons.Default.Campaign, contentDescription = null, tint = Theme.accentBright, modifier = Modifier.size(14.dp))
                        }
                        Spacer(Modifier.width(10.dp))
                        Text(
                            activeAnn.second,
                            color = Color.White,
                            fontSize = 12.5.sp,
                            fontWeight = FontWeight.SemiBold,
                            maxLines = 2,
                            modifier = Modifier.weight(1f)
                        )
                        Spacer(Modifier.width(6.dp))
                        IconButton(
                            onClick = { LicenseManager.dismissAnnouncement(activeAnn.first) },
                            modifier = Modifier.size(24.dp).clip(CircleShape).background(Color.White.copy(alpha = 0.12f))
                        ) {
                            Icon(Icons.Default.Close, contentDescription = "Dismiss", tint = Color.White.copy(alpha = 0.85f), modifier = Modifier.size(12.dp))
                        }
                    }
                }
            }
        }

        when (activeTab) {
            GoonedDockTab.LIKES -> GoonedLikesView(
                onOpenSettings = { showSettingsModal = true },
                onStartStash = { activeTab = GoonedDockTab.HOME },
                onPlayLikedPost = { post ->
                    pushBack(GoonedDockTab.LIKES)
                    customModel.switchSource(FeedSource.CustomList("Liked"), initialItems = userData.liked)
                    slotPostIDs[HomeChannel.CUSTOM] = post.id
                    activeChannel = HomeChannel.CUSTOM
                    activeTab = GoonedDockTab.HOME
                },
                onPlayOfflinePost = { post ->
                    pushBack(GoonedDockTab.LIKES)
                    customModel.switchSource(FeedSource.CustomList("Offline Vault"), initialItems = userData.downloaded)
                    slotPostIDs[HomeChannel.CUSTOM] = post.id
                    activeChannel = HomeChannel.CUSTOM
                    activeTab = GoonedDockTab.HOME
                }
            )
            GoonedDockTab.BROWSE -> {
                val defaultScope = when {
                    isOFGroup -> BrowseScope.ONLYFANS
                    isRule34Group -> BrowseScope.RULE34
                    isPixivGroup -> BrowseScope.PIXIV
                    isXGroup -> BrowseScope.X
                    isRedditGroup -> BrowseScope.REDDIT
                    isIGGroup -> BrowseScope.IG
                    activeChannel == HomeChannel.LONG_EROME -> BrowseScope.EROME
                    isLongGroup -> BrowseScope.LONG_VIDEOS
                    else -> BrowseScope.ALL
                }
                GoonedBrowseOverlay(
                    initialScope = defaultScope,
                    onClose = { activeTab = GoonedDockTab.HOME },
                    onSelectFeed = { src ->
                        when {
                            src.isXFeed -> selectXOrLogin(src)
                            src.isIGFeed -> selectIGOrLogin(src)
                            src.isRedditPersonalFeed -> selectRedditOrLogin(src)
                            else -> selectFeed(src)
                        }
                    },
                    onOpenPost = { post ->
                        pushBack(GoonedDockTab.BROWSE)
                        customModel.switchSource(FeedSource.CustomList("Shared Drop"), initialItems = listOf(post))
                        slotPostIDs[HomeChannel.CUSTOM] = post.id
                        activeChannel = HomeChannel.CUSTOM
                        activeTab = GoonedDockTab.HOME
                    },
                    onConnectX = { pendingFeedAfterLogin = FeedSource.XForYou; showXLogin = true },
                    onConnectIG = { pendingFeedAfterLogin = FeedSource.IGReels; showIGLogin = true },
                    onSetupR34Key = { showR34Key = true }
                )
            }
            GoonedDockTab.PROFILE -> GoonedFollowsView(
                onOpenSettings = { showSettingsModal = true },
                onSelectFeed = { src ->
                    when {
                        src.isXFeed -> selectXOrLogin(src)
                        src.isIGFeed -> selectIGOrLogin(src)
                        src.isRedditPersonalFeed -> selectRedditOrLogin(src)
                        else -> selectFeed(src)
                    }
                },
                onConnectX = { pendingFeedAfterLogin = FeedSource.XForYou; showXLogin = true },
                onConnectIG = { pendingFeedAfterLogin = FeedSource.IGReels; showIGLogin = true }
            )
            else -> {}
        }

        // Compact Liquid Glass Bottom Dock (exact iOS sizing & proportions)
        if (activeTab != GoonedDockTab.BROWSE && !(activeTab == GoonedDockTab.HOME && (userData.settings.controlsCollapsed || isLandscape))) {
            Row(
                modifier = Modifier
                    .align(Alignment.BottomCenter)
                    .navigationBarsPadding()
                    .padding(horizontal = 28.dp, vertical = 8.dp)
                    .fillMaxWidth()
                    .height(50.dp)
                    .liquidGlassCapsule(tinted)
                    .pointerInput(activeTab) {
                        var accumDy = 0f
                        detectVerticalDragGestures(
                            onDragStart = { accumDy = 0f },
                            onVerticalDrag = { _, dy -> accumDy += dy },
                            onDragEnd = {
                                if (activeTab == GoonedDockTab.HOME && accumDy > 18f) {
                                    UserStore.shared.updateSettings { it.copy(controlsCollapsed = true) }
                                }
                                accumDy = 0f
                            }
                        )
                    }
                    .padding(horizontal = 12.dp),
                horizontalArrangement = Arrangement.SpaceEvenly,
                verticalAlignment = Alignment.CenterVertically
            ) {
                DockButton(Icons.Default.Home, Icons.Outlined.Home, activeTab == GoonedDockTab.HOME) {
                    haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                    if (activeTab == GoonedDockTab.HOME) {
                        selectFeed(FeedSource.ForYou, forceReload = activeChannel == HomeChannel.FOR_YOU)
                    } else {
                        activeTab = GoonedDockTab.HOME
                    }
                }
                DockButton(Icons.Default.Favorite, Icons.Outlined.FavoriteBorder, activeTab == GoonedDockTab.LIKES) {
                    haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                    activeTab = GoonedDockTab.LIKES
                    scope.launch { LicenseManager.checkAndPullIfRemoteChanged() }
                }
                DockButton(Icons.Default.Explore, Icons.Outlined.Explore, activeTab == GoonedDockTab.BROWSE) {
                    haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                    activeTab = GoonedDockTab.BROWSE
                }
                DockButton(Icons.Default.Person, Icons.Outlined.Person, activeTab == GoonedDockTab.PROFILE) {
                    haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                    activeTab = GoonedDockTab.PROFILE
                    scope.launch { LicenseManager.checkAndPullIfRemoteChanged() }
                }
            }
        }

        // R7: Main Rule34 Grid View preserving scroll position on Back! (Full-bleed opaque black behind status bar)
        if (showR34GridMode && isRule34Group) {
            Box(modifier = Modifier.fillMaxSize().background(Color.Black)) {
                CreatorProfileGridView(
                    source = activeModel.source.value,
                    externalModel = activeModel,
                    gridState = r34GridState,
                    onClose = { showR34GridMode = false },
                    onSelectPost = { post, _, _, _ ->
                        slotPostIDs[activeChannel] = post.id
                        showR34GridMode = false
                        activeTab = GoonedDockTab.HOME
                    }
                )
            }
        }

        creatorGridSource?.let { gridSrc ->
            Box(modifier = Modifier.fillMaxSize().background(Color.Black)) {
                CreatorProfileGridView(
                    source = gridSrc,
                    onClose = { creatorGridSource = null },
                    onSelectPost = { post, loadedItems, cursor, canLoadMore ->
                        pushBack(activeTab, gridSrc)
                        customModel.switchSource(gridSrc, loadedItems, cursor, canLoadMore)
                        slotPostIDs[HomeChannel.CUSTOM] = post.id
                        activeChannel = HomeChannel.CUSTOM
                        creatorGridSource = null
                        activeTab = GoonedDockTab.HOME
                    }
                )
            }
        }

        // U5: 10-Second Cold-Start Taste Picker when totalSignals == 0 (or after Reset Taste)
        if (activeTab == GoonedDockTab.HOME && activeChannel == HomeChannel.FOR_YOU &&
            !hasAnyOverlayOrBack && userData.algorithm.totalSignals == 0 && !userData.coldStartDismissed
        ) {
            ColdStartTastePickerSheet(onDone = {
                forYouModel.refreshTailForUpdatedTaste(fetchFresh = true)
            })
        }

        if (showSettingsModal) {
            GoonedSettingsModal(
                onDismiss = { showSettingsModal = false },
                onConnectX = { showSettingsModal = false; pendingFeedAfterLogin = null; showXLogin = true },
                onConnectIG = { showSettingsModal = false; pendingFeedAfterLogin = null; showIGLogin = true },
                onConnectReddit = { showSettingsModal = false; pendingFeedAfterLogin = null; showRedditLogin = true },
                onConnectPixiv = { showSettingsModal = false; pendingFeedAfterLogin = null; showPixivLogin = true },
                onSetupR34Key = { showSettingsModal = false; showR34Key = true }
            )
        }
        if (showXLogin) {
            XLoginSheet(
                onConnected = {
                    showXLogin = false
                    selectFeed(pendingFeedAfterLogin ?: FeedSource.XForYou, forceReload = true)
                    pendingFeedAfterLogin = null
                },
                onDismiss = { showXLogin = false }
            )
        }
        if (showIGLogin) {
            InstagramLoginSheet(
                onConnected = {
                    showIGLogin = false
                    selectFeed(pendingFeedAfterLogin ?: FeedSource.IGReels, forceReload = true)
                    pendingFeedAfterLogin = null
                },
                onDismiss = { showIGLogin = false }
            )
        }
        if (showRedditLogin) {
            RedditLoginSheet(
                onSuccess = {
                    showRedditLogin = false
                    selectFeed(pendingFeedAfterLogin ?: FeedSource.RedditHome, forceReload = true)
                    pendingFeedAfterLogin = null
                },
                onDismiss = { showRedditLogin = false }
            )
        }
        if (showPixivLogin) {
            PixivLoginSheet(
                onConnected = {
                    showPixivLogin = false
                    selectFeed(pendingFeedAfterLogin ?: FeedSource.PixivSub(PixivSubTab.FOR_YOU), forceReload = true)
                    pendingFeedAfterLogin = null
                },
                onDismiss = { showPixivLogin = false }
            )
        }
        if (showR34Key) {
            Rule34KeySheet(onDismiss = { showR34Key = false })
        }
    }
}

@Composable
private fun ChannelTextTab(label: String, active: Boolean, onClick: () -> Unit) {
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        modifier = Modifier
            .clickable { onClick() }
            .padding(horizontal = 4.dp, vertical = 4.dp)
    ) {
        Text(
            text = label,
            color = if (active) Color.White else Color.White.copy(alpha = 0.62f),
            fontSize = if (active) 15.sp else 13.5.sp,
            fontWeight = if (active) FontWeight.Bold else FontWeight.Medium
        )
        Spacer(Modifier.height(3.dp))
        Box(
            modifier = Modifier
                .width(16.dp)
                .height(2.5.dp)
                .clip(CircleShape)
                .background(if (active) Color.White else Color.Transparent)
        )
    }
}

@Composable
private fun ChannelIconTab(
    active: Boolean,
    onClick: () -> Unit,
    icon: @Composable () -> Unit
) {
    Box(
        modifier = Modifier
            .clickable { onClick() }
            .scale(if (active) 1.08f else 0.90f)
            .alpha(if (active) 1f else 0.72f)
            .padding(horizontal = 2.dp, vertical = 2.dp),
        contentAlignment = Alignment.Center
    ) {
        icon()
    }
}

@Composable
private fun DockButton(
    filledIcon: ImageVector,
    outlinedIcon: ImageVector,
    active: Boolean,
    onClick: () -> Unit
) {
    Box(
        modifier = Modifier
            .size(38.dp)
            .clip(CircleShape)
            .background(if (active) Color.White.copy(alpha = 0.16f) else Color.Transparent)
            .then(if (active) Modifier.border(0.9.dp, Color.White.copy(0.28f), CircleShape) else Modifier)
            .clickable { onClick() },
        contentAlignment = Alignment.Center
    ) {
        Icon(
            imageVector = if (active) filledIcon else outlinedIcon,
            contentDescription = null,
            tint = if (active) Color.White else Color.White.copy(alpha = 0.65f),
            modifier = Modifier.size(20.dp)
        )
    }
}

@Composable
private fun FollowingPlatformFilterBar(
    userData: UserData,
    followingModel: FeedModel,
    tinted: Boolean
) {
    val followingFilter by followingModel.followingPlatformFilter.collectAsState()
    val hasX = userData.followedXUsers.isNotEmpty() || userData.xSession.isConnected
    val hasReddit = userData.followedUsers.isNotEmpty() || userData.followedSubreddits.isNotEmpty() || userData.redditSession.isConnected
    val hasR34 = userData.savedRule34Tags.isNotEmpty()
    val hasIG = userData.followedIGUsers.isNotEmpty() || userData.igSession.isConnected
    val hasOF = userData.followedOFCreators.isNotEmpty()
    val hasPixiv = userData.pixivSession.isConnected
    val hasAnyPlatform = hasX || hasReddit || hasR34 || hasIG || hasOF || hasPixiv
    if (!hasAnyPlatform) return

    val activeFilters = buildList {
        add(FollowingPlatformFilter.ALL)
        if (hasX) add(FollowingPlatformFilter.X)
        if (hasReddit) add(FollowingPlatformFilter.REDDIT)
        if (hasR34) add(FollowingPlatformFilter.RULE34)
        if (hasIG) add(FollowingPlatformFilter.INSTAGRAM)
        if (hasOF) add(FollowingPlatformFilter.ONLYFANS)
        if (hasPixiv) add(FollowingPlatformFilter.PIXIV)
    }
    Row(
        modifier = Modifier
            .padding(horizontal = 14.dp, vertical = 2.dp)
            .liquidGlassCapsule(tinted = tinted)
            .horizontalScroll(rememberScrollState())
            .padding(horizontal = 6.dp, vertical = 4.dp),
        horizontalArrangement = Arrangement.spacedBy(5.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        activeFilters.forEach { pf ->
            val isAct = followingFilter == pf
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .clip(CircleShape)
                    .background(if (isAct) Color.White.copy(0.24f) else Color.Transparent)
                    .then(
                        if (isAct) Modifier.border(1.dp, Color.White.copy(0.55f), CircleShape)
                        else Modifier
                    )
                    .clickable { followingModel.setFollowingPlatformFilter(pf) }
                    .padding(
                        horizontal = if (pf == FollowingPlatformFilter.ALL) 11.dp else 7.dp,
                        vertical = 4.dp
                    )
            ) {
                when (pf) {
                    FollowingPlatformFilter.ALL -> Text(
                        "All",
                        color = if (isAct) Color.White else Color.White.copy(0.72f),
                        fontSize = 11.5.sp,
                        fontWeight = if (isAct) FontWeight.Bold else FontWeight.Medium,
                        maxLines = 1,
                        softWrap = false
                    )
                    FollowingPlatformFilter.X -> BrandLogoX(20.dp, active = isAct, connected = userData.xSession.isConnected)
                    FollowingPlatformFilter.REDDIT -> BrandLogoReddit(20.dp, active = isAct, connected = userData.redditSession.isConnected)
                    FollowingPlatformFilter.RULE34 -> BrandLogoRule34(20.dp, active = isAct)
                    FollowingPlatformFilter.INSTAGRAM -> BrandLogoInstagram(20.dp, active = isAct, connected = userData.igSession.isConnected)
                    FollowingPlatformFilter.ONLYFANS -> BrandLogoOnlyFans(20.dp, active = isAct)
                    FollowingPlatformFilter.PIXIV -> BrandLogoPixiv(20.dp, active = isAct, connected = userData.pixivSession.isConnected)
                }
            }
        }
    }
}
