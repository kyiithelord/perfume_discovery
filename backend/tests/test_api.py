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
from io import BytesIO

from PIL import Image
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
        os.environ["SCENTLY_UPLOAD_DIR"] = str(Path(cls.tmp.name) / "uploads")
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

    def test_shop_product_upload_publish_and_requester_review(self):
        device = "9" * 64
        device_h = {"Authorization": f"Bearer {device}"}
        status, reg = self.req(
            "POST", "/shop/register",
            {
                "shop_name": "Upload Shop",
                "name": "Owner",
                "email": "upload@example.com",
                "password": "password123",
            },
        )
        self.assertEqual(status, 201, reg)
        shop_h = {"Authorization": f"Bearer {reg['token']}"}
        # Create a draft product from the shop UI flow.
        status, prod = self.req(
            "POST", "/shop/products",
            {
                "brand": "TEST BRAND",
                "name": "Upload Pear",
                "family": "Floral",
                "occasion": "Everyday",
                "description": "A test scent.",
                "notes": ["Pear"],
                "images": ["assets/images/perfume-test-1.png"],
            },
            shop_h,
        )
        self.assertEqual(status, 201, prod)
        pid = prod["id"]
        self.assertFalse(prod["published"])
        # Draft is hidden from the public catalog and cannot be wishlisted.
        status, listing = self.req("GET", "/catalog")
        self.assertNotIn(pid, [p["id"] for p in listing])
        status, _ = self.req(
            "POST", "/wishlist", {"perfume_id": pid}, device_h
        )
        self.assertEqual(status, 404)
        # A new shop cannot publish until an admin approves it.
        status, _ = self.req("POST", f"/shop/products/{pid}/publish", {}, shop_h)
        self.assertEqual(status, 403)
        status, admin = self.req("POST", "/auth/register",
                                 {"email": "catalog-admin@example.com", "password": "test-password", "name": "Admin"})
        self.assertEqual(status, 201, admin)
        with closing(connect(self.db_path)) as db, db:
            db.execute("UPDATE users SET role='admin' WHERE id=?", (admin["user"]["id"],))
        admin_h = {"Authorization": f"Bearer {admin['token']}"}
        status, _ = self.req("POST", "/admin/shops", {"id": reg["shop"]["id"], "enabled": True}, admin_h)
        self.assertEqual(status, 200)
        status, _ = self.req("POST", f"/shop/products/{pid}/publish", {}, shop_h)
        self.assertEqual(status, 400)
        # Add an offer, then publish.
        status, prod = self.req(
            "POST", f"/shop/products/{pid}/offers",
            {
                "size": "2 ml",
                "price": 15000,
                "channel": "Messenger",
                "contact": "https://m.me/upload",
                "available": True,
            },
            shop_h,
        )
        self.assertEqual(status, 201, prod)
        offer_id = prod["offers"][0]["id"]
        self.assertEqual(prod["offers"][0]["shop"], "Upload Shop")
        status, prod = self.req(
            "POST", f"/shop/products/{pid}/publish", {}, shop_h
        )
        self.assertEqual(status, 200, prod)
        self.assertTrue(prod["published"])
        status, listing = self.req("GET", f"/catalog?q=Upload")
        self.assertEqual(listing["total"], 1)
        # Customer requests the new product, shop confirms + completes.
        status, created = self.req(
            "POST", "/requests",
            {
                "perfume": pid,
                "offer": offer_id,
                "nonce": "8" * 32,
                "contact": "cust@example.com",
                "price": 15000,
            },
            device_h,
        )
        self.assertEqual(status, 201, created)
        rid = created["id"]
        status, _ = self.req(
            "POST", "/shop/requests",
            {"id": rid, "status": "confirmed"},
            shop_h,
        )
        self.assertEqual(status, 200)
        status, _ = self.req(
            "POST", f"/shop/requests/{rid}/review",
            {"rating": 5, "body": "Early!"},
            shop_h,
        )
        self.assertEqual(status, 409)  # not completed yet
        status, _ = self.req(
            "POST", "/shop/requests",
            {"id": rid, "status": "completed"},
            shop_h,
        )
        self.assertEqual(status, 200)
        # Shop reviews the requester; customer sees it in request detail.
        status, review = self.req(
            "POST", f"/shop/requests/{rid}/review",
            {"rating": 5, "body": "Great customer"},
            shop_h,
        )
        self.assertEqual(status, 201, review)
        self.assertEqual(review["author_name"], "Upload Shop")
        status, detail = self.req("GET", f"/requests/{rid}", headers=device_h)
        self.assertEqual(status, 200, detail)
        self.assertEqual(detail["requester_review"]["rating"], 5)
        # Customer can now review the perfume.
        status, _ = self.req(
            "POST", "/reviews",
            {"perfume_id": pid, "rating": 5, "body": "Nice"},
            device_h,
        )
        self.assertEqual(status, 201)
        # Edit offer price, then unpublish hides it again.
        status, prod = self.req(
            "PATCH", f"/shop/offers/{offer_id}", {"price": 17000}, shop_h
        )
        self.assertEqual(status, 200, prod)
        self.assertEqual(prod["offers"][0]["price"], 17000)
        status, prod = self.req(
            "POST", f"/shop/products/{pid}/unpublish", {}, shop_h
        )
        self.assertEqual(status, 200, prod)
        self.assertFalse(prod["published"])
        status, listing = self.req("GET", "/catalog")
        self.assertNotIn(pid, [p["id"] for p in listing])
        # Other shops/customers cannot manage this product.
        status, _ = self.req(
            "PATCH", f"/shop/products/{pid}", {"name": "Hijacked"},
            {"Authorization": f"Bearer {self.shop_key}"},
        )
        self.assertEqual(status, 404)


    def test_shop_photo_upload_and_serve(self):
        status, reg = self.req(
            "POST", "/shop/register",
            {
                "shop_name": "Photo Shop",
                "name": "Photo Owner",
                "email": "photo-shop@example.com",
                "password": "password123",
            },
        )
        self.assertEqual(status, 201, reg)
        headers = {"Authorization": f"Bearer {reg['token']}"}

        def upload(data, content_type="image/png", hdrs=None):
            boundary = "----ScentlyTestBoundary1234"
            body = (
                f"--{boundary}\r\n"
                'Content-Disposition: form-data; name="photo"; filename="x.png"\r\n'
                f"Content-Type: {content_type}\r\n\r\n"
            ).encode() + data + f"\r\n--{boundary}--\r\n".encode()
            conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=10)
            conn.request(
                "POST", "/shop/photos", body=body,
                headers={
                    "Content-Type": f"multipart/form-data; boundary={boundary}",
                    **(hdrs if hdrs is not None else headers),
                },
            )
            resp = conn.getresponse()
            raw = resp.read().decode(errors="ignore")
            conn.close()
            return resp.status, (json.loads(raw) if raw else None)

        output = BytesIO()
        Image.new("RGB", (1500, 750), "white").save(output, "PNG")
        png = output.getvalue()
        status, body = upload(png)
        self.assertEqual(status, 201, body)
        self.assertRegex(body["url"], r"^/uploads/[a-f0-9]{32}\.webp$")
        for image_url, expected_size in ((body["url"], (1280, 640)), (body["thumbnail"], (320, 160))):
            conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=10)
            conn.request("GET", image_url)
            resp = conn.getresponse()
            fetched = resp.read()
            conn.close()
            self.assertEqual(resp.status, 200)
            with Image.open(BytesIO(fetched)) as image:
                self.assertEqual(image.size, expected_size)
        # Wrong type rejected, unauthenticated rejected.
        status, _ = upload(b"hello", content_type="text/plain")
        self.assertEqual(status, 415)
        status, _ = upload(png, hdrs={})
        self.assertEqual(status, 401)
        # Traversal / unknown files are 404.
        status, _ = self.req("GET", "/uploads/../server.py")
        self.assertEqual(status, 404)

    def test_rotating_session_and_account_deletion(self):
        credentials = {"email": "remove-me@example.com", "name": "Remove me", "password": "test-password"}
        status, session = self.req("POST", "/auth/register", credentials)
        self.assertEqual(status, 201, session)
        old_headers = {"Authorization": f"Bearer {session['token']}"}
        refresh = {"refresh_token": session["refresh_token"]}
        status, rotated = self.req("POST", "/auth/refresh", refresh)
        self.assertEqual(status, 200, rotated)
        self.assertEqual(self.req("POST", "/auth/refresh", refresh)[0], 401)
        self.assertEqual(self.req("GET", "/requests", headers=old_headers)[0], 401)
        headers = {"Authorization": f"Bearer {rotated['token']}"}
        self.assertEqual(self.req("DELETE", "/auth/account", {"password": credentials["password"]}, headers)[0], 200)
        self.assertEqual(self.req("GET", "/requests", headers=headers)[0], 401)

    def test_chat_is_scoped_to_request_owner_and_shop(self):
        customer = device_headers("7" * 64)
        row = self.create_request("7" * 64, "7" * 32)
        path = f"/requests/{row['id']}/messages"
        self.assertEqual(self.req("GET", path, headers=device_headers("6" * 64))[0], 404)
        status, messages = self.req("POST", path, {"message": "Could I collect it?"}, customer)
        self.assertEqual(status, 200)
        self.assertEqual(messages[-1]["sender"], "customer")
        status, messages = self.req("POST", "/shop" + path, {"message": "Yes."},
                                    {"Authorization": f"Bearer {self.shop_key}"})
        self.assertEqual(status, 200)
        self.assertEqual(messages[-1]["sender"], "shop")

    def test_z_rate_limit_auth_attempts(self):
        statuses = []
        for _ in range(35):
            status, _ = self.req(
                "POST", "/auth/login",
                {"email": "ghost@example.com", "password": "wrong-password-123"},
            )
            statuses.append(status)
        self.assertIn(429, statuses)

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


