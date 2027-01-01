#!/usr/bin/env python3
"""
Watchit Friend Hub Multi-Source Video Search
Sources: Pornhub, XVideos, xHamster, Eporner, XNXX
- Uses curl_cffi Chrome 131 + Cloudflare WARP (socks5h://127.0.0.1:40000)
- Returns clean JSON: [{title, url, thumb, duration, source}]
"""
import concurrent.futures
import html as html_lib
import json
import re
import sys
import urllib.parse
from curl_cffi import requests as c_requests

WARP_PROXY = "socks5h://127.0.0.1:40000"
BLOCKED = {
    "gore", "guro", "vore", "scat", "snuff", "necro", "necrophilia", "bestiality",
    "zoophilia", "zoo", "cub", "loli", "shota", "toddlercon", "underage", "cp",
    "cheese_pizza", "rape", "noncon", "mutilation", "decapitation", "corpse",
    "feces", "coprophilia", "diaper", "infant", "feral", "cannibalism", "suicide",
}


def is_blocked(text: str) -> bool:
    low = (text or "").lower()
    tokens = set(re.findall(r"[a-z0-9_]+", low))
    return bool(tokens & BLOCKED) or any(b in low for b in ("bestiality", "zoophilia", "necrophilia", "underage", "toddlercon", "decapitation"))


def fmt_sec(sec) -> str:
    try:
        s = int(sec or 0)
        if s <= 0:
            return ""
        h, rem = divmod(s, 3600)
        m, ss = divmod(rem, 60)
        return f"{h}:{m:02d}:{ss:02d}" if h else f"{m}:{ss:02d}"
    except Exception:
        return ""


def make_session(use_warp: bool = True):
    proxies = {"http": WARP_PROXY, "https": WARP_PROXY} if use_warp else None
    s = c_requests.Session(impersonate="chrome131", proxies=proxies)
    s.cookies.set("age_verified", "1", domain=".pornhub.com")
    s.cookies.set("accessAgeDisclaimerPH", "1", domain=".pornhub.com")
    return s


def search_pornhub(query: str, page: int = 1):
    q = urllib.parse.quote_plus(query)
    url = f"https://www.pornhub.com/video/search?search={q}" + (f"&page={page}" if page > 1 else "")
    for use_warp in (True, False):
        try:
            s = make_session(use_warp)
            r = s.get(url, timeout=11)
            if r.status_code != 200 or len(r.text) < 5000:
                continue
            body = r.text
            items = []
            seen = set()
            blocks = re.split(r'<li[^>]+class="[^"]*pcVideoListItem[^"]*"', body)[1:]
            for blk in blocks:
                blk = blk[:4500]
                m_vk = re.search(r'href="(/view_video\.php\?viewkey=[a-zA-Z0-9]+)"', blk)
                if not m_vk:
                    continue
                vurl = "https://www.pornhub.com" + m_vk.group(1)
                if vurl in seen:
                    continue
                m_title = re.search(r'title="([^"]{3,160})"', blk)
                title = html_lib.unescape(m_title.group(1)).strip() if m_title else "Pornhub Video"
                if is_blocked(title):
                    continue
                m_thumb = (
                    re.search(r'data-mediumthumb="(https?://[^"]+)"', blk)
                    or re.search(r'data-thumb_url="(https?://[^"]+)"', blk)
                    or re.search(r'data-src="(https?://[^"]+)"', blk)
                    or re.search(r'src="(https?://[^"]+(?:phncdn|jpg|jpeg|webp)[^"]*)"', blk)
                )
                thumb = html_lib.unescape(m_thumb.group(1)) if m_thumb else ""
                m_dur = re.search(r'duration[^>]*>\s*([0-9]+:[0-9]{2}(?::[0-9]{2})?)', blk, re.I)
                dur = m_dur.group(1).strip() if m_dur else ""
                seen.add(vurl)
                items.append({"title": title[:110], "url": vurl, "thumb": thumb, "duration": dur, "source": "Pornhub"})
                if len(items) >= 20:
                    break
            if items:
                return items
        except Exception:
            pass
    return []


def search_xvideos(query: str, page: int = 1):
    q = urllib.parse.quote_plus(query)
    url = f"https://www.xvideos.com/?k={q}" + (f"&p={page - 1}" if page > 1 else "")
    for use_warp in (True, False):
        try:
            s = make_session(use_warp)
            r = s.get(url, timeout=11)
            if r.status_code != 200 or len(r.text) < 5000:
                continue
            body = r.text
            items = []
            seen = set()
            blocks = re.split(r'<div[^>]+class="[^"]*thumb-block[^"]*"', body)[1:]
            for blk in blocks:
                blk = blk[:3500]
                m_href = re.search(r'href="(/video\.[a-zA-Z0-9]+/[^"]+|/video\d+/[^"]+)"', blk)
                if not m_href:
                    continue
                vurl = "https://www.xvideos.com" + m_href.group(1)
                if vurl in seen:
                    continue
                m_title = re.search(r'<p class="title">\s*<a[^>]+title="([^"]{2,160})"', blk) or re.search(r'title="([^"]{3,160})"', blk)
                title = html_lib.unescape(m_title.group(1)).strip() if m_title else "XVideos"
                if is_blocked(title):
                    continue
                m_thumb = re.search(r'data-src="(https?://[^"]+)"', blk) or re.search(r'src="(https?://[^"]+\.(?:jpg|jpeg|webp)[^"]*)"', blk)
                thumb = html_lib.unescape(m_thumb.group(1)) if m_thumb else ""
                m_dur = re.search(r'<span[^>]+class="duration"[^>]*>\s*([^<]+?)\s*</span>', blk, re.I)
                dur = m_dur.group(1).strip() if m_dur else ""
                seen.add(vurl)
                items.append({"title": title[:110], "url": vurl, "thumb": thumb, "duration": dur, "source": "XVideos"})
                if len(items) >= 20:
                    break
            if items:
                return items
        except Exception:
            pass
    return []


