package com.bella.tinytiny

import android.annotation.SuppressLint
import android.webkit.CookieManager
import android.webkit.WebResourceRequest
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Key
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONArray
import org.json.JSONObject
import java.net.URLEncoder
import java.util.concurrent.ConcurrentHashMap

@Serializable
data class PixivSession(
    val phpSessId: String = "",
    val fanboxSessId: String = "",
    val userId: String = "",
    val screenName: String = "",
    val mixIntoForYou: Boolean = true
) {
    val isConnected: Boolean get() = phpSessId.isNotEmpty() || fanboxSessId.isNotEmpty()

    val effectiveUserId: String
        get() = userId.ifEmpty {
            if (phpSessId.contains("_")) phpSessId.substringBefore("_") else ""
        }

    val displayLabel: String
        get() = when {
            screenName.isNotEmpty() -> screenName
            effectiveUserId.isNotEmpty() -> "ID $effectiveUserId"
            fanboxSessId.isNotEmpty() -> "FANBOX Connected"
            else -> "Connected"
        }
}

enum class PixivSubTab(val key: String, val label: String) {
    FOR_YOU("recommended", "For You"),
    FOLLOWING("following", "Following"),
    RANKING("ranking", "Ranking"),
    FANBOX("fanbox", "FANBOX"),
    BOOKMARKS("bookmarks", "Bookmarks"),
    UGOIRA("ugoira", "Ugoira")
}

object PixivAPI {
    private const val PIXIV_UA =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    private val client = FapFeedApplication.sharedHttpClient
    private val userAllIdsCache = ConcurrentHashMap<String, Pair<Long, List<String>>>()
    private val jpCharRegex = Regex("[\\u3040-\\u30ff\\u4e00-\\u9faf]")
    private val asciiTagRegex = Regex("^[a-zA-Z0-9_\\- ]+$")
    private val nonSlugRegex = Regex("[^a-z0-9_]+")
    private val splitSpaceRegex = Regex("\\s+")

    private val EN_TO_JP_TAGS: Map<String, String> = mapOf(
        "milf" to "熟女",
        "mature" to "人妻",
        "housewife" to "人妻",
        "mom" to "母親",
        "big_breasts" to "巨乳",
        "boobs" to "巨乳",
        "tits" to "巨乳",
        "huge_breasts" to "爆乳",
        "busty" to "巨乳",
        "paizuri" to "パイズリ",
        "titfuck" to "パイズリ",
        "ass" to "お尻",
        "big_ass" to "巨尻",
        "booty" to "巨尻",
        "thick" to "むちむち",
        "thighs" to "太もも",
        "curvy" to "むちむち",
        "bbw" to "ぽっちゃり",
        "petite" to "貧乳",
        "flat_chest" to "貧乳",
        "futanari" to "ふたなり",
        "futa" to "ふたなり",
        "femboy" to "男の娘",
        "trap" to "男の娘",
        "trans" to "ニューハーフ",
        "yuri" to "百合",
        "lesbian" to "百合",
        "anal" to "アナル",
        "blowjob" to "フェラ",
        "oral" to "フェラ",
        "deepthroat" to "イラマチオ",
        "handjob" to "手コキ",
        "footjob" to "足コキ",
        "feet" to "足裏",
        "creampie" to "中出し",
        "cum" to "精液",
        "bukkake" to "ぶっかけ",
        "facial" to "顔射",
        "ahegao" to "アヘ顔",
        "orgasm" to "絶頂",
        "masturbation" to "オナニー",
        "solo" to "ソロ",
        "threesome" to "3P",
        "group" to "乱交",
        "gangbang" to "輪姦",
        "harem" to "ハーレム",
        "bondage" to "拘束",
        "bdsm" to "SM",
        "tentacles" to "触手",
        "monster" to "モンスター",
        "elf" to "エルフ",
        "catgirl" to "猫耳",
        "neko" to "猫耳",
        "bunny_girl" to "バニーガール",
        "maid" to "メイド",
        "nurse" to "ナース",
        "teacher" to "女教師",
        "office_lady" to "OL",
        "swimsuit" to "水着",
        "bikini" to "ビキニ",
        "lingerie" to "下着",
        "stockings" to "ストッキング",
        "pantyhose" to "タイツ",
        "cosplay" to "コスプレ",
        "schoolgirl" to "制服",
        "uniform" to "制服",
        "gym" to "ブルマ",
        "latex" to "ラテックス",
        "pov" to "主観",
        "doggy" to "後背位",
        "cowgirl" to "騎乗位",
        "missionary" to "正常位",
        "pregnant" to "妊婦",
        "lactation" to "母乳",
        "hypnosis" to "催眠",
        "mind_break" to "堕ち",
        "netorare" to "NTR",
        "ntr" to "NTR",
        "cheating" to "浮気",
        "public" to "露出",
        "outdoor" to "野外",
        "beach" to "ビーチ",
        "bath" to "お風呂",
        "onsen" to "温泉",
        "blonde" to "金髪",
        "redhead" to "赤髪",
        "brunette" to "黒髪",
        "silver_hair" to "銀髪",
        "pink_hair" to "ピンク髪",
        "dark_skin" to "褐色",
        "tan" to "日焼け",
        "gyaru" to "ギャル",
        "goth" to "ゴスロリ",
        "demon" to "悪魔",
        "succubus" to "サキュバス",
        "angel" to "天使",
        "vampire" to "吸血鬼",
        "witch" to "魔女",
        "genshin" to "原神",
        "pokemon" to "ポケモン",
        "zelda" to "ゼルダの伝説",
        "overwatch" to "オーバーウォッチ",
        "naruto" to "NARUTO",
        "one_piece" to "ワンピース",
        "bleach" to "BLEACH",
        "blue_archive" to "ブルーアーカイブ",
        "azur_lane" to "アズールレーン",
        "fate" to "FGO",
        "nikke" to "NIKKE",
        "honkai" to "崩壊スターレイル",
        "hololive" to "ホロライブ",
        "vtuber" to "バーチャルYouTuber",
        "hentai" to "R-18",
        "nsfw" to "R-18",
        "ecchi" to "エッチ",
        "uncensored" to "無修正",
        "gif" to "うごイラ",
        "animated" to "うごイラ",
        "gay" to "ゲイ",
        "yaoi" to "BL",
        "bara" to "ゲイ",
        "dick" to "ちんこ",
        "cock" to "ちんこ"
    )

    private val JP_TO_EN_TAGS: Map<String, String> = buildMap {
        for ((en, jp) in EN_TO_JP_TAGS) {
            if (!containsKey(jp)) put(jp, en)
        }
        putAll(
            mapOf(
                "R-18" to "nsfw",
                "R-18G" to "guro",
                "AI生成" to "ai_generated",
                "AIイラスト" to "ai_generated",
                "StableDiffusion" to "ai_generated",
                "NovelAI" to "ai_generated",
                "うごイラ" to "animated",
                "漫画" to "comic",
                "マンガ" to "comic",
                "女の子" to "female",
                "美少女" to "female",
                "男の子" to "male",
                "ホモ" to "gay",
                "腐向け" to "gay",
                "男のみ" to "solo_male",
                "ちんぽ" to "dick",
                "ペニス" to "dick",
                "爆乳" to "big_breasts",
                "超乳" to "big_breasts",
                "巨尻" to "big_ass",
                "美脚" to "legs",
                "黒タイツ" to "pantyhose",
                "白タイツ" to "pantyhose",
                "ニーソ" to "stockings",
                "エロ" to "nsfw",
                "セックス" to "sex",
                "騎乗位" to "cowgirl",
                "後背位" to "doggy",
                "正常位" to "missionary",
                "ふたなり" to "futanari"
            )
        )
    }

