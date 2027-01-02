package com.bella.tinytiny

import android.app.Activity
import android.content.Intent
import android.content.pm.ActivityInfo
import android.content.res.Configuration
import android.graphics.Bitmap
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.view.TextureView
import android.view.ViewGroup
import android.webkit.CookieManager
import androidx.annotation.OptIn
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.detectDragGesturesAfterLongPress
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.waitForUpOrCancellation
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.VerticalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowLeft
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.automirrored.filled.VolumeOff
import androidx.compose.material.icons.automirrored.filled.VolumeUp
import androidx.compose.material.icons.filled.*
import androidx.compose.material.icons.outlined.FavoriteBorder
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.blur
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shadow
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.VideoSize
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.cache.CacheDataSource
import androidx.media3.datasource.cache.CacheKeyFactory
import androidx.media3.datasource.okhttp.OkHttpDataSource
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.ui.AspectRatioFrameLayout
import coil.compose.AsyncImage
import coil.request.ImageRequest
import coil.size.Precision
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.net.URLEncoder

@OptIn(ExperimentalFoundationApi::class)
@Composable
fun FeedView(
    model: FeedModel,
    isVisible: Boolean,
    zenMode: Boolean = false,
    onToggleZenMode: () -> Unit = {},
    targetPostId: String? = null,
    onCurrentPostChanged: (String?) -> Unit = {},
    onOpenCategories: () -> Unit,
    onSelectSubreddit: (String) -> Unit,
    onSelectUser: (String) -> Unit,
    onSelectXUser: (String) -> Unit,
    onSelectRule34Tag: (String) -> Unit,
    onSelectRule34VideoCreator: (String) -> Unit = {},
    onSelectOFCreator: (String, String) -> Unit,
    onSelectPixivUser: (String, String?) -> Unit = { _, _ -> },
    onSelectFanboxCreator: (String, String?) -> Unit = { _, _ -> },
    onConnectX: () -> Unit,
    onConnectReddit: () -> Unit = {},
    onConnectPixiv: () -> Unit = {}
) {
    val items by model.items.collectAsState()
    val isLoading by model.isLoading.collectAsState()
    val sort by model.sort.collectAsState()
    val src by model.source.collectAsState()
    val userData by UserStore.shared.data.collectAsState()
    val scope = rememberCoroutineScope()
    val haptic = LocalHapticFeedback.current

    var shareTarget by remember { mutableStateOf<Gif?>(null) }
    var dislikeSheetTarget by remember { mutableStateOf<Pair<Gif, Int>?>(null) }
    var dislikeToastMsg by remember { mutableStateOf<String?>(null) }
    var dislikeToastTag by remember { mutableStateOf<String?>(null) }
    var dislikeToastJob by remember { mutableStateOf<Job?>(null) }
    var isCurrentCellPausedOrSheetOpen by remember { mutableStateOf(false) }

    LaunchedEffect(src, items.isEmpty()) {
        if (items.isEmpty() && model.canLoadMore && !isLoading) {
            model.loadMore()
        }
    }

    if (items.isEmpty()) {
        FeedStateView(
            model = model,
            onOpenCategories = onOpenCategories,
            onConnectX = onConnectX,
            onConnectReddit = onConnectReddit,
            onConnectPixiv = onConnectPixiv
        )
        return
    }

    val showEndPage = !model.canLoadMore && !isLoading && !src.isList
    val totalPages = items.size + if (showEndPage) 1 else 0
    val initialPage = remember(src) {
        if (targetPostId != null) items.indexOfFirst { it.id == targetPostId }.coerceAtLeast(0) else 0
    }
    val pagerState = rememberPagerState(initialPage = initialPage.coerceAtMost((totalPages - 1).coerceAtLeast(0)), pageCount = { totalPages })
    var lastReportedPostId by remember(src) { mutableStateOf<String?>(null) }
    var activePostRef by remember(src) { mutableStateOf<Gif?>(null) }
    var activeWatchMs by remember(src) { mutableLongStateOf(0L) }
    var activeSegmentStartMs by remember(src) { mutableLongStateOf(0L) }
    var prevSettledPage by remember(src) { mutableIntStateOf(-1) }
    val autoScrollSnapshot = rememberUpdatedState(userData.settings.autoScroll)

    // A1 + v3: Pause dwell timer whenever backgrounded, paused, or sheet/dialog is open; persist instant-start snapshot on background
    val isDwellRunning = isVisible && shareTarget == null && dislikeSheetTarget == null && !isCurrentCellPausedOrSheetOpen
    LaunchedEffect(isDwellRunning) {
        AlgoV3Engine.shared.dwellTracker.onVisibilityChanged(isDwellRunning)
        if (!isVisible) model.saveInstantStartSnapshot()
        val now = System.currentTimeMillis()
        if (isDwellRunning) {
            if (activePostRef != null && activeSegmentStartMs == 0L) {
                activeSegmentStartMs = now
            }
        } else {
            if (activeSegmentStartMs > 0L) {
                activeWatchMs += (now - activeSegmentStartMs).coerceAtLeast(0L)
                activeSegmentStartMs = 0L
            }
        }
    }

    LaunchedEffect(targetPostId) {
        if (targetPostId != null && targetPostId != lastReportedPostId) {
            val idx = model.items.value.indexOfFirst { it.id == targetPostId }
            if (idx >= 0 && idx != pagerState.currentPage) {
                pagerState.scrollToPage(idx)
            }
        }
    }

    val latestItems = rememberUpdatedState(items)
    LaunchedEffect(pagerState, src) {
        snapshotFlow { pagerState.settledPage to latestItems.value.getOrNull(pagerState.settledPage)?.id }.collect { (page, id) ->
            if (id == activePostRef?.id) return@collect
            val now = System.currentTimeMillis()
            val isSwipeBack = prevSettledPage >= 0 && page < prevSettledPage
            prevSettledPage = page
            // Record stall-corrected dwell (v3) or legacy dwell for the post we just scrolled away from
            activePostRef?.let { prevGif ->
                if (AlgoV3Engine.shared.isEnabled) {
                    AlgoV3Engine.shared.dwellTracker.onPostDeparted(prevGif, isAutoScroll = autoScrollSnapshot.value)
                } else {
                    val seg = if (activeSegmentStartMs > 0L) (now - activeSegmentStartMs).coerceAtLeast(0L) else 0L
                    val totalSec = (activeWatchMs + seg) / 1000.0
                    if (totalSec > 0.25) {
                        UserStore.shared.recordDwellSignal(prevGif, totalSec, isAutoScroll = autoScrollSnapshot.value)
                    }
                }
            }
            activeWatchMs = 0L
            val current = model.items.value.getOrNull(page)
            if (current != null) {
                activePostRef = current
                activeSegmentStartMs = if (isDwellRunning) now else 0L
                AlgoV3Engine.shared.dwellTracker.onPostAppeared(current, isImage = current.isImage, isSwipeBack = isSwipeBack)
                lastReportedPostId = current.id
                onCurrentPostChanged(current.id)
                UserStore.shared.markSeen(current)
                val key = src.swipeKey
                UserStore.shared.recordSwipe(key.first, key.second, src.displayTitle, current.id)
                model.onItemAppear(current)
            } else {
                activePostRef = null
                activeSegmentStartMs = 0L
            }
        }
    }

    fun showToast(msg: String, tag: String? = null) {
        dislikeToastJob?.cancel()
        dislikeToastMsg = msg
        dislikeToastTag = tag
        dislikeToastJob = scope.launch {
            delay(3600)
            dislikeToastMsg = null
            dislikeToastTag = null
        }
    }

    fun handleDislike(targetGif: Gif, pageIdx: Int) {
        val outcome = UserStore.shared.dislike(targetGif)
        model.removeDisliked(targetGif, purgeUpcomingOF = outcome.newlyHiddenGenders.isNotEmpty())
        if (outcome.newlyHiddenGenders.isNotEmpty()) {
            showToast("Blocked ${outcome.newlyHiddenGenders.joinToString(", ")} from feeds")
        } else if (outcome.autoSuppressedTag != null) {
            showToast("Hidden #${outcome.autoSuppressedTag} from discovery")
        } else {
            showToast("Not interested · Tuning feed down", outcome.primaryTag)
        }
        if (targetGif.isOnlyFansPost) {
            scope.launch {
                val creator = OnlyFansAPI.lookupCreator(targetGif.onlyFansCreatorId, targetGif.author)
                if (creator != null) {
                    val hidden = SmartTasteEngine.shared.applyCreatorDislikeResolution(creator)
                    if (hidden.isNotEmpty()) {
                        model.purgeSuppressedItems(afterCurrentID = targetGif.id, purgeUpcomingOF = true)
                        showToast("Blocked ${hidden.joinToString(", ")} from feeds")
                    }
                }
            }
        }
        if (model.items.value.size - pageIdx < 10 && model.canLoadMore) {
            scope.launch { model.loadMore() }
        }
    }

    Box(modifier = Modifier.fillMaxSize().background(Color.Black)) {
        VerticalPager(
            state = pagerState,
            key = { items.getOrNull(it)?.id ?: "end_of_feed" },
            beyondViewportPageCount = 1,
            modifier = Modifier.fillMaxSize()
        ) { pageIdx ->
            if (pageIdx >= items.size) {
                FeedStateView(
                    model = model,
                    isEndOfFeed = true,
                    onOpenCategories = onOpenCategories,
                    onConnectX = onConnectX,
                    onConnectReddit = onConnectReddit,
                    onConnectPixiv = onConnectPixiv
                )
            } else {
                val gif = items[pageIdx]
                val nextItems = remember(items, pageIdx) { items.subList(pageIdx + 1, minOf(items.size, pageIdx + 3)) }
                val isCurrentPage = pagerState.currentPage == pageIdx
                val isActive = isVisible && isCurrentPage && shareTarget == null && dislikeSheetTarget == null
                GoonedReelCell(
                    gif = gif,
                    nextItems = nextItems,
                    isActive = isActive,
                    isCurrentPage = isCurrentPage,
                    zenMode = zenMode,
                    onToggleZenMode = onToggleZenMode,
                    sort = sort,
                    tinted = userData.settings.tintedGlass,
                    onPausedOrSheetChanged = { paused -> if (isCurrentPage) isCurrentCellPausedOrSheetOpen = paused },
                    onSelectSort = { model.setSort(it) },
                    onShuffle = {
                        model.shuffleItems()
                        scope.launch { pagerState.scrollToPage(0) }
                    },
                    onOpenCategories = onOpenCategories,
                    onSelectSubreddit = { sub -> UserStore.shared.recordProfileVisitSignal(gif); onSelectSubreddit(sub) },
                    onSelectUser = { u -> UserStore.shared.recordProfileVisitSignal(gif); onSelectUser(u) },
                    onSelectXUser = { u -> UserStore.shared.recordProfileVisitSignal(gif); onSelectXUser(u) },
                    onSelectRule34Tag = onSelectRule34Tag,
                    onSelectRule34VideoCreator = onSelectRule34VideoCreator,
                    onSelectOFCreator = { id, h -> UserStore.shared.recordProfileVisitSignal(gif); onSelectOFCreator(id, h) },
                    onSelectPixivUser = { uid, name -> UserStore.shared.recordProfileVisitSignal(gif); onSelectPixivUser(uid, name) },
                    onSelectFanboxCreator = { cid, name -> UserStore.shared.recordProfileVisitSignal(gif); onSelectFanboxCreator(cid, name) },
                    onMoreLikeThis = {
                        SmartTasteEngine.shared.boostMoreLikeThis(gif, UserStore.shared.categories.value)
                        model.refreshTailForUpdatedTaste(currentID = gif.id, fetchFresh = true)
                        showToast("More like this · Tuning upcoming feed")
                    },
                    onDislike = {
                        handleDislike(gif, pageIdx)
                    },
                    onOpenTuneFeed = {
                        dislikeSheetTarget = gif to pageIdx
                    },
                    onShare = {
                        UserStore.shared.recordShareSignal(gif)
                        shareTarget = gif
                    },
                    onAutoScrollNext = {
                        val next = pageIdx + 1
                        if (next < items.size) {
                            scope.launch { pagerState.animateScrollToPage(next) }
                        }
                    }
                )
            }
        }

        // Animated Top Dislike Toast with quick "Hide #tag" button (exact iOS parity)
        AnimatedVisibility(
            visible = dislikeToastMsg != null,
            enter = fadeIn(),
            exit = fadeOut(),
            modifier = Modifier
                .align(Alignment.TopCenter)
                .statusBarsPadding()
                .padding(top = 98.dp, start = 16.dp, end = 16.dp)
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
                modifier = Modifier
                    .liquidGlassCapsule(tinted = true)
                    .padding(horizontal = 14.dp, vertical = 9.dp)
            ) {
                Text(
                    text = dislikeToastMsg ?: "",
                    color = Color.White,
                    fontSize = 12.sp,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f, fill = false)
                )
                dislikeToastTag?.let { tag ->
                    Box(
                        modifier = Modifier
                            .liquidGlassCapsule(tinted = false, active = true)
                            .clickable {
                                UserStore.shared.addBlockedTags(tag)
                                model.purgeSuppressedItems()
                                showToast("Blocked #$tag")
                            }
                            .padding(horizontal = 10.dp, vertical = 4.dp)
                    ) {
                        Text("Hide #$tag", color = Color.White, fontSize = 11.sp, fontWeight = FontWeight.Bold)
                    }
                }
            }
        }
    }

    shareTarget?.let { target ->
        ShareItemSheet(gif = target, onDismiss = { shareTarget = null })
    }

    // U1: Granular "More Like This" & "Not Interested" Sheet
    dislikeSheetTarget?.let { (targetGif, pageIdx) ->
        GranularFeedbackSheet(
            gif = targetGif,
            tinted = userData.settings.tintedGlass,
            onMoreLikeThis = {
                dislikeSheetTarget = null
                SmartTasteEngine.shared.boostMoreLikeThis(targetGif, UserStore.shared.categories.value)
                model.refreshTailForUpdatedTaste(currentID = targetGif.id, fetchFresh = true)
                showToast("More like this · Tuning upcoming feed")
            },
            onLessTag = { tag ->
                dislikeSheetTarget = null
                SmartTasteEngine.shared.lessTag(tag)
                model.refreshTailForUpdatedTaste(currentID = targetGif.id)
                showToast("Showing less #$tag", tag)
            },
            onHideCreator = {
                dislikeSheetTarget = null
                SmartTasteEngine.shared.muteCreatorOnly(targetGif)
                model.removeDisliked(targetGif)
                showToast("Hidden creator ${targetGif.author ?: ""}")
            },
            onFullDislike = {
                dislikeSheetTarget = null
                handleDislike(targetGif, pageIdx)
            },
            onJustSkip = {
                dislikeSheetTarget = null
                val next = pageIdx + 1
                if (next < items.size) {
                    scope.launch { pagerState.animateScrollToPage(next) }
                }
            },
            onDismiss = { dislikeSheetTarget = null }
        )
    }
}

private class ReelCellState(gif: Gif, hd: Boolean) {
    var userPaused by mutableStateOf(false)
    var showHeart by mutableStateOf(false)
    var skipIndicator by mutableStateOf<Int?>(null)
    var isHolding by mutableStateOf(false)
    var speedLocked2x by mutableStateOf(false)
    var isScrubbing by mutableStateOf(false)
    var scrubStartSec by mutableDoubleStateOf(0.0)
    var scrubTargetSec by mutableDoubleStateOf(0.0)
    var scrubDurationSec by mutableDoubleStateOf(1.0)
    var scrubPreview by mutableStateOf<Bitmap?>(null)
    var showMoreSheet by mutableStateOf(false)

    var albumItems by mutableStateOf(MediaMetaRegistry.albumItems(gif.id))
    var albumIndex by mutableIntStateOf(0)
    var resolvedUrls by mutableStateOf(gif.allVideoURLs(hd))
    var resolvingLongVideo by mutableStateOf(false)
    var forceRefreshResolve by mutableStateOf(false)
    var urlIndex by mutableIntStateOf(0)
    var useReferer by mutableStateOf(true)
    var retryToken by mutableIntStateOf(0)
    var triedFaststartFallback by mutableStateOf(false)
    var slideFallbacks by mutableStateOf<List<String>>(emptyList())
    var isBuffering by mutableStateOf(false)
    var isFirstFrameRendered by mutableStateOf(false)
    var playbackFailed by mutableStateOf(false)
    var localFitOverride by mutableStateOf<Boolean?>(null)
    var loadOriginalHd by mutableStateOf(false)

