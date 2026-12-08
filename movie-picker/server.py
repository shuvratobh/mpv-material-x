import http.server
import json
import os
import random
import re
import socketserver
import subprocess
import sys
import urllib.parse
import urllib.request
from pathlib import Path

PORT = 8765
BASE_DIR = Path(__file__).resolve().parent
CONFIG_FILE = BASE_DIR / "config.json"
USER_DATA_FILE = BASE_DIR / "user_data.json"
META_CACHE_FILE = BASE_DIR / "metadata_cache.json"

VIDEO_EXTS = {".mkv", ".mp4", ".avi", ".mov", ".wmv", ".m4v", ".webm", ".flv", ".ts"}
SKIP_DIR_NAMES = {"mpv", "$recycle.bin", "system volume information", ".git", "__pycache__"}

DEFAULT_CONFIG = {
    "mpv_path": r"C:\Users\shuvr\mpv-player\mpv.exe",
    "folders": [
        {"path": r"X:\Movie", "name": "Movie"},
        {"path": os.path.join(os.path.expanduser("~"), "Downloads", "C DRIVE MOVIES"), "name": "C DRIVE MOVIES"},
    ],
}

# Genre -> Mood mapping for automatic mood classification
GENRE_MOOD_MAP = {
    "comedy": ["Funny / Light", "Feel-Good / Warm"],
    "romance": ["Feel-Good / Warm", "Emotional / Deep"],
    "drama": ["Emotional / Deep"],
    "thriller": ["Thrilling / Intense"],
    "crime": ["Thrilling / Intense"],
    "action": ["Thrilling / Intense"],
    "adventure": ["Feel-Good / Warm", "Thrilling / Intense"],
    "horror": ["Thrilling / Intense"],
    "mystery": ["Thrilling / Intense", "Mind-Bending / Sci-Fi"],
    "sci-fi": ["Mind-Bending / Sci-Fi", "Thrilling / Intense"],
    "science fiction": ["Mind-Bending / Sci-Fi"],
    "fantasy": ["Mind-Bending / Sci-Fi", "Feel-Good / Warm"],
    "animation": ["Feel-Good / Warm", "Funny / Light"],
    "family": ["Feel-Good / Warm", "Funny / Light"],
    "music": ["Feel-Good / Warm"],
    "musical": ["Feel-Good / Warm"],
    "documentary": ["Emotional / Deep"],
    "war": ["Emotional / Deep", "Thrilling / Intense"],
    "history": ["Emotional / Deep"],
    "western": ["Thrilling / Intense"],
}

# Curated keyword hints for offline mood matching
TITLE_MOOD_HINTS = {
    "dead": ["Thrilling / Intense", "Funny / Light"],
    "haunting": ["Thrilling / Intense"],
    "schindler": ["Emotional / Deep"],
    "succession": ["Thrilling / Intense", "Emotional / Deep"],
    "sing street": ["Feel-Good / Warm"],
    "honey and clover": ["Feel-Good / Warm", "Emotional / Deep"],
    "chungking": ["Emotional / Deep", "Feel-Good / Warm"],
    "kikujiro": ["Feel-Good / Warm", "Funny / Light"],
    "happyend": ["Emotional / Deep"],
    "beautiful boy": ["Emotional / Deep"],
    "better days": ["Emotional / Deep", "Thrilling / Intense"],
    "bread of happiness": ["Feel-Good / Warm"],
    "after life": ["Emotional / Deep", "Feel-Good / Warm"],
    "knight's tale": ["Feel-Good / Warm", "Funny / Light"],
    "three billboards": ["Emotional / Deep", "Thrilling / Intense"],
    "cuckoo": ["Emotional / Deep"],
    "daniel blake": ["Emotional / Deep"],
    "mama tambien": ["Emotional / Deep", "Feel-Good / Warm"],
    "eureka": ["Emotional / Deep"],
    "empty": ["Emotional / Deep"],
}

