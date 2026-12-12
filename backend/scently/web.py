"""HTTP layer: routing + JSON/CORS plumbing. Business rules live in
domain.py; persistence in db.py/catalog.py."""

import json
import os
import re
import secrets
import threading
import time
from contextlib import closing
from http.server import BaseHTTPRequestHandler
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

from . import catalog, domain
from .db import connect
from .errors import ApiError
from .security import active_token, bearer, hash_key, resolve_owner, rotate_session, verify_token
from .release import admin_change, admin_data


IMAGE_TYPES = {
    "image/png": ".png",
    "image/jpeg": ".jpg",
    "image/webp": ".webp",
    "image/gif": ".gif",
}
MAX_UPLOAD_BYTES = 10 * 1024 * 1024


def resize_photo(raw, destination):
    from io import BytesIO
    from PIL import Image, ImageOps
    Image.MAX_IMAGE_PIXELS = 20_000_000
    try:
        with Image.open(BytesIO(raw)) as source:
            if source.width * source.height > 20_000_000:
                raise ApiError(413, "Photo resolution is too large.")
            image = ImageOps.exif_transpose(source).convert("RGB")
            image.thumbnail((1280, 1280))
            image.save(destination, "WEBP", quality=85)
            image.thumbnail((320, 320))
            image.save(destination.with_name(destination.stem + "-thumb.webp"), "WEBP", quality=78)
    except (ValueError, OSError, Image.DecompressionBombError):
        raise ApiError(415, "This photo could not be decoded.") from None