    fun setAlbumSlide(nextIdx: Int) {
        if (nextIdx == albumIndex) return
        albumIndex = nextIdx
        forceRefreshResolve = false
        urlIndex = 0
        useReferer = true
        retryToken = 0
        triedFaststartFallback = false
        slideFallbacks = emptyList()
        isBuffering = false
        isFirstFrameRendered = false
        playbackFailed = false
    }

    fun resetForRetry(gif: Gif) {
        playbackFailed = false
        if (gif.isLongVideoPost || gif.isRule34VideoPost) {
            resolvedUrls = emptyList()
            forceRefreshResolve = true
        }
        slideFallbacks = emptyList()
        triedFaststartFallback = false
        urlIndex = 0
        useReferer = true
        isFirstFrameRendered = false
        retryToken += 1
    }

    fun advanceOrFail(gif: Gif, activeVideoUrl: String?, activeCandidates: List<String>) {
        val isVpsUrl = activeVideoUrl != null && activeVideoUrl.startsWith(LicenseManager.DEFAULT_SERVER_URL)
        if (useReferer && activeVideoUrl != null && !activeVideoUrl.startsWith("file://") && !isVpsUrl) {
            useReferer = false
        } else if (urlIndex + 1 < activeCandidates.size) {
            urlIndex += 1
            useReferer = true
        } else if (!triedFaststartFallback) {
            val fsCandidate = activeCandidates
                .map { Gif.unwrapProxyUrl(it) }
                .firstOrNull { isFaststartFallbackCandidate(it, gif) }
            if (fsCandidate != null) {
                val fsUrl = "${LicenseManager.DEFAULT_SERVER_URL}/v1/media/faststart?url=${URLEncoder.encode(fsCandidate, "UTF-8")}"
                triedFaststartFallback = true
                if (!activeCandidates.contains(fsUrl)) {
                    slideFallbacks = slideFallbacks + fsUrl
                    urlIndex = activeCandidates.size
                    useReferer = true
                } else {
                    playbackFailed = true
                }
            } else {
                playbackFailed = true
            }
        } else {
            playbackFailed = true
        }
    }
}

@OptIn(ExperimentalFoundationApi::class, UnstableApi::class)
@Composable
fun GoonedReelCell(
    gif: Gif,
    nextItems: List<Gif> = emptyList(),
    isActive: Boolean,
    isCurrentPage: Boolean = isActive,
    zenMode: Boolean = false,
    onToggleZenMode: () -> Unit = {},
    sort: FeedSort,
    tinted: Boolean,
    onPausedOrSheetChanged: (Boolean) -> Unit = {},
    onSelectSort: (FeedSort) -> Unit,
    onShuffle: () -> Unit,
    onOpenCategories: () -> Unit,
    onSelectSubreddit: (String) -> Unit,
    onSelectUser: (String) -> Unit,
    onSelectXUser: (String) -> Unit,
    onSelectRule34Tag: (String) -> Unit,
    onSelectRule34VideoCreator: (String) -> Unit = {},
    onSelectOFCreator: (String, String) -> Unit,
    onSelectPixivUser: (String, String?) -> Unit = { _, _ -> },
    onSelectFanboxCreator: (String, String?) -> Unit = { _, _ -> },
    onMoreLikeThis: () -> Unit = {},
    onDislike: () -> Unit,
    onOpenTuneFeed: () -> Unit = {},
    onShare: () -> Unit,
    onAutoScrollNext: () -> Unit = {}
) {
    val ctx = LocalContext.current
    val activity = ctx as? Activity
    val isLandscape = LocalConfiguration.current.orientation == Configuration.ORIENTATION_LANDSCAPE
    val haptic = LocalHapticFeedback.current
    val scope = rememberCoroutineScope()
    val userData by UserStore.shared.data.collectAsState()
    val activeDownloads by OfflineManager.activeDownloads.collectAsState()
    val downloadProgressMap by OfflineManager.downloadProgress.collectAsState()
    val collapsed = userData.settings.controlsCollapsed || isLandscape

    val state = remember(gif.id) { ReelCellState(gif, userData.settings.hd) }
    LaunchedEffect(gif.id, userData.settings.hd) {
        val nextUrls = gif.allVideoURLs(userData.settings.hd)
        if (nextUrls.isNotEmpty() && state.resolvedUrls != nextUrls) {
            state.resolvedUrls = nextUrls
        }
    }

    LaunchedEffect(state.userPaused, state.showMoreSheet) {
        onPausedOrSheetChanged(state.userPaused || state.showMoreSheet)
        if (state.showMoreSheet) {
            AlgoV3Engine.shared.recordSignal(gif, AlgoV3SignalType.LONG_PRESS_INFO)
        }
    }

    LaunchedEffect(state.playbackFailed) {
        if (state.playbackFailed) {
            AlgoV3Engine.shared.dwellTracker.onMediaError(gif.id)
        }
    }

    val defaultFill = (userData.settings.fillScreen || !userData.settings.videoFitScreen) && (gif.knownAspect?.let { it < 0.68 } ?: true)
    val effectiveFill = state.localFitOverride ?: defaultFill

    val autoScrollState = rememberUpdatedState(userData.settings.autoScroll)
    val playToEndState = rememberUpdatedState(userData.settings.playVideosToEnd)
    val onAutoScrollNextState = rememberUpdatedState(onAutoScrollNext)

    LaunchedEffect(gif.id, state.retryToken) {
        if (gif.isLongVideoPost && (state.resolvedUrls.isEmpty() || state.forceRefreshResolve)) {
            val shouldForce = state.forceRefreshResolve
            state.forceRefreshResolve = false
            state.resolvingLongVideo = true
            val urls = LongVideoAPI.resolvePlayableURLs(gif, forceRefresh = shouldForce)
            if (urls.isNotEmpty()) state.resolvedUrls = urls
            val album = MediaMetaRegistry.albumItems(gif.id)
            if (album.isNotEmpty()) state.albumItems = album
            state.resolvingLongVideo = false
            if (urls.isEmpty() && album.isEmpty()) state.playbackFailed = true
        } else if (gif.isRule34VideoPost && (state.resolvedUrls.isEmpty() || state.forceRefreshResolve)) {
            val shouldForce = state.forceRefreshResolve
            state.forceRefreshResolve = false
            state.resolvingLongVideo = true
            val urls = Rule34VideoAPI.resolvePlayableURLs(gif, forceRefresh = shouldForce)
            if (urls.isNotEmpty()) state.resolvedUrls = urls else state.playbackFailed = true
            state.resolvingLongVideo = false
        }
    }

    LaunchedEffect(gif.id, isCurrentPage) {
        if (!isCurrentPage || nextItems.isEmpty()) return@LaunchedEffect
        delay(250)
        if (!isCurrentPage) return@LaunchedEffect
        val hd = userData.settings.hd
        val warmUrls = mutableListOf<String>()
        val ugoiraIds = mutableListOf<String>()
        for (next in nextItems) {
            val nextUrl = next.allVideoURLs(hd).firstOrNull() ?: continue
            val ugoiraMatch = Regex("""/v1/pixiv/ugoira\?[^#]*\bid=(\d+)""", RegexOption.IGNORE_CASE).find(nextUrl)
            if (ugoiraMatch != null) {
                ugoiraMatch.groupValues.getOrNull(1)?.let { ugoiraIds.add(it) }
            } else if (nextUrl.startsWith("http://") || nextUrl.startsWith("https://")) {
                val unwrapped = Gif.unwrapProxyUrl(nextUrl)
                if (!unwrapped.contains(".m3u8", ignoreCase = true) && !unwrapped.startsWith(LicenseManager.DEFAULT_SERVER_URL)) {
                    warmUrls.add(unwrapped)
                }
            }
        }
        if (warmUrls.isNotEmpty() || ugoiraIds.isNotEmpty()) {
            val phpSess = userData.pixivSession.phpSessId.trim()
            launch(Dispatchers.IO) {
                prewarmMediaOnVPS(warmUrls.distinct().take(2), ugoiraIds.distinct().take(2), phpSess)
            }
        }
    }

    val currentAlbumItem = state.albumItems.getOrNull(state.albumIndex)
    val isShowingImage = currentAlbumItem?.let { !it.isVideo } ?: gif.isImage

    LaunchedEffect(isActive, gif.id, isShowingImage, userData.settings.autoScroll, userData.settings.autoScrollDelay, userData.settings.playVideosToEnd) {
        if (!isActive || !userData.settings.autoScroll) return@LaunchedEffect
        if (isShowingImage || !userData.settings.playVideosToEnd) {
            delay(maxOf(3, userData.settings.autoScrollDelay) * 1000L)
            if (isActive && !state.userPaused && !state.isScrubbing) onAutoScrollNextState.value()
        }
    }

    val activeDownloadGif = remember(gif.id, state.albumIndex, state.albumItems) {
        if (state.albumItems.size > 1 && currentAlbumItem != null) {
            gif.copy(
                id = "${gif.id}_slide_${state.albumIndex}",
                mediaType = if (currentAlbumItem.isVideo) "video" else "image",
                mediaUrl = currentAlbumItem.url,
                muxedUrl = if (currentAlbumItem.isVideo) currentAlbumItem.url else null,
                muxedUrlHd = if (currentAlbumItem.isVideo) currentAlbumItem.url else null
            )
        } else gif
    }

    val activeCandidates = remember(gif.id, state.albumIndex, state.albumItems.size, currentAlbumItem?.url, state.resolvedUrls, state.slideFallbacks) {
        if (state.albumItems.size > 1 && currentAlbumItem != null && currentAlbumItem.isVideo) {
            (listOf(currentAlbumItem.url) + state.slideFallbacks).distinct()
        } else {
            (state.resolvedUrls.ifEmpty { listOfNotNull(currentAlbumItem?.takeIf { it.isVideo }?.url) } + state.slideFallbacks).distinct()
        }
    }
    val rawActiveVideoUrl = activeCandidates.getOrNull(state.urlIndex)
    val activeVideoUrl = remember(
        rawActiveVideoUrl,
        userData.settings.privacyMediaProxy,
        userData.settings.dataSaverStream,
        userData.settings.autoDataSaverOnCellular
    ) {
        rawActiveVideoUrl?.let { MediaRoutingPrefs.routeVideoUrl(it) }
    }

    val exoPlayer = remember(gif.id, state.albumIndex, state.urlIndex, activeVideoUrl, isCurrentPage, state.useReferer, state.retryToken) {
        if (!isCurrentPage || activeVideoUrl == null || isShowingImage) null
        else buildReelExoPlayer(
            ctx = ctx,
            activeVideoUrl = activeVideoUrl,
            rawActiveVideoUrl = rawActiveVideoUrl,
            useReferer = state.useReferer,
            muted = userData.settings.muted,
            autoScroll = autoScrollState.value,
            playToEnd = playToEndState.value
        )
    }

    LaunchedEffect(exoPlayer) {
        if (exoPlayer != null) {
            state.playbackFailed = false
            state.isFirstFrameRendered = false
        }
    }

    ReelPlayerEffects(
        gif = gif,
        state = state,
        exoPlayer = exoPlayer,
        activeVideoUrl = activeVideoUrl,
        isActive = isActive,
        muted = userData.settings.muted,
        autoScroll = userData.settings.autoScroll,
        playVideosToEnd = userData.settings.playVideosToEnd,
        onAdvanceOrFail = { state.advanceOrFail(gif, activeVideoUrl, activeCandidates) },
        onAutoScrollNext = { onAutoScrollNextState.value() }
    )

    val durationSec = remember(gif.id, exoPlayer) { gif.duration ?: 1.0 }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(Color.Black)
            .pointerInput(gif.id, isShowingImage, exoPlayer) {
                detectTapGestures(
                    onTap = {
                        if (state.speedLocked2x) {
                            state.speedLocked2x = false
                        } else if (!isShowingImage) {
                            state.userPaused = !state.userPaused
                        }
                    },
                    onDoubleTap = { offset ->
                        val w = size.width.toFloat().coerceAtLeast(1f)
                        when {
                            !isShowingImage && offset.x < w * 0.30f -> {
                                val step = if (gif.isLongVideoPost) 10 else 5
                                exoPlayer?.let { p -> p.seekTo((p.currentPosition - step * 1000L).coerceAtLeast(0L)) }
                                state.skipIndicator = -step
                                scope.launch { delay(650); state.skipIndicator = null }
                            }
                            !isShowingImage && offset.x > w * 0.70f -> {
                                val step = if (gif.isLongVideoPost) 10 else 5
                                exoPlayer?.let { p ->
                                    val target = p.currentPosition + step * 1000L
                                    p.seekTo(if (p.duration > 0L) target.coerceAtMost(p.duration) else target)
                                }
                                state.skipIndicator = step
                                scope.launch { delay(650); state.skipIndicator = null }
                            }
                            else -> {
                                haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                                UserStore.shared.like(gif)
                                state.showHeart = true
                                scope.launch { delay(750); state.showHeart = false }
                            }
                        }
                    }
                )
            }
            .pointerInput(gif.id, isShowingImage, activeVideoUrl, exoPlayer) {
                var totalDx = 0f
                var totalDy = 0f
                var scrubbing = false
                var lastPreviewAt = 0L
                var scrubPreviewJob: Job? = null
                detectDragGesturesAfterLongPress(
                    onDragStart = {
                        totalDx = 0f
                        totalDy = 0f
                        scrubbing = false
                        state.isHolding = true
                        haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                    },
                    onDrag = { change, dragAmount ->
                        change.consume()
                        totalDx += dragAmount.x
                        totalDy += dragAmount.y
                        if (!isShowingImage && exoPlayer != null) {
                            if (!scrubbing && kotlin.math.abs(totalDx) > 14f && kotlin.math.abs(totalDx) > kotlin.math.abs(totalDy)) {
                                scrubbing = true
                                state.isHolding = false
                                state.isScrubbing = true
                                val dur = (exoPlayer.duration.takeIf { it > 0 }?.div(1000.0) ?: durationSec).coerceAtLeast(1.0)
                                val cur = (exoPlayer.currentPosition / 1000.0).coerceIn(0.0, dur)
                                state.scrubDurationSec = dur
                                state.scrubStartSec = cur
                                state.scrubTargetSec = cur
                            } else if (!scrubbing && totalDy > 28f) {
                                state.speedLocked2x = true
                            }
                            if (scrubbing) {
                                val span = minOf(state.scrubDurationSec, 90.0)
                                val delta = (totalDx / size.width.toFloat().coerceAtLeast(1f)) * span
                                val target = (state.scrubStartSec + delta).coerceIn(0.0, state.scrubDurationSec)
                                state.scrubTargetSec = target
                                val now = System.currentTimeMillis()
                                if (now - lastPreviewAt > 140L && activeVideoUrl != null) {
                                    lastPreviewAt = now
                                    scrubPreviewJob?.cancel()
                                    scrubPreviewJob = scope.launch(Dispatchers.IO) {
                                        val bmp = fetchFramePreview(activeVideoUrl, target)
                                        if (bmp != null) state.scrubPreview = bmp
                                    }
                                }
                            }
                        }
                    },
                    onDragEnd = {
                        if (scrubbing && exoPlayer != null) {
                            exoPlayer.seekTo((state.scrubTargetSec * 1000.0).toLong())
                            AlgoV3Engine.shared.recordSignal(gif, AlgoV3SignalType.SCRUB_REWIND)
                            state.isScrubbing = false
                            state.scrubPreview = null
                        }
                        state.isHolding = false
                    },
                    onDragCancel = {
                        state.isScrubbing = false
                        state.scrubPreview = null
                        state.isHolding = false
                    }
                )
            }
    ) {
        ReelMediaLayer(
            gif = gif,
            state = state,
            currentAlbumItem = currentAlbumItem,
            isShowingImage = isShowingImage,
            effectiveFill = effectiveFill,
            privacyMediaProxy = userData.settings.privacyMediaProxy,
            exoPlayer = exoPlayer,
            collapsed = collapsed || zenMode,
            tinted = tinted
        )

        if (state.isScrubbing && !isShowingImage) {
            ReelScrubPreviewOverlay(
                gif = gif,
                state = state,
                privacyMediaProxy = userData.settings.privacyMediaProxy,
                tinted = tinted
            )
        } else if (zenMode) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(5.dp),
                modifier = Modifier
                    .align(Alignment.BottomEnd)
                    .navigationBarsPadding()
                    .padding(end = 14.dp, bottom = 18.dp)
                    .alpha(0.35f)
                    .liquidGlassCapsule(tinted)
                    .clickable { onToggleZenMode() }
                    .padding(horizontal = 10.dp, vertical = 6.dp)
            ) {
                Icon(Icons.Default.Visibility, contentDescription = "Exit Fullscreen", tint = Color.White, modifier = Modifier.size(15.dp))
                Text("Exit", color = Color.White, fontSize = 11.sp, fontWeight = FontWeight.SemiBold)
            }
        } else if (state.isHolding) {
            ReelHoldDetailsOverlay(
                gif = gif,
                activeDownloadGif = activeDownloadGif,
                isShowingImage = isShowingImage,
                tinted = tinted,
                onSelectOFCreator = onSelectOFCreator,
                onSelectXUser = onSelectXUser,
                onSelectFanboxCreator = onSelectFanboxCreator,
                onSelectPixivUser = onSelectPixivUser,
                onSelectRule34Tag = onSelectRule34Tag,
                onSelectRule34VideoCreator = onSelectRule34VideoCreator,
                onSelectUser = onSelectUser
            )
        } else if (!collapsed) {
            ReelActiveOverlay(
                gif = gif,
                activeDownloadGif = activeDownloadGif,
                isShowingImage = isShowingImage,
                isLandscape = isLandscape,
                isActive = isActive,
                exoPlayer = exoPlayer,
                muted = userData.settings.muted,
                activeDownloads = activeDownloads,
                downloadProgressMap = downloadProgressMap,
                onToggleOrientation = {
                    activity?.requestedOrientation = if (isLandscape) {
                        ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
                    } else {
                        ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
                    }
                },
                onSelectOFCreator = onSelectOFCreator,
                onSelectXUser = onSelectXUser,
                onSelectFanboxCreator = onSelectFanboxCreator,
                onSelectPixivUser = onSelectPixivUser,
                onSelectRule34Tag = onSelectRule34Tag,
                onSelectRule34VideoCreator = onSelectRule34VideoCreator,
                onSelectSubreddit = onSelectSubreddit,
                onSelectUser = onSelectUser,
                onOpenTuneFeed = onOpenTuneFeed,
                onShare = onShare,
                onShowMore = { state.showMoreSheet = true },
                onToggleFullscreen = onToggleZenMode
            )
        } else {
            ReelCollapsedOverlay(
                gif = gif,
                activeDownloadGif = activeDownloadGif,
                isShowingImage = isShowingImage,
                isLandscape = isLandscape,
                isActive = isActive,
                exoPlayer = exoPlayer,
                muted = userData.settings.muted,
                tinted = tinted,
                onExpandControls = {
                    if (isLandscape) {
                        activity?.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
                    }
                    UserStore.shared.updateSettings { it.copy(controlsCollapsed = false) }
                },
                onToggleOrientation = {
                    activity?.requestedOrientation = if (isLandscape) {
                        ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
                    } else {
                        ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
                    }
                },
                onOpenTuneFeed = onOpenTuneFeed
            )
        }
    }

    if (state.showMoreSheet) {
        PostMoreSheet(
            gif = gif,
            activeDownloadGif = activeDownloadGif,
            isOriginalHdLoaded = state.loadOriginalHd,
            zenMode = zenMode,
            onToggleZenMode = { state.showMoreSheet = false; onToggleZenMode() },
            onLoadOriginalHd = { state.loadOriginalHd = true; state.showMoreSheet = false },
            onSelectRule34Tag = { tag -> state.showMoreSheet = false; onSelectRule34Tag(tag) },
            onSelectRule34VideoCreator = { slug -> state.showMoreSheet = false; onSelectRule34VideoCreator(slug) },
            onSelectSubreddit = { s -> state.showMoreSheet = false; onSelectSubreddit(s) },
            onSelectUser = { u -> state.showMoreSheet = false; onSelectUser(u) },
            onSelectXUser = { u -> state.showMoreSheet = false; onSelectXUser(u) },
            onSelectOFCreator = { id, h -> state.showMoreSheet = false; onSelectOFCreator(id, h) },
            onSelectPixivUser = { uid, name -> state.showMoreSheet = false; onSelectPixivUser(uid, name) },
            onSelectFanboxCreator = { cid, name -> state.showMoreSheet = false; onSelectFanboxCreator(cid, name) },
            onMoreLikeThis = { state.showMoreSheet = false; onMoreLikeThis() },
            onDislike = { state.showMoreSheet = false; onDislike() },
            onShare = { state.showMoreSheet = false; onShare() },
            onDismiss = { state.showMoreSheet = false }
        )
    }
}

