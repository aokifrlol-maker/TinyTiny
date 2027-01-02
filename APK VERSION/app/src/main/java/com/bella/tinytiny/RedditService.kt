package com.bella.tinytiny

import android.annotation.SuppressLint
import android.os.Message
import android.view.ViewGroup
import android.webkit.CookieManager
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import okhttp3.Request
import org.json.JSONObject
import java.net.URLEncoder
import java.time.Instant

@Serializable
data class RedditAccountSession(
    val redditSessionCookie: String = "",
    val tokenV2: String = "",
    val username: String = "",
    val mixIntoForYou: Boolean = false
) {
    val isConnected: Boolean
        get() = username.isNotEmpty() && (redditSessionCookie.isNotEmpty() || tokenV2.isNotEmpty())

    val cookieHeader: String
        get() {
            val parts = mutableListOf("over18=1")
            if (redditSessionCookie.isNotEmpty()) parts.add("reddit_session=$redditSessionCookie")
            if (tokenV2.isNotEmpty()) parts.add("token_v2=$tokenV2")
            return parts.joinToString("; ")
        }
}

object RedditPersonalAPI {
    private const val MOBILE_UA = "Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/128.0.0.0 Mobile Safari/537.36"

    suspend fun homeFeed(after: String? = null): GoonedFeedResponse = fetchListing("/best", "/.json", after)
    suspend fun followingFeed(after: String? = null): GoonedFeedResponse = fetchListing("/hot", "/.json", after)
    suspend fun popularFeed(after: String? = null): GoonedFeedResponse = fetchListing("/r/popular/hot", "/r/popular/hot.json", after)

    suspend fun savedFeed(after: String? = null): GoonedFeedResponse {
        val uname = UserStore.shared.data.value.redditSession.username
        if (uname.isEmpty()) return GoonedFeedResponse()
        return fetchListing("/user/$uname/saved", "/user/$uname/saved.json", after)
    }

    suspend fun upvotedFeed(after: String? = null): GoonedFeedResponse {
        val uname = UserStore.shared.data.value.redditSession.username
        if (uname.isEmpty()) return GoonedFeedResponse()
        return fetchListing("/user/$uname/upvoted", "/user/$uname/upvoted.json", after)
    }

    fun clearCookies() {
        XWebEngine.clearWebCookiesAndRestoreConnected(
            listOf("https://www.reddit.com", "https://reddit.com", "https://old.reddit.com", "https://oauth.reddit.com")
        )
    }

    suspend fun verifyUsername(cookieHeader: String, tokenV2: String? = null): String? = withContext(Dispatchers.IO) {
        // 1. Primary: oauth.reddit.com/api/v1/me with Bearer token_v2 (bypasses www.reddit.com Fastly 403 WAF!)
        val extractedToken = tokenV2?.takeIf { it.isNotEmpty() } ?: run {
            cookieHeader.split(";").firstNotNullOfOrNull { part ->
                val idx = part.indexOf('=')
                if (idx > 0 && part.substring(0, idx).trim() == "token_v2") {
                    part.substring(idx + 1).trim().takeIf { it.isNotEmpty() }
                } else null
            }
        }
        if (!extractedToken.isNullOrEmpty()) {
            try {
                val oReq = Request.Builder()
                    .url("https://oauth.reddit.com/api/v1/me")
                    .header("User-Agent", "android:com.bella.tinytiny:v1.7 (by /u/tinytiny)")
                    .header("Authorization", "Bearer $extractedToken")
                    .header("Accept", "application/json")
                    .get()
                    .build()
                FapFeedApplication.sharedHttpClient.newCall(oReq).execute().use { resp ->
                    if (resp.isSuccessful) {
                        val raw = resp.body?.string()
                        if (!raw.isNullOrEmpty()) {
                            val name = JSONObject(raw).optString("name").trim()
                            if (name.isNotEmpty()) return@withContext name
                        }
                    }
                }
            } catch (_: Throwable) {}
        }
        // 2. Fallback: www.reddit.com/api/me.json
        try {
            val req = Request.Builder()
                .url("https://www.reddit.com/api/me.json")
                .header("User-Agent", MOBILE_UA)
                .header("Accept", "application/json")
                .header("Referer", "https://www.reddit.com/")
                .header("Cookie", cookieHeader)
                .get()
                .build()
            FapFeedApplication.sharedHttpClient.newCall(req).execute().use { resp ->
                if (!resp.isSuccessful) return@withContext null
                val raw = resp.body?.string() ?: return@withContext null
                val name = JSONObject(raw).optJSONObject("data")?.optString("name")?.trim()
                name?.takeIf { it.isNotEmpty() }
            }
        } catch (_: Throwable) {
            null
        }
    }

