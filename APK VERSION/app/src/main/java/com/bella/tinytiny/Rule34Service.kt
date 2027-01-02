package com.bella.tinytiny

import android.annotation.SuppressLint
import android.webkit.CookieManager
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Key
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.Serializable
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.Request
import org.json.JSONArray
import org.json.JSONObject
import java.math.BigInteger
import java.net.URI
import java.net.URLEncoder
import java.util.concurrent.ConcurrentHashMap
import kotlin.random.Random

enum class Rule34SubTab(val rawValue: String, val label: String) {
    ALL("all", "All"),
    R34_VIDEO("r34video", "R34Video"),
    VIDEOS("videos", "Videos"),
    ANIMATED("animated", "Animated"),
    IMAGES("images", "Images"),
    SAVED("saved", "Saved")
}

@Serializable
data class Rule34Credentials(
    val userId: String = "",
    val apiKey: String = "",
    val customUserId: String = "",
    val useCustomCredentials: Boolean = false
) {
    val hasCustomCredentials: Boolean
        get() = (userId.trim().isNotEmpty() && apiKey.trim().isNotEmpty()) ||
            (useCustomCredentials && customUserId.trim().isNotEmpty() && apiKey.trim().isNotEmpty())

    // Built-in default credentials mean Rule34.xxx DAPI works out of the box just like iOS!
    val isConnected: Boolean get() = effectiveUserId.isNotEmpty() && effectiveApiKey.isNotEmpty()

    val effectiveUserId: String
        get() = if (hasCustomCredentials) userId.trim().ifEmpty { customUserId.trim() } else defaultUserId

    val effectiveApiKey: String
        get() = if (hasCustomCredentials) apiKey.trim() else defaultApiKey

    companion object {
        private val mask = intArrayOf(0x5A, 0x3D, 0x71, 0xA4, 0x2F, 0x91, 0xC6, 0x18)
        private val defaultUidBytes = intArrayOf(0x6D, 0x0D, 0x45, 0x93, 0x17, 0xA4, 0xFF)
        private val defaultKeyBytes = intArrayOf(
            0x3F, 0x5E, 0x12, 0xC7, 0x4D, 0xA7, 0xF4, 0x7A, 0x38, 0x5B, 0x17, 0x91, 0x19, 0xF0, 0xA5, 0x2D,
            0x38, 0x5F, 0x12, 0x90, 0x16, 0xF4, 0xFF, 0x2D, 0x6D, 0x5B, 0x17, 0x97, 0x16, 0xA1, 0xF3, 0x28,
            0x3F, 0x0A, 0x40, 0xC0, 0x4D, 0xF0, 0xA0, 0x7B, 0x6A, 0x59, 0x13, 0xC2, 0x17, 0xA0, 0xF3, 0x28,
            0x69, 0x08, 0x17, 0x97, 0x1E, 0xF5, 0xF6, 0x7B, 0x68, 0x0A, 0x49, 0x90, 0x1C, 0xF7, 0xA0, 0x2C,
            0x68, 0x59, 0x13, 0x95, 0x18, 0xF4, 0xF0, 0x29, 0x68, 0x58, 0x43, 0xC5, 0x4B, 0xF3, 0xF1, 0x20,
            0x6E, 0x0B, 0x46, 0xC1, 0x16, 0xA3, 0xA0, 0x7E, 0x38, 0x08, 0x14, 0x95, 0x1E, 0xA9, 0xA7, 0x29,
            0x6D, 0x0E, 0x15, 0xC1, 0x1E, 0xA7, 0xF3, 0x2D, 0x3C, 0x0D, 0x43, 0x96, 0x4D, 0xA3, 0xF0, 0x7E,
            0x62, 0x5F, 0x46, 0x90, 0x4B, 0xA8, 0xF4, 0x2D, 0x63, 0x04, 0x14, 0x96, 0x4C, 0xA9, 0xF5, 0x2B
        )

        private fun decode(bytes: IntArray): String {
            val out = ByteArray(bytes.size)
            for (i in bytes.indices) out[i] = (bytes[i] xor mask[i % mask.size]).toByte()
            return String(out, Charsets.UTF_8)
        }

        val defaultUserId: String by lazy { decode(defaultUidBytes) }
        val defaultApiKey: String by lazy { decode(defaultKeyBytes) }
    }
}

@Serializable
data class Rule34TagSuggestion(
    val label: String = "",
    val value: String = "",
    val type: String? = null
) {
    val id: String get() = value
}

object Rule34API {
    private val client = FapFeedApplication.sharedHttpClient
    private val filteredPageOffsets = ConcurrentHashMap<Pair<String, Int>, Int>()

    // R1: ~21 known AI tags for client-side safety net across rule34.xxx & fallback boorus
    val aiTags: Set<String> = setOf(
        "ai_generated", "ai-generated", "ai_assisted", "stable_diffusion", "novelai", "nai",
        "midjourney", "dalle", "dall-e", "pony_diffusion", "flux", "comfyui", "civitai",
        "niji_journey", "waifu_diffusion", "anything_v3", "anything_v4", "anything_v5",
        "ai_art", "img2img", "txt2img"
    )

    val curatedDiscoveryTags: List<String> = listOf(
        "animated", "sound", "3d", "blender", "overwatch", "genshin_impact",
        "pokemon", "futanari", "hentai", "ahegao", "big_breasts", "thick",
        "cosplay", "lingerie", "pov", "creampie", "anal", "blowjob"
    )

    fun decodeHtmlEntities(raw: String): String {
        if (!raw.contains('&')) return raw
        var s = raw
            .replace("&amp;", "&")
            .replace("&#039;", "'")
            .replace("&#39;", "'")
            .replace("&apos;", "'")
            .replace("&quot;", "\"")
            .replace("&lt;", "<")
            .replace("&gt;", ">")
            .replace("&nbsp;", " ")
        s = Regex("&#(\\d+);").replace(s) { m ->
            m.groupValues[1].toIntOrNull()?.toChar()?.toString() ?: m.value
        }
        s = Regex("&#x([0-9a-fA-F]+);").replace(s) { m ->
            m.groupValues[1].toIntOrNull(16)?.toChar()?.toString() ?: m.value
        }
        return s
    }

    // R6: Handles comma-separated input ("solo, animated" -> ["solo", "animated"]) and preserves -exclusions
    fun parseTags(raw: String): List<String> {
        return raw.trim()
            .replace(",", " ")
            .split(Regex("\\s+"))
            .map {
                it.replace("#", "")
                    .replace(Regex("(?i)^r34:"), "")
                    .trim()
                    .lowercase()
            }
            .filter { it.isNotEmpty() && it != "-" }
            .distinct()
    }

    private fun normalizeHTTPS(raw: String?): String? {
        if (raw.isNullOrBlank()) return null
        val t = raw.trim()
        val withScheme = when {
            t.startsWith("//") -> "https:$t"
            t.startsWith("http://") -> "https://${t.removePrefix("http://")}"
            else -> t
        }
        // R5: Percent-encode raw spaces in yande.re / booru URLs
        return if (withScheme.contains(' ')) withScheme.replace(" ", "%20") else withScheme
    }

    fun isAiPost(tags: List<String>): Boolean = tags.any { it.lowercase() in aiTags }