@OptIn(UnstableApi::class)
private fun buildReelExoPlayer(
    ctx: android.content.Context,
    activeVideoUrl: String,
    rawActiveVideoUrl: String?,
    useReferer: Boolean,
    muted: Boolean,
    autoScroll: Boolean,
    playToEnd: Boolean
): ExoPlayer {
    val isLocal = activeVideoUrl.startsWith("file://")
    val rawLower = (rawActiveVideoUrl ?: activeVideoUrl).lowercase()
    val isHls = rawLower.substringBefore('?').endsWith(".m3u8") ||
        rawLower.contains("hlsplaylist.m3u8") ||
        rawLower.contains("master.m3u8") ||
        activeVideoUrl.contains(".m3u8", ignoreCase = true)
    val dynamicClient = if (useReferer) SharedExoClients.withReferer else SharedExoClients.noReferer
    val okFactory = OkHttpDataSource.Factory(dynamicClient)
    val baseFactory = DefaultDataSource.Factory(ctx, okFactory)
    val dataSourceFactory = if (isLocal || isHls) {
        baseFactory
    } else {
        CacheDataSource.Factory()
            .setCache(FapFeedApplication.mediaSimpleCache)
            .setCacheKeyFactory(mediaCacheKeyFactory)
            .setUpstreamDataSourceFactory(baseFactory)
            .setFlags(CacheDataSource.FLAG_IGNORE_CACHE_ON_ERROR)
    }

    val uri = Uri.parse(activeVideoUrl)
    val mediaItem = MediaItem.Builder()
        .setUri(uri)
        .apply { if (isHls) setMimeType(MimeTypes.APPLICATION_M3U8) }
        .build()

    val loadControl = androidx.media3.exoplayer.DefaultLoadControl.Builder()
        .setBufferDurationsMs(2_500, 15_000, 450, 1_000)
        .build()
    val audioAttrs = androidx.media3.common.AudioAttributes.Builder()
        .setUsage(androidx.media3.common.C.USAGE_MEDIA)
        .setContentType(androidx.media3.common.C.AUDIO_CONTENT_TYPE_MOVIE)
        .build()

    val trackSelector = androidx.media3.exoplayer.trackselection.DefaultTrackSelector(ctx).apply {
        parameters = buildUponParameters()
            .setTrackTypeDisabled(androidx.media3.common.C.TRACK_TYPE_AUDIO, false)
            .setPreferredAudioLanguages("en", "und")
            .build()
    }

    return ExoPlayer.Builder(ctx)
        .setTrackSelector(trackSelector)
        .setMediaSourceFactory(DefaultMediaSourceFactory(dataSourceFactory))
        .setLoadControl(loadControl)
        .setAudioAttributes(audioAttrs, !muted)
        .setHandleAudioBecomingNoisy(true)
        .build().apply {
            repeatMode = if (autoScroll && playToEnd) Player.REPEAT_MODE_OFF else Player.REPEAT_MODE_ONE
            setMediaItem(mediaItem)
            prepare()
        }
}

@Composable
private fun ReelPlayerEffects(
    gif: Gif,
    state: ReelCellState,
    exoPlayer: ExoPlayer?,
    activeVideoUrl: String?,
    isActive: Boolean,
    muted: Boolean,
    autoScroll: Boolean,
    playVideosToEnd: Boolean,
    onAdvanceOrFail: () -> Unit,
    onAutoScrollNext: () -> Unit
) {
    val latestOnAdvance = rememberUpdatedState(onAdvanceOrFail)
    val latestOnAutoScrollNext = rememberUpdatedState(onAutoScrollNext)
    val latestAutoScroll = rememberUpdatedState(autoScroll)
    val latestPlayToEnd = rememberUpdatedState(playVideosToEnd)
    val latestIsActive = rememberUpdatedState(isActive)

    DisposableEffect(exoPlayer) {
        val listener = if (exoPlayer != null) {
            object : Player.Listener {
                override fun onRenderedFirstFrame() {
                    state.isFirstFrameRendered = true
                    state.isBuffering = false
                    state.playbackFailed = false
                    AlgoV3Engine.shared.dwellTracker.onFirstFrameRendered(gif.id)
                }
                override fun onVideoSizeChanged(videoSize: VideoSize) {
                    if (videoSize.width > 0 && videoSize.height > 0) state.playbackFailed = false
                }
                override fun onPlaybackStateChanged(playbackState: Int) {
                    val buffering = playbackState == Player.STATE_BUFFERING
                    state.isBuffering = buffering
                    AlgoV3Engine.shared.dwellTracker.onBufferingChanged(gif.id, buffering)
                    if (playbackState == Player.STATE_READY) state.playbackFailed = false
                    if (playbackState == Player.STATE_ENDED) {
                        if (exoPlayer.repeatMode == Player.REPEAT_MODE_OFF && !latestAutoScroll.value) {
                            UserStore.shared.recordLoopSignal(gif)
                            AlgoV3Engine.shared.dwellTracker.onLoop(gif)
                        }
                        if (latestIsActive.value && latestAutoScroll.value && latestPlayToEnd.value) {
                            latestOnAutoScrollNext.value()
                        }
                    }
                }
                override fun onPositionDiscontinuity(oldPosition: Player.PositionInfo, newPosition: Player.PositionInfo, reason: Int) {
                    if (reason == Player.DISCONTINUITY_REASON_AUTO_TRANSITION && exoPlayer.repeatMode == Player.REPEAT_MODE_ONE) {
                        UserStore.shared.recordLoopSignal(gif)
                        AlgoV3Engine.shared.dwellTracker.onLoop(gif)
                    }
                }
                override fun onPlayerError(error: PlaybackException) {
                    state.isBuffering = false
                    latestOnAdvance.value()
                }
            }.also { exoPlayer.addListener(it) }
        } else null
        onDispose {
            if (listener != null) exoPlayer?.removeListener(listener)
            exoPlayer?.release()
        }
    }

    LaunchedEffect(exoPlayer, activeVideoUrl, isActive, state.isFirstFrameRendered, state.userPaused, state.playbackFailed) {
        if (exoPlayer != null && isActive && !state.isFirstFrameRendered && !state.userPaused && !state.playbackFailed) {
            val isVpsTransform = activeVideoUrl?.contains("/v1/media/", ignoreCase = true) == true ||
                activeVideoUrl?.contains("/v1/pixiv/ugoira", ignoreCase = true) == true
            delay(if (isVpsTransform) 10_000L else 8_500L)
            if (isActive && !state.isFirstFrameRendered && !state.userPaused && !state.playbackFailed) {
                latestOnAdvance.value()
            }
        }
    }

    LaunchedEffect(exoPlayer, isActive, state.userPaused, state.isScrubbing, state.showMoreSheet, autoScroll, playVideosToEnd) {
        if (exoPlayer != null) {
            exoPlayer.repeatMode = if (autoScroll && playVideosToEnd) Player.REPEAT_MODE_OFF else Player.REPEAT_MODE_ONE
            exoPlayer.playWhenReady = isActive && !state.userPaused && !state.isScrubbing && !state.showMoreSheet
        }
    }

    LaunchedEffect(exoPlayer, muted) {
        if (exoPlayer != null) {
            val audioAttrs = androidx.media3.common.AudioAttributes.Builder()
                .setUsage(androidx.media3.common.C.USAGE_MEDIA)
                .setContentType(androidx.media3.common.C.AUDIO_CONTENT_TYPE_MOVIE)
                .build()
            exoPlayer.setAudioAttributes(audioAttrs, !muted)
            exoPlayer.volume = if (muted) 0f else 1f
        }
    }

    LaunchedEffect(exoPlayer, state.isHolding, state.speedLocked2x) {
        if (exoPlayer != null) {
            exoPlayer.setPlaybackSpeed(if (state.isHolding || state.speedLocked2x) 2.0f else 1.0f)
        }
    }
}