    private data class NormalizedPixivItem(
        val gif: Gif,
        val tags: List<String>,
        val aiType: Int,
        val isUgoira: Boolean
    )

    private data class NormalizedFanboxItem(
        val gif: Gif,
        val isRestricted: Boolean
    )

    private data class FanboxCursorResult(
        val ok: Boolean,
        val rawItems: List<JSONObject>,
        val body: JSONObject?
    )

    private fun aiFilterParam(): String = when (UserStore.shared.data.value.r34AiFilterMode) {
        "hide" -> "no_ai"
        "only" -> "only_ai"
        else -> "all"
    }

    private fun urlEncode(value: String): String =
        URLEncoder.encode(value, "UTF-8").replace("+", "%20")

    private fun JSONObject.optNonNullString(key: String): String {
        if (isNull(key)) return ""
        return optString(key, "").trim()
    }

    private fun pixivHeaders(phpSessId: String): Map<String, String> = buildMap {
        put("User-Agent", PIXIV_UA)
        put("Referer", "https://www.pixiv.net/")
        put("Accept", "application/json")
        put("Accept-Language", "en-US,en;q=0.9,ja;q=0.8")
        if (phpSessId.isNotEmpty()) put("Cookie", "PHPSESSID=$phpSessId")
    }

    private fun fanboxHeaders(fanboxSessId: String): Map<String, String> = buildMap {
        put("User-Agent", PIXIV_UA)
        put("Origin", "https://www.fanbox.cc")
        put("Referer", "https://www.fanbox.cc/")
        put("Accept", "application/json, text/plain, */*")
        if (fanboxSessId.isNotEmpty()) put("Cookie", "FANBOXSESSID=$fanboxSessId")
    }

    private fun fetchJson(url: String, headers: Map<String, String>): JSONObject? {
        val builder = Request.Builder().url(url).get()
        for ((k, v) in headers) builder.header(k, v)
        return try {
            client.newCall(builder.build()).execute().use { resp ->
                if (!resp.isSuccessful) return null
                val raw = resp.body?.string() ?: return null
                JSONObject(raw).takeUnless { it.optBoolean("error") }
            }
        } catch (_: Throwable) {
            null
        }
    }

    private fun translateQueryEnToJp(rawQuery: String): String {
        val clean = rawQuery.trim()
        if (clean.isEmpty()) return ""
        if (jpCharRegex.containsMatchIn(clean)) return clean
        val tokens = clean.lowercase()
            .replace(",", " ")
            .replace("+", " ")
            .split(splitSpaceRegex)
            .filter { it.isNotEmpty() }
        return tokens.joinToString(" ") { tok ->
            if (tok.startsWith("-")) {
                val inner = tok.substring(1).replace('-', '_')
                val jp = EN_TO_JP_TAGS[inner]
                if (jp != null) "-$jp" else tok
            } else {
                val key = tok.replace('-', '_')
                EN_TO_JP_TAGS[key] ?: tok
            }
        }
    }

    private fun normalizePixivTagsToEn(rawTags: List<String>, tagTranslations: JSONObject?): MutableList<String> {
        val out = LinkedHashSet<String>()
        for (raw in rawTags) {
            val s = raw.trim()
            if (s.isEmpty()) continue
            val mapped = JP_TO_EN_TAGS[s]
            if (mapped != null) {
                out.add(mapped)
            } else {
                val enTrans = tagTranslations?.optJSONObject(s)?.optNonNullString("en") ?: ""
                if (enTrans.isNotEmpty()) {
                    val en = enTrans.lowercase().replace(nonSlugRegex, "_").trim('_')
                    if (en.isNotEmpty()) out.add(en)
                } else if (asciiTagRegex.matches(s)) {
                    val clean = s.lowercase().replace(nonSlugRegex, "_").trim('_')
                    if (clean.isNotEmpty()) out.add(clean)
                }
            }
        }
        return out.toMutableList()
    }

    private fun normalizePixivIllust(
        item: JSONObject?,
        tagTranslations: JSONObject? = null
    ): NormalizedPixivItem? {
        if (item == null) return null
        val id = item.optNonNullString("id")
            .ifEmpty { item.optNonNullString("illustId") }
            .ifEmpty { item.optNonNullString("illust_id") }
        if (id.isEmpty()) return null

        val illustType = when {
            item.has("illustType") && !item.isNull("illustType") -> item.optInt("illustType", 0)
            item.has("illust_type") && !item.isNull("illust_type") -> item.optInt("illust_type", 0)
            else -> 0
        }
        val isUgoira = illustType == 2
        val aiType = when {
            item.has("aiType") && !item.isNull("aiType") -> item.optInt("aiType", 0)
            item.has("ai_type") && !item.isNull("ai_type") -> item.optInt("ai_type", 0)
            else -> 0
        }

        val urlsObj = item.optJSONObject("urls")
        val imageUrlsObj = item.optJSONObject("image_urls")
        val rawThumb = item.optNonNullString("url")
            .ifEmpty { urlsObj?.optNonNullString("regular") ?: "" }
            .ifEmpty { urlsObj?.optNonNullString("small") ?: "" }
            .ifEmpty { urlsObj?.optNonNullString("thumb") ?: "" }
            .ifEmpty { imageUrlsObj?.optNonNullString("large") ?: "" }
            .ifEmpty { imageUrlsObj?.optNonNullString("medium") ?: "" }

        var highRes = (urlsObj?.optNonNullString("original") ?: "")
            .ifEmpty { urlsObj?.optNonNullString("regular") ?: "" }
            .ifEmpty { rawThumb }
        if (!highRes.contains("/custom-thumb/")) {
            highRes = highRes.replace("/c/240x480/", "/")
        if (highRes.contains("/c/250x250_80_a2/")) {
            highRes = highRes.replace("/c/250x250_80_a2/", "/")
        }
        if (highRes.contains("/c/360x360_70/")) {
            highRes = highRes.replace("/c/360x360_70/", "/")
        }
        if (highRes.contains("_square1200.")) {
            highRes = highRes.replace("_square1200.", "_master1200.")
        }

        }
        val bestImg = highRes.ifEmpty { rawThumb }
        if (bestImg.isEmpty()) return null
        val thumbUrl = rawThumb.ifEmpty { bestImg }

        val rawTagStrings = mutableListOf<String>()
        val tagsArr = item.optJSONArray("tags")
        if (tagsArr != null) {
            for (i in 0 until tagsArr.length()) {
                val entry = tagsArr.opt(i)
                when (entry) {
                    is String -> if (entry.isNotBlank()) rawTagStrings.add(entry.trim())
                    is JSONObject -> {
                        val t = entry.optNonNullString("tag")
                        if (t.isNotEmpty()) rawTagStrings.add(t)
                    }
                }
            }
        }
        val tags = normalizePixivTagsToEn(rawTagStrings, tagTranslations)
        if (aiType == 2 && "ai_generated" !in tags) tags.add("ai_generated")
        if (isUgoira && "animated" !in tags) tags.add("animated")
        if ("pixiv" !in tags) tags.add("pixiv")

        val author = item.optNonNullString("userName")
            .ifEmpty { item.optNonNullString("user_name") }
            .ifEmpty { "pixiv_artist" }
        val userId = item.optNonNullString("userId")
            .ifEmpty { item.optNonNullString("user_id") }
        val title = item.optNonNullString("title")
        val width = item.optInt("width", 0).takeIf { it > 0 }
        val height = item.optInt("height", 0).takeIf { it > 0 }
        val upvotes = when {
            item.has("bookmarkCount") && !item.isNull("bookmarkCount") -> item.optInt("bookmarkCount", 0)
            item.has("likeCount") && !item.isNull("likeCount") -> item.optInt("likeCount", 0)
            item.has("total_bookmarks") && !item.isNull("total_bookmarks") -> item.optInt("total_bookmarks", 0)
            else -> 0
        }
        val createdUtc = item.optNonNullString("createDate")
            .ifEmpty { item.optNonNullString("updateDate") }
            .ifEmpty { item.optNonNullString("date") }
            .takeIf { it.isNotEmpty() }

        val fullId = "pixiv_$id"
        val artworkUrl = "https://www.pixiv.net/artworks/$id"

        if (tags.isNotEmpty()) {
            MediaMetaRegistry.registerFullTags(fullId, tags.distinct())
        }
        MediaMetaRegistry.register(
            postId = fullId,
            tags = tags.filter { !MediaMetaRegistry.isStopTag(it) }.distinct().take(24),
            creatorName = author,
            creatorId = userId.takeIf { it.isNotEmpty() }
        )
        if (isUgoira) {
            MediaMetaRegistry.registerQualityBadge(fullId, "UGOIRA")
        }

        val animation = if (isUgoira) "${LicenseManager.DEFAULT_SERVER_URL}/v1/pixiv/ugoira?id=$id" else null
        val gif = Gif(
            id = fullId,
            title = title.ifEmpty { "Pixiv" },
            author = author,
            subreddit = "Pixiv",
            upvotes = upvotes,
            width = width,
            height = height,
            mediaType = if (isUgoira) "video" else "image",
            mediaUrl = animation ?: bestImg,
            muxedUrl = null,
            muxedUrlHd = null,
            posterUrl = bestImg,
            thumbnailUrl = thumbUrl,
            sourceUrl = artworkUrl,
            permalink = artworkUrl,
            createdUtc = createdUtc
        )
        return NormalizedPixivItem(gif = gif, tags = tags, aiType = aiType, isUgoira = isUgoira)
    }

