package com.bella.tinytiny

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.drop
import okhttp3.Request
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.concurrent.ConcurrentHashMap
import kotlin.coroutines.coroutineContext
import kotlin.random.Random

object SourceHealthRouter {
    private const val REFRESH_INTERVAL_MS = 5 * 60_000L
    private val status = ConcurrentHashMap<String, Boolean>()
    @Volatile private var lastRefreshAtMs: Long = 0L

    fun isHealthy(name: String): Boolean = status[name.lowercase()] ?: true

    suspend fun refreshIfNeeded() {
        val now = System.currentTimeMillis()
        if (now - lastRefreshAtMs < REFRESH_INTERVAL_MS) return
        lastRefreshAtMs = now
        withContext(Dispatchers.IO) {
            try {
                val req = Request.Builder()
                    .url("${LicenseManager.DEFAULT_SERVER_URL}/v1/health/sources")
                    .get()
                    .build()
                FapFeedApplication.sharedHttpClient.newCall(req).execute().use { resp ->
                    if (!resp.isSuccessful) return@withContext
                    val raw = resp.body?.string()?.trim() ?: return@withContext
                    if (raw.startsWith("[")) {
                        parseSourceArray(JSONArray(raw))
                    } else if (raw.startsWith("{")) {
                        val root = JSONObject(raw)
                        val sourcesArr = root.optJSONArray("sources")
                        val sourcesObj = root.optJSONObject("sources")
                        when {
                            sourcesArr != null -> parseSourceArray(sourcesArr)
                            sourcesObj != null -> parseSourceObject(sourcesObj)
                            else -> parseSourceObject(root)
                        }
                    }
                }
            } catch (_: Throwable) {
                // Fail open
            }
        }
    }

    private fun parseSourceArray(arr: JSONArray) {
        for (i in 0 until arr.length()) {
            val item = arr.optJSONObject(i) ?: continue
            val name = item.optString("name", "").trim().lowercase()
            if (name.isNotEmpty()) {
                status[name] = item.optBoolean("ok", true)
            }
        }
    }

    private fun parseSourceObject(obj: JSONObject) {
        val keys = obj.keys()
        while (keys.hasNext()) {
            val key = keys.next()
            val v = obj.opt(key)
            when (v) {
                is Boolean -> status[key.trim().lowercase()] = v
                is JSONObject -> {
                    if (v.has("ok")) {
                        status[key.trim().lowercase()] = v.optBoolean("ok", true)
                    }
                }
            }
        }
    }
}

// Exact iOS order: HOT, NEW, TOP
enum class FeedSort(val rawValue: String, val label: String) {
    HOT("hot", "Hot"),
    NEW("new", "New"),
    TOP("top", "Top")
}

enum class FollowingPlatformFilter {
    ALL, X, REDDIT, RULE34, ONLYFANS, PIXIV
}

sealed class FeedSource {
    data object ForYou : FeedSource()
    data object Following : FeedSource()
    data class Category(val name: String) : FeedSource()
    data class Subreddit(val name: String) : FeedSource()
    data class User(val name: String) : FeedSource()
    data object XForYou : FeedSource()
    data object XFollowing : FeedSource()
    data object XBookmarks : FeedSource()
    data object XLikes : FeedSource()
    data object XImages : FeedSource()
    data class XSearch(val query: String) : FeedSource()
    data class XUser(val handle: String) : FeedSource()
    data object RedditHome : FeedSource()
    data object RedditPopular : FeedSource()
    data object RedditSaved : FeedSource()
    data object RedditUpvoted : FeedSource()
    data class Rule34(
        val tag: String = "",
        val subTab: Rule34SubTab = Rule34SubTab.ALL,
        val soundOnly: Boolean = false,
        val minScore: Int = 0
    ) : FeedSource()
    data class Rule34VideoMember(val memberId: String, val displayName: String) : FeedSource()
    data object OFForYou : FeedSource()
    data object OFTrending : FeedSource()
    data object OFLatest : FeedSource()
    data object OFDMs : FeedSource()
    data class OFCreator(val id: String, val handle: String, val displayName: String? = null) : FeedSource()
    data class OFSearch(val query: String) : FeedSource()
    data class LongVideos(val site: LongVideoSite) : FeedSource()
    data class LongSearch(val site: LongVideoSite, val query: String) : FeedSource()
    data class EromeUser(val username: String) : FeedSource()
    data class PixivSub(val subTab: PixivSubTab) : FeedSource()
    data class PixivSearch(val query: String) : FeedSource()
    data class PixivUser(val userId: String, val displayName: String? = null) : FeedSource()
    data class FanboxCreator(val creatorId: String, val displayName: String? = null) : FeedSource()
    data class MultiSearch(val query: String) : FeedSource()
    data class CustomList(val title: String) : FeedSource()

    val isList: Boolean get() = this is CustomList
    val isXFeed: Boolean get() = this is XForYou || this is XFollowing || this is XBookmarks || this is XLikes || this is XImages || this is XSearch || this is XUser
    val isRedditPersonalFeed: Boolean get() = this is RedditHome || this is RedditPopular || this is RedditSaved || this is RedditUpvoted
    val isRule34Feed: Boolean get() = this is Rule34
    val isOFFeed: Boolean get() = this is OFForYou || this is OFTrending || this is OFLatest || this is OFDMs || this is OFCreator || this is OFSearch
    val isLongVideoFeed: Boolean get() = this is LongVideos || this is LongSearch
    val isPixivFeed: Boolean get() = this is PixivSub || this is PixivSearch || this is PixivUser || this is FanboxCreator

    // R5: Don't treat specific non-empty Rule34 tag searches or Saved Tags as infinite sources
    val isInfiniteSource: Boolean
        get() = this is ForYou || this is RedditHome ||
            (this is Rule34 && tag.trim().isEmpty() && subTab != Rule34SubTab.SAVED) ||
            this is LongVideos || this is OFForYou ||
            this is OFTrending || this is OFLatest || this is OFDMs || this is XForYou ||
            (this is PixivSub && subTab != PixivSubTab.BOOKMARKS)

    val isDiscoverySource: Boolean
        get() = when (this) {
            is ForYou, is RedditHome, is XForYou, is Category, is Rule34, is OFForYou,
            is OFTrending, is OFLatest, is OFDMs, is LongVideos, is PixivSub -> true
            else -> false
        }

    val displayTitle: String
        get() = when (this) {
            is ForYou -> "For You"
            is Following -> "Following"
            is Category -> if (name == "BigTits") "Big Tits" else if (name == "Rule34") "Rule 34" else name
            is Subreddit -> "r/$name"
            is User -> "u/$name"
            is XForYou -> "𝕏 For You"
            is XFollowing -> "𝕏 Following"
            is XBookmarks -> "𝕏 Bookmarks"
            is XLikes -> "𝕏 Likes"
            is XImages -> "𝕏 Images"
            is XSearch -> "𝕏: $query"
            is XUser -> "@${handle.replace("@", "")}"
            is RedditHome -> "Reddit Home"
            is RedditPopular -> "Reddit Following"
            is RedditSaved -> "Reddit Saved"
            is RedditUpvoted -> "Reddit Upvoted"
            is Rule34 -> {
                val trimmed = tag.trim()
                if (trimmed.isEmpty()) {
                    if (subTab == Rule34SubTab.ALL) "Rule34" else "Rule34 · ${subTab.label}"
                } else {
                    val parts = trimmed.split(Regex("\\s+"))
                    val userPart = parts.firstOrNull { it.lowercase().startsWith("user:") }
                    if (userPart != null) {
                        val artist = userPart.drop(5)
                        val extra = parts.filterNot { it.lowercase().startsWith("user:") }.joinToString(" ")
                        if (extra.isEmpty()) "@$artist" else "@$artist · $extra"
                    } else {
                        trimmed
                    }
                }
            }
            is Rule34VideoMember -> displayName.ifBlank { "Member #$memberId" }
            is OFForYou -> "OF For You"
            is OFTrending -> "OF Trending"
            is OFLatest -> "OF Latest"
            is OFDMs -> "OF DMs"
            is OFCreator -> {
                val clean = handle.replace("@", "")
                if (!displayName.isNullOrEmpty()) "$displayName (@$clean)" else "OF @$clean"
            }
            is OFSearch -> "OF: $query"
            is LongVideos -> if (site == LongVideoSite.ALL) "Long Videos" else site.displayTitle
            is LongSearch -> if (site == LongVideoSite.ALL) "Long: $query" else "${site.displayTitle}: $query"
            is EromeUser -> "@$username"
            is PixivSub -> if (subTab == PixivSubTab.FANBOX) "Pixiv FANBOX" else "Pixiv · ${subTab.label}"
            is PixivSearch -> "Pixiv: $query"
            is PixivUser -> displayName?.takeIf { it.isNotBlank() }?.let { "Pixiv · $it" } ?: "Pixiv #$userId"
            is FanboxCreator -> displayName?.takeIf { it.isNotBlank() }?.let { "FANBOX · $it" } ?: "FANBOX @$creatorId"
            is MultiSearch -> "Search: $query"
            is CustomList -> title
        }