@OptIn(ExperimentalFoundationApi::class, UnstableApi::class)
@Composable
private fun BoxScope.ReelMediaLayer(
    gif: Gif,
    state: ReelCellState,
    currentAlbumItem: AlbumMediaItem?,
    isShowingImage: Boolean,
    effectiveFill: Boolean,
    privacyMediaProxy: Boolean,
    exoPlayer: ExoPlayer?,
    collapsed: Boolean,
    tinted: Boolean
) {
    val scope = rememberCoroutineScope()
    val albumItems = state.albumItems
    val albumIndex = state.albumIndex

    // Media Layer: Multi-slide Erome Album, Tall/Normal Image, or Poster + TextureView ExoPlayer
    if (albumItems.size > 1) {
        val hPager = rememberPagerState(pageCount = { albumItems.size })
        LaunchedEffect(hPager.currentPage) {
            state.setAlbumSlide(hPager.currentPage)
            if (hPager.currentPage == albumItems.lastIndex) {
                AlgoV3Engine.shared.recordSignal(gif, AlgoV3SignalType.CAROUSEL_COMPLETE)
            }
        }
        HorizontalPager(state = hPager, modifier = Modifier.fillMaxSize()) { idx ->
            val item = albumItems[idx]
            if (!item.isVideo) {
                TallOrNormalImage(urls = listOfNotNull(item.url, item.posterUrl), fill = effectiveFill, gifForSignal = gif)
            } else if (exoPlayer != null && idx == albumIndex) {
                val albumPoster = remember(item.posterUrl, gif.posterURL, privacyMediaProxy) {
                    (item.posterUrl ?: gif.posterURL)?.let { MediaRoutingPrefs.routeImageUrl(it) }
                }
                Box(Modifier.fillMaxSize()) {
                    AsyncImage(
                        model = albumPoster,
                        contentDescription = null,
                        contentScale = if (effectiveFill) ContentScale.Crop else ContentScale.Fit,
                        modifier = Modifier.fillMaxSize()
                    )
                    ExoTextureSurface(
                        player = exoPlayer,
                        fill = effectiveFill,
                        visible = state.isFirstFrameRendered
                    )
                }
            } else {
                val albumPoster = remember(item.posterUrl, gif.posterURL, privacyMediaProxy) {
                    (item.posterUrl ?: gif.posterURL)?.let { MediaRoutingPrefs.routeImageUrl(it) }
                }
                AsyncImage(
                    model = albumPoster,
                    contentDescription = null,
                    contentScale = if (effectiveFill) ContentScale.Crop else ContentScale.Fit,
                    modifier = Modifier.fillMaxSize()
                )
            }
        }
        if (!collapsed) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier
                    .align(Alignment.TopCenter)
                    .statusBarsPadding()
                    .padding(top = 92.dp)
                    .liquidGlassCapsule(tinted = tinted)
                    .padding(horizontal = 8.dp, vertical = 4.dp)
            ) {
                Icon(
                    Icons.AutoMirrored.Filled.KeyboardArrowLeft,
                    contentDescription = "Prev",
                    tint = if (albumIndex > 0) Color.White else Color.White.copy(0.3f),
                    modifier = Modifier.size(18.dp).clickable(enabled = albumIndex > 0) {
                        scope.launch { hPager.animateScrollToPage((albumIndex - 1).coerceAtLeast(0)) }
                    }
                )
                Text(
                    text = "${albumIndex + 1} / ${albumItems.size}",
                    color = Color.White,
                    fontSize = 11.5.sp,
                    fontWeight = FontWeight.Bold,
                    fontFamily = FontFamily.Monospace
                )
                Icon(
                    Icons.AutoMirrored.Filled.KeyboardArrowRight,
                    contentDescription = "Next",
                    tint = if (albumIndex < albumItems.lastIndex) Color.White else Color.White.copy(0.3f),
                    modifier = Modifier.size(18.dp).clickable(enabled = albumIndex < albumItems.lastIndex) {
                        scope.launch { hPager.animateScrollToPage((albumIndex + 1).coerceAtMost(albumItems.lastIndex)) }
                    }
                )
            }
        }
    } else if (isShowingImage) {
        val origHd = if (state.loadOriginalHd) MediaMetaRegistry.originalFileUrl(gif.id) else null
        val imageUrls = currentAlbumItem?.let { listOf(it.url) }
            ?: if (!origHd.isNullOrEmpty()) (listOf(origHd) + gif.imageFallbackURLs).distinct() else gif.imageFallbackURLs
        TallOrNormalImage(
            urls = imageUrls,
            fill = effectiveFill,
            knownAspect = gif.knownAspect,
            gifForSignal = gif
        )
    } else {
        val routedPoster = remember(gif.posterURL, privacyMediaProxy) {
            gif.posterURL?.let { MediaRoutingPrefs.routeImageUrl(it) }
        }
        Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
            if (!effectiveFill && !routedPoster.isNullOrBlank()) {
                AsyncImage(
                    model = routedPoster,
                    contentDescription = null,
                    contentScale = ContentScale.Crop,
                    modifier = Modifier
                        .fillMaxSize()
                        .blur(42.dp)
                        .alpha(0.30f)
                )
                Box(Modifier.fillMaxSize().background(Color.Black.copy(alpha = 0.45f)))
            }
            AsyncImage(
                model = routedPoster,
                contentDescription = null,
                contentScale = if (effectiveFill) ContentScale.Crop else ContentScale.Fit,
                modifier = Modifier.fillMaxSize()
            )
            if (exoPlayer != null) {
                ExoTextureSurface(
                    player = exoPlayer,
                    fill = effectiveFill,
                    visible = state.isFirstFrameRendered
                )
            }
            if (state.resolvingLongVideo) {
                CircularProgressIndicator(color = Theme.accentBright, modifier = Modifier.size(30.dp), strokeWidth = 2.5.dp)
            }
        }
    }

    if (!isShowingImage && state.isBuffering && !state.userPaused && !state.playbackFailed && !state.resolvingLongVideo) {
        CircularProgressIndicator(
            color = Theme.accentBright,
            strokeWidth = 2.5.dp,
            modifier = Modifier.align(Alignment.Center).size(34.dp)
        )
    } else if (!isShowingImage && state.userPaused && !state.isScrubbing) {
        Box(
            modifier = Modifier
                .align(Alignment.Center)
                .size(64.dp)
                .liquidGlassCircle(tinted = true),
            contentAlignment = Alignment.Center
        ) {
            Icon(Icons.Default.PlayArrow, contentDescription = "Paused", tint = Color.White, modifier = Modifier.size(36.dp))
        }
    } else if (!isShowingImage && state.playbackFailed) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            modifier = Modifier
                .align(Alignment.Center)
                .liquidGlassCapsule(tinted = true)
                .clickable { state.resetForRetry(gif) }
                .padding(horizontal = 16.dp, vertical = 10.dp)
        ) {
            Icon(Icons.Default.Refresh, contentDescription = "Retry", tint = Theme.accentBright, modifier = Modifier.size(18.dp))
            Text("Tap to Retry Video", color = Color.White, fontSize = 13.sp, fontWeight = FontWeight.Bold)
        }
    }

    AnimatedVisibility(
        visible = state.showHeart,
        enter = scaleIn() + fadeIn(),
        exit = scaleOut() + fadeOut(),
        modifier = Modifier.align(Alignment.Center)
    ) {
        Icon(Icons.Default.Favorite, contentDescription = null, tint = Theme.accent, modifier = Modifier.size(104.dp))
    }

    AnimatedVisibility(
        visible = state.skipIndicator != null,
        enter = scaleIn() + fadeIn(),
        exit = scaleOut() + fadeOut(),
        modifier = Modifier
            .align(if ((state.skipIndicator ?: 0) < 0) Alignment.CenterStart else Alignment.CenterEnd)
            .padding(horizontal = 36.dp)
    ) {
        val s = state.skipIndicator ?: 0
        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            modifier = Modifier
                .clip(CircleShape)
                .background(Color.Black.copy(0.60f))
                .padding(16.dp)
        ) {
            Icon(
                if (s < 0) Icons.Default.Replay10 else Icons.Default.Forward10,
                contentDescription = null,
                tint = Color.White,
                modifier = Modifier.size(26.dp)
            )
            Text("${if (s > 0) "+" else ""}${s}s", color = Color.White, fontWeight = FontWeight.Bold, fontSize = 14.sp)
        }
    }

    if ((state.isHolding || state.speedLocked2x) && !isShowingImage && !state.isScrubbing) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(5.dp),
            modifier = Modifier
                .align(Alignment.TopCenter)
                .statusBarsPadding()
                .padding(top = 64.dp)
                .liquidGlassCapsule(tinted = true, active = state.speedLocked2x)
                .padding(horizontal = 14.dp, vertical = 7.dp)
        ) {
            Icon(
                if (state.speedLocked2x) Icons.Default.Lock else Icons.Default.FastForward,
                contentDescription = null,
                tint = Color.White,
                modifier = Modifier.size(14.dp)
            )
            Text(
                if (state.speedLocked2x) "2x Locked · Tap to Unlock" else "2x Speed · Pull down to lock",
                color = Color.White,
                fontSize = 12.sp,
                fontWeight = FontWeight.Bold
            )
        }
    }
}

