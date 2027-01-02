package com.bella.tinytiny

import android.content.Context
import android.util.Base64
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.time.Instant
import java.time.OffsetDateTime
import java.util.Calendar
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit
import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.ln
import kotlin.math.log10
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sqrt
import kotlin.random.Random

@Serializable
data class SessionInteraction(
    val postId: String,
    val tags: List<String>,
    val creatorKey: String? = null,
    val sourceKey: String = "reddit",
    val formatKey: String = "video",
    val styleKey: String? = null,
    val weight: Double = 1.0,
    val timestampMs: Long = 0L
)

@Serializable
data class BetaArm(
    val alpha: Double = 1.0,
    val beta: Double = 1.0
)

@Serializable
data class ClipCentroid(
    val vecB64: String,
    val count: Int = 1,
    val updatedAtSec: Double = 0.0
)

@Serializable
data class SeenVisualEntry(
    val id: String,
    val clipB64: String? = null,
    val dhash: String? = null,
    val seenAtSec: Double = 0.0
)

@Serializable
data class ThrowbackEntry(
    val id: String,
    val savedAtSec: Double = 0.0
)

@Serializable
data class AlgoV3State(
    // Layer 1: Long-term profile (half-lives: 21d tags, 30d creators, 14d sources & formats, 30d centroids)
    val tagWeights: Map<String, Double> = emptyMap(),
    val creatorWeights: Map<String, Double> = emptyMap(),
    val creatorCompletions: Map<String, Double> = emptyMap(),
    val creatorImpressions: Map<String, Int> = emptyMap(),
    val sourceWeights: Map<String, Double> = mapOf(
        "x" to 1.0,
        "reddit" to 1.0,
        "r34" to 0.9,
        "r34video" to 0.9,
        "erome" to 0.95,
        "onlyfans" to 1.0,
        "long" to 0.95
    ),
    val formatPrefs: Map<String, Double> = mapOf(
        "fmt:video" to 0.75,
        "fmt:gif" to 0.50,
        "fmt:image" to 0.35,
        "fmt:carousel" to 0.50,
        "len:short" to 0.60,
        "len:med" to 0.60,
        "len:long" to 0.45,
        "len:xlong" to 0.35,
        "orient:vertical" to 0.65,
        "orient:horizontal" to 0.45
    ),
    val dayTagWeights: Map<String, Double> = emptyMap(),
    val nightTagWeights: Map<String, Double> = emptyMap(),
    val lastDecayAtSec: Double = 0.0,

    // Layer 2: Session mood (persisted for 30-min session resume)
    val sessionInteractions: List<SessionInteraction> = emptyList(),
    val lastActiveAtMs: Long = 0L,

    // Layer 3: Separate negative model
    val skipTagPenalties: Map<String, Double> = emptyMap(),       // half-life 3d
    val skipCreatorPenalties: Map<String, Double> = emptyMap(),   // half-life 3d
    val notInterestedTags: Map<String, Double> = emptyMap(),      // half-life 60d
    val notInterestedCreators: Map<String, Double> = emptyMap(),  // half-life 60d
    val tagSkipCreators: Map<String, List<String>> = emptyMap(),  // narrow-first: tag cools after 3+ distinct creators

    // Layer 4: Personal tag co-occurrence graph
    val tagCoOccurrence: Map<String, Map<String, Double>> = emptyMap(),

    // Exploration Thompson Sampling arms + channel performance
    val armStats: Map<String, BetaArm> = emptyMap(),
    val channelStats: Map<String, BetaArm> = emptyMap(),

    // Phase 3: Multi-centroid CLIP visual taste + negative prototypes
    val posClipCentroids: List<ClipCentroid> = emptyList(),
    val negClipPrototypes: List<String> = emptyList(),

    // Phase 3: Cross-source 14-day visual seen history + 21-day throwback candidates
    val seenVisualEntries: List<SeenVisualEntry> = emptyList(),
    val throwbackEntries: List<ThrowbackEntry> = emptyList(),

    // Phase 3: On-device tiny SGD logistic ranker (28 features)
    val sgdWeights: List<Double> = emptyList(),
    val sgdBias: Double = 0.0,
    val sgdImpressions: Int = 0,

    // Cold-start tracking
    val totalInteractions: Int = 0
)

enum class AlgoV3SignalType(val baseWeight: Double) {
    DOWNLOAD_SAVE(10.0),
    FOLLOW_CREATOR(8.0),
    SWIPE_BACK(7.0),
    LOOP_3_PLUS(7.0),
    LOOP_2(5.0),
    SCRUB_REWIND(5.0),
    PROFILE_TAP(4.0),
    LIKE(4.0),
    LONG_PRESS_INFO(3.0),
    FULL_WATCH(3.0),
    UNMUTE(2.0),
    CAROUSEL_COMPLETE(2.0),
    PINCH_ZOOM(2.0),
    SEARCH_TERM(2.0),
    NOT_INTERESTED(-12.0),
    INSTANT_SKIP(-4.0),
    FAST_SKIP(-2.0),
    MILD_SKIP(-0.5),
    LEFT_APP_EARLY(-1.0)
}

sealed class AlgoV3QueueEvent {
    data class RerankTail(val reason: String) : AlgoV3QueueEvent()
    data class MoodDriftTopUp(val limit: Int = 15) : AlgoV3QueueEvent()
    data class InjectMoreLikeThis(val anchor: Gif) : AlgoV3QueueEvent()
}

private data class ActiveDwellSession(
    val post: Gif,
    val isImage: Boolean,
    val appearedAtMs: Long,
    var firstFrameAtMs: Long? = null,
    var bufferingStartMs: Long? = null,
    var accumulatedBufferingMs: Long = 0L,
    var backgroundStartMs: Long? = null,
    var accumulatedBackgroundMs: Long = 0L,
    var failed: Boolean = false,
    var loopCount: Int = 0
)

/**
 * FeedFap Algorithm v3 Engine (Phases 1, 2, and 3) — pure Kotlin (zero Compose dependencies).
 * Keeps all heavy ranking, CLIP vector math, Bloom filter encoding, SGD learning, and slate composition
 * out of @Composable functions so Android DEX register counts remain strictly under 255.
 */
class AlgoV3Engine private constructor() {
    companion object {
        val shared: AlgoV3Engine by lazy { AlgoV3Engine() }
        private const val STATE_FILENAME = "gooned_algo_v3.json"
        private const val SNAPSHOT_PREFS = "tt_algo_v3_snapshot"
        private const val SNAPSHOT_KEY = "foryou_next_8_v2"
        private const val SNAPSHOT_TS_KEY = "foryou_next_8_ts_v2"
        private const val SGD_FEATURE_COUNT = 28
        private const val SESSION_RESUME_MS = 30L * 60L * 1000L
        private const val COOLDOWN_MS = 45L * 60L * 1000L
        private const val FOURTEEN_DAYS_SEC = 14.0 * 86_400.0
        private const val TWENTY_ONE_DAYS_SEC = 21.0 * 86_400.0
        private const val CLIP_DIM = 512

        // Bloom filter exact contract: 4096 bytes (32768 bits), 3 hashes (Kirsch-Mitzenmacher matching VPS foryou-engine.js)
        fun buildSeenBloomBase64(keys: Collection<String>): String {
            val bytes = ByteArray(4096)
            for (raw in keys) {
                val norm = raw.trim().lowercase(Locale.ROOT)
                if (norm.isEmpty()) continue
                val utf8 = norm.toByteArray(Charsets.UTF_8)
                val h1 = fnv1a32(utf8)
                val h2 = djb2(utf8)
                setBit(bytes, h1 and 0x7FFF)
                setBit(bytes, (h1 + h2) and 0x7FFF)
                setBit(bytes, (h1 + 2 * h2) and 0x7FFF)
            }
            return Base64.encodeToString(bytes, Base64.NO_WRAP)
        }

        private fun setBit(bytes: ByteArray, bit: Int) {
            val idx = bit ushr 3
            bytes[idx] = (bytes[idx].toInt() or (1 shl (bit and 7))).toByte()
        }

        private fun fnv1a32(bytes: ByteArray): Int {
            var hash = 0x811c9dc5.toInt()
            for (b in bytes) {
                hash = hash xor (b.toInt() and 0xFF)
                hash *= 0x01000193
            }
            return hash
        }

        private fun djb2(bytes: ByteArray): Int {
            var hash = 5381
            for (b in bytes) {
                hash = ((hash shl 5) + hash) + (b.toInt() and 0xFF)
            }
            return hash
        }

        fun decodeClipInt8(b64: String?): FloatArray? {
            if (b64.isNullOrBlank()) return null
            return try {
                val raw = Base64.decode(b64, Base64.DEFAULT)
                if (raw.size != CLIP_DIM) return null
                val out = FloatArray(CLIP_DIM)
                var normSq = 0f
                for (i in 0 until CLIP_DIM) {
                    val v = raw[i].toFloat() / 127f
                    out[i] = v
                    normSq += v * v
                }
                val norm = sqrt(normSq).coerceAtLeast(1e-6f)
                for (i in 0 until CLIP_DIM) out[i] /= norm
                out
            } catch (_: Throwable) {
                null
            }
        }

        fun encodeClipInt8(vec: FloatArray): String {
            var normSq = 0f
            for (v in vec) normSq += v * v
            val norm = sqrt(normSq).coerceAtLeast(1e-6f)
            val bytes = ByteArray(vec.size)
            for (i in vec.indices) {
                val q = ((vec[i] / norm) * 127f).toInt().coerceIn(-127, 127)
                bytes[i] = q.toByte()
            }
            return Base64.encodeToString(bytes, Base64.NO_WRAP)
        }

        fun cosine(a: FloatArray, b: FloatArray): Double {
            if (a.size != b.size || a.isEmpty()) return 0.0
            var dot = 0.0
            for (i in a.indices) dot += a[i].toDouble() * b[i].toDouble()
            return dot.coerceIn(-1.0, 1.0)
        }

        fun dhashHamming(a: String?, b: String?): Int {
            if (a == null || b == null || a.length != 16 || b.length != 16) return 64
            return try {
                val va = java.lang.Long.parseUnsignedLong(a, 16)
                val vb = java.lang.Long.parseUnsignedLong(b, 16)
                java.lang.Long.bitCount(va xor vb)
            } catch (_: Throwable) {
                64
            }
        }

        private fun sigmoid(x: Double): Double = 1.0 / (1.0 + exp(-x.coerceIn(-20.0, 20.0)))
    }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val stateLock = Any()
    private val saveFileLock = Any()
    private var saveJob: Job? = null
    private var rerankDebounceJob: Job? = null

    val remoteConfig = MutableStateFlow(AlgoRemoteConfig())
    val state = MutableStateFlow(AlgoV3State())

    private val _queueEvents = MutableSharedFlow<AlgoV3QueueEvent>(extraBufferCapacity = 16)
    val queueEvents = _queueEvents.asSharedFlow()

    val isEnabled: Boolean
        get() = remoteConfig.value.enabled && UserStore.shared.data.value.settings.algorithmEnabled

