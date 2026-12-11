"""SQLite catalog and sample request API. Run behind HTTPS outside development."""

import argparse
import hashlib
import json
import os
import re
import secrets
import sqlite3
from contextlib import closing
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

SCHEMA = """
CREATE TABLE IF NOT EXISTS perfumes (
    id TEXT PRIMARY KEY,
    payload TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS sample_requests (
    id TEXT PRIMARY KEY,
    owner TEXT NOT NULL,
    nonce TEXT NOT NULL,
    perfume TEXT NOT NULL,
    shop TEXT NOT NULL,
    size TEXT NOT NULL,
    price INTEGER NOT NULL,
    contact TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT 'pending'
        CHECK (status IN ('pending','confirmed','declined','cancelled')),
    created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    UNIQUE(owner, nonce)
);
CREATE TABLE IF NOT EXISTS shop_access (
    shop TEXT PRIMARY KEY,
    key_hash TEXT NOT NULL UNIQUE
);
"""
PUBLIC_REQUEST = "id, perfume, shop, size, price, status, created_at"


def connect(path):
    db = sqlite3.connect(path)
    db.row_factory = sqlite3.Row
    return db


def import_catalog(db, path):
    items = json.loads(Path(path).read_text(encoding="utf-8"))
    if not isinstance(items, list):
        raise ValueError("Expected an array of perfumes")
    ids = set()
    for p in items:
        for field in ("id", "name", "brand", "family", "occasion"):
            if not isinstance(p.get(field), str) or not p[field].strip():
                raise ValueError(f"Missing or invalid perfume field: {field}")
        if p["id"] in ids:
            raise ValueError(f"Duplicate perfume: {p['id']}")
        ids.add(p["id"])
        offer_ids = set()
        for offer in p.get("offers", []):
            for field in ("id", "shop", "size"):
                if not isinstance(offer.get(field), str) or not offer[field].strip():
                    raise ValueError(f"Missing or invalid offer field: {field}")
            if offer["id"] in offer_ids or type(offer.get("price")) is not int or offer["price"] <= 0:
                raise ValueError(f"Duplicate offer or invalid price: {offer['id']}")
            offer_ids.add(offer["id"])
    with db:
        db.execute("DELETE FROM perfumes")
        db.executemany("INSERT INTO perfumes VALUES (?, ?)", [
            (p["id"], json.dumps(p, ensure_ascii=False)) for p in items
        ])


class ApiError(Exception):
    def __init__(self, status, message):
        self.status = status
        super().__init__(message)


