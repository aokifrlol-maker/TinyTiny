package com.bella.tinytiny

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.ExperimentalSerializationApi
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonNames
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit
import kotlin.math.pow
import kotlin.math.sqrt

// Exact iOS rawValues: reddit, x, onlyfans, rule34, long
enum class SourcePlatform(val rawValue: String, val label: String) {
    REDDIT("reddit", "Reddit"),
    X("x", "𝕏"),
    ONLYFANS("onlyfans", "OnlyFans"),
    RULE34("rule34", "Rule34"),
    LONGVIDEO("long", "Long Videos")
}

// U3: Session Mode / Vibe Switcher
enum class FeedVibeMode(val label: String, val shortLabel: String) {
    BALANCED("Balanced", "Balanced"),
    DEEP_DIVE("Deep Dive", "Deep Dive"),
    EXPLORE("Explore New", "Explore"),
    INCOGNITO("Incognito", "Incognito")
}

// U2: Compact Taste Inspector explanation model
data class TasteExplanation(
    val matchedTags: List<Pair<String, Double>>,
    val pinnedMatches: List<String>,
    val creatorKey: String?,
    val creatorAffinity: Double,
    val platform: SourcePlatform,
    val sourceWeight: Double,
    val visualScore: Double,
    val totalScore: Double
)

// Exact iOS JSON keys (includeReddit, includeX, includeOnlyFans) + legacy Android @JsonNames
@OptIn(ExperimentalSerializationApi::class)
@Serializable
data class ForYouSourceSettings(
    @JsonNames("enableReddit") val includeReddit: Boolean = true,
    @JsonNames("enableX") val includeX: Boolean = true,
    @JsonNames("enableOnlyFans") val includeOnlyFans: Boolean = true,
    @JsonNames("enableRule34") val includeRule34: Boolean = false,
    @JsonNames("enableRule34Video") val includeRule34Video: Boolean = false,
    @JsonNames("enableErome") val includeErome: Boolean = false,
    @JsonNames("enableLongVideos") val includeLongVideos: Boolean = false,
    @JsonNames("enablePixiv") val includePixiv: Boolean = true,
    @JsonNames("enableFanbox") val includeFanbox: Boolean = true
) {
    val enableReddit: Boolean get() = includeReddit
    val enableX: Boolean get() = includeX
    val enableOnlyFans: Boolean get() = includeOnlyFans
    val enableRule34: Boolean get() = includeRule34
    val enableRule34Video: Boolean get() = includeRule34Video
    val enableErome: Boolean get() = includeErome
    val enableLongVideos: Boolean get() = includeLongVideos
    val enablePixiv: Boolean get() = includePixiv
    val enableFanbox: Boolean get() = includeFanbox
}

// Exact iOS TasteV2Data schema (sourceSettings, sourceWeights, creatorLatentClusters, creatorWatchStats, negative tagPenalties)
@OptIn(ExperimentalSerializationApi::class)
@Serializable
data class TasteV2Data(
    @JsonNames("forYouSources") val sourceSettings: ForYouSourceSettings = ForYouSourceSettings(),
    val sourceWeights: Map<String, Double> = mapOf(
        "reddit" to 1.0,
        "x" to 1.0,
        "onlyfans" to 1.0,
        "rule34" to 0.9,
        "long" to 0.95
    ),
    val creatorLatentClusters: Map<String, Map<String, Double>> = emptyMap(),
    val creatorWatchStats: Map<String, Double> = emptyMap(),
    val dislikedIDs: List<String> = emptyList(),
    val dislikedMediaKeys: List<String> = emptyList(),
    val dislikedSimilarityKeys: List<String> = emptyList(),
    val seenSimilarityKeys: List<String> = emptyList(),
    val suppressedTags: List<String> = emptyList(),
    val suppressedCreators: List<String> = emptyList(),
    val tagDislikeCounts: Map<String, Int> = emptyMap(),
    val tagPenalties: Map<String, Double> = emptyMap(),
    val hiddenOFGenders: List<String> = emptyList(),
    val androidPosVisualVectors: List<List<Float>> = emptyList(),
    val androidNegVisualVectors: List<List<Float>> = emptyList(),
    val lastDecayAtSec: Double = 0.0
) {
    val forYouSources: ForYouSourceSettings get() = sourceSettings
}

/**
 * 100% On-Device Visual Fingerprint Engine for Android (encrypted at rest via CryptoBox).
 * Extracts a compact 48-float L2-normalized visual descriptor (16-bin HSV/skin/color histogram +
 * 4x4 spatial luminance & warmth grid) from thumbnails so visually similar disliked clips
 * (e.g. solo male / jerk-off videos spamming regular #tags) are downranked/filtered regardless of hashtags.
 */
object AndroidVisualTasteAnalyzer {
    fun extractVectorFromUrl(url: String): List<Float>? {
        return try {
            val rb = Request.Builder().url(url)
            for ((k, v) in MediaHeaders.headers(url, includeReferer = true)) rb.header(k, v)
            FapFeedApplication.sharedHttpClient.newCall(rb.build()).execute().use { resp ->
                if (!resp.isSuccessful) return null
                val body = resp.body ?: return null
                val maxBytes = 4L * 1024 * 1024
                if (body.contentLength() > maxBytes) return null
                val source = body.source()
                if (source.request(maxBytes + 1)) return null
                val bytes = source.readByteArray()
                val opts = BitmapFactory.Options().apply { inSampleSize = 4 }
                val raw = BitmapFactory.decodeByteArray(bytes, 0, bytes.size, opts) ?: return null
                val scaled = Bitmap.createScaledBitmap(raw, 16, 16, true)
                if (scaled !== raw) raw.recycle()
                val vec = computeDescriptor(scaled)
                scaled.recycle()
                vec
            }
        } catch (_: Throwable) {
            null
        }
    }

    private fun computeDescriptor(bmp: Bitmap): List<Float> {
        val vec = FloatArray(48)
        val hsv = FloatArray(3)
        val w = bmp.width
        val h = bmp.height
        val total = (w * h).coerceAtLeast(1).toFloat()
        val cellLum = FloatArray(16)
        val cellWarm = FloatArray(16)
        val cellCnt = FloatArray(16)

        for (y in 0 until h) {
            val gy = (y * 4) / h
            for (x in 0 until w) {
                val gx = (x * 4) / w
                val px = bmp.getPixel(x, y)
                val r = Color.red(px) / 255f
                val g = Color.green(px) / 255f
                val b = Color.blue(px) / 255f
                Color.RGBToHSV(Color.red(px), Color.green(px), Color.blue(px), hsv)
                val hBin = ((hsv[0] / 360f) * 12f).toInt().coerceIn(0, 11)
                vec[hBin] += 1f / total
                // Skin-tone / warmth / saturation / brightness buckets (bins 12..15)
                val isSkin = hsv[0] in 5f..42f && hsv[1] in 0.16f..0.72f && hsv[2] > 0.25f
                if (isSkin) vec[12] += 1f / total
                vec[13] += hsv[1] / total
                vec[14] += hsv[2] / total
                if (r > g && g > b) vec[15] += 1f / total

                val cell = (gy * 4 + gx).coerceIn(0, 15)
                cellLum[cell] += (0.299f * r + 0.587f * g + 0.114f * b)
                cellWarm[cell] += (r - b)
                cellCnt[cell] += 1f
            }
        }
        for (i in 0 until 16) {
            val c = cellCnt[i].coerceAtLeast(1f)
            vec[16 + i] = cellLum[i] / c
            vec[32 + i] = (cellWarm[i] / c) * 0.5f + 0.5f
        }
        var normSq = 0f
        for (v in vec) normSq += v * v
        val norm = sqrt(normSq).coerceAtLeast(1e-6f)
        for (i in vec.indices) vec[i] /= norm
        return vec.toList()
    }

    fun cosineSim(a: List<Float>, b: List<Float>): Double {
        if (a.size != b.size || a.isEmpty()) return 0.0
        var dot = 0.0
        for (i in a.indices) dot += a[i].toDouble() * b[i].toDouble()
        return dot.coerceIn(0.0, 1.0)
    }