    private fun filterPixivItems(
        items: List<NormalizedPixivItem>,
        aiFilter: String,
        blockMale: Boolean
    ): List<NormalizedPixivItem> {
        val seen = HashSet<String>()
        val out = ArrayList<NormalizedPixivItem>(items.size)
        for (it in items) {
            if (!seen.add(it.gif.id)) continue
            if (it.gif.mediaUrl.isNullOrEmpty()) continue
            if (aiFilter == "no_ai" && (it.aiType == 2 || "ai_generated" in it.tags)) continue
            if (aiFilter == "only_ai" && it.aiType != 2 && "ai_generated" !in it.tags) continue
            if (blockMale && ("gay" in it.tags || "solo_male" in it.tags || "yaoi" in it.tags)) continue
            out.add(it)
        }
        return out
    }

    private fun fetchRanking(
        useR18: Boolean,
        page: Int,
        headers: Map<String, String>,
        aiFilter: String,
        blockMale: Boolean
    ): List<Gif>? {
        val mode = if (useR18) "daily_r18" else "daily"
        val url = "https://www.pixiv.net/ranking.php?mode=$mode&content=illust&format=json&p=$page"
        val root = fetchJson(url, headers) ?: return null
        val contents = root.optJSONArray("contents") ?: JSONArray()
        val rawList = ArrayList<NormalizedPixivItem>(contents.length())
        for (i in 0 until contents.length()) {
            val c = contents.optJSONObject(i) ?: continue
            val mapped = JSONObject().apply {
                put("id", c.optNonNullString("illust_id"))
                put("title", c.optNonNullString("title"))
                put("userName", c.optNonNullString("user_name"))
                put("userId", c.optNonNullString("user_id"))
                put("url", c.optNonNullString("url"))
                put("width", c.optInt("width", 0))
                put("height", c.optInt("height", 0))
                put("tags", c.optJSONArray("tags") ?: JSONArray())
                put("pageCount", c.optInt("illust_page_count", 1))
                put("illustType", c.optInt("illust_type", 0))
                val contentType = c.optJSONObject("illust_content_type")
                put("aiType", if (contentType?.optBoolean("ai", false) == true) 2 else 1)
                put("bookmarkCount", c.optInt("rating_count", 0))
                put("createDate", c.optNonNullString("date"))
            }
            normalizePixivIllust(mapped, null)?.let { rawList.add(it) }
        }
        return filterPixivItems(rawList, aiFilter, blockMale).map { it.gif }
    }

    private fun parsePixivArray(
        arr: JSONArray?,
        tagTranslations: JSONObject?,
        aiFilter: String,
        blockMale: Boolean,
        applyFilters: Boolean = true
    ): List<NormalizedPixivItem> {
        if (arr == null) return emptyList()
        val rawList = ArrayList<NormalizedPixivItem>(arr.length())
        for (i in 0 until arr.length()) {
            normalizePixivIllust(arr.optJSONObject(i), tagTranslations)?.let { rawList.add(it) }
        }
        return if (applyFilters) filterPixivItems(rawList, aiFilter, blockMale) else rawList
    }