    private fun fullWebCookieHeader(rd: RedditAccountSession): String {
        val map = linkedMapOf("over18" to "1")
        try {
            val cm = CookieManager.getInstance()
            val combined = listOfNotNull(cm.getCookie("https://www.reddit.com"), cm.getCookie("https://reddit.com")).joinToString("; ")
            combined.split(";").forEach { part ->
                val idx = part.indexOf('=')
                if (idx > 0) {
                    val k = part.substring(0, idx).trim()
                    val v = part.substring(idx + 1).trim()
                    if (k.isNotEmpty() && v.isNotEmpty()) map[k] = v
                }
            }
        } catch (_: Throwable) {}
        if (rd.redditSessionCookie.isNotEmpty()) map["reddit_session"] = rd.redditSessionCookie
        if (rd.tokenV2.isNotEmpty() && !map.containsKey("token_v2")) map["token_v2"] = rd.tokenV2
        return map.entries.joinToString("; ") { "${it.key}=${it.value}" }
    }

    private suspend fun refreshTokenV2(rd: RedditAccountSession): String? = withContext(Dispatchers.Main) {
        val origin = "https://www.reddit.com/"
        val cookies = CookieManager.getInstance()
        fun currentToken() = cookies.getCookie(origin).orEmpty().split(';')
            .map { it.trim() }.firstOrNull { it.startsWith("token_v2=") }
            ?.substringAfter('=')?.takeIf { it.isNotBlank() && it != rd.tokenV2 }

        var token = currentToken()
        if (token == null) {
            val view = WebView(FapFeedApplication.instance)
            try {
                view.settings.javaScriptEnabled = true
                view.settings.domStorageEnabled = true
                view.webViewClient = WebViewClient()
                view.loadUrl(origin)
                token = kotlinx.coroutines.withTimeoutOrNull(10000L) {
                    var fresh = currentToken()
                    while (fresh == null) {
                        delay(250)
                        fresh = currentToken()
                    }
                    fresh
                }
            } finally {
                view.stopLoading()
                view.destroy()
            }
        }
        val active = UserStore.shared.data.value.redditSession
        if (token == null || active.username != rd.username || !active.isConnected) return@withContext null
        UserStore.shared.updateRedditSession(active.copy(tokenV2 = token))
        token
    }

    private fun fetchOAuth(oauthPath: String, token: String, username: String, after: String?): Pair<Int, String?> {
        val afterQ = if (!after.isNullOrEmpty()) "&after=${URLEncoder.encode(after, "UTF-8")}" else ""
        val url = "https://oauth.reddit.com$oauthPath?raw_json=1&limit=50&include_over_18=on$afterQ"
        val uaUser = username.ifEmpty { "tinytiny" }
        return try {
            val req = Request.Builder()
                .url(url)
                .header("User-Agent", "android:com.bella.tinytiny:v1.6 (by /u/$uaUser)")
                .header("Authorization", "Bearer $token")
                .header("Accept", "application/json")
                .get()
                .build()
            FapFeedApplication.sharedHttpClient.newCall(req).execute().use { resp ->
                resp.code to (if (resp.isSuccessful) resp.body?.string() else null)
            }
        } catch (_: Throwable) {
            0 to null
        }
    }

