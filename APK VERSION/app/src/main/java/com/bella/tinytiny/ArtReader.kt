package com.bella.tinytiny

import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.grid.rememberLazyGridState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowLeft
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import coil.Coil
import coil.compose.AsyncImage
import coil.request.ImageRequest
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.Request
import org.json.JSONArray
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale

// ---------------------------------------------------------------------------
// Data Models
// ---------------------------------------------------------------------------

data class ArtSourceInfo(
    val id: String,
    val name: String,
    val version: String,
    val lang: String = "Multi-Language",
    val accentColor: Color,
    val badgeText: String,
    val nsfw: Boolean = true,
    val iconUrl: String = ""
)

data class ArtGalleryItem(
    val id: String,
    val source: String,
    val title: String,
    val coverUrl: String,
    val artist: String = "",
    val lang: String = "en",
    val pages: Int = 0,
    val tags: List<String> = emptyList()
) {
    val compositeKey: String get() = "$source:$id"
}

data class ArtGalleryDetail(
    val id: String,
    val source: String,
    val title: String,
    val coverUrl: String,
    val artist: String = "",
    val lang: String = "en",
    val pages: Int = 0,
    val tags: List<String> = emptyList(),
    val imageUrls: List<String> = emptyList(),
    val status: String = "Completed",
    val sourceUrl: String = ""
) {
    val compositeKey: String get() = "$source:$id"

    fun toItem(): ArtGalleryItem = ArtGalleryItem(
        id = id,
        source = source,
        title = title,
        coverUrl = coverUrl,
        artist = artist,
        lang = lang,
        pages = pages.coerceAtLeast(imageUrls.size),
        tags = tags
    )
}

data class ArtHistoryEntry(
    val id: String,
    val source: String,
    val title: String,
    val coverUrl: String,
    val artist: String = "",
    val lang: String = "en",
    val totalPages: Int = 0,
    val lastPage: Int = 1,
    val updatedAtMs: Long = System.currentTimeMillis()
) {
    val compositeKey: String get() = "$source:$id"

    fun toItem(): ArtGalleryItem = ArtGalleryItem(
        id = id,
        source = source,
        title = title,
        coverUrl = coverUrl,
        artist = artist,
        lang = lang,
        pages = totalPages
    )
}

enum class ArtReaderMode(val key: String, val label: String, val shortLabel: String) {
    VERTICAL("vertical", "Vertical", "Vert"),
    RTL("rtl", "Right-to-Left", "RTL"),
    LTR("ltr", "Left-to-Right", "LTR");

    companion object {
        fun fromKey(raw: String?): ArtReaderMode = entries.firstOrNull { it.key == raw } ?: VERTICAL
    }
}

private enum class ArtDockTab(val label: String) {
    LIBRARY("Library"),
    HOME("Home"),
    HISTORY("History"),
    SETTINGS("Settings")
}

private fun artSourceLogoResOrNull(sourceId: String): Int? = when (sourceId.lowercase().replace("-", "")) {
    "nhentai" -> R.drawable.ic_art_nhentai
    "ehentai" -> R.drawable.ic_art_ehentai
    "hitomi" -> R.drawable.ic_art_hitomi
    "hentaifox" -> R.drawable.ic_art_hentaifox
    "asmhentai" -> R.drawable.ic_art_asmhentai
    else -> null
}

@Composable
private fun ArtSourceLogo(
    sourceId: String,
    contentDescription: String,
    size: Dp,
    cornerRadius: Dp = 10.dp,
    iconUrl: String = ""
) {
    val localRes = artSourceLogoResOrNull(sourceId)
    if (localRes != null) {
        Image(
            painter = painterResource(localRes),
            contentDescription = contentDescription,
            contentScale = ContentScale.Crop,
            modifier = Modifier
                .size(size)
                .clip(RoundedCornerShape(cornerRadius))
        )
        return
    }
    val meta = remember(sourceId) { ArtAPI.sourceMeta(sourceId) }
    val resolvedIcon = iconUrl.ifBlank { meta.iconUrl }
    if (resolvedIcon.isNotBlank()) {
        val ctx = LocalContext.current
        Box(
            modifier = Modifier
                .size(size)
                .clip(RoundedCornerShape(cornerRadius))
                .background(meta.accentColor.copy(alpha = 0.22f)),
            contentAlignment = Alignment.Center
        ) {
            AsyncImage(
                model = ArtAPI.imageRequest(ctx, resolvedIcon),
                contentDescription = contentDescription,
                contentScale = ContentScale.Crop,
                modifier = Modifier.fillMaxSize()
            )
        }
    } else {
        Box(
            modifier = Modifier
                .size(size)
                .clip(RoundedCornerShape(cornerRadius))
                .background(meta.accentColor),
            contentAlignment = Alignment.Center
        ) {
            Text(
                text = meta.badgeText.take(3),
                color = Color.White,
                fontWeight = FontWeight.Bold,
                fontSize = (size.value * 0.34f).coerceIn(8f, 15f).sp,
                maxLines = 1
            )
        }
    }
}

// ---------------------------------------------------------------------------
// Persistent Store (SharedPreferences JSON)
// ---------------------------------------------------------------------------

object ArtStore {
    private const val PREFS_NAME = "feedfap_art_reader_v1"
    private const val KEY_LIBRARY = "library_json"
    private const val KEY_HISTORY = "history_json"
    private const val KEY_DISABLED = "disabled_sources"
    private const val KEY_READER_MODE = "reader_mode"
    private const val KEY_LANG = "preferred_lang"

    private val prefs by lazy {
        FapFeedApplication.instance.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    }

    private val _library = MutableStateFlow<List<ArtGalleryItem>>(loadLibrary())
    val library: StateFlow<List<ArtGalleryItem>> = _library.asStateFlow()

    private val _history = MutableStateFlow<List<ArtHistoryEntry>>(loadHistory())
    val history: StateFlow<List<ArtHistoryEntry>> = _history.asStateFlow()

    private val _disabledSources = MutableStateFlow<Set<String>>(loadDisabledSources())
    val disabledSources: StateFlow<Set<String>> = _disabledSources.asStateFlow()

    private val _readerMode = MutableStateFlow(ArtReaderMode.fromKey(prefs.getString(KEY_READER_MODE, "vertical")))
    val readerMode: StateFlow<ArtReaderMode> = _readerMode.asStateFlow()

    private val _preferredLang = MutableStateFlow(prefs.getString(KEY_LANG, "all") ?: "all")
    val preferredLang: StateFlow<String> = _preferredLang.asStateFlow()

    fun isBookmarked(source: String, id: String): Boolean =
        _library.value.any { it.source.equals(source, true) && it.id == id }

    fun toggleBookmark(item: ArtGalleryItem) {
        val cur = _library.value.toMutableList()
        val idx = cur.indexOfFirst { it.source.equals(item.source, true) && it.id == item.id }
        if (idx >= 0) cur.removeAt(idx) else cur.add(0, item)
        _library.value = cur
        saveLibrary(cur)
    }

    fun lastPageFor(source: String, id: String): Int =
        _history.value.firstOrNull { it.source.equals(source, true) && it.id == id }?.lastPage ?: 0

    fun recordProgress(detail: ArtGalleryDetail, pageNumber1Based: Int) {
        val total = detail.imageUrls.size.coerceAtLeast(detail.pages).coerceAtLeast(1)
        val clamped = pageNumber1Based.coerceIn(1, total)
        val entry = ArtHistoryEntry(
            id = detail.id,
            source = detail.source,
            title = detail.title,
            coverUrl = detail.coverUrl,
            artist = detail.artist,
            lang = detail.lang,
            totalPages = total,
            lastPage = clamped,
            updatedAtMs = System.currentTimeMillis()
        )
        val next = listOf(entry) + _history.value.filterNot { it.source.equals(detail.source, true) && it.id == detail.id }
        val trimmed = next.take(150)
        _history.value = trimmed
        saveHistory(trimmed)
    }

    fun clearHistory() {
        _history.value = emptyList()
        prefs.edit().remove(KEY_HISTORY).apply()
    }

    fun setSourceEnabled(sourceId: String, enabled: Boolean) {
        val next = _disabledSources.value.toMutableSet()
        if (enabled) next.remove(sourceId.lowercase()) else next.add(sourceId.lowercase())
        _disabledSources.value = next
        prefs.edit().putStringSet(KEY_DISABLED, next).apply()
    }

    fun isSourceEnabled(sourceId: String): Boolean =
        sourceId.lowercase() !in _disabledSources.value

    fun setReaderMode(mode: ArtReaderMode) {
        _readerMode.value = mode
        prefs.edit().putString(KEY_READER_MODE, mode.key).apply()
    }

    fun setPreferredLang(lang: String) {
        _preferredLang.value = lang
        prefs.edit().putString(KEY_LANG, lang).apply()
    }

    private fun loadDisabledSources(): Set<String> =
        prefs.getStringSet(KEY_DISABLED, emptySet())?.map { it.lowercase() }?.toSet() ?: emptySet()

    private fun loadLibrary(): List<ArtGalleryItem> {
        val raw = prefs.getString(KEY_LIBRARY, null) ?: return emptyList()
        return try {
            val arr = JSONArray(raw)
            (0 until arr.length()).mapNotNull { i ->
                val o = arr.optJSONObject(i) ?: return@mapNotNull null
                val id = o.optString("id").takeIf { it.isNotBlank() } ?: return@mapNotNull null
                val source = o.optString("source").takeIf { it.isNotBlank() } ?: return@mapNotNull null
                val tags = mutableListOf<String>()
                o.optJSONArray("tags")?.let { ta ->
                    for (j in 0 until ta.length()) ta.optString(j).takeIf { it.isNotBlank() }?.let { tags.add(it) }
                }
                ArtGalleryItem(
                    id = id,
                    source = source,
                    title = o.optString("title", "Untitled"),
                    coverUrl = o.optString("coverUrl", ""),
                    artist = o.optString("artist", ""),
                    lang = o.optString("lang", "en"),
                    pages = o.optInt("pages", 0),
                    tags = tags
                )
            }
        } catch (_: Throwable) {
            emptyList()
        }
    }