@Composable
private fun BoxScope.ReelScrubPreviewOverlay(
    gif: Gif,
    state: ReelCellState,
    privacyMediaProxy: Boolean,
    tinted: Boolean
) {
    Column(
        modifier = Modifier
            .align(Alignment.BottomCenter)
            .navigationBarsPadding()
            .padding(bottom = 96.dp, start = 22.dp, end = 22.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        Column(
            modifier = Modifier
                .liquidGlassCard(cornerRadius = 18.dp, tinted = tinted)
                .padding(10.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(6.dp)
        ) {
            Box(
                modifier = Modifier
                    .size(width = 112.dp, height = 156.dp)
                    .clip(RoundedCornerShape(12.dp))
                    .background(Color.Black.copy(0.65f))
                    .border(1.dp, Color.White.copy(0.35f), RoundedCornerShape(12.dp)),
                contentAlignment = Alignment.Center
            ) {
                val bmp = state.scrubPreview
                if (bmp != null) {
                    Image(bitmap = bmp.asImageBitmap(), contentDescription = null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
                } else {
                    val scrubPoster = remember(gif.posterURL, privacyMediaProxy) {
                        gif.posterURL?.let { MediaRoutingPrefs.routeImageUrl(it) }
                    }
                    AsyncImage(model = scrubPoster, contentDescription = null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
                }
            }
            val delta = (state.scrubTargetSec - state.scrubStartSec).toInt()
            val deltaStr = if (delta == 0) "" else if (delta > 0) "  +${delta}s" else "  ${delta}s"
            Text(
                text = "${formatTime(state.scrubTargetSec)} / ${formatTime(state.scrubDurationSec)}$deltaStr",
                color = Color.White,
                fontSize = 12.sp,
                fontWeight = FontWeight.Bold,
                fontFamily = FontFamily.Monospace
            )
        }
        LinearProgressIndicator(
            progress = { (state.scrubTargetSec / state.scrubDurationSec.coerceAtLeast(0.1)).toFloat().coerceIn(0f, 1f) },
            color = Theme.accentBright,
            trackColor = Color.White.copy(0.28f),
            modifier = Modifier.fillMaxWidth().height(6.dp).clip(CircleShape)
        )
    }
}

@Composable
private fun BoxScope.ReelHoldDetailsOverlay(
    gif: Gif,
    activeDownloadGif: Gif,
    isShowingImage: Boolean,
    tinted: Boolean,
    onSelectOFCreator: (String, String) -> Unit,
    onSelectXUser: (String) -> Unit,
    onSelectFanboxCreator: (String, String?) -> Unit,
    onSelectPixivUser: (String, String?) -> Unit,
    onSelectRule34Tag: (String) -> Unit,
    onSelectRule34VideoCreator: (String) -> Unit = {},
    onSelectUser: (String) -> Unit
) {
    // Exact iOS Hold Details HUD (works on videos AND images!)
    Column(
        modifier = Modifier
            .align(Alignment.BottomStart)
            .fillMaxWidth()
            .navigationBarsPadding()
            .padding(horizontal = 18.dp, vertical = 96.dp)
            .liquidGlassCard(20.dp, tinted)
            .padding(14.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp)
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            val r34vCreatorId = if (gif.isRule34VideoPost) MediaMetaRegistry.creatorId(gif.id)?.takeIf { it.isNotBlank() && !it.equals("rule34video", true) } else null
            val r34vCreatorName = if (gif.isRule34VideoPost) MediaMetaRegistry.creatorName(gif.id)?.takeIf { it.isNotBlank() && !it.equals("rule34video", true) } else null
            val displayAuthor = r34vCreatorName ?: r34vCreatorId ?: gif.author
            displayAuthor?.let { author ->
                Text(
                    text = "@$author",
                    color = Color.White,
                    fontSize = 15.sp,
                    fontWeight = FontWeight.Bold,
                    modifier = Modifier.clickable {
                        when {
                            gif.isOnlyFansPost -> gif.onlyFansCreatorId?.let { onSelectOFCreator(it, author) }
                            gif.isXPost -> onSelectXUser(author)
                            gif.isFanboxPost -> {
                                val cid = MediaMetaRegistry.creatorId(gif.id) ?: author
                                if (cid.isNotBlank()) onSelectFanboxCreator(cid, author)
                            }
                            gif.isPixivPost -> {
                                val uid = MediaMetaRegistry.creatorId(gif.id) ?: author
                                if (uid.isNotBlank()) onSelectPixivUser(uid, author)
                            }
                            gif.isRule34VideoPost -> {
                                if (r34vCreatorId != null && r34vCreatorId.all { it.isDigit() }) {
                                    onSelectUser("r34vmember:$r34vCreatorId|${r34vCreatorName ?: r34vCreatorId}")
                                } else if (r34vCreatorId != null) {
                                    onSelectRule34VideoCreator(r34vCreatorId)
                                }
                            }
                            gif.isRule34Post -> onSelectRule34Tag(if (!author.equals("rule34", true)) "user:$author" else "")
                            gif.id.startsWith("lv_er_") || gif.subreddit.equals("Erome", true) -> onSelectUser("erome:$author")
                            !gif.isLongVideoPost -> onSelectUser(author)
                        }
                    }
                )
            }
            val srcName = gif.longVideoSiteLabel ?: when {
                gif.isOnlyFansPost -> "OnlyFans"
                gif.isXPost -> "𝕏"
                gif.isFanboxPost -> "FANBOX"
                gif.isPixivPost -> "Pixiv"
                gif.isRule34VideoPost -> "Rule34Video"
                gif.isRule34Post -> "Rule34"
                else -> gif.subreddit?.let { "r/$it" }
            }
            if (!srcName.isNullOrEmpty()) {
                Text(
                    text = srcName,
                    color = Theme.accentBright,
                    fontSize = 11.5.sp,
                    fontWeight = FontWeight.Bold,
                    modifier = Modifier
                        .clip(RoundedCornerShape(AppRadii.small))
                        .background(Theme.accent.copy(alpha = 0.18f))
                        .border(0.5.dp, Theme.accentBright.copy(alpha = 0.35f), RoundedCornerShape(AppRadii.small))
                        .padding(horizontal = 7.dp, vertical = 2.dp)
                )
            }
            val rel = gif.relativeTime
            if (rel.isNotEmpty()) Text("· $rel", color = Theme.textSecondary, fontSize = 12.sp)
            if (OfflineManager.isDownloaded(activeDownloadGif)) {
                Text("· Offline", color = Color(0xFF4ADE80), fontSize = 11.5.sp, fontWeight = FontWeight.Bold)
            }
        }
        gif.title?.takeIf { it.isNotEmpty() }?.let {
            Text(it, color = Color.White.copy(0.92f), fontSize = 13.sp)
        }
        val metaParts = listOfNotNull(
            gif.upvotes?.takeIf { it > 0 }?.let { "${Gif.shortCount(it)} likes" },
            if (!isShowingImage && (gif.duration ?: 0.0) > 1.0) formatTime(gif.duration!!) else null,
            if ((gif.width ?: 0) > 0 && (gif.height ?: 0) > 0) "${gif.width}×${gif.height}" else null
        )
        if (metaParts.isNotEmpty()) {
            Text(metaParts.joinToString(" · "), color = Theme.textSecondary, fontSize = 11.5.sp)
        }
    }
}

@kotlin.OptIn(ExperimentalFoundationApi::class)
@Composable
private fun BoxScope.ReelActiveOverlay(
    gif: Gif,
    activeDownloadGif: Gif,
    isShowingImage: Boolean,
    isLandscape: Boolean,
    isActive: Boolean,
    exoPlayer: ExoPlayer?,
    muted: Boolean,
    activeDownloads: Set<String>,
    downloadProgressMap: Map<String, Double>,
    onToggleOrientation: () -> Unit,
    onSelectOFCreator: (String, String) -> Unit,
    onSelectXUser: (String) -> Unit,
    onSelectFanboxCreator: (String, String?) -> Unit,
    onSelectPixivUser: (String, String?) -> Unit,
    onSelectRule34Tag: (String) -> Unit,
    onSelectRule34VideoCreator: (String) -> Unit = {},
    onSelectSubreddit: (String) -> Unit,
    onSelectUser: (String) -> Unit,
    onOpenTuneFeed: () -> Unit,
    onShare: () -> Unit,
    onShowMore: () -> Unit,
    onToggleFullscreen: () -> Unit = {}
) {
    val haptic = LocalHapticFeedback.current
    val userData by UserStore.shared.data.collectAsState()

    // Flagship Immersive Overlay (PDF Sections 07, 08, 10, 12):
    // Subtle bottom contrast scrim, clean metadata left, borderless 24dp icon rail right, hairline timeline bottom.
    Box(
        modifier = Modifier
            .align(Alignment.BottomCenter)
            .fillMaxWidth()
            .height(260.dp)
            .background(
                Brush.verticalGradient(
                    colors = listOf(Color.Transparent, Color.Black.copy(alpha = 0.72f))
                )
            )
    )

    Column(
        modifier = Modifier
            .align(Alignment.BottomCenter)
            .fillMaxWidth()
            .navigationBarsPadding()
            .padding(bottom = 72.dp)
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(start = 16.dp, end = 8.dp, bottom = 6.dp),
            verticalAlignment = Alignment.Bottom
        ) {
            // Bottom-Left Clean Metadata (PDF Sections 07 & 10 — eliminates the 7 overlapping circles!)
            Column(
                modifier = Modifier
                    .weight(1f)
                    .padding(end = 12.dp, bottom = 4.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp)
            ) {
                val rawAuthor = gif.author?.trim()?.takeIf {
                    it.isNotBlank() &&
                        !it.equals("rule34", true) &&
                        !it.equals("rule34.xxx", true) &&
                        !it.equals("rule34video", true) &&
                        !it.equals("rule34video.com", true) &&
                        !it.equals("fanbox", true) &&
                        !it.equals("onlyfans", true) &&
                        !it.equals("erome", true)
                }
                val isRedditPost = !gif.isOnlyFansPost && !gif.isXPost && !gif.isRule34Post && !gif.isRule34VideoPost &&
                    !gif.isLongVideoPost && !gif.isPixivPost && !gif.isFanboxPost
                val r34vCreatorId = if (gif.isRule34VideoPost) {
                    MediaMetaRegistry.creatorId(gif.id)?.takeIf { it.isNotBlank() && !it.equals("rule34video", true) }
                } else null
                val r34vCreatorName = if (gif.isRule34VideoPost) {
                    MediaMetaRegistry.creatorName(gif.id)?.takeIf { it.isNotBlank() && !it.equals("rule34video", true) }
                } else null
                val creatorDisplay = r34vCreatorName
                    ?: r34vCreatorId
                    ?: rawAuthor
                    ?: MediaMetaRegistry.creatorName(gif.id)?.takeIf { it.isNotBlank() }
                    ?: gif.subreddit?.takeIf {
                        it.isNotBlank() &&
                            !gif.isRule34Post && !gif.isRule34VideoPost && !gif.isFanboxPost && !gif.isPixivPost && !gif.isLongVideoPost
                    }
                val canFollow = creatorDisplay != null && !gif.isPixivPost && !gif.isFanboxPost && !gif.isRule34VideoPost &&
                    (!rawAuthor.isNullOrEmpty() || !gif.onlyFansCreatorId.isNullOrEmpty() || (!gif.subreddit.isNullOrEmpty() && !gif.isRule34Post))
                val ofKey = gif.onlyFansCreatorId ?: rawAuthor
                val isFollowed = if (canFollow) when {
                    gif.isOnlyFansPost -> ofKey?.let { k -> userData.followedOFCreators.any { it.id == k || it.name.equals(rawAuthor ?: k, true) } } == true
                    gif.isXPost -> rawAuthor?.let { u -> userData.followedXUsers.any { it.equals(u, true) } } == true
                    gif.isRule34Post -> {
                        val firstTag = MediaMetaRegistry.fullTags(gif.id).firstOrNull { !MediaMetaRegistry.isStopTag(it) }
                        firstTag != null && userData.savedRule34Tags.any { it.equals(firstTag, true) }
                    }
                    !gif.subreddit.isNullOrEmpty() -> userData.followedSubreddits.any { it.equals(gif.subreddit, true) }
                    else -> rawAuthor?.let { u -> userData.followedUsers.any { it.equals(u, true) } } == true
                } else false

                if (creatorDisplay != null) {
                    val followBg by animateColorAsState(
                        targetValue = if (isFollowed) Color.White.copy(alpha = 0.08f) else Color.White.copy(alpha = 0.18f),
                        animationSpec = tween(180),
                        label = "followBg"
                    )
                    val displayLabel = when {
                        creatorDisplay.startsWith("@") || creatorDisplay.startsWith("r/") || creatorDisplay.startsWith("u/") -> creatorDisplay
                        isRedditPost && !rawAuthor.isNullOrEmpty() -> "u/$rawAuthor"
                        isRedditPost && !gif.subreddit.isNullOrEmpty() -> "r/${gif.subreddit}"
                        else -> "@$creatorDisplay"
                    }
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Text(
                            text = displayLabel,
                            color = Theme.textPrimary,
                            fontSize = 15.5.sp,
                            fontWeight = FontWeight.SemiBold,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier
                                .weight(1f, fill = false)
                                .clickable {
                                    when {
                                        gif.isOnlyFansPost -> (gif.onlyFansCreatorId ?: rawAuthor)?.let { onSelectOFCreator(it, rawAuthor ?: it) }
                                        gif.isXPost -> rawAuthor?.let { onSelectXUser(it) }
                                        gif.isFanboxPost -> {
                                            val cid = MediaMetaRegistry.creatorId(gif.id) ?: rawAuthor
                                            if (!cid.isNullOrBlank()) onSelectFanboxCreator(cid, creatorDisplay)
                                        }
                                        gif.isPixivPost -> {
                                            val uid = MediaMetaRegistry.creatorId(gif.id) ?: rawAuthor
                                            if (!uid.isNullOrBlank()) onSelectPixivUser(uid, creatorDisplay)
                                        }
                                        gif.isRule34VideoPost -> {
                                            if (r34vCreatorId != null && r34vCreatorId.all { it.isDigit() }) {
                                                onSelectUser("r34vmember:$r34vCreatorId|${r34vCreatorName ?: r34vCreatorId}")
                                            } else if (r34vCreatorId != null) {
                                                onSelectRule34VideoCreator(r34vCreatorId)
                                            } else {
                                                onShowMore()
                                            }
                                        }
                                        gif.isRule34Post -> {
                                            onSelectRule34Tag(if (!rawAuthor.isNullOrEmpty()) "user:$rawAuthor" else "")
                                        }
                                        (gif.id.startsWith("lv_er_") || gif.subreddit.equals("Erome", true)) && !rawAuthor.isNullOrEmpty() -> onSelectUser("erome:$rawAuthor")
                                        gif.isLongVideoPost -> onShowMore()
                                        !rawAuthor.isNullOrEmpty() -> onSelectUser(rawAuthor)
                                        gif.subreddit != null -> onSelectSubreddit(gif.subreddit!!)
                                    }
                                }
                        )
                        if (isRedditPost && !rawAuthor.isNullOrEmpty() && !gif.subreddit.isNullOrBlank()) {
                            Text(
                                text = "r/${gif.subreddit}",
                                color = Theme.accentBright,
                                fontSize = 12.sp,
                                fontWeight = FontWeight.SemiBold,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                modifier = Modifier
                                    .clip(RoundedCornerShape(AppRadii.small))
                                    .background(Color.White.copy(alpha = 0.12f))
                                    .clickable { onSelectSubreddit(gif.subreddit!!) }
                                    .padding(horizontal = 7.dp, vertical = 2.5.dp)
                            )
                        }
                        if (canFollow) {
                            Text(
                                text = if (isFollowed) "Following" else "Follow",
                                color = if (isFollowed) Theme.textSecondary else Theme.textPrimary,
                                fontSize = 11.5.sp,
                                fontWeight = FontWeight.Medium,
                                modifier = Modifier
                                    .clip(RoundedCornerShape(AppRadii.small))
                                    .background(followBg)
                                    .border(0.5.dp, Color.White.copy(alpha = 0.18f), RoundedCornerShape(AppRadii.small))
                                    .clickable {
                                        val willFollow = !isFollowed
                                        when {
                                            gif.isOnlyFansPost -> ofKey?.let { UserStore.shared.toggleFollowOFCreator(it, rawAuthor ?: it, null) }
                                            gif.isXPost -> rawAuthor?.let { UserStore.shared.toggleFollowXUser(it) }
                                            gif.isRule34Post -> {
                                                val firstTag = MediaMetaRegistry.fullTags(gif.id).firstOrNull { !MediaMetaRegistry.isStopTag(it) }
                                                if (firstTag != null) UserStore.shared.toggleSavedRule34Tag(firstTag)
                                            }
                                            !gif.subreddit.isNullOrEmpty() -> UserStore.shared.toggleFollowSubreddit(gif.subreddit!!)
                                            else -> rawAuthor?.let { UserStore.shared.toggleFollowUser(it) }
                                        }
                                        UserStore.shared.recordFollowSignal(gif, willFollow)
                                    }
                                    .padding(horizontal = 8.dp, vertical = 3.dp)
                            )
                        }
                    }
                }

                gif.title?.takeIf { it.isNotBlank() && !it.equals(creatorDisplay, true) }?.let { title ->
                    Text(
                        text = title,
                        color = Theme.textPrimary.copy(alpha = 0.84f),
                        fontSize = 13.5.sp,
                        fontWeight = FontWeight.Normal,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }

                // Channel/source name is intentionally kept in the long-press HUD so the feed stays ultra-clean
                val metaPieces = listOfNotNull(
                    gif.duration?.takeIf { !isShowingImage && it > 1.0 }?.let { formatTime(it) },
                    gif.relativeTime.takeIf { it.isNotEmpty() },
                    if (OfflineManager.isDownloaded(activeDownloadGif)) "Saved" else null
                )
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    if (metaPieces.isNotEmpty()) {
                        Text(
                            text = metaPieces.joinToString(" · "),
                            color = Theme.textSecondary,
                            fontSize = 12.sp,
                            fontWeight = FontWeight.Medium,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                    if (gif.isLongVideoPost || (!isShowingImage && (gif.width ?: 0) > (gif.height ?: 0) && (gif.height ?: 0) > 0)) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(3.dp),
                            modifier = Modifier
                                .clip(RoundedCornerShape(AppRadii.small))
                                .background(Color.White.copy(alpha = 0.12f))
                                .clickable { onToggleOrientation() }
                                .padding(horizontal = 7.dp, vertical = 3.dp)
                        ) {
                            Icon(Icons.Default.ScreenRotation, contentDescription = "Full Wide", tint = Theme.textPrimary, modifier = Modifier.size(12.dp))
                            Text(if (isLandscape) "Portrait" else "Full", color = Theme.textPrimary, fontSize = 11.sp, fontWeight = FontWeight.Medium)
                        }
                    }
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(3.dp),
                        modifier = Modifier
                            .clip(RoundedCornerShape(AppRadii.small))
                            .background(Color.White.copy(alpha = 0.10f))
                            .clickable { onToggleFullscreen() }
                            .padding(horizontal = 7.dp, vertical = 3.dp)
                    ) {
                        Icon(Icons.Default.Fullscreen, contentDescription = "Hide UI", tint = Theme.textSecondary, modifier = Modifier.size(12.dp))
                        Text("Hide UI", color = Theme.textSecondary, fontSize = 11.sp, fontWeight = FontWeight.Medium)
                    }
                }
            }

            // Right Action Rail (PDF Section 08: crisp 24dp floating icons, 48dp touch targets, reactive like/unlike + spring pop!)
            Column(
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(4.dp)
            ) {
                val liked = userData.liked.any { it.id == gif.id }
                var heartBounce by remember(gif.id) { mutableStateOf(false) }
                LaunchedEffect(liked) {
                    if (liked) {
                        heartBounce = true
                        delay(160)
                        heartBounce = false
                    }
                }
                val heartScale by animateFloatAsState(
                    targetValue = if (heartBounce) 1.28f else if (liked) 1.04f else 0.96f,
                    animationSpec = spring(dampingRatio = Spring.DampingRatioMediumBouncy, stiffness = Spring.StiffnessMediumLow),
                    label = "heartScale"
                )
                val heartTint by animateColorAsState(
                    targetValue = if (liked) Theme.favorite else Theme.textPrimary,
                    animationSpec = tween(180),
                    label = "heartTint"
                )
                Column(horizontalAlignment = Alignment.CenterHorizontally) {
                    Box(
                        contentAlignment = Alignment.Center,
                        modifier = Modifier
                            .size(48.dp)
                            .clip(CircleShape)
                            .combinedClickable(
                                onClick = {
                                    haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                                    UserStore.shared.toggleLike(gif)
                                },
                                onLongClick = {
                                    haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                    onOpenTuneFeed()
                                }
                            )
                    ) {
                        Icon(
                            imageVector = if (liked) Icons.Default.Favorite else Icons.Outlined.FavoriteBorder,
                            contentDescription = if (liked) "Unlike" else "Like",
                            tint = heartTint,
                            modifier = Modifier.size(25.dp).scale(heartScale)
                        )
                    }
                    val baseUp = gif.upvotes ?: 0
                    val displayUp = baseUp + if (liked) 1 else 0
                    if (displayUp > 0) {
                        Text(
                            Gif.shortCount(displayUp),
                            color = Theme.textPrimary.copy(alpha = 0.90f),
                            fontSize = 11.5.sp,
                            fontWeight = FontWeight.Medium,
                            modifier = Modifier.offset(y = (-6).dp)
                        )
                    }
                }

                // Compact Mute / Unmute icon (no permanent "Sound" label!)
                if (!isShowingImage) {
                    Box(
                        contentAlignment = Alignment.Center,
                        modifier = Modifier
                            .size(48.dp)
                            .clickable {
                                val wasMuted = muted
                                UserStore.shared.updateSettings { it.copy(muted = !it.muted) }
                                if (wasMuted) UserStore.shared.recordUnmuteSignal(gif)
                            }
                    ) {
                        Icon(
                            imageVector = if (muted) Icons.AutoMirrored.Filled.VolumeOff else Icons.AutoMirrored.Filled.VolumeUp,
                            contentDescription = if (muted) "Unmute" else "Mute",
                            tint = if (muted) Theme.textSecondary else Theme.textPrimary,
                            modifier = Modifier.size(23.dp)
                        )
                    }
                }

                // Download / Save (integrated inline progress ring -> checkmark)
                val downloaded = OfflineManager.isDownloaded(activeDownloadGif)
                val downloading = activeDownloadGif.id in activeDownloads
                val dlFrac = downloadProgressMap[activeDownloadGif.id]?.toFloat()
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(48.dp)
                        .clickable { OfflineManager.toggleDownload(activeDownloadGif) }
                ) {
                    if (downloading) {
                        if (dlFrac != null) {
                            CircularProgressIndicator(
                                progress = { dlFrac },
                                color = Theme.interactiveAccent,
                                trackColor = Color.White.copy(0.22f),
                                modifier = Modifier.size(22.dp),
                                strokeWidth = 2.dp
                            )
                        } else {
                            CircularProgressIndicator(color = Theme.interactiveAccent, modifier = Modifier.size(20.dp), strokeWidth = 2.dp)
                        }
                    } else {
                        Icon(
                            imageVector = if (downloaded) Icons.Default.CheckCircle else Icons.Default.Download,
                            contentDescription = if (downloaded) "Saved" else "Download",
                            tint = if (downloaded) Theme.success else Theme.textPrimary,
                            modifier = Modifier.size(23.dp)
                        )
                    }
                }

                // Share
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(48.dp)
                        .clickable { onShare() }
                ) {
                    Icon(
                        imageVector = Icons.Default.Send,
                        contentDescription = "Share",
                        tint = Theme.textPrimary,
                        modifier = Modifier.size(22.dp)
                    )
                }

                // More (`...`) — opens contextual bottom sheet with Dislike, Sort, Shuffle, Auto-Scroll, Fit/Fill, Tags, etc.
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(48.dp)
                        .clickable { onShowMore() }
                ) {
                    Icon(
                        imageVector = Icons.Default.MoreHoriz,
                        contentDescription = "More",
                        tint = Theme.textPrimary,
                        modifier = Modifier.size(24.dp)
                    )
                }
            }
        }

        // Isolated full-width iOS Hairline PlayerScrubberBar (ZERO white vertical stick!)
        if (!isShowingImage && exoPlayer != null) {
            PlayerScrubberBar(player = exoPlayer, isActive = isActive, gifForSignal = gif)
        }
    }
}

@kotlin.OptIn(ExperimentalFoundationApi::class)
@Composable
private fun BoxScope.ReelCollapsedOverlay(
    gif: Gif,
    activeDownloadGif: Gif,
    isShowingImage: Boolean,
    isLandscape: Boolean,
    isActive: Boolean,
    exoPlayer: ExoPlayer?,
    muted: Boolean,
    tinted: Boolean,
    onExpandControls: () -> Unit,
    onToggleOrientation: () -> Unit,
    onOpenTuneFeed: () -> Unit
) {
    val haptic = LocalHapticFeedback.current

    // Rich Collapsed / Fullscreen overlay (exact iOS parity: ^ Controls + Full Wide + Quick Download/Like/Mute + Scrubber)
    Column(
        modifier = Modifier
            .align(Alignment.BottomCenter)
            .fillMaxWidth()
            .navigationBarsPadding()
            .padding(horizontal = 16.dp, vertical = 14.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp),
                modifier = Modifier
                    .liquidGlassCapsule(tinted)
                    .clickable { onExpandControls() }
                    .padding(horizontal = 12.dp, vertical = 7.dp)
            ) {
                Icon(Icons.Default.KeyboardArrowUp, contentDescription = null, tint = Color.White, modifier = Modifier.size(16.dp))
                Text("Controls", color = Color.White, fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
            }
            if (gif.isLongVideoPost || isLandscape) {
                Spacer(Modifier.width(8.dp))
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                    modifier = Modifier
                        .liquidGlassCapsule(tinted)
                        .clickable { onToggleOrientation() }
                        .padding(horizontal = 10.dp, vertical = 7.dp)
                ) {
                    Icon(Icons.Default.ScreenRotation, contentDescription = null, tint = Color.White, modifier = Modifier.size(14.dp))
                    Text(if (isLandscape) "Portrait" else "Full Wide", color = Color.White, fontSize = 11.5.sp, fontWeight = FontWeight.Bold)
                }
            }
            Spacer(Modifier.weight(1f))
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                val downloaded = OfflineManager.isDownloaded(activeDownloadGif)
                IconButton(
                    onClick = { OfflineManager.toggleDownload(activeDownloadGif) },
                    modifier = Modifier.size(36.dp).liquidGlassCircle(tinted, active = downloaded)
                ) {
                    Icon(if (downloaded) Icons.Default.CheckCircle else Icons.Default.Download, contentDescription = "Download", tint = Color.White, modifier = Modifier.size(17.dp))
                }
                val lsUserData by UserStore.shared.data.collectAsState()
                val liked = lsUserData.liked.any { it.id == gif.id }
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(36.dp)
                        .clip(CircleShape)
                        .liquidGlassCircle(tinted)
                        .combinedClickable(
                            onClick = {
                                haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                                UserStore.shared.toggleLike(gif)
                            },
                            onLongClick = {
                                haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                onOpenTuneFeed()
                            }
                        )
                ) {
                    Icon(
                        if (liked) Icons.Default.Favorite else Icons.Outlined.FavoriteBorder,
                        contentDescription = "Like (hold to tune feed)",
                        tint = if (liked) Theme.favorite else Color.White,
                        modifier = Modifier.size(17.dp)
                    )
                }
                IconButton(
                    onClick = { UserStore.shared.updateSettings { it.copy(muted = !it.muted) } },
                    modifier = Modifier.size(36.dp).liquidGlassCircle(tinted)
                ) {
                    Icon(
                        if (muted) Icons.AutoMirrored.Filled.VolumeOff else Icons.AutoMirrored.Filled.VolumeUp,
                        contentDescription = "Sound",
                        tint = Color.White,
                        modifier = Modifier.size(17.dp)
                    )
                }
            }
        }
        if (!isShowingImage && exoPlayer != null) {
            PlayerScrubberBar(player = exoPlayer, isActive = isActive, gifForSignal = gif)
        }
    }
}