    // Exact iOS swipeKey parity so savedCursors & recentFeeds work cross-platform!
    val swipeKey: Pair<String, String>
        get() = when (this) {
            is ForYou -> "foryou" to "foryou"
            is Following -> "following" to "following"
            is Category -> "category" to name
            is Subreddit -> "subreddit" to name
            is User -> "user" to name
            is XForYou -> "xforyou" to "xforyou"
            is XFollowing -> "xfollowing" to "xfollowing"
            is XBookmarks -> "xbookmarks" to "xbookmarks"
            is XLikes -> "xlikes" to "xlikes"
            is XImages -> "ximages" to "ximages"
            is XSearch -> "xsearch" to query
            is XUser -> "xuser" to handle
            is RedditHome -> "reddithome" to "reddithome"
            is RedditPopular -> "redditpopular" to "redditpopular"
            is RedditSaved -> "redditsaved" to "redditsaved"
            is RedditUpvoted -> "redditupvoted" to "redditupvoted"
            is Rule34 -> "rule34" to "${subTab.rawValue}:${tag.ifEmpty { "all" }}"
            is Rule34VideoMember -> "r34vmember" to memberId
            is OFForYou -> "offoryou" to "offoryou"
            is OFTrending -> "oftrending" to "oftrending"
            is OFLatest -> "oflatest" to "oflatest"
            is OFDMs -> "ofdms" to "ofdms"
            is OFCreator -> "ofcreator" to "$id|${handle.replace("@", "")}"
            is OFSearch -> "ofsearch" to query
            is LongVideos -> "longvideos" to site.rawValue
            is LongSearch -> "longsearch" to "${site.rawValue}:$query"
            is EromeUser -> "eromeuser" to username
            is PixivSub -> "pixiv" to subTab.key
            is PixivSearch -> "pixivsearch" to query
            is PixivUser -> "pixivuser" to userId
            is FanboxCreator -> "fanboxcreator" to creatorId
            is MultiSearch -> "multisearch" to query
            is CustomList -> "list" to title
        }
}