    private fun saveLibrary(list: List<ArtGalleryItem>) {
        val arr = JSONArray()
        for (item in list) {
            arr.put(
                JSONObject().apply {
                    put("id", item.id)
                    put("source", item.source)
                    put("title", item.title)
                    put("coverUrl", item.coverUrl)
                    put("artist", item.artist)
                    put("lang", item.lang)
                    put("pages", item.pages)
                    put("tags", JSONArray(item.tags))
                }
            )
        }
        prefs.edit().putString(KEY_LIBRARY, arr.toString()).apply()
    }

    private fun loadHistory(): List<ArtHistoryEntry> {
        val raw = prefs.getString(KEY_HISTORY, null) ?: return emptyList()
        return try {
            val arr = JSONArray(raw)
            (0 until arr.length()).mapNotNull { i ->
                val o = arr.optJSONObject(i) ?: return@mapNotNull null
                val id = o.optString("id").takeIf { it.isNotBlank() } ?: return@mapNotNull null
                val source = o.optString("source").takeIf { it.isNotBlank() } ?: return@mapNotNull null
                ArtHistoryEntry(
                    id = id,
                    source = source,
                    title = o.optString("title", "Untitled"),
                    coverUrl = o.optString("coverUrl", ""),
                    artist = o.optString("artist", ""),
                    lang = o.optString("lang", "en"),
                    totalPages = o.optInt("totalPages", 0),
                    lastPage = o.optInt("lastPage", 1),
                    updatedAtMs = o.optLong("updatedAtMs", System.currentTimeMillis())
                )
            }
        } catch (_: Throwable) {
            emptyList()
        }
    }

    private fun saveHistory(list: List<ArtHistoryEntry>) {
        val arr = JSONArray()
        for (e in list) {
            arr.put(
                JSONObject().apply {
                    put("id", e.id)
                    put("source", e.source)
                    put("title", e.title)
                    put("coverUrl", e.coverUrl)
                    put("artist", e.artist)
                    put("lang", e.lang)
                    put("totalPages", e.totalPages)
                    put("lastPage", e.lastPage)
                    put("updatedAtMs", e.updatedAtMs)
                }
            )
        }
        prefs.edit().putString(KEY_HISTORY, arr.toString()).apply()
    }
}

// ---------------------------------------------------------------------------
// API Client
// ---------------------------------------------------------------------------

object ArtAPI {
    private val client = FapFeedApplication.sharedHttpClient

    val defaultSources: List<ArtSourceInfo> = listOf(
        ArtSourceInfo("nhentai", "nhentai", "v17", "Multi-Language", Color(0xFFED2553), "NH"),
        ArtSourceInfo("ehentai", "E-Hentai", "v2", "Multi-Language", Color(0xFF8B5CF6), "EH"),
        ArtSourceInfo("hitomi", "Hitomi", "v2", "Multi-Language", Color(0xFF0EA5E9), "HI"),
        ArtSourceInfo("hentaifox", "HentaiFox", "v3", "Multi-Language", Color(0xFFF97316), "HF"),
        ArtSourceInfo("asmhentai", "ASMHentai", "v2", "Multi-Language", Color(0xFF10B981), "AS")
    )

    @Volatile
    private var cachedSources: List<ArtSourceInfo> = defaultSources

    private fun parseHexColor(hex: String, fallback: Color): Color {
        val clean = hex.trim()
        if (!clean.startsWith("#")) return fallback
        return try {
            Color(android.graphics.Color.parseColor(clean))
        } catch (_: Throwable) {
            fallback
        }
    }

    fun sourceMeta(sourceId: String): ArtSourceInfo {
        val lower = sourceId.lowercase().replace("-", "")
        return cachedSources.firstOrNull { it.id.lowercase().replace("-", "") == lower || it.name.lowercase().replace("-", "") == lower }
            ?: defaultSources.firstOrNull { it.id == lower || it.name.lowercase().replace("-", "") == lower }
            ?: ArtSourceInfo(sourceId, sourceId, "v1", "Multi-Language", Theme.accentBright, sourceId.take(2).uppercase())
    }

    private fun normalizeImageUrl(raw: String): String {
        val t = raw.trim()
        return when {
            t.startsWith("http://") || t.startsWith("https://") -> t
            t.startsWith("//") -> "https:$t"
            t.startsWith("/") -> "${LicenseManager.DEFAULT_SERVER_URL}$t"
            else -> t
        }
    }

    private fun parseGalleryItem(o: JSONObject, fallbackSource: String): ArtGalleryItem? {
        val id = o.opt("id")?.toString()?.trim()?.takeIf { it.isNotEmpty() && it != "null" } ?: return null
        val src = o.optString("source").ifBlank { fallbackSource }.ifBlank { "nhentai" }
        val title = o.optString("title").ifBlank { o.optString("name", "Untitled") }.trim()
        val cover = normalizeImageUrl(
            o.optString("coverUrl")
                .ifBlank { o.optString("cover") }
                .ifBlank { o.optString("thumbUrl") }
                .ifBlank { o.optString("thumbnail") }
        )
        val artist = o.optString("artist")
            .ifBlank { o.optString("author") }
            .ifBlank { o.optString("uploader") }
            .takeIf { it != "null" }
            .orEmpty()
        val lang = o.optString("lang").ifBlank { o.optString("language", "en") }.takeIf { it != "null" } ?: "en"
        val pages = o.optInt("pages", o.optInt("pagesCount", o.optInt("pageCount", o.optInt("numPages", 0))))
        val tags = mutableListOf<String>()
        o.optJSONArray("tags")?.let { ta ->
            for (i in 0 until ta.length()) {
                val v = ta.opt(i)
                val name = when (v) {
                    is JSONObject -> v.optString("name").ifBlank { v.optString("label") }
                    else -> v?.toString().orEmpty()
                }.trim()
                if (name.isNotEmpty() && name != "null") tags.add(name)
            }
        }
        return ArtGalleryItem(
            id = id,
            source = src,
            title = title,
            coverUrl = cover,
            artist = artist,
            lang = lang,
            pages = pages,
            tags = tags.distinct()
        )
    }

    private suspend fun getJson(path: String, params: Map<String, String> = emptyMap()): JSONObject? =
        withContext(Dispatchers.IO) {
            try {
                val base = "${LicenseManager.DEFAULT_SERVER_URL}$path".toHttpUrlOrNull() ?: return@withContext null
                val ub = base.newBuilder()
                for ((k, v) in params) {
                    if (v.isNotEmpty()) ub.addQueryParameter(k, v)
                }
                val req = Request.Builder()
                    .url(ub.build())
                    .header("User-Agent", Config.userAgent)
                    .header("Accept", "application/json")
                    .build()
                client.newCall(req).execute().use { resp ->
                    if (!resp.isSuccessful) return@withContext null
                    val raw = resp.body?.string().orEmpty().trim()
                    if (raw.startsWith("{")) JSONObject(raw) else null
                }
            } catch (_: Throwable) {
                null
            }
        }

    suspend fun fetchSources(): List<ArtSourceInfo> {
        val json = getJson("/v1/art/sources") ?: return cachedSources
        val arr = json.optJSONArray("sources") ?: json.optJSONArray("items") ?: return cachedSources
        val parsed = (0 until arr.length()).mapNotNull { i ->
            val o = arr.optJSONObject(i) ?: return@mapNotNull null
            val id = o.optString("id").trim().takeIf { it.isNotEmpty() } ?: return@mapNotNull null
            val fallback = sourceMeta(id)
            val iconUrl = normalizeImageUrl(o.optString("iconUrl").takeIf { it != "null" }.orEmpty())
            val accent = parseHexColor(o.optString("accentHex"), fallback.accentColor)
            val badge = o.optString("badge").ifBlank { fallback.badgeText }
            ArtSourceInfo(
                id = id,
                name = o.optString("name").ifBlank { fallback.name },
                version = o.optString("version").ifBlank { fallback.version }.let { if (it.startsWith("v")) it else "v$it" },
                lang = o.optString("lang").ifBlank { o.optString("subtitle").ifBlank { o.optString("language", fallback.lang) } },
                accentColor = accent,
                badgeText = badge,
                nsfw = o.optBoolean("nsfw", true),
                iconUrl = iconUrl
            )
        }
        if (parsed.isNotEmpty()) cachedSources = parsed
        return parsed.ifEmpty { cachedSources }
    }

    suspend fun browse(
        source: String,
        sort: String = "latest",
        page: Int = 1,
        lang: String = "all",
        query: String = ""
    ): Pair<List<ArtGalleryItem>, Boolean> {
        val params = mutableMapOf(
            "source" to source,
            "sort" to sort,
            "page" to page.toString()
        )
        if (lang.isNotEmpty() && lang != "all") params["lang"] = lang
        if (query.isNotBlank()) params["q"] = query.trim()

        val json = getJson("/v1/art/browse", params) ?: return emptyList<ArtGalleryItem>() to false
        val arr = json.optJSONArray("items")
            ?: json.optJSONArray("galleries")
            ?: json.optJSONArray("results")
            ?: return emptyList<ArtGalleryItem>() to false
        val items = (0 until arr.length()).mapNotNull { i ->
            arr.optJSONObject(i)?.let { parseGalleryItem(it, source) }
        }
        val hasMore = json.optBoolean("hasMore", items.size >= 12)
        return items to hasMore
    }