    // Per-post cumulative signal tracker (enforces [-12, +15] per-post cap)
    private val perPostScoreCap = ConcurrentHashMap<String, Double>()
    // Per-post feature snapshot at impression time for online SGD learning
    private val impressionFeatures = ConcurrentHashMap<String, DoubleArray>()
    // Session-only 45-min cooldowns for tags and creators (after 3 consecutive fast skips)
    private val sessionCooldownUntilMs = ConcurrentHashMap<String, Long>()
    private val consecutiveFastSkipByKey = ConcurrentHashMap<String, Int>()
    // Streak tracking
    @Volatile private var consecutiveFastSkips = 0
    @Volatile private var consecutiveStrongPositives = 0
    @Volatile private var rideTheWaveRemaining = 0
    @Volatile private var rideTheWaveTags: Set<String> = emptySet()
    @Volatile private var rescueNoExploreRemaining = 0
    @Volatile private var sessionPostsServed = 0
    @Volatile private var postsSinceLastThrowback = 50
    // Boredom guard: rolling window of last 10 posts (completion ratio, wasSkip)
    private val recentOutcomes = ArrayDeque<Pair<Double, Boolean>>()
    // Mood drift baseline session vector
    @Volatile private var lastTopUpSessionVec: Map<String, Double> = emptyMap()
    @Volatile private var lastTopUpAtMs: Long = 0L
    // Decoded CLIP vector cache (postId -> FloatArray)
    private val clipCache = ConcurrentHashMap<String, FloatArray>()

    // Phase 2 VPS client (strict 2200ms timeout)
    private val v2HttpClient by lazy {
        FapFeedApplication.sharedHttpClient.newBuilder()
            .callTimeout(2200L, TimeUnit.MILLISECONDS)
            .connectTimeout(1500L, TimeUnit.MILLISECONDS)
            .readTimeout(2000L, TimeUnit.MILLISECONDS)
            .build()
    }

    private val stateFile: File
        get() = File(FapFeedApplication.instance.filesDir, STATE_FILENAME)

    val dwellTracker = DwellTracker()

    init {
        val loaded = try {
            if (stateFile.exists() && stateFile.length() > 0L) {
                CryptoBox.openCodable<AlgoV3State>(stateFile.readBytes()) ?: AlgoV3State()
            } else AlgoV3State()
        } catch (_: Throwable) {
            AlgoV3State()
        }
        val decayed = applyWallClockDecay(loaded)
        val resumed = applySessionResumeCheck(decayed)
        state.value = if (resumed.sgdWeights.size == SGD_FEATURE_COUNT) resumed
        else resumed.copy(sgdWeights = List(SGD_FEATURE_COUNT) { 0.0 })
    }

    fun updateRemoteConfig(cfg: AlgoRemoteConfig) {
        remoteConfig.value = cfg
    }

    fun reset() {
        synchronized(stateLock) {
            saveJob?.cancel()
            perPostScoreCap.clear()
            impressionFeatures.clear()
            sessionCooldownUntilMs.clear()
            consecutiveFastSkipByKey.clear()
            consecutiveFastSkips = 0
            consecutiveStrongPositives = 0
            rideTheWaveRemaining = 0
            rideTheWaveTags = emptySet()
            rescueNoExploreRemaining = 0
            sessionPostsServed = 0
            recentOutcomes.clear()
            lastTopUpSessionVec = emptyMap()
            clipCache.clear()
            state.value = AlgoV3State(sgdWeights = List(SGD_FEATURE_COUNT) { 0.0 })
        }
        clearInstantStartSnapshot()
        synchronized(saveFileLock) {
            runCatching { stateFile.delete() }
        }
    }

    private fun scheduleSave() {
        saveJob?.cancel()
        saveJob = scope.launch {
            delay(1800L)
            saveNow()
        }
    }

    fun saveNow() {
        val f = stateFile
        scope.launch {
            synchronized(saveFileLock) {
                val snap = state.value
                CryptoBox.sealCodable(snap)?.let { bytes ->
                    val tmp = File(f.parentFile, "${f.name}.${java.util.UUID.randomUUID()}.tmp")
                    try {
                        tmp.writeBytes(bytes)
                        if (!tmp.renameTo(f)) {
                            tmp.copyTo(f, overwrite = true)
                            tmp.delete()
                        }
                    } catch (_: Throwable) {
                        runCatching { tmp.delete() }
                    }
                }
            }
        }
    }

    // ------------------------------------------------------------------------
    // Phase 1: Stall-Corrected Dwell Tracker (§4.3)
    // ------------------------------------------------------------------------
    inner class DwellTracker {
        private val lock = Any()
        private var current: ActiveDwellSession? = null
        private val earlyFirstFrameMs = LinkedHashMap<String, Long>(16, 0.75f, false)

        fun onPostAppeared(post: Gif, isImage: Boolean, isSwipeBack: Boolean = false) {
            val now = System.currentTimeMillis()
            synchronized(lock) {
                val earlyTs = earlyFirstFrameMs.remove(post.id)
                val firstFrame = when {
                    isImage -> now
                    earlyTs != null -> max(now, earlyTs)
                    else -> null
                }
                current = ActiveDwellSession(
                    post = post,
                    isImage = isImage,
                    appearedAtMs = now,
                    firstFrameAtMs = firstFrame
                )
            }
            if (isSwipeBack) {
                recordSignal(post, AlgoV3SignalType.SWIPE_BACK)
            }
            if (!SmartTasteEngine.shared.isIncognito && isEnabled) {
                recordVisualSeen(post)
            }
        }

        fun onFirstFrameRendered(postId: String) {
            val now = System.currentTimeMillis()
            synchronized(lock) {
                val s = current
                if (s != null && s.post.id == postId) {
                    if (s.firstFrameAtMs == null) {
                        s.firstFrameAtMs = now
                        // Any buffering prior to first frame is before effective watch starts
                        s.bufferingStartMs = null
                        s.accumulatedBufferingMs = 0L
                    }
                } else {
                    if (earlyFirstFrameMs.size >= 16) {
                        earlyFirstFrameMs.entries.firstOrNull()?.let { earlyFirstFrameMs.remove(it.key) }
                    }
                    earlyFirstFrameMs[postId] = now
                }
            }
        }

        fun onBufferingChanged(postId: String, isBuffering: Boolean) {
            val now = System.currentTimeMillis()
            synchronized(lock) {
                val s = current ?: return
                if (s.post.id != postId || s.firstFrameAtMs == null) return
                if (isBuffering) {
                    if (s.bufferingStartMs == null) s.bufferingStartMs = now
                } else {
                    s.bufferingStartMs?.let { start ->
                        s.accumulatedBufferingMs += (now - start).coerceAtLeast(0L)
                        s.bufferingStartMs = null
                    }
                }
            }
        }

        fun onVisibilityChanged(isVisible: Boolean) {
            val now = System.currentTimeMillis()
            synchronized(lock) {
                val s = current ?: return
                if (!isVisible) {
                    if (s.backgroundStartMs == null) s.backgroundStartMs = now
                } else {
                    s.backgroundStartMs?.let { start ->
                        s.accumulatedBackgroundMs += (now - start).coerceAtLeast(0L)
                        s.backgroundStartMs = null
                    }
                }
            }
        }

        fun onMediaError(postId: String) {
            synchronized(lock) {
                val s = current ?: return
                if (s.post.id == postId) {
                    s.failed = true
                }
            }
        }

        fun onLoop(post: Gif) {
            val count = synchronized(lock) {
                val s = current
                if (s != null && s.post.id == post.id) {
                    s.loopCount += 1
                    s.loopCount
                } else 1
            }
            if (count == 2) {
                recordSignal(post, AlgoV3SignalType.LOOP_2)
                markThrowbackCandidate(post)
            } else if (count >= 3 && count <= 4) {
                // Additional +2 delta so total loop credit reaches +7 (per-post cap enforces ceiling)
                recordRawWeight(post, 2.0, isSkip = false, isExplicitNegative = false)
                markThrowbackCandidate(post)
            }
        }

        fun onPostDeparted(post: Gif, isAutoScroll: Boolean, leftApp: Boolean = false) {
            val now = System.currentTimeMillis()
            val snap = synchronized(lock) {
                val s = current
                if (s == null || s.post.id != post.id) return
                s.bufferingStartMs?.let { s.accumulatedBufferingMs += (now - it).coerceAtLeast(0L) }
                s.backgroundStartMs?.let { s.accumulatedBackgroundMs += (now - it).coerceAtLeast(0L) }
                current = null
                s
            }
            // §4.3: Failed media = neutral; never punish a post whose first frame never rendered
            if (snap.failed || snap.firstFrameAtMs == null) return

            val wallMs = (now - snap.firstFrameAtMs!!).coerceAtLeast(0L)
            val effectiveMs = (wallMs - snap.accumulatedBufferingMs - snap.accumulatedBackgroundMs).coerceAtLeast(0L)
            val effectiveSec = effectiveMs / 1000.0

            val dur = post.duration?.takeIf { it > 0.5 }
            val normDenom = if (!snap.isImage && dur != null) min(dur, 30.0) else 8.0
            val watchScore = (effectiveSec / normDenom).coerceIn(0.0, 1.5)
            val autoMult = if (isAutoScroll) 0.3 else 1.0

            // Track outcome for boredom guard & online SGD
            val isFastSkip = effectiveSec < 1.5 && watchScore < 0.45
            val completion = if (!snap.isImage && dur != null) (effectiveSec / dur).coerceIn(0.0, 1.5) else watchScore
            recordImpressionOutcome(post, completion = completion, isFastSkip = isFastSkip, effectiveSec = effectiveSec)

            if (leftApp && effectiveSec < 2.0) {
                recordRawWeight(post, AlgoV3SignalType.LEFT_APP_EARLY.baseWeight * autoMult, isSkip = false, isExplicitNegative = false)
                return
            }

            when {
                // Full watch >= 90% (duration-normalized)
                completion >= 0.90 || watchScore >= 0.95 -> {
                    val w = AlgoV3SignalType.FULL_WATCH.baseWeight * (0.75 + 0.25 * watchScore) * autoMult
                    recordRawWeight(post, w, isSkip = false, isExplicitNegative = false, completionRatio = completion)
                }
                effectiveSec >= 3.0 && watchScore >= 0.40 -> {
                    val w = 1.6 * watchScore * autoMult
                    recordRawWeight(post, w, isSkip = false, isExplicitNegative = false, completionRatio = completion)
                }
                // Instant skip < 0.6s after first frame
                effectiveSec < 0.6 && completion < 0.45 -> {
                    recordRawWeight(post, AlgoV3SignalType.INSTANT_SKIP.baseWeight * autoMult, isSkip = true, isExplicitNegative = false, completionRatio = completion)
                }
                // Fast skip 0.6-1.5s
                effectiveSec < 1.5 && completion < 0.45 -> {
                    recordRawWeight(post, AlgoV3SignalType.FAST_SKIP.baseWeight * autoMult, isSkip = true, isExplicitNegative = false, completionRatio = completion)
                }
                // Mild skip 1.5-3.0s
                effectiveSec < 3.0 && completion < 0.40 -> {
                    recordRawWeight(post, AlgoV3SignalType.MILD_SKIP.baseWeight * autoMult, isSkip = false, isExplicitNegative = false, completionRatio = completion)
                }
            }
        }
    }