CLEAN_TAGS_RE = re.compile(
    r"\b(1080p|720p|2160p|4k|bluray|blu-ray|bdrip|webrip|web-dl|web|hdrip|dvdrip|"
    r"x264|x265|hevc|h264|h265|10bit|8bit|aac|eac3|ac3|dts|5\.1|2\.0|7\.1|"
    r"tigole|silence|natty|bandi|r00t|criterion|extended|anniv|25th|remastered|"
    r"proper|repack|mixed|japanese|spanish|french|korean|hindi|english|fra|eng|subbed)\b",
    re.IGNORECASE,
)
SEASON_RE = re.compile(r"\b(s\d{1,2}(?:-s\d{1,2})?|season\s*\d+(?:-\d+)?|e\d{1,2})\b", re.IGNORECASE)
YEAR_RE = re.compile(r"(?:^|[\s\.\(\[_-])(19\d{2}|20\d{2})(?:$|[\s\.\)\]_-])")


def load_json(path: Path, default):
    if path.exists():
        try:
            with open(path, "r", encoding="utf-8") as f:
                return json.load(f)
        except Exception:
            pass
    return json.loads(json.dumps(default))


def save_json(path: Path, data):
    with open(path, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2, ensure_ascii=False)


def clean_title_and_year(raw_name: str):
    name = Path(raw_name).stem if "." in raw_name else raw_name
    year = None
    year_match = YEAR_RE.search(name)
    if year_match:
        year = int(year_match.group(1))

    # Cut at season marker or technical tag if present
    cleaned = name
    # Remove bracketed technical junk like (1080p ...) or [x265]
    cleaned = re.sub(r"[\(\[][^\)\]]*(?:1080p|720p|2160p|x265|x264|hevc|bluray|web|aac|eac3|10bit)[^\)\]]*[\)\]]", " ", cleaned, flags=re.IGNORECASE)
    # Remove standalone year in parens or bare
    if year:
        cleaned = re.sub(rf"\({year}\)", " ", cleaned)
        cleaned = re.sub(rf"\b{year}\b.*$", " ", cleaned)

    cleaned = SEASON_RE.sub(" ", cleaned)
    cleaned = CLEAN_TAGS_RE.sub(" ", cleaned)
    cleaned = re.sub(r"[\._]+", " ", cleaned)
    cleaned = re.sub(r"\s*-\s*$", "", cleaned)
    cleaned = re.sub(r"\s{2,}", " ", cleaned).strip(" -_")
    if not cleaned:
        cleaned = name
    return cleaned, year


def detect_country(file_path: Path, root_path: Path) -> str | None:
    try:
        rel = file_path.relative_to(root_path)
        parts = rel.parts
        start_idx = 1 if (parts and parts[0].upper() in {"FRESH X", "WATCH NEXT"}) else 0
        # Expect <Country>/<MovieFolder>/<File> -> at least 3 parts from start_idx
        if len(parts) - start_idx >= 3:
            candidate = parts[start_idx]
            if not YEAR_RE.search(candidate) and not SEASON_RE.search(candidate):
                return candidate
    except ValueError:
        pass
    return None


def read_letterboxd_url(file_path: Path) -> str | None:
    url_file = file_path.parent / "Letterboxd.url"
    if url_file.exists():
        try:
            for line in url_file.read_text(encoding="utf-8", errors="ignore").splitlines():
                if line.strip().upper().startswith("URL="):
                    return line.strip()[4:].strip()
        except Exception:
            pass
    return None


def _curl_get(url: str, timeout: int = 12) -> str | None:
    try:
        out = subprocess.check_output(
            [
                "curl.exe", "-s", "-L", "--max-time", str(timeout),
                "-A", "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
                url,
            ],
            stderr=subprocess.DEVNULL,
        )
        return out.decode("utf-8", errors="ignore")
    except Exception:
        return None