    suspend fun globalSearch(
        query: String,
        sources: List<String>,
        lang: String = "all"
    ): Map<String, List<ArtGalleryItem>> {
        if (query.isBlank()) return emptyMap()
        val params = mutableMapOf(
            "q" to query.trim(),
            "sources" to sources.joinToString(",")
        )
        if (lang.isNotEmpty() && lang != "all") params["lang"] = lang
        val json = getJson("/v1/art/search", params) ?: return emptyMap()

        val out = LinkedHashMap<String, List<ArtGalleryItem>>()
        val resultsObj = json.optJSONObject("results")
        if (resultsObj != null) {
            val keys = resultsObj.keys()
            while (keys.hasNext()) {
                val srcKey = keys.next()
                val arr = resultsObj.optJSONArray(srcKey) ?: continue
                val list = (0 until arr.length()).mapNotNull { i ->
                    arr.optJSONObject(i)?.let { parseGalleryItem(it, srcKey) }
                }
                if (list.isNotEmpty()) out[srcKey] = list
            }
            return out
        }

        val groupsArr = json.optJSONArray("groups") ?: json.optJSONArray("sources")
        if (groupsArr != null) {
            for (i in 0 until groupsArr.length()) {
                val g = groupsArr.optJSONObject(i) ?: continue
                val srcKey = g.optString("source").ifBlank { g.optString("id") }
                if (srcKey.isBlank()) continue
                val arr = g.optJSONArray("items") ?: g.optJSONArray("results") ?: continue
                val list = (0 until arr.length()).mapNotNull { j ->
                    arr.optJSONObject(j)?.let { parseGalleryItem(it, srcKey) }
                }
                if (list.isNotEmpty()) out[srcKey] = list
            }
            return out
        }

        val flatArr = json.optJSONArray("items") ?: return emptyMap()
        val grouped = LinkedHashMap<String, MutableList<ArtGalleryItem>>()
        for (i in 0 until flatArr.length()) {
            val item = flatArr.optJSONObject(i)?.let { parseGalleryItem(it, "nhentai") } ?: continue
            grouped.getOrPut(item.source) { mutableListOf() }.add(item)
        }
        return grouped
    }

    suspend fun fetchDetail(source: String, id: String): ArtGalleryDetail? {
        val json = getJson("/v1/art/detail", mapOf("source" to source, "id" to id)) ?: return null
        val root = json.optJSONObject("detail") ?: json.optJSONObject("gallery") ?: json
        val item = parseGalleryItem(root, source) ?: return null
        val urls = mutableListOf<String>()
        val pagesArr = root.optJSONArray("pageUrls")
            ?: root.optJSONArray("imageUrls")
            ?: root.optJSONArray("images")
            ?: root.optJSONArray("pages")
        if (pagesArr != null) {
            for (i in 0 until pagesArr.length()) {
                val v = pagesArr.opt(i)
                val rawUrl = when (v) {
                    is JSONObject -> v.optString("url").ifBlank { v.optString("src") }
                    else -> v?.toString().orEmpty()
                }.trim()
                if (rawUrl.isNotEmpty() && rawUrl != "null") {
                    urls.add(normalizeImageUrl(rawUrl))
                }
            }
        }
        return ArtGalleryDetail(
            id = item.id,
            source = item.source,
            title = item.title,
            coverUrl = item.coverUrl,
            artist = item.artist,
            lang = item.lang,
            pages = item.pages.coerceAtLeast(urls.size),
            tags = item.tags,
            imageUrls = urls,
            status = root.optString("status").ifBlank { "Completed" },
            sourceUrl = root.optString("sourceUrl").ifBlank { root.optString("url") }
        )
    }

    fun imageRequest(ctx: Context, url: String): ImageRequest {
        val b = ImageRequest.Builder(ctx)
            .data(url)
            .crossfade(true)
            .addHeader("User-Agent", Config.userAgent)
        val headers = MediaHeaders.headers(url)
        headers["Referer"]?.let { b.addHeader("Referer", it) }
        return b.build()
    }
}

// ---------------------------------------------------------------------------
// Root Mini-App Shell
// ---------------------------------------------------------------------------

@Composable
fun ArtReaderApp(onExit: () -> Unit) {
    var activeTab by remember { mutableStateOf(ArtDockTab.HOME) }
    var sources by remember { mutableStateOf(ArtAPI.defaultSources) }
    var showGlobalSearch by remember { mutableStateOf(false) }
    var globalSearchSeed by remember { mutableStateOf("") }
    var openSource by remember { mutableStateOf<Pair<ArtSourceInfo, String>?>(null) }
    var openGallery by remember { mutableStateOf<ArtGalleryItem?>(null) }
    var readingSession by remember { mutableStateOf<Pair<ArtGalleryDetail, Int>?>(null) }

    LaunchedEffect(Unit) {
        sources = ArtAPI.fetchSources()
    }

    BackHandler {
        when {
            readingSession != null -> readingSession = null
            openGallery != null -> openGallery = null
            openSource != null -> openSource = null
            showGlobalSearch -> showGlobalSearch = false
            else -> onExit()
        }
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(Color(0xFF0A0A0D))
            .clickable(
                interactionSource = remember { MutableInteractionSource() },
                indication = null
            ) {}
    ) {
        when {
            readingSession != null -> {
                val (detail, startPage) = readingSession!!
                ArtReaderScreen(
                    detail = detail,
                    initialPageIndex = startPage,
                    onClose = { readingSession = null }
                )
            }
            openGallery != null -> {
                ArtGalleryDetailScreen(
                    item = openGallery!!,
                    onBack = { openGallery = null },
                    onStartReading = { detail, pageIdx ->
                        readingSession = detail to pageIdx
                    },
                    onSearchTag = { tag ->
                        openGallery = null
                        openSource = null
                        globalSearchSeed = tag
                        showGlobalSearch = true
                    }
                )
            }
            openSource != null -> {
                val (srcInfo, initialQuery) = openSource!!
                ArtSourceGridScreen(
                    source = srcInfo,
                    initialQuery = initialQuery,
                    onBack = { openSource = null },
                    onOpenGallery = { openGallery = it }
                )
            }
            showGlobalSearch -> {
                ArtGlobalSearchScreen(
                    sources = sources,
                    initialQuery = globalSearchSeed,
                    onBack = { showGlobalSearch = false },
                    onOpenGallery = { openGallery = it },
                    onViewMore = { srcInfo, q ->
                        openSource = srcInfo to q
                    }
                )
            }
            else -> {
                when (activeTab) {
                    ArtDockTab.LIBRARY -> ArtLibraryTab(
                        onExitFeed = onExit,
                        onOpenGallery = { openGallery = it }
                    )
                    ArtDockTab.HOME -> ArtHomeTab(
                        sources = sources,
                        onExitFeed = onExit,
                        onSelectSource = { openSource = it to "" }
                    )
                    ArtDockTab.HISTORY -> ArtHistoryTab(
                        onExitFeed = onExit,
                        onOpenGallery = { openGallery = it }
                    )
                    ArtDockTab.SETTINGS -> ArtSettingsTab(
                        sources = sources,
                        onExitFeed = onExit
                    )
                }

                ArtFloatingDock(
                    activeTab = activeTab,
                    onSelectTab = { activeTab = it },
                    onOpenSearch = {
                        globalSearchSeed = ""
                        showGlobalSearch = true
                    },
                    modifier = Modifier.align(Alignment.BottomCenter)
                )
            }
        }
    }
}

// ---------------------------------------------------------------------------
// Shared Top Bar & Floating Dock (Aidoku Aesthetic)
// ---------------------------------------------------------------------------

@Composable
private fun ArtTopBar(
    title: String,
    subtitle: String? = null,
    onExitFeed: () -> Unit,
    trailing: (@Composable () -> Unit)? = null
) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier
            .fillMaxWidth()
            .statusBarsPadding()
            .padding(horizontal = 16.dp, vertical = 12.dp)
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(3.dp),
            modifier = Modifier
                .clip(CircleShape)
                .background(Color.White.copy(alpha = 0.08f))
                .border(0.6.dp, Color.White.copy(alpha = 0.12f), CircleShape)
                .clickable { onExitFeed() }
                .padding(horizontal = 10.dp, vertical = 6.dp)
        ) {
            Icon(
                imageVector = Icons.AutoMirrored.Filled.KeyboardArrowLeft,
                contentDescription = "Back to Feed",
                tint = Color.White,
                modifier = Modifier.size(16.dp)
            )
            Text("Feed", color = Color.White, fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
        }
        Spacer(Modifier.width(12.dp))
        Column(modifier = Modifier.weight(1f)) {
            Text(
                text = title,
                color = Color.White,
                fontSize = 22.sp,
                fontWeight = FontWeight.Bold,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
            if (!subtitle.isNullOrEmpty()) {
                Text(subtitle, color = Theme.textSecondary, fontSize = 12.sp, maxLines = 1)
            }
        }
        trailing?.invoke()
    }
}

@Composable
private fun ArtFloatingDock(
    activeTab: ArtDockTab,
    onSelectTab: (ArtDockTab) -> Unit,
    onOpenSearch: () -> Unit,
    modifier: Modifier = Modifier
) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
        modifier = modifier
            .navigationBarsPadding()
            .padding(horizontal = 16.dp, vertical = 12.dp)
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceEvenly,
            modifier = Modifier
                .weight(1f)
                .height(56.dp)
                .clip(CircleShape)
                .background(Color(0xE816161C))
                .border(0.75.dp, Color.White.copy(alpha = 0.12f), CircleShape)
                .padding(horizontal = 8.dp, vertical = 4.dp)
        ) {
            ArtDockButton(Icons.Default.CollectionsBookmark, "Library", activeTab == ArtDockTab.LIBRARY) {
                onSelectTab(ArtDockTab.LIBRARY)
            }
            ArtDockButton(Icons.Default.Home, "Home", activeTab == ArtDockTab.HOME) {
                onSelectTab(ArtDockTab.HOME)
            }
            ArtDockButton(Icons.Default.History, "History", activeTab == ArtDockTab.HISTORY) {
                onSelectTab(ArtDockTab.HISTORY)
            }
            ArtDockButton(Icons.Default.Settings, "Settings", activeTab == ArtDockTab.SETTINGS) {
                onSelectTab(ArtDockTab.SETTINGS)
            }
        }

        // Separate circular Search orb on the right (matching Aidoku!)
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .size(56.dp)
                .clip(CircleShape)
                .background(Color(0xE816161C))
                .border(0.75.dp, Color.White.copy(alpha = 0.14f), CircleShape)
                .clickable { onOpenSearch() }
        ) {
            Icon(
                imageVector = Icons.Default.Search,
                contentDescription = "Global Search",
                tint = Color.White,
                modifier = Modifier.size(22.dp)
            )
        }
    }
}