    private suspend fun fetchListing(oauthPath: String, webPath: String, after: String?): GoonedFeedResponse = withContext(Dispatchers.IO) {
        val rd = UserStore.shared.data.value.redditSession
        if (!rd.isConnected) return@withContext GoonedFeedResponse()

        // 1. Primary: oauth.reddit.com with Bearer token_v2 (bypasses www.reddit.com Fastly 403 WAF!)
        var activeToken = rd.tokenV2
        if (activeToken.isEmpty()) {
            activeToken = refreshTokenV2(rd) ?: ""
        }
        if (activeToken.isNotEmpty()) {
            var (code, raw) = fetchOAuth(oauthPath, activeToken, rd.username, after)
            if (code == 401 || code == 403) {
                val fresh = refreshTokenV2(rd)
                if (!fresh.isNullOrEmpty()) {
                    val retry = fetchOAuth(oauthPath, fresh, rd.username, after)
                    code = retry.first
                    raw = retry.second
                }
            }
            if (code in 200..299 && !raw.isNullOrEmpty()) {
                val parsed = parseListing(raw)
                if (parsed.posts.isNotEmpty() || parsed.after != null) {
                    return@withContext parsed
                }
            }
        }

        // 2. Fallback: www.reddit.com with full WebView cookie jar + CORS headers
        val afterQ = if (!after.isNullOrEmpty()) "&after=${URLEncoder.encode(after, "UTF-8")}" else ""
        val url = "https://www.reddit.com$webPath?raw_json=1&limit=50&include_over_18=on$afterQ"
        try {
            val req = Request.Builder()
                .url(url)
                .header("User-Agent", MOBILE_UA)
                .header("Accept", "application/json, text/plain, */*")
                .header("Cookie", fullWebCookieHeader(rd))
                .header("Referer", "https://www.reddit.com/")
                .header("Origin", "https://www.reddit.com")
                .header("X-Requested-With", "XMLHttpRequest")
                .header("Sec-Fetch-Mode", "cors")
                .header("Sec-Fetch-Site", "same-origin")
                .get()
                .build()
            FapFeedApplication.sharedHttpClient.newCall(req).execute().use { resp ->
                if (!resp.isSuccessful) return@withContext GoonedFeedResponse()
                val raw = resp.body?.string() ?: return@withContext GoonedFeedResponse()
                parseListing(raw)
            }
        } catch (_: Throwable) {
            GoonedFeedResponse()
        }
    }

    internal fun parseListing(rawJson: String): GoonedFeedResponse {
        val root = try { JSONObject(rawJson) } catch (_: Throwable) { return GoonedFeedResponse() }
        val listing = root.optJSONObject("data") ?: return GoonedFeedResponse()
        val children = listing.optJSONArray("children") ?: return GoonedFeedResponse()
        val nextAfter = listing.optString("after").takeIf { it.isNotEmpty() && it != "null" }

        val posts = mutableListOf<Gif>()
        val seen = mutableSetOf<String>()

        for (i in 0 until children.length()) {
            val raw = children.optJSONObject(i)?.optJSONObject("data") ?: continue
            val postId = raw.optString("id").takeIf { it.isNotEmpty() } ?: continue
            val gid = "rd_$postId"
            if (!seen.add(gid)) continue

            val mediaNode = raw.optJSONArray("crosspost_parent_list")?.optJSONObject(0) ?: raw
            val title = raw.optString("title").trim()
            val author = raw.optString("author").takeIf { it.isNotEmpty() }
            val subreddit = raw.optString("subreddit").takeIf { it.isNotEmpty() }
            val ups = raw.optInt("ups", raw.optInt("score", 0))
            val permalinkPath = raw.optString("permalink")
            val permalink = if (permalinkPath.isNotEmpty()) "https://www.reddit.com$permalinkPath" else "https://www.reddit.com/comments/$postId"
            val createdEpoch = raw.optLong("created_utc", 0L)
            val createdIso = createdEpoch.takeIf { it > 0L }?.let { Instant.ofEpochSecond(it).toString() }

            val thumb = extractThumb(mediaNode) ?: extractThumb(raw)
            val media = extractMedia(mediaNode) ?: extractMedia(raw) ?: continue

            MediaMetaRegistry.register(
                postId = gid,
                tags = listOfNotNull(subreddit?.lowercase()),
                creatorName = author,
                extraVideoURLs = media.extraVideos
            )
            if (media.galleryItems.size > 1) {
                MediaMetaRegistry.registerAlbumItems(gid, media.galleryItems)
            }

            posts.add(
                Gif(
                    id = gid,
                    title = title.ifEmpty { subreddit?.let { "r/$it" } ?: "Reddit" },
                    author = author,
                    subreddit = subreddit,
                    upvotes = ups,
                    duration = media.duration,
                    width = media.width,
                    height = media.height,
                    mediaType = if (media.isImage) "image" else "video",
                    mediaUrl = media.primaryUrl,
                    muxedUrl = if (media.isImage) null else (media.sdUrl ?: media.primaryUrl),
                    muxedUrlHd = if (media.isImage) null else (media.hdUrl ?: media.primaryUrl),
                    hlsUrl = if (media.isImage) null else media.hlsUrl,
                    posterUrl = thumb ?: if (media.isImage) media.primaryUrl else null,
                    thumbnailUrl = thumb ?: if (media.isImage) media.primaryUrl else null,
                    sourceUrl = permalink,
                    permalink = permalink,
                    createdUtc = createdIso
                )
            )
        }
        return GoonedFeedResponse(posts = posts, after = nextAfter)
    }

