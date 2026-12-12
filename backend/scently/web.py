"""HTTP layer: routing + JSON/CORS plumbing. Business rules live in
domain.py; persistence in db.py/catalog.py."""

import json
import re
from contextlib import closing
from http.server import BaseHTTPRequestHandler
from urllib.parse import parse_qs, urlsplit

from . import catalog, domain
from .db import connect
from .errors import ApiError
from .security import bearer, hash_key, resolve_owner, verify_token


def make_handler(db_path, origin):
    class Handler(BaseHTTPRequestHandler):
        def respond(self, status, data=None):
            self.send_response(status)
            if origin == "*" or self.headers.get("Origin") == origin:
                self.send_header("Access-Control-Allow-Origin", origin)
                self.send_header("Vary", "Origin")
            self.send_header("Access-Control-Allow-Headers", "Authorization, Content-Type")
            self.send_header("Access-Control-Allow-Methods", "GET, POST, DELETE, OPTIONS")
            self.send_header("Cache-Control", "no-store")
            body = json.dumps(data, ensure_ascii=False).encode() if data is not None else b""
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            if body:
                self.wfile.write(body)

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
                payload = verify_token(token)
                if payload is None:
                    raise ApiError(
                        401, "Session expired or invalid. Please sign in again."
                    )
                user = db.execute(
                    "SELECT * FROM users WHERE id = ?", (payload["sub"],)
                ).fetchone()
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

            if path == "/catalog" and method == "GET":
                return 200, self._catalog(db, query)

            if path == "/auth/register" and method == "POST":
                return 201, domain.register_user(db, self.body(16384))
            if path == "/auth/login" and method == "POST":
                return 200, domain.login_user(db, self.body(16384))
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
                    owner_key, user = self.owner(db)
                    return domain.create_request(
                        db, owner_key, user["id"] if user else None, self.body()
                    )
                if method == "GET":
                    owner_key, _ = self.owner(db)
                    return 200, domain.list_requests(db, owner_key)

            match = re.fullmatch(r"/requests/([^/]+)(/cancel)?", path)
            if match:
                request_id, cancel = match.group(1), match.group(2)
                owner_key, _ = self.owner(db)
                if cancel and method == "POST":
                    return 200, domain.cancel_request(db, owner_key, request_id)
                if method == "GET" and not cancel:
                    return 200, domain.get_request(db, owner_key, request_id)

            if path == "/shop/register" and method == "POST":
                return 201, domain.register_shop(db, self.body(16384))
            if path == "/shop/login" and method == "POST":
                return 200, domain.login_shop(db, self.body(16384))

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

    return Handler