@Composable
private fun RowScope.ArtDockButton(
    icon: ImageVector,
    label: String,
    active: Boolean,
    onClick: () -> Unit
) {
    val tint = if (active) Theme.accentBright else Color.White.copy(alpha = 0.58f)
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center,
        modifier = Modifier
            .weight(1f)
            .fillMaxHeight()
            .padding(vertical = 2.dp, horizontal = 2.dp)
            .clip(CircleShape)
            .background(if (active) Color.White.copy(alpha = 0.10f) else Color.Transparent)
            .clickable { onClick() }
    ) {
        Icon(icon, contentDescription = label, tint = tint, modifier = Modifier.size(17.dp))
        Spacer(Modifier.height(1.dp))
        Text(
            text = label,
            color = tint,
            fontSize = 9.5.sp,
            lineHeight = 11.sp,
            fontWeight = if (active) FontWeight.SemiBold else FontWeight.Medium,
            maxLines = 1
        )
    }
}

@Composable
private fun ArtCoverCard(
    item: ArtGalleryItem,
    onClick: () -> Unit,
    modifier: Modifier = Modifier
) {
    val ctx = LocalContext.current
    val req = remember(item.coverUrl) { ArtAPI.imageRequest(ctx, item.coverUrl) }

    Column(
        modifier = modifier
            .clip(RoundedCornerShape(12.dp))
            .clickable { onClick() }
    ) {
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .aspectRatio(0.70f)
                .clip(RoundedCornerShape(12.dp))
                .background(Color(0xFF17171E))
                .border(0.6.dp, Color.White.copy(alpha = 0.08f), RoundedCornerShape(12.dp))
        ) {
            if (item.coverUrl.isNotBlank()) {
                AsyncImage(
                    model = req,
                    contentDescription = item.title,
                    contentScale = ContentScale.Crop,
                    modifier = Modifier.fillMaxSize()
                )
            }
            Box(
                modifier = Modifier
                    .align(Alignment.BottomCenter)
                    .fillMaxWidth()
                    .height(64.dp)
                    .background(Brush.verticalGradient(listOf(Color.Transparent, Color.Black.copy(alpha = 0.85f))))
            )
            Text(
                text = item.title,
                color = Color.White,
                fontSize = 11.5.sp,
                fontWeight = FontWeight.SemiBold,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
                lineHeight = 14.sp,
                modifier = Modifier
                    .align(Alignment.BottomStart)
                    .padding(7.dp)
            )
        }
    }
}

// ---------------------------------------------------------------------------
// 1. Library Tab
// ---------------------------------------------------------------------------

@Composable
private fun ArtLibraryTab(
    onExitFeed: () -> Unit,
    onOpenGallery: (ArtGalleryItem) -> Unit
) {
    val library by ArtStore.library.collectAsState()

    Column(modifier = Modifier.fillMaxSize()) {
        ArtTopBar(
            title = "Library",
            subtitle = if (library.isEmpty()) null else "${library.size} saved",
            onExitFeed = onExitFeed
        )
        if (library.isEmpty()) {
            Box(modifier = Modifier.fillMaxSize().padding(32.dp), contentAlignment = Alignment.Center) {
                Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Icon(Icons.Default.CollectionsBookmark, contentDescription = null, tint = Color.White.copy(0.28f), modifier = Modifier.size(44.dp))
                    Text("Your Library is Empty", color = Color.White, fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
                    Text("Bookmark galleries from Home or Search to save them here.", color = Theme.textSecondary, fontSize = 13.sp)
                }
            }
        } else {
            LazyVerticalGrid(
                columns = GridCells.Fixed(3),
                contentPadding = PaddingValues(start = 14.dp, end = 14.dp, top = 4.dp, bottom = 104.dp),
                horizontalArrangement = Arrangement.spacedBy(10.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp),
                modifier = Modifier.fillMaxSize()
            ) {
                items(library, key = { it.compositeKey }) { item ->
                    ArtCoverCard(item = item, onClick = { onOpenGallery(item) })
                }
            }
        }
    }
}

// ---------------------------------------------------------------------------
// 2. Home Tab (Clean Source List)
// ---------------------------------------------------------------------------

@Composable
private fun ArtHomeTab(
    sources: List<ArtSourceInfo>,
    onExitFeed: () -> Unit,
    onSelectSource: (ArtSourceInfo) -> Unit
) {
    val disabled by ArtStore.disabledSources.collectAsState()
    val enabledSources = remember(sources, disabled) {
        sources.filterNot { it.id.lowercase() in disabled }
    }

    Column(modifier = Modifier.fillMaxSize()) {
        ArtTopBar(title = "Home", onExitFeed = onExitFeed)

        LazyColumn(
            contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = 6.dp, bottom = 104.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
            modifier = Modifier.fillMaxSize()
        ) {
            item {
                Text(
                    "INSTALLED SOURCES",
                    color = Theme.textSecondary,
                    fontSize = 11.5.sp,
                    fontWeight = FontWeight.Bold,
                    modifier = Modifier.padding(bottom = 2.dp)
                )
            }
            if (enabledSources.isEmpty()) {
                item {
                    Text(
                        "All sources are disabled. Re-enable them in Settings.",
                        color = Theme.textSecondary,
                        fontSize = 13.5.sp,
                        modifier = Modifier.padding(vertical = 24.dp)
                    )
                }
            } else {
                items(enabledSources, key = { it.id }) { src ->
                    ArtSourceRow(source = src, onClick = { onSelectSource(src) })
                }
            }
        }
    }
}

@Composable
private fun ArtSourceRow(source: ArtSourceInfo, onClick: () -> Unit) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(16.dp))
            .background(Color.White.copy(alpha = 0.05f))
            .border(0.75.dp, Color.White.copy(alpha = 0.09f), RoundedCornerShape(16.dp))
            .clickable { onClick() }
            .padding(horizontal = 14.dp, vertical = 12.dp)
    ) {
        ArtSourceLogo(sourceId = source.id, contentDescription = source.name, size = 44.dp, cornerRadius = 12.dp)
        Spacer(Modifier.width(14.dp))
        Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(source.name, color = Color.White, fontSize = 15.5.sp, fontWeight = FontWeight.Bold)
                Text(source.version, color = Theme.textSecondary, fontSize = 12.sp, fontWeight = FontWeight.Medium)
            }
            Text(source.lang, color = Theme.textSecondary, fontSize = 12.sp)
        }
        Icon(
            imageVector = Icons.AutoMirrored.Filled.KeyboardArrowRight,
            contentDescription = null,
            tint = Theme.textMuted,
            modifier = Modifier.size(20.dp)
        )
    }
}

// ---------------------------------------------------------------------------
// 3. Source Paginated 3-Column Grid Screen
// ---------------------------------------------------------------------------

@Composable
private fun ArtSourceGridScreen(
    source: ArtSourceInfo,
    initialQuery: String = "",
    onBack: () -> Unit,
    onOpenGallery: (ArtGalleryItem) -> Unit
) {
    val prefLang by ArtStore.preferredLang.collectAsState()
    var sort by remember { mutableStateOf("latest") }
    var lang by remember(prefLang) { mutableStateOf(prefLang) }
    var queryInput by remember(initialQuery) { mutableStateOf(initialQuery) }
    var submittedQuery by remember(initialQuery) { mutableStateOf(initialQuery.trim()) }
    var searchNonce by remember { mutableIntStateOf(0) }
    var items by remember { mutableStateOf<List<ArtGalleryItem>>(emptyList()) }
    var page by remember { mutableIntStateOf(1) }
    var hasMore by remember { mutableStateOf(true) }
    var loading by remember { mutableStateOf(false) }
    var pagingJob by remember { mutableStateOf<Job?>(null) }
    val gridState = rememberLazyGridState()
    val scope = rememberCoroutineScope()

    fun submitSearch(raw: String) {
        pagingJob?.cancel()
        pagingJob = null
        submittedQuery = raw.trim()
        page = 1
        items = emptyList()
        hasMore = true
        searchNonce++
    }

    LaunchedEffect(source.id, sort, lang, submittedQuery, searchNonce) {
        pagingJob?.cancel()
        pagingJob = null
        loading = true
        page = 1
        items = emptyList()
        hasMore = true
        val (fetched, more) = ArtAPI.browse(
            source = source.id,
            sort = sort,
            page = 1,
            lang = lang,
            query = submittedQuery
        )
        items = fetched
        page = 1
        hasMore = more && fetched.isNotEmpty()
        loading = false
    }

    LaunchedEffect(gridState, items.size, loading, hasMore, searchNonce) {
        snapshotFlow { gridState.layoutInfo.visibleItemsInfo.lastOrNull()?.index }
            .collect { last ->
                if (last != null && items.isNotEmpty() && last >= items.size - 6 && !loading && hasMore) {
                    val nextPage = page + 1
                    pagingJob?.cancel()
                    pagingJob = scope.launch {
                        loading = true
                        val (fetched, more) = ArtAPI.browse(
                            source = source.id,
                            sort = sort,
                            page = nextPage,
                            lang = lang,
                            query = submittedQuery
                        )
                        items = (items + fetched).distinctBy { it.compositeKey }
                        page = nextPage
                        hasMore = more && fetched.isNotEmpty()
                        loading = false
                    }
                }
            }
    }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .statusBarsPadding()
            .navigationBarsPadding()
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 10.dp)
        ) {
            IconButton(
                onClick = onBack,
                modifier = Modifier.size(38.dp).clip(CircleShape).background(Color.White.copy(0.08f))
            ) {
                Icon(Icons.AutoMirrored.Filled.KeyboardArrowLeft, contentDescription = "Back", tint = Color.White)
            }
            Spacer(Modifier.width(10.dp))
            ArtSourceLogo(sourceId = source.id, contentDescription = source.name, size = 26.dp, cornerRadius = 7.dp)
            Spacer(Modifier.width(8.dp))
            Text(source.name, color = Color.White, fontSize = 18.sp, fontWeight = FontWeight.Bold, modifier = Modifier.weight(1f))
            ArtFilterChip(if (sort == "latest") "Latest" else "Popular", active = true) {
                sort = if (sort == "latest") "popular" else "latest"
            }
            Spacer(Modifier.width(6.dp))
            val langLabel = when (lang) { "en" -> "EN"; "ja" -> "JA"; "zh" -> "ZH"; else -> "All" }
            ArtFilterChip(langLabel, active = lang != "all") {
                lang = when (lang) { "all" -> "en"; "en" -> "ja"; "ja" -> "zh"; else -> "all" }
            }
        }

        OutlinedTextField(
            value = queryInput,
            onValueChange = { queryInput = it },
            placeholder = { Text("Search ${source.name}...", color = Theme.textMuted, fontSize = 13.5.sp) },
            leadingIcon = {
                IconButton(onClick = { submitSearch(queryInput) }) {
                    Icon(Icons.Default.Search, contentDescription = "Search", tint = Theme.textSecondary, modifier = Modifier.size(18.dp))
                }
            },
            trailingIcon = {
                if (queryInput.isNotEmpty()) {
                    IconButton(onClick = { queryInput = ""; submitSearch("") }) {
                        Icon(Icons.Default.Cancel, contentDescription = "Clear", tint = Theme.textSecondary, modifier = Modifier.size(18.dp))
                    }
                }
            },
            singleLine = true,
            shape = RoundedCornerShape(14.dp),
            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
            keyboardActions = KeyboardActions(onSearch = { submitSearch(queryInput) }),
            colors = OutlinedTextFieldDefaults.colors(
                focusedTextColor = Color.White,
                unfocusedTextColor = Color.White,
                focusedBorderColor = Theme.accentBright,
                unfocusedBorderColor = Color.White.copy(0.12f),
                focusedContainerColor = Color.White.copy(0.05f),
                unfocusedContainerColor = Color.White.copy(0.05f)
            ),
            modifier = Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 4.dp)
        )

        if (loading && items.isEmpty()) {
            Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                CircularProgressIndicator(color = Theme.accentBright, strokeWidth = 2.5.dp)
            }
        } else if (items.isEmpty()) {
            Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                Text("No galleries found.", color = Theme.textSecondary, fontSize = 14.sp)
            }
        } else {
            LazyVerticalGrid(
                state = gridState,
                columns = GridCells.Fixed(3),
                contentPadding = PaddingValues(horizontal = 14.dp, vertical = 10.dp),
                horizontalArrangement = Arrangement.spacedBy(10.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp),
                modifier = Modifier.fillMaxSize()
            ) {
                items(items, key = { it.compositeKey }) { item ->
                    ArtCoverCard(item = item, onClick = { onOpenGallery(item) })
                }
            }
        }
    }
}

