#!/usr/bin/env python3
"""
Watchit Studio Universal Video Extractor & Downloader
- Bypass datacenter 403s via curl_cffi Chrome 131 + Cloudflare WARP (socks5h://127.0.0.1:40000)
- Follows 1-level video player iframes
- Falls back to Playwright Chromium network interception for JS-obfuscated players
- Downloads direct MP4s with matching Referer/Origin/cookies so CDNs don't return HTTP 403
"""
import json
import os
import re
import sys
import urllib.parse
from curl_cffi import requests as c_requests

WARP_PROXY = "socks5h://127.0.0.1:40000"
UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

SKIP_URL_SUBSTRS = (
    "trailer.mp4",
    "/plain/ex:",
    "preview.mp4",
    "thumb",
    "sprite",
    "doubleclick",
    "googletagmanager",
    "analytics",
    "exoclick",
    "trafficjunky",
    "juicyads",
)


def is_real_video_url(u: str) -> bool:
    if not u or not u.startswith(("http://", "https://")):
        return False
    low = u.lower()
    if any(bad in low for bad in SKIP_URL_SUBSTRS):
        return False
    return True


def make_session(use_warp: bool = False):
    proxies = {"http": WARP_PROXY, "https": WARP_PROXY} if use_warp else None
    s = c_requests.Session(impersonate="chrome131", proxies=proxies)
    s.cookies.set("age_verified", "1", domain=".pornhub.com")
    s.cookies.set("accessAgeDisclaimerPH", "1", domain=".pornhub.com")
    return s


def extract_xhamster_sources(html: str):
    out = []
    m = re.search(r"window\.initials\s*=\s*(\{.*?\});\s*</script>", html, re.S)
    if not m:
        return out
    try:
        data = json.loads(m.group(1))
        src = (data.get("xplayerSettings") or {}).get("sources") or {}
        hls = src.get("hls") or {}
        if isinstance(hls, dict):
            for k in ("h264", "av1", "vp9"):
                obj = hls.get(k)
                if isinstance(obj, dict) and obj.get("url"):
                    out.append(str(obj["url"]))
        std = src.get("standard") or {}
        if isinstance(std, dict):
            for k in ("h264", "mp4"):
                arr = std.get(k)
                if isinstance(arr, list):
                    for item in arr:
                        if isinstance(item, dict) and item.get("url"):
                            out.append(str(item["url"]))
    except Exception:
        pass
    return [u for u in out if is_real_video_url(u)]


def extract_from_html(html: str, base_url: str):
    title_m = re.search(r'<meta[^>]+property=["\']og:title["\'][^>]+content=["\']([^"\']+)["\']', html, re.I) or re.search(r"<title>([^<]+)</title>", html, re.I)
    title = ""
    if title_m:
        title = title_m.group(1).replace("&amp;", "&").replace("&#039;", "'").replace("&quot;", '"').strip()

    candidates = []
    if "xhamster" in (base_url or "").lower():
        for u in extract_xhamster_sources(html):
            if u not in candidates:
                candidates.append(u)

    patterns = [
        r'<meta[^>]+property=["\']og:video(?::url|:secure_url)?["\'][^>]+content=["\'](https?://[^"\']+)["\']',
        r'"contentUrl"\s*:\s*"(https?://[^"]+)"',
        r'<source[^>]+src=["\'](https?://[^"\']+\.(?:mp4|m3u8)[^"\']*)["\']',
        r'<video[^>]+src=["\'](https?://[^"\']+)["\']',
        r'(?:video_url|video_alt_url|file|src)\s*[:=]\s*["\'](https?:\\?/\\?/[^"\'\s<>]+?(?:\.m3u8|\.mp4(?!/)|get_file)[^"\'\s<>]*)["\']',
        r'(https?:\\?/\\?/[^"\'\s<>]+\.m3u8(?:\?[^"\'\s<>]*)?)',
        r'(https?:\\?/\\?/[^"\'\s<>]+\.mp4(?!/)(?:\?[^"\'\s<>]*)?)',
    ]
    for pat in patterns:
        for m in re.finditer(pat, html, re.I):
            u = m.group(1).replace("\\/", "/").replace("&amp;", "&").strip()
            if is_real_video_url(u) and u not in candidates:
                candidates.append(u)

    # Prefer master/hls m3u8 or high-res mp4
    candidates.sort(key=lambda u: (
        2 if ".m3u8" in u.lower() else 1,
        1 if any(q in u.lower() for q in ("1080", "720", "hd")) else 0,
    ), reverse=True)
    if candidates:
        return candidates[:8], title, []

    # Collect possible player iframes to follow 1 level
    iframes = []
    for m in re.finditer(r'<iframe[^>]+src=["\']([^"\']+)["\']', html, re.I):
        src = urllib.parse.urljoin(base_url, m.group(1).replace("&amp;", "&").strip())
        low = src.lower()
        if any(bad in low for bad in ("googletagmanager", "doubleclick", "ads", "exoclick", "trafficjunky", "juicyads", "recaptcha")):
            continue
        if src.startswith(("http://", "https://")) and src not in iframes:
            iframes.append(src)
    return [], title, iframes[:3]