    private fun fetchPixivDirect(
        op: String,
        phpSessId: String,
        userId: String,
        page: Int,
        query: String = "",
        targetUserId: String = "",
        order: String = "date_d",
        aiFilter: String = "all",
        blockMale: Boolean = false
    ): GoonedFeedResponse {
        val cleanOp = op.lowercase().trim()
        val cleanPhp = phpSessId.trim()
        val effectiveUid = userId.trim().ifEmpty {
            if (cleanPhp.contains("_")) cleanPhp.substringBefore("_") else ""
        }
        val safePage = maxOf(1, page)
        val r18 = cleanPhp.isNotEmpty()
        val headers = pixivHeaders(cleanPhp)

        return try {
            if (cleanOp == "ranking" || (cleanOp == "recommended" && safePage > 1) || (cleanPhp.isEmpty() && cleanOp !in setOf("search", "user", "ugoira"))) {
                var posts = fetchRanking(r18, safePage, headers, aiFilter, blockMale)
                if ((posts == null || posts.isEmpty()) && r18) {
                    posts = fetchRanking(false, safePage, headers, aiFilter, blockMale)
                }
                if (posts == null) return GoonedFeedResponse()
                return GoonedFeedResponse(
                    posts = posts,
                    after = if (posts.size >= 10) (safePage + 1).toString() else null
                )
            }

            if (cleanOp == "ugoira" || (cleanOp == "recommended" && safePage == 1)) {
                val modeParam = if (r18) "r18" else if (cleanOp == "ugoira") "safe" else "all"
                val url = if (cleanOp == "ugoira") {
                    val enc = urlEncode("うごイラ")
                    "https://www.pixiv.net/ajax/search/artworks/$enc?word=$enc&order=date_d&mode=$modeParam&p=$safePage&s_mode=s_tag&type=ugoira&lang=en"
                } else {
                    "https://www.pixiv.net/ajax/illust/discovery?mode=$modeParam&limit=40&lang=en"
                }
                val root = fetchJson(url, headers)
                var posts: List<Gif> = emptyList()
                if (root != null) {
                    val body = root.optJSONObject("body")
                    val tt = body?.optJSONObject("tagTranslation")
                    val list = if (cleanOp == "ugoira") {
                        body?.optJSONObject("illustManga")?.optJSONArray("data")
                    } else {
                        body?.optJSONObject("thumbnails")?.optJSONArray("illust")
                    }
                    var items = parsePixivArray(list, tt, aiFilter, blockMale)
                    if (cleanOp == "ugoira") items = items.filter { it.isUgoira }
                    posts = items.map { it.gif }
                }
                if (posts.isEmpty() && cleanOp == "recommended") {
                    posts = fetchRanking(r18, safePage, headers, aiFilter, blockMale)
                        ?: fetchRanking(false, safePage, headers, aiFilter, blockMale)
                        ?: emptyList()
                }
                return GoonedFeedResponse(
                    posts = posts,
                    after = if (posts.size >= 8) (safePage + 1).toString() else null
                )
            }

            if (cleanOp == "following") {
                if (cleanPhp.isEmpty()) return GoonedFeedResponse()
                val root = fetchJson(
                    "https://www.pixiv.net/ajax/follow_latest/illust?p=$safePage&mode=r18&lang=en",
                    headers
                ) ?: return GoonedFeedResponse()
                val body = root.optJSONObject("body")
                val tt = body?.optJSONObject("tagTranslation")
                val list = body?.optJSONObject("thumbnails")?.optJSONArray("illust")
                val posts = parsePixivArray(list, tt, aiFilter, blockMale).map { it.gif }
                return GoonedFeedResponse(
                    posts = posts,
                    after = if ((list?.length() ?: 0) >= 10) (safePage + 1).toString() else null
                )
            }

            if (cleanOp == "bookmarks") {
                if (cleanPhp.isEmpty() || effectiveUid.isEmpty()) return GoonedFeedResponse()
                val offset = (safePage - 1) * 32
                val root = fetchJson(
                    "https://www.pixiv.net/ajax/user/${urlEncode(effectiveUid)}/illusts/bookmarks?tag=&offset=$offset&limit=32&rest=show&lang=en",
                    headers
                ) ?: return GoonedFeedResponse()
                val body = root.optJSONObject("body")
                val list = body?.optJSONArray("works")
                val total = body?.optInt("total", 0) ?: 0
                val posts = parsePixivArray(list, null, aiFilter, blockMale, applyFilters = false)
                    .distinctBy { it.gif.id }
                    .map { it.gif }
                val rawLen = list?.length() ?: 0
                return GoonedFeedResponse(
                    posts = posts,
                    after = if (offset + rawLen < total) (safePage + 1).toString() else null
                )
            }

            if (cleanOp == "search") {
                var jpQuery = translateQueryEnToJp(query.ifBlank { "R-18" })
                if (blockMale && !jpQuery.contains("-BL")) jpQuery += " -BL -ゲイ -ホモ"
                if (aiFilter == "no_ai" && !jpQuery.contains("-AI")) jpQuery += " -AI生成"
                val modeParam = if (r18) "r18" else "safe"
                val enc = urlEncode(jpQuery)
                val url = "https://www.pixiv.net/ajax/search/artworks/$enc?word=$enc&order=${urlEncode(order)}&mode=$modeParam&p=$safePage&s_mode=s_tag&type=all&lang=en"
                val root = fetchJson(url, headers) ?: return GoonedFeedResponse()
                val body = root.optJSONObject("body")
                val tt = body?.optJSONObject("tagTranslation")
                val list = body?.optJSONObject("illustManga")?.optJSONArray("data")
                val posts = parsePixivArray(list, tt, aiFilter, blockMale).map { it.gif }
                return GoonedFeedResponse(
                    posts = posts,
                    after = if ((list?.length() ?: 0) >= 10) (safePage + 1).toString() else null
                )
            }

            if (cleanOp == "user") {
                val targetUid = targetUserId.ifEmpty { effectiveUid }.filter { it.isDigit() }
                if (targetUid.isEmpty()) return GoonedFeedResponse()
                val now = System.currentTimeMillis()
                val cached = userAllIdsCache[targetUid]
                val allIds: List<String> = if (cached != null && now - cached.first < 300_000L) {
                    cached.second
                } else {
                    val root = fetchJson(
                        "https://www.pixiv.net/ajax/user/$targetUid/profile/all?lang=en",
                        headers
                    ) ?: return GoonedFeedResponse()
                    val body = root.optJSONObject("body")
                    val ids = ArrayList<String>()
                    body?.optJSONObject("illusts")?.keys()?.forEach { ids.add(it) }
                    body?.optJSONObject("manga")?.keys()?.forEach { ids.add(it) }
                    val sorted = ids.distinct().sortedByDescending { it.toLongOrNull() ?: 0L }
                    if (userAllIdsCache.size > 100) userAllIdsCache.clear()
                    userAllIdsCache[targetUid] = now to sorted
                    sorted
                }

                val pageSize = 24
                val fromIdx = (safePage - 1) * pageSize
                if (fromIdx >= allIds.size) return GoonedFeedResponse(posts = emptyList(), after = null)
                val slice = allIds.subList(fromIdx, minOf(fromIdx + pageSize, allIds.size))
                val qs = slice.joinToString("&") { "ids[]=${urlEncode(it)}" }
                val dr = fetchJson(
                    "https://www.pixiv.net/ajax/user/$targetUid/profile/illusts?$qs&work_category=illustManga&is_first_page=${if (safePage == 1) 1 else 0}&lang=en",
                    headers
                ) ?: return GoonedFeedResponse()
                val works = dr.optJSONObject("body")?.optJSONObject("works") ?: JSONObject()
                val posts = slice.mapNotNull { id ->
                    normalizePixivIllust(works.optJSONObject(id), null)?.gif
                }
                val hasMore = safePage * pageSize < allIds.size
                return GoonedFeedResponse(
                    posts = posts,
                    after = if (hasMore) (safePage + 1).toString() else null
                )
            }

            GoonedFeedResponse()
        } catch (_: Throwable) {
            GoonedFeedResponse()
        }
    }

    private fun extractJsonObjectList(root: JSONObject, vararg keys: String): List<JSONObject> {
        val bodyObj = root.optJSONObject("body")
        var arr: JSONArray? = null
        if (bodyObj != null) {
            for (k in keys) {
                val candidate = bodyObj.optJSONArray(k)
                if (candidate != null) {
                    arr = candidate
                    break
                }
            }
        }
        if (arr == null) {
            arr = root.optJSONArray("body")
        }
        if (arr == null) return emptyList()
        val out = ArrayList<JSONObject>(arr.length())
        for (i in 0 until arr.length()) {
            arr.optJSONObject(i)?.let { out.add(it) }
        }
        return out
    }