@Composable
private fun ArtFilterChip(label: String, active: Boolean, onClick: () -> Unit) {
    Box(
        modifier = Modifier
            .clip(CircleShape)
            .background(if (active) Theme.accent.copy(alpha = 0.24f) else Color.White.copy(alpha = 0.08f))
            .border(0.75.dp, if (active) Theme.accentBright.copy(alpha = 0.6f) else Color.White.copy(alpha = 0.12f), CircleShape)
            .clickable { onClick() }
            .padding(horizontal = 11.dp, vertical = 6.dp)
    ) {
        Text(
            text = label,
            color = if (active) Color.White else Theme.textSecondary,
            fontSize = 12.sp,
            fontWeight = FontWeight.SemiBold
        )
    }
}

// ---------------------------------------------------------------------------
// 4. Global Search View (Search Orb)
// ---------------------------------------------------------------------------

@Composable
private fun ArtGlobalSearchScreen(
    sources: List<ArtSourceInfo>,
    initialQuery: String = "",
    onBack: () -> Unit,
    onOpenGallery: (ArtGalleryItem) -> Unit,
    onViewMore: (ArtSourceInfo, String) -> Unit
) {
    val disabled by ArtStore.disabledSources.collectAsState()
    val prefLang by ArtStore.preferredLang.collectAsState()
    val enabledSources = remember(sources, disabled) { sources.filterNot { it.id.lowercase() in disabled } }

    var query by remember(initialQuery) { mutableStateOf(initialQuery) }
    var submittedQuery by remember(initialQuery) { mutableStateOf(initialQuery.trim()) }
    var searchNonce by remember { mutableIntStateOf(0) }
    var lang by remember(prefLang) { mutableStateOf(prefLang) }
    var selectedSourceId by remember { mutableStateOf<String?>(null) }
    var showLangMenu by remember { mutableStateOf(false) }
    var showSourceMenu by remember { mutableStateOf(false) }
    var searching by remember { mutableStateOf(false) }
    var results by remember { mutableStateOf<Map<String, List<ArtGalleryItem>>>(emptyMap()) }

    fun triggerSearch(raw: String = query) {
        submittedQuery = raw.trim()
        searchNonce++
    }

    LaunchedEffect(submittedQuery, lang, selectedSourceId, searchNonce) {
        if (submittedQuery.isBlank()) {
            results = emptyMap()
            searching = false
            return@LaunchedEffect
        }
        val targetSources = if (selectedSourceId != null) listOf(selectedSourceId!!) else enabledSources.map { it.id }
        searching = true
        results = emptyMap()
        results = ArtAPI.globalSearch(submittedQuery, targetSources, lang)
        searching = false
    }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .statusBarsPadding()
            .navigationBarsPadding()
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 10.dp)
        ) {
            IconButton(
                onClick = onBack,
                modifier = Modifier.size(38.dp).clip(CircleShape).background(Color.White.copy(0.08f))
            ) {
                Icon(Icons.AutoMirrored.Filled.KeyboardArrowLeft, contentDescription = "Back", tint = Color.White)
            }
            Spacer(Modifier.width(8.dp))
            OutlinedTextField(
                value = query,
                onValueChange = { query = it },
                placeholder = { Text("Search all art sources...", color = Theme.textMuted, fontSize = 13.5.sp) },
                leadingIcon = {
                    IconButton(onClick = { triggerSearch() }) {
                        Icon(Icons.Default.Search, contentDescription = "Search", tint = Theme.textSecondary, modifier = Modifier.size(18.dp))
                    }
                },
                trailingIcon = {
                    if (query.isNotEmpty()) {
                        IconButton(onClick = { query = ""; triggerSearch("") }) {
                            Icon(Icons.Default.Cancel, contentDescription = "Clear", tint = Theme.textSecondary, modifier = Modifier.size(18.dp))
                        }
                    }
                },
                singleLine = true,
                shape = CircleShape,
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                keyboardActions = KeyboardActions(onSearch = { triggerSearch() }),
                colors = OutlinedTextFieldDefaults.colors(
                    focusedTextColor = Color.White,
                    unfocusedTextColor = Color.White,
                    focusedBorderColor = Theme.accentBright,
                    unfocusedBorderColor = Color.White.copy(0.14f),
                    focusedContainerColor = Color.White.copy(0.06f),
                    unfocusedContainerColor = Color.White.copy(0.06f)
                ),
                modifier = Modifier.weight(1f)
            )
        }

        // Filter dropdown chips: Languages & Sources
        Row(
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            modifier = Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 4.dp)
        ) {
            Box {
                val langText = when (lang) { "en" -> "English"; "ja" -> "Japanese"; "zh" -> "Chinese"; else -> "Languages" }
                ArtDropdownChip(langText, active = lang != "all") { showLangMenu = true }
                DropdownMenu(expanded = showLangMenu, onDismissRequest = { showLangMenu = false }) {
                    listOf("all" to "All Languages", "en" to "English", "ja" to "Japanese", "zh" to "Chinese").forEach { (k, lbl) ->
                        DropdownMenuItem(text = { Text(lbl) }, onClick = { lang = k; showLangMenu = false; if (query.isNotBlank()) triggerSearch() })
                    }
                }
            }
            Box {
                val srcText = selectedSourceId?.let { ArtAPI.sourceMeta(it).name } ?: "Sources"
                ArtDropdownChip(srcText, active = selectedSourceId != null) { showSourceMenu = true }
                DropdownMenu(expanded = showSourceMenu, onDismissRequest = { showSourceMenu = false }) {
                    DropdownMenuItem(text = { Text("All Enabled Sources") }, onClick = { selectedSourceId = null; showSourceMenu = false; if (query.isNotBlank()) triggerSearch() })
                    enabledSources.forEach { s ->
                        DropdownMenuItem(text = { Text(s.name) }, onClick = { selectedSourceId = s.id; showSourceMenu = false; if (query.isNotBlank()) triggerSearch() })
                    }
                }
            }
        }

        if (searching) {
            Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                CircularProgressIndicator(color = Theme.accentBright, strokeWidth = 2.5.dp)
            }
        } else if (results.isEmpty()) {
            Box(modifier = Modifier.fillMaxSize().padding(32.dp), contentAlignment = Alignment.Center) {
                Text(
                    if (query.isBlank()) "Type a tag, artist, or title to search across all sources." else "No results found for \"$query\".",
                    color = Theme.textSecondary,
                    fontSize = 13.5.sp
                )
            }
        } else {
            LazyColumn(
                contentPadding = PaddingValues(vertical = 10.dp),
                verticalArrangement = Arrangement.spacedBy(18.dp),
                modifier = Modifier.fillMaxSize()
            ) {
                results.entries.forEach { (srcId, list) ->
                    item(key = "sec_$srcId") {
                        val srcMeta = ArtAPI.sourceMeta(srcId)
                        ArtSearchSourceCarousel(
                            source = srcMeta,
                            items = list,
                            onOpenGallery = onOpenGallery,
                            onViewMore = { onViewMore(srcMeta, query.trim()) }
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun ArtDropdownChip(label: String, active: Boolean, onClick: () -> Unit) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp),
        modifier = Modifier
            .clip(CircleShape)
            .background(if (active) Theme.accent.copy(alpha = 0.24f) else Color.White.copy(alpha = 0.08f))
            .border(0.75.dp, if (active) Theme.accentBright.copy(alpha = 0.55f) else Color.White.copy(alpha = 0.12f), CircleShape)
            .clickable { onClick() }
            .padding(horizontal = 12.dp, vertical = 7.dp)
    ) {
        Text(label, color = Color.White, fontSize = 12.5.sp, fontWeight = FontWeight.SemiBold)
        Icon(Icons.Default.KeyboardArrowDown, contentDescription = null, tint = Theme.textSecondary, modifier = Modifier.size(16.dp))
    }
}

@Composable
private fun ArtSearchSourceCarousel(
    source: ArtSourceInfo,
    items: List<ArtGalleryItem>,
    onOpenGallery: (ArtGalleryItem) -> Unit,
    onViewMore: () -> Unit
) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp)
        ) {
            ArtSourceLogo(sourceId = source.id, contentDescription = source.name, size = 24.dp, cornerRadius = 6.dp)
            Spacer(Modifier.width(8.dp))
            Text(source.name, color = Color.White, fontSize = 16.sp, fontWeight = FontWeight.Bold, modifier = Modifier.weight(1f))
            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier.clickable { onViewMore() }
            ) {
                Text("View More", color = Theme.accentBright, fontSize = 12.5.sp, fontWeight = FontWeight.SemiBold)
                Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, contentDescription = null, tint = Theme.accentBright, modifier = Modifier.size(16.dp))
            }
        }
        LazyRow(
            contentPadding = PaddingValues(horizontal = 16.dp),
            horizontalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            items(items.take(12), key = { it.compositeKey }) { item ->
                ArtCoverCard(
                    item = item,
                    onClick = { onOpenGallery(item) },
                    modifier = Modifier.width(114.dp)
                )
            }
        }
    }
}