def fetch_letterboxd_metadata(letterboxd_url: str | None, title: str, year: int | None) -> dict | None:
    try:
        from bs4 import BeautifulSoup
    except ImportError:
        return None

    target_url = letterboxd_url
    if not target_url or "/film/" not in target_url:
        q = urllib.parse.quote_plus(f"{title} {year}" if year else title)
        search_html = _curl_get(f"https://letterboxd.com/search/films/{q}/")
        if search_html:
            soup = BeautifulSoup(search_html, "html.parser")
            link = soup.select_one("ul.results li a[href^='/film/'], .film-detail-content a[href^='/film/']")
            if link and link.get("href"):
                target_url = "https://letterboxd.com" + link["href"]

    if not target_url or "/film/" not in target_url:
        return None

    html = _curl_get(target_url)
    if not html:
        return None

    soup = BeautifulSoup(html, "html.parser")
    if "404" in (soup.title.string if soup.title and soup.title.string else "") and "Letterboxd" in soup.title.string:
        return None

    rating = None
    tw2 = soup.find("meta", attrs={"name": "twitter:data2"})
    if tw2 and tw2.get("content"):
        m = re.search(r"(\d+\.\d+|\d+)\s+out\s+of\s+5", tw2["content"])
        if m:
            rating = float(m.group(1))

    desc_meta = soup.find("meta", attrs={"name": "description"})
    overview = desc_meta.get("content").strip() if desc_meta and desc_meta.get("content") else None

    poster = None
    genre = None
    director = None
    ld_tag = soup.find("script", attrs={"type": "application/ld+json"})
    if ld_tag and ld_tag.string:
        raw_ld = re.sub(r"/\*.*?\*/", "", ld_tag.string, flags=re.S).strip()
        try:
            ld = json.loads(raw_ld)
            poster = ld.get("image")
            if isinstance(ld.get("genre"), list) and ld["genre"]:
                genre = ", ".join(str(g) for g in ld["genre"][:3])
            if isinstance(ld.get("director"), list) and ld["director"]:
                director = ld["director"][0].get("name")
            if rating is None and isinstance(ld.get("aggregateRating"), dict):
                rv = ld["aggregateRating"].get("ratingValue")
                if rv is not None:
                    rating = float(rv)
        except Exception:
            pass

    if not poster:
        og_img = soup.find("meta", attrs={"property": "og:image"})
        if og_img and og_img.get("content"):
            poster = og_img["content"]

    if not any([rating, overview, poster]):
        return None

    return {
        "poster": poster,
        "genre": genre,
        "overview": overview,
        "year": year,
        "rating": rating,
        "director": director,
        "letterboxd_url": target_url,
    }


def detect_collection(file_path: Path, root_path: Path, root_name: str) -> str:
    try:
        rel = file_path.relative_to(root_path)
        if len(rel.parts) > 1:
            top_sub = rel.parts[0]
            if top_sub.upper() in {"FRESH X", "WATCH NEXT"}:
                return top_sub.upper()
    except ValueError:
        pass
    return root_name


def infer_moods(title: str, year: int | None, genre: str | None) -> list[str]:
    moods = set()
    lower = title.lower()
    for kw, kw_moods in TITLE_MOOD_HINTS.items():
        if kw in lower:
            moods.update(kw_moods)
    if genre:
        for g_part in re.split(r"[,/&]+", genre.lower()):
            g_part = g_part.strip()
            if g_part in GENRE_MOOD_MAP:
                moods.update(GENRE_MOOD_MAP[g_part])
    if year and year < 2000:
        moods.add("Classic (Pre-2000)")
    if year and year >= 2018:
        moods.add("Recent (2018+)")
    return sorted(moods)