    private fun normalizeFanboxPost(p: JSONObject?): NormalizedFanboxItem? {
        if (p == null) return null
        val postId = p.optNonNullString("id")
        if (postId.isEmpty()) return null

        val rawCover = p.optJSONObject("cover")?.optNonNullString("url")
            ?.ifEmpty { p.optNonNullString("coverImageUrl") }
            ?: p.optNonNullString("coverImageUrl")
        val isRestricted = p.optBoolean("isRestricted", false)
        if (isRestricted && rawCover.isEmpty()) return null

        val bodyObj = p.optJSONObject("body")
        var videoUrl: String? = null
        val images = mutableListOf<String>()

        val filesArr = bodyObj?.optJSONArray("files")
        if (filesArr != null) {
            for (i in 0 until filesArr.length()) {
                val f = filesArr.optJSONObject(i) ?: continue
                val ext = f.optNonNullString("extension").lowercase()
                val fUrl = f.optNonNullString("url")
                if (ext in setOf("mp4", "mov", "webm") && fUrl.isNotEmpty() && videoUrl == null) {
                    videoUrl = fUrl
                }
            }
        }
        val imagesArr = bodyObj?.optJSONArray("images")
        if (imagesArr != null) {
            for (i in 0 until imagesArr.length()) {
                val img = imagesArr.optJSONObject(i) ?: continue
                val u = img.optNonNullString("originalUrl")
                    .ifEmpty { img.optNonNullString("thumbnailUrl") }
                if (u.isNotEmpty()) images.add(u)
            }
        }
        val imageMap = bodyObj?.optJSONObject("imageMap")
        if (imageMap != null) {
            val keys = imageMap.keys()
            while (keys.hasNext()) {
                val img = imageMap.optJSONObject(keys.next()) ?: continue
                val u = img.optNonNullString("originalUrl")
                    .ifEmpty { img.optNonNullString("thumbnailUrl") }
                if (u.isNotEmpty()) images.add(u)
            }
        }

        val cover = rawCover.ifEmpty { images.firstOrNull() ?: "" }
        val primaryMedia = videoUrl ?: images.firstOrNull() ?: cover
        if (primaryMedia.isEmpty()) return null

        val rawTagStrings = mutableListOf<String>()
        val tagsArr = p.optJSONArray("tags")
        if (tagsArr != null) {
            for (i in 0 until tagsArr.length()) {
                val t = tagsArr.optString(i, "").trim()
                if (t.isNotEmpty()) rawTagStrings.add(t)
            }
        }
        val tags = normalizePixivTagsToEn(rawTagStrings, null)
        if ("fanbox" !in tags) tags.add("fanbox")

        val userObj = p.optJSONObject("user")
        val cid = p.optNonNullString("creatorId")
            .ifEmpty { userObj?.optNonNullString("userId") ?: "" }
            .ifEmpty { "fanbox_creator" }
        val author = (userObj?.optNonNullString("name") ?: "").ifEmpty { cid }
        val title = p.optNonNullString("title")
        val upvotes = p.optInt("likeCount", 0)
        val createdUtc = p.optNonNullString("publishedDatetime").takeIf { it.isNotEmpty() }

        val fullId = "fanbox_$postId"
        val postUrl = "https://$cid.fanbox.cc/posts/$postId"
        val isVideo = videoUrl != null
        val poster = cover.ifEmpty { primaryMedia }

        val albumItems = images.take(20).mapIndexed { idx, u ->
            val itemIsVid = Gif.isPlayableVideoURLString(u) || (isVideo && (images.size == 1 || u == primaryMedia))
            AlbumMediaItem(
                id = "${fullId}_$idx",
                url = u,
                posterUrl = if (itemIsVid) poster else u,
                isVideo = itemIsVid
            )
        }

        if (tags.isNotEmpty()) {
            MediaMetaRegistry.registerFullTags(fullId, tags.distinct())
        }
        MediaMetaRegistry.register(
            postId = fullId,
            tags = tags.filter { !MediaMetaRegistry.isStopTag(it) }.distinct().take(24),
            creatorName = author,
            creatorId = cid.takeIf { it.isNotEmpty() },
            extraVideoURLs = if (isVideo) listOf(primaryMedia) else emptyList(),
            albumItems = if (albumItems.size > 1) albumItems else emptyList()
        )
        MediaMetaRegistry.registerQualityBadge(fullId, "FANBOX")

        val gif = Gif(
            id = fullId,
            title = title.ifEmpty { "FANBOX" },
            author = author,
            subreddit = "FANBOX",
            upvotes = upvotes,
            mediaType = if (isVideo) "video" else "image",
            mediaUrl = primaryMedia,
            muxedUrl = if (isVideo) primaryMedia else null,
            muxedUrlHd = if (isVideo) primaryMedia else null,
            posterUrl = poster,
            thumbnailUrl = poster,
            sourceUrl = postUrl,
            permalink = postUrl,
            createdUtc = createdUtc
        )
        return NormalizedFanboxItem(gif = gif, isRestricted = isRestricted)
    }

    private suspend fun fetchFanboxFromVPS(
        op: String,
        creatorId: String,
        page: Int
    ): GoonedFeedResponse? {
        return try {
            val payload = JSONObject().apply {
                put("op", op)
                put("page", maxOf(1, page))
                if (creatorId.isNotEmpty()) put("creatorId", creatorId)
                put("blockMale", SmartTasteEngine.shared.hasMaleOrDickSuppression)
                put("aiFilter", aiFilterParam())
            }
            val req = Request.Builder()
                .url("${LicenseManager.DEFAULT_SERVER_URL}/v1/feed/fanbox")
                .post(payload.toString().toRequestBody("application/json; charset=utf-8".toMediaType()))
                .header("Accept", "application/json")
                .build()
            FapFeedApplication.sharedHttpClient.newCall(req).execute().use { resp ->
                if (!resp.isSuccessful) return null
                val bodyStr = resp.body?.string().orEmpty()
                val j = JSONObject(bodyStr)
                val arr = j.optJSONArray("posts") ?: return null
                if (arr.length() == 0) return null
                val out = ArrayList<Gif>(arr.length())
                for (i in 0 until arr.length()) {
                    val p = arr.optJSONObject(i) ?: continue
                    val id = p.optNonNullString("id")
                    val mediaUrl = p.optNonNullString("mediaUrl")
                    if (id.isEmpty() || mediaUrl.isEmpty()) continue
                    val isVid = p.optNonNullString("mediaType") == "video"
                    val poster = p.optNonNullString("posterUrl").ifEmpty { mediaUrl }
                    val cid = p.optNonNullString("creatorId")
                    val author = p.optNonNullString("author").ifEmpty { cid.ifEmpty { "FANBOX" } }
                    val albumArr = p.optJSONArray("albumUrls")
                    val albumItems = ArrayList<AlbumMediaItem>()
                    if (albumArr != null) {
                        for (k in 0 until albumArr.length()) {
                            val u = albumArr.optString(k).trim()
                            if (u.startsWith("http")) {
                                albumItems.add(AlbumMediaItem(id = "${id}_$k", url = u, isVideo = false, posterUrl = u))
                            }
                        }
                    }
                    val tagsArr = p.optJSONArray("tags")
                    val extractedTags = ArrayList<String>()
                    if (tagsArr != null) {
                        for (tIdx in 0 until tagsArr.length()) {
                            val tg = tagsArr.optString(tIdx).trim().lowercase()
                            if (tg.isNotEmpty() && tg !in extractedTags) extractedTags.add(tg)
                        }
                    }
                    if (extractedTags.isEmpty()) extractedTags.addAll(listOf("fanbox", "r18", "nsfw"))
                    MediaMetaRegistry.registerFullTags(id, extractedTags)
                    MediaMetaRegistry.register(
                        postId = id,
                        tags = extractedTags.filter { !MediaMetaRegistry.isStopTag(it) }.take(24),
                        creatorName = author,
                        creatorId = cid.takeIf { it.isNotEmpty() },
                        extraVideoURLs = if (isVid) listOf(mediaUrl) else emptyList(),
                        albumItems = if (albumItems.size > 1) albumItems else emptyList()
                    )
                    MediaMetaRegistry.registerQualityBadge(id, "FANBOX")
                    out.add(
                        Gif(
                            id = id,
                            title = p.optNonNullString("title").ifEmpty { "FANBOX R-18" },
                            author = author,
                            subreddit = "FANBOX",
                            upvotes = p.optInt("upvotes", 0),
                            mediaType = if (isVid) "video" else "image",
                            mediaUrl = mediaUrl,
                            muxedUrl = if (isVid) mediaUrl else null,
                            muxedUrlHd = if (isVid) mediaUrl else null,
                            posterUrl = poster,
                            thumbnailUrl = poster,
                            sourceUrl = p.optNonNullString("sourceUrl").takeIf { it.isNotEmpty() },
                            permalink = p.optNonNullString("permalink").takeIf { it.isNotEmpty() },
                            createdUtc = p.optNonNullString("createdUtc").takeIf { it.isNotEmpty() }
                        )
                    )
                }
                if (out.isEmpty()) return null
                val next = j.optNonNullString("nextCursor").ifEmpty { j.optNonNullString("nextPage") }.takeIf { it.isNotEmpty() }
                GoonedFeedResponse(posts = out, after = next)
            }
        } catch (_: Throwable) {
            null
        }
    }