// ---------------------------------------------------------------------------
// 5. Gallery Detail Screen (Aidoku Detail Layout)
// ---------------------------------------------------------------------------

@Composable
private fun ArtGalleryDetailScreen(
    item: ArtGalleryItem,
    onBack: () -> Unit,
    onStartReading: (ArtGalleryDetail, Int) -> Unit,
    onSearchTag: (String) -> Unit
) {
    val ctx = LocalContext.current
    val library by ArtStore.library.collectAsState()
    val history by ArtStore.history.collectAsState()
    val isBookmarked = remember(library, item.compositeKey) {
        library.any { it.compositeKey == item.compositeKey }
    }
    val savedLastPage = remember(history, item.compositeKey) {
        history.firstOrNull { it.compositeKey == item.compositeKey }?.lastPage ?: 0
    }

    var detail by remember(item.compositeKey) { mutableStateOf<ArtGalleryDetail?>(null) }
    var loading by remember(item.compositeKey) { mutableStateOf(true) }
    var showMenu by remember { mutableStateOf(false) }

    LaunchedEffect(item.compositeKey) {
        loading = true
        detail = ArtAPI.fetchDetail(item.source, item.id)
        loading = false
    }

    val activeTitle = detail?.title?.ifBlank { item.title } ?: item.title
    val activeArtist = detail?.artist?.ifBlank { item.artist } ?: item.artist
    val activeCover = detail?.coverUrl?.ifBlank { item.coverUrl } ?: item.coverUrl
    val activePages = (detail?.imageUrls?.size ?: 0).coerceAtLeast(detail?.pages ?: item.pages)
    val activeTags = (detail?.tags?.ifEmpty { item.tags }) ?: item.tags
    val activeLang = detail?.lang?.ifBlank { item.lang } ?: item.lang
    val srcMeta = remember(item.source) { ArtAPI.sourceMeta(item.source) }
    val coverReq = remember(activeCover) { ArtAPI.imageRequest(ctx, activeCover) }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(Color(0xFF0A0A0D))
            .statusBarsPadding()
            .navigationBarsPadding()
            .verticalScroll(rememberScrollState())
    ) {
        // Top bar: circular < back + ... button
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 10.dp)
        ) {
            IconButton(
                onClick = onBack,
                modifier = Modifier.size(38.dp).clip(CircleShape).background(Color.White.copy(0.08f))
            ) {
                Icon(Icons.AutoMirrored.Filled.KeyboardArrowLeft, contentDescription = "Back", tint = Color.White)
            }
            Spacer(Modifier.weight(1f))
            Box {
                IconButton(
                    onClick = { showMenu = true },
                    modifier = Modifier.size(38.dp).clip(CircleShape).background(Color.White.copy(0.08f))
                ) {
                    Icon(Icons.Default.MoreHoriz, contentDescription = "More", tint = Color.White)
                }
                DropdownMenu(expanded = showMenu, onDismissRequest = { showMenu = false }) {
                    DropdownMenuItem(
                        text = { Text(if (isBookmarked) "Remove from Library" else "Add to Library") },
                        onClick = {
                            ArtStore.toggleBookmark(detail?.toItem() ?: item)
                            showMenu = false
                        }
                    )
                    if (!detail?.sourceUrl.isNullOrBlank()) {
                        DropdownMenuItem(
                            text = { Text("Open in Browser") },
                            onClick = {
                                showMenu = false
                                runCatching { ctx.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(detail!!.sourceUrl))) }
                            }
                        )
                    }
                }
            }
        }

        // Cover (115x165dp) + Right Metadata
        Row(
            horizontalArrangement = Arrangement.spacedBy(14.dp),
            modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp)
        ) {
            Box(
                modifier = Modifier
                    .width(115.dp)
                    .height(165.dp)
                    .clip(RoundedCornerShape(14.dp))
                    .background(Color(0xFF17171E))
                    .border(0.75.dp, Color.White.copy(0.10f), RoundedCornerShape(14.dp))
            ) {
                if (activeCover.isNotBlank()) {
                    AsyncImage(
                        model = coverReq,
                        contentDescription = activeTitle,
                        contentScale = ContentScale.Crop,
                        modifier = Modifier.fillMaxSize()
                    )
                }
            }
            Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(
                    text = activeTitle,
                    color = Color.White,
                    fontSize = 16.5.sp,
                    fontWeight = FontWeight.Bold,
                    maxLines = 3,
                    overflow = TextOverflow.Ellipsis,
                    lineHeight = 20.sp
                )
                if (activeArtist.isNotBlank()) {
                    Text(activeArtist, color = Theme.textSecondary, fontSize = 13.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    Box(
                        modifier = Modifier
                            .clip(RoundedCornerShape(6.dp))
                            .background(Color.White.copy(0.10f))
                            .padding(horizontal = 7.dp, vertical = 3.dp)
                    ) {
                        Text(detail?.status ?: "Completed", color = Color.White.copy(0.88f), fontSize = 10.5.sp, fontWeight = FontWeight.SemiBold)
                    }
                }
                Spacer(Modifier.height(2.dp))
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Box(
                        contentAlignment = Alignment.Center,
                        modifier = Modifier
                            .size(40.dp)
                            .clip(RoundedCornerShape(10.dp))
                            .background(if (isBookmarked) Theme.accent else Color.White.copy(0.08f))
                            .border(0.75.dp, if (isBookmarked) Theme.accentBright else Color.White.copy(0.12f), RoundedCornerShape(10.dp))
                            .clickable { ArtStore.toggleBookmark(detail?.toItem() ?: item) }
                    ) {
                        Icon(
                            imageVector = if (isBookmarked) Icons.Default.Bookmark else Icons.Default.BookmarkBorder,
                            contentDescription = "Bookmark",
                            tint = Color.White,
                            modifier = Modifier.size(20.dp)
                        )
                    }
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(7.dp),
                        modifier = Modifier
                            .height(40.dp)
                            .clip(RoundedCornerShape(10.dp))
                            .background(Color.White.copy(alpha = 0.08f))
                            .border(0.75.dp, Color.White.copy(alpha = 0.14f), RoundedCornerShape(10.dp))
                            .padding(horizontal = 10.dp)
                    ) {
                        ArtSourceLogo(sourceId = srcMeta.id, contentDescription = srcMeta.name, size = 20.dp, cornerRadius = 5.dp)
                        Text(srcMeta.name, color = Color.White, fontSize = 12.sp, fontWeight = FontWeight.Bold)
                    }
                }
            }
        }

        // #id + Pages: N metadata
        Row(
            horizontalArrangement = Arrangement.spacedBy(12.dp),
            modifier = Modifier.padding(horizontal = 16.dp, vertical = 6.dp)
        ) {
            Text("#${item.id}", color = Theme.textSecondary, fontSize = 12.5.sp, fontWeight = FontWeight.Medium)
            if (activePages > 0) {
                Text("Pages: $activePages", color = Theme.textSecondary, fontSize = 12.5.sp, fontWeight = FontWeight.Medium)
            }
        }

        // Collapsible Tags Section (top 5 inline + sleek All Tags (N) dropdown)
        if (activeTags.isNotEmpty()) {
            ArtDetailTagsSection(tags = activeTags, onSearchTag = onSearchTag)
        }

        // Full-width rounded accent CTA button
        val canRead = !loading && detail != null && detail!!.imageUrls.isNotEmpty()
        val ctaLabel = when {
            loading -> "Loading pages..."
            !canRead -> "Pages Unavailable"
            savedLastPage > 1 -> "Continue Reading · Page $savedLastPage"
            else -> "Start Reading"
        }
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = 12.dp)
                .height(48.dp)
                .clip(RoundedCornerShape(14.dp))
                .background(if (canRead) Theme.accent else Color.White.copy(0.10f))
                .clickable(enabled = canRead) {
                    val d = detail ?: return@clickable
                    val startIdx = (savedLastPage - 1).coerceIn(0, (d.imageUrls.size - 1).coerceAtLeast(0))
                    onStartReading(d, startIdx)
                }
        ) {
            if (loading) {
                CircularProgressIndicator(color = Color.White, modifier = Modifier.size(20.dp), strokeWidth = 2.dp)
            } else {
                Text(ctaLabel, color = Color.White, fontSize = 15.sp, fontWeight = FontWeight.Bold)
            }
        }

        // Clean "1 chapter" row
        HorizontalDivider(color = Color.White.copy(0.08f), thickness = 0.6.dp, modifier = Modifier.padding(horizontal = 16.dp))
        Column(modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text("1 chapter", color = Theme.textSecondary, fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(12.dp))
                    .background(Color.White.copy(0.04f))
                    .clickable(enabled = canRead) {
                        val d = detail ?: return@clickable
                        val startIdx = (savedLastPage - 1).coerceIn(0, (d.imageUrls.size - 1).coerceAtLeast(0))
                        onStartReading(d, startIdx)
                    }
                    .padding(horizontal = 14.dp, vertical = 12.dp)
            ) {
                Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text("Chapter 1", color = Color.White, fontSize = 14.5.sp, fontWeight = FontWeight.SemiBold)
                    val pageMeta = if (savedLastPage > 0) "Page $savedLastPage / $activePages" else "$activePages pages"
                    Text("$pageMeta · ${activeLang.uppercase()}", color = Theme.textSecondary, fontSize = 12.sp)
                }
                Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, contentDescription = null, tint = Theme.textMuted, modifier = Modifier.size(18.dp))
            }
        }
    }
}