def scan_library(config: dict, user_data: dict, meta_cache: dict) -> list[dict]:
    items = []
    seen_paths = set()
    watched_set = set(user_data.get("watched", []))
    custom_moods = user_data.get("moods", {})

    for folder_cfg in config.get("folders", []):
        root = Path(folder_cfg["path"])
        root_name = folder_cfg.get("name") or root.name
        if not root.exists():
            continue

        # Walk directory tree; group multi-video folders that look like series or single-movie folders
        for dirpath, dirnames, filenames in os.walk(root):
            # Prune skipped dirs
            dirnames[:] = [d for d in dirnames if d.lower() not in SKIP_DIR_NAMES]
            current_dir = Path(dirpath)
            videos = sorted(
                [current_dir / f for f in filenames if Path(f).suffix.lower() in VIDEO_EXTS],
                key=lambda p: p.name.lower(),
            )
            if not videos:
                continue

            is_root_or_collection = (
                current_dir == root
                or current_dir.name.upper() in {"FRESH X", "WATCH NEXT"}
            )

            if is_root_or_collection or len(videos) == 1:
                # Treat each video file as a movie (unless its name clearly has S01E01 etc.)
                for v in videos:
                    v_str = str(v)
                    if v_str in seen_paths:
                        continue
                    seen_paths.add(v_str)
                    # If single video inside a named movie folder, prefer folder name if cleaner
                    raw_for_title = (
                        current_dir.name
                        if (not is_root_or_collection and len(videos) == 1 and len(current_dir.name) > 3)
                        else v.name
                    )
                    title, year = clean_title_and_year(raw_for_title)
                    collection = detect_collection(v, root, root_name)
                    country = detect_country(v, root)
                    lb_url = read_letterboxd_url(v)
                    size_mb = round(v.stat().st_size / (1024 * 1024))
                    meta = meta_cache.get(v_str, {})
                    moods = custom_moods.get(v_str)
                    if moods is None:
                        moods = infer_moods(title, year, meta.get("genre"))
                    items.append({
                        "id": v_str,
                        "title": title,
                        "year": year or meta.get("year"),
                        "type": "series" if SEASON_RE.search(v.name) else "movie",
                        "collection": collection,
                        "country": country,
                        "path": v_str,
                        "episodes": [v_str],
                        "episode_count": 1,
                        "size_mb": size_mb,
                        "watched": v_str in watched_set,
                        "moods": moods,
                        "poster": meta.get("poster"),
                        "genre": meta.get("genre"),
                        "overview": meta.get("overview"),
                        "rating": meta.get("rating"),
                        "director": meta.get("director"),
                        "letterboxd_url": meta.get("letterboxd_url") or lb_url,
                    })
            else:
                # Multiple videos in a subfolder -> treat as a Series (or multi-part)
                # Use the top-level series folder under root/collection
                rel = current_dir.relative_to(root)
                series_dir = root / rel.parts[0]
                if rel.parts[0].upper() in {"FRESH X", "WATCH NEXT"} and len(rel.parts) > 1:
                    series_dir = root / rel.parts[0] / rel.parts[1]
                s_id = str(series_dir)

                # Gather all videos under series_dir once
                if s_id in seen_paths:
                    continue
                seen_paths.add(s_id)
                all_eps = sorted(
                    [
                        str(p)
                        for p in series_dir.rglob("*")
                        if p.is_file() and p.suffix.lower() in VIDEO_EXTS
                    ]
                )
                for ep in all_eps:
                    seen_paths.add(ep)

                title, year = clean_title_and_year(series_dir.name)
                collection = detect_collection(series_dir, root, root_name)
                total_mb = round(sum(Path(ep).stat().st_size for ep in all_eps) / (1024 * 1024))
                meta = meta_cache.get(s_id, {})
                moods = custom_moods.get(s_id)
                if moods is None:
                    moods = infer_moods(title, year, meta.get("genre"))
                items.append({
                    "id": s_id,
                    "title": title,
                    "year": year or meta.get("year"),
                    "type": "series",
                    "collection": collection,
                    "path": s_id,
                    "episodes": all_eps,
                    "episode_count": len(all_eps),
                    "size_mb": total_mb,
                    "watched": s_id in watched_set,
                    "moods": moods,
                    "poster": meta.get("poster"),
                    "genre": meta.get("genre"),
                    "overview": meta.get("overview"),
                })

    items.sort(key=lambda x: x["title"].lower())
    return items


def fetch_itunes_metadata(title: str, year: int | None, is_series: bool) -> dict | None:
    try:
        media = "tvShow" if is_series else "movie"
        q = urllib.parse.urlencode({"term": title, "media": media, "limit": 5})
        url = f"https://itunes.apple.com/search?{q}"
        req = urllib.request.Request(url, headers={"User-Agent": "MoviePicker/1.0"})
        with urllib.request.urlopen(req, timeout=2.5) as resp:
            data = json.loads(resp.read().decode("utf-8"))
        results = data.get("results", [])
        if not results:
            return None
        best = results[0]
        if year:
            for r in results:
                rel = r.get("releaseDate", "")[:4]
                if rel.isdigit() and abs(int(rel) - year) <= 1:
                    best = r
                    break
        artwork = best.get("artworkUrl100", "")
        if artwork:
            artwork = artwork.replace("100x100bb", "600x600bb")
        rel_year = best.get("releaseDate", "")[:4]
        return {
            "poster": artwork or None,
            "genre": best.get("primaryGenreName"),
            "overview": best.get("longDescription") or best.get("shortDescription"),
            "year": int(rel_year) if rel_year.isdigit() else year,
        }
    except Exception:
        return None