def pick_working_candidate(s, candidates, referer: str):
    parsed = urllib.parse.urlparse(referer)
    origin = f"{parsed.scheme}://{parsed.netloc}" if parsed.scheme and parsed.netloc else ""
    hdrs = {"Referer": referer, "Accept": "*/*"}
    if origin:
        hdrs["Origin"] = origin
    for cand in candidates:
        try:
            r = s.get(cand, headers=hdrs, stream=True, timeout=8, allow_redirects=True)
            code = r.status_code
            try:
                r.close()
            except Exception:
                pass
            if code in (200, 206):
                return cand
        except Exception:
            pass
    return ""


def fetch_page(page_url: str, ref: str = ""):
    last_err = ""
    fallback_unverified = None
    for use_warp in (False, True):
        try:
            s = make_session(use_warp)
            hdrs = {"Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"}
            if ref:
                hdrs["Referer"] = ref
            r = s.get(page_url, headers=hdrs, timeout=18, allow_redirects=True)
            if r.status_code == 200:
                ctype = (r.headers.get("content-type") or "").lower()
                if "video" in ctype or "octet-stream" in ctype:
                    return {"mediaUrl": page_url, "title": "", "useWarp": use_warp, "cookies": dict(s.cookies), "referer": ref or page_url}
                cands, title, iframes = extract_from_html(r.text, str(r.url))
                if cands:
                    working = pick_working_candidate(s, cands, str(r.url))
                    if working:
                        return {"mediaUrl": working, "title": title, "useWarp": use_warp, "cookies": dict(s.cookies), "referer": str(r.url)}
                    if not fallback_unverified:
                        fallback_unverified = {"mediaUrl": cands[0], "title": title, "useWarp": use_warp, "cookies": dict(s.cookies), "referer": str(r.url)}
                for ifr in iframes:
                    try:
                        ri = s.get(ifr, headers={"Referer": str(r.url)}, timeout=14, allow_redirects=True)
                        if ri.status_code == 200:
                            icands, it, _ = extract_from_html(ri.text, str(ri.url))
                            if icands:
                                working = pick_working_candidate(s, icands, str(ri.url))
                                if working:
                                    return {"mediaUrl": working, "title": title or it, "useWarp": use_warp, "cookies": dict(s.cookies), "referer": str(ri.url)}
                    except Exception:
                        pass
                last_err = "No working stream in HTML"
                continue
            last_err = f"Page returned HTTP {r.status_code}"
        except Exception as e:
            last_err = str(e)[:120]
    return fallback_unverified or {"error": last_err}