// ---------------------------------------------------------------------------
// 5b. Collapsible Detail Tags Section
// ---------------------------------------------------------------------------

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun ArtDetailTagsSection(
    tags: List<String>,
    onSearchTag: (String) -> Unit
) {
    var expanded by remember(tags) { mutableStateOf(false) }
    val visibleTags = if (expanded || tags.size <= 5) tags else tags.take(5)

    Column(
        verticalArrangement = Arrangement.spacedBy(8.dp),
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp, vertical = 6.dp)
    ) {
        FlowRow(
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
            modifier = Modifier.fillMaxWidth()
        ) {
            visibleTags.forEach { tag ->
                Box(
                    modifier = Modifier
                        .clip(CircleShape)
                        .background(Color.White.copy(0.08f))
                        .border(0.6.dp, Color.White.copy(0.10f), CircleShape)
                        .clickable { onSearchTag(tag) }
                        .padding(horizontal = 11.dp, vertical = 6.dp)
                ) {
                    Text(tag, color = Color.White.copy(0.90f), fontSize = 12.sp, fontWeight = FontWeight.Medium)
                }
            }
            if (tags.size > 5) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(3.dp),
                    modifier = Modifier
                        .clip(CircleShape)
                        .background(Color.White.copy(alpha = 0.12f))
                        .border(0.75.dp, Color.White.copy(alpha = 0.18f), CircleShape)
                        .clickable { expanded = !expanded }
                        .padding(horizontal = 11.dp, vertical = 6.dp)
                ) {
                    Text(
                        text = if (expanded) "Hide Tags" else "All Tags (${tags.size})",
                        color = Color.White,
                        fontSize = 12.sp,
                        fontWeight = FontWeight.SemiBold
                    )
                    Icon(
                        imageVector = if (expanded) Icons.Default.KeyboardArrowUp else Icons.Default.KeyboardArrowDown,
                        contentDescription = null,
                        tint = Color.White.copy(alpha = 0.85f),
                        modifier = Modifier.size(15.dp)
                    )
                }
            }
        }
    }
}

// ---------------------------------------------------------------------------
// 6. Flagship Reader Screen (Vertical Long-Strip + Horizontal Paged LTR/RTL)
// ---------------------------------------------------------------------------

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun ArtReaderScreen(
    detail: ArtGalleryDetail,
    initialPageIndex: Int,
    onClose: () -> Unit
) {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    val savedMode by ArtStore.readerMode.collectAsState()
    var readerMode by remember { mutableStateOf(savedMode) }
    var showHud by remember { mutableStateOf(true) }
    val pages = detail.imageUrls
    val safeInitial = initialPageIndex.coerceIn(0, (pages.size - 1).coerceAtLeast(0))
    var currentPageIdx by remember { mutableIntStateOf(safeInitial) }

    val listState = rememberLazyListState(initialFirstVisibleItemIndex = safeInitial)
    val pagerState = rememberPagerState(initialPage = safeInitial, pageCount = { pages.size.coerceAtLeast(1) })

    // Preload next 3 pages via Coil + persist progress
    LaunchedEffect(currentPageIdx, pages.size) {
        if (pages.isNotEmpty()) {
            ArtStore.recordProgress(detail, currentPageIdx + 1)
            val loader = Coil.imageLoader(ctx)
            for (offset in 1..3) {
                val nextUrl = pages.getOrNull(currentPageIdx + offset) ?: break
                loader.enqueue(ArtAPI.imageRequest(ctx, nextUrl))
            }
        }
    }

    // Track scroll index in Vertical mode
    LaunchedEffect(listState, readerMode) {
        if (readerMode == ArtReaderMode.VERTICAL) {
            snapshotFlow { listState.firstVisibleItemIndex }.collect { idx ->
                currentPageIdx = idx.coerceIn(0, (pages.size - 1).coerceAtLeast(0))
            }
        }
    }

    // Track page index in Pager mode
    LaunchedEffect(pagerState, readerMode) {
        if (readerMode != ArtReaderMode.VERTICAL) {
            snapshotFlow { pagerState.currentPage }.collect { idx ->
                currentPageIdx = idx.coerceIn(0, (pages.size - 1).coerceAtLeast(0))
            }
        }
    }

    // Sync position when switching reader mode
    LaunchedEffect(readerMode) {
        if (readerMode == ArtReaderMode.VERTICAL) {
            listState.scrollToItem(currentPageIdx)
        } else {
            pagerState.scrollToPage(currentPageIdx)
        }
    }

    Box(modifier = Modifier.fillMaxSize().background(Color.Black)) {
        if (readerMode == ArtReaderMode.VERTICAL) {
            LazyColumn(
                state = listState,
                modifier = Modifier
                    .fillMaxSize()
                    .clickable(
                        interactionSource = remember { MutableInteractionSource() },
                        indication = null
                    ) { showHud = !showHud }
            ) {
                itemsIndexed(pages, key = { idx, _ -> "vp_$idx" }) { idx, url ->
                    ArtReaderPageImage(url = url, pageNum = idx + 1, fillHeight = false)
                }
            }
        } else {
            HorizontalPager(
                state = pagerState,
                reverseLayout = readerMode == ArtReaderMode.RTL,
                modifier = Modifier
                    .fillMaxSize()
                    .clickable(
                        interactionSource = remember { MutableInteractionSource() },
                        indication = null
                    ) { showHud = !showHud }
            ) { pageIdx ->
                val url = pages.getOrNull(pageIdx).orEmpty()
                ArtReaderPageImage(url = url, pageNum = pageIdx + 1, fillHeight = true)
            }
        }

        if (showHud) {
            ArtReaderHudOverlay(
                title = detail.title,
                currentPage = currentPageIdx + 1,
                totalPages = pages.size.coerceAtLeast(1),
                readerMode = readerMode,
                onBack = onClose,
                onCycleMode = {
                    val next = when (readerMode) {
                        ArtReaderMode.VERTICAL -> ArtReaderMode.RTL
                        ArtReaderMode.RTL -> ArtReaderMode.LTR
                        ArtReaderMode.LTR -> ArtReaderMode.VERTICAL
                    }
                    readerMode = next
                    ArtStore.setReaderMode(next)
                },
                onSeekPage = { targetIdx ->
                    currentPageIdx = targetIdx
                    scope.launch {
                        if (readerMode == ArtReaderMode.VERTICAL) listState.scrollToItem(targetIdx)
                        else pagerState.scrollToPage(targetIdx)
                    }
                }
            )
        }
    }
}

@Composable
private fun ArtReaderPageImage(url: String, pageNum: Int, fillHeight: Boolean) {
    val ctx = LocalContext.current
    val req = remember(url) { ArtAPI.imageRequest(ctx, url) }
    Box(
        contentAlignment = Alignment.Center,
        modifier = if (fillHeight) Modifier.fillMaxSize() else Modifier.fillMaxWidth().defaultMinSize(minHeight = 320.dp)
    ) {
        AsyncImage(
            model = req,
            contentDescription = "Page $pageNum",
            contentScale = if (fillHeight) ContentScale.Fit else ContentScale.FillWidth,
            modifier = if (fillHeight) Modifier.fillMaxSize() else Modifier.fillMaxWidth()
        )
    }
}

@Composable
private fun BoxScope.ArtReaderHudOverlay(
    title: String,
    currentPage: Int,
    totalPages: Int,
    readerMode: ArtReaderMode,
    onBack: () -> Unit,
    onCycleMode: () -> Unit,
    onSeekPage: (Int) -> Unit
) {
    // Top minimal dark bar
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier
            .align(Alignment.TopCenter)
            .fillMaxWidth()
            .background(Color.Black.copy(alpha = 0.78f))
            .statusBarsPadding()
            .padding(horizontal = 12.dp, vertical = 10.dp)
    ) {
        IconButton(onClick = onBack, modifier = Modifier.size(36.dp)) {
            Icon(Icons.AutoMirrored.Filled.KeyboardArrowLeft, contentDescription = "Back", tint = Color.White)
        }
        Text(
            text = title,
            color = Color.White,
            fontSize = 14.5.sp,
            fontWeight = FontWeight.SemiBold,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f).padding(horizontal = 6.dp)
        )
        Box(
            modifier = Modifier
                .clip(CircleShape)
                .background(Color.White.copy(0.14f))
                .clickable { onCycleMode() }
                .padding(horizontal = 10.dp, vertical = 5.dp)
        ) {
            Text(readerMode.shortLabel, color = Color.White, fontSize = 11.5.sp, fontWeight = FontWeight.Bold)
        }
    }

    // Bottom page slider bar
    Column(
        modifier = Modifier
            .align(Alignment.BottomCenter)
            .fillMaxWidth()
            .background(Color.Black.copy(alpha = 0.78f))
            .navigationBarsPadding()
            .padding(horizontal = 18.dp, vertical = 12.dp)
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
            Text("Page $currentPage / $totalPages", color = Color.White, fontSize = 12.5.sp, fontWeight = FontWeight.SemiBold)
            Spacer(Modifier.weight(1f))
            Text(readerMode.label, color = Theme.textSecondary, fontSize = 11.5.sp)
        }
        if (totalPages > 1) {
            Slider(
                value = (currentPage - 1).toFloat(),
                onValueChange = { onSeekPage(it.toInt().coerceIn(0, totalPages - 1)) },
                valueRange = 0f..(totalPages - 1).toFloat(),
                colors = SliderDefaults.colors(
                    thumbColor = Color.White,
                    activeTrackColor = Theme.accentBright,
                    inactiveTrackColor = Color.White.copy(0.22f)
                )
            )
        }
    }
}