    private data class ExtractedMedia(
        val isImage: Boolean,
        val primaryUrl: String,
        val sdUrl: String?,
        val hdUrl: String?,
        val hlsUrl: String?,
        val extraVideos: List<String>,
        val galleryItems: List<AlbumMediaItem>,
        val width: Int?,
        val height: Int?,
        val duration: Double?
    )

    private fun extractThumb(node: JSONObject): String? {
        val preview = node.optJSONObject("preview")
            ?.optJSONArray("images")
            ?.optJSONObject(0)
            ?.optJSONObject("source")
            ?.optString("url")
            ?.replace("&amp;", "&")
            ?.takeIf { it.startsWith("http") }
        if (preview != null) return preview
        return node.optString("thumbnail").replace("&amp;", "&").takeIf { it.startsWith("http") }
    }

    private fun redditDashMuxUrl(url: String?): String? {
        if (url.isNullOrEmpty()) return null
        val lower = url.lowercase()
        if (lower.contains("v.redd.it/") && (lower.contains("/dash_") || lower.contains("/cmaf_")) && lower.contains(".mp4")) {
            return "${LicenseManager.DEFAULT_SERVER_URL}/v1/media/reddit-mux?video=${URLEncoder.encode(url, "UTF-8")}"
        }
        return null
    }