    suspend fun autocomplete(rawQuery: String): List<Rule34TagSuggestion> = withContext(Dispatchers.IO) {
        val lastRaw = parseTags(rawQuery).lastOrNull() ?: return@withContext emptyList()
        val isExclude = lastRaw.startsWith("-")
        val activeWord = lastRaw.removePrefix("-")
        if (activeWord.isEmpty()) return@withContext emptyList()
        try {
            // R5: Properly URL-encode +, &, =, # via OkHttp HttpUrl.Builder
            val url = "https://api.rule34.xxx/autocomplete.php".toHttpUrlOrNull()!!
                .newBuilder()
                .addQueryParameter("q", activeWord)
                .build()
            val req = Request.Builder()
                .url(url)
                .header("User-Agent", "GoonedR34Client/2.0 (iOS; Mobile)")
                .build()
            client.newCall(req).execute().use { resp ->
                if (!resp.isSuccessful) return@withContext emptyList()
                val body = resp.body?.string() ?: return@withContext emptyList()
                val rawList = CryptoBox.json.decodeFromString<List<Rule34TagSuggestion>>(body)
                rawList.map { s ->
                    val decVal = decodeHtmlEntities(s.value)
                    val decLabel = decodeHtmlEntities(s.label)
                    Rule34TagSuggestion(
                        label = if (isExclude) "-$decLabel" else decLabel,
                        value = if (isExclude) "-$decVal" else decVal,
                        type = s.type
                    )
                }
            }
        } catch (_: Throwable) {
            emptyList()
        }
    }

    fun resetTagCursors() {
        filteredPageOffsets.clear()
    }

    suspend fun fetchFeed(
        tag: String?,
        sort: String,
        after: String?,
        credentials: Rule34Credentials,
        subTab: Rule34SubTab = Rule34SubTab.ALL,
        aiFilterMode: String = UserStore.shared.data.value.r34AiFilterMode,
        soundOnly: Boolean = false,
        minScore: Int = 0
    ): GoonedFeedResponse = coroutineScope {
        val page = after?.toIntOrNull() ?: 0
        val userTags = parseTags(tag ?: "")
        val d = UserStore.shared.data.value
        val algo = d.algorithm
        val engine = SmartTasteEngine.shared
        val combinedBlocked = (algo.blockedTags.map { it.lowercase() } + engine.state.value.suppressedTags).toMutableSet()
        val pinnedLower = algo.boostedTags.map { it.lowercase() }.toSet()
        if ((combinedBlocked.contains("gay") || combinedBlocked.contains("men") || combinedBlocked.contains("yaoi")) &&
            !pinnedLower.contains("gay") && !pinnedLower.contains("yaoi")
        ) {
            combinedBlocked.addAll(listOf("gay", "yaoi", "bara", "male_only", "males_only"))
        }
        val blocked = combinedBlocked.toList()

        // Dedicated R34Video sub-channel: pure rule34video.com HD MP4 catalog + pre-resolve first 3 clips
        if (subTab == Rule34SubTab.R34_VIDEO) {
            val vQuery = userTags
                .filterNot { it.startsWith("-") || it.startsWith("score:") || it.startsWith("sort:") || it.startsWith("user:") }
                .joinToString(" ")
            var rawR34v = Rule34VideoAPI.fetchFeed(query = vQuery.ifEmpty { null }, sort = sort, page = page + 1)
            if (rawR34v.isEmpty() && (page > 0 || sort != "hot")) {
                rawR34v = Rule34VideoAPI.fetchFeed(query = vQuery.ifEmpty { null }, sort = "hot", page = 1)
            }
            val r34vPosts = applyAiClientFilter(rawR34v, aiFilterMode).ifEmpty { rawR34v }
            if (r34vPosts.isNotEmpty()) {
                val toPre = r34vPosts.take(3)
                launch(Dispatchers.IO) {
                    for (item in toPre) {
                        try { Rule34VideoAPI.resolvePlayableURLs(item) } catch (_: Throwable) {}
                    }
                }
            }
            return@coroutineScope GoonedFeedResponse(
                posts = r34vPosts,
                after = if (r34vPosts.isEmpty()) null else "${page + 1}"
            )
        }

        // R3: Handle Saved Tags sub-tab — advance to next saved tag when current is empty/exhausted
        if (subTab == Rule34SubTab.SAVED && userTags.isEmpty()) {
            val saved = d.savedRule34Tags.filter { it.isNotBlank() }
            if (saved.isEmpty()) {
                return@coroutineScope GoonedFeedResponse(posts = emptyList(), after = null)
            }
            var tagIdx = 0
            var tagPage = 0
            if (after != null && after.startsWith("saved:")) {
                val parts = after.removePrefix("saved:").split(":")
                tagIdx = parts.getOrNull(0)?.toIntOrNull() ?: 0
                tagPage = parts.getOrNull(1)?.toIntOrNull() ?: 0
            } else if (after != null) {
                tagIdx = (after.toIntOrNull() ?: 0) % saved.size
                tagPage = 0
            }
            while (tagIdx < saved.size) {
                val pickTag = saved[tagIdx]
                val posts = fetchDirectRule34XXX(
                    tag = pickTag,
                    blockedTags = blocked,
                    sort = sort,
                    page = tagPage,
                    credentials = credentials,
                    aiFilterMode = aiFilterMode,
                    soundOnly = soundOnly,
                    minScore = minScore
                )
                val filtered = applyAiClientFilter(posts, aiFilterMode)
                if (filtered.isNotEmpty()) {
                    return@coroutineScope GoonedFeedResponse(
                        posts = filtered,
                        after = "saved:${(tagIdx + 1) % saved.size}:${tagPage + (tagIdx + 1) / saved.size}"
                    )
                }
                tagIdx++
            }
            return@coroutineScope GoonedFeedResponse(posts = emptyList(), after = null)
        }

        // Build effective query tags with sub-tab media modifiers
        val extraModifiers = mutableListOf<String>()
        when (subTab) {
            Rule34SubTab.VIDEOS -> {
                if (userTags.none { it == "video" || it == "mp4" || it == "webm" }) extraModifiers.add("video")
            }
            Rule34SubTab.ANIMATED -> {
                if (userTags.none { it == "animated" || it == "gif" || it == "sound" }) extraModifiers.add("animated")
            }
            Rule34SubTab.IMAGES -> {
                extraModifiers.add("-animated")
                extraModifiers.add("-video")
            }
            else -> {}
        }
        val cleanUserTagString = userTags.joinToString(" ")
        val effectiveTagString = (userTags + extraModifiers).distinct().joinToString(" ")

        // Blend pinned + learned tags (A2) for taste discovery on unfiltered feed
        val tasteTags = engine.activeQueryTags(algo.boostedTags, algo.blockedTags, 6)

        val combined = mutableListOf<Gif>()
        val seen = mutableSetOf<String>()

        // R2 + R3: Include rule34video.com in VIDEOS (primary) and ALL (interleaved)
        val shouldIncludeR34Video = (subTab == Rule34SubTab.VIDEOS || subTab == Rule34SubTab.ALL) && !soundOnly && minScore == 0 && aiFilterMode != "only"
        val r34vDef: kotlinx.coroutines.Deferred<List<Gif>>? = if (shouldIncludeR34Video) async {
            val vQuery = cleanUserTagString.split(" ").filterNot { it.startsWith("-") || it.startsWith("score:") || it.startsWith("sort:") || it.startsWith("user:") }.joinToString(" ")
            withTimeoutOrNull(2000L) {
                Rule34VideoAPI.fetchFeed(query = vQuery.ifEmpty { null }, sort = sort, page = page + 1)
            } ?: emptyList()
        } else null

        if (credentials.isConnected) {
            val activeTasteTag = if (cleanUserTagString.isEmpty() && tasteTags.isNotEmpty() && subTab != Rule34SubTab.VIDEOS) {
                tasteTags[page % tasteTags.size].replace(" ", "_")
            } else null

            if (activeTasteTag != null) {
                // R5: Separate per-taste-tag page cursor instead of reusing global page
                val tastePage = page / tasteTags.size
                val tasteQuery = (listOf(activeTasteTag) + extraModifiers).distinct().joinToString(" ")
                val tasteDeferred = async { fetchDirectRule34XXX(tasteQuery, blocked, sort, tastePage, credentials, aiFilterMode, soundOnly, minScore) }
                val mainDeferred = async { fetchDirectRule34XXX(effectiveTagString, blocked, sort, page, credentials, aiFilterMode, soundOnly, minScore) }
                val tastePosts = tasteDeferred.await()
                val directPosts = mainDeferred.await()
                val maxLen = maxOf(tastePosts.size, directPosts.size)
                for (i in 0 until maxLen) {
                    if (i < tastePosts.size && seen.add(tastePosts[i].id)) combined.add(tastePosts[i])
                    if (i < directPosts.size && seen.add(directPosts[i].id)) combined.add(directPosts[i])
                }
            } else {
                val directPosts = fetchDirectRule34XXX(effectiveTagString, blocked, sort, page, credentials, aiFilterMode, soundOnly, minScore)
                for (p in directPosts) if (seen.add(p.id)) combined.add(p)
            }
        }

        val r34vPosts = r34vDef?.await() ?: emptyList()
        if (r34vPosts.isNotEmpty()) {
            if (subTab == Rule34SubTab.VIDEOS) {
                // Put rule34video.com HD MP4s first interleaved with rule34.xxx MP4s
                val existing = combined.toList()
                combined.clear()
                seen.clear()
                val maxLen = maxOf(r34vPosts.size, existing.size)
                for (i in 0 until maxLen) {
                    if (i < r34vPosts.size && seen.add(r34vPosts[i].id)) combined.add(r34vPosts[i])
                    if (i < existing.size && seen.add(existing[i].id)) combined.add(existing[i])
                }
            } else {
                // Interleave 1 rule34video every 3 rule34.xxx posts in ALL tab
                val existing = combined.toList()
                combined.clear()
                seen.clear()
                var vIdx = 0
                for (i in existing.indices) {
                    if (seen.add(existing[i].id)) combined.add(existing[i])
                    if ((i + 1) % 3 == 0 && vIdx < r34vPosts.size) {
                        val vp = r34vPosts[vIdx++]
                        if (seen.add(vp.id)) combined.add(vp)
                    }
                }
                while (vIdx < r34vPosts.size) {
                    val vp = r34vPosts[vIdx++]
                    if (seen.add(vp.id)) combined.add(vp)
                }
            }
        }

        if (combined.size < 12 && subTab != Rule34SubTab.VIDEOS && (cleanUserTagString.isEmpty() || page == 0)) {
            val effectiveQuery = if (combined.isEmpty() && userTags.size > 1) (userTags.firstOrNull { !it.startsWith("-") } ?: "") else cleanUserTagString
            val booruPosts = fetchZeroAuthBooru(effectiveQuery, blocked, page)
            for (p in booruPosts) if (seen.add(p.id)) combined.add(p)
        }

        val finalPosts = applyAiClientFilter(combined, aiFilterMode).let { list ->
            when (subTab) {
                Rule34SubTab.IMAGES -> list.filter { post ->
                    val mediaPath = (post.mediaUrl ?: "").lowercase().substringBefore('?')
                    val origPath = (MediaMetaRegistry.originalFileUrl(post.id) ?: "").lowercase().substringBefore('?')
                    val badge = MediaMetaRegistry.qualityBadge(post.id)
                    post.isImage && !mediaPath.endsWith(".gif") && !origPath.endsWith(".gif") && badge != "GIF"
                }
                Rule34SubTab.VIDEOS -> list.filter { !it.isImage || it.isRule34VideoPost }
                else -> list
            }
        }

        val next = if (finalPosts.isNotEmpty() || combined.isNotEmpty()) (page + 1).toString() else null
        GoonedFeedResponse(posts = finalPosts, after = next)
    }

