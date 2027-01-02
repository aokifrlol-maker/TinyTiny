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
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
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
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.fragment.app.FragmentActivity
import androidx.lifecycle.lifecycleScope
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
        lifecycleScope.launch {
            kotlinx.coroutines.flow.combine(AppState.hasPasscode, AppState.requirePasscodeOnOpen) { pin, required -> pin && required }
                .collect { syncFlagSecure() }
        }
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

    override fun onPause() {
        super.onPause()
        // Synchronous flush so swiping/killing the app NEVER loses seenIDs (prevents repeats on reopen)
        UserStore.shared.saveSync()
    }

    override fun onStop() {
        super.onStop()
        RootDeepLinkState.isAppForeground.value = false
        LicenseManager.stopLiveAutoSync()
        window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        AppState.lock()
        UserStore.shared.saveSync()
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
            RootDeepLinkState.pendingShareUri.value = data.toString()
        }
    }
}

object RootDeepLinkState {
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

    val shareUri by RootDeepLinkState.pendingShareUri.collectAsState()
    val canHandleDeepLinks = ageConfirmed && onboardingCompleted && licenseActivated && passcodeChoiceCompleted && !isLocked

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
                    RemoteGateOverlay("Update Required", "Please install FeedFap v${remoteConfig?.minVersion ?: ""} or newer.", Icons.Default.SystemUpdate, userData.settings.tintedGlass) {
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

private class FeedModelRegistry {
    val following = FeedModel(FeedSource.Following)
    val forYou = FeedModel(FeedSource.ForYou)
    val xForYou = FeedModel(FeedSource.XForYou)
    val xFollowing = FeedModel(FeedSource.XFollowing)
    val xBookmarks = FeedModel(FeedSource.XBookmarks)
    val xLikes = FeedModel(FeedSource.XLikes)
    val xImages = FeedModel(FeedSource.XImages)
    val redditHome = FeedModel(FeedSource.RedditHome)
    val redditPopular = FeedModel(FeedSource.RedditPopular)
    val redditSaved = FeedModel(FeedSource.RedditSaved)
    val redditUpvoted = FeedModel(FeedSource.RedditUpvoted)
    val r34 = FeedModel(FeedSource.Rule34("", Rule34SubTab.ALL))
    val r34Video = FeedModel(FeedSource.Rule34("", Rule34SubTab.R34_VIDEO))
    val r34Videos = FeedModel(FeedSource.Rule34("", Rule34SubTab.VIDEOS))
    val r34Animated = FeedModel(FeedSource.Rule34("", Rule34SubTab.ANIMATED))
    val r34Images = FeedModel(FeedSource.Rule34("", Rule34SubTab.IMAGES))
    val r34Saved = FeedModel(FeedSource.Rule34("", Rule34SubTab.SAVED))
    val pixivForYou = FeedModel(FeedSource.PixivSub(PixivSubTab.FOR_YOU))
    val pixivFollowing = FeedModel(FeedSource.PixivSub(PixivSubTab.FOLLOWING))
    val pixivRanking = FeedModel(FeedSource.PixivSub(PixivSubTab.RANKING))
    val pixivFanbox = FeedModel(FeedSource.PixivSub(PixivSubTab.FANBOX))
    val pixivBookmarks = FeedModel(FeedSource.PixivSub(PixivSubTab.BOOKMARKS))
    val pixivUgoira = FeedModel(FeedSource.PixivSub(PixivSubTab.UGOIRA))
    val ofForYou = FeedModel(FeedSource.OFForYou)
    val ofTrending = FeedModel(FeedSource.OFTrending)
    val ofLatest = FeedModel(FeedSource.OFLatest)
    val ofDMs = FeedModel(FeedSource.OFDMs)
    // 7 persistent LongVideo FeedModels matching iOS (preserves scroll position per site!)
    val longAll = FeedModel(FeedSource.LongVideos(LongVideoSite.ALL))
    val longEporner = FeedModel(FeedSource.LongVideos(LongVideoSite.EPORNER))
    val longXVideos = FeedModel(FeedSource.LongVideos(LongVideoSite.XVIDEOS))
    val longPornhub = FeedModel(FeedSource.LongVideos(LongVideoSite.PORNHUB))
    val longXHamster = FeedModel(FeedSource.LongVideos(LongVideoSite.XHAMSTER))
    val longSpankBang = FeedModel(FeedSource.LongVideos(LongVideoSite.SPANKBANG))
    val longErome = FeedModel(FeedSource.LongVideos(LongVideoSite.EROME))
    val custom = FeedModel(FeedSource.ForYou)

    fun modelFor(ch: HomeChannel): FeedModel = when (ch) {
        HomeChannel.FOLLOWING -> following
        HomeChannel.FOR_YOU -> forYou
        HomeChannel.X_FOR_YOU -> xForYou
        HomeChannel.X_FOLLOWING -> xFollowing
        HomeChannel.X_BOOKMARKS -> xBookmarks
        HomeChannel.X_LIKES -> xLikes
        HomeChannel.X_IMAGES -> xImages
        HomeChannel.REDDIT_HOME -> redditHome
        HomeChannel.REDDIT_POPULAR -> redditPopular
        HomeChannel.REDDIT_SAVED -> redditSaved
        HomeChannel.REDDIT_UPVOTED -> redditUpvoted
        HomeChannel.RULE34 -> r34
        HomeChannel.RULE34_R34VIDEO -> r34Video
        HomeChannel.RULE34_VIDEOS -> r34Videos
        HomeChannel.RULE34_ANIMATED -> r34Animated
        HomeChannel.RULE34_IMAGES -> r34Images
        HomeChannel.RULE34_SAVED -> r34Saved
        HomeChannel.PIXIV_FOR_YOU -> pixivForYou
        HomeChannel.PIXIV_FOLLOWING -> pixivFollowing
        HomeChannel.PIXIV_RANKING -> pixivRanking
        HomeChannel.PIXIV_FANBOX -> pixivFanbox
        HomeChannel.PIXIV_BOOKMARKS -> pixivBookmarks
        HomeChannel.PIXIV_UGOIRA -> pixivUgoira
        HomeChannel.OF_FOR_YOU -> ofForYou
        HomeChannel.OF_TRENDING -> ofTrending
        HomeChannel.OF_LATEST -> ofLatest
        HomeChannel.OF_DMS -> ofDMs
        HomeChannel.LONG_ALL -> longAll
        HomeChannel.LONG_EPORNER -> longEporner
        HomeChannel.LONG_XVIDEOS -> longXVideos
        HomeChannel.LONG_PORNHUB -> longPornhub
        HomeChannel.LONG_XHAMSTER -> longXHamster
        HomeChannel.LONG_SPANKBANG -> longSpankBang
        HomeChannel.LONG_EROME -> longErome
        HomeChannel.CUSTOM -> custom
    }

    fun tasteRefreshTargets(): List<FeedModel> = listOf(forYou, xForYou, r34, ofForYou, longAll)
}

private class MainShellState {
    val feeds = FeedModelRegistry()
    var activeChannel by mutableStateOf(HomeChannel.FOR_YOU)
    var lastXChannel by mutableStateOf(HomeChannel.X_FOR_YOU)
    var lastRedditChannel by mutableStateOf(HomeChannel.REDDIT_HOME)
    var lastR34Channel by mutableStateOf(HomeChannel.RULE34)
    var lastPixivChannel by mutableStateOf(HomeChannel.PIXIV_FOR_YOU)
    var lastOFChannel by mutableStateOf(HomeChannel.OF_FOR_YOU)
    var lastLongChannel by mutableStateOf(HomeChannel.LONG_ALL)
    var showR34GridMode by mutableStateOf(false)
    val r34GridStates = mutableMapOf<HomeChannel, androidx.compose.foundation.lazy.grid.LazyGridState>()

    var activeTab by mutableStateOf(GoonedDockTab.HOME)
    val slotPostIDs = mutableStateMapOf<HomeChannel, String?>()
    val backStack = mutableStateListOf<CustomBackHistoryItem>()
    var creatorGridSource by mutableStateOf<FeedSource?>(null)
    var showSettingsModal by mutableStateOf(false)
    var showXLogin by mutableStateOf(false)
    var showRedditLogin by mutableStateOf(false)
    var showPixivLogin by mutableStateOf(false)
    var showR34Key by mutableStateOf(false)
    var showSourceSheet by mutableStateOf(false)
    var showArtReader by mutableStateOf(false)
    var zenMode by mutableStateOf(false)
    var pendingFeedAfterLogin by mutableStateOf<FeedSource?>(null)

    val activeModel: FeedModel get() = feeds.modelFor(activeChannel)

    val isXGroup: Boolean get() = activeChannel in setOf(HomeChannel.X_FOR_YOU, HomeChannel.X_FOLLOWING, HomeChannel.X_BOOKMARKS, HomeChannel.X_LIKES, HomeChannel.X_IMAGES)
    val isRedditGroup: Boolean get() = activeChannel in setOf(HomeChannel.REDDIT_HOME, HomeChannel.REDDIT_POPULAR, HomeChannel.REDDIT_SAVED, HomeChannel.REDDIT_UPVOTED)
    val isRule34Group: Boolean get() = activeChannel in setOf(HomeChannel.RULE34, HomeChannel.RULE34_R34VIDEO, HomeChannel.RULE34_VIDEOS, HomeChannel.RULE34_ANIMATED, HomeChannel.RULE34_IMAGES, HomeChannel.RULE34_SAVED)
    val isPixivGroup: Boolean get() = activeChannel in setOf(HomeChannel.PIXIV_FOR_YOU, HomeChannel.PIXIV_FOLLOWING, HomeChannel.PIXIV_RANKING, HomeChannel.PIXIV_FANBOX, HomeChannel.PIXIV_BOOKMARKS, HomeChannel.PIXIV_UGOIRA)
    val isOFGroup: Boolean get() = activeChannel in setOf(HomeChannel.OF_FOR_YOU, HomeChannel.OF_TRENDING, HomeChannel.OF_LATEST, HomeChannel.OF_DMS)
    val isLongGroup: Boolean get() = activeChannel in setOf(HomeChannel.LONG_ALL, HomeChannel.LONG_EPORNER, HomeChannel.LONG_XVIDEOS, HomeChannel.LONG_PORNHUB, HomeChannel.LONG_XHAMSTER, HomeChannel.LONG_SPANKBANG)

    val hasAnyOverlayOrBack: Boolean
        get() = showArtReader || zenMode || showSettingsModal || showXLogin || showRedditLogin || showPixivLogin || showR34Key ||
            showR34GridMode || creatorGridSource != null || activeTab != GoonedDockTab.HOME || activeChannel == HomeChannel.CUSTOM

    fun pushBack(returnTab: GoonedDockTab = activeTab, gridSrc: FeedSource? = null) {
        if (backStack.size >= 16) backStack.removeAt(0)
        backStack.add(
            CustomBackHistoryItem(
                channel = activeChannel,
                customSource = if (activeChannel == HomeChannel.CUSTOM) feeds.custom.source.value else null,
                customItems = if (activeChannel == HomeChannel.CUSTOM) feeds.custom.items.value else emptyList(),
                customCursor = if (activeChannel == HomeChannel.CUSTOM) feeds.custom.currentCursor else null,
                customHasMore = if (activeChannel == HomeChannel.CUSTOM) feeds.custom.canLoadMore else true,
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
                feeds.custom.switchSource(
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

    fun handleBack() {
        when {
            showArtReader -> showArtReader = false
            zenMode -> zenMode = false
            showXLogin -> showXLogin = false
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
        is FeedSource.User, is FeedSource.XUser, is FeedSource.OFCreator, is FeedSource.Subreddit, is FeedSource.PixivUser, is FeedSource.FanboxCreator, is FeedSource.EromeUser, is FeedSource.Rule34VideoMember -> true
        is FeedSource.Rule34 -> src.tag.trim().isNotEmpty()
        else -> false
    }

    fun switchToChannel(target: HomeChannel, model: FeedModel, forceReload: Boolean, scope: CoroutineScope) {
        val alreadyHere = activeChannel == target && activeTab == GoonedDockTab.HOME
        val prevChannel = activeChannel
        backStack.clear()
        activeChannel = target
        when (target) {
            HomeChannel.X_FOR_YOU, HomeChannel.X_FOLLOWING, HomeChannel.X_BOOKMARKS, HomeChannel.X_LIKES, HomeChannel.X_IMAGES -> lastXChannel = target
            HomeChannel.RULE34, HomeChannel.RULE34_R34VIDEO, HomeChannel.RULE34_VIDEOS, HomeChannel.RULE34_ANIMATED, HomeChannel.RULE34_IMAGES, HomeChannel.RULE34_SAVED -> {
                if (prevChannel != target) Rule34API.resetTagCursors()
                lastR34Channel = target
            }
            HomeChannel.PIXIV_FOR_YOU, HomeChannel.PIXIV_FOLLOWING, HomeChannel.PIXIV_RANKING, HomeChannel.PIXIV_FANBOX, HomeChannel.PIXIV_BOOKMARKS, HomeChannel.PIXIV_UGOIRA -> lastPixivChannel = target
            HomeChannel.OF_FOR_YOU, HomeChannel.OF_TRENDING, HomeChannel.OF_LATEST, HomeChannel.OF_DMS -> lastOFChannel = target
            HomeChannel.LONG_ALL, HomeChannel.LONG_EROME, HomeChannel.LONG_EPORNER, HomeChannel.LONG_XVIDEOS, HomeChannel.LONG_PORNHUB, HomeChannel.LONG_XHAMSTER, HomeChannel.LONG_SPANKBANG -> lastLongChannel = target
            else -> {}
        }
        if (forceReload || alreadyHere) {
            slotPostIDs[target] = null
            scope.launch { model.refresh(rotateCursor = true) }
        }
    }

    fun selectFeed(src: FeedSource, scope: CoroutineScope, forceReload: Boolean = false) {
        if (!forceReload && isCreatorProfile(src)) {
            creatorGridSource = src
            return
        }
        when (src) {
            FeedSource.Following -> switchToChannel(HomeChannel.FOLLOWING, feeds.following, forceReload, scope)
            FeedSource.ForYou -> switchToChannel(HomeChannel.FOR_YOU, feeds.forYou, forceReload, scope)
            FeedSource.XForYou -> switchToChannel(HomeChannel.X_FOR_YOU, feeds.xForYou, forceReload, scope)
            FeedSource.XFollowing -> switchToChannel(HomeChannel.X_FOLLOWING, feeds.xFollowing, forceReload, scope)
            FeedSource.XBookmarks -> switchToChannel(HomeChannel.X_BOOKMARKS, feeds.xBookmarks, forceReload, scope)
            FeedSource.XLikes -> switchToChannel(HomeChannel.X_LIKES, feeds.xLikes, forceReload, scope)
            FeedSource.XImages -> switchToChannel(HomeChannel.X_IMAGES, feeds.xImages, forceReload, scope)
            FeedSource.RedditHome -> { lastRedditChannel = HomeChannel.REDDIT_HOME; switchToChannel(HomeChannel.REDDIT_HOME, feeds.redditHome, forceReload, scope) }
            FeedSource.RedditPopular -> { lastRedditChannel = HomeChannel.REDDIT_POPULAR; switchToChannel(HomeChannel.REDDIT_POPULAR, feeds.redditPopular, forceReload, scope) }
            FeedSource.RedditSaved -> { lastRedditChannel = HomeChannel.REDDIT_SAVED; switchToChannel(HomeChannel.REDDIT_SAVED, feeds.redditSaved, forceReload, scope) }
            FeedSource.RedditUpvoted -> { lastRedditChannel = HomeChannel.REDDIT_UPVOTED; switchToChannel(HomeChannel.REDDIT_UPVOTED, feeds.redditUpvoted, forceReload, scope) }
            FeedSource.OFForYou -> switchToChannel(HomeChannel.OF_FOR_YOU, feeds.ofForYou, forceReload, scope)
            FeedSource.OFTrending -> switchToChannel(HomeChannel.OF_TRENDING, feeds.ofTrending, forceReload, scope)
            FeedSource.OFLatest -> switchToChannel(HomeChannel.OF_LATEST, feeds.ofLatest, forceReload, scope)
            FeedSource.OFDMs -> switchToChannel(HomeChannel.OF_DMS, feeds.ofDMs, forceReload, scope)
            is FeedSource.Rule34 -> if (src.tag.isEmpty()) {
                when (src.subTab) {
                    Rule34SubTab.ALL -> switchToChannel(HomeChannel.RULE34, feeds.r34, forceReload, scope)
                    Rule34SubTab.R34_VIDEO -> switchToChannel(HomeChannel.RULE34_R34VIDEO, feeds.r34Video, forceReload, scope)
                    Rule34SubTab.VIDEOS -> switchToChannel(HomeChannel.RULE34_VIDEOS, feeds.r34Videos, forceReload, scope)
                    Rule34SubTab.ANIMATED -> switchToChannel(HomeChannel.RULE34_ANIMATED, feeds.r34Animated, forceReload, scope)
                    Rule34SubTab.IMAGES -> switchToChannel(HomeChannel.RULE34_IMAGES, feeds.r34Images, forceReload, scope)
                    Rule34SubTab.SAVED -> switchToChannel(HomeChannel.RULE34_SAVED, feeds.r34Saved, forceReload, scope)
                }
            } else {
                pushBack(activeTab)
                activeChannel = HomeChannel.CUSTOM
                feeds.custom.switchSource(src)
            }
            is FeedSource.PixivSub -> when (src.subTab) {
                PixivSubTab.FOR_YOU -> switchToChannel(HomeChannel.PIXIV_FOR_YOU, feeds.pixivForYou, forceReload, scope)
                PixivSubTab.FOLLOWING -> switchToChannel(HomeChannel.PIXIV_FOLLOWING, feeds.pixivFollowing, forceReload, scope)
                PixivSubTab.RANKING -> switchToChannel(HomeChannel.PIXIV_RANKING, feeds.pixivRanking, forceReload, scope)
                PixivSubTab.FANBOX -> switchToChannel(HomeChannel.PIXIV_FANBOX, feeds.pixivFanbox, forceReload, scope)
                PixivSubTab.BOOKMARKS -> switchToChannel(HomeChannel.PIXIV_BOOKMARKS, feeds.pixivBookmarks, forceReload, scope)
                PixivSubTab.UGOIRA -> switchToChannel(HomeChannel.PIXIV_UGOIRA, feeds.pixivUgoira, forceReload, scope)
            }
            is FeedSource.LongVideos -> when (src.site) {
                LongVideoSite.ALL -> switchToChannel(HomeChannel.LONG_ALL, feeds.longAll, forceReload, scope)
                LongVideoSite.EPORNER -> switchToChannel(HomeChannel.LONG_EPORNER, feeds.longEporner, forceReload, scope)
                LongVideoSite.XVIDEOS -> switchToChannel(HomeChannel.LONG_XVIDEOS, feeds.longXVideos, forceReload, scope)
                LongVideoSite.PORNHUB -> switchToChannel(HomeChannel.LONG_PORNHUB, feeds.longPornhub, forceReload, scope)
                LongVideoSite.XHAMSTER -> switchToChannel(HomeChannel.LONG_XHAMSTER, feeds.longXHamster, forceReload, scope)
                LongVideoSite.SPANKBANG -> switchToChannel(HomeChannel.LONG_SPANKBANG, feeds.longSpankBang, forceReload, scope)
                LongVideoSite.EROME -> switchToChannel(HomeChannel.LONG_EROME, feeds.longErome, forceReload, scope)
            }
            else -> {
                if (activeChannel != HomeChannel.CUSTOM || feeds.custom.source.value != src || activeTab != GoonedDockTab.HOME) {
                    pushBack(activeTab)
                }
                activeChannel = HomeChannel.CUSTOM
                if (feeds.custom.source.value != src || forceReload) {
                    slotPostIDs[HomeChannel.CUSTOM] = null
                    feeds.custom.switchSource(src)
                }
            }
        }
        activeTab = GoonedDockTab.HOME
    }

    fun selectXOrLogin(src: FeedSource, scope: CoroutineScope) {
        if (UserStore.shared.data.value.xSession.isConnected) {
            selectFeed(src, scope)
        } else {
            if (!isCreatorProfile(src)) selectFeed(src, scope)
            pendingFeedAfterLogin = src
            showXLogin = true
        }
    }

    fun selectRedditOrLogin(src: FeedSource, scope: CoroutineScope) {
        if (UserStore.shared.data.value.redditSession.isConnected) {
            selectFeed(src, scope)
        } else {
            if (!isCreatorProfile(src)) selectFeed(src, scope)
            pendingFeedAfterLogin = src
            showRedditLogin = true
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun GoonedMainShell() {
    val ctx = LocalContext.current
    val activity = ctx as? Activity
    val haptic = LocalHapticFeedback.current
    val userData by UserStore.shared.data.collectAsState()
    val tinted = userData.settings.tintedGlass
    val isLandscape = androidx.compose.ui.platform.LocalConfiguration.current.orientation == android.content.res.Configuration.ORIENTATION_LANDSCAPE
    val scope = rememberCoroutineScope()

    val shell = remember { MainShellState() }
    val vibeMode by SmartTasteEngine.shared.vibeMode.collectAsState()

    val receivedPost by ShareService.pendingReceivedPost.collectAsState()
    val receivedPosts by ShareService.pendingReceivedPosts.collectAsState()
    val receivedTitle by ShareService.pendingReceivedTitle.collectAsState()
    val isAppForeground by RootDeepLinkState.isAppForeground.collectAsState()

    LaunchedEffect(shell.activeChannel) {
        // Strip videos already seen on other tabs (e.g. For You -> X) immediately upon switching channels (skips Pixiv/FANBOX)
        shell.feeds.modelFor(shell.activeChannel).purgeSeenUpcoming(keepThroughIndex = -1)
    }

    LaunchedEffect(shell.activeTab) {
        activity?.requestedOrientation = if (shell.activeTab == GoonedDockTab.HOME) {
            ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
        } else {
            ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
        }
    }

    LaunchedEffect(userData.algorithm.boostedTags, userData.algorithm.blockedTags) {
        kotlinx.coroutines.delay(350)
        for (m in shell.feeds.tasteRefreshTargets()) {
            if (m.items.value.isEmpty()) continue
            m.purgeSuppressedItems()
            m.refreshTailForUpdatedTaste(fetchFresh = m === shell.feeds.forYou && shell.activeChannel == HomeChannel.FOR_YOU)
        }
    }

    BackHandler(enabled = shell.hasAnyOverlayOrBack) { shell.handleBack() }

    LaunchedEffect(receivedPost) {
        receivedPost?.let { p ->
            shell.pushBack(shell.activeTab)
            shell.feeds.custom.switchSource(FeedSource.CustomList("Shared Drop"), initialItems = listOf(p))
            shell.slotPostIDs[HomeChannel.CUSTOM] = p.id
            shell.activeChannel = HomeChannel.CUSTOM
            shell.activeTab = GoonedDockTab.HOME
            ShareService.pendingReceivedPost.value = null
        }
    }

    LaunchedEffect(receivedPosts) {
        receivedPosts?.takeIf { it.isNotEmpty() }?.let { list ->
            shell.pushBack(shell.activeTab)
            shell.feeds.custom.switchSource(FeedSource.CustomList(receivedTitle ?: "Shared Collection"), initialItems = list)
            shell.slotPostIDs[HomeChannel.CUSTOM] = list.first().id
            shell.activeChannel = HomeChannel.CUSTOM
            shell.activeTab = GoonedDockTab.HOME
            ShareService.pendingReceivedPosts.value = null
            ShareService.pendingReceivedTitle.value = null
        }
    }

    Box(modifier = Modifier.fillMaxSize().background(Color.Black)) {
        // Attached invisible WebView host so Android Chromium runs XWebEngine unthrottled
        AndroidView(
            factory = { ctx2 ->
                FrameLayout(ctx2).apply {
                    XWebEngine.attachHost(this)
                }
            },
            modifier = Modifier.size(1.dp).alpha(0.01f)
        )

        MainShellFeedHost(
            shell = shell,
            isAppForeground = isAppForeground,
            scope = scope
        )

        if (shell.activeTab == GoonedDockTab.HOME && !shell.showArtReader && !shell.zenMode && !userData.settings.controlsCollapsed && !isLandscape && !shell.showR34GridMode && shell.creatorGridSource == null) {
            TopFeedHeader(
                activeChannel = shell.activeChannel,
                customTitle = shell.feeds.custom.source.value.displayTitle,
                isRule34Group = shell.isRule34Group,
                r34AiFilterMode = userData.r34AiFilterMode,
                showAnnouncement = shell.activeChannel == HomeChannel.FOR_YOU && !shell.hasAnyOverlayOrBack,
                onPopBack = { shell.popBack() },
                onOpenSourceSheet = { shell.showSourceSheet = true },
                onOpenR34Grid = { shell.showR34GridMode = true },
                onToggleZenMode = { shell.zenMode = !shell.zenMode },
                onOpenSearch = { shell.activeTab = GoonedDockTab.BROWSE },
                onOpenSettings = { shell.showSettingsModal = true },
                modifier = Modifier.align(Alignment.TopCenter)
            )
        }

        if (shell.showSourceSheet && !shell.showArtReader) {
            SourceFilterBottomSheet(
                activeChannel = shell.activeChannel,
                isXGroup = shell.isXGroup,
                isRedditGroup = shell.isRedditGroup,
                isRule34Group = shell.isRule34Group,
                isPixivGroup = shell.isPixivGroup,
                isOFGroup = shell.isOFGroup,
                isLongGroup = shell.isLongGroup,
                lastXChannel = shell.lastXChannel,
                lastRedditChannel = shell.lastRedditChannel,
                lastR34Channel = shell.lastR34Channel,
                lastPixivChannel = shell.lastPixivChannel,
                lastOFChannel = shell.lastOFChannel,
                lastLongChannel = shell.lastLongChannel,
                vibeMode = vibeMode,
                userData = userData,
                activeModel = shell.activeModel,
                onSelectFeed = { shell.selectFeed(it, scope) },
                onSelectXOrLogin = { shell.selectXOrLogin(it, scope) },
                onSelectRedditOrLogin = { shell.selectRedditOrLogin(it, scope) },
                onOpenR34Grid = { shell.showR34GridMode = true },
                onRefreshActive = { scope.launch { shell.activeModel.refresh() } },
                onRefreshForYouVibe = { shell.feeds.forYou.refreshTailForUpdatedTaste() },
                onConnectPixiv = {
                    shell.pendingFeedAfterLogin = shell.activeModel.source.value
                    shell.showPixivLogin = true
                },
                onOpenArtReader = { shell.showArtReader = true },
                onDismiss = { shell.showSourceSheet = false }
            )
        }

        MainShellSecondaryTab(
            shell = shell,
            userData = userData,
            scope = scope
        )

        if (shell.activeTab != GoonedDockTab.BROWSE && !shell.showArtReader && !shell.zenMode && !(shell.activeTab == GoonedDockTab.HOME && (userData.settings.controlsCollapsed || isLandscape))) {
            FloatingBottomDock(
                activeTab = shell.activeTab,
                tinted = tinted,
                onCollapseControls = { UserStore.shared.updateSettings { it.copy(controlsCollapsed = true) } },
                onSelectHome = {
                    if (shell.activeTab == GoonedDockTab.HOME) {
                        shell.selectFeed(FeedSource.ForYou, scope, forceReload = shell.activeChannel == HomeChannel.FOR_YOU)
                    } else {
                        shell.activeTab = GoonedDockTab.HOME
                    }
                },
                onSelectLikes = {
                    shell.activeTab = GoonedDockTab.LIKES
                    scope.launch { LicenseManager.checkAndPullIfRemoteChanged() }
                },
                onSelectBrowse = {
                    shell.activeTab = GoonedDockTab.BROWSE
                },
                onSelectProfile = {
                    shell.activeTab = GoonedDockTab.PROFILE
                    scope.launch { LicenseManager.checkAndPullIfRemoteChanged() }
                },
                modifier = Modifier.align(Alignment.BottomCenter)
            )
        }

        MainShellModalsAndOverlays(
            shell = shell,
            userData = userData,
            scope = scope
        )
    }
}

@Composable
private fun MainShellFeedHost(
    shell: MainShellState,
    isAppForeground: Boolean,
    scope: CoroutineScope
) {
    val primaryChannels = listOf(
        HomeChannel.FOLLOWING,
        HomeChannel.FOR_YOU,
        HomeChannel.X_FOR_YOU,
        HomeChannel.REDDIT_HOME,
        HomeChannel.RULE34,
        HomeChannel.PIXIV_FOR_YOU,
        HomeChannel.OF_FOR_YOU,
        HomeChannel.LONG_ALL,
        HomeChannel.LONG_EROME
    )
    Box(
        modifier = Modifier
            .fillMaxSize()
            .pointerInput(shell.activeChannel, shell.activeTab) {
                if (shell.activeTab == GoonedDockTab.HOME) {
                    var accumDx = 0f
                    detectHorizontalDragGestures(
                        onDragStart = { accumDx = 0f },
                        onHorizontalDrag = { _, dragAmount -> accumDx += dragAmount },
                        onDragEnd = {
                            val curPostId = shell.slotPostIDs[shell.activeChannel]
                            if (curPostId != null && MediaMetaRegistry.albumItems(curPostId).size > 1) {
                                accumDx = 0f
                                return@detectHorizontalDragGestures
                            }
                            if (shell.activeChannel == HomeChannel.CUSTOM && accumDx > 120f) {
                                shell.popBack()
                                accumDx = 0f
                                return@detectHorizontalDragGestures
                            }
                            val curBase = when {
                                shell.isXGroup -> HomeChannel.X_FOR_YOU
                                shell.isRedditGroup -> HomeChannel.REDDIT_HOME
                                shell.isRule34Group -> HomeChannel.RULE34
                                shell.isPixivGroup -> HomeChannel.PIXIV_FOR_YOU
                                shell.isOFGroup -> HomeChannel.OF_FOR_YOU
                                shell.isLongGroup -> HomeChannel.LONG_ALL
                                else -> shell.activeChannel
                            }
                            val curIdx = primaryChannels.indexOf(curBase)
                            if (curIdx >= 0 && kotlin.math.abs(accumDx) > 120f) {
                                val nextIdx = (curIdx + if (accumDx < 0) 1 else -1).coerceIn(0, primaryChannels.lastIndex)
                                if (nextIdx != curIdx) {
                                    when (primaryChannels[nextIdx]) {
                                        HomeChannel.FOLLOWING -> shell.selectFeed(FeedSource.Following, scope)
                                        HomeChannel.FOR_YOU -> shell.selectFeed(FeedSource.ForYou, scope)
                                        HomeChannel.X_FOR_YOU -> shell.selectXOrLogin(FeedSource.XForYou, scope)
                                        HomeChannel.REDDIT_HOME -> shell.selectRedditOrLogin(FeedSource.RedditHome, scope)
                                        HomeChannel.RULE34 -> shell.selectFeed(FeedSource.Rule34(""), scope)
                                        HomeChannel.PIXIV_FOR_YOU -> shell.selectFeed(FeedSource.PixivSub(PixivSubTab.FOR_YOU), scope)
                                        HomeChannel.OF_FOR_YOU -> shell.selectFeed(FeedSource.OFForYou, scope)
                                        HomeChannel.LONG_ALL -> shell.selectFeed(FeedSource.LongVideos(LongVideoSite.ALL), scope)
                                        HomeChannel.LONG_EROME -> shell.selectFeed(FeedSource.LongVideos(LongVideoSite.EROME), scope)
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
        key(shell.activeChannel) {
            val activeModel = shell.activeModel
            FeedView(
                model = activeModel,
                isVisible = isAppForeground && shell.activeTab == GoonedDockTab.HOME && !shell.showArtReader && !shell.showSettingsModal && !shell.showXLogin && !shell.showRedditLogin && !shell.showPixivLogin && !shell.showR34Key && !shell.showR34GridMode && shell.creatorGridSource == null,
                zenMode = shell.zenMode,
                onToggleZenMode = { shell.zenMode = !shell.zenMode },
                targetPostId = shell.slotPostIDs[shell.activeChannel],
                onCurrentPostChanged = { shell.slotPostIDs[shell.activeChannel] = it },
                onOpenCategories = { shell.activeTab = GoonedDockTab.BROWSE },
                onSelectSubreddit = { shell.selectFeed(FeedSource.Subreddit(it), scope) },
                onSelectUser = { u ->
                    when {
                        u.startsWith("erome:") -> shell.selectFeed(FeedSource.EromeUser(u.removePrefix("erome:")), scope)
                        u.startsWith("r34vmember:") -> {
                            val payload = u.removePrefix("r34vmember:")
                            val mid = payload.substringBefore("|")
                            val mname = payload.substringAfter("|", mid)
                            shell.selectFeed(FeedSource.Rule34VideoMember(mid, mname), scope)
                        }
                        else -> shell.selectFeed(FeedSource.User(u), scope)
                    }
                },
                onSelectXUser = { shell.selectXOrLogin(FeedSource.XUser(it), scope) },
                onSelectRule34Tag = { shell.selectFeed(FeedSource.Rule34(it), scope) },
                onSelectRule34VideoCreator = { slug -> shell.selectFeed(FeedSource.Rule34(tag = slug, subTab = Rule34SubTab.R34_VIDEO), scope) },
                onSelectOFCreator = { id, h -> shell.selectFeed(FeedSource.OFCreator(id, h, null), scope) },
                onSelectPixivUser = { uid, name -> shell.selectFeed(FeedSource.PixivUser(uid, name), scope) },
                onSelectFanboxCreator = { cid, name -> shell.selectFeed(FeedSource.FanboxCreator(cid, name), scope) },
                onConnectX = { shell.pendingFeedAfterLogin = if (activeModel.source.value.isXFeed) activeModel.source.value else FeedSource.XForYou; shell.showXLogin = true },
                onConnectReddit = { shell.pendingFeedAfterLogin = if (activeModel.source.value.isRedditPersonalFeed) activeModel.source.value else FeedSource.RedditHome; shell.showRedditLogin = true },
                onConnectPixiv = { shell.pendingFeedAfterLogin = if (activeModel.source.value.isPixivFeed) activeModel.source.value else FeedSource.PixivSub(PixivSubTab.FOR_YOU); shell.showPixivLogin = true }
            )
        }
    }
}

@Composable
private fun MainShellSecondaryTab(
    shell: MainShellState,
    userData: UserData,
    scope: CoroutineScope
) {
    when (shell.activeTab) {
        GoonedDockTab.LIKES -> GoonedLikesView(
            onOpenSettings = { shell.showSettingsModal = true },
            onStartStash = { shell.activeTab = GoonedDockTab.HOME },
            onPlayLikedPost = { post ->
                shell.pushBack(GoonedDockTab.LIKES)
                shell.feeds.custom.switchSource(FeedSource.CustomList("Liked"), initialItems = userData.liked)
                shell.slotPostIDs[HomeChannel.CUSTOM] = post.id
                shell.activeChannel = HomeChannel.CUSTOM
                shell.activeTab = GoonedDockTab.HOME
            },
            onPlayOfflinePost = { post ->
                shell.pushBack(GoonedDockTab.LIKES)
                shell.feeds.custom.switchSource(FeedSource.CustomList("Offline Vault"), initialItems = userData.downloaded)
                shell.slotPostIDs[HomeChannel.CUSTOM] = post.id
                shell.activeChannel = HomeChannel.CUSTOM
                shell.activeTab = GoonedDockTab.HOME
            }
        )
        GoonedDockTab.BROWSE -> {
            val defaultScope = when {
                shell.isOFGroup -> BrowseScope.ONLYFANS
                shell.isRule34Group -> BrowseScope.RULE34
                shell.isPixivGroup -> BrowseScope.PIXIV
                shell.isXGroup -> BrowseScope.X
                shell.isRedditGroup -> BrowseScope.REDDIT
                shell.activeChannel == HomeChannel.LONG_EROME -> BrowseScope.EROME
                shell.isLongGroup -> BrowseScope.LONG_VIDEOS
                else -> BrowseScope.ALL
            }
            GoonedBrowseOverlay(
                initialScope = defaultScope,
                onClose = { shell.activeTab = GoonedDockTab.HOME },
                onSelectFeed = { src ->
                    when {
                        src.isXFeed -> shell.selectXOrLogin(src, scope)
                        src.isRedditPersonalFeed -> shell.selectRedditOrLogin(src, scope)
                        else -> shell.selectFeed(src, scope)
                    }
                },
                onOpenPost = { post ->
                    shell.pushBack(GoonedDockTab.BROWSE)
                    shell.feeds.custom.switchSource(FeedSource.CustomList("Shared Drop"), initialItems = listOf(post))
                    shell.slotPostIDs[HomeChannel.CUSTOM] = post.id
                    shell.activeChannel = HomeChannel.CUSTOM
                    shell.activeTab = GoonedDockTab.HOME
                },
                onConnectX = { shell.pendingFeedAfterLogin = FeedSource.XForYou; shell.showXLogin = true },
                onSetupR34Key = { shell.showR34Key = true }
            )
        }
        GoonedDockTab.PROFILE -> GoonedFollowsView(
            onOpenSettings = { shell.showSettingsModal = true },
            onSelectFeed = { src ->
                when {
                    src.isXFeed -> shell.selectXOrLogin(src, scope)
                    src.isRedditPersonalFeed -> shell.selectRedditOrLogin(src, scope)
                    else -> shell.selectFeed(src, scope)
                }
            },
            onConnectX = { shell.pendingFeedAfterLogin = FeedSource.XForYou; shell.showXLogin = true }
        )
        else -> {}
    }
}

@Composable
private fun MainShellModalsAndOverlays(
    shell: MainShellState,
    userData: UserData,
    scope: CoroutineScope
) {
    if (shell.showR34GridMode) {
        val activeModel = shell.activeModel
        val subGridState = shell.r34GridStates.getOrPut(shell.activeChannel) {
            androidx.compose.foundation.lazy.grid.LazyGridState()
        }
        Box(modifier = Modifier.fillMaxSize().background(Color.Black)) {
            key(shell.activeChannel) {
                CreatorProfileGridView(
                    source = activeModel.source.value,
                    externalModel = activeModel,
                    initialPostId = shell.slotPostIDs[shell.activeChannel],
                    gridState = subGridState,
                    onClose = { shell.showR34GridMode = false },
                    onSelectPost = { post, loaded, cursor, more ->
                        if (activeModel.items.value.any { it.id == post.id }) {
                            shell.slotPostIDs[shell.activeChannel] = post.id
                        } else {
                            shell.pushBack(shell.activeTab)
                            shell.feeds.custom.switchSource(activeModel.source.value, loaded, cursor, more)
                            shell.activeChannel = HomeChannel.CUSTOM
                            shell.slotPostIDs[shell.activeChannel] = post.id
                        }
                        shell.showR34GridMode = false
                        shell.activeTab = GoonedDockTab.HOME
                    }
                )
            }
        }
    }

    if (shell.showArtReader) {
        ArtReaderApp(onExit = { shell.showArtReader = false })
    }

    shell.creatorGridSource?.let { gridSrc ->
        Box(modifier = Modifier.fillMaxSize().background(Color.Black)) {
            CreatorProfileGridView(
                source = gridSrc,
                onClose = { shell.creatorGridSource = null },
                onSelectPost = { post, loadedItems, cursor, canLoadMore ->
                    shell.pushBack(shell.activeTab, gridSrc)
                    shell.feeds.custom.switchSource(gridSrc, loadedItems, cursor, canLoadMore)
                    shell.slotPostIDs[HomeChannel.CUSTOM] = post.id
                    shell.activeChannel = HomeChannel.CUSTOM
                    shell.creatorGridSource = null
                    shell.activeTab = GoonedDockTab.HOME
                }
            )
        }
    }

    if (shell.activeTab == GoonedDockTab.HOME && shell.activeChannel == HomeChannel.FOR_YOU &&
        !shell.hasAnyOverlayOrBack && userData.algorithm.totalSignals == 0 && !userData.coldStartDismissed
    ) {
        ColdStartTastePickerSheet(onDone = {
            shell.feeds.forYou.refreshTailForUpdatedTaste(fetchFresh = true)
        })
    }

    if (shell.showSettingsModal) {
        GoonedSettingsModal(
            onDismiss = { shell.showSettingsModal = false },
            onConnectX = { shell.showSettingsModal = false; shell.pendingFeedAfterLogin = null; shell.showXLogin = true },
            onConnectReddit = { shell.showSettingsModal = false; shell.pendingFeedAfterLogin = null; shell.showRedditLogin = true },
            onConnectPixiv = { shell.showSettingsModal = false; shell.pendingFeedAfterLogin = null; shell.showPixivLogin = true },
            onSetupR34Key = { shell.showSettingsModal = false; shell.showR34Key = true }
        )
    }
    if (shell.showXLogin) {
        XLoginSheet(
            onConnected = {
                shell.showXLogin = false
                shell.selectFeed(shell.pendingFeedAfterLogin ?: FeedSource.XForYou, scope, forceReload = true)
                shell.pendingFeedAfterLogin = null
            },
            onDismiss = { shell.showXLogin = false }
        )
    }
    if (shell.showRedditLogin) {
        RedditLoginSheet(
            onSuccess = {
                shell.showRedditLogin = false
                shell.selectFeed(shell.pendingFeedAfterLogin ?: FeedSource.RedditHome, scope, forceReload = true)
                shell.pendingFeedAfterLogin = null
            },
            onDismiss = { shell.showRedditLogin = false }
        )
    }
    if (shell.showPixivLogin) {
        PixivLoginSheet(
            onConnected = {
                shell.showPixivLogin = false
                shell.selectFeed(shell.pendingFeedAfterLogin ?: FeedSource.PixivSub(PixivSubTab.FOR_YOU), scope, forceReload = true)
                shell.pendingFeedAfterLogin = null
            },
            onDismiss = { shell.showPixivLogin = false }
        )
    }
    if (shell.showR34Key) {
        Rule34KeySheet(onDismiss = { shell.showR34Key = false })
    }
}

@Composable
private fun FloatingBottomDock(
    activeTab: GoonedDockTab,
    tinted: Boolean,
    onCollapseControls: () -> Unit,
    onSelectHome: () -> Unit,
    onSelectLikes: () -> Unit,
    onSelectBrowse: () -> Unit,
    onSelectProfile: () -> Unit,
    modifier: Modifier = Modifier
) {
    Row(
        modifier = modifier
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
                            onCollapseControls()
                        }
                        accumDy = 0f
                    }
                )
            }
            .padding(horizontal = 12.dp),
        horizontalArrangement = Arrangement.SpaceEvenly,
        verticalAlignment = Alignment.CenterVertically
    ) {
        DockButton(Icons.Default.Home, Icons.Outlined.Home, activeTab == GoonedDockTab.HOME, onSelectHome)
        DockButton(Icons.Default.Favorite, Icons.Outlined.FavoriteBorder, activeTab == GoonedDockTab.LIKES, onSelectLikes)
        DockButton(Icons.Default.Explore, Icons.Outlined.Explore, activeTab == GoonedDockTab.BROWSE, onSelectBrowse)
        DockButton(Icons.Default.Person, Icons.Outlined.Person, activeTab == GoonedDockTab.PROFILE, onSelectProfile)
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
    val hasOF = userData.followedOFCreators.isNotEmpty()
    val hasPixiv = userData.pixivSession.isConnected
    val hasAnyPlatform = hasX || hasReddit || hasR34 || hasOF || hasPixiv
    if (!hasAnyPlatform) return

    val activeFilters = buildList {
        add(FollowingPlatformFilter.ALL)
        if (hasX) add(FollowingPlatformFilter.X)
        if (hasReddit) add(FollowingPlatformFilter.REDDIT)
        if (hasR34) add(FollowingPlatformFilter.RULE34)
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
                    FollowingPlatformFilter.ONLYFANS -> BrandLogoOnlyFans(20.dp, active = isAct)
                    FollowingPlatformFilter.PIXIV -> BrandLogoPixiv(20.dp, active = isAct, connected = userData.pixivSession.isConnected)
                }
            }
        }
    }
}

@Composable
private fun TopFeedHeader(
    activeChannel: HomeChannel,
    customTitle: String,
    isRule34Group: Boolean,
    r34AiFilterMode: String,
    showAnnouncement: Boolean,
    onPopBack: () -> Unit,
    onOpenSourceSheet: () -> Unit,
    onOpenR34Grid: () -> Unit,
    onToggleZenMode: () -> Unit,
    onOpenSearch: () -> Unit,
    onOpenSettings: () -> Unit,
    modifier: Modifier = Modifier
) {
    val headerTitle = when (activeChannel) {
        HomeChannel.FOLLOWING -> "Following"
        HomeChannel.FOR_YOU -> "For You"
        HomeChannel.X_FOR_YOU -> "𝕏 · For You"
        HomeChannel.X_FOLLOWING -> "𝕏 · Following"
        HomeChannel.X_BOOKMARKS -> "𝕏 · Bookmarks"
        HomeChannel.X_IMAGES -> "𝕏 · Images"
        HomeChannel.X_LIKES -> "𝕏 · Likes"
        HomeChannel.REDDIT_HOME -> "Reddit · Home"
        HomeChannel.REDDIT_POPULAR -> "Reddit · Following"
        HomeChannel.REDDIT_SAVED -> "Reddit · Saved"
        HomeChannel.REDDIT_UPVOTED -> "Reddit · Upvoted"
        HomeChannel.RULE34 -> "Rule34"
        HomeChannel.RULE34_R34VIDEO -> "R34Video"
        HomeChannel.RULE34_VIDEOS -> "Rule34 · Videos"
        HomeChannel.RULE34_ANIMATED -> "Rule34 · Animated"
        HomeChannel.RULE34_IMAGES -> "Rule34 · Images"
        HomeChannel.RULE34_SAVED -> "Rule34 · Saved"
        HomeChannel.PIXIV_FOR_YOU -> "Pixiv · For You"
        HomeChannel.PIXIV_FOLLOWING -> "Pixiv · Following"
        HomeChannel.PIXIV_RANKING -> "Pixiv · Ranking"
        HomeChannel.PIXIV_FANBOX -> "FANBOX"
        HomeChannel.PIXIV_BOOKMARKS -> "Pixiv · Bookmarks"
        HomeChannel.PIXIV_UGOIRA -> "Pixiv · Ugoira"
        HomeChannel.OF_FOR_YOU -> "OnlyFans"
        HomeChannel.OF_TRENDING -> "OF · Trending"
        HomeChannel.OF_LATEST -> "OF · Latest"
        HomeChannel.OF_DMS -> "OF · DMs"
        HomeChannel.LONG_ALL -> "Videos · All"
        HomeChannel.LONG_EPORNER -> "Eporner"
        HomeChannel.LONG_XVIDEOS -> "XVideos"
        HomeChannel.LONG_PORNHUB -> "Pornhub"
        HomeChannel.LONG_XHAMSTER -> "xHamster"
        HomeChannel.LONG_SPANKBANG -> "SpankBang"
        HomeChannel.LONG_EROME -> "Erome"
        HomeChannel.CUSTOM -> customTitle
    }
    Box(
        modifier = modifier
            .fillMaxWidth()
            .background(
                Brush.verticalGradient(
                    colors = listOf(Color.Black.copy(alpha = 0.62f), Color.Transparent)
                )
            )
            .statusBarsPadding()
    ) {
        Column(modifier = Modifier.fillMaxWidth()) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier
                    .fillMaxWidth()
                    .height(48.dp)
                    .padding(horizontal = 16.dp)
            ) {
                if (activeChannel == HomeChannel.CUSTOM) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(4.dp),
                        modifier = Modifier
                            .clickable { onPopBack() }
                            .padding(vertical = 6.dp)
                    ) {
                        Icon(Icons.AutoMirrored.Filled.KeyboardArrowLeft, contentDescription = "Back", tint = Theme.textPrimary, modifier = Modifier.size(22.dp))
                        Text(headerTitle, color = Theme.textPrimary, fontSize = 18.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                } else {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        modifier = Modifier
                            .clip(RoundedCornerShape(AppRadii.control))
                            .clickable { onOpenSourceSheet() }
                            .padding(horizontal = 4.dp, vertical = 6.dp)
                    ) {
                        Text(
                            text = headerTitle,
                            color = Theme.textPrimary,
                            fontSize = 19.sp,
                            fontWeight = FontWeight.SemiBold,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                        Icon(
                            imageVector = Icons.Default.KeyboardArrowDown,
                            contentDescription = "Switch Source & Filters",
                            tint = Theme.textSecondary,
                            modifier = Modifier.size(20.dp)
                        )
                        if (isRule34Group && r34AiFilterMode != "all") {
                            Box(
                                modifier = Modifier
                                    .size(6.dp)
                                    .clip(CircleShape)
                                    .background(Theme.success)
                            )
                        }
                    }
                }

                Spacer(Modifier.weight(1f))

                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(40.dp)
                        .clickable { onOpenR34Grid() }
                ) {
                    Icon(Icons.Default.GridView, contentDescription = "Multi-View Grid", tint = Theme.textPrimary, modifier = Modifier.size(21.dp))
                }
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(40.dp)
                        .clickable { onToggleZenMode() }
                ) {
                    Icon(Icons.Default.Fullscreen, contentDescription = "Fullscreen", tint = Theme.textPrimary, modifier = Modifier.size(22.dp))
                }
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(40.dp)
                        .clickable { onOpenSearch() }
                ) {
                    Icon(Icons.Default.Search, contentDescription = "Search", tint = Theme.textPrimary, modifier = Modifier.size(22.dp))
                }
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(40.dp)
                        .clickable { onOpenSettings() }
                ) {
                    Icon(Icons.Default.Tune, contentDescription = "Settings", tint = Theme.textPrimary, modifier = Modifier.size(21.dp))
                }
            }

            val remoteCfg by LicenseManager.remoteConfig.collectAsState()
            val dismissedAnnId by LicenseManager.dismissedAnnouncementId.collectAsState()
            val activeAnn = remember(remoteCfg, dismissedAnnId) { LicenseManager.activeAnnouncement }
            if (showAnnouncement && activeAnn != null) {
                Row(
                    modifier = Modifier
                        .padding(horizontal = 16.dp, vertical = 4.dp)
                        .fillMaxWidth()
                        .liquidGlassCard(AppRadii.control, tinted = false)
                        .padding(horizontal = 12.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Icon(Icons.Default.Campaign, contentDescription = null, tint = Theme.interactiveAccent, modifier = Modifier.size(16.dp))
                    Spacer(Modifier.width(8.dp))
                    Text(activeAnn.second, color = Theme.textPrimary, fontSize = 12.5.sp, maxLines = 2, modifier = Modifier.weight(1f))
                    Icon(
                        Icons.Default.Close,
                        contentDescription = "Dismiss",
                        tint = Theme.textSecondary,
                        modifier = Modifier.size(18.dp).clickable { LicenseManager.dismissAnnouncement(activeAnn.first) }
                    )
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun SourceFilterBottomSheet(
    activeChannel: HomeChannel,
    isXGroup: Boolean,
    isRedditGroup: Boolean,
    isRule34Group: Boolean,
    isPixivGroup: Boolean,
    isOFGroup: Boolean,
    isLongGroup: Boolean,
    lastXChannel: HomeChannel,
    lastRedditChannel: HomeChannel,
    lastR34Channel: HomeChannel,
    lastPixivChannel: HomeChannel,
    lastOFChannel: HomeChannel,
    lastLongChannel: HomeChannel,
    vibeMode: FeedVibeMode,
    userData: UserData,
    activeModel: FeedModel,
    onSelectFeed: (FeedSource) -> Unit,
    onSelectXOrLogin: (FeedSource) -> Unit,
    onSelectRedditOrLogin: (FeedSource) -> Unit,
    onOpenR34Grid: () -> Unit,
    onRefreshActive: () -> Unit,
    onRefreshForYouVibe: () -> Unit,
    onConnectPixiv: () -> Unit,
    onOpenArtReader: () -> Unit,
    onDismiss: () -> Unit
) {
    val subChannels: List<Triple<String, Boolean, () -> Unit>> = when {
        isXGroup -> listOf(
            Triple("For You", activeChannel == HomeChannel.X_FOR_YOU, { onSelectXOrLogin(FeedSource.XForYou) }),
            Triple("Following", activeChannel == HomeChannel.X_FOLLOWING, { onSelectXOrLogin(FeedSource.XFollowing) }),
            Triple("Bookmarks", activeChannel == HomeChannel.X_BOOKMARKS, { onSelectXOrLogin(FeedSource.XBookmarks) }),
            Triple("Images", activeChannel == HomeChannel.X_IMAGES, { onSelectXOrLogin(FeedSource.XImages) }),
            Triple("Likes", activeChannel == HomeChannel.X_LIKES, { onSelectXOrLogin(FeedSource.XLikes) })
        )
        isRedditGroup -> listOf(
            Triple("Home", activeChannel == HomeChannel.REDDIT_HOME, { onSelectRedditOrLogin(FeedSource.RedditHome) }),
            Triple("Following", activeChannel == HomeChannel.REDDIT_POPULAR, { onSelectRedditOrLogin(FeedSource.RedditPopular) }),
            Triple("Saved", activeChannel == HomeChannel.REDDIT_SAVED, { onSelectRedditOrLogin(FeedSource.RedditSaved) }),
            Triple("Upvoted", activeChannel == HomeChannel.REDDIT_UPVOTED, { onSelectRedditOrLogin(FeedSource.RedditUpvoted) })
        )
        isRule34Group -> listOf(
            Triple("All", activeChannel == HomeChannel.RULE34, { onSelectFeed(FeedSource.Rule34("", Rule34SubTab.ALL)) }),
            Triple("R34Video", activeChannel == HomeChannel.RULE34_R34VIDEO, { onSelectFeed(FeedSource.Rule34("", Rule34SubTab.R34_VIDEO)) }),
            Triple("Videos", activeChannel == HomeChannel.RULE34_VIDEOS, { onSelectFeed(FeedSource.Rule34("", Rule34SubTab.VIDEOS)) }),
            Triple("Animated", activeChannel == HomeChannel.RULE34_ANIMATED, { onSelectFeed(FeedSource.Rule34("", Rule34SubTab.ANIMATED)) }),
            Triple("Images", activeChannel == HomeChannel.RULE34_IMAGES, { onSelectFeed(FeedSource.Rule34("", Rule34SubTab.IMAGES)) }),
            Triple("Saved", activeChannel == HomeChannel.RULE34_SAVED, { onSelectFeed(FeedSource.Rule34("", Rule34SubTab.SAVED)) })
        )
        isPixivGroup -> listOf(
            Triple("For You", activeChannel == HomeChannel.PIXIV_FOR_YOU, { onSelectFeed(FeedSource.PixivSub(PixivSubTab.FOR_YOU)) }),
            Triple("Following", activeChannel == HomeChannel.PIXIV_FOLLOWING, { onSelectFeed(FeedSource.PixivSub(PixivSubTab.FOLLOWING)) }),
            Triple("Ranking", activeChannel == HomeChannel.PIXIV_RANKING, { onSelectFeed(FeedSource.PixivSub(PixivSubTab.RANKING)) }),
            Triple("FANBOX", activeChannel == HomeChannel.PIXIV_FANBOX, { onSelectFeed(FeedSource.PixivSub(PixivSubTab.FANBOX)) }),
            Triple("Bookmarks", activeChannel == HomeChannel.PIXIV_BOOKMARKS, { onSelectFeed(FeedSource.PixivSub(PixivSubTab.BOOKMARKS)) }),
            Triple("Ugoira", activeChannel == HomeChannel.PIXIV_UGOIRA, { onSelectFeed(FeedSource.PixivSub(PixivSubTab.UGOIRA)) })
        )
        isOFGroup -> listOf(
            Triple("For You", activeChannel == HomeChannel.OF_FOR_YOU, { onSelectFeed(FeedSource.OFForYou) }),
            Triple("Trending", activeChannel == HomeChannel.OF_TRENDING, { onSelectFeed(FeedSource.OFTrending) }),
            Triple("Latest", activeChannel == HomeChannel.OF_LATEST, { onSelectFeed(FeedSource.OFLatest) }),
            Triple("DMs", activeChannel == HomeChannel.OF_DMS, { onSelectFeed(FeedSource.OFDMs) })
        )
        isLongGroup -> listOf(
            Triple("All", activeChannel == HomeChannel.LONG_ALL, { onSelectFeed(FeedSource.LongVideos(LongVideoSite.ALL)) }),
            Triple("Eporner", activeChannel == HomeChannel.LONG_EPORNER, { onSelectFeed(FeedSource.LongVideos(LongVideoSite.EPORNER)) }),
            Triple("XVideos", activeChannel == HomeChannel.LONG_XVIDEOS, { onSelectFeed(FeedSource.LongVideos(LongVideoSite.XVIDEOS)) }),
            Triple("Pornhub", activeChannel == HomeChannel.LONG_PORNHUB, { onSelectFeed(FeedSource.LongVideos(LongVideoSite.PORNHUB)) }),
            Triple("xHamster", activeChannel == HomeChannel.LONG_XHAMSTER, { onSelectFeed(FeedSource.LongVideos(LongVideoSite.XHAMSTER)) }),
            Triple("SpankBang", activeChannel == HomeChannel.LONG_SPANKBANG, { onSelectFeed(FeedSource.LongVideos(LongVideoSite.SPANKBANG)) })
        )
        else -> emptyList()
    }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        containerColor = Theme.primarySurface,
        shape = RoundedCornerShape(topStart = AppRadii.sheet, topEnd = AppRadii.sheet),
        dragHandle = { BottomSheetDefaults.DragHandle(color = Theme.textMuted) }
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .navigationBarsPadding()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 20.dp)
                .padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp)
        ) {
            Text("Sources", color = Theme.textSecondary, fontSize = 12.sp, fontWeight = FontWeight.SemiBold)

            val sourcesList = listOf(
                Triple("For You", activeChannel == HomeChannel.FOR_YOU, { onSelectFeed(FeedSource.ForYou); onDismiss() }),
                Triple("Following", activeChannel == HomeChannel.FOLLOWING, { onSelectFeed(FeedSource.Following); onDismiss() }),
                Triple("Rule34", isRule34Group, {
                    val subTab = when (lastR34Channel) {
                        HomeChannel.RULE34_R34VIDEO -> Rule34SubTab.R34_VIDEO
                        HomeChannel.RULE34_VIDEOS -> Rule34SubTab.VIDEOS
                        HomeChannel.RULE34_ANIMATED -> Rule34SubTab.ANIMATED
                        HomeChannel.RULE34_IMAGES -> Rule34SubTab.IMAGES
                        HomeChannel.RULE34_SAVED -> Rule34SubTab.SAVED
                        else -> Rule34SubTab.ALL
                    }
                    onSelectFeed(FeedSource.Rule34("", subTab)); onDismiss()
                }),
                Triple("Pixiv / FB", isPixivGroup, {
                    val subTab = when (lastPixivChannel) {
                        HomeChannel.PIXIV_FOLLOWING -> PixivSubTab.FOLLOWING
                        HomeChannel.PIXIV_RANKING -> PixivSubTab.RANKING
                        HomeChannel.PIXIV_FANBOX -> PixivSubTab.FANBOX
                        HomeChannel.PIXIV_BOOKMARKS -> PixivSubTab.BOOKMARKS
                        HomeChannel.PIXIV_UGOIRA -> PixivSubTab.UGOIRA
                        else -> PixivSubTab.FOR_YOU
                    }
                    onSelectFeed(FeedSource.PixivSub(subTab)); onDismiss()
                }),
                Triple("Videos", isLongGroup, {
                    val site = when (lastLongChannel) {
                        HomeChannel.LONG_EPORNER -> LongVideoSite.EPORNER
                        HomeChannel.LONG_XVIDEOS -> LongVideoSite.XVIDEOS
                        HomeChannel.LONG_PORNHUB -> LongVideoSite.PORNHUB
                        HomeChannel.LONG_XHAMSTER -> LongVideoSite.XHAMSTER
                        HomeChannel.LONG_SPANKBANG -> LongVideoSite.SPANKBANG
                        else -> LongVideoSite.ALL
                    }
                    onSelectFeed(FeedSource.LongVideos(site)); onDismiss()
                }),
                Triple("Erome", activeChannel == HomeChannel.LONG_EROME, { onSelectFeed(FeedSource.LongVideos(LongVideoSite.EROME)); onDismiss() }),
                Triple("𝕏", isXGroup, {
                    val target = when (lastXChannel) {
                        HomeChannel.X_FOLLOWING -> FeedSource.XFollowing
                        HomeChannel.X_BOOKMARKS -> FeedSource.XBookmarks
                        HomeChannel.X_LIKES -> FeedSource.XLikes
                        HomeChannel.X_IMAGES -> FeedSource.XImages
                        else -> FeedSource.XForYou
                    }
                    onSelectXOrLogin(target); onDismiss()
                }),
                Triple("Reddit", isRedditGroup, {
                    val target = when (lastRedditChannel) {
                        HomeChannel.REDDIT_POPULAR -> FeedSource.RedditPopular
                        HomeChannel.REDDIT_SAVED -> FeedSource.RedditSaved
                        HomeChannel.REDDIT_UPVOTED -> FeedSource.RedditUpvoted
                        else -> FeedSource.RedditHome
                    }
                    onSelectRedditOrLogin(target); onDismiss()
                }),
                Triple("OnlyFans", isOFGroup, {
                    val target = when (lastOFChannel) {
                        HomeChannel.OF_TRENDING -> FeedSource.OFTrending
                        HomeChannel.OF_LATEST -> FeedSource.OFLatest
                        HomeChannel.OF_DMS -> FeedSource.OFDMs
                        else -> FeedSource.OFForYou
                    }
                    onSelectFeed(target); onDismiss()
                })
            )

            sourcesList.chunked(3).forEach { rowItems ->
                Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    rowItems.forEach { (label, active, onClick) ->
                        Box(
                            contentAlignment = Alignment.Center,
                            modifier = Modifier
                                .weight(1f)
                                .height(44.dp)
                                .clip(RoundedCornerShape(AppRadii.control))
                                .background(if (active) Theme.interactiveAccent.copy(alpha = 0.22f) else Theme.elevatedSurface)
                                .border(0.5.dp, if (active) Theme.interactiveAccent else Theme.borderSubtle, RoundedCornerShape(AppRadii.control))
                                .clickable { onClick() }
                        ) {
                            Text(
                                text = label,
                                color = if (active) Theme.interactiveAccent else Theme.textPrimary,
                                fontSize = 13.5.sp,
                                fontWeight = if (active) FontWeight.SemiBold else FontWeight.Medium,
                                maxLines = 1
                            )
                        }
                    }
                }
            }

            // Full-width Art / Doujinshi Reader Entry Pill matching channel buttons
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.Center,
                modifier = Modifier
                    .fillMaxWidth()
                    .height(44.dp)
                    .clip(RoundedCornerShape(AppRadii.control))
                    .background(Color.White.copy(alpha = 0.06f))
                    .border(0.5.dp, Theme.borderSubtle, RoundedCornerShape(AppRadii.control))
                    .clickable {
                        onDismiss()
                        onOpenArtReader()
                    }
            ) {
                Icon(
                    imageVector = Icons.Default.MenuBook,
                    contentDescription = null,
                    tint = Theme.textPrimary,
                    modifier = Modifier.size(18.dp)
                )
                Spacer(Modifier.width(8.dp))
                Text(
                    text = "Art / Doujinshi",
                    color = Theme.textPrimary,
                    fontSize = 13.5.sp,
                    fontWeight = FontWeight.Medium
                )
            }

            if (subChannels.isNotEmpty()) {
                HorizontalDivider(color = Theme.separator, thickness = 0.5.dp)
                Text("Section", color = Theme.textSecondary, fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                Row(
                    modifier = Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    subChannels.forEach { (lbl, isAct, act) ->
                        Box(
                            modifier = Modifier
                                .clip(RoundedCornerShape(AppRadii.control))
                                .background(if (isAct) Theme.textPrimary else Theme.elevatedSurface)
                                .clickable { act(); onDismiss() }
                                .padding(horizontal = 14.dp, vertical = 9.dp)
                        ) {
                            Text(
                                lbl,
                                color = if (isAct) Color.Black else Theme.textPrimary,
                                fontSize = 13.sp,
                                fontWeight = FontWeight.Medium
                            )
                        }
                    }
                }
            }

            val remoteFlags by LicenseManager.remoteSettingFlags.collectAsState()
            if (activeChannel == HomeChannel.FOR_YOU && remoteFlags["feed_vibe"] == true) {
                HorizontalDivider(color = Theme.separator, thickness = 0.5.dp)
                Text("Feed Vibe", color = Theme.textSecondary, fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                Row(
                    modifier = Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    FeedVibeMode.entries.forEach { mode ->
                        val isAct = vibeMode == mode
                        Box(
                            modifier = Modifier
                                .clip(RoundedCornerShape(AppRadii.control))
                                .background(if (isAct) Theme.interactiveAccent.copy(alpha = 0.24f) else Theme.elevatedSurface)
                                .clickable {
                                    SmartTasteEngine.shared.setVibeMode(mode)
                                    onRefreshForYouVibe()
                                    onDismiss()
                                }
                                .padding(horizontal = 12.dp, vertical = 8.dp)
                        ) {
                            Text(mode.shortLabel, color = if (isAct) Theme.interactiveAccent else Theme.textPrimary, fontSize = 13.sp, fontWeight = FontWeight.Medium)
                        }
                    }
                }
            }

            if (isRule34Group) {
                HorizontalDivider(color = Theme.separator, thickness = 0.5.dp)
                val aiMode = userData.r34AiFilterMode
                val aiLbl = when (aiMode) { "hide" -> "AI: Hidden"; "only" -> "AI: Only"; else -> "AI: All" }
                Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Box(
                        contentAlignment = Alignment.Center,
                        modifier = Modifier
                            .weight(1f)
                            .height(42.dp)
                            .clip(RoundedCornerShape(AppRadii.control))
                            .background(Theme.elevatedSurface)
                            .clickable { onDismiss(); onOpenR34Grid() }
                    ) {
                        Text("Grid & Tag Search", color = Theme.textPrimary, fontSize = 13.sp, fontWeight = FontWeight.Medium)
                    }
                    Box(
                        contentAlignment = Alignment.Center,
                        modifier = Modifier
                            .weight(1f)
                            .height(42.dp)
                            .clip(RoundedCornerShape(AppRadii.control))
                            .background(if (aiMode == "hide") Theme.success.copy(alpha = 0.18f) else Theme.elevatedSurface)
                            .clickable {
                                val next = when (aiMode) { "hide" -> "all"; "all" -> "only"; else -> "hide" }
                                UserStore.shared.setR34AiFilterMode(next)
                                onRefreshActive()
                            }
                    ) {
                        Text(aiLbl, color = if (aiMode == "hide") Theme.success else Theme.textPrimary, fontSize = 13.sp, fontWeight = FontWeight.Medium)
                    }
                }
            }

            if (isPixivGroup && !userData.pixivSession.isConnected) {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(44.dp)
                        .clip(RoundedCornerShape(AppRadii.control))
                        .background(Theme.interactiveAccent)
                        .clickable {
                            onDismiss()
                            onConnectPixiv()
                        }
                ) {
                    Text("Connect Pixiv & FANBOX", color = Color.White, fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
                }
            }

            HorizontalDivider(color = Theme.separator, thickness = 0.5.dp)
            Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                val curSort = activeModel.sort.collectAsState().value
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .weight(1f)
                        .height(40.dp)
                        .clip(RoundedCornerShape(AppRadii.control))
                        .background(Theme.elevatedSurface)
                        .clickable {
                            val next = when (curSort) {
                                FeedSort.HOT -> FeedSort.NEW
                                FeedSort.NEW -> FeedSort.TOP
                                FeedSort.TOP -> FeedSort.HOT
                            }
                            activeModel.setSort(next)
                        }
                ) {
                    Text("Sort: ${curSort.label}", color = Theme.textPrimary, fontSize = 12.5.sp, fontWeight = FontWeight.Medium)
                }
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .weight(1f)
                        .height(40.dp)
                        .clip(RoundedCornerShape(AppRadii.control))
                        .background(if (userData.settings.autoScroll) Theme.interactiveAccent.copy(alpha = 0.22f) else Theme.elevatedSurface)
                        .clickable { UserStore.shared.updateSettings { it.copy(autoScroll = !it.autoScroll) } }
                ) {
                    Text(if (userData.settings.autoScroll) "Auto: On" else "Auto: Off", color = if (userData.settings.autoScroll) Theme.interactiveAccent else Theme.textPrimary, fontSize = 12.5.sp, fontWeight = FontWeight.Medium)
                }
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .weight(1f)
                        .height(40.dp)
                        .clip(RoundedCornerShape(AppRadii.control))
                        .background(Theme.elevatedSurface)
                        .clickable {
                            onDismiss()
                            activeModel.shuffleItems()
                        }
                ) {
                    Text("Shuffle", color = Theme.textPrimary, fontSize = 12.5.sp, fontWeight = FontWeight.Medium)
                }
            }
        }
    }
}
