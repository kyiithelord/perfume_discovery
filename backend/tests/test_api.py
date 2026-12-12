"""End-to-end API tests against a temp SQLite DB + ephemeral server.

Run from the repo root:
    python3 -m unittest discover -s backend/tests -t backend -v
"""

import hashlib
import http.client
import json
import os
import tempfile
import threading
import unittest
from contextlib import closing
from http.server import ThreadingHTTPServer
from pathlib import Path

os.environ["SCENTLY_SECRET"] = "test-secret-for-unit-tests"

from scently import catalog, domain  # noqa: E402
from scently.db import connect, init_db  # noqa: E402
from scently.security import hash_key  # noqa: E402
from scently.web import make_handler  # noqa: E402

BACKEND = Path(__file__).resolve().parent.parent
DEVICE_A = "a" * 64
DEVICE_B = "b" * 64
DEVICE_C = "c" * 64
SHOP_KEY = "d" * 64


def device_headers(key=DEVICE_A):
    return {"Authorization": f"Bearer {key}"}


def shop_headers():
    return {"Authorization": f"Bearer {SHOP_KEY}"}


class ApiTestCase(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.db_path = str(Path(cls.tmp.name) / "test.sqlite3")
        with closing(connect(cls.db_path)) as db, db:
            init_db(db)
            catalog.import_catalog(db, BACKEND / "demo_catalog.json")
            cls.shop_key_created = domain.create_shop_key(db, "Demo Sample Shop")
        # The shop key used by tests is the one created above; keep a
        # reference through the module-level helper below.
        cls.shop_key = cls.shop_key_created
        cls.server = ThreadingHTTPServer(
            ("127.0.0.1", 0), make_handler(cls.db_path, "*")
        )
        cls.port = cls.server.server_address[1]
        cls.thread = threading.Thread(target=cls.server.serve_forever, daemon=True)
        cls.thread.start()

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()
        cls.tmp.cleanup()

    def req(self, method, path, body=None, headers=None):
        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=10)
        payload = json.dumps(body) if body is not None else None
        hdrs = dict(headers or {})
        if payload is not None:
            hdrs["Content-Type"] = "application/json"
        conn.request(method, path, body=payload, headers=hdrs)
        resp = conn.getresponse()
        raw = resp.read().decode()
        conn.close()
        return resp.status, (json.loads(raw) if raw else None)

    def shop(self, method="GET", body=None):
        return self.req(
            method,
            "/shop/requests",
            body,
            {"Authorization": f"Bearer {self.shop_key}"},
        )

    def create_request(self, device=DEVICE_A, nonce="e" * 32):
        status, body = self.req(
            "POST",
            "/requests",
            {
                "perfume": "pear",
                "offer": "demo-pear-2ml",
                "nonce": nonce,
                "contact": "a@example.com",
                "price": 12000,
            },
            device_headers(device),
        )
        self.assertEqual(status, 201, body)
        return body

    def complete_request(self, device=DEVICE_A, nonce="e" * 32):
        created = self.create_request(device, nonce)
        status, body = self.shop(
            "POST", {"id": created["id"], "status": "confirmed"}
        )
        self.assertEqual(status, 200, body)
        status, body = self.shop(
            "POST", {"id": created["id"], "status": "completed"}
        )
        self.assertEqual(status, 200, body)
        return created["id"]

    # -- catalog -------------------------------------------------------
    def test_health_and_bare_catalog(self):
        status, body = self.req("GET", "/health")
        self.assertEqual(status, 200)
        self.assertTrue(body["ok"])
        status, body = self.req("GET", "/catalog")
        self.assertEqual(status, 200)
        self.assertIsInstance(body, list)
        self.assertEqual(len(body), 6)
        pear = next(p for p in body if p["id"] == "pear")
        self.assertEqual(pear["offers"][0]["shop"], "Demo Sample Shop")
        self.assertEqual(pear["offers"][0]["price"], 12000)
        self.assertTrue(pear["offers"][0]["available"])

    def test_catalog_search_envelope(self):
        status, body = self.req("GET", "/catalog?family=Floral")
        self.assertEqual(status, 200)
        self.assertEqual(body["total"], 2)
        status, body = self.req("GET", "/catalog?q=pear&max_price=20000")
        self.assertEqual(body["total"], 1)
        status, body = self.req("GET", "/catalog?max_price=10000")
        self.assertEqual(body["total"], 0)
        self.assertEqual(body["items"], [])

    # -- auth ----------------------------------------------------------
    def test_register_login_and_errors(self):
        status, body = self.req(
            "POST", "/auth/register",
            {"email": "not-an-email", "name": "X", "password": "password123"},
        )
        self.assertEqual(status, 400)
        status, body = self.req(
            "POST", "/auth/register",
            {"email": "weak@example.com", "name": "Weak", "password": "short"},
        )
        self.assertEqual(status, 400)
        status, body = self.req(
            "POST", "/auth/register",
            {"email": "Aina@Example.com", "name": "Aina", "password": "password123"},
        )
        self.assertEqual(status, 201, body)
        self.assertIn(".", body["token"])
        self.assertEqual(body["user"]["name"], "Aina")
        status, body = self.req(
            "POST", "/auth/register",
            {"email": "aina@example.com", "name": "Copy", "password": "password123"},
        )
        self.assertEqual(status, 409)
        status, body = self.req(
            "POST", "/auth/login",
            {"email": "aina@example.com", "password": "wrong-password"},
        )
        self.assertEqual(status, 401)
        status, body = self.req(
            "POST", "/auth/login",
            {"email": "aina@example.com", "password": "password123"},
        )
        self.assertEqual(status, 200, body)
        self.assertEqual(body["user"]["email"], "aina@example.com")

    # -- sample request lifecycle --------------------------------------
    def test_request_lifecycle_device_and_shop(self):
        created = self.create_request(nonce="1" * 32)
        self.assertEqual(created["status"], "pending")
        self.assertEqual(created["perfume"], "English Pear & Freesia")
        # Idempotent replay with the same nonce.
        status, body = self.req(
            "POST", "/requests",
            {
                "perfume": "pear", "offer": "demo-pear-2ml",
                "nonce": "1" * 32, "contact": "a@example.com", "price": 12000,
            },
            device_headers(),
        )
        self.assertEqual(status, 200)
        self.assertEqual(body["id"], created["id"])
        # Owner isolation.
        status, body = self.req("GET", "/requests", headers=device_headers(DEVICE_B))
        self.assertNotIn(created["id"], [r["id"] for r in body])
        # Shop sees it with contact, confirms, completes.
        status, body = self.shop()
        self.assertEqual(status, 200, body)
        mine = [r for r in body["requests"] if r["id"] == created["id"]]
        self.assertEqual(len(mine), 1)
        self.assertEqual(mine[0]["contact"], "a@example.com")
        status, _ = self.shop("POST", {"id": created["id"], "status": "completed"})
        self.assertEqual(status, 409)  # must confirm first
        status, body = self.shop("POST", {"id": created["id"], "status": "confirmed"})
        self.assertEqual(status, 200, body)
        status, body = self.shop("POST", {"id": created["id"], "status": "completed"})
        self.assertEqual(status, 200, body)
        status, _ = self.shop("POST", {"id": created["id"], "status": "confirmed"})
        self.assertEqual(status, 409)  # terminal

    def test_customer_cancel_and_history(self):
        created = self.create_request(DEVICE_B, "2" * 32)
        status, body = self.req(
            "POST", f"/requests/{created['id']}/cancel", {},
            device_headers(DEVICE_B),
        )
        self.assertEqual(status, 200, body)
        self.assertEqual(body["status"], "cancelled")
        status, _ = self.req(
            "POST", f"/requests/{created['id']}/cancel", {},
            device_headers(DEVICE_B),
        )
        self.assertEqual(status, 409)
        created2 = self.create_request(DEVICE_B, "3" * 32)
        self.shop("POST", {"id": created2["id"], "status": "confirmed"})
        status, detail = self.req(
            "GET", f"/requests/{created2['id']}", headers=device_headers(DEVICE_B)
        )
        self.assertEqual(status, 200, detail)
        self.assertEqual(
            [h["to_status"] for h in detail["history"]],
            ["pending", "confirmed"],
        )

    def test_user_request_is_separate_from_device(self):
        status, body = self.req(
            "POST", "/auth/register",
            {"email": "buyer@example.com", "name": "Buyer", "password": "password123"},
        )
        self.assertEqual(status, 201, body)
        headers = {"Authorization": f"Bearer {body['token']}"}
        status, created = self.req(
            "POST", "/requests",
            {
                "perfume": "pear", "offer": "demo-pear-2ml",
                "nonce": "4" * 32, "contact": "buyer@example.com",
                "price": 12000,
            },
            headers,
        )
        self.assertEqual(status, 201, created)
        status, mine = self.req("GET", "/requests", headers=headers)
        self.assertIn(created["id"], [r["id"] for r in mine])
        status, device_list = self.req(
            "GET", "/requests", headers=device_headers(DEVICE_C)
        )
        self.assertNotIn(created["id"], [r["id"] for r in device_list])

    def test_claim_guest_data_on_login(self):
        # Guest creates a request + wishlist entry as DEVICE_C.
        created = self.create_request(DEVICE_C, "7" * 32)
        status, _ = self.req(
            "POST", "/wishlist", {"perfume_id": "fig"}, device_headers(DEVICE_C)
        )
        self.assertEqual(status, 201)
        # Register, then claim the guest device's data into the account.
        status, body = self.req(
            "POST", "/auth/register",
            {"email": "claimer@example.com", "name": "Claimer", "password": "password123"},
        )
        self.assertEqual(status, 201, body)
        headers = {"Authorization": f"Bearer {body['token']}"}
        status, claimed = self.req(
            "POST", "/auth/claim", {"device_key": DEVICE_C}, headers
        )
        self.assertEqual(status, 200, claimed)
        self.assertGreaterEqual(claimed["moved_requests"], 1)
        status, mine = self.req("GET", "/requests", headers=headers)
        self.assertIn(created["id"], [r["id"] for r in mine])
        status, guest = self.req(
            "GET", "/requests", headers=device_headers(DEVICE_C)
        )
        self.assertNotIn(created["id"], [r["id"] for r in guest])
        status, wish = self.req("GET", "/wishlist", headers=headers)
        self.assertIn("fig", [w["perfume_id"] for w in wish])

    def test_shop_register_login_and_key(self):
        # Register a brand-new shop from the "UI" (API) — key shown once.
        status, body = self.req(
            "POST", "/shop/register",
            {
                "shop_name": "UI Test Shop",
                "name": "UI Owner",
                "email": "ui-shop@example.com",
                "password": "password123",
            },
        )
        self.assertEqual(status, 201, body)
        self.assertRegex(body["access_key"], r"^[a-f0-9]{64}$")
        self.assertEqual(body["shop"]["name"], "UI Test Shop")
        # Duplicate shop name / email rejected.
        status, _ = self.req(
            "POST", "/shop/register",
            {
                "shop_name": "UI Test Shop",
                "name": "Other",
                "email": "other@example.com",
                "password": "password123",
            },
        )
        self.assertEqual(status, 409)
        # The access key works on the shop endpoints.
        status, listing = self.req(
            "GET", "/shop/requests",
            headers={"Authorization": f"Bearer {body['access_key']}"},
        )
        self.assertEqual(status, 200, listing)
        self.assertEqual(listing["shop"], "UI Test Shop")
        # Account login works too (token carries the shop link).
        status, login = self.req(
            "POST", "/shop/login",
            {"email": "ui-shop@example.com", "password": "password123"},
        )
        self.assertEqual(status, 200, login)
        status, listing = self.req(
            "GET", "/shop/requests",
            headers={"Authorization": f"Bearer {login['token']}"},
        )
        self.assertEqual(status, 200, listing)
        # A normal customer account cannot use shop endpoints.
        status, cust = self.req(
            "POST", "/auth/register",
            {"email": "cust2@example.com", "name": "Cust", "password": "password123"},
        )
        self.assertEqual(status, 201, cust)
        status, _ = self.req(
            "GET", "/shop/requests",
            headers={"Authorization": f"Bearer {cust['token']}"},
        )
        self.assertEqual(status, 403)

    def test_no_auth_rejected(self):
        status, _ = self.req("GET", "/requests")
        self.assertEqual(status, 401)
        status, _ = self.req("GET", "/requests", headers={"Authorization": "Bearer nope"})
        self.assertEqual(status, 401)

    # -- reviews ---------------------------------------------------------
    def test_review_requires_completed_request(self):
        status, body = self.req(
            "POST", "/reviews",
            {"perfume_id": "pear", "rating": 5, "body": "Lovely"},
            device_headers("f" * 64),
        )
        self.assertEqual(status, 403, body)
        # Complete one for DEVICE_C via a fresh nonce.
        self.complete_request(DEVICE_C, "6" * 32)
        status, body = self.req(
            "POST", "/reviews",
            {"perfume_id": "pear", "rating": 5, "body": "Lovely"},
            device_headers(DEVICE_C),
        )
        self.assertEqual(status, 201, body)
        # Re-posting updates the same review.
        status, body = self.req(
            "POST", "/reviews",
            {"perfume_id": "pear", "rating": 4, "body": "Good"},
            device_headers(DEVICE_C),
        )
        self.assertEqual(status, 201, body)
        status, listing = self.req("GET", "/perfumes/pear/reviews")
        self.assertEqual(status, 200, listing)
        self.assertEqual(listing["average"], 4.0)
        pear_reviews = [r for r in listing["reviews"] if r["body"] == "Good"]
        self.assertEqual(len(pear_reviews), 1)

    # -- wishlist --------------------------------------------------------
    def test_wishlist_sync(self):
        status, _ = self.req(
            "POST", "/wishlist", {"perfume_id": "pear"}, device_headers(DEVICE_B)
        )
        self.assertEqual(status, 201)
        status, body = self.req("GET", "/wishlist", headers=device_headers(DEVICE_B))
        self.assertEqual([w["perfume_id"] for w in body], ["pear"])
        status, _ = self.req(
            "DELETE", "/wishlist", {"perfume_id": "pear"}, device_headers(DEVICE_B)
        )
        self.assertEqual(status, 200)
        status, body = self.req("GET", "/wishlist", headers=device_headers(DEVICE_B))
        self.assertEqual(body, [])

    def test_unknown_perfume_wishlist_404(self):
        status, _ = self.req(
            "POST", "/wishlist", {"perfume_id": "nope"}, device_headers(DEVICE_B)
        )
        self.assertEqual(status, 404)