    private suspend fun fetchFanboxDiscover(
        page: Int,
        headers: Map<String, String>
    ): GoonedFeedResponse {
        val safePage = maxOf(1, page)
        fetchFanboxFromVPS("discover", "", safePage)?.let { return it }

        val root = fetchJson("https://api.fanbox.cc/creator.listRecommended", headers)
            ?: return GoonedFeedResponse()
        val creators = extractJsonObjectList(root, "creators")
            .sortedByDescending { if (it.optBoolean("hasAdultContent", false)) 1 else 0 }
        if (creators.isEmpty()) return GoonedFeedResponse()

        val sliceStart = ((safePage - 1) * 6).coerceAtMost(creators.size)
        val sliceEnd = minOf(sliceStart + 6, creators.size)
        val chosen = creators.subList(sliceStart, sliceEnd)
            .mapNotNull { it.optNonNullString("creatorId").takeIf { cid -> cid.isNotEmpty() } }

        val nestedPosts = coroutineScope {
            chosen.map { cid ->
                async(Dispatchers.IO) {
                    val pr = fetchJson(
                        "https://api.fanbox.cc/post.listCreator?creatorId=${urlEncode(cid)}&limit=8",
                        headers
                    ) ?: return@async emptyList<Gif>()
                    val items = extractJsonObjectList(pr, "posts", "items")
                    items.mapNotNull { normalizeFanboxPost(it)?.gif }
                }
            }.awaitAll()
        }

        val allPosts = nestedPosts.flatten().distinctBy { it.id }
        val nextCursor = if (creators.size > sliceStart + 6) (safePage + 1).toString() else null
        return GoonedFeedResponse(posts = allPosts, after = nextCursor)
    }

    private fun fetchFanboxCursorEndpoint(
        endpointPath: String,
        creatorId: String,
        maxPublishedDatetime: String,
        maxId: String,
        headers: Map<String, String>
    ): FanboxCursorResult {
        val params = mutableListOf("limit=20")
        if (creatorId.isNotEmpty()) params.add("creatorId=${urlEncode(creatorId)}")
        if (maxPublishedDatetime.isNotEmpty()) params.add("maxPublishedDatetime=${urlEncode(maxPublishedDatetime)}")
        if (maxId.isNotEmpty()) params.add("maxId=${urlEncode(maxId)}")
        val url = "https://api.fanbox.cc/$endpointPath?${params.joinToString("&")}"
        val root = fetchJson(url, headers) ?: return FanboxCursorResult(false, emptyList(), null)
        val items = extractJsonObjectList(root, "posts", "items")
        return FanboxCursorResult(true, items, root.optJSONObject("body"))
    }

    private fun fanboxDetails(item: JSONObject, headers: Map<String, String>): JSONObject {
        val id = item.optNonNullString("id")
        if (id.isEmpty() || item.optJSONObject("body") != null || item.optBoolean("isRestricted")) return item
        val detail = fetchJson("https://api.fanbox.cc/post.info?postId=$id", headers)
        return detail?.optJSONObject("body") ?: item
    }

    private suspend fun fetchFanboxDirect(
        op: String,
        creatorId: String,
        after: String?,
        fanboxSessId: String
    ): GoonedFeedResponse {
        val cleanOp = op.lowercase().trim()
        val cleanSess = fanboxSessId.trim()
        val cleanCreator = creatorId.removePrefix("@").trim()
        var maxPublishedDatetime = ""
        var maxId = ""
        var page = 1
        if (!after.isNullOrBlank()) {
            if (after.contains("|")) {
                val parts = after.split("|", limit = 2)
                maxPublishedDatetime = parts[0].trim()
                maxId = parts[1].trim()
            } else {
                page = maxOf(1, after.toIntOrNull() ?: 1)
            }
        }
        val headers = fanboxHeaders(cleanSess)

        return try {
            // Route main FANBOX tab directly to our pre-curated Strictly-NSFW VPS pool (bypassing SFW public post.listHome teasers)
            if (cleanOp != "creator") {
                return fetchFanboxDiscover(page, headers)
            }

            var res: FanboxCursorResult
            if (page > 1) return fetchFanboxDiscover(page, headers)
            if (cleanOp == "supporting" || cleanOp == "following") {
                val primary = if (cleanOp == "supporting") "post.listSupporting" else "post.listHome"
                val secondary = if (cleanOp == "supporting") "post.listHome" else "post.listSupporting"
                res = fetchFanboxCursorEndpoint(primary, "", maxPublishedDatetime, maxId, headers)
                if (!res.ok || res.rawItems.isEmpty()) {
                    val alt = fetchFanboxCursorEndpoint(secondary, "", maxPublishedDatetime, maxId, headers)
                    if (alt.ok && alt.rawItems.isNotEmpty()) res = alt
                }
            } else if (cleanOp == "creator") {
                if (cleanCreator.isEmpty()) return GoonedFeedResponse()
                val strippedNumeric = cleanCreator.removePrefix("creator_").removePrefix("artist_")
                if (strippedNumeric.all { it.isDigit() } && strippedNumeric.isNotEmpty()) {
                    fetchFanboxFromVPS("creator", strippedNumeric, page)?.let { return it }
                }
                res = fetchFanboxCursorEndpoint("post.listCreator", cleanCreator, maxPublishedDatetime, maxId, headers)
                if (!res.ok || res.rawItems.isEmpty()) {
                    fetchFanboxFromVPS("creator", cleanCreator, page)?.let { return it }
                }
            } else {
                return fetchFanboxDiscover(page, headers)
            }

            if (!res.ok) {
                if (maxId.isNotEmpty()) return GoonedFeedResponse()
                if (cleanOp == "following" || cleanOp == "supporting") {
                    return fetchFanboxDiscover(page, headers)
                }
                return GoonedFeedResponse()
            }

            val details = coroutineScope {
                res.rawItems.chunked(4).flatMap { batch ->
                    batch.map { item -> async(Dispatchers.IO) { fanboxDetails(item, headers) } }.awaitAll()
                }
            }
            val posts = details
                .mapNotNull { normalizeFanboxPost(it) }
                .filter { cleanOp == "creator" || !it.isRestricted }
                .map { it.gif }
                .distinctBy { it.id }

            if (posts.isEmpty() && maxId.isEmpty() && (cleanOp == "following" || cleanOp == "supporting")) {
                return fetchFanboxDiscover(page, headers)
            }

            var nextCursor: String? = null
            val nextUrl = res.body?.optNonNullString("nextUrl") ?: ""
            if (nextUrl.isNotEmpty()) {
                runCatching {
                    val uri = android.net.Uri.parse(nextUrl)
                    val mp = uri.getQueryParameter("maxPublishedDatetime").orEmpty()
                    val mi = uri.getQueryParameter("maxId").orEmpty()
                    if (mp.isNotEmpty() && mi.isNotEmpty()) nextCursor = "$mp|$mi"
                }
            } else if (res.rawItems.size >= 15) {
                val last = res.rawItems.last()
                val pub = last.optNonNullString("publishedDatetime")
                val lid = last.optNonNullString("id")
                if (pub.isNotEmpty() && lid.isNotEmpty()) nextCursor = "$pub|$lid"
            }

            GoonedFeedResponse(posts = posts, after = nextCursor?.takeUnless { it == after })
        } catch (_: Throwable) {
            GoonedFeedResponse()
        }
    }

