#!/usr/bin/env python3
"""Loopback-only macOS Vision OCR bridge for the Docker development worker."""

import hmac
import http.server
import os
from pathlib import Path
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parent.parent
MAX_IMAGE_BYTES = 10 * 1024 * 1024
MAX_TEXT_BYTES = 20_000
PORT = 8765
TYPES = {
    "image/jpeg": ".jpg",
    "image/png": ".png",
    "image/gif": ".gif",
    "image/webp": ".webp",
}


def token_from_env_file():
    for line in (ROOT / ".env").read_text().splitlines():
        key, separator, value = line.partition("=")
        if separator and key.strip() == "VISION_OCR_TOKEN":
            token = value.strip()
            if len(token) == 64 and all(char in "0123456789abcdef" for char in token):
                return token
    raise RuntimeError("VISION_OCR_TOKEN is missing or invalid")


TOKEN = token_from_env_file()


class Handler(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        if self.path != "/ocr":
            self.send_error(404)
            return

        supplied = self.headers.get("Authorization", "")
        if not hmac.compare_digest(supplied, "Bearer " + TOKEN):
            self.send_error(401)
            return

        content_type = self.headers.get("Content-Type", "").split(";", 1)[0]
        try:
            length = int(self.headers.get("Content-Length", ""))
        except ValueError:
            length = 0
        if content_type not in TYPES or length < 1 or length > MAX_IMAGE_BYTES:
            self.send_error(400)
            return

        data = self.rfile.read(length)
        if len(data) != length:
            self.send_error(400)
            return

        with tempfile.NamedTemporaryFile(suffix=TYPES[content_type], delete=False) as file:
            path = file.name
            file.write(data)
        try:
            result = subprocess.run(
                [str(ROOT / "tmp" / "vision_ocr"), path],
                stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL,
                timeout=35,
                check=False,
            )
        except (OSError, subprocess.TimeoutExpired):
            self.send_error(503)
            return
        finally:
            os.unlink(path)

        if result.returncode != 0:
            self.send_error(503)
            return

        body = result.stdout[:MAX_TEXT_BYTES]
        self.send_response(200)
        self.send_header("Content-Type", "text/plain; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, format, *args):
        return


if __name__ == "__main__":
    http.server.ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