    private fun applyAiClientFilter(posts: List<Gif>, aiFilterMode: String): List<Gif> {
        return when (aiFilterMode) {
            "hide" -> posts.filter { post ->
                val allTags = MediaMetaRegistry.fullTags(post.id)
                !isAiPost(allTags)
            }
            "only" -> posts.filter { post ->
                val allTags = MediaMetaRegistry.fullTags(post.id)
                isAiPost(allTags)
            }
            else -> posts
        }
    }

    private suspend fun fetchDirectRule34XXX(
        tag: String,
        blockedTags: List<String>,
        sort: String,
        page: Int,
        credentials: Rule34Credentials,
        aiFilterMode: String = "hide",
        soundOnly: Boolean = false,
        minScore: Int = 0
    ): List<Gif> = withContext(Dispatchers.IO) {
        val tagParts = mutableListOf<String>()
        if (tag.isNotEmpty()) tagParts.add(tag)
        tagParts.add("-rating:safe")
        tagParts.add("-rating:questionable")
        // R1: API-level AI filter
        when (aiFilterMode) {
            "hide" -> {
                if (!tag.lowercase().contains("ai_generated")) tagParts.add("-ai_generated")
                if (!tag.lowercase().contains("ai_assisted")) tagParts.add("-ai_assisted")
            }
            "only" -> {
                if (!tag.lowercase().contains("ai_generated")) tagParts.add("ai_generated")
            }
        }
        if (soundOnly && !tag.lowercase().contains("sound")) tagParts.add("sound")
        if (minScore > 0 && !tag.lowercase().contains("score:")) tagParts.add("score:>$minScore")

        for (b in blockedTags.take(8)) {
            if (b.isNotEmpty() && !tag.lowercase().contains(b.lowercase())) {
                tagParts.add("-${b.replace(" ", "_")}")
            }
        }
        val hasSortToken = tag.lowercase().contains("sort:")
        if (!hasSortToken) {
            when (sort) {
                "hot" -> {
                    if (minScore <= 0 && !tag.lowercase().contains("score:")) tagParts.add("score:>25")
                    tagParts.add("sort:id:desc")
                }
                "top" -> tagParts.add("sort:score:desc")
                "new" -> tagParts.add("sort:id:desc")
                "random" -> { /* no sort token; randomized pid below */ }
            }
        }

        val tagsQuery = tagParts.joinToString(" ")
        var receivedRows = false
        fun executePage(pid: Int): List<Gif> {
            receivedRows = false
            val ub = "https://api.rule34.xxx/index.php".toHttpUrlOrNull()!!.newBuilder()
                .addQueryParameter("page", "dapi")
                .addQueryParameter("s", "post")
                .addQueryParameter("q", "index")
                .addQueryParameter("json", "1")
                .addQueryParameter("limit", "40")
                .addQueryParameter("pid", "$pid")
                .addQueryParameter("tags", tagsQuery)
                .addQueryParameter("user_id", credentials.effectiveUserId)
                .addQueryParameter("api_key", credentials.effectiveApiKey)
            return try {
                val req = Request.Builder()
                    .url(ub.build())
                    .header("User-Agent", "GoonedR34Client/2.0 (iOS; Mobile)")
                    .build()
                client.newCall(req).execute().use { resp ->
                    if (!resp.isSuccessful) return emptyList()
                    val body = resp.body?.string() ?: return emptyList()
                    val posts = parseGelbooruStyleJSON(body, prefix = "r34", siteHost = "rule34.xxx")
                    receivedRows = if (body.trimStart().startsWith("[")) JSONArray(body).length() > 0
                        else (JSONObject(body).optJSONArray("post")?.length() ?: 0) > 0
                    applyAiClientFilter(posts, aiFilterMode)
                }
            } catch (_: Throwable) {
                emptyList()
            }
        }

        val initialPid = if (sort == "random") Random.nextInt(0, 30) else filteredPageOffsets.remove(tagsQuery to page) ?: page
        var parsed = executePage(initialPid)
        if (sort != "random") {
            var consumed = initialPid
            if (parsed.isEmpty() && receivedRows) {
                consumed++
                parsed = executePage(consumed)
            }
            if (consumed != page) filteredPageOffsets[tagsQuery to (page + 1)] = consumed + 1
        }
        if (sort == "random" && initialPid != 0 && parsed.isEmpty()) {
            parsed = executePage(0)
        }
        if (sort == "random") parsed.shuffled() else parsed
    }