    // ------------------------------------------------------------------------
    // Signal Ingestion (§4.1, §4.2, §5)
    // ------------------------------------------------------------------------
    fun recordSignal(post: Gif, type: AlgoV3SignalType, isAutoScroll: Boolean = false) {
        if (SmartTasteEngine.shared.isIncognito || !isEnabled) return
        val mult = if (isAutoScroll) 0.3 else 1.0
        val w = type.baseWeight * mult
        if (type == AlgoV3SignalType.DOWNLOAD_SAVE) markThrowbackCandidate(post)
        val isSkip = type == AlgoV3SignalType.INSTANT_SKIP || type == AlgoV3SignalType.FAST_SKIP
        val isNotInt = type == AlgoV3SignalType.NOT_INTERESTED
        recordRawWeight(post, w, isSkip = isSkip, isExplicitNegative = isNotInt)
        if (type == AlgoV3SignalType.LIKE || type == AlgoV3SignalType.DOWNLOAD_SAVE || type == AlgoV3SignalType.FOLLOW_CREATOR) {
            updateSgdForPost(post, label = 1.0)
        } else if (isNotInt) {
            updateSgdForPost(post, label = 0.0)
        }
    }

    fun recordSearchSignal(query: String) {
        if (SmartTasteEngine.shared.isIncognito || !isEnabled) return
        val tags = PornTagCatalog.extractRecognizedTagsFromQuery(query)
        if (tags.isEmpty()) return
        val nowMs = System.currentTimeMillis()
        synchronized(stateLock) {
            val s = state.value
            val nextTags = s.tagWeights.toMutableMap()
            for (t in tags) {
                nextTags[t] = ((nextTags[t] ?: 0.0) + AlgoV3SignalType.SEARCH_TERM.baseWeight).coerceIn(-12.0, 50.0)
            }
            val nextSession = (s.sessionInteractions + SessionInteraction(
                postId = "search_$nowMs",
                tags = tags,
                weight = AlgoV3SignalType.SEARCH_TERM.baseWeight,
                timestampMs = nowMs
            )).takeLast(16)
            state.value = s.copy(tagWeights = nextTags, sessionInteractions = nextSession, lastActiveAtMs = nowMs)
        }
        scheduleSave()
        triggerDebouncedRerank("search")
    }

    fun recordMoreLikeThis(post: Gif) {
        if (SmartTasteEngine.shared.isIncognito || !isEnabled) return
        recordRawWeight(post, 8.5, isSkip = false, isExplicitNegative = false)
        updateSgdForPost(post, label = 1.0)
        _queueEvents.tryEmit(AlgoV3QueueEvent.InjectMoreLikeThis(post))
    }

    private fun recordRawWeight(
        post: Gif,
        rawDelta: Double,
        isSkip: Boolean,
        isExplicitNegative: Boolean,
        completionRatio: Double? = null
    ) {
        if (SmartTasteEngine.shared.isIncognito || !isEnabled) return
        if (rawDelta == 0.0) return

        // Enforce per-post cap [-12, +15]
        val prevTotal = perPostScoreCap[post.id] ?: 0.0
        val coldMult = if (state.value.totalInteractions < 50) 3.0 else 1.0
        val scaledDelta = rawDelta * coldMult
        val clampedTotal = (prevTotal + scaledDelta).coerceIn(-12.0, 15.0)
        val effectiveDelta = clampedTotal - prevTotal
        if (abs(effectiveDelta) < 0.05) return
        if (perPostScoreCap.size > 1500) perPostScoreCap.clear()
        perPostScoreCap[post.id] = clampedTotal

        val cats = UserStore.shared.categories.value
        val directTags = (SmartTasteEngine.extractDirectTagsOnly(post, cats) + post.styleTags.map { PornTagCatalog.normalize(it) })
            .filter { it.isNotEmpty() && !MediaMetaRegistry.isStopTag(it) }
            .distinct()
        val creatorKey = SmartTasteEngine.creatorClusterKey(post)
        val sourceKey = v2SourceKey(post)
        val formatKey = formatBucket(post)
        val lengthKey = lengthBucket(post)
        val styleKey = styleBucket(post, directTags)
        val orientKey = orientationBucket(post)
        val nowMs = System.currentTimeMillis()
        val isLateNight = isLateNightHour()

        // Streak & cooldown tracking
        if (isSkip) {
            consecutiveFastSkips++
            consecutiveStrongPositives = 0
            // 3 consecutive fast skips on same tag/creator -> 45 min session cooldown
            if (creatorKey != null) {
                val cnt = (consecutiveFastSkipByKey[creatorKey] ?: 0) + 1
                consecutiveFastSkipByKey[creatorKey] = cnt
                if (cnt >= 3) {
                    sessionCooldownUntilMs[creatorKey] = nowMs + COOLDOWN_MS
                    consecutiveFastSkipByKey[creatorKey] = 0
                }
            }
            directTags.firstOrNull()?.let { pTag ->
                val tk = "tag:$pTag"
                val cnt = (consecutiveFastSkipByKey[tk] ?: 0) + 1
                consecutiveFastSkipByKey[tk] = cnt
                if (cnt >= 3) {
                    sessionCooldownUntilMs[tk] = nowMs + COOLDOWN_MS
                    consecutiveFastSkipByKey[tk] = 0
                }
            }
            if (consecutiveFastSkips >= 3) {
                rescueNoExploreRemaining = 5
            }
        } else if (rawDelta >= 4.0) {
            consecutiveFastSkips = 0
            consecutiveFastSkipByKey.clear()
            consecutiveStrongPositives++
            if (consecutiveStrongPositives >= 2 && directTags.isNotEmpty()) {
                rideTheWaveRemaining = 8
                rideTheWaveTags = directTags.take(4).toSet()
            }
        } else if (rawDelta > 0.0) {
            consecutiveFastSkips = 0
        }

        val decodedClip = getClipVector(post)

        synchronized(stateLock) {
            var s = applyWallClockDecay(state.value)
            val nextTags = s.tagWeights.toMutableMap()
            val nextCreators = s.creatorWeights.toMutableMap()
            val nextCreComp = s.creatorCompletions.toMutableMap()
            val nextCreImp = s.creatorImpressions.toMutableMap()
            val nextSources = s.sourceWeights.toMutableMap()
            val nextFormats = s.formatPrefs.toMutableMap()
            val nextDayTags = s.dayTagWeights.toMutableMap()
            val nextNightTags = s.nightTagWeights.toMutableMap()
            val nextSkipTags = s.skipTagPenalties.toMutableMap()
            val nextSkipCreators = s.skipCreatorPenalties.toMutableMap()
            val nextNotIntTags = s.notInterestedTags.toMutableMap()
            val nextNotIntCreators = s.notInterestedCreators.toMutableMap()
            val nextTagSkipCreators = s.tagSkipCreators.toMutableMap()
            val nextCoOcc = s.tagCoOccurrence.mapValues { it.value.toMutableMap() }.toMutableMap()
            val nextArms = s.armStats.toMutableMap()
            val nextChannels = s.channelStats.toMutableMap()
            var nextPosCentroids = s.posClipCentroids
            var nextNegProtos = s.negClipPrototypes
            var nextSession = s.sessionInteractions

            if (effectiveDelta > 0.0) {
                // Positive updates -> Long-term + Time-of-day + Co-occurrence + Session + CLIP centroids
                for (t in directTags) {
                    nextTags[t] = ((nextTags[t] ?: 0.0) + effectiveDelta * 0.45).coerceIn(0.0, 50.0)
                    if (isLateNight) {
                        nextNightTags[t] = ((nextNightTags[t] ?: 0.0) + effectiveDelta * 0.35).coerceIn(0.0, 35.0)
                    } else {
                        nextDayTags[t] = ((nextDayTags[t] ?: 0.0) + effectiveDelta * 0.35).coerceIn(0.0, 35.0)
                    }
                    // Update Thompson sampling arm
                    val armKey = "tag:$t"
                    val prevArm = nextArms[armKey] ?: BetaArm()
                    nextArms[armKey] = prevArm.copy(alpha = min(80.0, prevArm.alpha + 0.5))
                }
                if (creatorKey != null) {
                    nextCreators[creatorKey] = ((nextCreators[creatorKey] ?: 0.0) + effectiveDelta * 0.65).coerceIn(0.0, 50.0)
                    val armKey = "creator:$creatorKey"
                    val prevArm = nextArms[armKey] ?: BetaArm()
                    nextArms[armKey] = prevArm.copy(alpha = min(80.0, prevArm.alpha + 0.6))
                }
                nextSources[sourceKey] = ((nextSources[sourceKey] ?: 1.0) + min(0.15, effectiveDelta * 0.02)).coerceIn(0.25, 2.5)
                updateFormatEma(nextFormats, formatKey, target = 1.0, alpha = 0.08)
                lengthKey?.let { updateFormatEma(nextFormats, it, target = 1.0, alpha = 0.08) }
                styleKey?.let { updateFormatEma(nextFormats, it, target = 1.0, alpha = 0.10) }
                orientKey?.let { updateFormatEma(nextFormats, it, target = 1.0, alpha = 0.06) }

                // Personal Tag Co-Occurrence Graph (§5.5)
                if (effectiveDelta >= 3.0 && directTags.size >= 2) {
                    val topT = directTags.take(6)
                    for (i in topT.indices) {
                        val a = topT[i]
                        val edges = nextCoOcc.getOrPut(a) { mutableMapOf() }
                        for (j in topT.indices) {
                            if (i == j) continue
                            val b = topT[j]
                            edges[b] = min(30.0, (edges[b] ?: 0.0) + effectiveDelta * 0.25)
                        }
                        if (edges.size > 16) {
                            val keep = edges.entries.sortedByDescending { it.value }.take(12).associate { it.key to it.value }
                            edges.clear(); edges.putAll(keep)
                        }
                    }
                    if (nextCoOcc.size > 240) {
                        val drop = nextCoOcc.keys.take(nextCoOcc.size - 200)
                        drop.forEach { nextCoOcc.remove(it) }
                    }
                }

                // Session mood vector (§5.2): keep last 12 strong interactions
                if (effectiveDelta >= 2.0) {
                    nextSession = (nextSession + SessionInteraction(
                        postId = post.id,
                        tags = directTags.take(6),
                        creatorKey = creatorKey,
                        sourceKey = sourceKey,
                        formatKey = formatKey,
                        styleKey = styleKey,
                        weight = effectiveDelta,
                        timestampMs = nowMs
                    )).takeLast(12)
                }

                // Multi-centroid CLIP update (Phase 3)
                if (decodedClip != null && effectiveDelta >= 3.5) {
                    nextPosCentroids = updateClipCentroids(nextPosCentroids, decodedClip)
                }

                // Channel performance feedback
                post.retrievalChannel?.let { ch ->
                    val prev = nextChannels[ch] ?: BetaArm(2.0, 2.0)
                    nextChannels[ch] = prev.copy(alpha = min(100.0, prev.alpha + 0.6))
                }
            } else {
                // Separate Negative Model (§5.3) — narrow-first!
                val mag = abs(effectiveDelta)
                if (isExplicitNegative) {
                    if (creatorKey != null) {
                        nextNotIntCreators[creatorKey] = min(30.0, (nextNotIntCreators[creatorKey] ?: 0.0) + mag)
                        sessionCooldownUntilMs[creatorKey] = nowMs + COOLDOWN_MS * 2
                    }
                    for (t in directTags) {
                        nextNotIntTags[t] = min(25.0, (nextNotIntTags[t] ?: 0.0) + mag * 0.35)
                        val armKey = "tag:$t"
                        val prevArm = nextArms[armKey] ?: BetaArm()
                        nextArms[armKey] = prevArm.copy(beta = min(80.0, prevArm.beta + 1.5))
                    }
                    if (decodedClip != null) {
                        val b64 = post.clipVec ?: encodeClipInt8(decodedClip)
                        nextNegProtos = (listOf(b64) + nextNegProtos).distinct().take(24)
                    }
                } else {
                    // Narrow-first skip suppression: cool creator first; cool tag ONLY after skips across 3+ distinct creators
                    if (creatorKey != null) {
                        nextSkipCreators[creatorKey] = min(20.0, (nextSkipCreators[creatorKey] ?: 0.0) + mag * 0.8)
                        val armKey = "creator:$creatorKey"
                        val prevArm = nextArms[armKey] ?: BetaArm()
                        nextArms[armKey] = prevArm.copy(beta = min(80.0, prevArm.beta + 0.6))
                    }
                    val creToken = creatorKey ?: "anon:${post.id.take(8)}"
                    for (t in directTags) {
                        val list = (nextTagSkipCreators[t] ?: emptyList()).toMutableList()
                        if (creToken !in list) list.add(creToken)
                        if (list.size > 8) list.removeAt(0)
                        nextTagSkipCreators[t] = list
                        if (list.size >= 3) {
                            nextSkipTags[t] = min(20.0, (nextSkipTags[t] ?: 0.0) + mag * 0.5)
                            val armKey = "tag:$t"
                            val prevArm = nextArms[armKey] ?: BetaArm()
                            nextArms[armKey] = prevArm.copy(beta = min(80.0, prevArm.beta + 0.5))
                        }
                    }
                    if (decodedClip != null && mag >= 3.5) {
                        val b64 = post.clipVec ?: encodeClipInt8(decodedClip)
                        nextNegProtos = (listOf(b64) + nextNegProtos).distinct().take(24)
                    }
                }
                nextSources[sourceKey] = ((nextSources[sourceKey] ?: 1.0) - min(0.08, mag * 0.01)).coerceIn(0.25, 2.5)
                updateFormatEma(nextFormats, formatKey, target = 0.0, alpha = 0.04)
                post.retrievalChannel?.let { ch ->
                    val prev = nextChannels[ch] ?: BetaArm(2.0, 2.0)
                    nextChannels[ch] = prev.copy(beta = min(100.0, prev.beta + 0.6))
                }
            }

            // Creator completion rate EMA
            if (creatorKey != null && completionRatio != null) {
                val prevImp = nextCreImp[creatorKey] ?: 0
                val prevRate = nextCreComp[creatorKey] ?: 0.5
                nextCreImp[creatorKey] = prevImp + 1
                nextCreComp[creatorKey] = (prevRate * 0.8 + completionRatio.coerceIn(0.0, 1.0) * 0.2)
            }

            // Prune maps to keep state compact
            if (nextArms.size > 300) {
                val keep = nextArms.entries.sortedByDescending { it.value.alpha + it.value.beta }.take(240).associate { it.key to it.value }
                nextArms.clear(); nextArms.putAll(keep)
            }

            s = s.copy(
                tagWeights = nextTags,
                creatorWeights = nextCreators,
                creatorCompletions = nextCreComp,
                creatorImpressions = nextCreImp,
                sourceWeights = nextSources,
                formatPrefs = nextFormats,
                dayTagWeights = nextDayTags,
                nightTagWeights = nextNightTags,
                sessionInteractions = nextSession,
                lastActiveAtMs = nowMs,
                skipTagPenalties = nextSkipTags,
                skipCreatorPenalties = nextSkipCreators,
                notInterestedTags = nextNotIntTags,
                notInterestedCreators = nextNotIntCreators,
                tagSkipCreators = nextTagSkipCreators,
                tagCoOccurrence = nextCoOcc,
                armStats = nextArms,
                channelStats = nextChannels,
                posClipCentroids = nextPosCentroids,
                negClipPrototypes = nextNegProtos,
                totalInteractions = s.totalInteractions + 1
            )
            state.value = s
        }

        scheduleSave()

        // §9: On every strong signal (|weight| >= 3), debounced 300ms -> live re-rank queue tail
        if (abs(rawDelta) >= 3.0) {
            triggerDebouncedRerank("signal:${rawDelta}")
        }
        // §9: Mood drift top-up if session vector moved > 0.25 cosine
        checkMoodDriftAndEmitTopUp()
    }

