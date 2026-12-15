from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlparse, parse_qs
from zipfile import ZipFile, ZIP_STORED, ZIP_DEFLATED
import base64
import hashlib
import json
import os
import re
import math
import subprocess
import tempfile
import wave
from array import array

ROOT = Path(tempfile.mkdtemp(prefix="absorb-audiobookshelf-fixture-"))
BOOK = "f91d5f43-1d0a-4080-86ef-043c089bd001"
AUDIO = "f91d5f43-1d0a-4080-86ef-043c089bd002"
LIBRARY = "f91d5f43-1d0a-4080-86ef-043c089bd003"
NARRATED = "f91d5f43-1d0a-4080-86ef-043c089bd004"
TOKEN = "local-absorb-fixture"
MARKERS = ["First Lighthouse", "Second Lighthouse", "Third Lighthouse"]
cover = base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAAAIAAAADCAIAAAA2iEnWAAAAEklEQVR4nGN4WpHw981dBhQKAIt6DYoLf1mVAAAAAElFTkSuQmCC")
epub = ROOT / "Lighthouse Sample.epub"
with ZipFile(epub, "w", ZIP_DEFLATED) as archive:
    archive.writestr("mimetype", "application/epub+zip", ZIP_STORED)
    archive.writestr("META-INF/container.xml", '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
    manifest = ''.join(f'<item id="c{i}" href="chapter{i}.xhtml" media-type="application/xhtml+xml"/>' for i in range(3))
    spine = ''.join(f'<itemref idref="c{i}"/>' for i in range(3))
    archive.writestr("book.opf", f'<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="id">urn:uuid:{BOOK}</dc:identifier><dc:title>Lighthouse Sample</dc:title><dc:language>en</dc:language><meta property="dcterms:modified">2026-12-11T00:00:00Z</meta></metadata><manifest><item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>{manifest}</manifest><spine>{spine}</spine></package>')
    links = ''.join(f'<li><a href="chapter{i}.xhtml">{title}</a></li>' for i, title in enumerate(MARKERS))
    archive.writestr("nav.xhtml", f'<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><title>Contents</title></head><body><nav epub:type="toc"><ol>{links}</ol></nav></body></html>')
    for i, title in enumerate(MARKERS):
        paragraphs = ''.join(f'<p id="p{j}">{title}, paragraph {j}. The keeper noted the arrival of a small sail near the shoal. The fog had cleared, and the sea showed a band of quiet green below the tower.</p>' for j in range(1, 46))
        archive.writestr(f"chapter{i}.xhtml", f'<html xmlns="http://www.w3.org/1999/xhtml"><head><title>{title}</title></head><body><h1>{title}</h1>{paragraphs}</body></html>')

narrated_epub = ROOT / "Narrated Lighthouse.epub"

def make_narrated_epub():
    with ZipFile(epub) as source, ZipFile(narrated_epub, "w", ZIP_DEFLATED) as target:
        for entry in source.infolist():
            content = source.read(entry)
            if entry.filename == "book.opf":
                content = content.replace(BOOK.encode(), NARRATED.encode())
                content = content.replace(b'id="c0"', b'id="c0" media-overlay="smil"')
                content = content.replace(b'</manifest>', b'<item id="smil" href="chapter0.smil" media-type="application/smil+xml"/><item id="narration" href="harbor.m4a" media-type="audio/mp4"/></manifest>')
            target.writestr(entry, content)
        target.write(ROOT / "harbor.m4a", "harbor.m4a")
        clips = ''.join(f'<par><text src="chapter0.xhtml#p{i + 1}"/><audio src="harbor.m4a" clipBegin="{i * 12}s" clipEnd="{(i + 1) * 12}s"/></par>' for i in range(3))
        target.writestr("chapter0.smil", f'<smil xmlns="http://www.w3.org/ns/SMIL" version="3.0"><body><seq>{clips}</seq></body></smil>')
    entries.append({"id":NARRATED,"libraryId":LIBRARY,"mediaType":"book","numAudioFiles":0,"media":{"metadata":{"title":"Narrated Lighthouse","authorName":"Demo Author"},"duration":0,"ebookFormat":"epub","audioFiles":[],"chapters":[],"ebookFile":{"ino":"4","ebookFormat":"epub","metadata":{"filename":narrated_epub.name,"size":narrated_epub.stat().st_size}}}})

entries = [
    {"id":BOOK,"libraryId":LIBRARY,"mediaType":"book","numAudioFiles":0,"media":{"metadata":{"title":"Lighthouse Sample","authorName":"Demo Author","description":"Original EPUB test fixture."},"duration":0,"ebookFormat":"epub","audioFiles":[],"chapters":[],"ebookFile":{"ino":"4","ebookFormat":"epub","metadata":{"filename":epub.name,"size":epub.stat().st_size}}}},
    {"id":AUDIO,"libraryId":LIBRARY,"mediaType":"book","numAudioFiles":1,"media":{"metadata":{"title":"Harbor Audio Sample","authorName":"Demo Author"},"duration":36,"audioFiles":[{"ino":"5","duration":36,"metadata":{"filename":"harbor.m4a"}}],"chapters":[{"id":0,"start":0,"end":18,"title":"First tone"},{"id":1,"start":18,"end":36,"title":"Second tone"}]}},
]
entries[1]["media"]["ebookFile"] = entries[0]["media"]["ebookFile"]
entries[1]["media"]["ebookFormat"] = "epub"
progress = {}
user = {"id":"local-fixture-user","username":"demo","token":TOKEN,"type":"user","permissions":{},"bookmarks":[]}
library = {"id":LIBRARY,"name":"Sample Library","mediaType":"book","provider":"fixture"}
session = {"id":"local-session","libraryItemId":AUDIO,"timeListening":0,"currentTime":0,"duration":36,"playMethod":0,"audioTracks":[{"index":1,"startOffset":0,"duration":36,"contentUrl":f"/api/items/{AUDIO}/file/5","mimeType":"audio/mp4","title":"Harbor tone"}],"chapters":entries[1]["media"]["chapters"]}

class Server(BaseHTTPRequestHandler):
    def _bytes(self, data, typ, status=200, **headers):
        self.send_response(status)
        self.send_header("Content-Type", typ)
        self.send_header("Content-Length", str(len(data)))
        for k, v in headers.items():
            self.send_header(k.replace("_", "-"), str(v))
        self.end_headers()
        sent = 0
        try:
            if self.command != "HEAD":
                sent = self.wfile.write(data)
        finally:
            if typ == "audio/mp4":
                value = self.headers.get("Range", "")
                if value and not re.fullmatch(r"bytes=[\d, -]{1,80}", value):
                    value = "other"
                client = "audit" if self.headers.get("User-Agent") == "Absorb-CI-range-audit" else "player"
                print(f"AUDIO_HTTP client={client} method={self.command} range={value or 'none'} "
                      f"status={status} advertised={len(data)} sent={sent} "
                      f"content_range={headers.get('Content_Range', 'none')}", flush=True)

    def file_bytes(self, data, media_type):
        range_header = self.headers.get("range", "")
        # Range applies to GET. A HEAD probe still describes the entire file.
        if not range_header or self.command != "GET":
            return self._bytes(data, media_type, Accept_Ranges="bytes")
        match = re.fullmatch(r"bytes=(\d*)-(\d*)", range_header)
        if match and (match[1] or match[2]):
            if match[1]:
                start = int(match[1])
                end = min(int(match[2] or len(data) - 1), len(data) - 1)
            else:
                start = max(0, len(data) - int(match[2]))
                end = len(data) - 1
            if start <= end:
                return self._bytes(data[start:end + 1], media_type, 206,
                                   Accept_Ranges="bytes", Content_Range=f"bytes {start}-{end}/{len(data)}")
        return self._bytes(b"", media_type, 416, Content_Range=f"bytes */{len(data)}")

    def js(self, data, status=200):
        self._bytes(json.dumps(data).encode(), "application/json", status)

    def auth(self):
        return {**user, "mediaProgress": list(progress.values())}

    def login(self):
        return {"user": self.auth(),"userDefaultLibraryId": LIBRARY,"serverSettings":{"version":"2.37.0"},"Source":"audiobookshelf"}

    def do_POST(self):
        path = urlparse(self.path).path
        self.rfile.read(int(self.headers.get("content-length") or 0))
        if path in ("/fixture/hinge/fold", "/fixture/hinge/unfold"):
            command = ["close"] if path.endswith("/fold") else ["sweep", "0", "180", "1"]
            subprocess.run(["bash", os.environ["ABSORB_HINGE_SCRIPT"], "--device", os.environ["MEDIA_SIMULATOR"], *command], check=True, timeout=30)
            return self.js({"posture": command[0]})
        if path in ("/login","/api/authorize"):
            return self.js(self.login())
        if path == f"/api/items/{AUDIO}/play":
            print("PLAY", path, flush=True)
            return self.js(session)
        if path.startswith("/api/libraries/") and path.endswith("/items/batch"):
            return self.js({"libraryItems":entries})
        self.js({})

    def do_PATCH(self):
        path = urlparse(self.path).path
        payload = json.loads(self.rfile.read(int(self.headers.get("content-length") or 0)) or "{}")
        if path.startswith("/api/me/progress/"):
            item = path.split("/")[-1]
            saved = progress.setdefault(item, {"id":item,"libraryItemId":item,"currentTime":0,"isFinished":False})
            saved.update(payload)
            print("PROGRESS", item, json.dumps(saved), flush=True)
            return self.js(saved)
        self.js({})

    def do_HEAD(self):
        self.do_GET()

    def do_GET(self):
        path = urlparse(self.path).path
        query = parse_qs(urlparse(self.path).query)
        if path == "/public/session/local-session/track/1":
            path = f"/api/items/{AUDIO}/file/5"
        if path in ("/ping","/status"):
            return self.js({"success":True,"isInit":True,"serverVersion":"2.37.0"})
        if path == "/api/me":
            return self.js(self.auth())
        if path == "/api/libraries":
            return self.js({"libraries":[library]})
        if path.startswith("/api/libraries/"):
            if path.endswith("/items"):
                candidates = entries if query.get("filter") != ["issues"] else []
                return self.js({"results":candidates,"total":len(candidates)})
            if path.endswith("/search"):
                selected = [entry for entry in entries if query.get("q",[""])[0].lower() in entry["media"]["metadata"]["title"].lower()]
                return self.js({"book":[{"libraryItem":i,"matchKey":"title"} for i in selected]})
            if path.endswith("/personalized"):
                return self.js([{"id":"recently-added","label":"Recently Added","type":"book","entities":entries}])
            if path.endswith(("/authors","/narrators","/series","/collections")):
                return self.js({"results":[],"total":0})
            return self.js({"library":library,"filterdata":{},"issues":0})
        if path.startswith("/api/me/progress/"):
            return self.js(progress.get(path.split("/")[-1], {}))
        if path.startswith("/api/items/"):
            item = next((i for i in entries if i["id"] == path.split("/")[3]), None)
            if item is None:
                return self.js({},404)
            if path.endswith("/cover"):
                if item["id"] == AUDIO:
                    return self.js({}, 404)
                return self._bytes(cover,"image/png")
            if path.endswith("/file/4"):
                file = narrated_epub if item["id"] == NARRATED else epub
                return self.file_bytes(file.read_bytes(), "application/epub+zip")
            if path.endswith("/file/5"):
                return self.file_bytes((ROOT / "harbor.m4a").read_bytes(), "audio/mp4")
            return self.js({**item,"userMediaProgress":progress.get(item["id"])})
        return self.js({}, 404)

if __name__ == "__main__":
    sample_rate = 16000
    with wave.open(str(ROOT / "tone.wav"), "wb") as file:
        file.setparams((1, 2, sample_rate, 0, "NONE", "not compressed"))
        for frequency in (330, 440):
            one_second = array("h", (round(2800 * math.sin(2 * math.pi * frequency * i / sample_rate))
                                     for i in range(sample_rate)))
            file.writeframes(one_second.tobytes() * 18)
    subprocess.run(["afconvert", "-f", "m4af", "-d", "aac",
                    str(ROOT / "tone.wav"), str(ROOT / "harbor.m4a")], check=True)
    audio = (ROOT / "harbor.m4a").read_bytes()
    print(f"AUDIO_ENCODING bytes={len(audio)} sha256={hashlib.sha256(audio).hexdigest()}", flush=True)
    try:
        info = subprocess.run(["afinfo", str(ROOT / "harbor.m4a")], check=True,
                              text=True, capture_output=True, timeout=5)
        for line in info.stdout.splitlines():
            if line.strip().lower().startswith(("data format:", "estimated duration:", "bit rate:")):
                print(f"AUDIO_ENCODING {line.strip()}", flush=True)
    except (OSError, subprocess.SubprocessError):
        print("AUDIO_ENCODING afinfo unavailable", flush=True)
    make_narrated_epub()
    ThreadingHTTPServer(("127.0.0.1", int(os.environ.get("ABSORB_SMOKE_PORT", "8765"))), Server).serve_forever()