    // Exact iOS Tier 2 Zero-Auth Booru engines: yande.re + hypnohub.net + realbooru.com (no unintended Reddit fallback)
    private suspend fun fetchZeroAuthBooru(
        tag: String,
        blockedTags: List<String>,
        page: Int
    ): List<Gif> = coroutineScope {
        val negBlock = blockedTags.take(5)
            .filter { it.isNotEmpty() && !tag.lowercase().contains(it.lowercase()) }
            .joinToString(" ") { "-${it.replace(" ", "_")}" }
        val yandeQuery = tag.split(" ").filterNot { it.startsWith("score:") || it.startsWith("sort:") }.joinToString(" ")
        val yandeTags = (if (yandeQuery.isEmpty()) "order:score rating:e" else "$yandeQuery rating:e") +
            (if (negBlock.isEmpty()) "" else " $negBlock")
        val gelTags = (if (tag.isEmpty()) "-rating:safe -rating:questionable" else "$tag -rating:safe -rating:questionable") +
            (if (negBlock.isEmpty()) "" else " $negBlock")

        val hypnoDef = async {
            fetchRaw(
                "https://hypnohub.net/index.php",
                mapOf("page" to "dapi", "s" to "post", "q" to "index", "json" to "1", "limit" to "20", "pid" to "$page", "tags" to gelTags)
            ) { parseGelbooruStyleJSON(it, prefix = "r34h", siteHost = "hypnohub.net") }
        }
        val realDef = async {
            fetchRaw(
                "https://realbooru.com/index.php",
                mapOf("page" to "dapi", "s" to "post", "q" to "index", "json" to "1", "limit" to "20", "pid" to "$page", "tags" to gelTags)
            ) { parseGelbooruStyleJSON(it, prefix = "r34b", siteHost = "realbooru.com") }
        }
        val yandeDef = async {
            fetchRaw(
                "https://yande.re/post.json",
                mapOf("limit" to "20", "page" to "${page + 1}", "tags" to yandeTags)
            ) { parseMoebooruJSON(it, prefix = "r34y", siteHost = "yande.re") }
        }
        (hypnoDef.await() + realDef.await() + yandeDef.await()).distinctBy { it.id }
    }

    private suspend fun fetchRaw(base: String, query: Map<String, String>, parser: (String) -> List<Gif>): List<Gif> =
        withContext(Dispatchers.IO) {
            try {
                val ub = base.toHttpUrlOrNull()?.newBuilder() ?: return@withContext emptyList()
                for ((k, v) in query) ub.addQueryParameter(k, v)
                val req = Request.Builder()
                    .url(ub.build())
                    .header("User-Agent", "GoonedR34Client/2.0 (iOS; Mobile)")
                    .build()
                client.newCall(req).execute().use { resp ->
                    if (!resp.isSuccessful) return@withContext emptyList()
                    val body = resp.body?.string() ?: return@withContext emptyList()
                    parser(body)
                }
            } catch (_: Throwable) {
                emptyList()
            }
        }

    private fun parseGelbooruStyleJSON(body: String, prefix: String, siteHost: String): List<Gif> {
        val items: JSONArray = try {
            val trimmed = body.trim()
            if (trimmed.startsWith("[")) JSONArray(trimmed)
            else JSONObject(trimmed).optJSONArray("post") ?: return emptyList()
        } catch (_: Throwable) {
            return emptyList()
        }
        val posts = mutableListOf<Gif>()
        for (i in 0 until items.length()) {
            val item = items.optJSONObject(i) ?: continue
            val rating = item.optString("rating", "").lowercase()
            if (rating in setOf("s", "safe", "general")) continue
            val idVal = item.opt("id")?.toString() ?: continue
            val fileUrl = normalizeHTTPS(item.optString("file_url")) ?: continue
            val sampleUrl = normalizeHTTPS(item.optString("sample_url"))
            val previewUrl = normalizeHTTPS(item.optString("preview_url"))

            val filePath = fileUrl.lowercase().substringBefore('?')
            val samplePath = (sampleUrl ?: "").lowercase().substringBefore('?')
            val isGif = filePath.endsWith(".gif")
            val isMp4 = filePath.endsWith(".mp4") || filePath.endsWith(".m4v") || filePath.endsWith(".mov")
            val isWebm = filePath.endsWith(".webm")
            val isSampleMp4 = samplePath.endsWith(".mp4") || samplePath.endsWith(".m4v")

            val playableVideo = when {
                isMp4 -> fileUrl
                isSampleMp4 -> sampleUrl
                isWebm -> fileUrl // Android ExoPlayer supports webm natively!
                else -> null
            }
            // R4: Use sampleUrl for fast feed display (keep original fileUrl in MediaMetaRegistry for "Load Original HD")
            val preferredImg = if (isGif) fileUrl else (sampleUrl ?: fileUrl)
            val poster = if (playableVideo != null) previewUrl else (previewUrl ?: sampleUrl ?: fileUrl)
            val score = item.optInt("score", 0)
            val w = item.optInt("width", 0).takeIf { it > 0 }
            val h = item.optInt("height", 0).takeIf { it > 0 }
            val owner = decodeHtmlEntities(item.optString("owner").ifEmpty { "rule34" })
            val allRawTags = decodeHtmlEntities(item.optString("tags"))
                .split(Regex("\\s+"))
                .map { it.lowercase().trim() }
                .filter { it.isNotEmpty() }
                .distinct()
            val algoTags = allRawTags.filter { !MediaMetaRegistry.isStopTag(it) }
            val postId = "${prefix}_$idVal"
            // R8: Store ALL tags (not just first 8/18), original fileUrl, original external source, and file badge
            MediaMetaRegistry.registerFullTags(postId, allRawTags)
            MediaMetaRegistry.registerOriginalFileUrl(postId, fileUrl)
            MediaMetaRegistry.registerOriginalSourceUrl(postId, item.optString("source"))
            val extBadge = when {
                isMp4 -> "MP4"
                isWebm -> "WEBM"
                isGif -> "GIF"
                filePath.endsWith(".png") -> "PNG"
                else -> "JPG"
            }
            MediaMetaRegistry.registerQualityBadge(postId, extBadge)
            if (algoTags.isNotEmpty()) {
                MediaMetaRegistry.register(postId, algoTags.take(24), creatorName = owner)
            }
            val topTags = algoTags.take(8).joinToString(" ") { "#$it" }
            val permalink = "https://$siteHost/index.php?page=post&s=view&id=$idVal"

            posts.add(
                Gif(
                    id = postId,
                    title = topTags,
                    author = owner,
                    subreddit = siteHost,
                    upvotes = score,
                    width = w,
                    height = h,
                    mediaType = if (playableVideo != null) "video" else "image",
                    mediaUrl = playableVideo ?: preferredImg,
                    muxedUrl = playableVideo,
                    muxedUrlHd = if (isMp4 || isWebm) fileUrl else playableVideo,
                    posterUrl = poster,
                    thumbnailUrl = previewUrl ?: poster,
                    sourceUrl = permalink,
                    permalink = permalink
                )
            )
        }
        return posts
    }