def handler(db_path, origin):
    class Handler(BaseHTTPRequestHandler):
        def respond(self, status, data=None):
            self.send_response(status)
            if origin == "*" or self.headers.get("Origin") == origin:
                self.send_header("Access-Control-Allow-Origin", origin)
                self.send_header("Vary", "Origin")
            self.send_header("Access-Control-Allow-Headers", "Authorization, Content-Type")
            self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
            self.send_header("Cache-Control", "no-store")
            body = json.dumps(data, ensure_ascii=False).encode() if data is not None else b""
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            if body:
                self.wfile.write(body)

        def token_hash(self, label):
            value = self.headers.get("Authorization", "")
            if not re.fullmatch(r"Bearer [a-f0-9]{64}", value):
                raise ApiError(401, f"{label} key required.")
            return hashlib.sha256(value[7:].encode()).hexdigest()

        def body(self):
            try:
                size = int(self.headers.get("Content-Length", "0"))
                if not 0 < size <= 4096:
                    raise ValueError
                data = json.loads(self.rfile.read(size))
                if not isinstance(data, dict):
                    raise ValueError
                return data
            except (ValueError, UnicodeError):
                raise ApiError(400, "Invalid request.") from None

        def run_route(self, write=False):
            try:
                with closing(connect(db_path)) as db, db:
                    if self.path == "/catalog" and not write:
                        items = []
                        for row in db.execute("SELECT payload FROM perfumes ORDER BY rowid"):
                            p = json.loads(row["payload"])
                            if p.get("published") is False:
                                continue
                            p["offers"] = [o for o in p.get("offers", []) if o.get("published") is not False]
                            items.append(p)
                        status, result = 200, items
                    elif self.path == "/requests":
                        owner = self.token_hash("Device")
                        if write:
                            status, result = self.create_request(db, owner)
                        else:
                            rows = db.execute(
                                f"SELECT {PUBLIC_REQUEST} FROM sample_requests WHERE owner = ? ORDER BY rowid DESC",
                                (owner,),
                            )
                            status, result = 200, [dict(row) for row in rows]
                    elif self.path == "/shop/requests":
                        data = self.body() if write else None
                        status, result = 200, self.shop_requests(db, data)
                    else:
                        raise ApiError(404, "Page not found.")
                self.respond(status, result)
            except ApiError as error:
                self.respond(error.status, {"error": str(error)})
            except sqlite3.Error:
                self.respond(503, {"error": "Service unavailable. Please try again."})

        def shop_requests(self, db, data):
            key_hash = self.token_hash("Shop access")
            if data is not None:
                db.execute("BEGIN IMMEDIATE")
            access = db.execute(
                "SELECT shop FROM shop_access WHERE key_hash = ?", (key_hash,)
            ).fetchone()
            if access is None:
                raise ApiError(401, "Invalid shop access key.")
            shop = access["shop"]
            if data is not None:
                request_id, status = data.get("id"), data.get("status")
                if not isinstance(request_id, str) or status not in ("confirmed", "declined"):
                    raise ApiError(400, "Choose Confirm or Decline.")
                updated = db.execute(
                    """UPDATE sample_requests SET status = ?
                       WHERE id = ? AND shop = ? AND status = 'pending'""",
                    (status, request_id, shop),
                )
                if not updated.rowcount:
                    raise ApiError(409, "Request is no longer pending or unavailable to this shop.")
            rows = db.execute(
                f"""SELECT {PUBLIC_REQUEST}, contact FROM sample_requests
                    WHERE shop = ? ORDER BY (status != 'pending'), rowid DESC""",
                (shop,),
            )
            return {"shop": shop, "requests": [dict(row) for row in rows]}

        def create_request(self, db, owner):
            data = self.body()
            perfume, offer, nonce, contact = (
                data.get(field) for field in ("perfume", "offer", "nonce", "contact")
            )
            if not all(isinstance(v, str) for v in (perfume, offer, nonce, contact)):
                raise ApiError(400, "Missing request details.")
            contact = contact.strip()
            if not 3 <= len(contact) <= 160 or not re.fullmatch(r"[a-f0-9]{32}", nonce):
                raise ApiError(400, "Enter a valid email or phone number.")
            # Serialize catalog checks and request creation with catalog imports.
            db.execute("BEGIN IMMEDIATE")
            row = db.execute(
                f"SELECT {PUBLIC_REQUEST} FROM sample_requests WHERE owner = ? AND nonce = ?",
                (owner, nonce),
            ).fetchone()
            if row:
                return 200, dict(row)
            record = db.execute("SELECT payload FROM perfumes WHERE id = ?", (perfume,)).fetchone()
            p = json.loads(record["payload"]) if record else {}
            match = next((o for o in p.get("offers", []) if o["id"] == offer), None)
            if p.get("published") is False or not match or not match.get("available") or match.get("published") is False:
                raise ApiError(409, "This sample is no longer available.")
            if data.get("price") != match["price"]:
                raise ApiError(409, "The price changed. Refresh the catalog and try again.")
            request_id = secrets.token_hex(8)
            db.execute(
                """INSERT INTO sample_requests (id, owner, nonce, perfume, shop, size, price, contact)
                   VALUES (?, ?, ?, ?, ?, ?, ?, ?)""",
                (request_id, owner, nonce, p["name"], match["shop"], match["size"], match["price"], contact),
            )
            row = db.execute(f"SELECT {PUBLIC_REQUEST} FROM sample_requests WHERE id = ?", (request_id,)).fetchone()
            return 201, dict(row)

        def do_OPTIONS(self):
            self.respond(204)

        def do_GET(self):
            self.run_route()

        def do_POST(self):
            self.run_route(write=True)

    return Handler


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser()
    parser.add_argument("--db", default="backend/scently.sqlite3")
    commands = parser.add_subparsers(dest="command", required=True)
    serve = commands.add_parser("serve")
    serve.add_argument("--host", default="127.0.0.1")
    serve.add_argument("--port", type=int, default=8787)
    serve.add_argument("--origin", default="http://localhost:8080")
    load = commands.add_parser("import")
    load.add_argument("catalog")
    commands.add_parser("requests")
    update = commands.add_parser("status")
    update.add_argument("id")
    update.add_argument("value", choices=("confirmed", "declined", "cancelled"))
    shop_key = commands.add_parser("shop-key", help="Create or replace a shop access key")
    shop_key.add_argument("shop")
    args = parser.parse_args()
    with closing(connect(args.db)) as db, db:
        db.executescript(SCHEMA)
        if args.command == "import":
            import_catalog(db, args.catalog)
        elif args.command == "requests":
            for row in db.execute(f"SELECT {PUBLIC_REQUEST}, contact FROM sample_requests ORDER BY rowid DESC"):
                print(json.dumps(dict(row), ensure_ascii=False))
        elif args.command == "shop-key":
            shop = args.shop.strip()
            if not shop:
                parser.error("Enter the shop name used in the catalog.")
            key = secrets.token_hex(32)
            db.execute(
                """INSERT INTO shop_access VALUES (?, ?)
                   ON CONFLICT(shop) DO UPDATE SET key_hash = excluded.key_hash""",
                (shop, hashlib.sha256(key.encode()).hexdigest()),
            )
        elif args.command == "status":
            result = db.execute(
                """UPDATE sample_requests SET status = ? WHERE id = ?
                   AND (status = 'pending' OR (status = 'confirmed' AND ? = 'cancelled'))""",
                (args.value, args.id, args.value),
            )
            if not result.rowcount:
                parser.error("Request ID not found or transition unavailable.")
    if args.command == "shop-key":
        print(key)
    if args.command == "serve":
        with ThreadingHTTPServer((args.host, args.port), handler(args.db, args.origin)) as server:
            print(f"Scently API at http://{args.host}:{args.port}", flush=True)
            server.serve_forever()


if __name__ == "__main__":
    main()