def playwright_intercept(page_url: str):
    from playwright.sync_api import sync_playwright
    for use_warp in (True, False):
        try:
            with sync_playwright() as p:
                launch_args = ["--no-sandbox", "--disable-dev-shm-usage"]
                proxy = {"server": "socks5://127.0.0.1:40000"} if use_warp else None
                b = p.chromium.launch(headless=True, args=launch_args, proxy=proxy)
                ctx = b.new_context(user_agent=UA, ignore_https_errors=True)
                ctx.add_cookies([
                    {"name": "age_verified", "value": "1", "domain": ".pornhub.com", "path": "/"},
                    {"name": "accessAgeDisclaimerPH", "value": "1", "domain": ".pornhub.com", "path": "/"},
                ])
                pg = ctx.new_page()
                found = []

                def on_resp(resp):
                    try:
                        u = resp.url
                        ct = (resp.headers.get("content-type") or "").lower()
                        if resp.status in (200, 206) and is_real_video_url(u):
                            if ".m3u8" in u.lower() or "mpegurl" in ct or ".mp4" in u.lower() or "video/mp4" in ct:
                                found.append(u)
                    except Exception:
                        pass

                pg.on("response", on_resp)
                pg.goto(page_url, wait_until="domcontentloaded", timeout=22000)
                pg.wait_for_timeout(4500)
                if not found:
                    # Try clicking play button if present
                    try:
                        pg.locator("video, .vjs-big-play-button, button[aria-label*='Play' i], .play-button").first.click(timeout=2000)
                        pg.wait_for_timeout(3000)
                    except Exception:
                        pass
                title = ""
                try:
                    title = (pg.title() or "").strip()
                except Exception:
                    pass
                cookies = {c["name"]: c["value"] for c in ctx.cookies()}
                b.close()
                if found:
                    found.sort(key=lambda u: (2 if ".m3u8" in u.lower() else 1), reverse=True)
                    return {"mediaUrl": found[0], "title": title, "useWarp": use_warp, "cookies": cookies, "referer": page_url}
        except Exception:
            pass
    return {"error": "No direct video or supported stream found on page"}


def download_file(media_url: str, out_path: str, referer: str, cookies: dict, prefer_warp: bool):
    parsed = urllib.parse.urlparse(referer or media_url)
    origin = f"{parsed.scheme}://{parsed.netloc}" if parsed.scheme and parsed.netloc else ""
    hdrs = {"User-Agent": UA, "Accept": "*/*"}
    if referer:
        hdrs["Referer"] = referer
    if origin:
        hdrs["Origin"] = origin

    order = (True, False) if prefer_warp else (False, True)
    last_err = ""
    for use_warp in order:
        try:
            s = make_session(use_warp)
            for k, v in (cookies or {}).items():
                s.cookies.set(k, v)
            r = s.get(media_url, headers=hdrs, stream=True, timeout=180, allow_redirects=True)
            if r.status_code not in (200, 206):
                last_err = f"Upstream HTTP {r.status_code}"
                continue
            limit = 500 * 1024 * 1024
            if int(r.headers.get("Content-Length") or 0) > limit:
                r.close()
                return {"ok": False, "error": "Video exceeds 500 MB"}
            total = 0
            with open(out_path, "wb") as f:
                for chunk in r.iter_content(chunk_size=131072):
                    if chunk:
                        total += len(chunk)
                        if total > limit:
                            r.close()
                            return {"ok": False, "error": "Video exceeds 500 MB"}
                        f.write(chunk)
            if total > 4096:
                return {"ok": True, "bytes": total}
            last_err = "Downloaded file too small"
        except Exception as e:
            last_err = str(e)[:120]
    return {"ok": False, "error": last_err or "Download failed"}


def main():
    mode = sys.argv[1] if len(sys.argv) > 1 else "extract"
    payload = json.loads(sys.stdin.read() or "{}")
    if mode == "extract":
        url = str(payload.get("url") or "").strip()
        ref = str(payload.get("referer") or "").strip()
        res = fetch_page(url, ref)
        if not res.get("mediaUrl"):
            pw = playwright_intercept(url)
            if pw.get("mediaUrl"):
                res = pw
        print(json.dumps(res))
    elif mode == "download":
        res = download_file(
            str(payload.get("mediaUrl") or ""),
            str(payload.get("outPath") or ""),
            str(payload.get("referer") or ""),
            payload.get("cookies") or {},
            bool(payload.get("useWarp", False)),
        )
        print(json.dumps(res))


if __name__ == "__main__":
    main()