    private fun triggerDebouncedRerank(reason: String) {
        rerankDebounceJob?.cancel()
        rerankDebounceJob = scope.launch {
            delay(300L)
            _queueEvents.tryEmit(AlgoV3QueueEvent.RerankTail(reason))
        }
    }

    private fun checkMoodDriftAndEmitTopUp() {
        val now = System.currentTimeMillis()
        if (now - lastTopUpAtMs < 12_000L) return
        val curVec = computeSessionTagVector(state.value.sessionInteractions)
        if (curVec.size < 2) return
        if (lastTopUpSessionVec.isEmpty()) {
            lastTopUpSessionVec = curVec
            return
        }
        val cos = mapCosine(curVec, lastTopUpSessionVec)
        if (1.0 - cos > 0.25) {
            lastTopUpSessionVec = curVec
            lastTopUpAtMs = now
            _queueEvents.tryEmit(AlgoV3QueueEvent.MoodDriftTopUp(limit = 15))
        }
    }

    // ------------------------------------------------------------------------
    // Decay & Session Resume (§5.1, §5.2, §5.3)
    // ------------------------------------------------------------------------
    private fun applyWallClockDecay(raw: AlgoV3State): AlgoV3State {
        val nowSec = System.currentTimeMillis() / 1000.0
        val last = raw.lastDecayAtSec
        if (last <= 0.0) return raw.copy(lastDecayAtSec = nowSec)
        val elapsedSec = nowSec - last
        if (elapsedSec < 21_600.0) return raw // at most once per 6h
        val days = elapsedSec / 86_400.0

        val f21 = 0.5.pow(days / 21.0) // tags
        val f30 = 0.5.pow(days / 30.0) // creators & centroids
        val f14 = 0.5.pow(days / 14.0) // sources & formats
        val f3 = 0.5.pow(days / 3.0)   // skip penalties
        val f60 = 0.5.pow(days / 60.0) // not interested

        val seenCutoff = nowSec - FOURTEEN_DAYS_SEC
        val keptSeen = raw.seenVisualEntries.filter { it.seenAtSec >= seenCutoff }.takeLast(1500)
        val keptCentroids = raw.posClipCentroids.filter { (nowSec - it.updatedAtSec) < 90.0 * 86_400.0 }
            .map { it.copy(count = max(1, (it.count * f30).toInt())) }

        return raw.copy(
            tagWeights = raw.tagWeights.mapValues { it.value * f21 }.filterValues { it > 0.08 },
            creatorWeights = raw.creatorWeights.mapValues { it.value * f30 }.filterValues { it > 0.08 },
            sourceWeights = raw.sourceWeights.mapValues { 1.0 + (it.value - 1.0) * f14 },
            formatPrefs = raw.formatPrefs.mapValues { 0.5 + (it.value - 0.5) * f14 },
            dayTagWeights = raw.dayTagWeights.mapValues { it.value * f21 }.filterValues { it > 0.08 },
            nightTagWeights = raw.nightTagWeights.mapValues { it.value * f21 }.filterValues { it > 0.08 },
            skipTagPenalties = raw.skipTagPenalties.mapValues { it.value * f3 }.filterValues { it > 0.10 },
            skipCreatorPenalties = raw.skipCreatorPenalties.mapValues { it.value * f3 }.filterValues { it > 0.10 },
            notInterestedTags = raw.notInterestedTags.mapValues { it.value * f60 }.filterValues { it > 0.15 },
            notInterestedCreators = raw.notInterestedCreators.mapValues { it.value * f60 }.filterValues { it > 0.15 },
            posClipCentroids = keptCentroids,
            seenVisualEntries = keptSeen,
            lastDecayAtSec = nowSec
        )
    }

    private fun applySessionResumeCheck(raw: AlgoV3State): AlgoV3State {
        val nowMs = System.currentTimeMillis()
        if (raw.lastActiveAtMs <= 0L) return raw
        return if (nowMs - raw.lastActiveAtMs > SESSION_RESUME_MS) {
            // More than 30 min idle -> fade session back toward long-term
            raw.copy(sessionInteractions = emptyList())
        } else {
            raw
        }
    }

    // ------------------------------------------------------------------------
    // Phase 3: Multi-Centroid CLIP Visual Taste + Cross-Source Duplicate Killer
    // ------------------------------------------------------------------------
    private fun getClipVector(post: Gif): FloatArray? {
        val b64 = post.clipVec ?: return null
        clipCache[post.id]?.let { return it }
        val decoded = decodeClipInt8(b64) ?: return null
        if (clipCache.size > 1500) clipCache.clear()
        clipCache[post.id] = decoded
        return decoded
    }

    private fun updateClipCentroids(existing: List<ClipCentroid>, vec: FloatArray): List<ClipCentroid> {
        val nowSec = System.currentTimeMillis() / 1000.0
        if (existing.size < 3) {
            return existing + ClipCentroid(encodeClipInt8(vec), count = 1, updatedAtSec = nowSec)
        }
        var bestIdx = -1
        var bestSim = -2.0
        val decoded = existing.map { decodeClipInt8(it.vecB64) }
        for (i in decoded.indices) {
            val c = decoded[i] ?: continue
            val sim = cosine(c, vec)
            if (sim > bestSim) {
                bestSim = sim
                bestIdx = i
            }
        }
        // If distinct new visual cluster and k < 6, open a new centroid
        if (bestSim < 0.72 && existing.size < 6) {
            return existing + ClipCentroid(encodeClipInt8(vec), count = 1, updatedAtSec = nowSec)
        }
        if (bestIdx < 0) return existing
        val oldC = decoded[bestIdx] ?: return existing
        val oldCount = existing[bestIdx].count.coerceAtLeast(1)
        val merged = FloatArray(CLIP_DIM) { i ->
            (oldC[i] * oldCount + vec[i]) / (oldCount + 1)
        }
        val next = existing.toMutableList()
        next[bestIdx] = ClipCentroid(encodeClipInt8(merged), count = min(200, oldCount + 1), updatedAtSec = nowSec)
        return next
    }