    private fun extractMedia(node: JSONObject): ExtractedMedia? {
        // 1. Native Reddit Video — prefer HLS (.m3u8) or VPS DASH audio+video mux (raw fallback_url is video-only!)
        val rv = node.optJSONObject("secure_media")?.optJSONObject("reddit_video")
            ?: node.optJSONObject("media")?.optJSONObject("reddit_video")
            ?: node.optJSONObject("preview")?.optJSONObject("reddit_video_preview")

        if (rv != null) {
            val hls = rv.optString("hls_url").replace("&amp;", "&").trim().takeIf { it.startsWith("http") }
            val fallback = rv.optString("fallback_url").replace("&amp;", "&").trim().takeIf { it.startsWith("http") }
            val scrubber = rv.optString("scrubber_media_url").replace("&amp;", "&").trim().takeIf { it.startsWith("http") }
            val dashMux = redditDashMuxUrl(fallback)
            val candidates = listOfNotNull(hls, dashMux, fallback, scrubber).distinct()
            if (candidates.isNotEmpty()) {
                val primary = hls ?: dashMux ?: fallback ?: candidates.first()
                return ExtractedMedia(
                    isImage = false,
                    primaryUrl = primary,
                    sdUrl = primary,
                    hdUrl = primary,
                    hlsUrl = hls,
                    extraVideos = candidates,
                    galleryItems = emptyList(),
                    width = rv.optInt("width", 0).takeIf { it > 0 },
                    height = rv.optInt("height", 0).takeIf { it > 0 },
                    duration = rv.optDouble("duration", 0.0).takeIf { it > 0.0 }
                )
            }
        }

        // 2. Preview MP4 variant
        val mp4Src = node.optJSONObject("preview")
            ?.optJSONArray("images")
            ?.optJSONObject(0)
            ?.optJSONObject("variants")
            ?.optJSONObject("mp4")
            ?.optJSONObject("source")
        val mp4Url = mp4Src?.optString("url")?.replace("&amp;", "&")?.takeIf { it.startsWith("http") }
        if (mp4Url != null) {
            return ExtractedMedia(
                isImage = false,
                primaryUrl = mp4Url,
                sdUrl = mp4Url,
                hdUrl = mp4Url,
                hlsUrl = null,
                extraVideos = listOf(mp4Url),
                galleryItems = emptyList(),
                width = mp4Src.optInt("width", 0).takeIf { it > 0 },
                height = mp4Src.optInt("height", 0).takeIf { it > 0 },
                duration = null
            )
        }

        // 3. Reddit Gallery (ordered by gallery_data.items)
        val gallery = node.optJSONObject("media_metadata")
        if (gallery != null) {
            val orderedIds = mutableListOf<String>()
            val gItems = node.optJSONObject("gallery_data")?.optJSONArray("items")
            if (gItems != null) {
                for (j in 0 until gItems.length()) {
                    gItems.optJSONObject(j)?.optString("media_id")?.takeIf { it.isNotEmpty() }?.let { orderedIds.add(it) }
                }
            }
            if (orderedIds.isEmpty()) {
                val keys = gallery.keys()
                while (keys.hasNext()) orderedIds.add(keys.next())
            }
            val slides = mutableListOf<AlbumMediaItem>()
            var firstW: Int? = null
            var firstH: Int? = null
            for ((idx, mid) in orderedIds.withIndex()) {
                val s = gallery.optJSONObject(mid)?.optJSONObject("s") ?: continue
                val mp4 = s.optString("mp4").replace("&amp;", "&").takeIf { it.startsWith("http") }
                if (mp4 != null) {
                    if (firstW == null) firstW = s.optInt("x", 0).takeIf { it > 0 }
                    if (firstH == null) firstH = s.optInt("y", 0).takeIf { it > 0 }
                    val poster = (s.optString("gif").ifEmpty { s.optString("u") }).replace("&amp;", "&").takeIf { it.startsWith("http") }
                    slides.add(AlbumMediaItem(id = "rdg_${mid}_$idx", url = mp4, posterUrl = poster, isVideo = true))
                } else {
                    val u = (s.optString("u").ifEmpty { s.optString("gif") }).replace("&amp;", "&")
                    if (u.startsWith("http")) {
                        if (firstW == null) firstW = s.optInt("x", 0).takeIf { it > 0 }
                        if (firstH == null) firstH = s.optInt("y", 0).takeIf { it > 0 }
                        slides.add(AlbumMediaItem(id = "rdg_${mid}_$idx", url = u, posterUrl = u, isVideo = false))
                    }
                }
            }
            if (slides.isNotEmpty()) {
                val first = slides.first()
                return ExtractedMedia(
                    isImage = !first.isVideo,
                    primaryUrl = first.url,
                    sdUrl = if (first.isVideo) first.url else null,
                    hdUrl = if (first.isVideo) first.url else null,
                    hlsUrl = null,
                    extraVideos = if (first.isVideo) listOf(first.url) else emptyList(),
                    galleryItems = slides,
                    width = firstW,
                    height = firstH,
                    duration = null
                )
            }
        }

        // 4. Direct URL (strip ?query before extension check)
        val rawUrl = (node.optString("url_overridden_by_dest").ifEmpty { node.optString("url") }).replace("&amp;", "&")
        val redgif = Regex("""^https?://(?:www\.)?redgifs\.com/(?:watch|ifr)/([a-z0-9]+)""", RegexOption.IGNORE_CASE).find(rawUrl)
        if (redgif != null) {
            val video = "${LicenseManager.DEFAULT_SERVER_URL}/v1/media/redgifs?play=1&id=${redgif.groupValues[1]}"
            return ExtractedMedia(false, video, video, video, null, listOf(video), emptyList(), null, null, null)
        }
        val lower = rawUrl.lowercase()
        val baseNoQuery = rawUrl.substringBefore("?")
        val pathOnly = baseNoQuery.lowercase()
        if (lower.startsWith("http")) {
            if (pathOnly.endsWith(".mp4") || pathOnly.endsWith(".mov") || lower.contains(".mp4?")) {
                val dashMux = redditDashMuxUrl(rawUrl)
                val primary = dashMux ?: rawUrl
                val extras = listOfNotNull(dashMux, rawUrl).distinct()
                return ExtractedMedia(false, primary, primary, primary, null, extras, emptyList(), null, null, null)
            }
            if (pathOnly.endsWith(".gifv")) {
                val mp4 = baseNoQuery.dropLast(5) + ".mp4"
                return ExtractedMedia(false, mp4, mp4, mp4, null, listOf(mp4), emptyList(), null, null, null)
            }
            if (lower.contains("i.redd.it/") || lower.contains("preview.redd.it/") ||
                pathOnly.endsWith(".jpg") || pathOnly.endsWith(".jpeg") ||
                pathOnly.endsWith(".png") || pathOnly.endsWith(".webp") || pathOnly.endsWith(".gif")
            ) {
                return ExtractedMedia(true, rawUrl, null, null, null, emptyList(), emptyList(), null, null, null)
            }
        }

        // 5. Fallback for extensionless image posts & RedGIFs/Imgur previews so no playable post is dropped
        val postHint = node.optString("post_hint").lowercase()
        val isSelf = node.optBoolean("is_self", false)
        if (!isSelf && (postHint == "image" || lower.contains("imgur.com/") || lower.contains("redgifs.com/") || lower.contains("reddit.com/media"))) {
            val previewImg = extractThumb(node)
            if (previewImg != null) {
                return ExtractedMedia(true, previewImg, null, null, null, emptyList(), emptyList(), null, null, null)
            }
        }

        return null
    }
}