class FeedModel(
    initialSource: FeedSource,
    initialItems: List<Gif> = emptyList()
) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    @Volatile private var loadGen: Int = 0
    private var mixPersonalRedditCursor: String? = null
    private val preResolving = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()
    private var tailJob: kotlinx.coroutines.Job? = null

    fun close() {
        loadGen++
        activeJob?.cancel()
        scope.coroutineContext[kotlinx.coroutines.Job]?.cancel()
    }

    val source = MutableStateFlow(initialSource)
    val sort = MutableStateFlow(FeedSort.HOT)
    val followingPlatformFilter = MutableStateFlow(FollowingPlatformFilter.ALL)
    val items = MutableStateFlow<List<Gif>>(initialItems)
    val isLoading = MutableStateFlow(false)
    val isSwitching = MutableStateFlow(false)
    val errorText = MutableStateFlow<String?>(null)

    private var afterCursor: String? = null
    private var mixOfCursor: String? = null
    private var mixR34Cursor: String? = null
    private var mixXCursor: String? = null
    private var mixLongCursor: String? = null
    private var mixPixivCursor: String? = null
    private var mixFanboxCursor: String? = null
    private val _canLoadMore = MutableStateFlow(initialSource !is FeedSource.CustomList)
    val canLoadMoreFlow: StateFlow<Boolean> = _canLoadMore.asStateFlow()

    private var hasMore: Boolean = initialSource !is FeedSource.CustomList
        set(value) {
            field = value
            _canLoadMore.value = source.value !is FeedSource.CustomList && value
        }
    private var emptyPageStreak = 0
    private var usingSeenFallback = false
    private var lastAppearedIndex = 0
    private var followingRoundRobin = 0
    private val followingCursors = mutableMapOf<String, String>()
    // A4: Per-tag / per-subreddit pagination cursors so Reddit Taste & Home paginate into fresh pages
    private val tasteCursors = java.util.concurrent.ConcurrentHashMap<String, String>()

    private val ids = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()
    private val mediaKeys = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()
    private val seenSimKeys = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()
    private var activeJob: Job? = null
    private var lastBatchSize: Int = 0
    private var lastBatchAnchorIndex: Int = 0

    val currentCursor: String? get() = afterCursor
    val canLoadMore: Boolean get() = source.value !is FeedSource.CustomList && hasMore

    private fun supportsV3Rerank(src: FeedSource): Boolean = when (src) {
        is FeedSource.ForYou, is FeedSource.XForYou, is FeedSource.RedditHome,
        is FeedSource.Rule34, is FeedSource.LongVideos, is FeedSource.OFForYou -> !src.isPixivFeed
        else -> false
    }

    fun saveInstantStartSnapshot() {
        if (source.value !is FeedSource.ForYou) return
        val cur = items.value
        if (cur.isEmpty()) return
        val start = (lastAppearedIndex + 1).coerceIn(0, cur.size)
        val upcoming = cur.subList(start, minOf(cur.size, start + 8))
        if (upcoming.isNotEmpty()) {
            AlgoV3Engine.shared.saveInstantStartSnapshot(upcoming)
        }
    }

    private fun isAllowedByForYouSources(post: Gif, fy: ForYouSourceSettings): Boolean {
        val pixiv = UserStore.shared.data.value.pixivSession
        return when {
            post.isFanboxPost -> fy.includeFanbox && pixiv.isConnected && pixiv.mixIntoForYou && pixiv.fanboxSessId.isNotEmpty()
            post.isPixivPost -> fy.includePixiv && pixiv.isConnected && pixiv.mixIntoForYou && pixiv.phpSessId.isNotEmpty()
            post.isEromePost -> fy.includeErome
            post.isRule34VideoPost -> fy.includeRule34Video
            post.isRule34Post -> fy.includeRule34
            post.isLongVideoPost -> fy.includeLongVideos
            post.isOnlyFansPost -> fy.includeOnlyFans
            post.isXPost -> fy.includeX
            else -> fy.includeReddit
        }
    }

    init {
        if (initialItems.isNotEmpty()) {
            recordDedupKeys(initialItems)
        } else if (!initialSource.isList) {
            // Phase 2: Instant-Start Snapshot (< 300ms cold start for ForYou while fresh batch loads behind)
            if (initialSource is FeedSource.ForYou) {
                val fy = SmartTasteEngine.shared.state.value.sourceSettings
                val snap = AlgoV3Engine.shared.loadInstantStartSnapshot().filter {
                    it.hasPlayableMedia &&
                        !UserStore.shared.isSeen(it) &&
                        !UserStore.shared.isBlockedByAlgorithm(it) &&
                        isAllowedByForYouSources(it, fy)
                }
                if (snap.isNotEmpty()) {
                    items.value = snap
                    recordDedupKeys(snap)
                }
            }
            val key = cursorKey(initialSource, sort.value)
            val initGen = loadGen
            scope.launch {
                val cached = loadDiskCache(key)
                if (loadGen == initGen && source.value == initialSource && items.value.isEmpty() && cached.isNotEmpty()) {
                    val keepSeen = isProfileOrSearch(initialSource)
                    val fy = SmartTasteEngine.shared.state.value.sourceSettings
                    val filtered = cached.filter {
                        (keepSeen || !UserStore.shared.isSeen(it)) &&
                            (keepSeen || !UserStore.shared.isBlockedByAlgorithm(it)) &&
                            (initialSource !is FeedSource.ForYou || isAllowedByForYouSources(it, fy))
                    }
                    if (filtered.isNotEmpty()) {
                        items.value = filtered
                        recordDedupKeys(filtered)
                    }
                }
            }
        }
        // Live-purge disabled platforms from For You & clear snapshot whenever Settings change
        scope.launch {
            SmartTasteEngine.shared.state.map { it.sourceSettings }.distinctUntilChanged().drop(1).collect { fy ->
                AlgoV3Engine.shared.clearInstantStartSnapshot()
                if (source.value is FeedSource.ForYou) {
                    val cur = items.value
                    val filtered = cur.filter { isAllowedByForYouSources(it, fy) }
                    if (filtered.size != cur.size) {
                        items.value = filtered
                    }
                }
            }
        }
        // Phase 1 & 2: Live Queue Re-Ranking with Locked Window (current + 2), Mood Drift Top-Up, and More Like This injection
        scope.launch {
            AlgoV3Engine.shared.queueEvents.collect { ev ->
                val src = source.value
                if (!supportsV3Rerank(src) || !AlgoV3Engine.shared.isEnabled) return@collect
                when (ev) {
                    is AlgoV3QueueEvent.RerankTail -> applyLiveQueueRerankLockedWindow()
                    is AlgoV3QueueEvent.MoodDriftTopUp -> {
                        if (src is FeedSource.ForYou) performMoodDriftTopUp(ev.limit)
                    }
                    is AlgoV3QueueEvent.InjectMoreLikeThis -> injectMoreLikeThisIntoTail(ev.anchor)
                }
            }
        }
    }

    private fun applyLiveQueueRerankLockedWindow() {
        val src = source.value
        val cur = items.value
        // Locked window: NEVER touch 0..current+2
        val lockedEnd = (lastAppearedIndex + 3).coerceIn(0, cur.size)
        if (cur.size - lockedEnd < 2) return
        val generation = loadGen
        val anchorIdx = lastAppearedIndex
        tailJob?.cancel()
        tailJob = scope.launch {
            val head = cur.subList(0, lockedEnd)
            val tail = cur.subList(lockedEnd, cur.size)
            val rerankedTail = withContext(Dispatchers.Default) {
                AlgoV3Engine.shared.rankAndCompose(tail, isForYou = src is FeedSource.ForYou, isLiveRerank = true)
            }
            if (generation == loadGen && items.value === cur && anchorIdx == lastAppearedIndex && rerankedTail.isNotEmpty()) {
                items.value = head + rerankedTail
                saveInstantStartSnapshot()
            }
        }
    }

    private fun injectMoreLikeThisIntoTail(anchor: Gif) {
        val src = source.value
        val cur = items.value
        val lockedEnd = (lastAppearedIndex + 3).coerceIn(0, cur.size)
        if (cur.size - lockedEnd >= 2) {
            val generation = loadGen
            val anchorIdx = lastAppearedIndex
            tailJob?.cancel()
            tailJob = scope.launch {
                val head = cur.subList(0, lockedEnd)
                val tail = cur.subList(lockedEnd, cur.size)
                val reordered = withContext(Dispatchers.Default) {
                    val closest = AlgoV3Engine.shared.findClosestMatches(anchor, tail, limit = 5)
                    val closestIds = closest.mapTo(HashSet(closest.size)) { it.id }
                    val rest = tail.filterNot { it.id in closestIds }
                    val rankedRest = AlgoV3Engine.shared.rankAndCompose(rest, isForYou = src is FeedSource.ForYou, isLiveRerank = true)
                    closest + rankedRest
                }
                if (generation == loadGen && items.value === cur && anchorIdx == lastAppearedIndex) {
                    items.value = head + reordered
                    saveInstantStartSnapshot()
                }
            }
        }
        if (src is FeedSource.ForYou) {
            performMoodDriftTopUp(limit = 15)
        }
    }

    private fun performMoodDriftTopUp(limit: Int) {
        val generation = loadGen
        val src = source.value
        if (src !is FeedSource.ForYou) return
        scope.launch(Dispatchers.IO) {
            val fresh = AlgoV3Engine.shared.fetchForYouV2(limit = limit)
            if (fresh.isEmpty() || generation != loadGen || source.value !is FeedSource.ForYou) return@launch
            val fy = SmartTasteEngine.shared.state.value.sourceSettings
            val clean = fresh.filter { post ->
                post.hasPlayableMedia &&
                    isAllowedByForYouSources(post, fy) &&
                    post.id !in ids &&
                    post.canonicalDedupeKey !in mediaKeys &&
                    !UserStore.shared.isSeen(post) &&
                    !UserStore.shared.isBlockedByAlgorithm(post) &&
                    !AlgoV3Engine.shared.isCrossSourceVisualDuplicate(post)
            }
            if (clean.isEmpty()) return@launch
            withContext(Dispatchers.Main.immediate) {
                if (generation != loadGen || source.value !is FeedSource.ForYou) return@withContext
                val cur = items.value
                val lockedEnd = (lastAppearedIndex + 3).coerceIn(0, cur.size)
                val head = cur.subList(0, lockedEnd)
                val existingTail = cur.subList(lockedEnd, cur.size)
                val merged = withContext(Dispatchers.Default) {
                    AlgoV3Engine.shared.rankAndCompose((clean + existingTail).distinctBy { it.id }, isForYou = true, isLiveRerank = true)
                }
                if (generation == loadGen && items.value === cur) {
                    recordDedupKeys(clean)
                    items.value = head + merged
                    saveInstantStartSnapshot()
                }
            }
        }
    }

    private fun recordDedupKeys(list: List<Gif>) {
        for (g in list) {
            ids.add(g.id)
            mediaKeys.add(g.canonicalDedupeKey)
            g.contentSimilarityKey?.let { seenSimKeys.add(it) }
        }
    }

    private fun cursorKey(src: FeedSource, s: FeedSort): String {
        val (k, n) = src.swipeKey
        return "$k:${n.lowercase()}:${s.rawValue}"
    }

    private fun isProfileOrSearch(src: FeedSource): Boolean = when (src) {
        is FeedSource.XUser, is FeedSource.XSearch, is FeedSource.XBookmarks, is FeedSource.XLikes,
        is FeedSource.RedditSaved, is FeedSource.RedditUpvoted,
        is FeedSource.OFCreator, is FeedSource.OFSearch,
        is FeedSource.PixivSearch, is FeedSource.PixivUser, is FeedSource.FanboxCreator,
        is FeedSource.User, is FeedSource.Subreddit, is FeedSource.LongSearch, is FeedSource.EromeUser, is FeedSource.Rule34VideoMember -> true
        is FeedSource.PixivSub -> src.subTab == PixivSubTab.BOOKMARKS
        is FeedSource.Rule34 -> src.tag.trim().isNotEmpty()
        else -> false
    }

    fun switchSource(
        newSource: FeedSource,
        initialItems: List<Gif> = emptyList(),
        cursor: String? = null,
        allowLoadMore: Boolean = false
    ) {
        if (source.value == newSource && initialItems.isEmpty() && items.value.isNotEmpty()) {
            loadGen++
            activeJob?.cancel()
            isLoading.value = false
            activeJob = scope.launch { refresh(rotateCursor = true, keepSavedCursor = false) }
            return
        }
        val prevSource = source.value
        if (newSource is FeedSource.Rule34 && (prevSource !is FeedSource.Rule34 || prevSource.subTab != newSource.subTab)) {
            Rule34API.resetTagCursors()
        }
        loadGen++
        activeJob?.cancel()
        isLoading.value = false // CRITICAL FIX: prevent stale isLoading=true from aborting refresh()
        isSwitching.value = true
        source.value = newSource
        ids.clear()
        mediaKeys.clear()
        seenSimKeys.clear()
        emptyPageStreak = 0
        usingSeenFallback = false
        followingCursors.clear()
        followingRoundRobin = 0
        mixOfCursor = null
        mixR34Cursor = null
        mixXCursor = null
        mixLongCursor = null
        mixPersonalRedditCursor = null
        mixPixivCursor = null
        mixFanboxCursor = null
        tasteCursors.clear()
        errorText.value = null
        if (initialItems.isNotEmpty()) {
            items.value = initialItems
            recordDedupKeys(initialItems)
            hasMore = allowLoadMore && newSource !is FeedSource.CustomList
            afterCursor = cursor
            isSwitching.value = false
        } else {
            items.value = emptyList()
            hasMore = newSource !is FeedSource.CustomList
            afterCursor = if (isProfileOrSearch(newSource)) null else UserStore.shared.savedCursor(cursorKey(newSource, sort.value))
            activeJob = scope.launch { refresh(keepSavedCursor = !isProfileOrSearch(newSource)) }
        }
    }

    fun setSort(newSort: FeedSort) {
        if (sort.value == newSort) return
        sort.value = newSort
        loadGen++
        activeJob?.cancel()
        isLoading.value = false // CRITICAL FIX
        activeJob = scope.launch { refresh(keepSavedCursor = true) }
    }

    fun setFollowingPlatformFilter(filter: FollowingPlatformFilter) {
        if (followingPlatformFilter.value == filter) return
        followingPlatformFilter.value = filter
        followingCursors.clear()
        followingRoundRobin = 0
        if (source.value is FeedSource.Following) {
            loadGen++
            activeJob?.cancel()
            isLoading.value = false
            activeJob = scope.launch { refresh(keepSavedCursor = false) }
        }
    }

    fun shuffleItems() {
        val cur = items.value
        if (cur.size > 2) {
            val unseen = cur.filter { !UserStore.shared.isSeen(it) }.shuffled()
            items.value = if (unseen.isNotEmpty()) unseen else cur.shuffled()
        }
        scope.launch { loadMore() }
    }

    fun removeDisliked(gif: Gif, purgeUpcomingOF: Boolean = false) {
        val cur = items.value
        val curIdx = cur.indexOfFirst { it.id == gif.id }
        val dedupe = gif.canonicalDedupeKey
        val sim = gif.contentSimilarityKey
        ids.add(gif.id)
        mediaKeys.add(dedupe)
        if (sim != null) seenSimKeys.add(sim)

        val next = cur.mapIndexedNotNull { idx, item ->
            if (item.id == gif.id || item.canonicalDedupeKey == dedupe || (sim != null && item.contentSimilarityKey == sim)) null
            else if (curIdx >= 0 && idx > curIdx && UserStore.shared.isBlockedByAlgorithm(item)) null
            else if (purgeUpcomingOF && curIdx >= 0 && idx > curIdx && item.isOnlyFansPost) null
            else item
        }
        items.value = if (curIdx >= 0 && curIdx < next.size) {
            val head = next.subList(0, curIdx)
            val tail = UserStore.shared.rankWithAlgorithm(next.subList(curIdx, next.size))
            head + tail
        } else next
    }

    // A6: Re-rank tail AND fetch fresh candidates when tags change (respects locked window current+2)
    fun refreshTailForUpdatedTaste(currentID: String? = null, fetchFresh: Boolean = false) {
        val src = source.value
        if (src.isPixivFeed) return
        val cur = items.value
        if (cur.size >= 4) {
            val idx = currentID?.let { id -> cur.indexOfFirst { it.id == id } } ?: lastAppearedIndex
            val split = (idx + 3).coerceIn(1, cur.size)
            if (split < cur.size) {
                val generation = loadGen
                val index = lastAppearedIndex
                tailJob?.cancel()
                tailJob = scope.launch {
                    val tail = withContext(Dispatchers.Default) {
                        if (AlgoV3Engine.shared.isEnabled && supportsV3Rerank(src)) {
                            AlgoV3Engine.shared.rankAndCompose(cur.subList(split, cur.size), isForYou = src is FeedSource.ForYou, isLiveRerank = true)
                        } else {
                            UserStore.shared.rankWithAlgorithm(cur.subList(split, cur.size))
                        }
                    }
                    if (generation == loadGen && items.value === cur && index == lastAppearedIndex) {
                        items.value = cur.take(split) + tail
                    }
                }
            }
        }
        if (fetchFresh && canLoadMore && !isLoading.value) {
            scope.launch { loadMore() }
        }
    }

    fun purgeSuppressedItems(afterCurrentID: String? = null, purgeUpcomingOF: Boolean = false) {
        val cur = items.value
        if (cur.isEmpty()) return
        val idx = afterCurrentID?.let { id -> cur.indexOfFirst { it.id == id } } ?: lastAppearedIndex
        val next = cur.mapIndexedNotNull { i, item ->
            if (i <= idx) item
            else if (UserStore.shared.isBlockedByAlgorithm(item)) null
            else if (purgeUpcomingOF && item.isOnlyFansPost) null
            else item
        }
        if (next.size != cur.size) items.value = next
    }

    /**
     * Strips any already-seen or duplicate-media videos from the upcoming queue (indices > keepThroughIndex).
     * Prevents cross-feed repeats (e.g. For You -> X) and in-feed repeats 4 videos later, while leaving Pixiv/FANBOX untouched.
     */
    fun purgeSeenUpcoming(keepThroughIndex: Int = lastAppearedIndex) {
        val src = source.value
        if (isProfileOrSearch(src) || src.isPixivFeed || src.isList) return
        val cur = items.value
        if (cur.isEmpty()) return
        val split = (keepThroughIndex + 1).coerceIn(0, cur.size)
        val head = if (split > 0) cur.subList(0, split) else emptyList()
        val seenIdsInHead = head.mapTo(HashSet(head.size)) { it.id }
        val seenKeysInHead = head.mapTo(HashSet(head.size)) { it.canonicalDedupeKey }
        val keptTail = mutableListOf<Gif>()
        for (i in split until cur.size) {
            val g = cur[i]
            val dk = g.canonicalDedupeKey
            if (g.id in seenIdsInHead || dk in seenKeysInHead) continue
            if (!usingSeenFallback && UserStore.shared.isSeen(g)) continue
            seenIdsInHead.add(g.id)
            seenKeysInHead.add(dk)
            keptTail.add(g)
        }
        val next = head + keptTail
        if (next.size != cur.size) {
            items.value = next
            if (next.size < 6 && hasMore && !isLoading.value) {
                scope.launch { loadMore() }
            }
        }
    }

    fun onItemAppear(gif: Gif) {
        var list = items.value
        var idx = list.indexOfFirst { it.id == gif.id }
        if (idx >= 0) {
            purgeSeenUpcoming(idx)
            list = items.value
            idx = list.indexOfFirst { it.id == gif.id }
        }
        if (list.size > 600 && idx > 400 && source.value.isDiscoverySource) {
            val removed = idx - 150
            list = list.drop(removed)
            idx -= removed
            items.value = list
            ids.clear()
            mediaKeys.clear()
            seenSimKeys.clear()
            recordDedupKeys(list)
        }
        if (idx >= 0) {
            lastAppearedIndex = idx
            val ctx = FapFeedApplication.instance
            val loader = coil.Coil.imageLoader(ctx)
            for (nextIdx in (idx + 1)..minOf(list.lastIndex, idx + 5)) {
                val rawU = list[nextIdx].posterURL ?: list[nextIdx].imageURL ?: continue
                val u = MediaRoutingPrefs.routeImageUrl(rawU)
                val rb = coil.request.ImageRequest.Builder(ctx).data(u)
                for ((k, v) in MediaHeaders.headers(u)) rb.addHeader(k, v)
                loader.enqueue(rb.build())
            }
            // Pre-resolve next 3 long video / rule34video URLs in background
            for (nextIdx in (idx + 1)..minOf(list.lastIndex, idx + 3)) {
                val nextItem = list[nextIdx]
                if ((nextItem.isLongVideoPost || nextItem.isRule34VideoPost) && preResolving.add(nextItem.id)) {
                    scope.launch(Dispatchers.IO) {
                        try {
                            if (nextItem.isLongVideoPost) LongVideoAPI.resolvePlayableURLs(nextItem)
                            else Rule34VideoAPI.resolvePlayableURLs(nextItem)
                        } catch (e: CancellationException) {
                            throw e
                        } catch (_: Exception) {
                        } finally {
                            preResolving.remove(nextItem.id)
                        }
                    }
                }
            }
            prefetchIfNeeded(idx, list.size)
        }
    }

    fun prefetchIfNeeded(idx: Int = lastAppearedIndex, total: Int = items.value.size) {
        val consumedInBatch = (idx - lastBatchAnchorIndex).coerceAtLeast(0)
        val sixtyPctConsumed = lastBatchSize >= 10 && consumedInBatch >= (lastBatchSize * 0.60).toInt()
        if ((total < 24 || total - idx <= 20 || sixtyPctConsumed) && canLoadMore && !isLoading.value) {
            scope.launch { loadMore() }
        }
    }

    suspend fun refresh(rotateCursor: Boolean = false, keepSavedCursor: Boolean = false) {
        if (source.value is FeedSource.CustomList) return
        loadGen++
        isLoading.value = false
        lastAppearedIndex = 0
        ids.clear()
        mediaKeys.clear()
        seenSimKeys.clear()
        emptyPageStreak = 0
        usingSeenFallback = false
        mixOfCursor = null
        mixR34Cursor = null
        mixXCursor = null
        mixLongCursor = null
        mixPersonalRedditCursor = null
        mixPixivCursor = null
        mixFanboxCursor = null
        tasteCursors.clear()
        errorText.value = null
        items.value = emptyList()
        hasMore = true
        afterCursor = when {
            rotateCursor && source.value is FeedSource.ForYou -> GoonedAPI.randomForYouCursor(Random.nextInt(0, 7) * 25)
            rotateCursor && source.value is FeedSource.Rule34 && (source.value as FeedSource.Rule34).subTab == Rule34SubTab.R34_VIDEO && (source.value as FeedSource.Rule34).tag.isBlank() ->
                "${Random.nextInt(2, 65)}"
            keepSavedCursor -> UserStore.shared.savedCursor(cursorKey(source.value, sort.value))
            else -> null
        }
        if (source.value is FeedSource.Rule34 && (afterCursor == null || afterCursor == "0")) {
            Rule34API.resetTagCursors()
        }
        loadMore()
    }

    suspend fun loadMore() {
        if (isLoading.value || !canLoadMore) return
        isLoading.value = true
        errorText.value = null
        scope.launch(Dispatchers.IO) { SourceHealthRouter.refreshIfNeeded() }
        val src = source.value
        val curSort = sort.value
        val gen = loadGen
        val profileOrSearch = isProfileOrSearch(src)
        val maxAttempts = if (src is FeedSource.Following) 5 else if (profileOrSearch || src is FeedSource.Rule34) 4 else 3

        try {
            var added = 0
            var attempts = 0
            var lastRawCount = 0
            var lastPlayableCount = 0
            val fallbackSeen = mutableListOf<Gif>()
            while (added < 8 && attempts < maxAttempts && hasMore) {
                coroutineContext.ensureActive()
                if (gen != loadGen || source.value != src) return
                if (src.isXFeed && XWebEngine.isRateLimitedNow) break
                attempts++

                val requestedPage = afterCursor?.toIntOrNull() ?: 0
                val resp = fetchPage(src, curSort, afterCursor)
                coroutineContext.ensureActive()
                if (gen != loadGen || source.value != src) return
                afterCursor = resp.after
                if (!profileOrSearch) {
                    UserStore.shared.saveCursor(resp.after, cursorKey(src, curSort))
                }

                // Offload filtering, deduping, and taste ranking off the Main thread so VerticalPager never hitches
                val pendingIds = mutableSetOf<String>()
                val pendingMedia = mutableSetOf<String>()
                val pendingSimilarity = mutableSetOf<String>()
                val (dedupedBatch, seenBatch) = withContext(Dispatchers.Default) {
                    lastRawCount = resp.posts.size
                    val strictPlayable = resp.posts.filter { post ->
                        post.hasPlayableMedia &&
                            (profileOrSearch || !SmartTasteEngine.shared.isDisliked(post)) &&
                            !(src.isDiscoverySource && UserStore.shared.isBlockedByAlgorithm(post)) &&
                            (profileOrSearch || UserStore.shared.isEligibleAdultPost(post, src))
                    }
                    // On dedicated R34Video tab, never let algorithm/tag suppression wipe out all 23 clips
                    val playable = if (strictPlayable.isEmpty() && resp.posts.isNotEmpty() &&
                        src is FeedSource.Rule34 && src.subTab == Rule34SubTab.R34_VIDEO
                    ) {
                        resp.posts.filter { it.hasPlayableMedia && !SmartTasteEngine.shared.isDisliked(it) }
                            .ifEmpty { resp.posts.filter { it.hasPlayableMedia } }
                    } else {
                        strictPlayable
                    }
                    lastPlayableCount = playable.size
                    val batch = mutableListOf<Gif>()
                    val seenLocal = mutableListOf<Gif>()
                    for (post in playable) {
                        if (post.id in ids || !pendingIds.add(post.id)) continue
                        if (post.canonicalDedupeKey in mediaKeys || !pendingMedia.add(post.canonicalDedupeKey)) continue
                        val sim = post.contentSimilarityKey
                        if (!profileOrSearch && sim != null && (sim in seenSimKeys || !pendingSimilarity.add(sim))) continue
                        if (!profileOrSearch && !src.isPixivFeed && AlgoV3Engine.shared.isCrossSourceVisualDuplicate(post)) continue
                        if (!profileOrSearch && UserStore.shared.isSeen(post)) {
                            seenLocal.add(post)
                        } else {
                            batch.add(post)
                        }
                    }
                    batch to seenLocal
                }
                val strictness = UserStore.shared.data.value.settings.visualAIStrictness
                val ranked = withContext(Dispatchers.Default) {
                    when {
                        src is FeedSource.ForYou -> {
                            // A5: Asynchronously re-rank unviewed queue tail after visual similarity finishes
                            SmartTasteEngine.shared.precomputeVisualSimilarity(dedupedBatch) {
                                scope.launch { if (gen == loadGen) refreshTailForUpdatedTaste() }
                            }
                            if (AlgoV3Engine.shared.isEnabled) {
                                AlgoV3Engine.shared.rankAndCompose(dedupedBatch, isForYou = true, isLiveRerank = false)
                            } else {
                                dedupedBatch
                            }
                        }
                        src.isDiscoverySource && !src.isPixivFeed -> {
                            SmartTasteEngine.shared.precomputeVisualSimilarity(dedupedBatch) {
                                scope.launch { refreshTailForUpdatedTaste() }
                            }
                            if (AlgoV3Engine.shared.isEnabled && supportsV3Rerank(src)) {
                                AlgoV3Engine.shared.rankAndCompose(dedupedBatch, isForYou = false, isLiveRerank = false)
                            } else {
                                UserStore.shared.rankWithAlgorithm(dedupedBatch)
                            }
                        }
                        else -> dedupedBatch
                    }
                }
                if (gen != loadGen || source.value != src) return
                ids.addAll(pendingIds)
                mediaKeys.addAll(pendingMedia)
                seenSimKeys.addAll(pendingSimilarity)
                fallbackSeen.addAll(seenBatch)
                if (ranked.isNotEmpty()) {
                    emptyPageStreak = 0
                    lastBatchAnchorIndex = items.value.size
                    lastBatchSize = ranked.size
                    items.value = items.value + ranked
                    added += ranked.size
                    saveDiskCache(items.value.takeLast(18), cursorKey(src, curSort))
                    if (src is FeedSource.ForYou) saveInstantStartSnapshot()

                    // Non-blocking background VPSVisualAI filtering on unseen tail (index > currentIndex + 1)
                    if (strictness > 0 && !profileOrSearch && !src.isList) {
                        val batchSnapshot = ranked.toList()
                        val batchIdSet = batchSnapshot.mapTo(HashSet(batchSnapshot.size)) { it.id }
                        val taste = SmartTasteEngine.shared
                        val blockSoloMale = if (strictness >= 2) true else taste.hasMaleOrDickSuppression
                        val allowFemboy = taste.prefersFemboyOrTrans
                        scope.launch(Dispatchers.IO) {
                            val aiFiltered = try {
                                VPSVisualAI.filterAndScore(
                                    posts = batchSnapshot,
                                    blockSoloMale = blockSoloMale,
                                    preferFemale = blockSoloMale,
                                    allowFemboy = allowFemboy
                                )
                            } catch (_: Throwable) {
                                return@launch
                            }
                            val keptRank = HashMap<String, Int>(aiFiltered.size)
                            aiFiltered.forEachIndexed { i, g -> keptRank[g.id] = i }
                            withContext(Dispatchers.Main.immediate) {
                                if (gen != loadGen || source.value != src) return@withContext
                                val cur = items.value
                                val safeSplit = (lastAppearedIndex + 2).coerceIn(0, cur.size)
                                if (safeSplit >= cur.size) return@withContext
                                val head = cur.subList(0, safeSplit)
                                val tail = cur.subList(safeSplit, cur.size)
                                val filteredTail = tail.filter { g ->
                                    g.id !in batchIdSet || g.id in keptRank
                                }
                                val survivors = filteredTail.filter { it.id in batchIdSet }.sortedBy { keptRank[it.id] }.iterator()
                                val reorderedTail = filteredTail.map { if (it.id in batchIdSet) survivors.next() else it }
                                if (reorderedTail.size != tail.size || reorderedTail.zip(tail).any { it.first.id != it.second.id }) {
                                    items.value = head + reorderedTail
                                }
                            }
                        }
                    }

                    if (src.isXFeed && (!profileOrSearch || added >= 8)) break
                } else {
                    emptyPageStreak++
                    val isInfiniteR34V = src is FeedSource.Rule34 && src.subTab == Rule34SubTab.R34_VIDEO && src.tag.isBlank()
                    if (emptyPageStreak >= 5 && !isInfiniteR34V) {
                        hasMore = false
                        break
                    }
                    // Infinite cursor rotation & dry-streak fallbacks
                    if (src is FeedSource.ForYou) {
                        afterCursor = GoonedAPI.randomForYouCursor(Random.nextInt(0, 13) * 25)
                    } else if (src is FeedSource.Rule34) {
                        if (isInfiniteR34V) {
                            // Rule34Video has 1000+ pages: if current page was all already-seen, jump forward to a fresh page instead of dying!
                            if (lastRawCount > 0) {
                                val jump = ((requestedPage + Random.nextInt(4, 22)) % 180) + 1
                                afterCursor = "$jump"
                            } else if (emptyPageStreak >= 4) {
                                hasMore = false
                                break
                            }
                        } else {
                            if (emptyPageStreak >= 4) {
                                hasMore = false
                                break
                            }
                            if (resp.after.isNullOrEmpty()) {
                                if (src.isInfiniteSource) {
                                    afterCursor = "${requestedPage + 1}"
                                } else {
                                    hasMore = false
                                    break
                                }
                            }
                        }
                    } else if (src is FeedSource.LongVideos) {
                        val nextPage = (afterCursor?.toIntOrNull() ?: 1) + 1
                        afterCursor = "$nextPage"
                    } else if (src is FeedSource.XForYou && emptyPageStreak >= 2 && !XWebEngine.isRateLimitedNow) {
                        val fallbackTag = UserStore.shared.data.value.algorithm.boostedTags.firstOrNull() ?: "nsfw"
                        val extra = try { XAPI.search("nsfw $fallbackTag", "hot", null).posts } catch (_: Throwable) { emptyList() }
                        if (gen != loadGen) return
                        if (extra.isNotEmpty()) {
                            items.value = items.value + UserStore.shared.rankWithAlgorithm(extra.filter { ids.add(it.id) })
                            added += extra.size
                            break
                        }
                    } else if (src is FeedSource.Following && emptyPageStreak < 5) {
                        continue
                    } else if (resp.after.isNullOrEmpty() && !src.isInfiniteSource) {
                        hasMore = false
                        break
                    }
                }
            }

            if (gen != loadGen) return
            if (items.value.size < 6 && fallbackSeen.isNotEmpty() && (profileOrSearch || src is FeedSource.Following || src is FeedSource.Rule34 || src is FeedSource.LongVideos) && !src.isXFeed) {
                val existingIds = items.value.mapTo(HashSet()) { it.id }
                val extras = fallbackSeen.filter { it.id !in existingIds }.shuffled().take(20)
                if (extras.isNotEmpty()) {
                    usingSeenFallback = true
                    items.value = items.value + extras
                    recordDedupKeys(extras)
                    if (src.isInfiniteSource) {
                        hasMore = true
                        emptyPageStreak = 0
                        if (src is FeedSource.Rule34 && src.subTab == Rule34SubTab.R34_VIDEO && src.tag.isBlank()) {
                            val nextJump = (((afterCursor?.toIntOrNull() ?: 1) + Random.nextInt(5, 25)) % 180) + 1
                            afterCursor = "$nextJump"
                        }
                    }
                }
            }

            if (items.value.isEmpty()) {
                val pixivNeedsLogin = src is FeedSource.PixivSub &&
                    (src.subTab == PixivSubTab.FOLLOWING || src.subTab == PixivSubTab.BOOKMARKS)
                val isEmptySavedR34 = src is FeedSource.Rule34 && src.subTab == Rule34SubTab.SAVED &&
                    UserStore.shared.data.value.savedRule34Tags.isEmpty()
                errorText.value = when {
                    src.isXFeed && !UserStore.shared.data.value.xSession.isConnected -> "Connect your personal 𝕏 account to load 𝕏 videos."
                    src.isXFeed && XWebEngine.isRateLimitedNow -> "𝕏 temporarily rate-limited. Wait ~45 seconds and tap Retry."
                    src.isRedditPersonalFeed && !UserStore.shared.data.value.redditSession.isConnected -> "Connect your personal Reddit account to load your Reddit feeds."
                    pixivNeedsLogin && !UserStore.shared.data.value.pixivSession.isConnected -> "Connect your Pixiv account to unlock Following & Bookmarks."
                    src.isPixivFeed -> "Couldn't load Pixiv — tap Retry."
                    src is FeedSource.Following -> "Follow creators, subreddits, or connect 𝕏 to build your Following feed."
                    isEmptySavedR34 -> "Save Rule34 tags to build your Saved feed."
                    else -> {
                        LicenseManager.reportError(
                            src.displayTitle,
                            "Empty feed load (raw=$lastRawCount playable=$lastPlayableCount seen=${fallbackSeen.size} sort=${curSort.rawValue} cursor=${afterCursor ?: "null"})"
                        )
                        "Couldn't load ${src.displayTitle} yet. Tap Retry."
                    }
                }
            } else if ((items.value.size < 16 && emptyPageStreak == 0) || (lastAppearedIndex >= items.value.size - 6 && emptyPageStreak < 4)) {
                // Auto-prefetch continuation matching iOS
                scope.launch {
                    delay(280)
                    if (gen == loadGen && !isLoading.value && canLoadMore) loadMore()
                }
            }
        } catch (e: CancellationException) {
            throw e // CRITICAL FIX: never swallow CancellationException!
        } catch (e: Throwable) {
            if (gen == loadGen && items.value.isEmpty()) {
                errorText.value = e.localizedMessage ?: "Couldn't load ${src.displayTitle}."
            }
        } finally {
            if (gen == loadGen) {
                isLoading.value = false
                isSwitching.value = false
            }
        }
    }

    private suspend fun fetchPage(src: FeedSource, s: FeedSort, cursor: String?): GoonedFeedResponse = when (src) {
        is FeedSource.ForYou -> fetchBalancedForYou(s, cursor)
        is FeedSource.Following -> fetchMultiFollowing()
        is FeedSource.Category -> {
            val seenTail = UserStore.shared.recentSeenIDs()
            val primary = GoonedAPI.category(src.name, s.rawValue, after = cursor, excludedHead = seenTail, limit = 25)
            if (primary.posts.isNotEmpty()) primary
            else {
                val cat = UserStore.shared.categories.value.firstOrNull { it.name.equals(src.name, ignoreCase = true) }
                val randSub = cat?.subreddits?.randomOrNull()
                if (randSub != null) GoonedAPI.subreddit(randSub, s.rawValue, after = null, limit = 25) else primary
            }
        }
        is FeedSource.Subreddit -> GoonedAPI.subreddit(src.name, s.rawValue, after = cursor)
        is FeedSource.User -> GoonedAPI.user(src.name, s.rawValue, after = cursor)
        is FeedSource.XForYou -> XAPI.forYou(cursor)
        is FeedSource.XFollowing -> XAPI.following(cursor)
        is FeedSource.XBookmarks -> XAPI.bookmarks(cursor)
        is FeedSource.XLikes -> XAPI.likes(cursor)
        is FeedSource.XImages -> XAPI.images(cursor)
        is FeedSource.XSearch -> XAPI.search(src.query, s.rawValue, cursor)
        is FeedSource.XUser -> XAPI.userTweets(src.handle, cursor)
        is FeedSource.RedditHome -> fetchTailoredRedditHome(s, cursor)
        is FeedSource.RedditPopular -> RedditPersonalAPI.popularFeed(cursor)
        is FeedSource.RedditSaved -> RedditPersonalAPI.savedFeed(cursor)
        is FeedSource.RedditUpvoted -> RedditPersonalAPI.upvotedFeed(cursor)
        is FeedSource.Rule34 -> Rule34API.fetchFeed(
            tag = src.tag,
            sort = s.rawValue,
            after = cursor,
            credentials = UserStore.shared.data.value.r34Credentials,
            subTab = src.subTab,
            aiFilterMode = UserStore.shared.data.value.r34AiFilterMode,
            soundOnly = src.soundOnly,
            minScore = src.minScore
        )
        is FeedSource.Rule34VideoMember -> Rule34VideoAPI.fetchMemberFeed(src.memberId, cursor?.toIntOrNull()?.coerceAtLeast(1) ?: 1)
        is FeedSource.OFForYou -> {
            val algo = UserStore.shared.data.value.algorithm
            val seeds = SmartTasteEngine.shared.topOnlyFansSeedHandles(8)
            val tags = SmartTasteEngine.shared.activeQueryTags(algo.boostedTags, algo.blockedTags, 6)
            OnlyFansAPI.fetchForYou(cursor, seedCreatorIds = seeds, tasteTags = tags)
        }
        is FeedSource.OFTrending -> OnlyFansAPI.fetchTrending(cursor)
        is FeedSource.OFLatest -> OnlyFansAPI.fetchLatest(cursor)
        is FeedSource.OFDMs -> OnlyFansAPI.fetchDMs(cursor)
        is FeedSource.OFCreator -> OnlyFansAPI.fetchCreatorPosts(src.id, src.handle, s.rawValue, cursor)
        is FeedSource.OFSearch -> OnlyFansAPI.searchPosts(src.query, cursor)
        is FeedSource.LongVideos -> LongVideoAPI.fetchFeed(src.site, s.rawValue, null, cursor)
        is FeedSource.LongSearch -> LongVideoAPI.fetchFeed(src.site, s.rawValue, src.query, cursor)
        is FeedSource.EromeUser -> LongVideoAPI.fetchEromeUser(src.username, cursor)
        is FeedSource.PixivSub -> PixivAPI.fetchSubTab(src.subTab, after = cursor)
        is FeedSource.PixivSearch -> PixivAPI.search(src.query, after = cursor)
        is FeedSource.PixivUser -> PixivAPI.userWorks(src.userId, after = cursor)
        is FeedSource.FanboxCreator -> PixivAPI.fanboxCreator(src.creatorId, after = cursor)
        is FeedSource.MultiSearch -> fetchMultiSearch(src.query, s, cursor)
        is FeedSource.CustomList -> GoonedFeedResponse()
    }

    // Tailored Reddit Home: blends General NSFW Reddit discovery, taste-matched subreddits/categories,
    // and the user's personal Reddit home feed — ranked & personalized by UserStore + SmartTasteEngine.
    private suspend fun fetchTailoredRedditHome(s: FeedSort, cursor: String?): GoonedFeedResponse = coroutineScope {
        val d = UserStore.shared.data.value
        val algo = d.algorithm
        val tasteTags = SmartTasteEngine.shared.activeQueryTags(algo.boostedTags, algo.blockedTags, 6)
        val topSubs = UserStore.shared.topAlgorithmSubreddits(4)

        val generation = loadGen
        val personalDef = if (d.redditSession.isConnected) async {
            withTimeoutOrNull(4500L) { try { RedditPersonalAPI.homeFeed(mixPersonalRedditCursor) } catch (_: Throwable) { null } }
        } else null
        val generalDef = async {
            withTimeoutOrNull(4500L) { try { GoonedAPI.forYou(s.rawValue, after = cursor) } catch (_: Throwable) { null } }
        }
        val tasteDef = async {
            withTimeoutOrNull(4500L) {
            val out = mutableListOf<Gif>()
            // A4: Track per-tag / per-sub pagination cursors so Reddit Home paginates into fresh pages
            val pickTag = tasteTags.randomOrNull()?.replace("_", "")
            if (!pickTag.isNullOrEmpty()) {
                val catKey = "cat:$pickTag"
                val catResp = try { GoonedAPI.category(pickTag, s.rawValue, after = tasteCursors[catKey], limit = 16) } catch (_: Throwable) { null }
                if (catResp != null && catResp.posts.isNotEmpty()) {
                    catResp.after?.let { tasteCursors[catKey] = it }
                    out.addAll(catResp.posts)
                } else {
                    val subKey = "sub:$pickTag"
                    val subResp = try { GoonedAPI.subreddit(pickTag, s.rawValue, after = tasteCursors[subKey], limit = 16) } catch (_: Throwable) { null }
                    subResp?.after?.let { tasteCursors[subKey] = it }
                    out.addAll(subResp?.posts ?: emptyList())
                }
            }
            val pickSub = topSubs.randomOrNull()
            if (!pickSub.isNullOrEmpty()) {
                val subKey = "sub:$pickSub"
                val subResp = try { GoonedAPI.subreddit(pickSub, s.rawValue, after = tasteCursors[subKey], limit = 14) } catch (_: Throwable) { null }
                subResp?.after?.let { tasteCursors[subKey] = it }
                out.addAll(subResp?.posts ?: emptyList())
            }
            out
            } ?: emptyList()
        }

        val pResp = personalDef?.await()
        val gResp = generalDef.await()
        val tPosts = tasteDef.await()
        if (generation != loadGen) return@coroutineScope GoonedFeedResponse()
        pResp?.after?.let { mixPersonalRedditCursor = it }

        val buckets = listOf(pResp?.posts ?: emptyList(), tPosts, gResp?.posts ?: emptyList())
        val maxLen = buckets.maxOfOrNull { it.size } ?: 0
        val mixed = mutableListOf<Gif>()
        val seen = mutableSetOf<String>()
        for (i in 0 until maxLen) {
            for (b in buckets) {
                if (i < b.size && seen.add(b[i].id)) mixed.add(b[i])
            }
        }
        val nextCursor = gResp?.after ?: GoonedAPI.randomForYouCursor(Random.nextInt(1, 10) * 25)
        GoonedFeedResponse(mixed, nextCursor)
    }

    // Multi-source Following feed (Reddit + X + Rule34 + IG + OnlyFans + Pixiv) with platform filter & parallel fetch
    private suspend fun fetchMultiFollowing(): GoonedFeedResponse = coroutineScope {
        val d = UserStore.shared.data.value
        val generation = loadGen
        val filter = followingPlatformFilter.value
        val pools = mutableListOf<String>()

        if (filter == FollowingPlatformFilter.ALL || filter == FollowingPlatformFilter.REDDIT) {
            if (d.followedSubreddits.isNotEmpty() || d.followedUsers.isNotEmpty()) pools.add("reddit")
            if (d.redditSession.isConnected) pools.add("reddit_personal")
        }
        if (filter == FollowingPlatformFilter.ALL || filter == FollowingPlatformFilter.X) {
            if (d.xSession.isConnected) pools.add("x_following")
            if (d.xSession.isConnected) for (u in d.followedXUsers) pools.add("x_user:$u")
        }
        if (filter == FollowingPlatformFilter.ALL || filter == FollowingPlatformFilter.RULE34) {
            for (tag in d.savedRule34Tags) {
                if (tag.isNotBlank()) pools.add("r34:${tag.trim()}")
            }
        }
        if (filter == FollowingPlatformFilter.ALL || filter == FollowingPlatformFilter.ONLYFANS) {
            for (c in d.followedOFCreators) pools.add("of:${c.id}|${c.handle}")
        }
        if (filter == FollowingPlatformFilter.ALL || filter == FollowingPlatformFilter.PIXIV) {
            if (d.pixivSession.isConnected) {
                if (d.pixivSession.phpSessId.isNotEmpty()) pools.add("pixiv_following")
                if (d.pixivSession.fanboxSessId.isNotEmpty()) pools.add("fanbox_following")
            }
        }
        if (pools.isEmpty()) return@coroutineScope GoonedFeedResponse()

        val pickCount = minOf(4, pools.size)
        val picks = (0 until pickCount).map { i -> pools[(followingRoundRobin + i) % pools.size] }
        followingRoundRobin += picks.size

        val tasks = picks.map { pool ->
            async {
                val cur = followingCursors[pool]
                withTimeoutOrNull(4500L) {
                    try {
                        val resp = when {
                            pool == "reddit" -> GoonedAPI.following(d.followedSubreddits, d.followedUsers, cur)
                            pool == "reddit_personal" -> RedditPersonalAPI.followingFeed(cur)
                            pool == "x_following" -> XAPI.following(cur)
                            pool == "pixiv_following" -> PixivAPI.fetchSubTab(PixivSubTab.FOLLOWING, after = cur)
                            pool == "fanbox_following" -> PixivAPI.fetchSubTab(PixivSubTab.FANBOX, after = cur)
                            pool.startsWith("r34:") -> {
                                val r34Tag = pool.removePrefix("r34:")
                                Rule34API.fetchFeed(
                                    tag = r34Tag,
                                    sort = "hot",
                                    after = cur,
                                    credentials = d.r34Credentials,
                                    subTab = Rule34SubTab.ALL,
                                    aiFilterMode = d.r34AiFilterMode
                                )
                            }
                            pool.startsWith("of:") -> {
                                val parts = pool.removePrefix("of:").split("|", limit = 2)
                                OnlyFansAPI.fetchCreatorPosts(parts[0], parts.getOrElse(1) { parts[0] }, "hot", cur)
                            }
                            pool.startsWith("x_user:") -> XAPI.userTweets(pool.removePrefix("x_user:"), cur)
                            else -> GoonedFeedResponse()
                        }
                        if (generation == loadGen) resp.after?.let { followingCursors[pool] = it }
                        resp.posts
                    } catch (_: Throwable) {
                        emptyList()
                    }
                } ?: emptyList()
            }
        }
        val buckets = tasks.awaitAll().filter { it.isNotEmpty() }
        val out = mutableListOf<Gif>()
        val maxLen = buckets.maxOfOrNull { it.size } ?: 0
        for (i in 0 until maxLen) {
            for (b in buckets) if (i < b.size) out.add(b[i])
        }
        GoonedFeedResponse(out, if (out.isEmpty()) null else "fol_$followingRoundRobin")
    }

    // MultiSearch with 3.5s per-source timeouts, Reddit search, relevance ranking & [x, of, r34, reddit, long] interleave
    private suspend fun fetchMultiSearch(query: String, s: FeedSort, cursor: String?): GoonedFeedResponse = coroutineScope {
        val pageNum = maxOf(1, cursor?.toIntOrNull() ?: 1)
        val d = UserStore.shared.data.value
        // R6: Keep multi-word tags space-separated ("overwatch mercy" -> "overwatch mercy") instead of "overwatch_mercy"
        val r34Tag = Rule34API.parseTags(query).joinToString(" ")

        val xDef: kotlinx.coroutines.Deferred<List<Gif>>? = if (d.xSession.isConnected) async {
            withTimeoutOrNull(3500L) { try { XAPI.search(query, s.rawValue, if (pageNum == 1) null else "$pageNum").posts } catch (_: Throwable) { emptyList() } } ?: emptyList()
        } else null
        val ofDef = async {
            withTimeoutOrNull(3500L) { try { OnlyFansAPI.searchPosts(query, "${(pageNum - 1) * 20}").posts } catch (_: Throwable) { emptyList() } } ?: emptyList()
        }
        val r34Def = async {
            withTimeoutOrNull(3500L) { try { Rule34API.fetchFeed(r34Tag, s.rawValue, "${pageNum - 1}", d.r34Credentials).posts } catch (_: Throwable) { emptyList() } } ?: emptyList()
        }
        val redditDef = async {
            withTimeoutOrNull(3500L) {
                try {
                    val sr = GoonedAPI.search(query)
                    val topSub = sr.subreddits.firstOrNull()?.name
                    if (!topSub.isNullOrEmpty()) GoonedAPI.subreddit(topSub, s.rawValue, limit = 20).posts
                    else GoonedAPI.category(query, s.rawValue, limit = 20).posts
                } catch (_: Throwable) { emptyList() }
            } ?: emptyList()
        }
        val longDef = async {
            withTimeoutOrNull(3500L) { try { LongVideoAPI.fetchFeed(LongVideoSite.ALL, s.rawValue, query, "$pageNum").posts } catch (_: Throwable) { emptyList() } } ?: emptyList()
        }
        val pixivDef: kotlinx.coroutines.Deferred<List<Gif>>? = if (d.pixivSession.isConnected) async {
            withTimeoutOrNull(3500L) { try { PixivAPI.search(query, "$pageNum").posts } catch (_: Throwable) { emptyList() } } ?: emptyList()
        } else null

        return@coroutineScope withContext(Dispatchers.Default) {
        val qLower = query.trim().lowercase()
        val tokens = qLower.split(Regex("\\s+")).filter { it.length >= 2 }
        fun rankBucket(list: List<Gif>): List<Gif> {
            return list.mapNotNull { post ->
                if (UserStore.shared.isBlockedByAlgorithm(post)) return@mapNotNull null
                val hay = "${post.title ?: ""} ${post.author ?: ""} ${post.subreddit ?: ""}".lowercase()
                var sc = UserStore.shared.scorePost(post) * 0.25
                if (hay.contains(qLower)) sc += 12.0
                for (tok in tokens) if (hay.contains(tok)) sc += 4.5
                post to sc
            }.sortedByDescending { it.second }.map { it.first }
        }

        val buckets = listOf(
            rankBucket(xDef?.await() ?: emptyList()),
            rankBucket(ofDef.await()),
            rankBucket(r34Def.await()),
            rankBucket(redditDef.await()),
            rankBucket(longDef.await()),
            rankBucket(pixivDef?.await() ?: emptyList())
        ).filter { it.isNotEmpty() }

        val mixed = mutableListOf<Gif>()
        val maxLen = buckets.maxOfOrNull { it.size } ?: 0
        for (i in 0 until maxLen) {
            for (b in buckets) if (i < b.size) mixed.add(b[i])
        }
        GoonedFeedResponse(mixed, if (mixed.isEmpty()) null else "${pageNum + 1}")
        }
    }

    // Balanced For You: Run VPS /v1/foryou/v2 in parallel with all enabled live sources & blend via Deficit Round-Robin (DRR)
    private suspend fun fetchBalancedForYou(s: FeedSort, cursor: String?): GoonedFeedResponse = coroutineScope {
        val generation = loadGen
        val tasteState = SmartTasteEngine.shared.state.value
        val fy = tasteState.sourceSettings
        val d = UserStore.shared.data.value
        val algo = d.algorithm

        val redditHealthy = SourceHealthRouter.isHealthy("reddit")
        val r34Healthy = SourceHealthRouter.isHealthy("rule34video")
        val epornerHealthy = SourceHealthRouter.isHealthy("eporner")

        // Phase 2: VPS personal retrieval (/v1/foryou/v2, 2200ms timeout) runs IN PARALLEL with all live sources
        val v2Def = if (AlgoV3Engine.shared.isEnabled) async {
            AlgoV3Engine.shared.fetchForYouV2(limit = 70)
        } else null
        val rDef: kotlinx.coroutines.Deferred<GoonedFeedResponse?>? = if (fy.includeReddit && redditHealthy) async {
            withTimeoutOrNull(2800L) { try { GoonedAPI.forYou(s.rawValue, after = cursor) } catch (_: Throwable) { null } }
        } else null
        val rTasteDef: kotlinx.coroutines.Deferred<List<Gif>>? = if (fy.includeReddit && redditHealthy) async {
            withTimeoutOrNull(2800L) {
                val topSub = UserStore.shared.topAlgorithmSubreddits(4).randomOrNull()
                if (topSub != null) {
                    val subKey = "fy_sub:$topSub"
                    val resp = try { GoonedAPI.subreddit(topSub, s.rawValue, after = tasteCursors[subKey], limit = 15) } catch (_: Throwable) { null }
                    resp?.after?.let { tasteCursors[subKey] = it }
                    resp?.posts ?: emptyList()
                } else emptyList()
            } ?: emptyList()
        } else null
        val ofDef: kotlinx.coroutines.Deferred<GoonedFeedResponse?>? = if (fy.includeOnlyFans) async {
            withTimeoutOrNull(2800L) {
                val seeds = SmartTasteEngine.shared.topOnlyFansSeedHandles(6)
                val tags = SmartTasteEngine.shared.activeQueryTags(algo.boostedTags, algo.blockedTags, 6)
                try { OnlyFansAPI.fetchForYou(mixOfCursor, seedCreatorIds = seeds, tasteTags = tags) } catch (_: Throwable) { null }
            }
        } else null
        val r34Def: kotlinx.coroutines.Deferred<GoonedFeedResponse?>? = if (fy.includeRule34 && r34Healthy) async {
            withTimeoutOrNull(2800L) { try { Rule34API.fetchFeed(null, s.rawValue, mixR34Cursor, d.r34Credentials) } catch (_: Throwable) { null } }
        } else null
        val xDef: kotlinx.coroutines.Deferred<GoonedFeedResponse?>? = if (fy.includeX && d.xSession.isConnected && d.xSession.mixIntoForYou) async {
            withTimeoutOrNull(2800L) { try { XAPI.forYou(mixXCursor) } catch (_: Throwable) { null } }
        } else null
        val personalRedditDef: kotlinx.coroutines.Deferred<GoonedFeedResponse?>? = if (fy.includeReddit && redditHealthy && d.redditSession.isConnected && d.redditSession.mixIntoForYou) async {
            withTimeoutOrNull(2800L) { try { RedditPersonalAPI.homeFeed(mixPersonalRedditCursor) } catch (_: Throwable) { null } }
        } else null
        val longDef: kotlinx.coroutines.Deferred<GoonedFeedResponse?>? = if ((fy.includeLongVideos || fy.includeErome) && epornerHealthy) async {
            val site = if (fy.includeLongVideos) LongVideoSite.ALL else LongVideoSite.EROME
            withTimeoutOrNull(2800L) { try { LongVideoAPI.fetchFeed(site, s.rawValue, null, mixLongCursor) } catch (_: Throwable) { null } }
        } else null
        val pixivDef: kotlinx.coroutines.Deferred<GoonedFeedResponse?>? = if (fy.includePixiv && d.pixivSession.isConnected && d.pixivSession.mixIntoForYou && d.pixivSession.phpSessId.isNotEmpty()) async {
            withTimeoutOrNull(2800L) { try { PixivAPI.fetchSubTab(PixivSubTab.FOR_YOU, after = mixPixivCursor) } catch (_: Throwable) { null } }
        } else null
        val fanboxDef: kotlinx.coroutines.Deferred<GoonedFeedResponse?>? = if (fy.includeFanbox && d.pixivSession.isConnected && d.pixivSession.mixIntoForYou && d.pixivSession.fanboxSessId.isNotEmpty()) async {
            withTimeoutOrNull(2800L) { try { PixivAPI.fetchSubTab(PixivSubTab.FANBOX, after = mixFanboxCursor) } catch (_: Throwable) { null } }
        } else null

        val v2Raw = v2Def?.await() ?: emptyList()
        val rResp = rDef?.await()
        val rTaste = rTasteDef?.await() ?: emptyList()
        val ofResp = ofDef?.await()
        val r34Resp = r34Def?.await()
        val xResp = xDef?.await()
        val prResp = personalRedditDef?.await()
        val longResp = longDef?.await()
        val pixivResp = pixivDef?.await()
        val fanboxResp = fanboxDef?.await()

        if (generation != loadGen) return@coroutineScope GoonedFeedResponse()
        ofResp?.after?.let { mixOfCursor = it }
        r34Resp?.after?.let { mixR34Cursor = it }
        xResp?.after?.let { mixXCursor = it }
        prResp?.after?.let { mixPersonalRedditCursor = it }
        longResp?.after?.let { mixLongCursor = it }
        pixivResp?.after?.let { mixPixivCursor = it }
        fanboxResp?.after?.let { mixFanboxCursor = it }

        return@coroutineScope withContext(Dispatchers.Default) {
        fun prepBucket(list: List<Gif>?): MutableList<Gif> =
            UserStore.shared.rankWithAlgorithm(
                (list ?: emptyList()).filter { isAllowedByForYouSources(it, fy) && !UserStore.shared.isBlockedByAlgorithm(it) }
            ).toMutableList()

        val v2Bucket = v2Raw.filter { isAllowedByForYouSources(it, fy) && !UserStore.shared.isBlockedByAlgorithm(it) }.toMutableList()
        val redditBucket = prepBucket(((rResp?.posts ?: emptyList()) + rTaste).distinctBy { it.id })
        val ofBucket = prepBucket(ofResp?.posts)
        val r34Bucket = prepBucket(r34Resp?.posts)
        val xBucket = prepBucket(xResp?.posts)
        val prBucket = prepBucket(prResp?.posts)
        val longBucket = prepBucket(longResp?.posts)
        val pixivBucket = prepBucket(pixivResp?.posts)
        val fanboxBucket = prepBucket(fanboxResp?.posts)

        data class DRRBucket(val key: String, val queue: MutableList<Gif>, val weight: Double, var credit: Double = 0.0)
        val sw = tasteState.sourceWeights
        val active = listOf(
            DRRBucket("v2", v2Bucket, 1.45),
            DRRBucket("reddit", redditBucket, maxOf(0.20, sw["reddit"] ?: 1.0)),
            DRRBucket("onlyfans", ofBucket, maxOf(0.20, sw["onlyfans"] ?: 1.0)),
            DRRBucket("x", xBucket, maxOf(0.20, sw["x"] ?: 1.0)),
            DRRBucket("rule34", r34Bucket, maxOf(0.20, sw["rule34"] ?: 0.90)),
            DRRBucket("long", longBucket, maxOf(0.20, sw["long"] ?: 0.95)),
            DRRBucket("pixiv", pixivBucket, maxOf(0.20, sw["pixiv"] ?: 0.85)),
            DRRBucket("fanbox", fanboxBucket, maxOf(0.20, sw["pixiv"] ?: 0.80)),
            DRRBucket("reddit_personal", prBucket, 0.55)
        ).filter { it.queue.isNotEmpty() }

        val totalW = active.sumOf { it.weight }.coerceAtLeast(0.01)
        val mixed = mutableListOf<Gif>()
        val targetCount = 54
        var guard = 0
        while (mixed.size < targetCount && active.any { it.queue.isNotEmpty() } && guard++ < 300) {
            for (b in active) {
                if (b.queue.isEmpty()) continue
                b.credit += (b.weight / totalW) * 1.24
                if (b.credit >= 0.24) {
                    b.credit -= 0.24
                    mixed.add(b.queue.removeAt(0))
                    if (mixed.size >= targetCount) break
                }
            }
        }
        val finalPosts = mixed.distinctBy { it.id }.filter { isAllowedByForYouSources(it, fy) }
        val nextCursor = rResp?.after ?: GoonedAPI.randomForYouCursor(Random.nextInt(1, 9) * 25)
        GoonedFeedResponse(finalPosts, nextCursor)
        }
    }

    private suspend fun loadDiskCache(key: String): List<Gif> = withContext(Dispatchers.IO) {
        val dir = File(FapFeedApplication.instance.cacheDir, "FeedDiskCache")
        val f = File(dir, key.replace(Regex("[^A-Za-z0-9_-]"), "_").take(80) + ".json")
        if (!f.exists()) return@withContext emptyList()
        CryptoBox.openCodable<List<Gif>>(f.readBytes()) ?: emptyList()
    }

    private fun saveDiskCache(posts: List<Gif>, key: String) {
        scope.launch(Dispatchers.IO) {
            val dir = File(FapFeedApplication.instance.cacheDir, "FeedDiskCache").apply { mkdirs() }
            val safeName = key.replace(Regex("[^A-Za-z0-9_-]"), "_").take(80) + ".json"
            val f = File(dir, safeName)
            val lock = diskCacheLocks.computeIfAbsent(safeName) { Any() }
            synchronized(lock) {
                CryptoBox.sealCodable(posts)?.let { bytes ->
                    val tmp = File(dir, "${f.name}.${java.util.UUID.randomUUID()}.tmp")
                    try {
                        tmp.writeBytes(bytes)
                        if (!tmp.renameTo(f)) {
                            tmp.copyTo(f, overwrite = true)
                            tmp.delete()
                        }
                    } catch (_: Throwable) {
                        tmp.delete()
                    }
                }
            }
        }
    }

    companion object {
        private val diskCacheLocks = java.util.concurrent.ConcurrentHashMap<String, Any>()
    }
}