OLD_V2_SCHEMA = """
CREATE TABLE users (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    email TEXT NOT NULL UNIQUE COLLATE NOCASE,
    name TEXT NOT NULL,
    password_hash TEXT NOT NULL,
    role TEXT NOT NULL DEFAULT 'customer',
    created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE TABLE shops (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    name TEXT NOT NULL UNIQUE,
    channel TEXT NOT NULL DEFAULT '',
    contact TEXT NOT NULL DEFAULT '',
    created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE TABLE perfumes (
    id TEXT PRIMARY KEY, brand TEXT NOT NULL, name TEXT NOT NULL,
    family TEXT NOT NULL, occasion TEXT NOT NULL,
    description TEXT NOT NULL DEFAULT '', description_en TEXT NOT NULL DEFAULT '',
    notes TEXT NOT NULL DEFAULT '[]', color TEXT NOT NULL DEFAULT 'ffe9e4da',
    images TEXT NOT NULL DEFAULT '[]', published INTEGER NOT NULL DEFAULT 1,
    created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE TABLE offers (
    id TEXT PRIMARY KEY,
    perfume_id TEXT NOT NULL REFERENCES perfumes(id) ON DELETE CASCADE,
    shop_id INTEGER REFERENCES shops(id) ON DELETE SET NULL,
    shop_name TEXT NOT NULL, size TEXT NOT NULL,
    price INTEGER NOT NULL CHECK (price > 0),
    available INTEGER NOT NULL DEFAULT 0, published INTEGER NOT NULL DEFAULT 1,
    confirmed TEXT NOT NULL DEFAULT '', channel TEXT NOT NULL DEFAULT '',
    contact TEXT NOT NULL DEFAULT '',
    created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    UNIQUE (perfume_id, shop_name, size)
);
CREATE TABLE sample_requests (
    id TEXT PRIMARY KEY, owner_key TEXT NOT NULL,
    user_id INTEGER REFERENCES users(id) ON DELETE SET NULL,
    nonce TEXT NOT NULL,
    perfume_id TEXT REFERENCES perfumes(id) ON DELETE SET NULL,
    offer_id TEXT REFERENCES offers(id) ON DELETE SET NULL,
    perfume_name TEXT NOT NULL,
    shop_id INTEGER REFERENCES shops(id) ON DELETE SET NULL,
    shop_name TEXT NOT NULL, size TEXT NOT NULL, price INTEGER NOT NULL,
    contact TEXT NOT NULL, status TEXT NOT NULL DEFAULT 'pending',
    created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    UNIQUE (owner_key, nonce)
);
CREATE TABLE request_status_history (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    request_id TEXT NOT NULL REFERENCES sample_requests(id) ON DELETE CASCADE,
    from_status TEXT, to_status TEXT NOT NULL, actor TEXT NOT NULL,
    created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE TABLE reviews (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    perfume_id TEXT NOT NULL REFERENCES perfumes(id) ON DELETE CASCADE,
    user_id INTEGER REFERENCES users(id) ON DELETE SET NULL,
    owner_key TEXT NOT NULL, author_name TEXT NOT NULL DEFAULT 'Guest',
    rating INTEGER NOT NULL CHECK (rating BETWEEN 1 AND 5),
    title TEXT NOT NULL DEFAULT '', body TEXT NOT NULL DEFAULT '',
    created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    UNIQUE (owner_key, perfume_id)
);
CREATE TABLE wishlist_items (
    owner_key TEXT NOT NULL,
    user_id INTEGER REFERENCES users(id) ON DELETE CASCADE,
    perfume_id TEXT NOT NULL REFERENCES perfumes(id) ON DELETE CASCADE,
    created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY (owner_key, perfume_id)
);
CREATE TABLE shop_access (
    shop_id INTEGER PRIMARY KEY REFERENCES shops(id) ON DELETE CASCADE,
    key_hash TEXT NOT NULL UNIQUE
);
"""