    private fun parseMoebooruJSON(body: String, prefix: String, siteHost: String): List<Gif> {
        val items = try { JSONArray(body) } catch (_: Throwable) { return emptyList() }
        val posts = mutableListOf<Gif>()
        for (i in 0 until items.length()) {
            val item = items.optJSONObject(i) ?: continue
            val rating = item.optString("rating", "").lowercase()
            if (rating in setOf("s", "safe", "general")) continue
            val idVal = item.opt("id")?.toString() ?: continue
            val fileUrl = normalizeHTTPS(item.optString("file_url"))
                ?: normalizeHTTPS(item.optString("jpeg_url")) ?: continue
            val sampleUrl = normalizeHTTPS(item.optString("sample_url"))
            val previewUrl = normalizeHTTPS(item.optString("preview_url"))
            val filePath = fileUrl.lowercase().substringBefore('?')
            val isMp4 = filePath.endsWith(".mp4") || filePath.endsWith(".m4v") || filePath.endsWith(".webm")
            val isGif = filePath.endsWith(".gif")
            val allRawTags = decodeHtmlEntities(item.optString("tags"))
                .split(Regex("\\s+"))
                .map { it.lowercase().trim() }
                .filter { it.isNotEmpty() }
                .distinct()
            val algoTags = allRawTags.filter { !MediaMetaRegistry.isStopTag(it) }
            val author = decodeHtmlEntities(item.optString("author").ifEmpty { "rule34" })
            val postId = "${prefix}_$idVal"
            MediaMetaRegistry.registerFullTags(postId, allRawTags)
            MediaMetaRegistry.registerOriginalFileUrl(postId, fileUrl)
            MediaMetaRegistry.registerOriginalSourceUrl(postId, item.optString("source"))
            MediaMetaRegistry.registerQualityBadge(postId, if (isMp4) "MP4" else if (isGif) "GIF" else "IMG")
            if (algoTags.isNotEmpty()) MediaMetaRegistry.register(postId, algoTags.take(24), creatorName = author)
            val preferredImg = if (isGif) fileUrl else (sampleUrl ?: fileUrl)
            val fastThumb = if (isMp4) previewUrl else (previewUrl ?: sampleUrl ?: fileUrl)
            val permalink = "https://$siteHost/post/show/$idVal"

            posts.add(
                Gif(
                    id = postId,
                    title = algoTags.take(8).joinToString(" ") { "#$it" },
                    author = author,
                    subreddit = siteHost,
                    upvotes = item.optInt("score", 0),
                    width = item.optInt("width", 0).takeIf { it > 0 },
                    height = item.optInt("height", 0).takeIf { it > 0 },
                    mediaType = if (isMp4) "video" else "image",
                    mediaUrl = if (isMp4) fileUrl else preferredImg,
                    muxedUrl = if (isMp4) fileUrl else null,
                    muxedUrlHd = if (isMp4) fileUrl else null,
                    posterUrl = fastThumb,
                    thumbnailUrl = fastThumb,
                    sourceUrl = permalink,
                    permalink = permalink
                )
            )
        }
        return posts
    }
}

/**
 * R2: Rule34Video.com API client with Latest, Top Rated, Most Popular, Search, Tags/Categories,
 * and lazy MP4 resolution (flashvars video_url / video_alt_url + KVS function/0/ de-obfuscation).
 */
object Rule34VideoAPI {
    private val client = FapFeedApplication.sharedHttpClient
    private val bgScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val resolvedCache = ConcurrentHashMap<String, Pair<List<String>, Long>>()
    private const val CACHE_TTL_MS = 15 * 60 * 1000L

    private const val DESKTOP_UA =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"

    private suspend fun fetchHtml(url: String): String? = withContext(Dispatchers.IO) {
        try {
            val req = Request.Builder()
                .url(url)
                .header("User-Agent", DESKTOP_UA)
                .header("Referer", "https://rule34video.com/")
                .header("Accept-Language", "en-US,en;q=0.9")
                .build()
            client.newCall(req).execute().use { resp ->
                if (!resp.isSuccessful) return@withContext null
                resp.body?.string()
            }
        } catch (_: Throwable) {
            null
        }
    }

    suspend fun fetchFeed(query: String? = null, sort: String = "hot", page: Int = 1): List<Gif> = withContext(Dispatchers.IO) {
        val p = if (sort == "random") Random.nextInt(1, 21) else maxOf(1, page)
        val cleanQ = (query ?: "").trim().replace("_", " ").replace(Regex("\\s+"), " ")

        val url = if (cleanQ.isNotEmpty()) {
            val slug = URLEncoder.encode(cleanQ, "UTF-8").replace("+", "-")
            val sortSuffix = when (sort) {
                "top" -> "?sort_by=rating"
                "new" -> "?sort_by=post_date"
                else -> "?sort_by=video_viewed"
            }
            if (p <= 1) "https://rule34video.com/search/$slug/$sortSuffix"
            else "https://rule34video.com/search/$slug/$p/$sortSuffix"
        } else {
            when (sort) {
                "top" -> if (p <= 1) "https://rule34video.com/top-rated/" else "https://rule34video.com/top-rated/$p/"
                "new" -> if (p <= 1) "https://rule34video.com/latest-updates/" else "https://rule34video.com/latest-updates/$p/"
                else -> if (p <= 1) "https://rule34video.com/most-popular/" else "https://rule34video.com/most-popular/$p/"
            }
        }
        val parsed = fetchCatalog(cleanQ, sort, p).ifEmpty {
            fetchHtml(url)?.let { parseListingHtml(it) }.orEmpty()
        }
        // Pre-resolve first 2 videos in background for instant playback
        if (parsed.isNotEmpty()) {
            val toPre = parsed.take(2)
            bgScope.launch {
                for (item in toPre) {
                    try { resolvePlayableURLs(item) } catch (_: Throwable) {}
                }
            }
        }
        if (sort == "random") parsed.shuffled() else parsed
    }