class MoviePickerHandler(http.server.SimpleHTTPRequestHandler):
    def log_message(self, format, *args):
        pass  # Keep console clean

    def _send_json(self, payload, status=200):
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def _read_json_body(self):
        length = int(self.headers.get("Content-Length", 0))
        if length == 0:
            return {}
        return json.loads(self.rfile.read(length).decode("utf-8"))

    def do_GET(self):
        parsed = urllib.parse.urlparse(self.path)
        if parsed.path == "/api/health":
            return self._send_json({"ok": True})

        if parsed.path == "/api/library":
            config = load_json(CONFIG_FILE, DEFAULT_CONFIG)
            user_data = load_json(USER_DATA_FILE, {"watched": [], "moods": {}})
            meta_cache = load_json(META_CACHE_FILE, {})
            items = scan_library(config, user_data, meta_cache)
            collections = sorted({item["collection"] for item in items})
            countries = sorted({item["country"] for item in items if item.get("country")})
            return self._send_json({
                "items": items,
                "collections": collections,
                "countries": countries,
                "folders": config.get("folders", []),
                "mpv_path": config.get("mpv_path"),
            })

        if parsed.path == "/" or parsed.path == "/index.html":
            index_path = BASE_DIR / "index.html"
            content = index_path.read_bytes()
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(content)))
            self.end_headers()
            self.wfile.write(content)
            return

        self.send_error(404)

    def do_POST(self):
        parsed = urllib.parse.urlparse(self.path)
        body = self._read_json_body()

        if parsed.path == "/api/pick":
            config = load_json(CONFIG_FILE, DEFAULT_CONFIG)
            user_data = load_json(USER_DATA_FILE, {"watched": [], "moods": {}})
            meta_cache = load_json(META_CACHE_FILE, {})
            items = scan_library(config, user_data, meta_cache)

            collection = body.get("collection", "ALL")
            country = body.get("country", "ALL")
            item_type = body.get("type", "ALL")
            mood = body.get("mood", "ALL")
            exclude_watched = body.get("exclude_watched", True)
            exclude_id = body.get("exclude_id")

            pool = items
            if collection and collection != "ALL":
                pool = [i for i in pool if i["collection"] == collection]
            if country and country != "ALL":
                pool = [i for i in pool if i.get("country") == country]
            if item_type and item_type != "ALL":
                pool = [i for i in pool if i["type"] == item_type]
            if exclude_watched:
                pool = [i for i in pool if not i["watched"]]
            if mood and mood != "ALL":
                mood_pool = [i for i in pool if mood in i["moods"]]
                # If mood filter has matches, use it; otherwise inform user
                pool = mood_pool

            if len(pool) > 1 and exclude_id:
                pool = [i for i in pool if i["id"] != exclude_id]

            if not pool:
                return self._send_json({"item": None, "total_matches": 0})

            picked = random.choice(pool)

            # Enrich picked item metadata once if not cached
            if picked["id"] not in meta_cache:
                meta = None
                if picked["type"] == "movie":
                    meta = fetch_letterboxd_metadata(picked.get("letterboxd_url"), picked["title"], picked["year"])
                if not meta:
                    meta = fetch_itunes_metadata(picked["title"], picked["year"], picked["type"] == "series")
                if meta:
                    meta_cache[picked["id"]] = meta
                    save_json(META_CACHE_FILE, meta_cache)
                    picked["poster"] = meta.get("poster")
                    picked["genre"] = meta.get("genre")
                    picked["overview"] = meta.get("overview")
                    picked["rating"] = meta.get("rating")
                    picked["director"] = meta.get("director")
                    if meta.get("letterboxd_url"):
                        picked["letterboxd_url"] = meta["letterboxd_url"]
                    if not picked["year"] and meta.get("year"):
                        picked["year"] = meta["year"]
                    if picked["id"] not in user_data.get("moods", {}):
                        picked["moods"] = infer_moods(picked["title"], picked["year"], picked["genre"])

            return self._send_json({"item": picked, "total_matches": len(pool)})

        if parsed.path == "/api/fetch-all-metadata":
            config = load_json(CONFIG_FILE, DEFAULT_CONFIG)
            user_data = load_json(USER_DATA_FILE, {"watched": [], "moods": {}})
            meta_cache = load_json(META_CACHE_FILE, {})
            items = scan_library(config, user_data, meta_cache)
            updated = 0
            for item in items:
                cached = meta_cache.get(item["id"])
                if cached and (cached.get("rating") is not None or item["type"] == "series"):
                    continue
                meta = None
                if item["type"] == "movie":
                    meta = fetch_letterboxd_metadata(item.get("letterboxd_url"), item["title"], item["year"])
                if not meta:
                    meta = fetch_itunes_metadata(item["title"], item["year"], item["type"] == "series")
                if meta:
                    meta_cache[item["id"]] = meta
                    updated += 1
            save_json(META_CACHE_FILE, meta_cache)
            return self._send_json({"ok": True, "updated": updated, "total": len(items)})

        if parsed.path == "/api/play":
            config = load_json(CONFIG_FILE, DEFAULT_CONFIG)
            mpv = config.get("mpv_path", "mpv")
            if not Path(mpv).exists():
                mpv = "mpv"
            episodes = body.get("episodes") or ([body["path"]] if body.get("path") else [])
            if not episodes:
                return self._send_json({"ok": False, "error": "No file specified"}, 400)
            try:
                subprocess.Popen([mpv, *episodes], creationflags=subprocess.DETACHED_PROCESS)
                return self._send_json({"ok": True})
            except Exception as e:
                return self._send_json({"ok": False, "error": str(e)}, 500)

        if parsed.path == "/api/open-folder":
            target = body.get("path")
            if not target or not Path(target).exists():
                return self._send_json({"ok": False, "error": "Path not found"}, 404)
            p = Path(target)
            if p.is_file():
                subprocess.Popen(["explorer", f"/select,{target}"])
            else:
                subprocess.Popen(["explorer", target])
            return self._send_json({"ok": True})

        if parsed.path == "/api/watched":
            item_id = body.get("id")
            watched = bool(body.get("watched", True))
            user_data = load_json(USER_DATA_FILE, {"watched": [], "moods": {}})
            w_set = set(user_data.get("watched", []))
            if watched:
                w_set.add(item_id)
            else:
                w_set.discard(item_id)
            user_data["watched"] = sorted(w_set)
            save_json(USER_DATA_FILE, user_data)
            return self._send_json({"ok": True, "watched": watched})

        if parsed.path == "/api/mood":
            item_id = body.get("id")
            moods = body.get("moods", [])
            user_data = load_json(USER_DATA_FILE, {"watched": [], "moods": {}})
            user_data.setdefault("moods", {})[item_id] = moods
            save_json(USER_DATA_FILE, user_data)
            return self._send_json({"ok": True, "moods": moods})

        if parsed.path == "/api/folders":
            config = load_json(CONFIG_FILE, DEFAULT_CONFIG)
            action = body.get("action")
            folder_path = body.get("path", "").strip()
            folder_name = body.get("name", "").strip()
            folders = config.get("folders", [])
            if action == "add" and folder_path:
                if not Path(folder_path).exists():
                    return self._send_json({"ok": False, "error": "Folder does not exist"}, 400)
                if not any(os.path.normcase(f["path"]) == os.path.normcase(folder_path) for f in folders):
                    folders.append({"path": folder_path, "name": folder_name or Path(folder_path).name})
            elif action == "remove" and folder_path:
                folders = [f for f in folders if os.path.normcase(f["path"]) != os.path.normcase(folder_path)]
            config["folders"] = folders
            save_json(CONFIG_FILE, config)
            return self._send_json({"ok": True, "folders": folders})

        self.send_error(404)


class ReusableTCPServer(socketserver.ThreadingMixIn, socketserver.TCPServer):
    allow_reuse_address = True
    daemon_threads = True


def main():
    if not CONFIG_FILE.exists():
        save_json(CONFIG_FILE, DEFAULT_CONFIG)
    if not USER_DATA_FILE.exists():
        save_json(USER_DATA_FILE, {"watched": [], "moods": {}})
    if not META_CACHE_FILE.exists():
        save_json(META_CACHE_FILE, {})

    with ReusableTCPServer(("127.0.0.1", PORT), MoviePickerHandler) as httpd:
        print(f"Movie Picker running at http://127.0.0.1:{PORT}")
        try:
            httpd.serve_forever()
        except KeyboardInterrupt:
            pass


if __name__ == "__main__":
    main()