class PreviousV2MigrationTest(unittest.TestCase):
    """Regression: starting the server on a DB created by the previous
    v2 schema (no users.shop_id / perfumes.owner_shop_id / reviews
    .direction|request_id|shop_id columns) must migrate, not crash."""

    def test_previous_v2_database_migrates(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = str(Path(tmp) / "old_v2.sqlite3")
            with closing(connect(path)) as db, db:
                db.executescript(OLD_V2_SCHEMA)
                db.execute("INSERT INTO shops(name) VALUES ('Demo Sample Shop')")
                shop_id = db.execute("SELECT id FROM shops").fetchone()[0]
                db.execute(
                    """INSERT INTO perfumes
                       (id, brand, name, family, occasion, description,
                        description_en, notes, color, images, published)
                       VALUES ('pear', 'JO MALONE LONDON',
                               'English Pear & Freesia', 'Floral', 'Everyday',
                               'Fresh pear', 'Fresh pear', '["Pear"]',
                               'ffe3e6d9', '["assets/images/perfume-test-1.png"]', 1)"""
                )
                db.execute(
                    """INSERT INTO offers
                       (id, perfume_id, shop_id, shop_name, size, price, available)
                       VALUES ('demo-pear-2ml', 'pear', ?, 'Demo Sample Shop',
                               '2 ml', 12000, 1)""",
                    (shop_id,),
                )
                db.execute(
                    """INSERT INTO sample_requests
                       (id, owner_key, nonce, perfume_id, offer_id,
                        perfume_name, shop_id, shop_name, size, price, contact, status)
                       VALUES ('req1', 'device:abc', 'f5f5f5f5f5f5f5f5f5f5f5f5f5f5f5f5',
                               'pear', 'demo-pear-2ml', 'English Pear & Freesia',
                               ?, 'Demo Sample Shop', '2 ml', 12000, 'x@example.com', 'confirmed')""",
                    (shop_id,),
                )
                db.execute(
                    """INSERT INTO reviews(perfume_id, owner_key, rating, body)
                       VALUES ('pear', 'device:abc', 5, 'Lovely')"""
                )
                db.commit()
                init_db(db)
                cols = [r[1] for r in db.execute("PRAGMA table_info(reviews)")]
                self.assertIn("request_id", cols)
                self.assertIn("direction", cols)
                self.assertIn("shop_id", cols)
                user_cols = [r[1] for r in db.execute("PRAGMA table_info(users)")]
                self.assertIn("shop_id", user_cols)
                perfume_cols = [
                    r[1] for r in db.execute("PRAGMA table_info(perfumes)")
                ]
                self.assertIn("owner_shop_id", perfume_cols)
                items, total = catalog.query_catalog(db)
                self.assertEqual(total, 1)
                self.assertEqual(items[0]["offers"][0]["price"], 12000)
                requests = domain.list_requests(db, "device:abc")
                self.assertEqual(len(requests), 1)
                self.assertEqual(requests[0]["status"], "confirmed")


if __name__ == "__main__":
    unittest.main()