@SuppressLint("SetJavaScriptEnabled")
@Composable
fun RedditLoginSheet(
    onSuccess: () -> Unit,
    onDismiss: () -> Unit
) {
    val ctx = androidx.compose.ui.platform.LocalContext.current
    val scope = rememberCoroutineScope()
    var statusText by remember { mutableStateOf("Tap 'Email me a one-time link', copy link, then tap Paste Link") }
    var captured by remember { mutableStateOf(false) }
    var checking by remember { mutableStateOf(false) }
    var popupWebView by remember { mutableStateOf<WebView?>(null) }
    var mainWebView by remember { mutableStateOf<WebView?>(null) }
    var showPasteBar by remember { mutableStateOf(false) }
    var pastedLink by remember { mutableStateOf("") }

    fun loadMagicLink(raw: String) {
        val trimmed = raw.trim()
        val parsed = runCatching { android.net.Uri.parse(trimmed) }.getOrNull()
        val host = parsed?.host?.lowercase() ?: ""
        val isAllowedReddit = parsed?.scheme?.equals("https", ignoreCase = true) == true &&
            (host == "reddit.com" || host.endsWith(".reddit.com") || host == "redditmail.com" || host.endsWith(".redditmail.com"))
        if (isAllowedReddit) {
            statusText = "Opening one-time login link..."
            showPasteBar = false
            pastedLink = ""
            mainWebView?.loadUrl(trimmed)
        } else {
            statusText = "Copy the full https://reddit.com login link from your Reddit email first"
            showPasteBar = true
        }
    }

    fun closePopup() {
        popupWebView?.let { pop ->
            try {
                pop.stopLoading()
                pop.destroy()
            } catch (_: Throwable) {}
        }
        popupWebView = null
    }

    fun finishLogin(sessionVal: String, tokenVal: String, uname: String) {
        if (captured) return
        captured = true
        statusText = "Connected as u/$uname!"
        closePopup()
        val keepMix = UserStore.shared.data.value.redditSession.mixIntoForYou
        UserStore.shared.updateRedditSession(
            RedditAccountSession(
                redditSessionCookie = sessionVal,
                tokenV2 = tokenVal,
                username = uname,
                mixIntoForYou = keepMix
            )
        )
        scope.launch { LicenseManager.injectRestoredSocialCookies() }
        onSuccess()
    }

    fun checkCookiesNow() {
        if (captured || checking) return
        checking = true
        scope.launch {
            try {
                val cm = CookieManager.getInstance()
                cm.flush()
                val combined = listOfNotNull(
                    cm.getCookie("https://www.reddit.com"),
                    cm.getCookie("https://reddit.com")
                ).joinToString("; ")
                val map = combined.split(";").mapNotNull {
                    val idx = it.indexOf('=')
                    if (idx > 0) {
                        val k = it.substring(0, idx).trim()
                        val v = it.substring(idx + 1).trim()
                        if (v.isNotEmpty()) k to v else null
                    } else null
                }.toMap()
                val sessionVal = map["reddit_session"] ?: ""
                val tokenVal = map["token_v2"] ?: ""
                if (sessionVal.isNotEmpty() || tokenVal.isNotEmpty()) {
                    val temp = RedditAccountSession(redditSessionCookie = sessionVal, tokenV2 = tokenVal)
                    var uname = RedditPersonalAPI.verifyUsername(temp.cookieHeader, tokenV2 = tokenVal)
                    // 3rd Fallback: query /api/me.json directly inside WebView's own TLS stack (never Fastly-blocked)
                    if (uname.isNullOrEmpty()) {
                        val wv = mainWebView
                        if (wv != null) {
                            uname = withContext(Dispatchers.Main) {
                                kotlinx.coroutines.suspendCancellableCoroutine<String?> { cont ->
                                    try {
                                        wv.evaluateJavascript(
                                            "(function(){ try { var xhr = new XMLHttpRequest(); xhr.open('GET', '/api/me.json', false); xhr.withCredentials = true; xhr.send(null); if (xhr.status === 200) { var j = JSON.parse(xhr.responseText); return (j && j.data && j.data.name) ? j.data.name : ''; } } catch(e){} return ''; })()"
                                        ) { raw ->
                                            val clean = raw?.trim()?.trim('"')?.takeIf { it.isNotEmpty() && it != "null" }
                                            if (cont.isActive) cont.resume(clean) {}
                                        }
                                    } catch (_: Throwable) {
                                        if (cont.isActive) cont.resume(null) {}
                                    }
                                }
                            }
                        }
                    }
                    if (!uname.isNullOrEmpty() && !captured) {
                        finishLogin(sessionVal, tokenVal, uname)
                    }
                }
            } finally {
                checking = false
            }
        }
    }

    DisposableEffect(Unit) {
        onDispose { closePopup() }
    }

    LaunchedEffect(Unit) {
        while (!captured) {
            delay(1400)
            checkCookiesNow()
        }
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(Color(0xFF0E060B))
            .statusBarsPadding()
            .navigationBarsPadding()
    ) {
        Column(Modifier.fillMaxSize()) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .background(Color(0xFF1A0A12))
                    .padding(horizontal = 14.dp, vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Column(Modifier.weight(1f)) {
                    Text("Connect Reddit", color = Color.White, fontSize = 16.sp, fontWeight = FontWeight.Bold)
                    Text(statusText, color = Theme.textSecondary, fontSize = 11.5.sp, maxLines = 2)
                }
                TextButton(onClick = {
                    val cm = ctx.getSystemService(android.content.Context.CLIPBOARD_SERVICE) as? android.content.ClipboardManager
                    val clip = cm?.primaryClip?.getItemAt(0)?.coerceToText(ctx)?.toString()?.trim()
                    if (!clip.isNullOrEmpty() && clip.startsWith("http", ignoreCase = true)) {
                        loadMagicLink(clip)
                    } else {
                        showPasteBar = !showPasteBar
                    }
                }) {
                    Text("Paste Link", color = Theme.accentBright, fontWeight = FontWeight.Bold, fontSize = 12.5.sp)
                }
                TextButton(onClick = { checkCookiesNow() }) {
                    Text("Done", color = Color.White, fontWeight = FontWeight.SemiBold, fontSize = 12.5.sp)
                }
                IconButton(onClick = { closePopup(); onDismiss() }) {
                    Icon(Icons.Default.Close, contentDescription = "Close", tint = Color.White)
                }
            }

            if (showPasteBar) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .background(Color(0xFF14070E))
                        .padding(horizontal = 12.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    OutlinedTextField(
                        value = pastedLink,
                        onValueChange = { pastedLink = it },
                        placeholder = { Text("Paste Reddit email login link (https://...)", fontSize = 12.sp) },
                        singleLine = true,
                        modifier = Modifier.weight(1f)
                    )
                    Button(
                        onClick = { loadMagicLink(pastedLink) },
                        colors = ButtonDefaults.buttonColors(containerColor = Theme.accent)
                    ) {
                        Text("Open", fontWeight = FontWeight.Bold, fontSize = 12.5.sp)
                    }
                }
            }

            Box(modifier = Modifier.fillMaxWidth().weight(1f)) {
                AndroidView(
                    modifier = Modifier.fillMaxSize(),
                    factory = { ctx ->
                        WebView(ctx).apply {
                            mainWebView = this
                            layoutParams = ViewGroup.LayoutParams(
                                ViewGroup.LayoutParams.MATCH_PARENT,
                                ViewGroup.LayoutParams.MATCH_PARENT
                            )
                            isFocusable = true
                            isFocusableInTouchMode = true
                            setBackgroundColor(android.graphics.Color.BLACK)
                            // Firefox Mobile UA avoids Google OAuth's Android Chrome WebView (wv / X-Requested-With) 403 block
                            val oauthSafeUa = "Mozilla/5.0 (Android 14; Mobile; rv:132.0) Gecko/132.0 Firefox/132.0"
                            settings.javaScriptEnabled = true
                            settings.domStorageEnabled = true
                            @Suppress("DEPRECATION")
                            settings.databaseEnabled = true
                            settings.loadWithOverviewMode = true
                            settings.useWideViewPort = true
                            settings.setSupportMultipleWindows(true)
                            settings.javaScriptCanOpenWindowsAutomatically = true
                            settings.mixedContentMode = WebSettings.MIXED_CONTENT_COMPATIBILITY_MODE
                            settings.userAgentString = oauthSafeUa
                            CookieManager.getInstance().setAcceptCookie(true)
                            CookieManager.getInstance().setAcceptThirdPartyCookies(this, true)
                            clearCache(true)
                            webChromeClient = object : WebChromeClient() {
                                override fun onCreateWindow(
                                    view: WebView?,
                                    isDialog: Boolean,
                                    isUserGesture: Boolean,
                                    resultMsg: Message?
                                ): Boolean {
                                    val popup = WebView(ctx).apply {
                                        layoutParams = ViewGroup.LayoutParams(
                                            ViewGroup.LayoutParams.MATCH_PARENT,
                                            ViewGroup.LayoutParams.MATCH_PARENT
                                        )
                                        settings.javaScriptEnabled = true
                                        settings.domStorageEnabled = true
                                        settings.loadWithOverviewMode = true
                                        settings.useWideViewPort = true
                                        settings.setSupportMultipleWindows(true)
                                        settings.javaScriptCanOpenWindowsAutomatically = true
                                        settings.userAgentString = oauthSafeUa
                                        CookieManager.getInstance().setAcceptCookie(true)
                                        CookieManager.getInstance().setAcceptThirdPartyCookies(this, true)
                                        webViewClient = object : WebViewClient() {
                                            override fun shouldOverrideUrlLoading(view: WebView?, request: WebResourceRequest?): Boolean = false
                                            override fun onPageFinished(view: WebView?, url: String?) {
                                                checkCookiesNow()
                                            }
                                        }
                                        webChromeClient = object : WebChromeClient() {
                                            override fun onCloseWindow(window: WebView?) {
                                                closePopup()
                                                checkCookiesNow()
                                            }
                                        }
                                    }
                                    closePopup()
                                    popupWebView = popup
                                    val transport = resultMsg?.obj as? WebView.WebViewTransport
                                    transport?.webView = popup
                                    resultMsg?.sendToTarget()
                                    return true
                                }
                            }
                            webViewClient = object : WebViewClient() {
                                override fun shouldOverrideUrlLoading(view: WebView?, request: WebResourceRequest?): Boolean = false
                                override fun onPageFinished(view: WebView?, url: String?) {
                                    checkCookiesNow()
                                }
                            }
                            loadUrl("https://www.reddit.com/login")
                        }
                    },
                    onRelease = { wv ->
                        try {
                            wv.stopLoading()
                            wv.destroy()
                        } catch (_: Throwable) {}
                    }
                )

                popupWebView?.let { pop ->
                    Box(modifier = Modifier.fillMaxSize().background(Color.Black)) {
                        AndroidView(factory = { pop }, modifier = Modifier.fillMaxSize())
                        IconButton(
                            onClick = { closePopup(); checkCookiesNow() },
                            modifier = Modifier.align(Alignment.TopEnd).padding(8.dp)
                        ) {
                            Icon(Icons.Default.Close, contentDescription = "Close Popup", tint = Color.White)
                        }
                    }
                }
            }
        }
    }
}