    fun isCrossSourceVisualDuplicate(post: Gif): Boolean {
        val s = state.value
        val nowSec = System.currentTimeMillis() / 1000.0

        // §10: Re-surfacing rule: saved/looped post may return after 21+ days, max 1 per 50 posts
        if (postsSinceLastThrowback >= 50) {
            val tb = s.throwbackEntries.firstOrNull { it.id == post.id }
            if (tb != null && (nowSec - tb.savedAtSec) >= TWENTY_ONE_DAYS_SEC) {
                return false
            }
        }

        val candClip = getClipVector(post)
        val candHash = post.dhash?.takeIf { it.length == 16 }
        if (candClip == null && candHash == null) return false

        val cutoff = nowSec - FOURTEEN_DAYS_SEC
        for (entry in s.seenVisualEntries) {
            if (entry.seenAtSec < cutoff || entry.id == post.id) continue
            if (candHash != null && entry.dhash != null && dhashHamming(candHash, entry.dhash) <= 7) {
                return true
            }
            if (candClip != null && entry.clipB64 != null) {
                val prevVec = clipCache[entry.id] ?: decodeClipInt8(entry.clipB64)?.also {
                    if (clipCache.size < 1500) clipCache[entry.id] = it
                }
                if (prevVec != null && cosine(candClip, prevVec) >= 0.97) {
                    return true
                }
            }
        }
        return false
    }

    private fun recordVisualSeen(post: Gif) {
        val clip = post.clipVec?.takeIf { it.isNotBlank() }
        val hash = post.dhash?.takeIf { it.length == 16 }
        if (clip == null && hash == null) return
        val nowSec = System.currentTimeMillis() / 1000.0
        synchronized(stateLock) {
            val s = state.value
            if (s.seenVisualEntries.any { it.id == post.id }) return
            val next = (s.seenVisualEntries + SeenVisualEntry(post.id, clip, hash, nowSec)).takeLast(1500)
            state.value = s.copy(seenVisualEntries = next)
        }
        scheduleSave()
    }

    private fun markThrowbackCandidate(post: Gif) {
        val nowSec = System.currentTimeMillis() / 1000.0
        synchronized(stateLock) {
            val s = state.value
            val filtered = s.throwbackEntries.filterNot { it.id == post.id }
            state.value = s.copy(throwbackEntries = (filtered + ThrowbackEntry(post.id, nowSec)).takeLast(200))
        }
        scheduleSave()
    }

    // ------------------------------------------------------------------------
    // Phase 2: VPS Personal Retrieval (POST /v1/foryou/v2) + Instant-Start Snapshot
    // ------------------------------------------------------------------------
    suspend fun fetchForYouV2(limit: Int = 70): List<Gif> = withContext(Dispatchers.IO) {
        if (!isEnabled) return@withContext emptyList()
        try {
            val payload = buildTasteDigestJson(limit = limit)
            val req = Request.Builder()
                .url("${LicenseManager.DEFAULT_SERVER_URL}/v1/foryou/v2")
                .post(payload.toString().toRequestBody("application/json; charset=utf-8".toMediaType()))
                .build()

            v2HttpClient.newCall(req).execute().use { resp ->
                if (!resp.isSuccessful) return@withContext emptyList()
                val raw = resp.body?.string() ?: return@withContext emptyList()
                parseV2Response(raw)
            }
        } catch (_: Throwable) {
            emptyList()
        }
    }

    private fun buildTasteDigestJson(limit: Int): JSONObject {
        val s = state.value
        val algo = UserStore.shared.data.value.algorithm
        val tasteV2 = SmartTasteEngine.shared.state.value
        val fy = tasteV2.sourceSettings
        val sessionVec = computeSessionTagVector(s.sessionInteractions)

        // Top 10 long-term tags blended with pinned boostedTags
        val combinedTags = mutableMapOf<String, Double>()
        for ((k, v) in algo.tagWeights) if (v > 0.3) combinedTags[k] = (combinedTags[k] ?: 0.0) + v
        for ((k, v) in s.tagWeights) if (v > 0.3) combinedTags[k] = (combinedTags[k] ?: 0.0) + v * 1.2
        for (b in algo.boostedTags) {
            val norm = PornTagCatalog.normalize(b)
            if (norm.isNotEmpty()) combinedTags[norm] = max(combinedTags[norm] ?: 0.0, 25.0)
        }
        val maxTagW = combinedTags.values.maxOrNull()?.coerceAtLeast(1.0) ?: 1.0
        val tagsArr = JSONArray()
        combinedTags.entries.sortedByDescending { it.value }.take(10).forEach { (k, v) ->
            tagsArr.put(JSONArray().put(k).put((v / maxTagW).coerceIn(0.05, 1.0)))
        }

        // Top 5 session tags
        val maxSessW = sessionVec.values.maxOrNull()?.coerceAtLeast(1.0) ?: 1.0
        val sessionArr = JSONArray()
        sessionVec.entries.sortedByDescending { it.value }.take(5).forEach { (k, v) ->
            sessionArr.put(JSONArray().put(k).put((v / maxSessW).coerceIn(0.05, 1.0)))
        }

        // Top 12 creators
        val creatorsArr = JSONArray()
        val creatorPicks = mutableListOf<String>()
        s.creatorWeights.entries.sortedByDescending { it.value }.take(12).forEach { (k, _) ->
            creatorPicks.add(k)
        }
        UserStore.shared.data.value.followedXUsers.take(4).forEach { creatorPicks.add("x:@$it") }
        UserStore.shared.data.value.followedUsers.take(4).forEach { creatorPicks.add("reddit:$it") }
        creatorPicks.distinct().take(12).forEach { creatorsArr.put(it) }

        // Sources respecting ForYouSourceSettings
        val rawSrc = mutableMapOf<String, Double>()
        if (fy.includeX) rawSrc["x"] = s.sourceWeights["x"] ?: 1.0
        if (fy.includeReddit) {
            val rw = s.sourceWeights["reddit"] ?: 1.0
            rawSrc["reddit"] = rw
            rawSrc["redgifs"] = rw
        }
        if (fy.includeRule34) rawSrc["r34"] = s.sourceWeights["r34"] ?: 0.9
        if (fy.includeRule34Video) rawSrc["r34video"] = s.sourceWeights["r34video"] ?: 0.9
        if (fy.includeErome) rawSrc["erome"] = s.sourceWeights["erome"] ?: 0.95
        if (fy.includeOnlyFans) rawSrc["onlyfans"] = s.sourceWeights["onlyfans"] ?: 1.0
        val srcSum = rawSrc.values.sum().coerceAtLeast(0.01)
        val sourcesObj = JSONObject()
        for ((k, v) in rawSrc) sourcesObj.put(k, (v / srcSum))

        // Format preferences
        val formatObj = JSONObject().apply {
            put("video", (s.formatPrefs["fmt:video"] ?: algo.videoPreference).coerceIn(0.05, 0.98))
            put("short", (s.formatPrefs["len:short"] ?: 0.6).coerceIn(0.05, 0.98))
            put("style2d", (s.formatPrefs["style:2d"] ?: 0.4).coerceIn(0.05, 0.98))
        }

        // Avoid list (blocked + suppressed + notInterested + cooldowns)
        val avoidSet = linkedSetOf<String>()
        avoidSet.addAll(algo.blockedTags.map { PornTagCatalog.normalize(it) })
        avoidSet.addAll(tasteV2.suppressedTags)
        s.notInterestedTags.entries.filter { it.value >= 4.0 }.sortedByDescending { it.value }.take(12).forEach { avoidSet.add(it.key) }
        s.notInterestedCreators.entries.filter { it.value >= 4.0 }.sortedByDescending { it.value }.take(8).forEach { avoidSet.add(it.key) }
        val nowMs = System.currentTimeMillis()
        sessionCooldownUntilMs.entries.filter { it.value > nowMs }.forEach { avoidSet.add(it.key.removePrefix("tag:")) }
        val avoidArr = JSONArray()
        avoidSet.filter { it.isNotBlank() }.take(30).forEach { avoidArr.put(it) }

        // Seen Bloom Filter (last ~3000 keys)
        val seenKeys = ArrayList<String>(3000)
        val recentSeen = UserStore.shared.exportSnapshotForBackup().seenIDs.takeLast(2800)
        seenKeys.addAll(recentSeen)
        s.seenVisualEntries.takeLast(200).forEach { seenKeys.add(it.id) }
        val bloomB64 = buildSeenBloomBase64(seenKeys)

        // CLIP Centroids (Phase 3)
        val centroidsArr = JSONArray()
        s.posClipCentroids.take(6).forEach { centroidsArr.put(it.vecB64) }

        return JSONObject().apply {
            put("tags", tagsArr)
            put("session", sessionArr)
            put("creators", creatorsArr)
            put("sources", sourcesObj)
            put("format", formatObj)
            put("avoid", avoidArr)
            put("seenBloom", bloomB64)
            put("centroids", centroidsArr)
            put("limit", limit)
        }
    }

