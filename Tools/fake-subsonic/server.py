"""A tiny Subsonic server for Yama's UI tests: one music library and one radio library.

Run Tools/fake-subsonic/make-media.sh first to generate the audio and covers.
"""
import json
import os
import re
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

MEDIA = os.path.join(os.path.dirname(os.path.abspath(__file__)), "media")

TRACKS = [
    {"id": f"tr-{n}", "title": f"Test Song {n}", "album": "Test Album", "albumId": "al-1", "artist": "Test Artist",
     "artistId": "ar-1", "track": n if n <= 3 else n - 3, "discNumber": 1 if n <= 3 else 2, "duration": 20,
     "coverArt": "cover3", "suffix": "m4a", "_file": "song.m4a"}
    for n in range(1, 6)
]
ALBUM = {"id": "al-1", "name": "Test Album", "artist": "Test Artist", "artistId": "ar-1", "coverArt": "cover3",
         "songCount": 5, "duration": 100, "year": 2026, "created": "2026-12-01T00:00:00Z",
         "discTitles": [{"disc": 1, "title": "Studio"}, {"disc": 2, "title": "Live"}]}

STATIONS = [
    {"id": "st-1", "title": "KYMA broadcast", "album": "KYMA 98.7 FM", "albumId": "al-st-1", "artist": "Yama Radio",
     "artistId": "ar-radio", "duration": 600, "coverArt": "cover1", "suffix": "m4a", "_file": "station1.m4a"},
    {"id": "st-2", "title": "Wave broadcast", "album": "Wave 101", "albumId": "al-st-2", "artist": "Yama Radio",
     "artistId": "ar-radio", "duration": 900, "coverArt": "cover2", "suffix": "m4a", "_file": "station2.m4a"},
]
STATION_ALBUMS = [
    {"id": s["albumId"], "name": s["album"], "artist": "Yama Radio", "artistId": "ar-radio", "coverArt": s["coverArt"],
     "songCount": 1, "duration": s["duration"], "created": "2026-12-20T00:00:00Z"}
    for s in STATIONS
]


def guide(station):
    lines = []
    step = 75
    for index, start in enumerate(range(0, station["duration"], step)):
        h, rem = divmod(start, 3600)
        m, s = divmod(rem, 60)
        stamp = f"{h}:{m:02d}:{s:02d}.0"
        if index % 4 == 3:
            lines.append(f"{stamp}\tad")
        else:
            lines.append(f"{stamp}\tsong\tArtist {index + 1}\t{station['album'].split()[0]} Song {index + 1}")
    return lines


def public(item):
    return {k: v for k, v in item.items() if not k.startswith("_")}


SONGS = {t["id"]: t for t in TRACKS + STATIONS}


class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        sys.stderr.write("%s\n" % (fmt % args))

    def reply(self, body):
        data = json.dumps({"subsonic-response": {"status": "ok", "version": "1.16.1", **body}}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def send_file(self, path, content_type):
        size = os.path.getsize(path)
        start, end = 0, size - 1
        match = re.match(r"bytes=(\d*)-(\d*)", self.headers.get("Range", ""))
        if match:
            if match.group(1):
                start = int(match.group(1))
                end = int(match.group(2)) if match.group(2) else size - 1
            else:
                start = size - int(match.group(2))
            self.send_response(206)
            self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
        else:
            self.send_response(200)
        self.send_header("Content-Type", content_type)
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Length", str(end - start + 1))
        self.end_headers()
        with open(path, "rb") as f:
            f.seek(start)
            remaining = end - start + 1
            try:
                while remaining > 0:
                    chunk = f.read(min(65536, remaining))
                    if not chunk:
                        break
                    self.wfile.write(chunk)
                    remaining -= len(chunk)
            except (BrokenPipeError, ConnectionResetError):
                pass

    def do_GET(self):
        url = urlparse(self.path)
        q = {k: v[0] for k, v in parse_qs(url.query).items()}
        endpoint = url.path.rsplit("/", 1)[-1].removesuffix(".view")
        folder = q.get("musicFolderId")
        music = folder in (None, "0")
        radio = folder in (None, "1")

        if endpoint == "ping" or endpoint == "scrobble":
            return self.reply({})
        if endpoint == "getMusicFolders":
            return self.reply({"musicFolders": {"musicFolder": [{"id": 0, "name": "Music"}, {"id": 1, "name": "Radio"}]}})
        if endpoint == "getAlbumList2":
            albums = (STATION_ALBUMS if radio else []) + ([ALBUM] if music else [])
            offset = int(q.get("offset", 0))
            return self.reply({"albumList2": {"album": albums[offset:offset + int(q.get("size", 60))]}})
        if endpoint == "getAlbum":
            if q["id"] == "al-1":
                return self.reply({"album": {**ALBUM, "song": [public(t) for t in TRACKS]}})
            station = next(s for s in STATIONS if s["albumId"] == q["id"])
            album = next(a for a in STATION_ALBUMS if a["id"] == q["id"])
            return self.reply({"album": {**album, "song": [public(station)]}})
        if endpoint == "getArtists":
            artists = ([{"id": "ar-1", "name": "Test Artist", "albumCount": 1, "coverArt": "cover3"}] if music else []) + \
                ([{"id": "ar-radio", "name": "Yama Radio", "albumCount": 2}] if radio else [])
            return self.reply({"artists": {"index": [{"name": "#", "artist": artists}]}})
        if endpoint == "getArtist":
            if q["id"] == "ar-1":
                return self.reply({"artist": {"id": "ar-1", "name": "Test Artist", "album": [ALBUM]}})
            return self.reply({"artist": {"id": "ar-radio", "name": "Yama Radio", "album": STATION_ALBUMS}})
        if endpoint == "getRandomSongs":
            songs = (STATIONS if radio else []) + (TRACKS if music else [])
            return self.reply({"randomSongs": {"song": [public(s) for s in songs]}})
        if endpoint == "search3":
            term = q.get("query", "").lower()
            return self.reply({"searchResult3": {
                "album": [a for a in [ALBUM] + STATION_ALBUMS if term in a["name"].lower()],
                "song": [public(s) for s in TRACKS + STATIONS if term in s["title"].lower()],
            }})
        if endpoint == "getLyricsBySongId":
            station = next((s for s in STATIONS if s["id"] == q["id"]), None)
            lyrics = [{"synced": False, "line": [{"value": line} for line in guide(station)]}] if station else []
            return self.reply({"lyricsList": {"structuredLyrics": lyrics}})
        if endpoint == "getCoverArt":
            return self.send_file(os.path.join(MEDIA, q["id"] + ".png"), "image/png")
        if endpoint == "stream":
            return self.send_file(os.path.join(MEDIA, SONGS[q["id"]]["_file"]), "audio/mp4")
        self.send_response(404)
        self.end_headers()


ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1]) if len(sys.argv) > 1 else 4848), Handler).serve_forever()