    fun evaluate(candidate: List<Float>, positives: List<List<Float>>, negatives: List<List<Float>>): Double {
        if (positives.isEmpty() && negatives.isEmpty()) return 0.0
        var bestPos = 0.0
        for (p in positives) {
            val s = cosineSim(candidate, p)
            if (s > bestPos) bestPos = s
        }
        var bestNeg = 0.0
        for (n in negatives) {
            val s = cosineSim(candidate, n)
            if (s > bestNeg) bestNeg = s
        }
        // Strong Visual AI weights + hard drop when clearly matching a disliked visual prototype
        if (bestNeg >= 0.90 && bestNeg > bestPos + 0.05) return -48.0
        return (bestPos * 22.0) - (bestNeg * 32.0)
    }
}

/**
 * VPS CLIP Visual AI + Cross-Source Perceptual Hash (dHash) Deduplication client.
 * Sends up to 24 thumbnails per discovery batch to `/v1/ai/rank` with a strict 3.5s call timeout
 * so it never stalls feed loading. Fails open (returns posts untouched) on any network/server error.
 */
object VPSVisualAI {
    private val seenHashes = ArrayDeque<String>()
    private val vpsScores = ConcurrentHashMap<String, Double>()
    private val aiHttpClient by lazy {
        FapFeedApplication.sharedHttpClient.newBuilder()
            .callTimeout(3500L, TimeUnit.MILLISECONDS)
            .build()
    }

    fun scoreFor(postId: String): Double = vpsScores[postId] ?: 0.0

    fun reset() {
        synchronized(seenHashes) { seenHashes.clear() }
        vpsScores.clear()
    }

    suspend fun filterAndScore(
        posts: List<Gif>,
        blockSoloMale: Boolean,
        preferFemale: Boolean,
        allowFemboy: Boolean
    ): List<Gif> = withContext(Dispatchers.IO) {
        if (posts.isEmpty()) return@withContext posts
        try {
            val itemsArr = JSONArray()
            var count = 0
            for (p in posts) {
                if (count >= 24) break
                val thumb = p.thumbURL ?: p.posterURL ?: p.thumbnailUrl ?: p.posterUrl
                if (!thumb.isNullOrEmpty() && thumb.startsWith("http")) {
                    itemsArr.put(JSONObject().apply {
                        put("id", p.id)
                        put("thumbUrl", thumb)
                    })
                    count++
                }
            }
            if (itemsArr.length() == 0) return@withContext posts

            val hashesSnapshot = synchronized(seenHashes) { seenHashes.toList() }
            val prefsObj = JSONObject().apply {
                put("blockSoloMale", blockSoloMale)
                put("preferFemale", preferFemale)
                put("allowFemboy", allowFemboy)
                put("seenHashes", JSONArray(hashesSnapshot))
            }
            val payload = JSONObject().apply {
                put("items", itemsArr)
                put("prefs", prefsObj)
            }
            val req = Request.Builder()
                .url("${LicenseManager.DEFAULT_SERVER_URL}/v1/ai/rank")
                .post(payload.toString().toRequestBody("application/json; charset=utf-8".toMediaType()))
                .build()

            aiHttpClient.newCall(req).execute().use { resp ->
                if (!resp.isSuccessful) return@withContext posts
                val raw = resp.body?.string() ?: return@withContext posts
                val root = JSONObject(raw)
                if (!root.optBoolean("ok", false)) return@withContext posts
                val results = root.optJSONObject("results") ?: return@withContext posts

                val dropIds = HashSet<String>()
                val keys = results.keys()
                while (keys.hasNext()) {
                    val postId = keys.next()
                    val entry = results.optJSONObject(postId) ?: continue

                    val dhash = entry.optString("dhash", "").takeIf { it.length == 16 }
                    if (dhash != null) {
                        synchronized(seenHashes) {
                            if (!seenHashes.contains(dhash)) {
                                seenHashes.addLast(dhash)
                                while (seenHashes.size > 250) seenHashes.removeFirst()
                            }
                        }
                    }

                    val score = entry.optDouble("score", 0.0)
                    if (!score.isNaN()) {
                        if (vpsScores.size >= 1000) vpsScores.clear()
                        vpsScores[postId] = score
                    }

                    if (entry.optBoolean("drop", false)) {
                        dropIds.add(postId)
                    }

                    val autoTagsArr = entry.optJSONArray("autoTags")
                    if (autoTagsArr != null && autoTagsArr.length() > 0) {
                        val tags = ArrayList<String>(autoTagsArr.length())
                        for (i in 0 until autoTagsArr.length()) {
                            val t = autoTagsArr.optString(i).trim()
                            if (t.isNotEmpty()) tags.add(t)
                        }
                        if (tags.isNotEmpty()) {
                            MediaMetaRegistry.register(postId = postId, tags = tags)
                        }
                    }
                }

                if (dropIds.isEmpty()) posts else posts.filterNot { it.id in dropIds }
            }
        } catch (_: Throwable) {
            posts
        }
    }
}