/**
 * Refined iOS-style Hairline Video Scrubber Timeline (PDF Section 12):
 * 2.5dp resting track -> expands to 5dp on drag, subtle buffered fill, ZERO ugly vertical white stick!
 */
@Composable
private fun PlayerScrubberBar(player: ExoPlayer, isActive: Boolean, gifForSignal: Gif? = null) {
    var currentSec by remember(player) { mutableDoubleStateOf(0.0) }
    var bufferedSec by remember(player) { mutableDoubleStateOf(0.0) }
    var durationSec by remember(player) { mutableDoubleStateOf(0.0) }
    var isDragging by remember(player) { mutableStateOf(false) }

    LaunchedEffect(player, isActive) {
        while (isActive) {
            if (!isDragging) {
                val dur = player.duration
                if (dur > 0) durationSec = dur / 1000.0
                currentSec = (player.currentPosition / 1000.0).coerceIn(0.0, durationSec)
                bufferedSec = (player.bufferedPosition / 1000.0).coerceIn(0.0, durationSec)
            }
            delay(250)
        }
    }

    if (durationSec <= 0.5) return

    val progress = (currentSec / durationSec).toFloat().coerceIn(0f, 1f)
    val buffered = (bufferedSec / durationSec).toFloat().coerceIn(0f, 1f)
    val trackHeight by animateDpAsState(targetValue = if (isDragging) 5.dp else 2.5.dp, label = "scrubH")

    Column(modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp)) {
        if (isDragging) {
            Row(
                modifier = Modifier.fillMaxWidth().padding(bottom = 4.dp),
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Text(
                    text = formatTime(currentSec),
                    color = Theme.textPrimary,
                    fontSize = 11.5.sp,
                    fontWeight = FontWeight.Medium,
                    fontFamily = FontFamily.Monospace
                )
                Text(
                    text = "-${formatTime((durationSec - currentSec).coerceAtLeast(0.0))}",
                    color = Theme.textSecondary,
                    fontSize = 11.5.sp,
                    fontWeight = FontWeight.Medium,
                    fontFamily = FontFamily.Monospace
                )
            }
        }
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .fillMaxWidth()
                .height(28.dp)
                .pointerInput(player, durationSec) {
                    detectTapGestures { offset ->
                        val frac = (offset.x / size.width.toFloat().coerceAtLeast(1f)).coerceIn(0f, 1f)
                        currentSec = frac * durationSec
                        player.seekTo((currentSec * 1000.0).toLong())
                        gifForSignal?.let { AlgoV3Engine.shared.recordSignal(it, AlgoV3SignalType.SCRUB_REWIND) }
                    }
                }
                .pointerInput(player, durationSec) {
                    detectHorizontalDragGestures(
                        onDragStart = { offset ->
                            isDragging = true
                            val frac = (offset.x / size.width.toFloat().coerceAtLeast(1f)).coerceIn(0f, 1f)
                            currentSec = frac * durationSec
                        },
                        onHorizontalDrag = { change, _ ->
                            change.consume()
                            val frac = (change.position.x / size.width.toFloat().coerceAtLeast(1f)).coerceIn(0f, 1f)
                            currentSec = frac * durationSec
                        },
                        onDragEnd = {
                            player.seekTo((currentSec * 1000.0).toLong())
                            gifForSignal?.let { AlgoV3Engine.shared.recordSignal(it, AlgoV3SignalType.SCRUB_REWIND) }
                            isDragging = false
                        },
                        onDragCancel = {
                            isDragging = false
                        }
                    )
                }
        ) {
            Canvas(modifier = Modifier.fillMaxWidth().height(trackHeight)) {
                val h = size.height
                val r = CornerRadius(h / 2f, h / 2f)
                // Resting track
                drawRoundRect(
                    color = Color.White.copy(alpha = 0.16f),
                    topLeft = Offset.Zero,
                    size = Size(size.width, h),
                    cornerRadius = r
                )
                // Buffered range
                if (buffered > progress) {
                    drawRoundRect(
                        color = Color.White.copy(alpha = 0.28f),
                        topLeft = Offset.Zero,
                        size = Size(size.width * buffered, h),
                        cornerRadius = r
                    )
                }
                // Active progress fill (crisp white resting, subtle accent while scrubbing — zero vertical white stick!)
                val activeW = (size.width * progress).coerceAtLeast(0f)
                if (activeW > 0f) {
                    drawRoundRect(
                        color = if (isDragging) Theme.favorite else Color.White.copy(alpha = 0.88f),
                        topLeft = Offset.Zero,
                        size = Size(activeW, h),
                        cornerRadius = r
                    )
                }
            }
        }
    }
}

/**
 * TextureView-backed ExoPlayer surface inside AspectRatioFrameLayout.
 * Eliminates SurfaceView black-frame & detached-surface glitches inside Compose VerticalPager!
 */
private object SharedExoClients {
    val withReferer: okhttp3.OkHttpClient by lazy { buildClient(true) }
    val noReferer: okhttp3.OkHttpClient by lazy { buildClient(false) }

    private fun buildClient(includeReferer: Boolean): okhttp3.OkHttpClient =
        FapFeedApplication.sharedHttpClient.newBuilder()
            .cache(null)
            .addNetworkInterceptor { chain ->
                val req = chain.request()
                val uStr = req.url.toString()
                val rb = req.newBuilder()
                val mediaHeaders = MediaHeaders.headers(uStr, includeReferer = includeReferer)
                if (req.url.encodedPath == "/v1/pixiv/ugoira" && req.url.host == android.net.Uri.parse(LicenseManager.DEFAULT_SERVER_URL).host) {
                    val session = UserStore.shared.data.value.pixivSession.phpSessId
                    if (session.isNotBlank()) rb.header("X-Pixiv-Session", session)
                }
                if (!includeReferer) {
                    rb.removeHeader("Referer")
                }
                for ((k, v) in mediaHeaders) {
                    rb.header(k, v)
                }
                val hasCookie = !req.header("Cookie").isNullOrBlank() || !mediaHeaders["Cookie"].isNullOrBlank()
                if (!hasCookie && !uStr.contains("v.redd.it", ignoreCase = true) && !uStr.contains("boomio-cdn", ignoreCase = true)) {
                    try {
                        val cookies = CookieManager.getInstance().getCookie(uStr)
                        if (!cookies.isNullOrEmpty()) rb.header("Cookie", cookies)
                    } catch (_: Throwable) {}
                }
                chain.proceed(rb.build())
            }
            .build()
}

@OptIn(UnstableApi::class)
private val mediaCacheKeyFactory = CacheKeyFactory { dataSpec ->
    dataSpec.key?.let { return@CacheKeyFactory it }
    val uri = dataSpec.uri
    val path = uri.path ?: ""
    if (path.startsWith("/v1/media/") || path.startsWith("/v1/pixiv/")) {
        return@CacheKeyFactory uri.toString()
    }
    val queryNames = runCatching { uri.queryParameterNames }.getOrNull()
    if (queryNames.isNullOrEmpty()) {
        return@CacheKeyFactory uri.toString()
    }
    val volatileParams = setOf("expires", "validfrom", "validto", "hash", "rnd", "token", "sig", "ip")
    val kept = queryNames.filter { it.lowercase() !in volatileParams }.sorted()
    if (kept.size == queryNames.size) {
        return@CacheKeyFactory uri.toString()
    }
    val builder = uri.buildUpon().clearQuery()
    for (name in kept) {
        for (value in uri.getQueryParameters(name)) {
            builder.appendQueryParameter(name, value)
        }
    }
    builder.build().toString()
}

private fun isFaststartFallbackCandidate(url: String, gif: Gif): Boolean {
    val lower = url.lowercase()
    if (!lower.startsWith("http://") && !lower.startsWith("https://")) return false
    if (lower.startsWith(LicenseManager.DEFAULT_SERVER_URL.lowercase())) return false
    if (lower.contains(".m3u8")) return false
    val isEligibleHost = gif.isRule34Post || gif.isRule34VideoPost ||
        gif.id.startsWith("lv_ep_") || gif.id.startsWith("lv_sb_ep_") ||
        lower.contains("rule34") || lower.contains("boomio-cdn") || lower.contains("eporner")
    if (!isEligibleHost) return false
    return lower.contains(".mp4") || lower.contains("/get_file/") || lower.contains("eporner")
}

private fun prewarmMediaOnVPS(urls: List<String>, ugoiraIds: List<String>, phpSessId: String) {
    if (urls.isEmpty() && ugoiraIds.isEmpty()) return
    try {
        val payload = JSONObject().apply {
            if (urls.isNotEmpty()) put("urls", JSONArray(urls))
            if (ugoiraIds.isNotEmpty()) put("ugoiraIds", JSONArray(ugoiraIds))
            if (phpSessId.isNotEmpty()) put("phpSessId", phpSessId)
        }
        val req = Request.Builder()
            .url("${LicenseManager.DEFAULT_SERVER_URL}/v1/media/warm")
            .post(payload.toString().toRequestBody("application/json".toMediaType()))
            .build()
        FapFeedApplication.sharedHttpClient.newCall(req).execute().close()
    } catch (_: Throwable) {
    }
}

@OptIn(UnstableApi::class)
@Composable
private fun ExoTextureSurface(player: ExoPlayer, fill: Boolean, visible: Boolean) {
    key(player) {
        AndroidView(
            factory = { ctx ->
                val container = AspectRatioFrameLayout(ctx).apply {
                    layoutParams = ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
                    resizeMode = if (fill) AspectRatioFrameLayout.RESIZE_MODE_ZOOM else AspectRatioFrameLayout.RESIZE_MODE_FIT
                }
                val tv = TextureView(ctx).apply {
                    layoutParams = ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
                }
                container.addView(tv)
                player.setVideoTextureView(tv)
                val initialSize = player.videoSize
                if (initialSize.width > 0 && initialSize.height > 0) {
                    container.setAspectRatio((initialSize.width.toFloat() * initialSize.pixelWidthHeightRatio) / initialSize.height.toFloat())
                }
                val listener = object : Player.Listener {
                    override fun onVideoSizeChanged(videoSize: VideoSize) {
                        if (videoSize.width > 0 && videoSize.height > 0) {
                            container.setAspectRatio((videoSize.width.toFloat() * videoSize.pixelWidthHeightRatio) / videoSize.height.toFloat())
                        }
                    }
                }
                player.addListener(listener)
                container.tag = tv to listener
                container
            },
            update = { container ->
                container.resizeMode = if (fill) AspectRatioFrameLayout.RESIZE_MODE_ZOOM else AspectRatioFrameLayout.RESIZE_MODE_FIT
            },
            onRelease = { container ->
                @Suppress("UNCHECKED_CAST")
                val pair = container.tag as? Pair<TextureView, Player.Listener>
                if (pair != null) {
                    player.removeListener(pair.second)
                    player.clearVideoTextureView(pair.first)
                }
            },
            modifier = Modifier
                .fillMaxSize()
                .alpha(if (visible) 1f else 0.01f)
        )
    }
}

@Composable
private fun TallOrNormalImage(urls: List<String>, fill: Boolean, knownAspect: Double? = null, gifForSignal: Gif? = null) {
    val ctx = LocalContext.current
    val privacyProxy = UserStore.shared.data.collectAsState().value.settings.privacyMediaProxy
    var idx by remember(urls) { mutableIntStateOf(0) }
    var useReferer by remember(urls, idx) { mutableStateOf(true) }
    var failed by remember(urls) { mutableStateOf(false) }
    var retryNonce by remember(urls) { mutableIntStateOf(0) }
    val rawUrl = urls.getOrNull(idx)
    val activeUrl = remember(rawUrl, privacyProxy) { rawUrl?.let { MediaRoutingPrefs.routeImageUrl(it) } }

    if (failed || activeUrl == null) {
        Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier
                    .liquidGlassCapsule(tinted = true)
                    .clickable { idx = 0; useReferer = true; failed = false; retryNonce++ }
                    .padding(horizontal = 16.dp, vertical = 10.dp)
            ) {
                Icon(Icons.Default.BrokenImage, contentDescription = null, tint = Theme.accentBright, modifier = Modifier.size(18.dp))
                Text("Tap to retry", color = Color.White, fontSize = 13.sp, fontWeight = FontWeight.Bold)
            }
        }
        return
    }

    val request = remember(activeUrl, useReferer, retryNonce) {
        val rb = ImageRequest.Builder(ctx)
            .data(activeUrl)
            .size(2048, 4096)
            .precision(Precision.INEXACT)
            .crossfade(true)
        for ((k, v) in MediaHeaders.headers(activeUrl, includeReferer = useReferer)) {
            rb.addHeader(k, v)
        }
        if (!useReferer) {
            rb.addHeader("X-TT-No-Referer", "1")
        }
        rb.build()
    }

    fun handleImageError() {
        if (useReferer && !activeUrl.startsWith("file://")) {
            useReferer = false
        } else if (idx + 1 < urls.size) {
            idx += 1
            useReferer = true
        } else {
            failed = true
        }
    }

    BoxWithConstraints(
        modifier = Modifier
            .fillMaxSize()
            .pointerInput(gifForSignal?.id) {
                if (gifForSignal == null) return@pointerInput
                var reported = false
                awaitPointerEventScope {
                    while (true) {
                        val ev = awaitPointerEvent()
                        if (!reported && ev.changes.count { it.pressed } >= 2) {
                            reported = true
                            AlgoV3Engine.shared.recordSignal(gifForSignal, AlgoV3SignalType.PINCH_ZOOM)
                        }
                    }
                }
            }
    ) {
        val overflowsHeight = !fill &&
            knownAspect != null &&
            knownAspect > 0.0 &&
            (maxWidth.value / knownAspect.toFloat()) > maxHeight.value * 1.08f

        if (overflowsHeight) {
            Column(
                modifier = Modifier
                    .fillMaxSize()
                    .verticalScroll(rememberScrollState()),
                horizontalAlignment = Alignment.CenterHorizontally
            ) {
                AsyncImage(
                    model = request,
                    contentDescription = null,
                    contentScale = ContentScale.FillWidth,
                    onError = { handleImageError() },
                    modifier = Modifier.fillMaxWidth()
                )
            }
        } else {
            Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                AsyncImage(
                    model = request,
                    contentDescription = null,
                    contentScale = if (fill) ContentScale.Crop else ContentScale.Fit,
                    onError = { handleImageError() },
                    modifier = Modifier.fillMaxSize()
                )
            }
        }
    }
}