LEGACY_SCHEMA = """
CREATE TABLE perfumes (id TEXT PRIMARY KEY, payload TEXT NOT NULL);
CREATE TABLE sample_requests (
    id TEXT PRIMARY KEY, owner TEXT NOT NULL, nonce TEXT NOT NULL,
    perfume TEXT NOT NULL, shop TEXT NOT NULL, size TEXT NOT NULL,
    price INTEGER NOT NULL, contact TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT 'pending'
        CHECK (status IN ('pending','confirmed','declined','cancelled')),
    created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    UNIQUE(owner, nonce)
);
CREATE TABLE shop_access (shop TEXT PRIMARY KEY, key_hash TEXT NOT NULL UNIQUE);
"""


class LegacyMigrationTest(unittest.TestCase):
    def test_v1_database_migrates(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = str(Path(tmp) / "legacy.sqlite3")
            items = json.loads((BACKEND / "demo_catalog.json").read_text())
            device_key = "z" * 64
            owner_hash = hashlib.sha256(device_key.encode()).hexdigest()
            shop_key = "ab" * 32
            with closing(connect(path)) as db, db:
                db.executescript(LEGACY_SCHEMA)
                db.execute(
                    "INSERT INTO perfumes VALUES (?, ?)",
                    (items[0]["id"], json.dumps(items[0])),
                )
                db.execute(
                    """INSERT INTO sample_requests
                       (id, owner, nonce, perfume, shop, size, price, contact, status)
                       VALUES ('oldreq1', ?, ?, ?, ?, ?, ?, ?, 'confirmed')""",
                    (
                        owner_hash, "f" * 32, "English Pear & Freesia",
                        "Demo Sample Shop", "2 ml", 12000, "old@example.com",
                    ),
                )
                db.execute(
                    "INSERT INTO shop_access VALUES (?, ?)",
                    ("Demo Sample Shop", hash_key(shop_key)),
                )
                db.commit()
                init_db(db)
                assembled, total = catalog.query_catalog(db)
                self.assertEqual(total, 1)
                self.assertEqual(
                    assembled[0]["offers"][0]["shop"], "Demo Sample Shop"
                )
                requests = domain.list_requests(db, "device:" + owner_hash)
                self.assertEqual(len(requests), 1)
                self.assertEqual(requests[0]["id"], "oldreq1")
                self.assertEqual(requests[0]["status"], "confirmed")
                self.assertEqual(requests[0]["perfume_id"], "pear")
                shop_id = db.execute(
                    "SELECT shop_id FROM shop_access WHERE key_hash = ?",
                    (hash_key(shop_key),),
                ).fetchone()[0]
                shop_view = domain.shop_requests(db, shop_id, None)
                self.assertEqual(shop_view["shop"], "Demo Sample Shop")
                self.assertEqual(len(shop_view["requests"]), 1)


if __name__ == "__main__":
    unittest.main()