class SmartTasteEngine private constructor() {
    companion object {
        val shared: SmartTasteEngine by lazy { SmartTasteEngine() }
        private const val TASTE_FILENAME = "gooned_taste_v2.json"
        private const val HIDDEN_GENDERS_PREF = "tinytiny.of.hidden_genders.v1"

        private val genericAuthors = setOf(
            "x_user", "rule34", "rule34video", "rule34video.com", "r34video",
            "gelbooru", "danbooru", "redgifs", "pixiv", "fanbox",
            "eporner", "pornhub", "xhamster", "spankbang", "xvideos", "erome"
        )

        val protectedBroadTags = setOf(
            "amateur", "ass", "big_ass", "big_tits", "boobs", "tits", "pussy",
            "blowjob", "anal", "creampie", "cumshot", "squirt", "hardcore", "pov", "solo",
            "masturbation", "toys", "lingerie", "stockings", "petite", "curvy", "thick", "pawg",
            "milf", "asian", "latina", "ebony", "redhead", "blonde", "brunette", "goth", "cosplay",
            "hentai", "animated", "video", "rule34", "rule34video", "3d", "sound", "public", "lesbian", "threesome", "bdsm"
        )

        val immediateArchetypeTags = setOf(
            "gay", "yaoi", "bara", "male_only", "males_only", "femboy", "trans_woman",
            "futanari", "furry", "vore", "scat"
        )

        val mascMaleOnlyTags = setOf(
            "gay", "men", "m4m", "bara", "yaoi", "trans_man", "gaymen", "gaytwt", "gayporn",
            "twink", "bear", "dilf", "jock", "male_only", "males_only", "muscle_men"
        )

        val dickFocusTags = setOf(
            "cock", "dick", "penis", "bbc", "bwc", "big_cock", "bigcock", "bigdick"
        )

        private val strongFemaleIndicators = setOf(
            "pussy", "boobs", "tits", "girl", "woman", "female", "lesbian", "femboy", "trans_woman", "futanari"
        )

        val femboyOrTransRescueTags = setOf(
            "femboy", "femboys", "sissy", "trap", "traps", "crossdresser", "crossdressing",
            "ladyboy", "shemale", "trans", "transgender", "transwoman", "trans_woman",
            "transgirl", "mtf", "tgirl", "futa", "futanari"
        )

        fun isSoloMaleOrDickFocused(post: Gif, tags: List<String>): Boolean {
            val tagSet = tags.map { it.lowercase() }.toSet()
            if (tagSet.any { it in femboyOrTransRescueTags }) return false
            val hay = "${post.title ?: ""} ${post.author ?: ""} ${post.subreddit ?: ""}".lowercase()
            val hasMasc = tagSet.any { it in mascMaleOnlyTags } ||
                mascMaleOnlyTags.any { mt -> wordBoundaryRegex(mt.replace("_", " ")).containsMatchIn(hay) }
            if (hasMasc) return true
            val hasDickFocus = tagSet.any { it in dickFocusTags } ||
                dickFocusTags.any { dt -> wordBoundaryRegex(dt.replace("_", " ")).containsMatchIn(hay) }
            if (!hasDickFocus) return false
            val hasStrongFemale = tagSet.any { it in strongFemaleIndicators } ||
                strongFemaleIndicators.any { fi -> wordBoundaryRegex(fi.replace("_", " ")).containsMatchIn(hay) }
            return !hasStrongFemale
        }

        // 18-niche orientation & archetype rules matching iOS
        private val extraOrientationAndNicheRules: List<Pair<String, List<String>>> = listOf(
            "femboy" to listOf("femboy", "femboys", "sissy", "sissies", "trap", "traps", "crossdresser", "boywife", "bussy"),
            "trans_woman" to listOf("transgirl", "transwoman", "trans woman", "tgirl", "shemale", "ladyboy", "mtf", "ts "),
            "futanari" to listOf("futa", "futanari", "dickgirl", "shemale hentai"),
            "gay" to listOf("gay", "gayporn", "gaysex", "m4m", "male_only", "males_only", "twink", "bara", "yaoi", "boyxboy"),
            "yaoi" to listOf("yaoi", "bara", "boys_love", "shounen_ai"),
            "lesbian" to listOf("lesbian", "sapphic", "yuri", "girlxgirl", "scissoring", "tribbing"),
            "goth" to listOf("goth", "egirl", "altgirl", "emo", "alt_girl", "bigtiddygoth"),
            "cosplay" to listOf("cosplay", "cosplayer", "lewdcosplay", "nsfwcosplay"),
            "hentai" to listOf("hentai", "ecchi", "ahegao", "doujin", "anime_porn", "waifu"),
            "3d" to listOf("sfm", "blender", "3d_hentai", "overwatch_porn", "daz3d"),
            "asian" to listOf("asian", "jav", "japanese", "korean", "chinese", "abg"),
            "latina" to listOf("latina", "colombian", "mexican", "brazilian", "cuban"),
            "ebony" to listOf("ebony", "blackgirl", "lightskin", "chocolate"),
            "milf" to listOf("milf", "mommy", "cougar", "mature", "stepmom"),
            "petite" to listOf("petite", "tiny", "spinner", "small_tits", "flat_chest"),
            "bbw" to listOf("bbw", "chubby", "ssbbw", "plussize", "curvy"),
            "bdsm" to listOf("bdsm", "bondage", "femdom", "domme", "submissive", "choking", "spanking", "shibari"),
            "feet" to listOf("feet", "footjob", "soles", "toes", "footfetish")
        )

        fun platform(post: Gif): SourcePlatform = when {
            post.isXPost -> SourcePlatform.X
            post.isOnlyFansPost -> SourcePlatform.ONLYFANS
            post.isRule34Post -> SourcePlatform.RULE34
            post.isLongVideoPost -> SourcePlatform.LONGVIDEO
            else -> SourcePlatform.REDDIT
        }

        fun creatorClusterKey(post: Gif): String? {
            if (post.isOnlyFansPost) {
                val cid = post.onlyFansCreatorId
                if (!cid.isNullOrEmpty()) return "of:$cid"
            }
            val author = post.author?.trim()?.lowercase()?.replace("@", "")
            if (!author.isNullOrEmpty() && author !in genericAuthors) return "creator:$author"
            val sub = post.subreddit?.trim()?.lowercase()
            if (!sub.isNullOrEmpty() && !MediaMetaRegistry.isStopTag(sub)) return "sub:$sub"
            return null
        }

        fun extractDirectTagsOnly(post: Gif, categories: List<GoonedCategory>): List<String> {
            val out = mutableListOf<String>()
            val seen = mutableSetOf<String>()
            fun add(raw: String) {
                val norm = PornTagCatalog.normalize(raw)
                if (norm.length >= 2 && !MediaMetaRegistry.isStopTag(norm) && seen.add(norm)) {
                    out.add(norm)
                }
            }
            for (t in MediaMetaRegistry.tags(post.id, post.author)) add(t)
            val title = post.title ?: ""
            for (m in Regex("#([A-Za-z0-9_]+)").findAll(title)) add(m.groupValues[1])
            post.subreddit?.let { sub ->
                val lowerSub = sub.lowercase()
                add(lowerSub)
                categories.firstOrNull { cat -> cat.subreddits.any { it.equals(lowerSub, ignoreCase = true) } }
                    ?.let { add(it.name) }
            }
            val combined = "$title ${post.author ?: ""} ${post.subreddit ?: ""}".lowercase()
            for (t in PornTagCatalog.extractRecognizedTagsFromQuery(combined)) add(t)
            // A3: Strict word-boundary matching for ALL niche rules (fixes "anal" matching "canal")
            for ((canonical, keywords) in extraOrientationAndNicheRules) {
                if (keywords.any { kw ->
                        val cleanKw = kw.trim()
                        cleanKw.isNotEmpty() && wordBoundaryRegex(cleanKw).containsMatchIn(combined)
                    }
                ) {
                    add(canonical)
                }
            }
            // Gender-derived tag (with femboy/trans rescue)
            val gender = MediaMetaRegistry.creatorGender(post.id, post.author)?.lowercase()
            when (gender) {
                "man" -> {
                    val hasRescue = out.any { it in femboyOrTransRescueTags }
                    if (!hasRescue) add("gay")
                }
                "trans_woman" -> add("trans_woman")
                "trans_man" -> add("trans_man")
            }
            return out
        }

        private val boundaryRegexCache = ConcurrentHashMap<String, Regex>()
        fun wordBoundaryRegex(term: String): Regex =
            boundaryRegexCache.computeIfAbsent(term.lowercase()) { t ->
                Regex("(?<![a-z0-9_])${Regex.escape(t)}(?![a-z0-9_])", RegexOption.IGNORE_CASE)
            }

        private val extendedTagsCache = ConcurrentHashMap<String, List<String>>()

        fun extractExtendedTags(post: Gif, categories: List<GoonedCategory>): List<String> {
            extendedTagsCache[post.id]?.let { return it }
            val direct = extractDirectTagsOnly(post, categories).toMutableList()
            val seen = direct.toMutableSet()
            val cKey = creatorClusterKey(post)
            if (cKey != null) {
                val cluster = shared.state.value.creatorLatentClusters[cKey]
                if (!cluster.isNullOrEmpty()) {
                    for ((k, v) in cluster.entries.sortedByDescending { it.value }.take(6)) {
                        if (v >= 1.5 && seen.add(k)) direct.add(k)
                    }
                }
            }
            if (extendedTagsCache.size > 500) extendedTagsCache.clear()
            extendedTagsCache[post.id] = direct
            return direct
        }
    }

    data class DislikeOutcome(
        val primaryTag: String? = null,
        val autoSuppressedTag: String? = null,
        val newlyHiddenGenders: List<String> = emptyList()
    ) {
        val autoBlockedTag: String? get() = autoSuppressedTag
    }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private var saveJob: Job? = null
    private val saveFileLock = Any()

    val state = MutableStateFlow(TasteV2Data())
    val vibeMode = MutableStateFlow(FeedVibeMode.BALANCED)
    val visualScoreVersion = MutableStateFlow(0)
    private val sessionContextTags = ConcurrentHashMap<String, Double>()
    private val sessionContextUpdatedAtMs = ConcurrentHashMap<String, Long>()
    private val visualScoreMirror = ConcurrentHashMap<String, Double>()
    private val visualInFlight = ConcurrentHashMap.newKeySet<String>()

    val isIncognito: Boolean get() = vibeMode.value == FeedVibeMode.INCOGNITO

    fun setVibeMode(mode: FeedVibeMode) {
        vibeMode.value = mode
    }

    private fun decayedSessionTagWeight(tag: String, nowMs: Long = System.currentTimeMillis()): Double {
        val raw = sessionContextTags[tag] ?: return 0.0
        val updatedAt = sessionContextUpdatedAtMs[tag] ?: nowMs
        val elapsedHours = ((nowMs - updatedAt).coerceAtLeast(0L)) / 3_600_000.0
        // A3: 2-hour exponential half-life for sessionContextTags
        val factor = 0.5.pow(elapsedHours / 2.0)
        val v = raw * factor
        if (v < 0.15) {
            sessionContextTags.remove(tag)
            sessionContextUpdatedAtMs.remove(tag)
            return 0.0
        }
        return v
    }

    fun captureVisualPrototype(post: Gif, isPositive: Boolean) {
        if (isIncognito) return
        val url = post.thumbURL ?: post.posterURL ?: return
        scope.launch {
            val vec = AndroidVisualTasteAnalyzer.extractVectorFromUrl(url) ?: return@launch
            val s = state.value
            if (isPositive) {
                val next = (listOf(vec) + s.androidPosVisualVectors).take(36)
                state.value = s.copy(androidPosVisualVectors = next)
            } else {
                val next = (listOf(vec) + s.androidNegVisualVectors).take(32)
                state.value = s.copy(androidNegVisualVectors = next)
            }
            scheduleSave()
        }
    }