// ---------------------------------------------------------------------------
// 7. History Tab (Today / Yesterday / Earlier)
// ---------------------------------------------------------------------------

@Composable
private fun ArtHistoryTab(
    onExitFeed: () -> Unit,
    onOpenGallery: (ArtGalleryItem) -> Unit
) {
    val history by ArtStore.history.collectAsState()
    val grouped = remember(history) { groupHistoryByDay(history) }

    Column(modifier = Modifier.fillMaxSize()) {
        ArtTopBar(
            title = "History",
            onExitFeed = onExitFeed,
            trailing = if (history.isNotEmpty()) {
                {
                    Text(
                        "Clear",
                        color = Theme.accentBright,
                        fontSize = 13.sp,
                        fontWeight = FontWeight.SemiBold,
                        modifier = Modifier.clickable { ArtStore.clearHistory() }.padding(horizontal = 8.dp, vertical = 4.dp)
                    )
                }
            } else null
        )

        if (history.isEmpty()) {
            Box(modifier = Modifier.fillMaxSize().padding(32.dp), contentAlignment = Alignment.Center) {
                Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Icon(Icons.Default.History, contentDescription = null, tint = Color.White.copy(0.28f), modifier = Modifier.size(44.dp))
                    Text("No Reading History", color = Color.White, fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
                    Text("Galleries you open and read will appear here.", color = Theme.textSecondary, fontSize = 13.sp)
                }
            }
        } else {
            LazyColumn(
                contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = 4.dp, bottom = 104.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp),
                modifier = Modifier.fillMaxSize()
            ) {
                grouped.forEach { (sectionTitle, entries) ->
                    item(key = "hdr_$sectionTitle") {
                        Text(
                            text = sectionTitle.uppercase(),
                            color = Theme.textSecondary,
                            fontSize = 11.5.sp,
                            fontWeight = FontWeight.Bold,
                            modifier = Modifier.padding(top = 6.dp, bottom = 2.dp)
                        )
                    }
                    items(entries, key = { "h_${it.compositeKey}" }) { entry ->
                        ArtHistoryRow(entry = entry, onClick = { onOpenGallery(entry.toItem()) })
                    }
                }
            }
        }
    }
}

private fun groupHistoryByDay(entries: List<ArtHistoryEntry>): List<Pair<String, List<ArtHistoryEntry>>> {
    val cal = Calendar.getInstance()
    cal.set(Calendar.HOUR_OF_DAY, 0)
    cal.set(Calendar.MINUTE, 0)
    cal.set(Calendar.SECOND, 0)
    cal.set(Calendar.MILLISECOND, 0)
    val startOfToday = cal.timeInMillis
    val startOfYesterday = startOfToday - 24L * 60L * 60L * 1000L

    val today = mutableListOf<ArtHistoryEntry>()
    val yesterday = mutableListOf<ArtHistoryEntry>()
    val earlier = mutableListOf<ArtHistoryEntry>()
    for (e in entries) {
        when {
            e.updatedAtMs >= startOfToday -> today.add(e)
            e.updatedAtMs >= startOfYesterday -> yesterday.add(e)
            else -> earlier.add(e)
        }
    }
    return buildList {
        if (today.isNotEmpty()) add("Today" to today)
        if (yesterday.isNotEmpty()) add("Yesterday" to yesterday)
        if (earlier.isNotEmpty()) add("Earlier" to earlier)
    }
}

@Composable
private fun ArtHistoryRow(entry: ArtHistoryEntry, onClick: () -> Unit) {
    val ctx = LocalContext.current
    val req = remember(entry.coverUrl) { ArtAPI.imageRequest(ctx, entry.coverUrl) }
    val timeStr = remember(entry.updatedAtMs) {
        SimpleDateFormat("HH:mm", Locale.getDefault()).format(Date(entry.updatedAtMs))
    }
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(14.dp))
            .background(Color.White.copy(0.05f))
            .border(0.6.dp, Color.White.copy(0.08f), RoundedCornerShape(14.dp))
            .clickable { onClick() }
            .padding(10.dp)
    ) {
        AsyncImage(
            model = req,
            contentDescription = entry.title,
            contentScale = ContentScale.Crop,
            modifier = Modifier
                .width(50.dp)
                .height(70.dp)
                .clip(RoundedCornerShape(8.dp))
                .background(Color(0xFF17171E))
        )
        Spacer(Modifier.width(12.dp))
        Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(entry.title, color = Color.White, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, maxLines = 2, overflow = TextOverflow.Ellipsis)
            Text("Ch. 1 · Page ${entry.lastPage}", color = Theme.textSecondary, fontSize = 12.sp)
        }
        Text(timeStr, color = Theme.textMuted, fontSize = 11.5.sp, modifier = Modifier.padding(start = 8.dp))
    }
}

// ---------------------------------------------------------------------------
// 8. Art Settings Tab
// ---------------------------------------------------------------------------

@Composable
private fun ArtSettingsTab(
    sources: List<ArtSourceInfo>,
    onExitFeed: () -> Unit
) {
    val disabled by ArtStore.disabledSources.collectAsState()
    val readerMode by ArtStore.readerMode.collectAsState()
    val prefLang by ArtStore.preferredLang.collectAsState()

    Column(modifier = Modifier.fillMaxSize()) {
        ArtTopBar(title = "Settings", onExitFeed = onExitFeed)

        LazyColumn(
            contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = 4.dp, bottom = 108.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp),
            modifier = Modifier.fillMaxSize()
        ) {
            item {
                Text("SOURCES", color = Theme.textSecondary, fontSize = 11.5.sp, fontWeight = FontWeight.Bold)
                Spacer(Modifier.height(8.dp))
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(16.dp))
                        .background(Color.White.copy(0.05f))
                        .border(0.75.dp, Color.White.copy(0.09f), RoundedCornerShape(16.dp))
                ) {
                    sources.forEachIndexed { idx, src ->
                        val enabled = src.id.lowercase() !in disabled
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            modifier = Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 10.dp)
                        ) {
                            ArtSourceLogo(sourceId = src.id, contentDescription = src.name, size = 30.dp, cornerRadius = 8.dp)
                            Spacer(Modifier.width(12.dp))
                            Text(src.name, color = Color.White, fontSize = 14.5.sp, fontWeight = FontWeight.Medium, modifier = Modifier.weight(1f))
                            Switch(
                                checked = enabled,
                                onCheckedChange = { ArtStore.setSourceEnabled(src.id, it) }
                            )
                        }
                        if (idx < sources.lastIndex) {
                            HorizontalDivider(color = Color.White.copy(0.07f), thickness = 0.5.dp, modifier = Modifier.padding(horizontal = 14.dp))
                        }
                    }
                }
            }

            item {
                Text("READER", color = Theme.textSecondary, fontSize = 11.5.sp, fontWeight = FontWeight.Bold)
                Spacer(Modifier.height(8.dp))
                Column(
                    verticalArrangement = Arrangement.spacedBy(12.dp),
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(16.dp))
                        .background(Color.White.copy(0.05f))
                        .border(0.75.dp, Color.White.copy(0.09f), RoundedCornerShape(16.dp))
                        .padding(14.dp)
                ) {
                    Text("Default Reading Mode", color = Color.White, fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
                        ArtReaderMode.entries.forEach { mode ->
                            val active = readerMode == mode
                            Box(
                                contentAlignment = Alignment.Center,
                                modifier = Modifier
                                    .weight(1f)
                                    .height(38.dp)
                                    .clip(RoundedCornerShape(10.dp))
                                    .background(if (active) Theme.accent.copy(0.28f) else Color.White.copy(0.06f))
                                    .border(0.75.dp, if (active) Theme.accentBright else Color.White.copy(0.10f), RoundedCornerShape(10.dp))
                                    .clickable { ArtStore.setReaderMode(mode) }
                            ) {
                                Text(mode.label, color = Color.White, fontSize = 11.5.sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
                            }
                        }
                    }

                    HorizontalDivider(color = Color.White.copy(0.07f), thickness = 0.5.dp)

                    Text("Preferred Language", color = Color.White, fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
                    val langs = listOf("all" to "All", "en" to "English", "ja" to "Japanese", "zh" to "Chinese")
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
                        langs.forEach { (code, lbl) ->
                            val active = prefLang == code
                            Box(
                                contentAlignment = Alignment.Center,
                                modifier = Modifier
                                    .weight(1f)
                                    .height(36.dp)
                                    .clip(RoundedCornerShape(10.dp))
                                    .background(if (active) Theme.accent.copy(0.28f) else Color.White.copy(0.06f))
                                    .border(0.75.dp, if (active) Theme.accentBright else Color.White.copy(0.10f), RoundedCornerShape(10.dp))
                                    .clickable { ArtStore.setPreferredLang(code) }
                            ) {
                                Text(lbl, color = Color.White, fontSize = 11.5.sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
                            }
                        }
                    }
                }
            }

            item {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(46.dp)
                        .clip(RoundedCornerShape(14.dp))
                        .background(Color(0xFFDC2626).copy(alpha = 0.16f))
                        .border(0.75.dp, Color(0xFFF87171).copy(alpha = 0.4f), RoundedCornerShape(14.dp))
                        .clickable { ArtStore.clearHistory() }
                ) {
                    Text("Clear Reading History", color = Color(0xFFF87171), fontSize = 14.sp, fontWeight = FontWeight.Bold)
                }
            }
        }
    }
}
