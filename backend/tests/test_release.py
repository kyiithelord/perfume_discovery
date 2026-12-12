"""Release regression checks with disposable data."""
import tempfile
import unittest
from contextlib import closing
from pathlib import Path

from scently import catalog, domain
from scently.db import connect, init_db
from scently.errors import ApiError

DEMO = Path(__file__).resolve().parents[1] / "demo_catalog.json"


class ReleaseTest(unittest.TestCase):
    def test_stock_and_notification_lifecycle(self):
        with tempfile.TemporaryDirectory() as folder, closing(connect(Path(folder) / "test.db")) as db:
            init_db(db)
            with db:
                catalog.import_catalog(db, DEMO)
                db.execute("UPDATE shops SET verified=1, notification_email='shop@example.com'")
                db.execute("UPDATE offers SET stock=1")
                db.execute("INSERT INTO promotions SELECT id, 'SAVE10', 10 FROM shops")
            body = {"perfume": "pear", "offer": "demo-pear-2ml", "nonce": "a" * 32,
                    "contact": "customer@example.com", "price": 12000, "promo_code": "save10"}
            with db:
                status, request = domain.create_request(db, "device:test", None, body)
                self.assertEqual((status, request["price"], request["discount"]), (201, 10800, 1200))
            with self.assertRaises(ApiError), db:
                domain.create_request(db, "device:test", None, dict(body, nonce="b" * 32))
            with db:
                db.execute("UPDATE sample_requests SET created_at=datetime('now','-49 hours')")
                self.assertEqual(domain.expire_requests(db), 1)
            self.assertEqual(db.execute("SELECT stock FROM offers").fetchone()[0], 1)
            self.assertEqual(domain.get_request(db, "device:test", request["id"])["history"][-1]["actor"], "expired")
            self.assertEqual(
                [row[0] for row in db.execute("SELECT recipient FROM email_outbox ORDER BY id")],
                ["shop@example.com", "customer@example.com"],
            )

    def test_loyalty_credit_cannot_be_reserved_twice(self):
        with tempfile.TemporaryDirectory() as folder, closing(connect(Path(folder) / "test.db")) as db:
            init_db(db)
            with db:
                catalog.import_catalog(db, DEMO)
                db.execute("UPDATE shops SET verified=1, loyalty_discount=1500")
                user = domain.register_user(db, {"email": "member@example.com", "name": "Member",
                                                 "password": "test-password"})["user"]
                owner = f"user:{user['id']}"
                body = {"perfume": "pear", "offer": "demo-pear-2ml", "nonce": "a" * 32,
                        "contact": "member@example.com", "price": 12000}
                _, first = domain.create_request(db, owner, user["id"], body)
                domain.admin_set_status(db, first["id"], "confirmed")
                domain.admin_set_status(db, first["id"], "completed")
                _, reserved = domain.create_request(db, owner, user["id"],
                                                    dict(body, nonce="b" * 32, use_credit=True))
            self.assertEqual(reserved["price"], 10500)
            with self.assertRaises(ApiError), db:
                domain.create_request(db, owner, user["id"], dict(body, nonce="c" * 32, use_credit=True))
            with db:
                domain.cancel_request(db, owner, reserved["id"])
            self.assertEqual(domain.loyalty_balances(db, owner)[0]["credits"], 1)