    fun clearVisualTaste() {
        visualScoreMirror.clear()
        visualInFlight.clear()
        state.update { it.copy(androidPosVisualVectors = emptyList(), androidNegVisualVectors = emptyList()) }
        scheduleSave()
        LicenseManager.scheduleCloudSync()
    }

    fun precomputeVisualSimilarity(posts: List<Gif>, onBatchComplete: (() -> Unit)? = null) {
        val s = state.value
        if (s.androidPosVisualVectors.isEmpty() && s.androidNegVisualVectors.isEmpty()) return
        val pos = s.androidPosVisualVectors
        val neg = s.androidNegVisualVectors
        val candidates = posts.take(12).mapNotNull { post ->
            val u = post.thumbURL ?: post.posterURL ?: return@mapNotNull null
            if (visualScoreMirror.containsKey(post.id) || !visualInFlight.add(post.id)) return@mapNotNull null
            post.id to u
        }
        if (candidates.isEmpty()) return
        scope.launch {
            var updated = false
            for ((pid, url) in candidates) {
                try {
                    val vec = AndroidVisualTasteAnalyzer.extractVectorFromUrl(url)
                    if (vec != null) {
                        if (visualScoreMirror.size >= 4000) visualScoreMirror.keys.take(500).forEach { visualScoreMirror.remove(it) }
                        visualScoreMirror[pid] = AndroidVisualTasteAnalyzer.evaluate(vec, pos, neg)
                        updated = true

                    }
                } finally {
                    visualInFlight.remove(pid)
                }
            }
            if (updated) {
                visualScoreVersion.update { it + 1 }
                onBatchComplete?.invoke()
            }
        }
    }

    private val dislikedIDSet = ConcurrentHashMap.newKeySet<String>()
    private val dislikedMediaSet = ConcurrentHashMap.newKeySet<String>()
    private val dislikedSimSet = ConcurrentHashMap.newKeySet<String>()
    private val seenSimSet = ConcurrentHashMap.newKeySet<String>()
    private val suppressedTagSet = ConcurrentHashMap.newKeySet<String>()
    private val suppressedCreatorSet = ConcurrentHashMap.newKeySet<String>()
    private val hiddenOFGenderSet = ConcurrentHashMap.newKeySet<String>()

    @Volatile private var suppressSaveDueToDecryptError = false

    private val tasteFile: File
        get() = File(FapFeedApplication.instance.filesDir, TASTE_FILENAME)

    init {
        var decryptFailed = false
        val loaded = try {
            if (tasteFile.exists() && tasteFile.length() > 0L) {
                val raw = tasteFile.readBytes()
                val decoded = CryptoBox.openCodable<TasteV2Data>(raw)
                if (decoded != null) {
                    decoded
                } else {
                    val bak = File(tasteFile.parentFile, "$TASTE_FILENAME.bak")
                    if (!bak.exists()) runCatching { bak.writeBytes(raw) }
                    decryptFailed = true
                    TasteV2Data()
                }
            } else TasteV2Data()
        } catch (_: Throwable) {
            if (tasteFile.exists() && tasteFile.length() > 0L) decryptFailed = true
            TasteV2Data()
        }
        suppressSaveDueToDecryptError = decryptFailed
        state.value = applyWallClockDecay(sanitizeStopTags(loaded))
        rebuildSets()
        mirrorHiddenGendersToPrefs()
    }

    // A3: Exponential 14-day wall-clock half-life decay for long-term taste weights
    private fun applyWallClockDecay(raw: TasteV2Data): TasteV2Data {
        val nowSec = System.currentTimeMillis() / 1000.0
        val last = raw.lastDecayAtSec
        if (last <= 0.0) return raw.copy(lastDecayAtSec = nowSec)
        val elapsedSec = nowSec - last
        if (elapsedSec < 21_600.0) return raw // apply at most once every 6 hours
        val elapsedDays = elapsedSec / 86_400.0
        val factor = 0.5.pow(elapsedDays / 14.0)
        val decayedWatch = raw.creatorWatchStats.mapValues { (_, v) -> v * factor }.filterValues { kotlin.math.abs(it) > 0.1 }
        val decayedPen = raw.tagPenalties.mapValues { (_, v) -> v * factor }.filterValues { kotlin.math.abs(it) > 0.15 }
        val decayedSources = raw.sourceWeights.mapValues { (_, v) -> 1.0 + (v - 1.0) * factor }
        val decayedClusters = raw.creatorLatentClusters.mapValues { (_, inner) ->
            inner.mapValues { (_, v) -> v * factor }.filterValues { it > 0.2 }
        }.filterValues { it.isNotEmpty() }
        return raw.copy(
            creatorWatchStats = decayedWatch,
            tagPenalties = decayedPen,
            sourceWeights = decayedSources,
            creatorLatentClusters = decayedClusters,
            lastDecayAtSec = nowSec
        )
    }

    fun applyDecayIfNeeded() {
        val cur = state.value
        val next = applyWallClockDecay(cur)
        if (next !== cur) {
            state.value = next
            scheduleSave()
        }
    }

    private fun sanitizeStopTags(raw: TasteV2Data): TasteV2Data {
        // Normalize any legacy Android positive tagPenalties to negative iOS sign convention!
        val fixedPenalties = raw.tagPenalties
            .filterKeys { !MediaMetaRegistry.isStopTag(it) }
            .mapValues { (_, v) -> if (v > 0.0) -v else v }
        val fixedSuppressed = raw.suppressedTags
            .filter { !MediaMetaRegistry.isStopTag(it) && it.lowercase() !in protectedBroadTags }
            .distinct()
        val fixedCreators = raw.suppressedCreators
            .filter { it.trim().lowercase().replace("@", "") !in genericAuthors }
            .distinct()
        return raw.copy(
            tagPenalties = fixedPenalties,
            suppressedTags = fixedSuppressed,
            suppressedCreators = fixedCreators
        )
    }

    private fun rebuildSets() {
        val s = state.value
        dislikedIDSet.clear(); dislikedIDSet.addAll(s.dislikedIDs)
        dislikedMediaSet.clear(); dislikedMediaSet.addAll(s.dislikedMediaKeys)
        dislikedSimSet.clear(); dislikedSimSet.addAll(s.dislikedSimilarityKeys)
        seenSimSet.clear(); seenSimSet.addAll(s.seenSimilarityKeys)
        suppressedTagSet.clear(); suppressedTagSet.addAll(s.suppressedTags.map { it.lowercase() })
        suppressedCreatorSet.clear(); suppressedCreatorSet.addAll(s.suppressedCreators.map { it.lowercase() })
        hiddenOFGenderSet.clear(); hiddenOFGenderSet.addAll(s.hiddenOFGenders.map { it.lowercase() })
    }

    private fun mirrorHiddenGendersToPrefs() {
        try {
            FapFeedApplication.instance
                .getSharedPreferences("tt_ui_prefs", Context.MODE_PRIVATE)
                .edit()
                .putString(HIDDEN_GENDERS_PREF, currentHiddenOFGendersCSV() ?: "")
                .apply()
        } catch (_: Throwable) {}
    }

    private fun scheduleSave() {
        saveJob?.cancel()
        saveJob = scope.launch {
            delay(1500)
            saveNow()
        }
    }