    suspend fun fetchSubTab(
        subTab: PixivSubTab,
        query: String = "",
        after: String? = null
    ): GoonedFeedResponse = withContext(Dispatchers.IO) {
        val sess = UserStore.shared.data.value.pixivSession
        if (subTab == PixivSubTab.FANBOX) {
            val op = if (sess.fanboxSessId.isNotEmpty()) "supporting" else "discover"
            return@withContext fetchFanboxDirect(
                op = op,
                creatorId = "",
                after = after,
                fanboxSessId = sess.fanboxSessId
            )
        }

        val page = maxOf(1, after?.toIntOrNull() ?: 1)
        fetchPixivDirect(
            op = if (query.isBlank()) subTab.key else "search",
            phpSessId = sess.phpSessId,
            userId = sess.effectiveUserId,
            page = page,
            query = query.trim(),
            aiFilter = aiFilterParam(),
            blockMale = SmartTasteEngine.shared.hasMaleOrDickSuppression
        )
    }

    suspend fun search(query: String, after: String? = null): GoonedFeedResponse = withContext(Dispatchers.IO) {
        val sess = UserStore.shared.data.value.pixivSession
        val page = maxOf(1, after?.toIntOrNull() ?: 1)
        fetchPixivDirect(
            op = "search",
            phpSessId = sess.phpSessId,
            userId = sess.effectiveUserId,
            page = page,
            query = query.trim(),
            order = "date_d",
            aiFilter = aiFilterParam(),
            blockMale = SmartTasteEngine.shared.hasMaleOrDickSuppression
        )
    }

    suspend fun userWorks(userId: String, after: String? = null): GoonedFeedResponse = withContext(Dispatchers.IO) {
        val sess = UserStore.shared.data.value.pixivSession
        val page = maxOf(1, after?.toIntOrNull() ?: 1)
        fetchPixivDirect(
            op = "user",
            phpSessId = sess.phpSessId,
            userId = sess.effectiveUserId,
            page = page,
            targetUserId = userId.filter { it.isDigit() }
        )
    }

    suspend fun fanboxCreator(creatorId: String, after: String? = null): GoonedFeedResponse = withContext(Dispatchers.IO) {
        val sess = UserStore.shared.data.value.pixivSession
        fetchFanboxDirect(
            op = "creator",
            creatorId = creatorId.removePrefix("@").trim(),
            after = after,
            fanboxSessId = sess.fanboxSessId
        )
    }

    fun clearCookies() {
        runCatching {
            val cm = CookieManager.getInstance()
            for (domain in listOf("https://www.pixiv.net", "https://accounts.pixiv.net", "https://www.fanbox.cc")) {
                val cookies = cm.getCookie(domain) ?: continue
                for (pair in cookies.split(";")) {
                    val name = pair.substringBefore("=").trim()
                    if (name.isNotEmpty()) {
                        cm.setCookie(domain, "$name=; Max-Age=0")
                    }
                }
            }
            cm.flush()
        }
    }
}

private fun extractCookieValue(cookieHeader: String?, name: String): String {
    if (cookieHeader.isNullOrBlank()) return ""
    for (part in cookieHeader.split(";")) {
        val trimmed = part.trim()
        if (trimmed.startsWith("$name=")) {
            return trimmed.removePrefix("$name=").trim()
        }
    }
    return ""
}

@SuppressLint("SetJavaScriptEnabled")
@Composable
fun PixivLoginSheet(
    onConnected: () -> Unit,
    onDismiss: () -> Unit
) {
    val store = UserStore.shared
    val current by store.data.collectAsState()
    val tinted = current.settings.tintedGlass

    var manualMode by remember { mutableStateOf(false) }
    var phpInput by remember { mutableStateOf(current.pixivSession.phpSessId) }
    var fanboxInput by remember { mutableStateOf(current.pixivSession.fanboxSessId) }

    var capturedPhp by remember { mutableStateOf("") }
    var capturedFanbox by remember { mutableStateOf("") }
    var phpCapturedAtMs by remember { mutableStateOf(0L) }
    var hoppedToFanbox by remember { mutableStateOf(false) }
    var statusText by remember { mutableStateOf("Sign in to Pixiv to enable R-18 feeds & FANBOX") }
    var webViewRef by remember { mutableStateOf<WebView?>(null) }
    var finished by remember { mutableStateOf(false) }

    fun saveAndFinish(php: String, fanbox: String) {
        if (finished) return
        val cleanPhp = php.trim()
        val cleanFanbox = fanbox.trim()
        if (cleanPhp.isEmpty() && cleanFanbox.isEmpty()) return
        finished = true
        val uid = if (cleanPhp.contains("_")) cleanPhp.substringBefore("_") else ""
        store.updatePixivSession(
            PixivSession(
                phpSessId = cleanPhp,
                fanboxSessId = cleanFanbox,
                userId = uid,
                screenName = current.pixivSession.screenName,
                mixIntoForYou = current.pixivSession.mixIntoForYou
            )
        )
        onConnected()
    }

    // Poll CookieManager every 900ms while WebView login is active
    LaunchedEffect(manualMode, finished) {
        if (manualMode || finished) return@LaunchedEffect
        val cm = CookieManager.getInstance()
        while (!manualMode && !finished) {
            delay(900)
            val pixivCookies = cm.getCookie("https://www.pixiv.net")
            val php = extractCookieValue(pixivCookies, "PHPSESSID")
            if (php.contains("_") && capturedPhp != php) {
                capturedPhp = php
                phpInput = php
                phpCapturedAtMs = System.currentTimeMillis()
                if (!hoppedToFanbox) {
                    hoppedToFanbox = true
                    statusText = "Pixiv connected! Capturing FANBOX session..."
                    webViewRef?.loadUrl("https://www.fanbox.cc/")
                }
            }
            val fbCookies = cm.getCookie("https://www.fanbox.cc")
            val fb = extractCookieValue(fbCookies, "FANBOXSESSID")
            if (fb.isNotEmpty()) {
                capturedFanbox = fb
                fanboxInput = fb
                if (capturedPhp.isNotEmpty()) {
                    statusText = "Pixiv & FANBOX connected!"
                    saveAndFinish(capturedPhp, capturedFanbox)
                    break
                }
            }
            if (capturedPhp.isNotEmpty() && capturedFanbox.isEmpty() && phpCapturedAtMs > 0L &&
                System.currentTimeMillis() - phpCapturedAtMs >= 5000L
            ) {
                statusText = "Pixiv connected!"
                saveAndFinish(capturedPhp, "")
                break
            }
        }
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(Color.Black)
            .statusBarsPadding()
            .navigationBarsPadding()
    ) {
        Column(modifier = Modifier.fillMaxSize()) {
            PixivLoginHeader(
                statusText = statusText,
                manualMode = manualMode,
                tinted = tinted,
                capturedPhp = capturedPhp,
                capturedFanbox = capturedFanbox,
                onToggleManual = { manualMode = !manualMode },
                onDoneCaptured = { saveAndFinish(capturedPhp, capturedFanbox) },
                onDismiss = onDismiss
            )

            if (manualMode) {
                PixivManualCookiePanel(
                    phpInput = phpInput,
                    fanboxInput = fanboxInput,
                    onPhpChange = { phpInput = it },
                    onFanboxChange = { fanboxInput = it },
                    onSave = { saveAndFinish(phpInput, fanboxInput) }
                )
            } else {
                PixivWebViewPanel(
                    capturedPhp = capturedPhp,
                    hoppedToFanbox = hoppedToFanbox,
                    onWebViewCreated = { webViewRef = it },
                    onPhpCaptured = { php, view ->
                        capturedPhp = php
                        phpInput = php
                        if (!hoppedToFanbox) {
                            hoppedToFanbox = true
                            statusText = "Pixiv connected! Capturing FANBOX session..."
                            view?.loadUrl("https://www.fanbox.cc/")
                        }
                    },
                    onFanboxCaptured = { fb ->
                        capturedFanbox = fb
                        fanboxInput = fb
                        if (capturedPhp.isNotEmpty()) {
                            statusText = "Pixiv & FANBOX connected!"
                            saveAndFinish(capturedPhp, capturedFanbox)
                        }
                    }
                )
            }
        }
    }
}