def search_xhamster(query: str, page: int = 1):
    q = urllib.parse.quote_plus(query)
    url = f"https://xhamster.com/search/{q}" + (f"?page={page}" if page > 1 else "")
    for use_warp in (True, False):
        try:
            s = make_session(use_warp)
            r = s.get(url, timeout=11)
            if r.status_code != 200:
                continue
            m = re.search(r"window\.initials\s*=\s*(\{.*?\});\s*</script>", r.text, re.S)
            if not m:
                continue
            data = json.loads(m.group(1))
            vids = (data.get("searchResult") or {}).get("videoThumbProps") or []
            items = []
            seen = set()
            for v in vids:
                if not isinstance(v, dict):
                    continue
                vurl = str(v.get("pageURL") or "").strip()
                if not vurl or vurl in seen:
                    continue
                title = html_lib.unescape(str(v.get("title") or "")).strip() or "xHamster Video"
                if is_blocked(title):
                    continue
                thumb = str(v.get("thumbURL") or v.get("imageURL") or "").strip()
                dur = fmt_sec(v.get("duration"))
                seen.add(vurl)
                items.append({"title": title[:110], "url": vurl, "thumb": thumb, "duration": dur, "source": "xHamster"})
                if len(items) >= 20:
                    break
            if items:
                return items
        except Exception:
            pass
    return []


def search_eporner(query: str, page: int = 1):
    q = urllib.parse.quote_plus(query)
    url = f"https://www.eporner.com/api/v2/video/search/?query={q}&per_page=20&page={page}&thumbsize=big&order=top-weekly&gay=0&lq=1&format=json"
    for use_warp in (False, True):
        try:
            s = make_session(use_warp)
            r = s.get(url, timeout=10)
            if r.status_code != 200:
                continue
            data = r.json()
            items = []
            for v in (data.get("videos") or []):
                vurl = str(v.get("url") or "").strip()
                title = html_lib.unescape(str(v.get("title") or "")).strip()
                if not vurl or not title or is_blocked(title):
                    continue
                dt = v.get("default_thumb") or {}
                thumb = str(dt.get("src") or "").strip()
                dur = str(v.get("length_min") or "").strip() or fmt_sec(v.get("length_sec"))
                items.append({"title": title[:110], "url": vurl, "thumb": thumb, "duration": dur, "source": "Eporner"})
            if items:
                return items
        except Exception:
            pass
    return []


def search_xnxx(query: str, page: int = 1):
    q = urllib.parse.quote_plus(query)
    url = f"https://www.xnxx.com/search/{q}" + (f"/{page - 1}" if page > 1 else "")
    for use_warp in (True, False):
        try:
            s = make_session(use_warp)
            r = s.get(url, timeout=11)
            if r.status_code != 200 or len(r.text) < 5000:
                continue
            body = r.text
            items = []
            seen = set()
            blocks = re.split(r'<div[^>]+class="[^"]*thumb-block[^"]*"', body)[1:]
            for blk in blocks:
                blk = blk[:3000]
                m_href = re.search(r'href="(/video-[^"]+)"', blk)
                if not m_href:
                    continue
                vurl = "https://www.xnxx.com" + m_href.group(1)
                if vurl in seen:
                    continue
                m_title = re.search(r'title="([^"]{3,160})"', blk)
                title = html_lib.unescape(m_title.group(1)).strip() if m_title else "XNXX Video"
                if is_blocked(title):
                    continue
                m_thumb = re.search(r'data-src="(https?://[^"]+)"', blk) or re.search(r'src="(https?://[^"]+\.(?:jpg|jpeg|webp)[^"]*)"', blk)
                thumb = html_lib.unescape(m_thumb.group(1)) if m_thumb else ""
                m_dur = re.search(r'(\d+\s*min|\d+:\d{2})', blk, re.I)
                dur = m_dur.group(1).strip() if m_dur else ""
                seen.add(vurl)
                items.append({"title": title[:110], "url": vurl, "thumb": thumb, "duration": dur, "source": "XNXX"})
                if len(items) >= 20:
                    break
            if items:
                return items
        except Exception:
            pass
    return []


def main():
    payload = json.loads(sys.stdin.read() or "{}")
    q = str(payload.get("q") or "").strip()
    source = str(payload.get("source") or "all").lower().strip()
    page = max(1, min(int(payload.get("page") or 1), 10))
    if not q:
        print(json.dumps({"ok": True, "items": []}))
        return
    if is_blocked(q):
        print(json.dumps({"ok": False, "error": "That search term is blocked."}))
        return

    runners = {
        "pornhub": search_pornhub,
        "xvideos": search_xvideos,
        "xhamster": search_xhamster,
        "eporner": search_eporner,
        "xnxx": search_xnxx,
    }
    selected = list(runners.keys()) if source == "all" else ([source] if source in runners else list(runners.keys()))
    buckets = {}
    with concurrent.futures.ThreadPoolExecutor(max_workers=len(selected)) as ex:
        futs = {name: ex.submit(runners[name], q, page) for name in selected}
        for name, fut in futs.items():
            try:
                buckets[name] = fut.result(timeout=14) or []
            except Exception:
                buckets[name] = []

    merged = []
    max_len = max((len(v) for v in buckets.values()), default=0)
    for i in range(max_len):
        for name in selected:
            arr = buckets.get(name) or []
            if i < len(arr):
                merged.append(arr[i])
    print(json.dumps({"ok": True, "items": merged[:48], "page": page}))


if __name__ == "__main__":
    main()