@Composable
fun FeedStateView(
    model: FeedModel,
    isEndOfFeed: Boolean = false,
    onOpenCategories: () -> Unit,
    onConnectX: () -> Unit,
    onConnectReddit: () -> Unit = {},
    onConnectPixiv: () -> Unit = {}
) {
    val isLoading by model.isLoading.collectAsState()
    val errorText by model.errorText.collectAsState()
    val src by model.source.collectAsState()
    val userData by UserStore.shared.data.collectAsState()
    val scope = rememberCoroutineScope()

    LaunchedEffect(isEndOfFeed) {
        if (isEndOfFeed && model.canLoadMore && !isLoading) model.loadMore()
    }

    Box(modifier = Modifier.fillMaxSize().background(Color.Black), contentAlignment = Alignment.Center) {
        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(14.dp),
            modifier = Modifier.padding(28.dp)
        ) {
            if (isLoading) {
                CircularProgressIndicator(color = Theme.accentBright)
                Text("Loading ${src.displayTitle}...", color = Theme.textSecondary, fontSize = 13.sp)
            } else if (isEndOfFeed) {
                Icon(Icons.Default.Autorenew, contentDescription = null, tint = Theme.accentBright, modifier = Modifier.size(40.dp))
                Text("Rotate More Videos", color = Color.White, fontSize = 19.sp, fontWeight = FontWeight.Bold)
                Text("You've reached the end of this batch.", color = Theme.textSecondary, fontSize = 13.sp)
                Button(
                    onClick = { scope.launch { model.refresh(rotateCursor = true) } },
                    colors = ButtonDefaults.buttonColors(containerColor = Theme.accent),
                    shape = RoundedCornerShape(999.dp)
                ) {
                    Text("Load Fresh Batch", fontWeight = FontWeight.Bold)
                }
            } else if (src.isXFeed && !userData.xSession.isConnected) {
                BrandLogoX(42.dp)
                Text("Connect Personal 𝕏", color = Color.White, fontSize = 20.sp, fontWeight = FontWeight.Bold)
                Text("Sign in once to stream your 𝕏 For You, Following, and Bookmarks.", color = Theme.textSecondary, fontSize = 13.sp, textAlign = TextAlign.Center)
                Button(onClick = onConnectX, colors = ButtonDefaults.buttonColors(containerColor = Theme.accent), shape = RoundedCornerShape(999.dp)) {
                    Text("Sign in with 𝕏", fontWeight = FontWeight.Bold)
                }
            } else if (src.isRedditPersonalFeed && !userData.redditSession.isConnected) {
                BrandLogoReddit(44.dp)
                Text("Connect Personal Reddit", color = Color.White, fontSize = 20.sp, fontWeight = FontWeight.Bold)
                Text("Sign in once to browse your personal Reddit Home, Popular, Saved & Upvoted feeds without affecting your regular For You.", color = Theme.textSecondary, fontSize = 13.sp, textAlign = TextAlign.Center)
                Button(onClick = onConnectReddit, colors = ButtonDefaults.buttonColors(containerColor = Theme.accent), shape = RoundedCornerShape(999.dp)) {
                    Text("Sign in with Reddit", fontWeight = FontWeight.Bold)
                }
            } else if (src.isPixivFeed && !userData.pixivSession.isConnected &&
                (src == FeedSource.PixivSub(PixivSubTab.FOLLOWING) || src == FeedSource.PixivSub(PixivSubTab.BOOKMARKS))
            ) {
                BrandLogoPixiv(44.dp)
                Text("Connect Pixiv & FANBOX", color = Color.White, fontSize = 20.sp, fontWeight = FontWeight.Bold)
                Text("Sign in once to unlock R-18 feeds, Following, Bookmarks, and FANBOX creators.", color = Theme.textSecondary, fontSize = 13.sp, textAlign = TextAlign.Center)
                Button(onClick = onConnectPixiv, colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF0096FA)), shape = RoundedCornerShape(999.dp)) {
                    Text("Sign in with Pixiv", fontWeight = FontWeight.Bold)
                }
            } else {
                Icon(Icons.Default.WifiOff, contentDescription = null, tint = Theme.textSecondary, modifier = Modifier.size(36.dp))
                Text(errorText ?: "No videos loaded.", color = Color.White, fontSize = 15.sp, textAlign = TextAlign.Center)
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    Button(
                        onClick = { scope.launch { model.refresh(rotateCursor = true) } },
                        colors = ButtonDefaults.buttonColors(containerColor = Theme.accent),
                        shape = RoundedCornerShape(999.dp)
                    ) {
                        Text("Retry", fontWeight = FontWeight.Bold)
                    }
                    OutlinedButton(onClick = onOpenCategories, shape = RoundedCornerShape(999.dp)) {
                        Text("Browse", color = Color.White)
                    }
                }
            }
        }
    }
}

@kotlin.OptIn(ExperimentalLayoutApi::class)
@Composable
fun PostMoreSheet(
    gif: Gif,
    activeDownloadGif: Gif = gif,
    isOriginalHdLoaded: Boolean = false,
    zenMode: Boolean = false,
    onToggleZenMode: () -> Unit = {},
    onLoadOriginalHd: () -> Unit = {},
    onSelectRule34Tag: (String) -> Unit,
    onSelectRule34VideoCreator: (String) -> Unit = {},
    onSelectSubreddit: (String) -> Unit,
    onSelectUser: (String) -> Unit,
    onSelectXUser: (String) -> Unit,
    onSelectOFCreator: (String, String) -> Unit,
    onSelectPixivUser: (String, String?) -> Unit = { _, _ -> },
    onSelectFanboxCreator: (String, String?) -> Unit = { _, _ -> },
    onMoreLikeThis: () -> Unit = {},
    onDislike: () -> Unit = {},
    onShare: () -> Unit,
    onDismiss: () -> Unit
) {
    val ctx = LocalContext.current
    val settings by UserStore.shared.data.collectAsState()
    val tinted = settings.settings.tintedGlass
    // R8: Store & display ALL post tags (not just first 8 truncated into title)
    val r34Tags = remember(gif.id) {
        if (!gif.isRule34Post) emptyList()
        else {
            val full = MediaMetaRegistry.fullTags(gif.id)
            if (full.isNotEmpty()) full
            else (gif.title ?: "").split(" ").map { it.removePrefix("#").trim() }.filter { it.isNotEmpty() }
        }
    }
    var selectedTagAction by remember(gif.id) { mutableStateOf<String?>(null) }
    var showTasteInspector by remember(gif.id) { mutableStateOf(false) }
    val tasteInfo = remember(gif.id, settings.algorithm.boostedTags, settings.algorithm.blockedTags) {
        SmartTasteEngine.shared.explainPost(gif, UserStore.shared.categories.value)
    }
    val originalFileUrl = remember(gif.id) { MediaMetaRegistry.originalFileUrl(gif.id) }
    val externalSourceUrl = remember(gif.id) { MediaMetaRegistry.originalSourceUrl(gif.id) }
    val qualityBadge = remember(gif.id) { MediaMetaRegistry.qualityBadge(gif.id) }
    val downloaded = OfflineManager.isDownloaded(activeDownloadGif)
    val localFile = remember(activeDownloadGif.id, downloaded) {
        OfflineManager.localMediaURL(activeDownloadGif.id)?.removePrefix("file://")?.let { File(it) }?.takeIf { it.exists() }
    }

    androidx.compose.ui.window.Dialog(
        onDismissRequest = onDismiss,
        properties = androidx.compose.ui.window.DialogProperties(usePlatformDefaultWidth = false)
    ) {
        Box(
            modifier = Modifier
                .fillMaxSize()
                .background(Color.Black.copy(alpha = 0.65f))
                .clickable(onClick = onDismiss),
            contentAlignment = Alignment.BottomCenter
        ) {
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .fillMaxHeight(0.82f)
                    .clip(RoundedCornerShape(topStart = 24.dp, topEnd = 24.dp))
                    .background(if (tinted) Color(0xFF1F0812) else Color(0xFF12080E))
                    .border(1.dp, Color.White.copy(0.14f), RoundedCornerShape(topStart = 24.dp, topEnd = 24.dp))
                    .clickable(interactionSource = remember { androidx.compose.foundation.interaction.MutableInteractionSource() }, indication = null) {}
                    .navigationBarsPadding()
                    .padding(20.dp)
            ) {
                Column(modifier = Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Post Info & Taste", color = Color.White, fontSize = 19.sp, fontWeight = FontWeight.Bold)
                Spacer(Modifier.weight(1f))
                IconButton(onClick = onDismiss) { Icon(Icons.Default.Close, contentDescription = "Close", tint = Color.White) }
            }

            gif.title?.takeIf { it.isNotBlank() }?.let { t ->
                Text(t, color = Color.White.copy(0.9f), fontSize = 13.5.sp)
            }

            // R8: Rich Post Metadata Bar (resolution, file type, score, source domain, external link)
            val metaChips = buildList {
                if ((gif.width ?: 0) > 0 && (gif.height ?: 0) > 0) add("${gif.width}×${gif.height}")
                if (!qualityBadge.isNullOrEmpty()) add(qualityBadge)
                else add(if (gif.isImage) "IMG" else "VIDEO")
                gif.upvotes?.takeIf { it > 0 }?.let { add("★ ${Gif.shortCount(it)}") }
                gif.duration?.takeIf { it > 1.0 }?.let { add(formatTime(it)) }
                gif.subreddit?.takeIf { it.isNotBlank() }?.let { add(it) }
            }
            if (metaChips.isNotEmpty()) {
                FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    metaChips.forEach { chip ->
                        Box(
                            modifier = Modifier
                                .clip(RoundedCornerShape(8.dp))
                                .background(Color.White.copy(0.10f))
                                .padding(horizontal = 8.dp, vertical = 4.dp)
                        ) {
                            Text(chip, color = Theme.textSecondary, fontSize = 11.sp, fontWeight = FontWeight.SemiBold)
                        }
                    }
                }
            }

            // Algorithm v3 (§12): Sleek quick feedback pills ("More like this" & "Not interested")
            Row(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier.fillMaxWidth()
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.Center,
                    modifier = Modifier
                        .weight(1f)
                        .clip(RoundedCornerShape(999.dp))
                        .background(Color(0xFF2E7D32).copy(alpha = 0.24f))
                        .border(0.8.dp, Color(0xFF4ADE80).copy(alpha = 0.45f), RoundedCornerShape(999.dp))
                        .clickable { onMoreLikeThis() }
                        .padding(horizontal = 12.dp, vertical = 9.dp)
                ) {
                    Icon(Icons.Default.ThumbUp, contentDescription = null, tint = Color(0xFF86EFAC), modifier = Modifier.size(15.dp))
                    Spacer(Modifier.width(6.dp))
                    Text("More like this", color = Color.White, fontSize = 12.5.sp, fontWeight = FontWeight.Bold)
                }
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.Center,
                    modifier = Modifier
                        .weight(1f)
                        .clip(RoundedCornerShape(999.dp))
                        .background(Color(0xFFB91C1C).copy(alpha = 0.22f))
                        .border(0.8.dp, Color(0xFFFF6B6B).copy(alpha = 0.45f), RoundedCornerShape(999.dp))
                        .clickable { onDislike() }
                        .padding(horizontal = 12.dp, vertical = 9.dp)
                ) {
                    Icon(Icons.Default.ThumbDown, contentDescription = null, tint = Color(0xFFFF8A8A), modifier = Modifier.size(15.dp))
                    Spacer(Modifier.width(6.dp))
                    Text("Not interested", color = Color.White, fontSize = 12.5.sp, fontWeight = FontWeight.Bold)
                }
            }

            // R4: Load Original Uncompressed HD option for Rule34 images
            if (gif.isRule34Post && gif.isImage && !originalFileUrl.isNullOrEmpty() && originalFileUrl != gif.mediaUrl && !isOriginalHdLoaded) {
                OutlinedButton(
                    onClick = onLoadOriginalHd,
                    shape = RoundedCornerShape(14.dp),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Icon(Icons.Default.Hd, contentDescription = null, tint = Color(0xFF9EE493), modifier = Modifier.size(18.dp))
                    Spacer(Modifier.width(8.dp))
                    Text("Load Original Uncompressed HD", color = Color(0xFF9EE493), fontWeight = FontWeight.Bold)
                }
            }

            // R8: External Original Source Link (Pixiv / Twitter / Patreon)
            if (!externalSourceUrl.isNullOrEmpty()) {
                OutlinedButton(
                    onClick = {
                        runCatching { ctx.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(externalSourceUrl))) }
                    },
                    shape = RoundedCornerShape(14.dp),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Icon(Icons.Default.OpenInNew, contentDescription = null, tint = Theme.accentBright, modifier = Modifier.size(16.dp))
                    Spacer(Modifier.width(8.dp))
                    Text("Open Original Source", color = Color.White, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }

            // U2: "Why am I seeing this?" Compact Taste Inspector
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .liquidGlassCard(16.dp, tinted)
                    .clickable { showTasteInspector = !showTasteInspector }
                    .padding(14.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.Default.AutoAwesome, contentDescription = null, tint = Theme.accentBright, modifier = Modifier.size(16.dp))
                    Spacer(Modifier.width(8.dp))
                    Text("Why am I seeing this?", color = Color.White, fontWeight = FontWeight.Bold, fontSize = 13.5.sp, modifier = Modifier.weight(1f))
                    Text(String.format("Score %.1f", tasteInfo.totalScore), color = Theme.accentBright, fontSize = 11.5.sp, fontWeight = FontWeight.Bold)
                    Icon(
                        if (showTasteInspector) Icons.Default.KeyboardArrowUp else Icons.Default.KeyboardArrowDown,
                        contentDescription = null,
                        tint = Theme.textSecondary,
                        modifier = Modifier.size(18.dp)
                    )
                }
                if (showTasteInspector) {
                    Text(
                        "Source: ${tasteInfo.platform.label} (×${String.format("%.2f", tasteInfo.sourceWeight)}) · Creator affinity: ${String.format("%+.1f", tasteInfo.creatorAffinity)}" +
                            if (tasteInfo.visualScore != 0.0) " · Visual: ${String.format("%+.1f", tasteInfo.visualScore)}" else "",
                        color = Theme.textSecondary,
                        fontSize = 11.5.sp
                    )
                    if (tasteInfo.matchedTags.isNotEmpty()) {
                        FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                            tasteInfo.matchedTags.forEach { (tag, weight) ->
                                val isPinned = tag in settings.algorithm.boostedTags
                                val isBlocked = tag in settings.algorithm.blockedTags
                                Row(
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                                    modifier = Modifier
                                        .clip(CircleShape)
                                        .background(if (isPinned) Theme.accent.copy(0.45f) else if (isBlocked) Color(0xFFB91C1C).copy(0.55f) else Color.White.copy(0.12f))
                                        .padding(horizontal = 8.dp, vertical = 4.dp)
                                ) {
                                    Text("#$tag ${String.format("%+.1f", weight)}", color = Color.White, fontSize = 11.sp, fontWeight = FontWeight.SemiBold)
                                    Text(
                                        "+",
                                        color = Color(0xFF8BE280),
                                        fontWeight = FontWeight.ExtraBold,
                                        fontSize = 12.sp,
                                        modifier = Modifier.clickable { UserStore.shared.addBoostedTags(tag) }.padding(horizontal = 3.dp)
                                    )
                                    Text(
                                        "−",
                                        color = Color(0xFFFFB74D),
                                        fontWeight = FontWeight.ExtraBold,
                                        fontSize = 12.sp,
                                        modifier = Modifier.clickable { SmartTasteEngine.shared.lessTag(tag) }.padding(horizontal = 3.dp)
                                    )
                                    Text(
                                        "×",
                                        color = Color(0xFFFF6B6B),
                                        fontWeight = FontWeight.ExtraBold,
                                        fontSize = 12.sp,
                                        modifier = Modifier.clickable { UserStore.shared.addBlockedTags(tag) }.padding(horizontal = 3.dp)
                                    )
                                }
                            }
                        }
                    } else {
                        Text("General discovery / exploration slot.", color = Theme.textMuted, fontSize = 11.5.sp)
                    }
                }
            }

            // Fullscreen / Hide UI quick toggle
            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier
                    .fillMaxWidth()
                    .liquidGlassCard(16.dp, tinted)
                    .clickable { onToggleZenMode() }
                    .padding(14.dp)
            ) {
                Icon(
                    if (zenMode) Icons.Default.Visibility else Icons.Default.VisibilityOff,
                    contentDescription = null,
                    tint = Theme.accentBright,
                    modifier = Modifier.size(20.dp)
                )
                Spacer(Modifier.width(10.dp))
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        if (zenMode) "Exit Fullscreen" else "Fullscreen / Hide UI",
                        color = Color.White,
                        fontWeight = FontWeight.Bold,
                        fontSize = 14.sp
                    )
                    Text(
                        "Hide all overlays for pure vertical scrolling",
                        color = Theme.textSecondary,
                        fontSize = 11.5.sp
                    )
                }
            }

            // Author / Uploader Card + Follow Toggle (R8: Fix Uploader vs Artist — don't follow R34 uploader as Reddit user!)
            val r34vCreatorId = if (gif.isRule34VideoPost) {
                MediaMetaRegistry.creatorId(gif.id)?.takeIf { it.isNotBlank() && !it.equals("rule34video", true) }
            } else null
            val r34vCreatorName = if (gif.isRule34VideoPost) {
                MediaMetaRegistry.creatorName(gif.id)?.takeIf { it.isNotBlank() && !it.equals("rule34video", true) }
            } else null
            (r34vCreatorName ?: r34vCreatorId ?: gif.author)?.takeIf { it.isNotBlank() }?.let { u ->
                val isFollowed = when {
                    gif.isOnlyFansPost -> UserStore.shared.isFollowingOFCreator(gif.onlyFansCreatorId, u)
                    gif.isXPost -> UserStore.shared.isFollowingXUser(u)
                    gif.isRule34Post || gif.isPixivPost || gif.isFanboxPost -> false
                    else -> UserStore.shared.isFollowingUser(u)
                }
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier
                        .fillMaxWidth()
                        .liquidGlassCard(16.dp, tinted)
                        .clickable {
                            when {
                                gif.isOnlyFansPost -> (gif.onlyFansCreatorId ?: u).let { onSelectOFCreator(it, u) }
                                gif.isXPost -> onSelectXUser(u)
                                gif.isFanboxPost -> {
                                    val cid = MediaMetaRegistry.creatorId(gif.id) ?: u
                                    if (cid.isNotBlank()) onSelectFanboxCreator(cid, u)
                                }
                                gif.isPixivPost -> {
                                    val uid = MediaMetaRegistry.creatorId(gif.id) ?: u
                                    if (uid.isNotBlank()) onSelectPixivUser(uid, u)
                                }
                                gif.isRule34VideoPost -> {
                                    if (r34vCreatorId != null && r34vCreatorId.all { it.isDigit() }) {
                                        onSelectUser("r34vmember:$r34vCreatorId|${r34vCreatorName ?: r34vCreatorId}")
                                    } else if (r34vCreatorId != null) {
                                        onSelectRule34VideoCreator(r34vCreatorId)
                                    }
                                }
                                gif.isRule34Post -> onSelectRule34Tag(if (!u.equals("rule34", true) && !u.equals("rule34video.com", true)) "user:$u" else "")
                                gif.id.startsWith("lv_er_") || gif.subreddit.equals("Erome", true) -> onSelectUser("erome:$u")
                                !gif.isLongVideoPost -> onSelectUser(u)
                                else -> {}
                            }
                        }
                        .padding(14.dp)
                ) {
                    Column(modifier = Modifier.weight(1f)) {
                        Text(
                            if (gif.isRule34VideoPost && (r34vCreatorName != null || r34vCreatorId != null)) "Uploaded by ${r34vCreatorName ?: r34vCreatorId}"
                            else if (gif.isRule34VideoPost) "Source: Rule34Video"
                            else if (gif.isRule34Post) "Uploader: $u"
                            else "@$u",
                            color = Color.White,
                            fontWeight = FontWeight.Bold,
                            fontSize = 14.5.sp
                        )
                        Text(
                            when {
                                gif.isRule34VideoPost && (r34vCreatorName != null || r34vCreatorId != null) -> "Tap to view uploader on Rule34Video"
                                gif.isRule34VideoPost -> "Rule34Video catalog"
                                gif.isRule34Post -> "Tap to browse uploads (not artist tag)"
                                else -> "Tap to open profile"
                            },
                            color = Theme.textSecondary,
                            fontSize = 11.5.sp
                        )
                    }
                    if (!gif.isRule34Post && !gif.isLongVideoPost && !gif.isPixivPost && !gif.isFanboxPost) {
                        Box(
                            modifier = Modifier
                                .liquidGlassCapsule(tinted, active = isFollowed)
                                .clickable {
                                    val willFollow = !isFollowed
                                    when {
                                        gif.isOnlyFansPost -> (gif.onlyFansCreatorId ?: u).let { UserStore.shared.toggleFollowOFCreator(it, u, null) }
                                        gif.isXPost -> UserStore.shared.toggleFollowXUser(u)
                                        else -> UserStore.shared.toggleFollowUser(u)
                                    }
                                    UserStore.shared.recordFollowSignal(gif, willFollow)
                                }
                                .padding(horizontal = 12.dp, vertical = 6.dp)
                        ) {
                            Text(if (isFollowed) "Following" else "Follow", color = Color.White, fontSize = 12.sp, fontWeight = FontWeight.Bold)
                        }
                    }
                }
            }

            // Subreddit Card + Join/Joined Toggle
            gif.subreddit?.takeIf { it.isNotBlank() && !gif.isLongVideoPost && !gif.isRule34Post && !gif.isPixivPost && !gif.isFanboxPost }?.let { sub ->
                val joined = UserStore.shared.isFollowingSubreddit(sub)
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier
                        .fillMaxWidth()
                        .liquidGlassCard(16.dp, tinted)
                        .clickable { onSelectSubreddit(sub) }
                        .padding(14.dp)
                ) {
                    Column(modifier = Modifier.weight(1f)) {
                        Text("r/$sub", color = Color.White, fontWeight = FontWeight.Bold, fontSize = 14.5.sp)
                        Text("Open subreddit feed", color = Theme.textSecondary, fontSize = 11.5.sp)
                    }
                    Box(
                        modifier = Modifier
                            .liquidGlassCapsule(tinted, active = joined)
                            .clickable {
                                val willFollow = !joined
                                UserStore.shared.toggleFollowSubreddit(sub)
                                UserStore.shared.recordFollowSignal(gif, willFollow)
                            }
                            .padding(horizontal = 12.dp, vertical = 6.dp)
                    ) {
                        Text(if (joined) "Joined" else "Join", color = Color.White, fontSize = 12.sp, fontWeight = FontWeight.Bold)
                    }
                }
            }

            // Offline Vault Download / Export Card
            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier
                    .fillMaxWidth()
                    .liquidGlassCard(16.dp, tinted)
                    .clickable { OfflineManager.toggleDownload(activeDownloadGif) }
                    .padding(14.dp)
            ) {
                Icon(if (downloaded) Icons.Default.CheckCircle else Icons.Default.Download, contentDescription = null, tint = if (downloaded) Color(0xFF4ADE80) else Color.White)
                Spacer(Modifier.width(10.dp))
                Column(modifier = Modifier.weight(1f)) {
                    Text(if (downloaded) "Saved in Offline Vault" else "Download to Offline Vault", color = Color.White, fontWeight = FontWeight.Bold, fontSize = 14.sp)
                    Text(if (downloaded) "Tap to remove offline copy" else "Watch anytime without internet", color = Theme.textSecondary, fontSize = 11.5.sp)
                }
            }

            if (localFile != null) {
                OutlinedButton(
                    onClick = { ShareService.shareLocalFileWithChooser(ctx, localFile) },
                    shape = RoundedCornerShape(14.dp),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Icon(Icons.Default.Share, contentDescription = null, tint = Color.White, modifier = Modifier.size(16.dp))
                    Spacer(Modifier.width(8.dp))
                    Text("Export Downloaded File", color = Color.White, fontWeight = FontWeight.Bold)
                }
            }

            // R8: ALL Rule34 tags with 1-tap +Include / -Exclude / Search / Bookmark
            if (r34Tags.isNotEmpty()) {
                Text("ALL RULE34 TAGS (${r34Tags.size})", color = Color(0xFF9EE493), fontSize = 11.sp, fontWeight = FontWeight.Bold)
                selectedTagAction?.let { activeTag ->
                    val isSaved = UserStore.shared.isSavedRule34Tag(activeTag)
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        modifier = Modifier
                            .fillMaxWidth()
                            .liquidGlassCard(12.dp, tinted)
                            .padding(horizontal = 10.dp, vertical = 8.dp)
                    ) {
                        Text("#$activeTag", color = Color.White, fontWeight = FontWeight.Bold, fontSize = 12.sp, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                        Text("Search", color = Color(0xFF9EE493), fontWeight = FontWeight.Bold, fontSize = 11.5.sp, modifier = Modifier.clickable { onSelectRule34Tag(activeTag) }.padding(horizontal = 4.dp))
                        Text("+Boost", color = Color(0xFF60A5FA), fontWeight = FontWeight.Bold, fontSize = 11.5.sp, modifier = Modifier.clickable { UserStore.shared.addBoostedTags(activeTag); selectedTagAction = null }.padding(horizontal = 4.dp))
                        Text("-Hide", color = Color(0xFFFF6B6B), fontWeight = FontWeight.Bold, fontSize = 11.5.sp, modifier = Modifier.clickable { UserStore.shared.addBlockedTags(activeTag); selectedTagAction = null }.padding(horizontal = 4.dp))
                        Text(if (isSaved) "★" else "☆", color = Color(0xFFFACC15), fontSize = 15.sp, modifier = Modifier.clickable { UserStore.shared.toggleSavedRule34Tag(activeTag) }.padding(horizontal = 4.dp))
                    }
                }
                FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    for (t in r34Tags) {
                        val isSelected = selectedTagAction == t
                        Box(
                            modifier = Modifier
                                .liquidGlassCapsule(tinted = tinted, active = isSelected)
                                .clickable { selectedTagAction = if (isSelected) null else t }
                                .padding(horizontal = 10.dp, vertical = 5.dp)
                        ) {
                            Text("#$t", color = Color.White, fontSize = 11.5.sp)
                        }
                    }
                }
            }

            Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
                Button(
                    onClick = onMoreLikeThis,
                    colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF2E7D32)),
                    shape = RoundedCornerShape(14.dp),
                    modifier = Modifier.weight(1f)
                ) {
                    Icon(Icons.Default.ThumbUp, contentDescription = null, modifier = Modifier.size(15.dp))
                    Spacer(Modifier.width(6.dp))
                    Text("More Like This", fontWeight = FontWeight.Bold, fontSize = 12.5.sp)
                }
                Button(
                    onClick = onShare,
                    colors = ButtonDefaults.buttonColors(containerColor = Theme.accent),
                    shape = RoundedCornerShape(14.dp),
                    modifier = Modifier.weight(1f)
                ) {
                    Text("Share Drop", fontWeight = FontWeight.Bold, fontSize = 12.5.sp)
                }
            }

            OutlinedButton(
                onClick = {
                    UserStore.shared.recordShareSignal(gif)
                    val send = Intent(Intent.ACTION_SEND).apply {
                        type = "text/plain"
                        putExtra(Intent.EXTRA_TEXT, gif.webURL)
                    }
                    ctx.startActivity(Intent.createChooser(send, "Share Original Link"))
                },
                shape = RoundedCornerShape(14.dp),
                modifier = Modifier.fillMaxWidth()
            ) {
                Text("Share Original Post Link", color = Color.White)
            }

            OutlinedButton(
                onClick = onDislike,
                shape = RoundedCornerShape(14.dp),
                modifier = Modifier.fillMaxWidth()
            ) {
                Icon(Icons.Default.ThumbDown, contentDescription = null, tint = Color(0xFFFF6B6B), modifier = Modifier.size(16.dp))
                Spacer(Modifier.width(8.dp))
                Text("Not Interested · Feedback Options", color = Color(0xFFFF6B6B), fontWeight = FontWeight.Bold)
            }
                }
            }
        }
    }
}