@Composable
private fun PixivLoginHeader(
    statusText: String,
    manualMode: Boolean,
    tinted: Boolean,
    capturedPhp: String,
    capturedFanbox: String,
    onToggleManual: () -> Unit,
    onDoneCaptured: () -> Unit,
    onDismiss: () -> Unit
) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 14.dp, vertical = 10.dp)
    ) {
        BrandLogoPixiv(28.dp, active = true)
        Spacer(Modifier.width(10.dp))
        Column(modifier = Modifier.weight(1f)) {
            Text("Pixiv & FANBOX", color = Color.White, fontSize = 17.sp, fontWeight = FontWeight.Bold)
            Text(statusText, color = Theme.textSecondary, fontSize = 11.5.sp, maxLines = 1)
        }
        Box(
            modifier = Modifier
                .liquidGlassCapsule(tinted, active = manualMode)
                .clickable { onToggleManual() }
                .padding(horizontal = 10.dp, vertical = 5.dp)
        ) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                Icon(Icons.Default.Key, contentDescription = null, tint = Color.White, modifier = Modifier.size(13.dp))
                Text(if (manualMode) "Web Login" else "Cookies", color = Color.White, fontSize = 11.sp, fontWeight = FontWeight.Bold)
            }
        }
        Spacer(Modifier.width(8.dp))
        IconButton(onClick = onDismiss, modifier = Modifier.size(34.dp).liquidGlassCircle(tinted)) {
            Icon(Icons.Default.Close, contentDescription = "Close", tint = Color.White, modifier = Modifier.size(18.dp))
        }
    }

    if (capturedPhp.isNotEmpty() && !manualMode) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 14.dp, vertical = 4.dp)
                .clip(RoundedCornerShape(14.dp))
                .background(Color(0xFF0096FA).copy(alpha = 0.20f))
                .padding(horizontal = 12.dp, vertical = 8.dp)
        ) {
            Icon(Icons.Default.CheckCircle, contentDescription = null, tint = Color(0xFF34C759), modifier = Modifier.size(18.dp))
            Spacer(Modifier.width(8.dp))
            Text(
                if (capturedFanbox.isNotEmpty()) "Both Pixiv & FANBOX captured!" else "Pixiv captured · Sign in on FANBOX or finish now",
                color = Color.White,
                fontSize = 12.sp,
                fontWeight = FontWeight.SemiBold,
                modifier = Modifier.weight(1f)
            )
            Spacer(Modifier.width(8.dp))
            Button(
                onClick = onDoneCaptured,
                colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF0096FA)),
                contentPadding = PaddingValues(horizontal = 12.dp, vertical = 4.dp),
                shape = RoundedCornerShape(999.dp)
            ) {
                Text("Done", color = Color.White, fontSize = 12.sp, fontWeight = FontWeight.Bold)
            }
        }
    }
}

@Composable
private fun PixivManualCookiePanel(
    phpInput: String,
    fanboxInput: String,
    onPhpChange: (String) -> Unit,
    onFanboxChange: (String) -> Unit,
    onSave: () -> Unit
) {
    Column(
        modifier = Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(18.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp)
    ) {
        Text(
            "Manual Cookie Login",
            color = Color.White,
            fontSize = 18.sp,
            fontWeight = FontWeight.Bold
        )
        Text(
            "Paste your PHPSESSID from pixiv.net and/or FANBOXSESSID from fanbox.cc. Stored encrypted on your device.",
            color = Theme.textSecondary,
            fontSize = 13.sp
        )
        OutlinedTextField(
            value = phpInput,
            onValueChange = onPhpChange,
            label = { Text("PHPSESSID (pixiv.net)") },
            singleLine = true,
            modifier = Modifier.fillMaxWidth(),
            colors = OutlinedTextFieldDefaults.colors(
                focusedTextColor = Color.White,
                unfocusedTextColor = Color.White,
                focusedBorderColor = Color(0xFF0096FA),
                unfocusedBorderColor = Theme.border
            )
        )
        OutlinedTextField(
            value = fanboxInput,
            onValueChange = onFanboxChange,
            label = { Text("FANBOXSESSID (fanbox.cc, optional)") },
            singleLine = true,
            modifier = Modifier.fillMaxWidth(),
            colors = OutlinedTextFieldDefaults.colors(
                focusedTextColor = Color.White,
                unfocusedTextColor = Color.White,
                focusedBorderColor = Color(0xFF0096FA),
                unfocusedBorderColor = Theme.border
            )
        )
        Button(
            onClick = onSave,
            enabled = phpInput.trim().isNotEmpty() || fanboxInput.trim().isNotEmpty(),
            colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF0096FA)),
            shape = RoundedCornerShape(999.dp),
            modifier = Modifier.fillMaxWidth().height(46.dp)
        ) {
            Text("Save & Connect", color = Color.White, fontWeight = FontWeight.Bold)
        }
    }
}

@SuppressLint("SetJavaScriptEnabled")
@Composable
private fun PixivWebViewPanel(
    capturedPhp: String,
    hoppedToFanbox: Boolean,
    onWebViewCreated: (WebView) -> Unit,
    onPhpCaptured: (String, WebView?) -> Unit,
    onFanboxCaptured: (String) -> Unit
) {
    val latestCapturedPhp = rememberUpdatedState(capturedPhp)
    val latestOnPhpCaptured = rememberUpdatedState(onPhpCaptured)
    val latestOnFanboxCaptured = rememberUpdatedState(onFanboxCaptured)

    AndroidView(
        factory = { ctx ->
            WebView(ctx).apply {
                val cm = CookieManager.getInstance()
                cm.setAcceptCookie(true)
                cm.setAcceptThirdPartyCookies(this, true)
                settings.javaScriptEnabled = true
                settings.domStorageEnabled = true
                settings.userAgentString =
                    "Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36"
                webViewClient = object : WebViewClient() {
                    override fun shouldOverrideUrlLoading(view: WebView?, request: WebResourceRequest?): Boolean {
                        return false
                    }

                    override fun onPageFinished(view: WebView?, url: String?) {
                        super.onPageFinished(view, url)
                        val c = CookieManager.getInstance()
                        c.flush()
                        val php = extractCookieValue(c.getCookie("https://www.pixiv.net"), "PHPSESSID")
                        if (php.contains('_') && latestCapturedPhp.value != php) {
                            latestOnPhpCaptured.value(php, view)
                        }
                        val fb = extractCookieValue(c.getCookie("https://www.fanbox.cc"), "FANBOXSESSID")
                        if (fb.isNotEmpty()) {
                            latestOnFanboxCaptured.value(fb)
                        }
                    }
                }
                onWebViewCreated(this)
                loadUrl("https://accounts.pixiv.net/login")
            }
        },
        modifier = Modifier.fillMaxSize()
    )
}
