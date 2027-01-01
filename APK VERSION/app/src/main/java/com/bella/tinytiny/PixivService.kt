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
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONArray
import org.json.JSONObject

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
    private val jsonMediaType = "application/json; charset=utf-8".toMediaType()
    private val client = FapFeedApplication.sharedHttpClient

    private fun aiFilterParam(): String = when (UserStore.shared.data.value.r34AiFilterMode) {
        "hide" -> "no_ai"
        "only" -> "only_ai"
        else -> "all"
    }

    suspend fun fetchSubTab(
        subTab: PixivSubTab,
        query: String = "",
        after: String? = null
    ): GoonedFeedResponse = withContext(Dispatchers.IO) {
        val sess = UserStore.shared.data.value.pixivSession
        if (subTab == PixivSubTab.FANBOX) {
            val op = if (sess.fanboxSessId.isNotEmpty()) "supporting" else "discover"
            return@withContext postFanbox(
                op = op,
                creatorId = "",
                after = after,
                fanboxSessId = sess.fanboxSessId,
                phpSessId = sess.phpSessId,
                query = query
            )
        }

        val page = maxOf(1, after?.toIntOrNull() ?: 1)
        val payload = JSONObject().apply {
            put("op", if (query.isBlank()) subTab.key else "search")
            put("phpSessId", sess.phpSessId)
            put("userId", sess.effectiveUserId)
            put("page", page)
            if (query.isNotBlank()) put("query", query.trim())
            put("aiFilter", aiFilterParam())
            put("blockMale", SmartTasteEngine.shared.hasMaleOrDickSuppression)
        }
        postPixiv(payload)
    }

    suspend fun search(query: String, after: String? = null): GoonedFeedResponse = withContext(Dispatchers.IO) {
        val sess = UserStore.shared.data.value.pixivSession
        val page = maxOf(1, after?.toIntOrNull() ?: 1)
        val payload = JSONObject().apply {
            put("op", "search")
            put("phpSessId", sess.phpSessId)
            put("userId", sess.effectiveUserId)
            put("query", query.trim())
            put("page", page)
            put("order", "popular_d")
            put("aiFilter", aiFilterParam())
            put("blockMale", SmartTasteEngine.shared.hasMaleOrDickSuppression)
        }
        postPixiv(payload)
    }

    suspend fun userWorks(userId: String, after: String? = null): GoonedFeedResponse = withContext(Dispatchers.IO) {
        val sess = UserStore.shared.data.value.pixivSession
        val page = maxOf(1, after?.toIntOrNull() ?: 1)
        val payload = JSONObject().apply {
            put("op", "user")
            put("phpSessId", sess.phpSessId)
            put("userId", sess.effectiveUserId)
            put("targetUserId", userId.filter { it.isDigit() })
            put("page", page)
        }
        postPixiv(payload)
    }

    suspend fun fanboxCreator(creatorId: String, after: String? = null): GoonedFeedResponse = withContext(Dispatchers.IO) {
        val sess = UserStore.shared.data.value.pixivSession
        postFanbox(
            op = "creator",
            creatorId = creatorId.removePrefix("@").trim(),
            after = after,
            fanboxSessId = sess.fanboxSessId,
            phpSessId = sess.phpSessId
        )
    }

    private fun postPixiv(payload: JSONObject): GoonedFeedResponse {
        val url = "${LicenseManager.DEFAULT_SERVER_URL}/v1/feed/pixiv"
        val req = Request.Builder()
            .url(url)
            .post(payload.toString().toRequestBody(jsonMediaType))
            .header("Accept", "application/json")
            .build()
        return try {
            client.newCall(req).execute().use { resp ->
                val raw = resp.body?.string() ?: return GoonedFeedResponse()
                if (!resp.isSuccessful) return GoonedFeedResponse()
                parseFeedResponse(raw, isFanbox = false)
            }
        } catch (_: Throwable) {
            GoonedFeedResponse()
        }
    }

    private fun postFanbox(
        op: String,
        creatorId: String,
        after: String?,
        fanboxSessId: String,
        phpSessId: String = "",
        query: String = ""
    ): GoonedFeedResponse {
        val url = "${LicenseManager.DEFAULT_SERVER_URL}/v1/feed/fanbox"
        val payload = JSONObject().apply {
            put("op", op)
            if (fanboxSessId.isNotEmpty()) put("fanboxSessId", fanboxSessId)
            if (phpSessId.isNotEmpty()) put("phpSessId", phpSessId)
            if (creatorId.isNotEmpty()) put("creatorId", creatorId)
            if (query.isNotBlank()) put("query", query.trim())
            put("aiFilter", aiFilterParam())
            put("blockMale", SmartTasteEngine.shared.hasMaleOrDickSuppression)
            if (!after.isNullOrBlank()) {
                if (after.contains("|")) {
                    val cursorParts = after.split("|", limit = 2)
                    put("maxPublishedDatetime", cursorParts[0])
                    put("maxId", cursorParts[1])
                } else {
                    after.toIntOrNull()?.let { put("page", it) }
                }
            } else {
                put("page", 1)
            }
        }
        val req = Request.Builder()
            .url(url)
            .post(payload.toString().toRequestBody(jsonMediaType))
            .header("Accept", "application/json")
            .build()
        return try {
            client.newCall(req).execute().use { resp ->
                val raw = resp.body?.string() ?: return GoonedFeedResponse()
                if (!resp.isSuccessful) return GoonedFeedResponse()
                parseFeedResponse(raw, isFanbox = true)
            }
        } catch (_: Throwable) {
            GoonedFeedResponse()
        }
    }

    private fun cleanCursorValue(raw: String?): String? {
        val t = raw?.trim() ?: return null
        return if (t.isEmpty() || t == "0" || t.equals("false", ignoreCase = true) || t.equals("null", ignoreCase = true)) null else t
    }

    private fun parseFeedResponse(rawJson: String, isFanbox: Boolean): GoonedFeedResponse {
        val root = try { JSONObject(rawJson) } catch (_: Throwable) { return GoonedFeedResponse() }
        if (!root.optBoolean("ok", false)) return GoonedFeedResponse()
        val arr = root.optJSONArray("posts") ?: JSONArray()
        val nextCursor = cleanCursorValue(root.optString("nextCursor")) ?: cleanCursorValue(root.optString("nextPage"))

        val posts = mutableListOf<Gif>()
        val seen = mutableSetOf<String>()

        for (i in 0 until arr.length()) {
            val obj = arr.optJSONObject(i) ?: continue
            val id = obj.optString("id").trim()
            if (id.isEmpty() || !seen.add(id)) continue

            val mediaUrl = obj.optString("mediaUrl").trim().takeIf { it.isNotEmpty() } ?: continue
            val mediaType = obj.optString("mediaType", "image").lowercase()
            val isVideo = mediaType == "video"
            val posterUrl = obj.optString("posterUrl").trim().takeIf { it.isNotEmpty() } ?: mediaUrl
            val thumbUrl = obj.optString("thumbnailUrl").trim().takeIf { it.isNotEmpty() } ?: posterUrl
            val title = obj.optString("title").trim()
            val author = obj.optString("author").trim().takeIf { it.isNotEmpty() }
            val authorId = obj.optString("authorId").trim().ifEmpty { obj.optString("creatorId").trim() }
            val upvotes = obj.optInt("upvotes", 0)
            val width = obj.optInt("width", 0).takeIf { it > 0 }
            val height = obj.optInt("height", 0).takeIf { it > 0 }
            val sourceUrl = obj.optString("sourceUrl").trim().takeIf { it.isNotEmpty() }
            val permalink = obj.optString("permalink").trim().takeIf { it.isNotEmpty() } ?: sourceUrl
            val createdUtc = obj.optString("createdUtc").trim().takeIf { it.isNotEmpty() && it != "null" }

            val rawTags = mutableListOf<String>()
            val tagsArr = obj.optJSONArray("tags")
            if (tagsArr != null) {
                for (t in 0 until tagsArr.length()) {
                    val tagStr = tagsArr.optString(t).trim().lowercase()
                    if (tagStr.isNotEmpty()) rawTags.add(tagStr)
                }
            }
            if (isFanbox && "fanbox" !in rawTags) rawTags.add("fanbox")
            if (!isFanbox && "pixiv" !in rawTags) rawTags.add("pixiv")

            val albumItems = mutableListOf<AlbumMediaItem>()
            val albumArr = obj.optJSONArray("albumUrls")
            if (albumArr != null) {
                for (a in 0 until albumArr.length()) {
                    val u = albumArr.optString(a).trim()
                    if (u.isNotEmpty()) {
                        val itemIsVid = Gif.isPlayableVideoURLString(u) || (isVideo && (albumArr.length() == 1 || u == mediaUrl))
                        albumItems.add(
                            AlbumMediaItem(
                                id = "${id}_$a",
                                url = u,
                                posterUrl = if (itemIsVid) posterUrl else u,
                                isVideo = itemIsVid
                            )
                        )
                    }
                }
            }

            if (rawTags.isNotEmpty()) {
                MediaMetaRegistry.registerFullTags(id, rawTags.distinct())
            }
            MediaMetaRegistry.register(
                postId = id,
                tags = rawTags.filter { !MediaMetaRegistry.isStopTag(it) }.distinct().take(24),
                creatorName = author,
                creatorId = authorId.takeIf { it.isNotEmpty() },
                extraVideoURLs = if (isVideo) listOf(mediaUrl) else emptyList(),
                albumItems = if (albumItems.size > 1) albumItems else emptyList()
            )
            if (obj.optBoolean("isUgoira", false)) {
                MediaMetaRegistry.registerQualityBadge(id, "UGOIRA")
            } else if (isFanbox) {
                MediaMetaRegistry.registerQualityBadge(id, "FANBOX")
            }

            posts.add(
                Gif(
                    id = id,
                    title = title.ifEmpty { if (isFanbox) "FANBOX" else "Pixiv" },
                    author = author,
                    subreddit = if (isFanbox) "FANBOX" else "Pixiv",
                    upvotes = upvotes,
                    width = width,
                    height = height,
                    mediaType = if (isVideo) "video" else "image",
                    mediaUrl = mediaUrl,
                    muxedUrl = if (isVideo) mediaUrl else null,
                    muxedUrlHd = if (isVideo) mediaUrl else null,
                    posterUrl = posterUrl,
                    thumbnailUrl = thumbUrl,
                    sourceUrl = sourceUrl,
                    permalink = permalink,
                    createdUtc = createdUtc
                )
            )
        }
        return GoonedFeedResponse(posts = posts, after = nextCursor)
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
            // Top bar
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
                        .clickable { manualMode = !manualMode }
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
                        onClick = { saveAndFinish(capturedPhp, capturedFanbox) },
                        colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF0096FA)),
                        contentPadding = PaddingValues(horizontal = 12.dp, vertical = 4.dp),
                        shape = RoundedCornerShape(999.dp)
                    ) {
                        Text("Done", color = Color.White, fontSize = 12.sp, fontWeight = FontWeight.Bold)
                    }
                }
            }

            if (manualMode) {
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
                        onValueChange = { phpInput = it },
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
                        onValueChange = { fanboxInput = it },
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
                        onClick = { saveAndFinish(phpInput, fanboxInput) },
                        enabled = phpInput.trim().isNotEmpty() || fanboxInput.trim().isNotEmpty(),
                        colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF0096FA)),
                        shape = RoundedCornerShape(999.dp),
                        modifier = Modifier.fillMaxWidth().height(46.dp)
                    ) {
                        Text("Save & Connect", color = Color.White, fontWeight = FontWeight.Bold)
                    }
                }
            } else {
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
                                    if (php.isNotEmpty() && capturedPhp != php) {
                                        capturedPhp = php
                                        phpInput = php
                                        if (!hoppedToFanbox) {
                                            hoppedToFanbox = true
                                            statusText = "Pixiv connected! Capturing FANBOX session..."
                                            view?.loadUrl("https://www.fanbox.cc/")
                                        }
                                    }
                                    val fb = extractCookieValue(c.getCookie("https://www.fanbox.cc"), "FANBOXSESSID")
                                    if (fb.isNotEmpty()) {
                                        capturedFanbox = fb
                                        fanboxInput = fb
                                        if (capturedPhp.isNotEmpty()) {
                                            statusText = "Pixiv & FANBOX connected!"
                                            saveAndFinish(capturedPhp, capturedFanbox)
                                        }
                                    }
                                }
                            }
                            webViewRef = this
                            loadUrl("https://accounts.pixiv.net/login")
                        }
                    },
                    modifier = Modifier.fillMaxSize()
                )
            }
        }
    }
}