// U1: In-feed Granular "More Like This" & "Not Interested" Sheet
@kotlin.OptIn(ExperimentalLayoutApi::class)
@Composable
fun GranularFeedbackSheet(
    gif: Gif,
    tinted: Boolean,
    onMoreLikeThis: () -> Unit,
    onLessTag: (String) -> Unit,
    onHideCreator: () -> Unit,
    onFullDislike: () -> Unit,
    onJustSkip: () -> Unit,
    onDismiss: () -> Unit
) {
    val tags = remember(gif.id) {
        SmartTasteEngine.extractDirectTagsOnly(gif, UserStore.shared.categories.value).take(6)
    }
    androidx.compose.ui.window.Dialog(
        onDismissRequest = onDismiss,
        properties = androidx.compose.ui.window.DialogProperties(usePlatformDefaultWidth = false)
    ) {
        Box(
            modifier = Modifier
                .fillMaxSize()
                .background(Color.Black.copy(alpha = 0.62f))
                .clickable(onClick = onDismiss),
            contentAlignment = Alignment.BottomCenter
        ) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(topStart = 24.dp, topEnd = 24.dp))
                    .background(if (tinted) Color(0xFF1F0812) else Color(0xFF12080E))
                    .border(1.dp, Color.White.copy(0.14f), RoundedCornerShape(topStart = 24.dp, topEnd = 24.dp))
                    .clickable(interactionSource = remember { androidx.compose.foundation.interaction.MutableInteractionSource() }, indication = null) {}
                    .navigationBarsPadding()
                    .padding(20.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("Tune Feed", color = Color.White, fontSize = 18.sp, fontWeight = FontWeight.Bold, modifier = Modifier.weight(1f))
                    IconButton(onClick = onDismiss) { Icon(Icons.Default.Close, contentDescription = "Close", tint = Color.White) }
                }

                Button(
                    onClick = onMoreLikeThis,
                    colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF2E7D32)),
                    shape = RoundedCornerShape(14.dp),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Icon(Icons.Default.ThumbUp, contentDescription = null, modifier = Modifier.size(16.dp))
                    Spacer(Modifier.width(8.dp))
                    Text("More Like This (Boost Tags & Vibe)", fontWeight = FontWeight.Bold)
                }

                if (tags.isNotEmpty()) {
                    Text("SHOW LESS OF A TAG", color = Theme.textSecondary, fontSize = 11.sp, fontWeight = FontWeight.Bold)
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        tags.forEach { t ->
                            Box(
                                modifier = Modifier
                                    .liquidGlassCapsule(tinted)
                                    .clickable { onLessTag(t) }
                                    .padding(horizontal = 12.dp, vertical = 6.dp)
                            ) {
                                Text("Less #$t", color = Color(0xFFFFB74D), fontSize = 12.sp, fontWeight = FontWeight.Bold)
                            }
                        }
                    }
                }

                if (!gif.author.isNullOrBlank()) {
                    OutlinedButton(
                        onClick = onHideCreator,
                        shape = RoundedCornerShape(14.dp),
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Icon(Icons.Default.PersonOff, contentDescription = null, tint = Color(0xFFFFB74D), modifier = Modifier.size(16.dp))
                        Spacer(Modifier.width(8.dp))
                        Text("Hide Creator @${gif.author}", color = Color.White, fontWeight = FontWeight.SemiBold)
                    }
                }

                OutlinedButton(
                    onClick = onFullDislike,
                    shape = RoundedCornerShape(14.dp),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Icon(Icons.Default.ThumbDown, contentDescription = null, tint = Color(0xFFFF6B6B), modifier = Modifier.size(16.dp))
                    Spacer(Modifier.width(8.dp))
                    Text("Not Interested (Hide Clip & Downrank)", color = Color(0xFFFF6B6B), fontWeight = FontWeight.Bold)
                }

                TextButton(
                    onClick = onJustSkip,
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Text("Just Skip This Clip", color = Theme.textSecondary, fontWeight = FontWeight.SemiBold)
                }
            }
        }
    }
}

private fun formatTime(sec: Double): String {
    val s = sec.toInt().coerceAtLeast(0)
    return "${s / 60}:${(s % 60).toString().padStart(2, '0')}"
}

private val framePreviewLock = Any()

private fun fetchFramePreview(url: String, seconds: Double): Bitmap? {
    if (url.contains(".m3u8", ignoreCase = true)) return null
    return synchronized(framePreviewLock) {
        val mmr = MediaMetadataRetriever()
        try {
            if (url.startsWith("file://")) mmr.setDataSource(url.removePrefix("file://"))
            else mmr.setDataSource(url, MediaHeaders.headers(url))
            val timeUs = (seconds * 1_000_000).toLong()
            if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.O_MR1) {
                mmr.getScaledFrameAtTime(timeUs, MediaMetadataRetriever.OPTION_CLOSEST_SYNC, 224, 312)
            } else {
                mmr.getFrameAtTime(timeUs, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
            }
        } catch (_: Throwable) {
            null
        } finally {
            try { mmr.release() } catch (_: Throwable) {}
        }
    }
}