    private fun parseV2Response(raw: String): List<Gif> {
        val root = JSONObject(raw)
        val arr = root.optJSONArray("posts") ?: root.optJSONArray("items") ?: return emptyList()
        val out = ArrayList<Gif>(arr.length())
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i) ?: continue
            val id = o.optString("id", "").trim()
            if (id.isEmpty()) continue
            val styleList = mutableListOf<String>()
            o.optJSONArray("styleTags")?.let { st ->
                for (j in 0 until st.length()) {
                    val t = st.optString(j).trim()
                    if (t.isNotEmpty()) styleList.add(t)
                }
            }
            val tagsList = mutableListOf<String>()
            o.optJSONArray("tags")?.let { ta ->
                for (j in 0 until ta.length()) {
                    val t = ta.optString(j).trim()
                    if (t.isNotEmpty()) tagsList.add(t)
                }
            }
            val allRegTags = (tagsList + styleList).distinct()
            if (allRegTags.isNotEmpty()) {
                MediaMetaRegistry.register(postId = id, tags = allRegTags, creatorName = o.optString("author").takeIf { it.isNotBlank() && it != "null" })
            }
            fun optStr(k: String): String? = o.optString(k, "").takeIf { it.isNotEmpty() && it != "null" }
            val rawUrl = optStr("url")
            val rawVideoUrl = optStr("videoUrl")
            val rawSource = optStr("source")?.lowercase(Locale.ROOT)
            val isDeferredResolver = rawSource == "r34video" || id.startsWith("r34v_") ||
                rawSource == "erome" || id.startsWith("lv_er_")
            val isDirectVideo = !isDeferredResolver && rawVideoUrl != null && Gif.isPlayableVideoURLString(rawVideoUrl)
            val resolvedMediaUrl = if (isDeferredResolver) null else (optStr("mediaUrl") ?: rawVideoUrl ?: rawUrl)
            val resolvedMuxedUrl = if (isDeferredResolver) null else (optStr("muxedUrl") ?: if (isDirectVideo) rawVideoUrl else null)
            val resolvedMuxedUrlHd = if (isDeferredResolver) null else (optStr("muxedUrlHd") ?: if (isDirectVideo) rawVideoUrl else null)
            val resolvedHlsUrl = if (isDeferredResolver) null else (optStr("hlsUrl") ?: rawVideoUrl?.takeIf { it.contains(".m3u8", ignoreCase = true) })
            val resolvedThumb = optStr("thumbnailUrl") ?: optStr("thumbUrl")
            val resolvedPoster = optStr("posterUrl") ?: optStr("thumbUrl")
            val resolvedUpvotes = when {
                o.has("upvotes") && !o.isNull("upvotes") -> o.optInt("upvotes")
                o.has("score") && !o.isNull("score") -> o.optInt("score")
                else -> null
            }
            val resolvedCreatedUtc = optStr("createdUtc")
                ?: o.optLong("createdAt", 0L).takeIf { it > 0L }?.let { Instant.ofEpochSecond(it).toString() }
            val gif = Gif(
                id = id,
                title = optStr("title"),
                author = optStr("author"),
                subreddit = optStr("subreddit"),
                upvotes = resolvedUpvotes,
                duration = if (o.has("duration") && !o.isNull("duration")) o.optDouble("duration").takeIf { it.isFinite() } else null,
                width = if (o.has("width") && !o.isNull("width")) o.optInt("width").takeIf { it > 0 } else null,
                height = if (o.has("height") && !o.isNull("height")) o.optInt("height").takeIf { it > 0 } else null,
                mediaType = optStr("mediaType"),
                mediaUrl = resolvedMediaUrl,
                muxedUrl = resolvedMuxedUrl,
                muxedUrlHd = resolvedMuxedUrlHd,
                hlsUrl = resolvedHlsUrl,
                posterUrl = resolvedPoster,
                thumbnailUrl = resolvedThumb,
                sourceUrl = optStr("sourceUrl") ?: rawUrl,
                permalink = optStr("permalink") ?: rawUrl,
                createdUtc = resolvedCreatedUtc,
                clipVec = optStr("clipVec"),
                dhash = optStr("dhash"),
                styleTags = styleList,
                retrievalChannel = optStr("retrievalChannel") ?: optStr("channel")
            )
            if (gif.hasPlayableMedia) out.add(gif)
        }
        return out
    }

    fun saveInstantStartSnapshot(upcomingForYou: List<Gif>) {
        val snap = upcomingForYou.filter { it.hasPlayableMedia }.take(8)
        if (snap.isEmpty()) return
        scope.launch {
            runCatching {
                val sealed = CryptoBox.sealCodable(snap) ?: return@launch
                val encoded = Base64.encodeToString(sealed, Base64.NO_WRAP)
                FapFeedApplication.instance
                    .getSharedPreferences(SNAPSHOT_PREFS, Context.MODE_PRIVATE)
                    .edit()
                    .putString(SNAPSHOT_KEY, encoded)
                    .putLong(SNAPSHOT_TS_KEY, System.currentTimeMillis())
                    .apply()
            }
        }
    }

    fun loadInstantStartSnapshot(): List<Gif> {
        return try {
            val prefs = FapFeedApplication.instance.getSharedPreferences(SNAPSHOT_PREFS, Context.MODE_PRIVATE)
            val ts = prefs.getLong(SNAPSHOT_TS_KEY, 0L)
            // Only restore snapshots fresher than 48 hours
            if (ts <= 0L || System.currentTimeMillis() - ts > 48L * 3_600_000L) return emptyList()
            val raw = prefs.getString(SNAPSHOT_KEY, null) ?: return emptyList()
            val bytes = Base64.decode(raw, Base64.DEFAULT)
            (CryptoBox.openCodable<List<Gif>>(bytes) ?: emptyList()).filter { it.hasPlayableMedia }
        } catch (_: Throwable) {
            emptyList()
        }
    }

    fun clearInstantStartSnapshot() {
        runCatching {
            FapFeedApplication.instance
                .getSharedPreferences(SNAPSHOT_PREFS, Context.MODE_PRIVATE)
                .edit()
                .clear()
                .apply()
        }
    }

    // ------------------------------------------------------------------------
    // Ranking + On-Device SGD Logistic Model (§7) + Slate Composer (§8)
    // ------------------------------------------------------------------------
    fun rankAndCompose(
        candidates: List<Gif>,
        isForYou: Boolean,
        isLiveRerank: Boolean = false
    ): List<Gif> {
        if (candidates.isEmpty()) return emptyList()
        if (!isEnabled) return UserStore.shared.rankWithAlgorithm(candidates)

        val cats = UserStore.shared.categories.value
        val s = state.value
        val cfg = remoteConfig.value
        val nowMs = System.currentTimeMillis()

        // Filter out blocked, disliked, and Phase 3 cross-source visual duplicates
        val filtered = candidates.filter { post ->
            !UserStore.shared.isBlockedByAlgorithm(post) && !isCrossSourceVisualDuplicate(post)
        }
        if (filtered.size <= 2) return filtered

        SmartTasteEngine.shared.ingestPostsIntoCreatorGraph(filtered, cats, boost = 0.35)

        // §14: Cold-start taste probe (first 20 posts = diverse high-popularity across sources/styles/formats)
        if (!isLiveRerank && isForYou && s.totalInteractions < 20 && sessionPostsServed < 20) {
            return composeColdStartProbe(filtered, cats)
        }

        val sessionVec = computeSessionTagVector(s.sessionInteractions)
        val longTermVec = mergeLongTermTagVector(s)
        val moodShift = sessionVec.size >= 2 && longTermVec.isNotEmpty() && mapCosine(sessionVec, longTermVec) < 0.55
        val sessionWeight = if (moodShift) cfg.moodShiftWeight else cfg.sessionWeight
        val isLateNight = isLateNightHour()

        // Pre-decode positive centroids and negative prototypes once per batch
        val posCentroids = s.posClipCentroids.mapNotNull { decodeClipInt8(it.vecB64) }
        val negProtos = s.negClipPrototypes.mapNotNull { decodeClipInt8(it) }

        data class ScoredCandidate(
            val post: Gif,
            val score: Double,
            val isExplore: Boolean,
            val isAdjacent: Boolean,
            val primaryTag: String?,
            val creatorKey: String?,
            val sourceKey: String,
            val isStaticImage: Boolean
        )

        val scored = ArrayList<ScoredCandidate>(filtered.size)
        for (post in filtered) {
            val tags = (SmartTasteEngine.extractExtendedTags(post, cats) + post.styleTags.map { PornTagCatalog.normalize(it) })
                .filter { it.isNotEmpty() && !MediaMetaRegistry.isStopTag(it) }
                .distinct()
            val cKey = SmartTasteEngine.creatorClusterKey(post)
            val srcKey = v2SourceKey(post)
            val feats = extractFeatures(
                post = post,
                tags = tags,
                cKey = cKey,
                srcKey = srcKey,
                s = s,
                sessionVec = sessionVec,
                longTermVec = longTermVec,
                posCentroids = posCentroids,
                negProtos = negProtos,
                moodShift = moodShift,
                isLateNight = isLateNight,
                nowMs = nowMs
            )

            // Store features for online SGD update when this post is viewed
            if (impressionFeatures.size > 1500) impressionFeatures.clear()
            impressionFeatures[post.id] = feats

            val handScore = computeHandTunedScore(feats, sessionWeight, post, tags, cKey, nowMs)
            val finalScore = blendWithSgd(handScore, feats, s)

            val isAdjacent = feats[3] > 0.25 && feats[0] < 0.45
            val chNorm = post.retrievalChannel?.trim()?.lowercase(Locale.ROOT)
            val isExplore = chNorm == "e" || chNorm == "explore" || chNorm == "f" || chNorm == "fresh" || feats[27] > 0.65
            scored.add(
                ScoredCandidate(
                    post = post,
                    score = finalScore,
                    isExplore = isExplore,
                    isAdjacent = isAdjacent,
                    primaryTag = tags.firstOrNull(),
                    creatorKey = cKey,
                    sourceKey = srcKey,
                    isStaticImage = post.isImage
                )
            )
        }

        scored.sortByDescending { it.score }

        // Apply Slate Composer (§8): Hook, 6-slot rhythm, Thompson exploration, Spacing, Streak reactions
        val remaining = scored.toMutableList()
        val result = ArrayList<Gif>(scored.size)
        val creatorSpacing = if (rideTheWaveRemaining > 0) 4 else cfg.creatorSpacing
        val maxSourceRun = cfg.maxSameSourceRun
        val videoRatio = s.formatPrefs["fmt:video"] ?: UserStore.shared.data.value.algorithm.videoPreference
        val boredomBoost = isBoredomTriggered()

        val recentCreators = ArrayDeque<String?>()
        val recentPrimaryTags = ArrayDeque<String?>()
        val recentSources = ArrayDeque<String>()
        var lastWasExplore = false
        var consecutiveImages = 0

        fun violatesSpacing(c: ScoredCandidate, strict: Boolean): Boolean {
            if (c.creatorKey != null && recentCreators.contains(c.creatorKey)) return true
            if (strict) {
                if (c.primaryTag != null && recentPrimaryTags.size >= 3 && recentPrimaryTags.all { it == c.primaryTag }) return true
                if (recentSources.size >= maxSourceRun && recentSources.all { it == c.sourceKey }) return true
                if (lastWasExplore && c.isExplore) return true
                if (videoRatio > 0.70 && consecutiveImages >= 2 && c.isStaticImage) return true
            }
            return false
        }

        fun pickCandidate(predicate: (ScoredCandidate) -> Boolean): ScoredCandidate? {
            val idx = remaining.indexOfFirst { !violatesSpacing(it, strict = true) && predicate(it) }
            if (idx >= 0) return remaining.removeAt(idx)
            val softIdx = remaining.indexOfFirst { !violatesSpacing(it, strict = false) && predicate(it) }
            if (softIdx >= 0) return remaining.removeAt(softIdx)
            return null
        }

        fun pickThompsonExplore(): ScoredCandidate? {
            val explorePool = remaining.withIndex()
                .filter { !violatesSpacing(it.value, strict = true) && (it.value.isExplore || it.value.score >= -1.0) }
                .take(16)
            if (explorePool.isEmpty()) return null
            var bestIdx = explorePool.first().index
            var bestSample = -1.0
            for (indexed in explorePool) {
                val c = indexed.value
                val armKey = c.primaryTag?.let { "tag:$it" } ?: c.creatorKey?.let { "creator:$it" } ?: "src:${c.sourceKey}"
                val arm = s.armStats[armKey] ?: BetaArm(1.0, 1.0)
                val sample = sampleBeta(arm.alpha, arm.beta) + (c.score * 0.015)
                if (sample > bestSample) {
                    bestSample = sample
                    bestIdx = indexed.index
                }
            }
            return remaining.removeAt(bestIdx)
        }

        val effectiveExploreRate = when {
            rescueNoExploreRemaining > 0 -> 0.0
            boredomBoost -> min(0.28, cfg.explorationRate + 0.12)
            SmartTasteEngine.shared.vibeMode.value == FeedVibeMode.DEEP_DIVE -> 0.05
            SmartTasteEngine.shared.vibeMode.value == FeedVibeMode.EXPLORE -> 0.30
            else -> cfg.explorationRate
        }

        var slot = 0
        while (remaining.isNotEmpty()) {
            val globalPos = sessionPostsServed + slot
            val chosen: ScoredCandidate = when {
                // §8.1 Session Hook: first 3 posts of every session = highest confidence
                !isLiveRerank && globalPos < 3 -> {
                    pickCandidate { !it.isExplore } ?: remaining.removeAt(0)
                }
                // §8.4 Rescue: inject highest-confidence post immediately and suppress exploration
                rescueNoExploreRemaining > 0 -> {
                    rescueNoExploreRemaining--
                    pickCandidate { !it.isExplore } ?: remaining.removeAt(0)
                }
                // §8.2 Repeating 6-slot rhythm: [Strong, Strong, Adjacent, Strong, FormatChange, Explore/Hot]
                else -> {
                    when (slot % 6) {
                        0, 1, 3 -> {
                            if (rideTheWaveRemaining > 0 && rideTheWaveTags.isNotEmpty()) {
                                rideTheWaveRemaining--
                                pickCandidate { it.primaryTag != null && it.primaryTag in rideTheWaveTags }
                                    ?: pickCandidate { !it.isExplore }
                                    ?: remaining.removeAt(0)
                            } else {
                                pickCandidate { !it.isExplore } ?: remaining.removeAt(0)
                            }
                        }
                        2 -> {
                            // Adjacent twist
                            pickCandidate { it.isAdjacent } ?: pickCandidate { true } ?: remaining.removeAt(0)
                        }
                        4 -> {
                            // Format change (respecting learned ratio)
                            val lastImg = consecutiveImages > 0
                            val wantImg = !lastImg && videoRatio < 0.85
                            pickCandidate { it.isStaticImage == wantImg }
                                ?: pickCandidate { true }
                                ?: remaining.removeAt(0)
                        }
                        else -> {
                            // Slot 5: Exploration (Thompson sampling) or Hot
                            if (effectiveExploreRate > 0.0 && !lastWasExplore && Random.nextDouble() < (effectiveExploreRate * 4.5).coerceIn(0.15, 0.90)) {
                                pickThompsonExplore() ?: remaining.removeAt(0)
                            } else {
                                pickCandidate { true } ?: remaining.removeAt(0)
                            }
                        }
                    }
                }
            }

            result.add(chosen.post)
            recentCreators.addLast(chosen.creatorKey)
            while (recentCreators.size > creatorSpacing) recentCreators.removeFirst()
            recentPrimaryTags.addLast(chosen.primaryTag)
            while (recentPrimaryTags.size > 3) recentPrimaryTags.removeFirst()
            recentSources.addLast(chosen.sourceKey)
            while (recentSources.size > maxSourceRun) recentSources.removeFirst()
            lastWasExplore = chosen.isExplore
            consecutiveImages = if (chosen.isStaticImage) consecutiveImages + 1 else 0
            slot++
        }

        if (!isLiveRerank) {
            sessionPostsServed += result.size
            postsSinceLastThrowback += result.size
        }
        return result
    }

    /**
     * "More like this": picks up to 5 closest tag + visual matches from the remaining pool
     * to inject right after the locked window (current + 3).
     */
    fun findClosestMatches(anchor: Gif, pool: List<Gif>, limit: Int = 5): List<Gif> {
        if (pool.isEmpty()) return emptyList()
        val cats = UserStore.shared.categories.value
        val anchorTags = (SmartTasteEngine.extractExtendedTags(anchor, cats) + anchor.styleTags.map { PornTagCatalog.normalize(it) }).toSet()
        val anchorClip = getClipVector(anchor)
        val anchorCreator = SmartTasteEngine.creatorClusterKey(anchor)

        return pool.map { cand ->
            val cTags = (SmartTasteEngine.extractExtendedTags(cand, cats) + cand.styleTags.map { PornTagCatalog.normalize(it) }).toSet()
            val tagOverlap = if (anchorTags.isEmpty() || cTags.isEmpty()) 0.0
            else anchorTags.intersect(cTags).size.toDouble() / sqrt((anchorTags.size * cTags.size).toDouble())
            val clipSim = if (anchorClip != null) {
                getClipVector(cand)?.let { cosine(anchorClip, it).coerceAtLeast(0.0) } ?: 0.0
            } else 0.0
            val sameCreator = if (anchorCreator != null && SmartTasteEngine.creatorClusterKey(cand) == anchorCreator) 0.35 else 0.0
            cand to (tagOverlap * 0.55 + clipSim * 0.45 + sameCreator)
        }.sortedByDescending { it.second }
            .filter { it.second > 0.05 }
            .take(limit)
            .map { it.first }
    }

    private fun composeColdStartProbe(candidates: List<Gif>, cats: List<GoonedCategory>): List<Gif> {
        // High-popularity diverse slate across sources, styles, and formats
        val byPop = candidates.sortedByDescending { it.upvotes ?: 0 }.toMutableList()
        val result = ArrayList<Gif>(byPop.size)
        val seenSources = mutableSetOf<String>()
        val seenStyles = mutableSetOf<String>()
        while (byPop.isNotEmpty()) {
            val pickIdx = byPop.indexOfFirst { g ->
                val src = v2SourceKey(g)
                val st = styleBucket(g, SmartTasteEngine.extractDirectTagsOnly(g, cats)) ?: "other"
                src !in seenSources || st !in seenStyles
            }.takeIf { it >= 0 } ?: 0
            val chosen = byPop.removeAt(pickIdx)
            seenSources.add(v2SourceKey(chosen))
            styleBucket(chosen, SmartTasteEngine.extractDirectTagsOnly(chosen, cats))?.let { seenStyles.add(it) }
            if (seenSources.size >= 4) seenSources.clear()
            if (seenStyles.size >= 3) seenStyles.clear()
            result.add(chosen)
        }
        sessionPostsServed += result.size
        return result
    }

    // ------------------------------------------------------------------------
    // Feature Extraction & Hand-Tuned + SGD Blending (§7.1, §7.2, §7.3)
    // ------------------------------------------------------------------------
    private fun extractFeatures(
        post: Gif,
        tags: List<String>,
        cKey: String?,
        srcKey: String,
        s: AlgoV3State,
        sessionVec: Map<String, Double>,
        longTermVec: Map<String, Double>,
        posCentroids: List<FloatArray>,
        negProtos: List<FloatArray>,
        moodShift: Boolean,
        isLateNight: Boolean,
        nowMs: Long
    ): DoubleArray {
        val f = DoubleArray(SGD_FEATURE_COUNT)
        val algo = UserStore.shared.data.value.algorithm
        val boostedSet = algo.boostedTags.map { PornTagCatalog.normalize(it) }.toSet()

        // 0: Long-term tag match
        var ltSum = 0.0
        var sessSum = 0.0
        var negSum = 0.0
        var coOccSum = 0.0
        var todSum = 0.0
        var novelCount = 0
        val todMap = if (isLateNight) s.nightTagWeights else s.dayTagWeights
        val topLongTags = longTermVec.entries.sortedByDescending { it.value }.take(8).map { it.key }

        for (t in tags) {
            val ltw = longTermVec[t] ?: 0.0
            if (ltw > 0.0) ltSum += ltw else novelCount++
            if (t in boostedSet) ltSum += 8.0
            sessSum += sessionVec[t] ?: 0.0
            negSum += (s.skipTagPenalties[t] ?: 0.0) + (s.notInterestedTags[t] ?: 0.0) * 1.5
            if ((sessionCooldownUntilMs["tag:$t"] ?: 0L) > nowMs) negSum += 8.0
            todSum += todMap[t] ?: 0.0
            for (seed in topLongTags) {
                coOccSum += (s.tagCoOccurrence[seed]?.get(t) ?: 0.0) * 0.2
            }
        }
        val denom = sqrt(max(1, tags.size).toDouble())
        f[0] = (ltSum / (denom * 12.0)).coerceIn(0.0, 1.5)
        f[1] = (sessSum / (denom * 8.0)).coerceIn(0.0, 1.5)
        f[2] = (negSum / (denom * 10.0)).coerceIn(0.0, 2.0)
        f[3] = (coOccSum / (denom * 6.0)).coerceIn(0.0, 1.2)

        // 4: Creator affinity, 5: Creator fatigue/neg, 6: Followed
        if (cKey != null) {
            val cw = (s.creatorWeights[cKey] ?: 0.0) + (SmartTasteEngine.shared.state.value.creatorWatchStats[cKey] ?: 0.0) * 0.5
            f[4] = (cw / 15.0).coerceIn(-1.0, 1.5)
            val cNeg = (s.skipCreatorPenalties[cKey] ?: 0.0) + (s.notInterestedCreators[cKey] ?: 0.0) * 1.5 +
                if ((sessionCooldownUntilMs[cKey] ?: 0L) > nowMs) 10.0 else 0.0
            f[5] = (cNeg / 10.0).coerceIn(0.0, 2.0)
        }
        val author = post.author?.trim()?.lowercase()?.replace("@", "")
        val curUser = UserStore.shared.data.value
        val followed = !author.isNullOrEmpty() && (
            curUser.followedUsers.any { it.equals(author, true) } ||
                curUser.followedXUsers.any { it.equals(author, true) } ||
                curUser.followedOFCreators.any { it.handle.equals(author, true) }
            )
        f[6] = if (followed) 1.0 else 0.0

        // 7: Source weight
        f[7] = ((s.sourceWeights[srcKey] ?: 1.0) - 0.5).coerceIn(-0.5, 1.5)

        // 8..12: Format, length, style, orientation, time-of-day
        f[8] = s.formatPrefs[formatBucket(post)] ?: 0.5
        f[9] = lengthBucket(post)?.let { s.formatPrefs[it] } ?: 0.5
        f[10] = styleBucket(post, tags)?.let { s.formatPrefs[it] } ?: 0.5
        f[11] = orientationBucket(post)?.let { s.formatPrefs[it] } ?: 0.5
        f[12] = (todSum / (denom * 8.0)).coerceIn(0.0, 1.0)

        // 13..15: Visual similarity (CLIP multi-centroid + negative prototype + 48-dim fallback)
        val candClip = getClipVector(post)
        if (candClip != null && (posCentroids.isNotEmpty() || negProtos.isNotEmpty())) {
            var bestPos = 0.0
            for (c in posCentroids) {
                val sim = cosine(candClip, c)
                if (sim > bestPos) bestPos = sim
            }
            var worstNeg = 0.0
            for (n in negProtos) {
                val sim = cosine(candClip, n)
                if (sim > worstNeg) worstNeg = sim
            }
            f[13] = bestPos.coerceIn(0.0, 1.0)
            f[14] = worstNeg.coerceIn(0.0, 1.0)
        }
        // Fallback 48-dim + VPS visual score
        f[15] = (VPSVisualAI.scoreFor(post.id) / 20.0).coerceIn(-1.5, 1.5)

        // 16: Freshness (decay over 7 days)
        f[16] = computeFreshness(post)
        // 17: Source popularity
        val up = (post.upvotes ?: 0).coerceAtLeast(0)
        f[17] = if (up > 1) (log10(up.toDouble()) / 4.0).coerceIn(0.0, 1.2) else 0.0

        // 18..23: Retrieval channel one-hot (A..F / VPS channel names)
        when (post.retrievalChannel?.trim()?.lowercase(Locale.ROOT)) {
            "a", "session" -> f[18] = 1.0
            "b", "core" -> f[19] = 1.0
            "c", "creators" -> f[20] = 1.0
            "d", "visual" -> f[21] = 1.0
            "e", "explore" -> f[22] = 1.0
            "f", "fresh" -> f[23] = 1.0
        }

        // 24..27: Context & novelty
        f[24] = if (moodShift) 1.0 else 0.0
        f[25] = if (!post.isImage) 1.0 else 0.0
        f[26] = if ((post.duration ?: 99.0) <= 10.0 && !post.isImage) 1.0 else 0.0
        f[27] = if (tags.isEmpty()) 0.5 else (novelCount.toDouble() / tags.size.toDouble()).coerceIn(0.0, 1.0)

        return f
    }

    private fun computeHandTunedScore(
        f: DoubleArray,
        sessionWeight: Double,
        post: Gif,
        tags: List<String>,
        cKey: String?,
        nowMs: Long
    ): Double {
        val longTermWeight = 1.0 - sessionWeight
        val tagAffinity = f[0] * longTermWeight + f[1] * sessionWeight + f[3] * 0.25 + f[12] * 0.20
        val creatorAffinity = f[4] * 0.8 + f[6] * 0.7
        val visualAffinity = f[13] * 1.15 - f[14] * 1.65 + f[15] * 0.5
        val fitAffinity = (f[7] * 0.4) + (f[8] - 0.5) * 0.6 + (f[9] - 0.5) * 0.4 + (f[10] - 0.5) * 0.5 + (f[11] - 0.5) * 0.25

        // §7.1: 3.0*P(completes) + 4.0*P(loops/saves) + 2.0*P(likes) - 5.0*P(fastSkip) + 0.6*freshness + 0.4*popularity
        val pCompletes = sigmoid(tagAffinity * 1.4 + creatorAffinity * 0.9 + fitAffinity + visualAffinity * 0.8 - f[2] * 1.2)
        val pLoopsOrSaves = sigmoid(tagAffinity * 1.6 + creatorAffinity * 1.3 + visualAffinity * 1.2 - f[2] * 1.5 - f[5] * 1.2)
        val pLikes = sigmoid(tagAffinity * 1.2 + creatorAffinity * 1.0 + f[17] * 0.5 - f[2] * 1.0)
        val pFastSkip = sigmoid(f[2] * 1.8 + f[5] * 1.6 + f[14] * 2.0 - tagAffinity * 1.2 - creatorAffinity * 0.8 - 0.6)

        var score = 3.0 * pCompletes + 4.0 * pLoopsOrSaves + 2.0 * pLikes - 5.0 * pFastSkip +
            0.6 * f[16] + 0.4 * f[17]

        // Incorporate existing SmartTasteEngine scoreAdjustment softly so legacy blocks/penalties remain respected
        score += (SmartTasteEngine.shared.scoreAdjustment(post, UserStore.shared.categories.value) * 0.08).coerceIn(-6.0, 4.0)

        // Ride the wave boost
        if (rideTheWaveRemaining > 0 && tags.any { it in rideTheWaveTags }) {
            score += 1.4
        }
        // Session cooldown penalty
        if (cKey != null && (sessionCooldownUntilMs[cKey] ?: 0L) > nowMs) {
            score -= 6.0
        }
        // Small jitter to prevent deterministic ties
        score += Random.nextDouble(-0.08, 0.08)
        return score
    }

    private fun blendWithSgd(handScore: Double, feats: DoubleArray, s: AlgoV3State): Double {
        if (s.sgdImpressions < 15 || s.sgdWeights.size != SGD_FEATURE_COUNT) return handScore
        var z = s.sgdBias
        for (i in 0 until SGD_FEATURE_COUNT) {
            z += s.sgdWeights[i] * feats[i]
        }
        val prob = sigmoid(z)
        // Map [0, 1] probability into hand-tuned score range [-3, +8]
        val learnedScore = -3.0 + prob * 11.0
        val blend = (0.20 + 0.50 * min(1.0, s.sgdImpressions / 500.0)).coerceIn(0.20, 0.70)
        return handScore * (1.0 - blend) + learnedScore * blend
    }

    private fun recordImpressionOutcome(post: Gif, completion: Double, isFastSkip: Boolean, effectiveSec: Double) {
        synchronized(stateLock) {
            recentOutcomes.addLast(completion to isFastSkip)
            while (recentOutcomes.size > 10) recentOutcomes.removeFirst()
        }
        val label = when {
            isFastSkip -> 0.0
            completion >= 0.75 || effectiveSec >= 8.0 -> 1.0
            else -> return
        }
        updateSgdForPost(post, label)
    }

    private fun updateSgdForPost(post: Gif, label: Double) {
        val feats = impressionFeatures[post.id] ?: return
        synchronized(stateLock) {
            val s = state.value
            val w = if (s.sgdWeights.size == SGD_FEATURE_COUNT) s.sgdWeights.toMutableList()
            else MutableList(SGD_FEATURE_COUNT) { 0.0 }
            var z = s.sgdBias
            for (i in 0 until SGD_FEATURE_COUNT) z += w[i] * feats[i]
            val pred = sigmoid(z)
            val err = pred - label
            val lr = 0.03
            val l2 = 0.001
            for (i in 0 until SGD_FEATURE_COUNT) {
                w[i] = (w[i] - lr * (err * feats[i] + l2 * w[i])).coerceIn(-4.0, 4.0)
            }
            val nextBias = (s.sgdBias - lr * err).coerceIn(-3.0, 3.0)
            state.value = s.copy(
                sgdWeights = w,
                sgdBias = nextBias,
                sgdImpressions = s.sgdImpressions + 1
            )
        }
        scheduleSave()
    }

    private fun isBoredomTriggered(): Boolean {
        synchronized(stateLock) {
            if (recentOutcomes.size < 10) return false
            val skips = recentOutcomes.count { it.second }
            if (skips > 1) return false
            val avgCompletion = recentOutcomes.map { it.first }.average()
            return avgCompletion < 0.35
        }
    }

    // ------------------------------------------------------------------------
    // Helpers (Vectors, Buckets, Thompson Beta Sampling)
    // ------------------------------------------------------------------------
    private fun computeSessionTagVector(interactions: List<SessionInteraction>): Map<String, Double> {
        if (interactions.isEmpty()) return emptyMap()
        val out = mutableMapOf<String, Double>()
        val n = interactions.size
        for (i in 0 until n) {
            val ageSwipes = (n - 1 - i).toDouble()
            // Half-life = 6 swipes
            val decay = 0.5.pow(ageSwipes / 6.0)
            val item = interactions[i]
            for (t in item.tags) {
                out[t] = (out[t] ?: 0.0) + item.weight * decay
            }
        }
        return out
    }

    private fun mergeLongTermTagVector(s: AlgoV3State): Map<String, Double> {
        val out = s.tagWeights.toMutableMap()
        for ((k, v) in UserStore.shared.data.value.algorithm.tagWeights) {
            if (v > 0.0) out[k] = (out[k] ?: 0.0) + v * 0.8
        }
        return out
    }

    private fun mapCosine(a: Map<String, Double>, b: Map<String, Double>): Double {
        if (a.isEmpty() || b.isEmpty()) return 1.0
        var dot = 0.0
        var normA = 0.0
        var normB = 0.0
        for ((k, va) in a) {
            normA += va * va
            b[k]?.let { vb -> dot += va * vb }
        }
        for ((_, vb) in b) normB += vb * vb
        if (normA <= 1e-9 || normB <= 1e-9) return 1.0
        return (dot / (sqrt(normA) * sqrt(normB))).coerceIn(0.0, 1.0)
    }

    private fun updateFormatEma(map: MutableMap<String, Double>, key: String, target: Double, alpha: Double) {
        val prev = map[key] ?: 0.5
        map[key] = (prev * (1.0 - alpha) + target * alpha).coerceIn(0.05, 0.95)
    }

    private fun v2SourceKey(post: Gif): String = when {
        post.isXPost -> "x"
        post.isRule34VideoPost -> "r34video"
        post.isRule34Post -> "r34"
        post.id.startsWith("lv_er_") || post.subreddit.equals("Erome", ignoreCase = true) -> "erome"
        post.isOnlyFansPost -> "onlyfans"
        post.isLongVideoPost -> "long"
        else -> "reddit"
    }

    private fun formatBucket(post: Gif): String {
        val album = MediaMetaRegistry.albumItems(post.id)
        if (album.size > 1) return "fmt:carousel"
        if (post.isImage) return "fmt:image"
        val url = (post.mediaUrl ?: post.muxedUrl ?: "").lowercase()
        if (url.endsWith(".gif") || (post.duration != null && post.duration!! <= 4.5)) return "fmt:gif"
        return "fmt:video"
    }

    private fun lengthBucket(post: Gif): String? {
        if (post.isImage) return null
        val d = post.duration?.takeIf { it > 0.0 } ?: return null
        return when {
            d < 10.0 -> "len:short"
            d < 30.0 -> "len:med"
            d < 90.0 -> "len:long"
            else -> "len:xlong"
        }
    }

    private fun styleBucket(post: Gif, tags: List<String>): String? {
        val all = (tags + post.styleTags).map { it.lowercase() }
        return when {
            all.any { it in setOf("3d", "sfm", "blender", "3d_hentai") } -> "style:3d"
            all.any { it in setOf("2d", "hentai", "rule34", "anime", "animated", "ahegao") } || post.isRule34Post -> "style:2d"
            all.any { it == "cosplay" } -> "style:cosplay"
            else -> "style:irl"
        }
    }

    private fun orientationBucket(post: Gif): String? {
        val w = post.width ?: return null
        val h = post.height ?: return null
        if (w <= 0 || h <= 0) return null
        return if (h >= w) "orient:vertical" else "orient:horizontal"
    }

    private fun isLateNightHour(): Boolean {
        val hour = Calendar.getInstance().get(Calendar.HOUR_OF_DAY)
        return hour >= 22 || hour < 5
    }

    private fun computeFreshness(post: Gif): Double {
        val raw = post.createdUtc ?: return 0.5
        return try {
            val epochMs = try {
                Instant.parse(raw).toEpochMilli()
            } catch (_: Throwable) {
                OffsetDateTime.parse(raw).toInstant().toEpochMilli()
            }
            val ageDays = ((System.currentTimeMillis() - epochMs).coerceAtLeast(0L)) / 86_400_000.0
            0.5.pow(ageDays / 7.0).coerceIn(0.05, 1.0)
        } catch (_: Throwable) {
            0.5
        }
    }

    // Marsaglia-Tsang Gamma sampler -> Beta(alpha, beta) for Thompson Sampling
    private fun sampleBeta(alpha: Double, beta: Double): Double {
        val x = sampleGamma(alpha.coerceAtLeast(0.5))
        val y = sampleGamma(beta.coerceAtLeast(0.5))
        val sum = x + y
        return if (sum <= 1e-12) 0.5 else (x / sum).coerceIn(0.0, 1.0)
    }

    private fun sampleGamma(shape: Double): Double {
        if (shape < 1.0) {
            val u = Random.nextDouble().coerceAtLeast(1e-9)
            return sampleGamma(shape + 1.0) * u.pow(1.0 / shape)
        }
        val d = shape - 1.0 / 3.0
        val c = 1.0 / sqrt(9.0 * d)
        while (true) {
            var x: Double
            var v: Double
            do {
                x = sampleStandardNormal()
                v = 1.0 + c * x
            } while (v <= 0.0)
            v = v * v * v
            val u = Random.nextDouble().coerceAtLeast(1e-12)
            if (u < 1.0 - 0.0331 * (x * x) * (x * x)) return d * v
            if (ln(u) < 0.5 * x * x + d * (1.0 - v + ln(v))) return d * v
        }
    }

    private fun sampleStandardNormal(): Double {
        val u1 = Random.nextDouble().coerceAtLeast(1e-12)
        val u2 = Random.nextDouble()
        return sqrt(-2.0 * ln(u1)) * kotlin.math.cos(2.0 * Math.PI * u2)
    }
}