    private fun registerVideoTags(id: String, title: String) {
        val tags = PornTagCatalog.extractRecognizedTagsFromQuery(title)
        val words = title.lowercase().split(Regex("[^a-z0-9_]+"))
        val ai = if (words.contains("ai") || Rule34API.isAiPost(words)) listOf("ai_generated") else emptyList()
        MediaMetaRegistry.registerFullTags(id, (tags + ai + listOf("video", "animated")).distinct())
        MediaMetaRegistry.register(id, tags = tags, creatorName = "Rule34Video")
    }

    private fun parseCatalogItems(items: JSONArray?): List<Gif> {
        if (items == null) return emptyList()
        return (0 until items.length()).mapNotNull { index ->
            val item = items.optJSONObject(index) ?: return@mapNotNull null
            val id = item.optString("id")
            val source = item.optString("pageUrl")
            val thumb = item.optString("thumbUrl")
            if (id.isBlank() || source.isBlank() || thumb.isBlank()) return@mapNotNull null
            val title = item.optString("title")
            registerVideoTags(id, title)
            val uploaderId = item.optString("uploaderId", "").takeIf { it.isNotBlank() && it != "null" }
            val uploaderName = item.optString("uploaderName", "").takeIf { it.isNotBlank() && it != "null" }
            if (uploaderId != null || uploaderName != null) {
                MediaMetaRegistry.register(id, creatorId = uploaderId, creatorName = uploaderName)
            }
            Gif(
                id = id,
                title = title,
                author = uploaderName ?: "Rule34Video",
                subreddit = "rule34video.com",
                duration = parseColonDuration(item.optString("durationText")),
                mediaType = "video",
                posterUrl = normalizeR34VUrl(thumb),
                thumbnailUrl = normalizeR34VUrl(thumb),
                sourceUrl = source,
                permalink = source
            )
        }
    }

    private fun fetchCatalog(query: String, sort: String, page: Int): List<Gif> {
        val endpoint = "${LicenseManager.DEFAULT_SERVER_URL}/v1/r34video/feed"
        val url = "$endpoint?q=${URLEncoder.encode(query, "UTF-8")}&sort=$sort&page=$page"
        return parseCatalogItems(fetchJSON(url)?.optJSONArray("items"))
    }

    suspend fun fetchMemberFeed(memberId: String, page: Int = 1): GoonedFeedResponse = withContext(Dispatchers.IO) {
        val cleanId = memberId.trim()
        if (cleanId.isEmpty()) return@withContext GoonedFeedResponse()
        val p = maxOf(1, page)
        val endpoint = "${LicenseManager.DEFAULT_SERVER_URL}/v1/r34video/member"
        val url = "$endpoint?id=${URLEncoder.encode(cleanId, "UTF-8")}&page=$p"
        val parsed = parseCatalogItems(fetchJSON(url)?.optJSONArray("items"))
        if (parsed.isNotEmpty()) {
            val toPre = parsed.take(2)
            bgScope.launch {
                for (item in toPre) {
                    try { resolvePlayableURLs(item) } catch (_: Throwable) {}
                }
            }
        }
        GoonedFeedResponse(posts = parsed, after = if (parsed.isEmpty()) null else "${p + 1}")
    }

    private fun fetchJSON(url: String): JSONObject? = runCatching {
        val req = Request.Builder()
            .url(url)
            .header("User-Agent", Config.userAgent)
            .header("Accept", "application/json")
            .build()
        client.newCall(req).execute().use { response ->
            if (response.isSuccessful) JSONObject(response.body?.string().orEmpty()) else null
        }
    }.getOrNull()

    private fun normalizeR34VUrl(raw: String): String {
        val t = raw.trim()
        return when {
            t.startsWith("http://") || t.startsWith("https://") -> t
            t.startsWith("//") -> "https:$t"
            t.startsWith("/") -> "https://rule34video.com$t"
            else -> "https://rule34video.com/$t"
        }
    }