def make_handler(db_path, origin, upload_dir=None):
    attempts = {}
    attempts_lock = threading.Lock()
    uploads = Path(
        upload_dir
        or os.environ.get("SCENTLY_UPLOAD_DIR")
        or Path(__file__).resolve().parent.parent / "uploads"
    )

    class Handler(BaseHTTPRequestHandler):
        def rate_limit(self, group):
            ip = self.client_address[0]
            if os.getenv("SCENTLY_TRUST_PROXY") == "true":
                ip = self.headers.get("X-Real-IP") or ip
            key = (ip, group)
            now = time.time()
            with attempts_lock:
                if len(attempts) >= 4096:
                    for old_key, timestamps in list(attempts.items()):
                        if now - timestamps[-1] >= 60:
                            del attempts[old_key]
                    if len(attempts) >= 4096 and key not in attempts:
                        raise ApiError(429, "Too many attempts. Try again later.")
                recent = [t for t in attempts.get(key, []) if now - t < 60]
                if len(recent) >= 30:
                    raise ApiError(429, "Too many attempts. Try again later.")
                recent.append(now)
                attempts[key] = recent

        def _cors_origin(self):
            request_origin = self.headers.get("Origin", "")
            if origin == "*":
                return "*"
            if request_origin == origin:
                return origin
            # Dev convenience: when the configured origin is localhost,
            # allow any localhost port (flutter run picks random ports).
            if re.fullmatch(r"https?://(localhost|127\.0\.0\.1)(:\d+)?", origin or "") and re.fullmatch(
                r"https?://(localhost|127\.0\.0\.1)(:\d+)?", request_origin or ""
            ):
                return request_origin
            return None

        def respond(self, status, data=None):
            self.send_response(status)
            allowed = self._cors_origin()
            if allowed:
                self.send_header("Access-Control-Allow-Origin", allowed)
                self.send_header("Vary", "Origin")
            self.send_header("Access-Control-Allow-Headers", "Authorization, Content-Type")
            self.send_header("Access-Control-Allow-Methods", "GET, POST, PATCH, DELETE, OPTIONS")
            self.send_header("Cache-Control", "no-store")
            body = json.dumps(data, ensure_ascii=False).encode() if data is not None else b""
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            if body:
                self.wfile.write(body)

        def respond_file(self, filename):
            if not re.fullmatch(r"[a-f0-9]{32}(?:-thumb)?\.(png|jpg|webp|gif)", filename or ""):
                raise ApiError(404, "Page not found.")
            path = uploads / filename
            if not path.is_file():
                raise ApiError(404, "Page not found.")
            data = path.read_bytes()
            ext = path.suffix
            content_type = next(
                (k for k, v in IMAGE_TYPES.items() if v == ext), "application/octet-stream"
            )
            self.send_response(200)
            allowed = self._cors_origin()
            if allowed:
                self.send_header("Access-Control-Allow-Origin", allowed)
                self.send_header("Vary", "Origin")
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Cache-Control", "public, max-age=86400")
            self.end_headers()
            self.wfile.write(data)

        def parse_multipart(self):
            try:
                size = int(self.headers.get("Content-Length", "0"))
                if not 0 < size <= MAX_UPLOAD_BYTES + 65536:
                    raise ApiError(413, "Photo is too large (max 10 MB).")
                raw = self.rfile.read(size)
                match = re.search(
                    r'boundary=(?:"([^"]+)"|([^;]+))',
                    self.headers.get("Content-Type", ""),
                )
                if not match:
                    raise ValueError
                boundary = (match.group(1) or match.group(2)).strip().encode()
                for part in raw.split(b"--" + boundary):
                    if part in (b"", b"--\r\n", b"--"):
                        continue
                    if part.startswith(b"\r\n"):
                        part = part[2:]
                    if b"\r\n\r\n" not in part:
                        continue
                    headers_raw, data = part.split(b"\r\n\r\n", 1)
                    headers = headers_raw.decode(errors="ignore")
                    name_match = re.search(r'name="([^"]+)"', headers)
                    if not name_match or name_match.group(1) not in (
                        "photo",
                        "file",
                        "image",
                    ):
                        continue
                    if data.endswith(b"\r\n"):
                        data = data[:-2]
                    type_match = re.search(
                        r"[Cc]ontent-[Tt]ype:\s*([^\r\n]+)", headers
                    )
                    content_type = (
                        type_match.group(1).strip().lower() if type_match else ""
                    )
                    return content_type, data
                raise ValueError
            except ApiError:
                raise
            except Exception:
                raise ApiError(400, "Invalid photo upload.") from None

        def body(self, max_size=4096):
            try:
                size = int(self.headers.get("Content-Length", "0"))
                if not 0 < size <= max_size:
                    raise ValueError
                data = json.loads(self.rfile.read(size))
                if not isinstance(data, dict):
                    raise ValueError
                return data
            except (ValueError, UnicodeError):
                raise ApiError(400, "Invalid request.") from None

        def owner(self, db):
            return resolve_owner(db, self.headers.get("Authorization", ""))

        def shop_key_hash(self):
            token = bearer(self.headers.get("Authorization", ""))
            if token is None or not re.fullmatch(r"[a-f0-9]{64}", token):
                raise ApiError(401, "Shop access key required.")
            return hash_key(token)

        def resolve_shop_id(self, db):
            """Shop identity from an access key OR a shop-account token."""
            token = bearer(self.headers.get("Authorization", ""))
            if token is not None and "." in token:
                user = active_token(db, token)
                if user is None:
                    raise ApiError(401, "Session expired or invalid. Please sign in again.")
                if user is None or user["shop_id"] is None:
                    raise ApiError(
                        403, "This account is not linked to a shop."
                    )
                return user["shop_id"]
            access = db.execute(
                "SELECT shop_id FROM shop_access WHERE key_hash = ?",
                (hash_key(token),),
            ).fetchone() if token else None
            if access is None:
                raise ApiError(401, "Invalid shop access key.")
            return access["shop_id"]

        def route(self, write=False, method="GET"):
            parsed = urlsplit(self.path)
            path = parsed.path.rstrip("/") or "/"
            query = {k: v[0] for k, v in parse_qs(parsed.query).items()}
            if parsed.path.startswith("/uploads/") and method == "GET":
                try:
                    self.respond_file(parsed.path[len("/uploads/"):])
                except ApiError as error:
                    self.respond(error.status, {"error": str(error)})
                return
            try:
                with closing(connect(db_path)) as db, db:
                    status, result = self.dispatch(db, path, query, write, method)
                self.respond(status, result)
            except ApiError as error:
                self.respond(error.status, {"error": str(error)})
            except Exception:
                self.respond(503, {"error": "Service unavailable. Please try again."})

        def dispatch(self, db, path, query, write, method):
            if path == "/health" and method == "GET":
                return 200, {"ok": True, "version": 2}

            if path == "/diagnostics" and method == "POST":
                if os.getenv("SCENTLY_CRASH_REPORTS") != "true":
                    raise ApiError(404, "Diagnostics is disabled.")
                self.rate_limit("diagnostics")
                data = self.body(1024)
                kind, fingerprint = data.get("type"), data.get("fingerprint")
                if (not isinstance(kind, str) or not re.fullmatch(r"[a-zA-Z0-9_]{1,80}", kind)
                        or not isinstance(fingerprint, str) or not re.fullmatch(r"[a-f0-9]{1,16}", fingerprint)):
                    raise ApiError(400, "Invalid diagnostic.")
                db.execute("""INSERT INTO crash_events VALUES (?, ?, 1, CURRENT_TIMESTAMP)
                              ON CONFLICT(fingerprint) DO UPDATE SET count=count+1, last_seen=CURRENT_TIMESTAMP""",
                           (fingerprint, kind))
                return 202, {"accepted": True}

            if path == "/catalog" and method == "GET":
                return 200, self._catalog(db, query)

            if path == "/auth/register" and method == "POST":
                self.rate_limit("auth")
                return 201, domain.register_user(db, self.body(16384))
            if path == "/auth/login" and method == "POST":
                self.rate_limit("auth")
                return 200, domain.login_user(db, self.body(16384))
            if path == "/auth/refresh" and method == "POST":
                self.rate_limit("refresh")
                return 200, rotate_session(db, self.body().get("refresh_token"))
            if path == "/auth/logout" and method == "POST":
                _, user = self.owner(db)
                if user is None:
                    raise ApiError(401, "Sign in required.")
                payload = verify_token(bearer(self.headers.get("Authorization")))
                db.execute("DELETE FROM sessions WHERE id=?", (payload["sid"],))
                return 200, {"ok": True}
            if path == "/auth/password" and method == "POST":
                self.rate_limit("password")
                _, user = self.owner(db)
                if user is None:
                    raise ApiError(401, "Sign in required.")
                data = self.body()
                return 200, domain.update_password(
                    db, user["email"], data.get("new_password"),
                    current_password=data.get("current_password"),
                )
            if path == "/auth/account" and method == "DELETE":
                self.rate_limit("auth")
                _, user = self.owner(db)
                if user is None:
                    raise ApiError(401, "Sign in required.")
                return 200, domain.delete_account(db, user, self.body().get("password"))
            match = re.fullmatch(r"/admin/(shops|catalog|requests|reviews|diagnostics)", path)
            if match and method in ("GET", "POST"):
                _, user = self.owner(db)
                if user is None or user["role"] != "admin":
                    raise ApiError(403, "Admin access required.")
                section = match.group(1)
                return 200, (admin_data(db, section) if method == "GET"
                             else admin_change(db, section, self.body()))
            match = re.fullmatch(r"/reviews/(\d+)/report", path)
            if match and method == "POST":
                self.rate_limit("report")
                owner, _ = self.owner(db)
                review_id = int(match.group(1))
                if not db.execute("SELECT 1 FROM reviews WHERE id=? AND hidden=0", (review_id,)).fetchone():
                    raise ApiError(404, "Review not found.")
                db.execute("INSERT OR IGNORE INTO review_reports VALUES (?, ?)", (review_id, owner))
                return 200, {"reported": True}

            if path == "/auth/claim" and method == "POST":
                owner_key, user = self.owner(db)
                if user is None:
                    raise ApiError(
                        401, "Sign in required to claim guest data."
                    )
                data = self.body()
                return 200, domain.claim_guest_data(
                    db, user, data.get("device_key")
                )

            if path == "/requests":
                if method == "POST":
                    self.rate_limit("sample-request")
                    owner_key, user = self.owner(db)
                    return domain.create_request(
                        db, owner_key, user["id"] if user else None, self.body()
                    )
                if method == "GET":
                    owner_key, _ = self.owner(db)
                    return 200, domain.list_requests(db, owner_key)

            match = re.fullmatch(r"/(shop/)?requests/([^/]+)/messages", path)
            if match and method in ("GET", "POST"):
                data = self.body() if method == "POST" else None
                if method == "POST":
                    self.rate_limit("message")
                if match.group(1):
                    return 200, domain.request_chat(db, match.group(2), shop_id=self.resolve_shop_id(db), data=data)
                owner, _ = self.owner(db)
                return 200, domain.request_chat(db, match.group(2), owner=owner, data=data)
            if path == "/shop/reviews" and method == "GET":
                return 200, domain.shop_review_inbox(db, self.resolve_shop_id(db))
            match = re.fullmatch(r"/shop/reviews/(\d+)/reply", path)
            if match and method == "POST":
                return 200, domain.reply_to_review(db, int(match.group(1)), self.resolve_shop_id(db), self.body())
            if path == "/loyalty" and method == "GET":
                owner, user = self.owner(db)
                if user is None:
                    raise ApiError(401, "Sign in to view loyalty progress.")
                count = db.execute("SELECT COUNT(*) FROM sample_requests WHERE owner_key=? AND status='completed'", (owner,)).fetchone()[0]
                return 200, {"completed_samples": count, "balances": domain.loyalty_balances(db, owner)}

            match = re.fullmatch(r"/requests/([^/]+)(/cancel)?", path)
            if match:
                request_id, cancel = match.group(1), match.group(2)
                owner_key, _ = self.owner(db)
                if cancel and method == "POST":
                    return 200, domain.cancel_request(db, owner_key, request_id)
                if method == "GET" and not cancel:
                    return 200, domain.get_request(db, owner_key, request_id)

            if path == "/shop/register" and method == "POST":
                self.rate_limit("shop-auth")
                return 201, domain.register_shop(db, self.body(16384))
            if path == "/shop/login" and method == "POST":
                self.rate_limit("shop-auth")
                return 200, domain.login_shop(db, self.body(16384))

            if path == "/shop/photos" and method == "POST":
                self.resolve_shop_id(db)
                content_type, data = self.parse_multipart()
                ext = IMAGE_TYPES.get(content_type)
                if ext is None:
                    raise ApiError(
                        415, "Only PNG, JPEG, WebP or GIF images are allowed."
                    )
                if not data or len(data) > MAX_UPLOAD_BYTES:
                    raise ApiError(413, "Photo is too large (max 10 MB).")
                filename = secrets.token_hex(16) + ".webp"
                uploads.mkdir(parents=True, exist_ok=True)
                resize_photo(data, uploads / filename)
                return 201, {
                    "url": f"/uploads/{filename}",
                    "filename": filename,
                    "thumbnail": f"/uploads/{filename[:-5]}-thumb.webp",
                    "size": len(data),
                }

            if path == "/shop/products":
                shop_id = self.resolve_shop_id(db)
                if method == "GET":
                    return 200, domain.list_shop_products(db, shop_id)
                if method == "POST":
                    return 201, domain.create_product(
                        db, shop_id, self.body(16384)
                    )

            match = re.fullmatch(
                r"/shop/products/([^/]+)(?:/(publish|unpublish|offers))?", path
            )
            if match:
                shop_id = self.resolve_shop_id(db)
                product_id, action = match.group(1), match.group(2)
                if action == "offers" and method == "POST":
                    return 201, domain.create_offer(
                        db, shop_id, product_id, self.body(16384)
                    )
                if action in ("publish", "unpublish") and method == "POST":
                    return 200, domain.set_product_published(
                        db, shop_id, product_id, action == "publish"
                    )
                if action is None and method == "PATCH":
                    return 200, domain.update_product(
                        db, shop_id, product_id, self.body(16384)
                    )
                if action is None and method == "DELETE":
                    domain.delete_product(db, shop_id, product_id)
                    return 200, {"deleted": product_id}

            match = re.fullmatch(r"/shop/offers/([^/]+)", path)
            if match:
                shop_id = self.resolve_shop_id(db)
                if method == "PATCH":
                    return 200, domain.update_offer(
                        db, shop_id, match.group(1), self.body(16384)
                    )
                if method == "DELETE":
                    domain.delete_offer(db, shop_id, match.group(1))
                    return 200, {"deleted": match.group(1)}

            match = re.fullmatch(r"/shop/requests/([^/]+)/review", path)
            if match and method == "POST":
                shop_id = self.resolve_shop_id(db)
                data = self.body(16384)
                data["request_id"] = match.group(1)
                return 201, domain.create_requester_review(db, shop_id, data)

            if path == "/my-reviews" and method == "GET":
                owner_key, _ = self.owner(db)
                return 200, domain.list_requester_reviews(db, owner_key)

            if path == "/shop/requests" and method in ("GET", "POST"):
                data = self.body() if method == "POST" else None
                return 200, domain.shop_requests(
                    db, self.resolve_shop_id(db), data
                )

            match = re.fullmatch(r"/perfumes/([^/]+)/reviews", path)
            if match and method == "GET":
                return 200, domain.list_reviews(db, match.group(1))

            if path == "/reviews" and method == "POST":
                owner_key, user = self.owner(db)
                return 201, domain.create_review(
                    db, owner_key, user, self.body(16384)
                )

            if path == "/wishlist":
                owner_key, user = self.owner(db)
                user_id = user["id"] if user else None
                if method == "GET":
                    return 200, domain.list_wishlist(db, owner_key)
                if method == "POST":
                    data = self.body()
                    return 201, domain.add_wishlist(
                        db, owner_key, user_id, data.get("perfume_id")
                    )
                if method == "DELETE":
                    data = self.body()
                    return 200, domain.remove_wishlist(
                        db, owner_key, data.get("perfume_id")
                    )

            raise ApiError(404, "Page not found.")

        def _catalog(self, db, query):
            try:
                max_price = (
                    int(query["max_price"]) if "max_price" in query else None
                )
                limit = int(query["limit"]) if "limit" in query else None
                if limit is not None:
                    limit = max(0, min(limit, 200))
                offset = int(query.get("offset", 0))
            except ValueError:
                raise ApiError(400, "Invalid search parameters.") from None
            items, total = catalog.query_catalog(
                db,
                q=query.get("q", ""),
                family=query.get("family", ""),
                occasion=query.get("occasion", ""),
                max_price=max_price,
                limit=limit,
                offset=offset,
            )
            searched = any(
                key in query
                for key in ("q", "family", "occasion", "max_price", "limit", "offset")
            )
            if not searched:
                return items
            return {
                "items": items,
                "total": total,
                "limit": limit if limit is not None else len(items),
                "offset": offset,
            }

        def do_OPTIONS(self):
            self.respond(204)

        def do_GET(self):
            self.route(method="GET")

        def do_POST(self):
            self.route(write=True, method="POST")

        def do_DELETE(self):
            self.route(write=True, method="DELETE")

        def do_PATCH(self):
            self.route(write=True, method="PATCH")

        def do_PUT(self):
            self.route(write=True, method="PUT")

    return Handler