    fun saveNow() {
        if (suppressSaveDueToDecryptError) return
        val f = tasteFile
        scope.launch {
            synchronized(saveFileLock) {
                if (suppressSaveDueToDecryptError) return@synchronized
                val snapshot = state.value
                CryptoBox.sealCodable(snapshot)?.let { bytes ->
                    val tmp = File(f.parentFile, "${f.name}.${java.util.UUID.randomUUID()}.tmp")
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

    fun currentHiddenOFGendersCSV(): String? =
        if (hiddenOFGenderSet.isEmpty()) null else hiddenOFGenderSet.sorted().joinToString(",")

    fun hideOFGender(gender: String) {
        val g = gender.lowercase().trim()
        if (g.isEmpty()) return
        val s = state.value
        if (s.hiddenOFGenders.none { it.equals(g, ignoreCase = true) }) {
            val next = s.hiddenOFGenders + g
            hiddenOFGenderSet.add(g)
            state.value = s.copy(hiddenOFGenders = next)
            mirrorHiddenGendersToPrefs()
            scheduleSave()
            LicenseManager.scheduleCloudSync()
        }
    }

    fun unhideOFGender(gender: String) {
        val g = gender.lowercase().trim()
        val s = state.value
        val next = s.hiddenOFGenders.filterNot { it.equals(g, ignoreCase = true) }
        hiddenOFGenderSet.remove(g)
        // Also unblock related archetype tags if unhiding men
        val nextSuppressed = if (g == "man") s.suppressedTags.filterNot { it in mascMaleOnlyTags } else s.suppressedTags
        if (g == "man") mascMaleOnlyTags.forEach { suppressedTagSet.remove(it) }
        state.value = s.copy(hiddenOFGenders = next, suppressedTags = nextSuppressed)
        mirrorHiddenGendersToPrefs()
        scheduleSave()
        LicenseManager.scheduleCloudSync()
    }

    fun ingestPostIntoCreatorGraph(post: Gif, categories: List<GoonedCategory>, boost: Double = 1.0) {
        ingestPostsIntoCreatorGraph(listOf(post), categories, boost)
    }

    fun ingestPostsIntoCreatorGraph(posts: List<Gif>, categories: List<GoonedCategory>, boost: Double) {
        val s = state.value
        val clusters = s.creatorLatentClusters.toMutableMap()
        for (post in posts) {
            val cKey = creatorClusterKey(post) ?: continue
            val tags = extractDirectTagsOnly(post, categories)
            if (tags.isEmpty()) continue
            val inner = (clusters[cKey] ?: emptyMap()).toMutableMap()
            for (t in tags) {
                inner[t] = minOf(25.0, (inner[t] ?: 0.0) + boost)
            }
            val trimmed = inner.entries.sortedByDescending { it.value }.take(16).associate { it.key to it.value }
            clusters[cKey] = trimmed
        }
        if (clusters.size > 800) {
            val dropKeys = clusters.keys.take(clusters.size - 750)
            for (dk in dropKeys) clusters.remove(dk)
        }
        state.compareAndSet(s, s.copy(creatorLatentClusters = clusters))
    }

    fun recordPositiveEngagement(post: Gif, intensity: Double, categories: List<GoonedCategory>) {
        if (isIncognito) return
        applyDecayIfNeeded()
        val s = state.value
        val plat = platform(post).rawValue
        val nextWeights = s.sourceWeights.toMutableMap()
        nextWeights[plat] = minOf(2.4, (nextWeights[plat] ?: 1.0) + minOf(0.22, intensity * 0.03))

        // Decay rolling session context tags with 2-hour half-life & add current post's tags
        val nowMs = System.currentTimeMillis()
        for (k in sessionContextTags.keys.toList()) {
            val dec = decayedSessionTagWeight(k, nowMs) * 0.90
            if (dec <= 0.2) {
                sessionContextTags.remove(k)
                sessionContextUpdatedAtMs.remove(k)
            } else {
                sessionContextTags[k] = dec
                sessionContextUpdatedAtMs[k] = nowMs
            }
        }
        val tags = extractDirectTagsOnly(post, categories)
        val blockedSet = UserStore.shared.data.value.algorithm.blockedTags.map { PornTagCatalog.normalize(it) }.toSet()
        for (t in tags) {
            if (suppressedTagSet.contains(t) || t in blockedSet || (s.tagPenalties[t] ?: 0.0) <= -3.0) continue
            sessionContextTags[t] = minOf(15.0, (sessionContextTags[t] ?: 0.0) + intensity * 0.65)
            sessionContextUpdatedAtMs[t] = nowMs
        }

        // Update creatorWatchStats & SimClusters
        val nextWatch = s.creatorWatchStats.toMutableMap()
        val nextClusters = s.creatorLatentClusters.toMutableMap()
        val cKey = creatorClusterKey(post)
        if (cKey != null) {
            nextWatch[cKey] = minOf(40.0, (nextWatch[cKey] ?: 0.0) + intensity * 1.1)
            val inner = (nextClusters[cKey] ?: emptyMap()).toMutableMap()
            if (tags.isNotEmpty()) {
                for (t in tags) inner[t] = minOf(25.0, (inner[t] ?: 0.0) + intensity * 0.5)
            } else {
                // Tagless co-visitation transfer from rolling session context
                for ((st, sv) in sessionContextTags.entries.sortedByDescending { it.value }.take(5)) {
                    inner[st] = minOf(20.0, (inner[st] ?: 0.0) + sv * 0.45)
                }
            }
            nextClusters[cKey] = inner.entries.sortedByDescending { it.value }.take(16).associate { it.key to it.value }
        }

        state.value = s.copy(
            sourceWeights = nextWeights,
            creatorWatchStats = nextWatch,
            creatorLatentClusters = nextClusters
        )
        if (intensity >= 2.2) captureVisualPrototype(post, isPositive = true)
        scheduleSave()
    }

    fun recordFastSkip(post: Gif, categories: List<GoonedCategory>) {
        if (isIncognito) return
        val cKey = creatorClusterKey(post) ?: return
        val s = state.value
        val nextWatch = s.creatorWatchStats.toMutableMap()
        nextWatch[cKey] = maxOf(-18.0, (nextWatch[cKey] ?: 0.0) - 1.1)
        state.value = s.copy(creatorWatchStats = nextWatch)
        scheduleSave()
    }

    fun isSeenOrDuplicate(post: Gif): Boolean {
        if (isDisliked(post)) return true
        val sim = post.contentSimilarityKey
        if (sim != null && seenSimSet.contains(sim)) return true
        return false
    }

    fun markSeenSimilarity(post: Gif) {
        val sim = post.contentSimilarityKey ?: return
        if (!seenSimSet.add(sim)) return
        val s = state.value
        val next = s.seenSimilarityKeys.toMutableList()
        next.add(sim)
        if (next.size > 6000) {
            val overflow = next.size - 5000
            next.take(overflow).forEach { seenSimSet.remove(it) }
            next.subList(0, overflow).clear()
        }
        state.value = s.copy(seenSimilarityKeys = next)
        scheduleSave()
    }

    fun isDisliked(post: Gif): Boolean {
        if (dislikedIDSet.contains(post.id)) return true
        if (dislikedMediaSet.contains(post.canonicalDedupeKey)) return true
        val sim = post.contentSimilarityKey
        if (sim != null && dislikedSimSet.contains(sim)) return true
        return false
    }

    val hasMaleOrDickSuppression: Boolean
        get() {
            val s = state.value
            val blockedSet = UserStore.shared.data.value.algorithm.blockedTags
                .map { PornTagCatalog.normalize(it) }.toSet()
            return suppressedTagSet.contains("gay") ||
                suppressedTagSet.contains("men") ||
                suppressedTagSet.contains("cock") ||
                suppressedTagSet.contains("dick") ||
                "gay" in blockedSet ||
                "men" in blockedSet ||
                "cock" in blockedSet ||
                "dick" in blockedSet ||
                (s.tagPenalties["gay"] ?: 0.0) <= -4.0 ||
                (s.tagPenalties["cock"] ?: 0.0) <= -4.0 ||
                hiddenOFGenderSet.contains("man")
        }

    val prefersFemboyOrTrans: Boolean
        get() {
            val algo = UserStore.shared.data.value.algorithm
            if (algo.boostedTags.any { PornTagCatalog.normalize(it) in femboyOrTransRescueTags }) return true
            if (algo.tagWeights.any { (k, v) -> v >= 2.0 && PornTagCatalog.normalize(k) in femboyOrTransRescueTags }) return true
            return false
        }

    fun isSuppressedInDiscovery(post: Gif, categories: List<GoonedCategory>): Boolean {
        if (isDisliked(post)) return true
        val author = post.author?.trim()?.lowercase()?.replace("@", "")
        if (!author.isNullOrEmpty() && author !in genericAuthors && suppressedCreatorSet.contains(author)) return true

        // A6: Use extractExtendedTags for full creator-cluster + direct tag coverage
        val tags = extractExtendedTags(post, categories)
        val hasRescue = tags.any { it in femboyOrTransRescueTags }

        val g = MediaMetaRegistry.creatorGender(post.id, post.author)?.lowercase()
        if (g != null && hiddenOFGenderSet.contains(g)) {
            if (!((g == "man" || g == "nonbinary") && hasRescue)) return true
        }
        if (hasMaleOrDickSuppression && isSoloMaleOrDickFocused(post, tags)) return true
        if (tags.any { t -> suppressedTagSet.contains(t) && !(t in mascMaleOnlyTags && hasRescue) }) return true
        return false
    }

    // A3: Raise immunity threshold from 0.8 to >= 6.0 (or explicit pin) so accidental dwells don't immunize tags
    private fun isUserLikedOrPinnedTag(tag: String): Boolean {
        val algo = UserStore.shared.data.value.algorithm
        if (algo.boostedTags.any { it.equals(tag, ignoreCase = true) }) return true
        if ((algo.tagWeights[tag] ?: 0.0) >= 6.0) return true
        return false
    }

    fun recordDislike(post: Gif, categories: List<GoonedCategory>): DislikeOutcome {
        val s = state.value
        val nextDislikedIds = s.dislikedIDs.toMutableList()
        if (dislikedIDSet.add(post.id)) nextDislikedIds.add(post.id)
        if (nextDislikedIds.size > 4000) {
            val drop = nextDislikedIds.size - 3500
            nextDislikedIds.take(drop).forEach { dislikedIDSet.remove(it) }
            nextDislikedIds.subList(0, drop).clear()
        }

        val nextMediaKeys = s.dislikedMediaKeys.toMutableList()
        val mk = post.canonicalDedupeKey
        if (dislikedMediaSet.add(mk)) nextMediaKeys.add(mk)

        val nextSimKeys = s.dislikedSimilarityKeys.toMutableList()
        post.contentSimilarityKey?.let { if (dislikedSimSet.add(it)) nextSimKeys.add(it) }

        for ((keys, index) in listOf(nextMediaKeys to dislikedMediaSet, nextSimKeys to dislikedSimSet)) {
            if (keys.size > 4000) {
                val drop = keys.size - 3500
                keys.take(drop).forEach { index.remove(it) }
                keys.subList(0, drop).clear()
            }
        }
        val nextSuppressedCreators = s.suppressedCreators.toMutableList()
        val nextWatch = s.creatorWatchStats.toMutableMap()
        val authorClean = post.author?.trim()?.lowercase()?.replace("@", "")
        if (!authorClean.isNullOrEmpty() && authorClean !in genericAuthors) {
            if (suppressedCreatorSet.add(authorClean)) nextSuppressedCreators.add(authorClean)
        }
        creatorClusterKey(post)?.let { nextWatch[it] = -30.0 }

        val plat = platform(post).rawValue
        val nextSourceWeights = s.sourceWeights.toMutableMap()
        nextSourceWeights[plat] = maxOf(0.35, (nextSourceWeights[plat] ?: 1.0) * 0.93)

        // A6: Use extractExtendedTags in recordDislike
        val tags = extractExtendedTags(post, categories)
        val nextPenalties = s.tagPenalties.toMutableMap()
        val nextCounts = s.tagDislikeCounts.toMutableMap()
        val nextSuppressedTags = s.suppressedTags.toMutableList()
        var autoSuppressed: String? = null
        val tagsToPurgeFromLearned = mutableSetOf<String>()

        for (t in tags) {
            val k = t.lowercase()
            if (MediaMetaRegistry.isStopTag(k)) continue
            if (isUserLikedOrPinnedTag(k)) continue
            val isImmediate = k in immediateArchetypeTags
            val isProtected = k in protectedBroadTags
            nextPenalties[k] = maxOf(-45.0, (nextPenalties[k] ?: 0.0) - (if (isImmediate) 18.0 else 4.5))
            val count = (nextCounts[k] ?: 0) + 1
            nextCounts[k] = count
            val threshold = if (isImmediate) 1 else 3
            if (!isProtected && count >= threshold && suppressedTagSet.add(k)) {
                nextSuppressedTags.add(k)
                if (autoSuppressed == null) autoSuppressed = k
            }
            if (isImmediate || k in mascMaleOnlyTags || k in dickFocusTags) {
                tagsToPurgeFromLearned.add(k)
            }
        }
        captureVisualPrototype(post, isPositive = false)

        // A6: Handle all OF genders (man, trans_man, trans_woman, nonbinary)
        val newlyHiddenGenders = mutableListOf<String>()
        val nextHiddenGenders = s.hiddenOFGenders.toMutableList()
        val g = MediaMetaRegistry.creatorGender(post.id, post.author)?.lowercase()
        val hasRescue = tags.any { it in femboyOrTransRescueTags }

        // If disliked post has cock/dick/penis/gay/men/m4m/twink/bbc/bwc (without femboy/trans rescue),
        // penalize cock/dick/gay/men, auto-suppress after 2 dislikes, and hide "man" OF gender.
        val hay = "${post.title ?: ""} ${post.author ?: ""} ${post.subreddit ?: ""}".lowercase()
        val maleDickTriggers = setOf(
            "cock", "dick", "penis", "gay", "men", "m4m", "twink", "bbc", "bwc", "big_cock",
            "bara", "yaoi", "bear", "dilf", "jock", "gaymen", "gaytwt", "gayporn"
        )
        val hasMaleOrDickSignal = !hasRescue && (
            g == "man" ||
                tags.any { it in maleDickTriggers } ||
                maleDickTriggers.any { trig -> wordBoundaryRegex(trig.replace("_", " ")).containsMatchIn(hay) }
            )
        if (hasMaleOrDickSignal) {
            val coreMaleDick = listOf("cock", "dick", "gay", "men")
            var hitAutoSuppressThreshold = false
            for (mt in coreMaleDick) {
                if (isUserLikedOrPinnedTag(mt)) continue
                nextPenalties[mt] = maxOf(-45.0, (nextPenalties[mt] ?: 0.0) - 9.0)
                val c = if (mt in tags) (nextCounts[mt] ?: 1) else ((nextCounts[mt] ?: 0) + 1)
                nextCounts[mt] = c
                tagsToPurgeFromLearned.add(mt)
                if (c >= 2) {
                    hitAutoSuppressThreshold = true
                    if (suppressedTagSet.add(mt)) {
                        nextSuppressedTags.add(mt)
                        if (autoSuppressed == null) autoSuppressed = mt
                    }
                }
            }
            tagsToPurgeFromLearned.addAll(listOf("yaoi", "bara", "m4m", "twink", "bbc", "bwc", "penis"))
            if (hitAutoSuppressThreshold && !isUserLikedOrPinnedTag("gay") && hiddenOFGenderSet.add("man")) {
                nextHiddenGenders.add("man")
                newlyHiddenGenders.add("man")
            }
        }

        if (g != null) {
            val shouldHide = when (g) {
                "man" -> !hasRescue && !isUserLikedOrPinnedTag("gay")
                "trans_man" -> !isUserLikedOrPinnedTag("trans_man") && !isUserLikedOrPinnedTag("gay")
                "trans_woman" -> !isUserLikedOrPinnedTag("trans_woman") && !isUserLikedOrPinnedTag("femboy")
                "nonbinary" -> !hasRescue && !isUserLikedOrPinnedTag("nonbinary")
                else -> false
            }
            if (shouldHide && hiddenOFGenderSet.add(g)) {
                nextHiddenGenders.add(g)
                newlyHiddenGenders.add(g)
            }
        }

        state.value = s.copy(
            dislikedIDs = nextDislikedIds,
            dislikedMediaKeys = nextMediaKeys,
            dislikedSimilarityKeys = nextSimKeys,
            suppressedCreators = nextSuppressedCreators,
            creatorWatchStats = nextWatch,
            sourceWeights = nextSourceWeights,
            tagPenalties = nextPenalties,
            tagDislikeCounts = nextCounts,
            suppressedTags = nextSuppressedTags,
            hiddenOFGenders = nextHiddenGenders
        )
        if (tagsToPurgeFromLearned.isNotEmpty()) {
            UserStore.shared.purgeDislikedTagsFromLearned(tagsToPurgeFromLearned)
        }
        if (newlyHiddenGenders.isNotEmpty()) mirrorHiddenGendersToPrefs()
        scheduleSave()
        LicenseManager.scheduleCloudSync()
        return DislikeOutcome(
            primaryTag = tags.firstOrNull { it !in protectedBroadTags } ?: tags.firstOrNull(),
            autoSuppressedTag = autoSuppressed,
            newlyHiddenGenders = newlyHiddenGenders
        )
    }

    // A6: Handle all OF genders (man, trans_man, trans_woman, nonbinary) + creatorTags on dislike
    fun applyCreatorDislikeResolution(creator: OFCreator): List<String> {
        val g = creator.gender?.lowercase()?.trim()
        val tags = (creator.creatorTags ?: emptyList()).map { PornTagCatalog.normalize(it) }.filter { it.isNotEmpty() }
        val hidden = mutableListOf<String>()
        val hasRescue = tags.any { it in femboyOrTransRescueTags }
        if (g != null) {
            val shouldHide = when (g) {
                "man" -> !hasRescue && !isUserLikedOrPinnedTag("gay")
                "trans_man" -> !isUserLikedOrPinnedTag("trans_man") && !isUserLikedOrPinnedTag("gay")
                "trans_woman" -> !isUserLikedOrPinnedTag("trans_woman") && !isUserLikedOrPinnedTag("femboy")
                "nonbinary" -> !hasRescue && !isUserLikedOrPinnedTag("nonbinary")
                else -> false
            }
            if (shouldHide) {
                hideOFGender(g)
                hidden.add(g)
            }
        }
        if (tags.isNotEmpty()) {
            val s = state.value
            val nextPen = s.tagPenalties.toMutableMap()
            for (t in tags) {
                if (!MediaMetaRegistry.isStopTag(t) && !isUserLikedOrPinnedTag(t)) {
                    nextPen[t] = maxOf(-45.0, (nextPen[t] ?: 0.0) - 4.0)
                }
            }
            state.value = s.copy(tagPenalties = nextPen)
            scheduleSave()
        }
        return hidden
    }

    // U1: Granular in-feed actions
    fun muteCreatorOnly(post: Gif) {
        val s = state.value
        val nextSup = s.suppressedCreators.toMutableList()
        val nextWatch = s.creatorWatchStats.toMutableMap()
        val authorClean = post.author?.trim()?.lowercase()?.replace("@", "")
        if (!authorClean.isNullOrEmpty() && authorClean !in genericAuthors) {
            if (suppressedCreatorSet.add(authorClean)) nextSup.add(authorClean)
        }
        creatorClusterKey(post)?.let { nextWatch[it] = -30.0 }
        state.value = s.copy(suppressedCreators = nextSup, creatorWatchStats = nextWatch)
        scheduleSave()
        LicenseManager.scheduleCloudSync()
    }

    fun unmuteCreator(creator: String) {
        val clean = creator.trim().lowercase().replace("@", "")
        suppressedCreatorSet.remove(clean)
        state.update { s ->
            val nextSup = s.suppressedCreators.filterNot { it.equals(clean, ignoreCase = true) }
            val nextWatch = s.creatorWatchStats.toMutableMap().apply {
                remove("creator:$clean")
            }
            s.copy(suppressedCreators = nextSup, creatorWatchStats = nextWatch)
        }
        scheduleSave()
        LicenseManager.scheduleCloudSync()
    }

    fun setSourceWeight(platformRaw: String, weight: Double) {
        val clamped = weight.coerceIn(0.2, 2.4)
        state.update { s ->
            val next = s.sourceWeights.toMutableMap().apply { put(platformRaw, clamped) }
            s.copy(sourceWeights = next)
        }
        scheduleSave()
        LicenseManager.scheduleCloudSync()
    }

    fun lessTag(tag: String) {
        val clean = PornTagCatalog.normalize(tag)
        if (clean.isEmpty() || MediaMetaRegistry.isStopTag(clean)) return
        state.update { s ->
            val nextPen = s.tagPenalties.toMutableMap()
            nextPen[clean] = maxOf(-45.0, (nextPen[clean] ?: 0.0) - 10.0)
            s.copy(tagPenalties = nextPen)
        }
        UserStore.shared.adjustLearnedTag(clean, -4.0)
        scheduleSave()
        LicenseManager.scheduleCloudSync()
    }

    fun boostMoreLikeThis(post: Gif, categories: List<GoonedCategory>) {
        UserStore.shared.recordAlgorithmSignal(post, 7.5)
        val tags = extractDirectTagsOnly(post, categories)
        val nowMs = System.currentTimeMillis()
        for (t in tags.take(5)) {
            sessionContextTags[t] = minOf(15.0, (sessionContextTags[t] ?: 0.0) + 5.0)
            sessionContextUpdatedAtMs[t] = nowMs
        }
        captureVisualPrototype(post, isPositive = true)
        AlgoV3Engine.shared.recordMoreLikeThis(post)
    }

    fun blockDislikedTag(tag: String): String {
        val clean = PornTagCatalog.normalize(tag)
        if (clean.isEmpty() || MediaMetaRegistry.isStopTag(clean)) return clean
        val s = state.value
        val nextSup = if (suppressedTagSet.add(clean)) s.suppressedTags + clean else s.suppressedTags
        val nextPen = s.tagPenalties.toMutableMap().apply { put(clean, -45.0) }
        state.value = s.copy(suppressedTags = nextSup, tagPenalties = nextPen)
        scheduleSave()
        LicenseManager.scheduleCloudSync()
        return clean
    }

    fun unblockTag(tag: String) {
        val clean = PornTagCatalog.normalize(tag)
        val s = state.value
        suppressedTagSet.remove(clean)
        val nextSup = s.suppressedTags.filterNot { it.equals(clean, ignoreCase = true) }
        val nextPen = s.tagPenalties.toMutableMap().apply { remove(clean) }
        val nextCnt = s.tagDislikeCounts.toMutableMap().apply { remove(clean) }
        state.value = s.copy(suppressedTags = nextSup, tagPenalties = nextPen, tagDislikeCounts = nextCnt)
        scheduleSave()
        LicenseManager.scheduleCloudSync()
    }

    fun scoreAdjustment(post: Gif, categories: List<GoonedCategory>): Double {
        if (isDisliked(post)) return -1000.0
        val s = state.value
        var score = 0.0
        // A6: Use extractExtendedTags & read sessionContextTags (with 2-hour decay)
        val tags = extractExtendedTags(post, categories)
        val nowMs = System.currentTimeMillis()
        var sessionBoost = 0.0
        for (t in tags) {
            score += (s.tagPenalties[t] ?: 0.0) // negative values added directly like iOS!
            if (suppressedTagSet.contains(t)) score -= 40.0
            sessionBoost += decayedSessionTagWeight(t, nowMs) * 0.45
        }
        score += minOf(8.0, sessionBoost)

        val cKey = creatorClusterKey(post)
        if (cKey != null) {
            // A2: Stop creator triple-counting (lower watchStats & cluster overlap with creatorWeights)
            score += (s.creatorWatchStats[cKey] ?: 0.0) * 0.65
            val cluster = s.creatorLatentClusters[cKey]
            if (!cluster.isNullOrEmpty()) {
                val userTagWeights = UserStore.shared.data.value.algorithm.tagWeights
                var clusterMatch = 0.0
                for ((ct, cw) in cluster) {
                    val uw = userTagWeights[ct] ?: 0.0
                    if (uw != 0.0) clusterMatch += (uw * minOf(1.0, cw / 5.0)) * 0.55
                }
                score += clusterMatch.coerceIn(-18.0, 14.0)
            }
        }
        val authorClean = post.author?.trim()?.lowercase()?.replace("@", "")
        if (!authorClean.isNullOrEmpty() && suppressedCreatorSet.contains(authorClean)) {
            score -= 35.0
        }
        val sw = s.sourceWeights[platform(post).rawValue] ?: 1.0
        score += (sw - 1.0) * 3.5
        score += (visualScoreMirror[post.id] ?: 0.0)
        score += VPSVisualAI.scoreFor(post.id)
        return score
    }

    // U2: Explain why a post was recommended
    fun explainPost(post: Gif, categories: List<GoonedCategory>): TasteExplanation {
        val s = state.value
        val algo = UserStore.shared.data.value.algorithm
        val tags = extractExtendedTags(post, categories)
        val boostedSet = algo.boostedTags.map { PornTagCatalog.normalize(it) }.toSet()
        val pinnedMatches = tags.filter { it in boostedSet }
        val matchedTags = tags.map { t ->
            val w = (algo.tagWeights[t] ?: 0.0) + (s.tagPenalties[t] ?: 0.0) + decayedSessionTagWeight(t) * 0.45
            t to w
        }.sortedByDescending { kotlin.math.abs(it.second) }.take(8)
        val cKey = creatorClusterKey(post)
        val authorClean = post.author?.trim()?.lowercase()?.replace("@", "")
        val creAff = (cKey?.let { s.creatorWatchStats[it] } ?: 0.0) * 0.65 +
            (authorClean?.let { algo.creatorWeights[it] } ?: 0.0) * 0.95
        val plat = platform(post)
        val sw = s.sourceWeights[plat.rawValue] ?: 1.0
        val vis = visualScoreMirror[post.id] ?: 0.0
        val total = UserStore.shared.scorePost(post)
        return TasteExplanation(
            matchedTags = matchedTags,
            pinnedMatches = pinnedMatches,
            creatorKey = post.author ?: post.subreddit,
            creatorAffinity = creAff,
            platform = plat,
            sourceWeight = sw,
            visualScore = vis,
            totalScore = total
        )
    }

    // A2: Blend pinned (60%) + learned (40%) tags instead of letting pinned starve learned tags!
    fun activeQueryTags(pinned: List<String>, blocked: List<String>, count: Int = 6): List<String> {
        val blockedSet = (blocked.map { it.lowercase() } + suppressedTagSet).toSet()
        val pinnedClean = pinned.map { it.lowercase().trim().replace(" ", "_") }
            .filter { it.isNotEmpty() && !MediaMetaRegistry.isStopTag(it) && it !in blockedSet }
            .distinct()
        val algoWeights = UserStore.shared.data.value.algorithm.tagWeights
        val nowMs = System.currentTimeMillis()
        val learnedClean = (
            algoWeights.entries.filter { it.value > 0.35 }.sortedByDescending { it.value }.map { it.key } +
                sessionContextTags.keys.map { it to decayedSessionTagWeight(it, nowMs) }
                    .filter { it.second > 0.25 }.sortedByDescending { it.second }.map { it.first }
            ).map { it.lowercase().trim().replace(" ", "_") }
            .filter { it.isNotEmpty() && !MediaMetaRegistry.isStopTag(it) && it !in blockedSet && it !in pinnedClean }
            .distinct()

        val out = mutableListOf<String>()
        if (pinnedClean.isNotEmpty() && learnedClean.isNotEmpty()) {
            val pinSlots = maxOf(1, (count * 0.6).toInt())
            val learnSlots = maxOf(1, count - pinSlots)
            out.addAll(pinnedClean.take(pinSlots))
            out.addAll(learnedClean.take(learnSlots))
            // Fill any remaining slots
            for (t in pinnedClean.drop(pinSlots) + learnedClean.drop(learnSlots)) {
                if (out.size >= count) break
                if (t !in out) out.add(t)
            }
        } else {
            out.addAll((pinnedClean + learnedClean).distinct().take(count))
        }
        return out.take(count)
    }

    fun topOnlyFansSeedHandles(limit: Int = 8): List<String> {
        val s = state.value
        val out = mutableListOf<String>()
        for ((k, v) in s.creatorWatchStats.entries.filter { it.key.startsWith("of:") && it.value > 0.3 }.sortedByDescending { it.value }) {
            val cid = k.removePrefix("of:")
            if (cid.isNotEmpty() && !out.contains(cid)) out.add(cid)
        }
        for (c in UserStore.shared.data.value.followedOFCreators) {
            if (c.id.isNotEmpty() && !out.contains(c.id)) out.add(c.id)
        }
        return out.take(limit)
    }

    fun updateForYouSources(transform: (ForYouSourceSettings) -> ForYouSourceSettings) {
        state.update { s -> s.copy(sourceSettings = transform(s.sourceSettings)) }
        AlgoV3Engine.shared.clearInstantStartSnapshot()
        scheduleSave()
        LicenseManager.scheduleCloudSync()
    }

    fun mergeImportedBackup(imported: TasteV2Data, isLocalEmpty: Boolean = false) {
        suppressSaveDueToDecryptError = false
        val cleanImported = sanitizeStopTags(imported)
        if (isLocalEmpty) {
            state.value = cleanImported
        } else {
            state.update { cur ->
                fun unionList(a: List<String>, b: List<String>, cap: Int): List<String> =
                    (a + b).filter { it.isNotEmpty() }.distinct().takeLast(cap)

                val mergedPenalties = cur.tagPenalties.toMutableMap()
                for ((k, v) in cleanImported.tagPenalties) {
                    val existing = mergedPenalties[k] ?: 0.0
                    if (kotlin.math.abs(v) > kotlin.math.abs(existing)) mergedPenalties[k] = v
                }
                val mergedDislikeCounts = cur.tagDislikeCounts.toMutableMap()
                for ((k, v) in cleanImported.tagDislikeCounts) {
                    mergedDislikeCounts[k] = maxOf(mergedDislikeCounts[k] ?: 0, v)
                }
                val mergedWatch = cur.creatorWatchStats.toMutableMap()
                for ((k, v) in cleanImported.creatorWatchStats) {
                    val ex = mergedWatch[k] ?: 0.0
                    if (kotlin.math.abs(v) > kotlin.math.abs(ex)) mergedWatch[k] = v
                }
                val mergedClusters = cur.creatorLatentClusters.toMutableMap()
                for ((k, v) in cleanImported.creatorLatentClusters) {
                    val ex = mergedClusters[k]?.toMutableMap()
                    if (ex == null) {
                        mergedClusters[k] = v
                    } else {
                        for ((tk, tv) in v) {
                            if (kotlin.math.abs(tv) > kotlin.math.abs(ex[tk] ?: 0.0)) ex[tk] = tv
                        }
                        mergedClusters[k] = ex
                    }
                }
                // Preserve local Android visual vectors & Android-only For You toggles when syncing from iOS
                val mergedPosVec = if (cleanImported.androidPosVisualVectors.isNotEmpty()) {
                    (cur.androidPosVisualVectors + cleanImported.androidPosVisualVectors).takeLast(24)
                } else cur.androidPosVisualVectors
                val mergedNegVec = if (cleanImported.androidNegVisualVectors.isNotEmpty()) {
                    (cur.androidNegVisualVectors + cleanImported.androidNegVisualVectors).takeLast(24)
                } else cur.androidNegVisualVectors
                // Preserve local sourceSettings when local state already exists so turning a source OFF stays OFF
                val mergedSourceSettings = cur.sourceSettings
                cur.copy(
                    dislikedIDs = unionList(cur.dislikedIDs, cleanImported.dislikedIDs, 4000),
                    dislikedMediaKeys = unionList(cur.dislikedMediaKeys, cleanImported.dislikedMediaKeys, 4000),
                    dislikedSimilarityKeys = unionList(cur.dislikedSimilarityKeys, cleanImported.dislikedSimilarityKeys, 4000),
                    seenSimilarityKeys = unionList(cur.seenSimilarityKeys, cleanImported.seenSimilarityKeys, 6000),
                    suppressedTags = unionList(cur.suppressedTags, cleanImported.suppressedTags, 1000),
                    suppressedCreators = unionList(cur.suppressedCreators, cleanImported.suppressedCreators, 1000),
                    hiddenOFGenders = unionList(cur.hiddenOFGenders, cleanImported.hiddenOFGenders, 32),
                    tagPenalties = mergedPenalties,
                    tagDislikeCounts = mergedDislikeCounts,
                    creatorWatchStats = mergedWatch,
                    creatorLatentClusters = mergedClusters,
                    androidPosVisualVectors = mergedPosVec,
                    androidNegVisualVectors = mergedNegVec,
                    sourceSettings = mergedSourceSettings
                )
            }
        }
        visualScoreMirror.clear()
        rebuildSets()
        mirrorHiddenGendersToPrefs()
        saveNow()
    }

    fun applyImportedBackup(imported: TasteV2Data) {
        mergeImportedBackup(imported, isLocalEmpty = false)
    }

    fun reset() {
        suppressSaveDueToDecryptError = false
        saveJob?.cancel()
        saveJob = null
        sessionContextTags.clear()
        visualScoreMirror.clear()
        visualInFlight.clear()
        state.value = TasteV2Data()
        rebuildSets()
        mirrorHiddenGendersToPrefs()
        synchronized(saveFileLock) {
            tasteFile.delete()
        }
    }
}