    private fun parseListingHtml(html: String): List<Gif> {
        val out = mutableListOf<Gif>()
        val seen = mutableSetOf<String>()
        // Match video cards linking to absolute or relative /video/<id>/<slug>/ without length cap
        val cardRegex = Regex(
            """<a[^>]+href="((?:https?://(?:www\.)?rule34video\.com)?/video/(\d+)/[^"]*)"[^>]*>([\s\S]*?)</a>""",
            RegexOption.IGNORE_CASE
        )
        val thumbRegex = Regex(
            """(?:data-original|data-src|data-webp|src)="((?:https?:)?//[^"]+\.(?:jpg|jpeg|png|webp)[^"]*|/[^"]+\.(?:jpg|jpeg|png|webp)[^"]*)"""",
            RegexOption.IGNORE_CASE
        )
        for (m in cardRegex.findAll(html)) {
            val pageUrl = normalizeR34VUrl(m.groupValues[1])
            val vidId = m.groupValues[2]
            val inner = m.groupValues[3]
            val postId = "r34v_$vidId"
            if (!seen.add(postId)) continue

            val rawThumb = thumbRegex.find(inner)?.groupValues?.get(1) ?: continue
            val thumb = normalizeR34VUrl(rawThumb)

            val rawTitle = Regex("""title="([^"]+)"""").find(m.value)?.groupValues?.get(1)
                ?: Regex("""alt="([^"]+)"""").find(inner)?.groupValues?.get(1)
                ?: Regex("""class="[^"]*title[^"]*"[^>]*>([^<]+)<""").find(inner)?.groupValues?.get(1)
                ?: "Rule34Video #$vidId"
            val title = Rule34API.decodeHtmlEntities(rawTitle).trim()

            val durMatch = Regex("""(\d{1,2}:\d{2}(?::\d{2})?)""").find(inner)?.groupValues?.get(1)
            val durSec = parseColonDuration(durMatch)
            val is4K = inner.contains("4K", ignoreCase = true) || inner.contains("2160", ignoreCase = true)
            val isHD = is4K || inner.contains("HD", ignoreCase = true) || inner.contains("1080", ignoreCase = true)
            val viewsMatch = Regex("""(\d[\d,\.KkMm]*)\s*(?:views|%)""", RegexOption.IGNORE_CASE).find(inner)?.groupValues?.get(1)
            val views = parseApproxCount(viewsMatch)

            registerVideoTags(postId, title)
            MediaMetaRegistry.registerQualityBadge(postId, if (is4K) "4K" else if (isHD) "HD" else "MP4")

            out.add(
                Gif(
                    id = postId,
                    title = title,
                    author = "Rule34Video",
                    subreddit = "rule34video.com",
                    upvotes = views,
                    duration = durSec,
                    width = 1280,
                    height = 720,
                    mediaType = "video",
                    posterUrl = thumb,
                    thumbnailUrl = thumb,
                    sourceUrl = pageUrl,
                    permalink = pageUrl
                )
            )
            if (out.size >= 28) break
        }
        return out
    }

    private fun qualityPriority(label: String, url: String): Int {
        val combined = "$label $url".lowercase()
        return when {
            combined.contains("720") -> 0
            combined.contains("1080") -> 1
            combined.contains("480") -> 2
            combined.contains("360") -> 3
            combined.contains("2160") || combined.contains("4k") -> 4
            else -> 5
        }
    }

    private val r34vModelRegex = Regex(
        """(?:https?://(?:www\.)?rule34video\.com)?/models/([^/"']+)/""",
        RegexOption.IGNORE_CASE
    )

    private fun registerModelFromHtml(postId: String, html: String): String? {
        val raw = r34vModelRegex.find(html)?.groupValues?.getOrNull(1)?.trim().orEmpty()
        if (raw.isEmpty() || raw.equals("models", true)) return null
        val slug = Rule34API.decodeHtmlEntities(raw).trim()
        if (slug.isNotEmpty()) {
            MediaMetaRegistry.register(postId, creatorId = slug, creatorName = slug)
            return slug
        }
        return null
    }

    suspend fun resolvePlayableURLs(post: Gif, forceRefresh: Boolean = false): List<String> = withContext(Dispatchers.IO) {
        val now = System.currentTimeMillis()
        if (forceRefresh) {
            resolvedCache.remove(post.id)
        } else {
            resolvedCache[post.id]?.let { (urls, ts) ->
                if (now - ts < CACHE_TTL_MS && urls.isNotEmpty()) return@withContext urls
            }
        }
        val pageUrl = post.permalink ?: post.sourceUrl ?: return@withContext emptyList()
        val endpoint = "${LicenseManager.DEFAULT_SERVER_URL}/v1/r34video/resolve"
        val encoded = URLEncoder.encode(pageUrl, "UTF-8")
        val vpsJson = fetchJSON("$endpoint?url=$encoded&force=${if (forceRefresh) 1 else 0}")
        val streams = vpsJson?.optJSONArray("streams")
        if (streams != null) {
            val urls = (0 until streams.length())
                .map { Gif.unwrapProxyUrl(streams.optString(it).trim()) }
                .filter { it.startsWith("https://") || it.startsWith("http://") }
                .distinct()
            val uploaderId = vpsJson.optString("uploaderId", "").takeIf { it.isNotBlank() && it != "null" }
            val uploaderName = vpsJson.optString("uploaderName", "").takeIf { it.isNotBlank() && it != "null" }
            val vpsModel = vpsJson.optString("model", "").takeIf { it.isNotBlank() && it != "null" }
                ?: vpsJson.optString("artist", "").takeIf { it.isNotBlank() && it != "null" }
            if (uploaderId != null || uploaderName != null) {
                MediaMetaRegistry.register(
                    postId = post.id,
                    creatorId = uploaderId ?: vpsModel,
                    creatorName = uploaderName ?: vpsModel
                )
            } else if (vpsModel != null) {
                MediaMetaRegistry.register(postId = post.id, creatorId = vpsModel, creatorName = vpsModel)
            } else if (MediaMetaRegistry.creatorId(post.id).isNullOrBlank()) {
                bgScope.launch {
                    fetchHtml(pageUrl)?.let { registerModelFromHtml(post.id, it) }
                }
            }
            if (urls.isNotEmpty()) {
                resolvedCache[post.id] = urls to now
                MediaMetaRegistry.register(post.id, extraVideoURLs = urls)
                return@withContext urls
            }
        }
        val html = fetchHtml(pageUrl) ?: return@withContext emptyList()

        // Extract primary artist/model slug from https://rule34video.com/models/<slug>/
        val modelSlug = registerModelFromHtml(post.id, html)

        // Extract tags from detail page and register them
        val pageTags = Regex("""/tags/([^/"']+)/""").findAll(html)
            .map { Rule34API.decodeHtmlEntities(it.groupValues[1]).replace("-", "_").lowercase() }
            .filter { it.length >= 2 }
            .distinct()
            .take(36)
            .toList()
        if (pageTags.isNotEmpty()) {
            MediaMetaRegistry.registerFullTags(post.id, pageTags)
            MediaMetaRegistry.register(
                post.id,
                tags = pageTags.filter { !MediaMetaRegistry.isStopTag(it) }.take(20),
                creatorName = modelSlug ?: "Rule34Video",
                creatorId = modelSlug
            )
        }

        val licenseCode = Regex("""license_code\s*:\s*['"]([^'"]+)['"]""").find(html)?.groupValues?.get(1) ?: ""
        val flashvarFields = listOf("video_url", "video_alt_url", "video_alt_url2", "video_alt_url3", "video_alt_url4", "video_alt_url5")
        val scoredCandidates = mutableListOf<Pair<Int, String>>()

        // 1. Parse flashvars video_url / video_alt_url* and their _text quality labels
        for (field in flashvarFields) {
            val rawVal = Regex("""\b$field\s*:\s*['"]([^'"]+)['"]""").find(html)?.groupValues?.get(1)?.trim()
            if (rawVal.isNullOrEmpty() || (!rawVal.startsWith("http") && !rawVal.startsWith("function/0/"))) continue
            val label = Regex("""\b${field}_text\s*:\s*['"]([^'"]+)['"]""").find(html)?.groupValues?.get(1)?.trim() ?: ""
            val decoded = deobfuscateKvsUrl(rawVal, licenseCode)?.replace("&amp;", "&")?.trim()
            if (decoded.isNullOrEmpty() || !decoded.startsWith("http")) continue
            val lower = decoded.lowercase()
            if (lower.contains("preview") || lower.contains("trailer")) continue
            scoredCandidates.add(qualityPriority(label, decoded) to decoded)
        }

        val sortedFromFlashvars = scoredCandidates
            .sortedBy { it.first }
            .map { it.second }
            .distinct()

        // 2. Fallback to /get_file/...mp4 regex ONLY if flashvars produced nothing
        val finalUrls = if (sortedFromFlashvars.isNotEmpty()) {
            sortedFromFlashvars
        } else {
            val fallback = mutableListOf<String>()
            val mp4Regex = Regex("""https?://[^"'\\\s<>]+/get_file/[^"'\\\s<>]+\.mp4(?:\?[^"'\\\s<>]*)?""", RegexOption.IGNORE_CASE)
            for (m in mp4Regex.findAll(html)) {
                val u = m.value.replace("&amp;", "&")
                val lower = u.lowercase()
                if (!lower.contains("preview") && !lower.contains("trailer") && !fallback.contains(u)) {
                    fallback.add(u)
                }
            }
            fallback.distinct()
        }

        if (finalUrls.isNotEmpty()) {
            resolvedCache[post.id] = finalUrls to now
            MediaMetaRegistry.register(post.id, extraVideoURLs = finalUrls)
        }
        finalUrls
    }

    /**
     * Exact yt-dlp KVS (Kernel Video Sharing) `function/0/` URL de-obfuscator.
     */
    private fun kvsLicenseToken(license: String): IntArray {
        val lic = license.filter { it in '0'..'9' }
        val vals = lic.filter { it.isDigit() }.map { it.digitToInt() }
        if (vals.isEmpty()) return IntArray(0)
        val mod = lic.replace("0", "1")
        val center = mod.length / 2
        val front = BigInteger(mod.substring(0, center + 1))
        val back = BigInteger(mod.substring(center))
        val mod2 = front.subtract(back).abs().multiply(BigInteger.valueOf(4L)).toString().take(center + 1)
        val token = ArrayList<Int>(mod2.length * 4)
        for ((index, ch) in mod2.withIndex()) {
            if (!ch.isDigit()) continue
            val cur = ch.digitToInt()
            for (offset in 0..3) {
                if (index + offset < vals.size) {
                    token.add((vals[index + offset] + cur) % 10)
                }
            }
        }
        return token.toIntArray()
    }

    private fun deobfuscateKvsUrl(videoUrl: String, license: String): String? {
        if (!videoUrl.startsWith("function/0/")) return videoUrl
        val u = videoUrl.removePrefix("function/0/")
        if (license.isEmpty()) return u
        return try {
            val token = kvsLicenseToken(license)
            if (token.size < 32) return u
            val uri = URI(u)
            val rawPath = uri.rawPath ?: return u
            val parts = rawPath.split("/").toMutableList()
            if (parts.size <= 3 || parts[3].length < 32) return u
            val h = parts[3].substring(0, 32)
            val idx = IntArray(32) { it }
            var accum = 0
            for (src in 31 downTo 0) {
                accum += token[src]
                val dest = (src + accum) % 32
                val tmp = idx[src]
                idx[src] = idx[dest]
                idx[dest] = tmp
            }
            val decodedHash = buildString(32) {
                for (i in idx) append(h[i])
            }
            parts[3] = decodedHash + parts[3].substring(32)
            val newPath = parts.joinToString("/")
            val queryPart = uri.rawQuery?.let { "?$it" } ?: ""
            val fragPart = uri.rawFragment?.let { "#$it" } ?: ""
            "${uri.scheme}://${uri.rawAuthority}$newPath$queryPart$fragPart"
        } catch (_: Throwable) {
            u
        }
    }

    private fun parseColonDuration(raw: String?): Double? {
        if (raw.isNullOrBlank()) return null
        val p = raw.trim().split(":").mapNotNull { it.toIntOrNull() }
        return when (p.size) {
            2 -> (p[0] * 60 + p[1]).toDouble()
            3 -> (p[0] * 3600 + p[1] * 60 + p[2]).toDouble()
            else -> null
        }
    }

    private fun parseApproxCount(raw: String?): Int? {
        if (raw.isNullOrBlank()) return null
        val clean = raw.trim().replace(",", "").uppercase()
        return when {
            clean.endsWith("M") -> (clean.dropLast(1).toDoubleOrNull()?.times(1_000_000))?.toInt()
            clean.endsWith("K") -> (clean.dropLast(1).toDoubleOrNull()?.times(1_000))?.toInt()
            else -> clean.toIntOrNull()
        }
    }
}

@SuppressLint("SetJavaScriptEnabled")
@Composable
fun Rule34KeySheet(onDismiss: () -> Unit) {
    val store = UserStore.shared
    val current by store.data.collectAsState()
    var userIdInput by remember { mutableStateOf(if (current.r34Credentials.hasCustomCredentials) current.r34Credentials.effectiveUserId else "") }
    var apiKeyInput by remember { mutableStateOf(if (current.r34Credentials.hasCustomCredentials) current.r34Credentials.effectiveApiKey else "") }
    var showAccountWebView by remember { mutableStateOf(false) }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .liquidGlassBackground(tinted = current.settings.tintedGlass)
            .statusBarsPadding()
            .navigationBarsPadding()
            .padding(20.dp)
    ) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .verticalScroll(rememberScrollState()),
            verticalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Default.Key, contentDescription = null, tint = Color(0xFFABE6A3))
                Spacer(Modifier.width(8.dp))
                Text("Rule34.xxx DAPI Key", color = Color.White, fontSize = 20.sp, fontWeight = FontWeight.Bold)
                Spacer(Modifier.weight(1f))
                IconButton(onClick = onDismiss) {
                    Icon(Icons.Default.Close, contentDescription = "Close", tint = Color.White)
                }
            }

            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier
                    .fillMaxWidth()
                    .liquidGlassCard(cornerRadius = 14.dp, tinted = current.settings.tintedGlass)
                    .padding(12.dp)
            ) {
                Icon(Icons.Default.CheckCircle, contentDescription = null, tint = Color(0xFF8BE280), modifier = Modifier.size(20.dp))
                Spacer(Modifier.width(10.dp))
                Column {
                    Text(
                        if (current.r34Credentials.hasCustomCredentials) "Custom API Key Active" else "Built-in Default API Active",
                        color = Color.White,
                        fontWeight = FontWeight.Bold,
                        fontSize = 13.5.sp
                    )
                    Text(
                        if (current.r34Credentials.hasCustomCredentials) "Using your personal rule34.xxx DAPI credentials."
                        else "Rule34.xxx works out of the box. Override below only if you want your own key.",
                        color = Theme.textSecondary,
                        fontSize = 12.sp
                    )
                }
            }

            Button(
                onClick = { showAccountWebView = !showAccountWebView },
                colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF478042))
            ) {
                Text(if (showAccountWebView) "Hide Rule34 Web Login" else "Open Rule34 Account Page", color = Color.White)
            }

            if (showAccountWebView) {
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(340.dp)
                        .liquidGlassCard(cornerRadius = 16.dp)
                ) {
                    AndroidView(
                        factory = { ctx ->
                            WebView(ctx).apply {
                                settings.javaScriptEnabled = true
                                settings.domStorageEnabled = true
                                settings.userAgentString = Config.userAgent
                                CookieManager.getInstance().setAcceptCookie(true)
                                webViewClient = object : WebViewClient() {
                                    override fun onPageFinished(view: WebView?, url: String?) {
                                        view?.evaluateJavascript(
                                            "(function(){var t=document.body.innerText||'';var u=t.match(/user_id=(\\d+)/);var k=t.match(/api_key=([a-f0-9]+)/i);return JSON.stringify({u:u?u[1]:'',k:k?k[1]:''});})();"
                                        ) { res ->
                                            try {
                                                val clean = res.trim('"').replace("\\\"", "\"")
                                                val obj = JSONObject(clean)
                                                val u = obj.optString("u")
                                                val k = obj.optString("k")
                                                if (u.isNotEmpty() && k.isNotEmpty()) {
                                                    userIdInput = u
                                                    apiKeyInput = k
                                                }
                                            } catch (_: Throwable) {}
                                        }
                                    }
                                }
                                loadUrl("https://rule34.xxx/index.php?page=account&s=options")
                            }
                        },
                        modifier = Modifier.fillMaxSize()
                    )
                }
            }

            OutlinedTextField(
                value = userIdInput,
                onValueChange = { userIdInput = it },
                label = { Text("Custom User ID") },
                singleLine = true,
                modifier = Modifier.fillMaxWidth()
            )
            OutlinedTextField(
                value = apiKeyInput,
                onValueChange = { apiKeyInput = it },
                label = { Text("Custom API Key") },
                singleLine = true,
                visualTransformation = PasswordVisualTransformation(),
                modifier = Modifier.fillMaxWidth()
            )

            Row(horizontalArrangement = Arrangement.spacedBy(10.dp), modifier = Modifier.fillMaxWidth()) {
                Button(
                    onClick = {
                        val u = userIdInput.trim()
                        val k = apiKeyInput.trim()
                        store.updateR34Credentials(
                            Rule34Credentials(
                                userId = u,
                                apiKey = k,
                                customUserId = u,
                                useCustomCredentials = u.isNotEmpty() && k.isNotEmpty()
                            )
                        )
                        onDismiss()
                    },
                    modifier = Modifier.weight(1f),
                    colors = ButtonDefaults.buttonColors(containerColor = Theme.accent)
                ) {
                    Text("Save Custom Key", fontWeight = FontWeight.Bold)
                }
                if (current.r34Credentials.hasCustomCredentials) {
                    OutlinedButton(
                        onClick = {
                            store.updateR34Credentials(Rule34Credentials())
                            onDismiss()
                        }
                    ) {
                        Text("Use Default", color = Color.White)
                    }
                }
            }
        }
    }
}
