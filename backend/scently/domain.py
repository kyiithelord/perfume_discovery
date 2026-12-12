"""Business logic:

    browse -> sign in -> request sample -> shop confirms -> completed
                                                     -> guest reviews
    guest can also request with a device key (backwards compatible)
    and cancel a pending/confirmed request at any time.

Every status change is recorded in request_status_history.
"""

import re
import os
import json
import secrets
import sqlite3

from .errors import ApiError
from .security import create_session, hash_key, hash_password, verify_password
from .release import enqueue_notice, release_photos

PUBLIC_REQUEST = """id, perfume_name AS perfume, shop_name AS shop, size, price,
                    status, created_at, updated_at, perfume_id, offer_id, shop_id, promo_code, discount, loyalty_used"""

EMAIL_RE = re.compile(r"^[^@\s]+@[^@\s]+\.[^@\s]+$")


def claim_guest_data(db, user, device_key):
    """Move a guest device's requests/wishlist/reviews to a user account.

    Called by the client right after login with the device key the guest
    was using, so nothing the guest did disappears after signing in.
    """
    if not isinstance(device_key, str) or not re.fullmatch(r"[a-f0-9]{64}", device_key):
        raise ApiError(400, "Invalid device key.")
    device_owner = "device:" + hash_key(device_key)
    user_owner = f"user:{user['id']}"
    _begin(db)
    moved = 0
    for row in db.execute(
        "SELECT id, nonce FROM sample_requests WHERE owner_key = ?",
        (device_owner,),
    ).fetchall():
        clash = db.execute(
            "SELECT 1 FROM sample_requests WHERE owner_key = ? AND nonce = ?",
            (user_owner, row["nonce"]),
        ).fetchone()
        if clash:
            continue
        db.execute(
            "UPDATE sample_requests SET owner_key = ?, user_id = ? WHERE id = ?",
            (user_owner, user["id"], row["id"]),
        )
        moved += 1
    db.execute(
        """INSERT OR IGNORE INTO wishlist_items(owner_key, user_id, perfume_id)
           SELECT ?, ?, perfume_id FROM wishlist_items WHERE owner_key = ?""",
        (user_owner, user["id"], device_owner),
    )
    db.execute(
        "DELETE FROM wishlist_items WHERE owner_key = ?", (device_owner,)
    )
    for row in db.execute(
        "SELECT id, perfume_id FROM reviews WHERE owner_key = ?",
        (device_owner,),
    ).fetchall():
        clash = db.execute(
            "SELECT 1 FROM reviews WHERE owner_key = ? AND perfume_id = ?",
            (user_owner, row["perfume_id"]),
        ).fetchone()
        if clash:
            db.execute("DELETE FROM reviews WHERE id = ?", (row["id"],))
        else:
            db.execute(
                """UPDATE reviews SET owner_key = ?, user_id = ?,
                   author_name = ? WHERE id = ?""",
                (user_owner, user["id"], user["name"], row["id"]),
            )
    return {"moved_requests": moved}


def _user_dict(row):
    return {"id": row["id"], "email": row["email"], "name": row["name"], "role": row["role"]}


def register_user(db, data):
    email = (data.get("email") or "").strip().lower()
    name = (data.get("name") or "").strip()
    password = data.get("password") or ""
    if not EMAIL_RE.match(email):
        raise ApiError(400, "Enter a valid email address.")
    if not 1 <= len(name) <= 80:
        raise ApiError(400, "Enter your name.")
    if not isinstance(password, str) or len(password) < 8:
        raise ApiError(400, "Password must be at least 8 characters.")
    try:
        cur = db.execute(
            "INSERT INTO users(email, name, password_hash) VALUES (?, ?, ?)",
            (email, name, hash_password(password)),
        )
    except sqlite3.IntegrityError:
        raise ApiError(409, "An account with this email already exists.") from None
    user = db.execute("SELECT * FROM users WHERE id = ?", (cur.lastrowid,)).fetchone()
    return create_session(db, user)


def login_user(db, data):
    email = (data.get("email") or "").strip().lower()
    password = data.get("password") or ""
    user = db.execute("SELECT * FROM users WHERE email = ?", (email,)).fetchone()
    if user is None or not verify_password(password, user["password_hash"]):
        raise ApiError(401, "Invalid email or password.")
    return create_session(db, user)


def _begin(db):
    if not db.in_transaction:
        db.execute("BEGIN IMMEDIATE")


def _transition(db, request_id, to_status, actor, allowed_from, conflict_message):
    _begin(db)
    row = db.execute(
        "SELECT status, offer_id, reserved_stock FROM sample_requests WHERE id = ?", (request_id,)
    ).fetchone()
    if row is None:
        raise ApiError(404, "Request not found.")
    if row["status"] not in allowed_from:
        raise ApiError(409, conflict_message)
    db.execute(
        """UPDATE sample_requests SET status = ?, updated_at = CURRENT_TIMESTAMP
           WHERE id = ? AND status = ?""",
        (to_status, request_id, row["status"]),
    )
    db.execute(
        """INSERT INTO request_status_history(request_id, from_status, to_status, actor)
           VALUES (?, ?, ?, ?)""",
        (request_id, row["status"], to_status, actor),
    )

    if to_status in ("declined", "cancelled") and row["reserved_stock"]:
        db.execute("UPDATE offers SET stock=stock+1 WHERE id=? AND stock IS NOT NULL", (row["offer_id"],))
    enqueue_notice(db, request_id, to_status)


def expire_requests(db):
    _begin(db)
    rows = db.execute(
        """SELECT id FROM sample_requests WHERE status='pending'
           AND created_at <= datetime('now', '-48 hours')"""
    ).fetchall()
    for row in rows:
        _transition(db, row["id"], "cancelled", "expired", ("pending",), "Request already resolved.")
    return len(rows)


def update_password(db, email, new_password, *, current_password=None, verify_current=True):
    if not isinstance(new_password, str) or not 8 <= len(new_password) <= 256:
        raise ApiError(400, "New password must contain 8 to 256 characters.")
    _begin(db)
    account = db.execute("SELECT id, password_hash FROM users WHERE email=?", (email,)).fetchone()
    if not account:
        raise ApiError(404, "Account not found in this database.")
    if verify_current and (
        not isinstance(current_password, str)
        or not verify_password(current_password, account["password_hash"])
    ):
        raise ApiError(400, "Current password is incorrect.")
    db.execute("UPDATE users SET password_hash=? WHERE id=?", (hash_password(new_password), account["id"]))
    db.execute("DELETE FROM sessions WHERE user_id=?", (account["id"],))
    return {"updated": True}


def delete_account(db, user, password):
    _begin(db)
    if not isinstance(password, str) or not verify_password(password, user["password_hash"]):
        raise ApiError(401, "Invalid password.")
    owner = f"user:{user['id']}"
    active = db.execute(
        "SELECT id FROM sample_requests WHERE owner_key=? AND status IN ('pending','confirmed')", (owner,)
    ).fetchall()
    for row in active:
        _transition(db, row["id"], "cancelled", "customer", ("pending", "confirmed"), "Request already resolved.")
    if user["role"] == "shop" and user["shop_id"]:
        shop_id = user["shop_id"]
        db.execute("UPDATE perfumes SET published=0 WHERE owner_shop_id=?", (shop_id,))
        db.execute("UPDATE offers SET published=0 WHERE shop_id=?", (shop_id,))
        db.execute("UPDATE shops SET notification_email='', contact='', verified=0 WHERE id=?", (shop_id,))
        db.execute("DELETE FROM shop_access WHERE shop_id=?", (shop_id,))
        db.execute("DELETE FROM email_outbox WHERE request_id IN (SELECT id FROM sample_requests WHERE shop_id=?)", (shop_id,))
        db.execute("DELETE FROM request_messages WHERE sender='shop' AND request_id IN (SELECT id FROM sample_requests WHERE shop_id=?)", (shop_id,))
        db.execute("DELETE FROM reviews WHERE shop_id=?", (shop_id,))
    db.execute("DELETE FROM review_reports WHERE owner_key=?", (owner,))
    db.execute("DELETE FROM reviews WHERE owner_key=?", (owner,))
    db.execute("DELETE FROM sample_requests WHERE owner_key=?", (owner,))
    db.execute("DELETE FROM users WHERE id=?", (user["id"],))
    return {"deleted": True}


def _fetch_request(db, where, params):
    return db.execute(
        f"SELECT {PUBLIC_REQUEST} FROM sample_requests WHERE {where}", params
    ).fetchone()


def create_request(db, owner_key, user_id, data):
    perfume, offer_id, nonce, contact = (
        data.get(field) for field in ("perfume", "offer", "nonce", "contact")
    )
    if not all(isinstance(v, str) for v in (perfume, offer_id, nonce, contact)):
        raise ApiError(400, "Missing request details.")
    contact = contact.strip()
    if not 3 <= len(contact) <= 160 or not re.fullmatch(r"[a-f0-9]{32}", nonce):
        raise ApiError(400, "Enter a valid email or phone number.")
    _begin(db)
    existing = _fetch_request(
        db, "owner_key = ? AND nonce = ?", (owner_key, nonce)
    )
    if existing:
        return 200, dict(existing)
    perfume_row = db.execute(
        "SELECT * FROM perfumes WHERE id = ?", (perfume,)
    ).fetchone()
    offer = None
    if perfume_row is not None:
        offer = db.execute(
            "SELECT * FROM offers WHERE id = ? AND perfume_id = ?",
            (offer_id, perfume),
        ).fetchone()
    if (
        perfume_row is None
        or not perfume_row["published"]
        or (perfume_row["owner_shop_id"] is not None and not db.execute(
            "SELECT 1 FROM shops WHERE id=? AND verified=1", (perfume_row["owner_shop_id"],)
        ).fetchone())
        or offer is None
        or not offer["available"]
        or not offer["published"]
        or (os.getenv("SCENTLY_ENV") == "production" and (
            not perfume_row["photo_license"] or not release_photos(json.loads(perfume_row["images"]))
            or offer["stock"] is None or not db.execute(
                "SELECT 1 FROM shops WHERE id=? AND verified=1", (offer["shop_id"],)
            ).fetchone()
        ))
        or (offer["stock"] is not None and offer["stock"] <= 0)
    ):
        raise ApiError(409, "This sample is no longer available.")
    if data.get("price") != offer["price"]:
        raise ApiError(409, "The price changed. Refresh the catalog and try again.")
    code = data.get("promo_code", "")
    if not isinstance(code, str) or len(code) > 32:
        raise ApiError(400, "Invalid promotion code.")
    code = code.strip().upper()
    discount = 0
    if code:
        promotion = db.execute(
            "SELECT percent FROM promotions WHERE shop_id=? AND code=?", (offer["shop_id"], code)
        ).fetchone()
        if promotion is None:
            raise ApiError(400, "This promotion code is not available for this shop.")
        discount = offer["price"] * promotion["percent"] // 100
    use_credit = data.get("use_credit") is True
    if use_credit:
        if user_id is None or code:
            raise ApiError(400, "Sign in to use a credit. Choose either credit or a promotion.")
        balance = next((b for b in loyalty_balances(db, owner_key)
                        if b["shop_id"] == offer["shop_id"]), None)
        if not balance or not balance["credits"] or not balance["discount"]:
            raise ApiError(409, "No redeemable credit is available for this shop.")
        discount = min(balance["discount"], offer["price"] - 1)
        if not discount:
            raise ApiError(409, "This offer cannot use a credit.")
    request_id = secrets.token_hex(8)
    db.execute(
        """INSERT INTO sample_requests
           (id, owner_key, user_id, nonce, perfume_id, offer_id, perfume_name,
            shop_id, shop_name, size, price, contact, promo_code, discount, loyalty_used)
           VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)""",
        (
            request_id,
            owner_key,
            user_id,
            nonce,
            perfume,
            offer_id,
            perfume_row["name"],
            offer["shop_id"],
            offer["shop_name"],
            offer["size"],
            offer["price"] - discount,
            contact,
            code,
            discount,
            int(use_credit),
        ),
    )
    db.execute(
        """INSERT INTO request_status_history(request_id, from_status, to_status, actor)
           VALUES (?, NULL, 'pending', 'customer')""",
        (request_id,),
    )
    if offer["stock"] is not None:
        db.execute("UPDATE offers SET stock=stock-1 WHERE id=?", (offer_id,))
        db.execute("UPDATE sample_requests SET reserved_stock=1 WHERE id=?", (request_id,))
    enqueue_notice(db, request_id, "pending")
    row = _fetch_request(db, "id = ?", (request_id,))
    return 201, dict(row)


def loyalty_balances(db, owner):
    return [dict(row) for row in db.execute(
        """SELECT s.id AS shop_id, s.name AS shop, s.loyalty_discount AS discount,
                  MAX(0, SUM(r.status='completed') -
                         SUM(r.loyalty_used AND r.status IN ('pending','confirmed','completed'))) AS credits
           FROM sample_requests r JOIN shops s ON s.id=r.shop_id
           WHERE r.owner_key=? AND s.verified=1 AND s.loyalty_discount>0
           GROUP BY s.id ORDER BY s.name""", (owner,)
    )]


def request_chat(db, request_id, *, owner=None, shop_id=None, data=None):
    if shop_id is not None:
        allowed = _fetch_request(db, "id=? AND shop_id=?", (request_id, shop_id))
        sender = "shop"
    else:
        allowed = _fetch_request(db, "id=? AND owner_key=?", (request_id, owner))
        sender = "customer"
    if allowed is None:
        raise ApiError(404, "Request not found.")
    if data is not None:
        body = data.get("message")
        if not isinstance(body, str) or not 1 <= len(body.strip()) <= 1000:
            raise ApiError(400, "Enter a message of 1–1000 characters.")
        db.execute("INSERT INTO request_messages(request_id,sender,body) VALUES (?,?,?)",
                   (request_id, sender, body.strip()))
    rows = db.execute(
        """SELECT id,sender,body,created_at FROM (
           SELECT id,sender,body,created_at FROM request_messages WHERE request_id=?
           ORDER BY id DESC LIMIT 200) ORDER BY id""", (request_id,)
    )
    return [dict(row) for row in rows]


def reply_to_review(db, review_id, shop_id, data):
    body = data.get("reply")
    if not isinstance(body, str) or len(body.strip()) > 1000:
        raise ApiError(400, "Reply must be 1000 characters or fewer.")
    updated = db.execute(
        """UPDATE reviews SET shop_reply=? WHERE id=? AND direction='customer_to_perfume'
           AND hidden=0 AND shop_id=?""", (body.strip(), review_id, shop_id)
    )
    if not updated.rowcount:
        raise ApiError(404, "Review not found for this shop.")
    return {"ok": True}


def shop_review_inbox(db, shop_id):
    return [dict(row) for row in db.execute(
        """SELECT r.id, r.author_name, r.body, r.rating, r.shop_reply, p.name AS perfume
           FROM reviews r JOIN perfumes p ON p.id=r.perfume_id
           WHERE r.shop_id=? AND r.hidden=0 AND r.direction='customer_to_perfume'
           ORDER BY r.id DESC LIMIT 100""", (shop_id,)
    )]


def list_requests(db, owner_key):
    rows = db.execute(
        f"SELECT {PUBLIC_REQUEST} FROM sample_requests "
        "WHERE owner_key = ? ORDER BY rowid DESC",
        (owner_key,),
    ).fetchall()
    return [dict(row) for row in rows]


def get_request(db, owner_key, request_id):
    row = _fetch_request(db, "id = ? AND owner_key = ?", (request_id, owner_key))
    if row is None:
        raise ApiError(404, "Request not found.")
    history = db.execute(
        """SELECT from_status, to_status, actor, created_at
           FROM request_status_history WHERE request_id = ? ORDER BY id""",
        (request_id,),
    ).fetchall()
    result = dict(row)
    result["history"] = [dict(h) for h in history]
    review = db.execute(
        """SELECT rating, body, author_name, created_at FROM reviews
           WHERE request_id = ? AND direction = 'shop_to_requester'""",
        (request_id,),
    ).fetchone()
    result["requester_review"] = dict(review) if review else None
    return result


def cancel_request(db, owner_key, request_id):
    row = _fetch_request(db, "id = ? AND owner_key = ?", (request_id, owner_key))
    if row is None:
        raise ApiError(404, "Request not found.")
    _transition(
        db, request_id, "cancelled", "customer",
        ("pending", "confirmed"),
        "Only pending or confirmed requests can be cancelled.",
    )
    return dict(_fetch_request(db, "id = ?", (request_id,)))


def admin_set_status(db, request_id, to_status):
    row = _fetch_request(db, "id = ?", (request_id,))
    if row is None:
        raise ApiError(404, "Request not found.")
    allowed = {
        "pending": ("confirmed", "declined", "cancelled"),
        "confirmed": ("cancelled", "completed"),
    }
    if to_status not in allowed.get(row["status"], ()):
        raise ApiError(409, "This transition is not available from the current status.")
    _transition(
        db, request_id, to_status, "admin",
        (row["status"],),
        "This transition is not available from the current status.",
    )
    return dict(_fetch_request(db, "id = ?", (request_id,)))


def create_shop_key(db, shop_name):
    db.execute("INSERT OR IGNORE INTO shops(name) VALUES (?)", (shop_name,))
    shop_id = db.execute(
        "SELECT id FROM shops WHERE name = ?", (shop_name,)
    ).fetchone()[0]
    key = secrets.token_hex(32)
    db.execute(
        """INSERT INTO shop_access(shop_id, key_hash) VALUES (?, ?)
           ON CONFLICT(shop_id) DO UPDATE SET key_hash = excluded.key_hash""",
        (shop_id, hash_key(key)),
    )
    return key


def register_shop(db, data):
    """Create a shop + owner account; returns the access key ONCE."""
    shop_name = (data.get("shop_name") or "").strip()
    name = (data.get("name") or "").strip()
    email = (data.get("email") or "").strip().lower()
    password = data.get("password") or ""
    if not 2 <= len(shop_name) <= 80:
        raise ApiError(400, "Enter a shop name.")
    if not EMAIL_RE.match(email):
        raise ApiError(400, "Enter a valid email address.")
    if not 1 <= len(name) <= 80:
        raise ApiError(400, "Enter your name.")
    if not isinstance(password, str) or len(password) < 8:
        raise ApiError(400, "Password must be at least 8 characters.")
    _begin(db)
    if db.execute("SELECT 1 FROM shops WHERE lower(name)=lower(?)", (shop_name,)).fetchone():
        raise ApiError(409, "This shop name is already registered. Contact Scently support.")
    try:
        shop_id = db.execute(
            "INSERT INTO shops(name) VALUES (?) RETURNING id", (shop_name,)
        ).fetchone()[0]
        cur = db.execute(
            """INSERT INTO users(email, name, shop_id, password_hash, role)
               VALUES (?, ?, ?, ?, 'shop')""",
            (email, name, shop_id, hash_password(password)),
        )
    except sqlite3.IntegrityError:
        raise ApiError(
            409, "This shop name or email is already registered."
        ) from None
    user = db.execute(
        "SELECT * FROM users WHERE id = ?", (cur.lastrowid,)
    ).fetchone()
    access_key = create_shop_key(db, shop_name)
    return {
        **create_session(db, user),
        "access_key": access_key,
        "shop": {"id": shop_id, "name": shop_name},
        "user": _user_dict(user),
    }


def login_shop(db, data):
    email = (data.get("email") or "").strip().lower()
    password = data.get("password") or ""
    user = db.execute(
        "SELECT * FROM users WHERE email = ?", (email,)
    ).fetchone()
    if user is None or not verify_password(password, user["password_hash"]):
        raise ApiError(401, "Invalid email or password.")
    if user["role"] != "shop" or user["shop_id"] is None:
        raise ApiError(403, "This account is not a shop account.")
    shop = db.execute(
        "SELECT id, name FROM shops WHERE id = ?", (user["shop_id"],)
    ).fetchone()
    if shop is None:
        raise ApiError(403, "This account is not linked to a shop.")
    return {
        **create_session(db, user),
        "shop": {"id": shop["id"], "name": shop["name"]},
        "user": _user_dict(user),
    }


def shop_requests(db, shop_id, data):
    shop = db.execute(
        "SELECT id, name FROM shops WHERE id = ?", (shop_id,)
    ).fetchone()
    if shop is None:
        raise ApiError(401, "Invalid shop access key.")
    shop_name = shop["name"]
    if data is not None:
        request_id, status = data.get("id"), data.get("status")
        transitions = {
            "confirmed": ("pending", "Request is no longer pending."),
            "declined": ("pending", "Request is no longer pending."),
            "completed": ("confirmed", "Only confirmed requests can be completed."),
        }
        if not isinstance(request_id, str) or status not in transitions:
            raise ApiError(400, "Choose Confirm, Decline, or Mark completed.")
        row = _fetch_request(
            db, "id = ? AND shop_id = ?", (request_id, shop_id)
        )
        if row is None:
            raise ApiError(404, "Request not found for this shop.")
        allowed, message = transitions[status]
        _transition(db, request_id, status, "shop", (allowed,), message)
    rows = db.execute(
        f"""SELECT {PUBLIC_REQUEST}, contact FROM sample_requests
            WHERE shop_id = ? ORDER BY (status != 'pending'), rowid DESC""",
        (shop_id,),
    ).fetchall()
    return {"shop": shop_name, "requests": [dict(row) for row in rows]}


def create_review(db, owner_key, user, data):
    perfume_id = data.get("perfume_id")
    rating = data.get("rating")
    body = (data.get("body") or "").strip()
    title = (data.get("title") or "").strip()
    if not isinstance(perfume_id, str) or type(rating) is not int or not 1 <= rating <= 5:
        raise ApiError(400, "Choose a rating from 1 to 5.")
    if len(body) > 1000 or len(title) > 120:
        raise ApiError(400, "Review is too long.")
    perfume = db.execute(
        "SELECT * FROM perfumes WHERE id = ?", (perfume_id,)
    ).fetchone()
    if perfume is None or not perfume["published"]:
        raise ApiError(404, "Perfume not found.")
    completed = db.execute(
        """SELECT id, shop_id FROM sample_requests WHERE owner_key = ?
           AND perfume_id = ? AND status = 'completed' ORDER BY updated_at DESC, rowid DESC LIMIT 1""",
        (owner_key, perfume_id),
    ).fetchone()
    if completed is None:
        raise ApiError(
            403,
            "You can review after your sample request is completed.",
        )
    author = user["name"] if user else "Guest"
    db.execute(
        """INSERT INTO reviews(perfume_id, user_id, owner_key, author_name, rating, title, body, shop_id)
           VALUES (?, ?, ?, ?, ?, ?, ?, ?)
           ON CONFLICT(owner_key, perfume_id) DO UPDATE SET
             rating = excluded.rating, title = excluded.title,
             body = excluded.body, author_name = excluded.author_name,
             updated_at = CURRENT_TIMESTAMP""",
        (
            perfume_id,
            user["id"] if user else None,
            owner_key,
            author,
            rating,
            title,
            body,
            completed["shop_id"],
        ),
    )
    row = db.execute(
        """SELECT perfume_id, rating, title, body, author_name, created_at, updated_at
           FROM reviews WHERE owner_key = ? AND perfume_id = ?""",
        (owner_key, perfume_id),
    ).fetchone()
    return dict(row)


def list_reviews(db, perfume_id):
    perfume = db.execute(
        "SELECT id FROM perfumes WHERE id = ?", (perfume_id,)
    ).fetchone()
    if perfume is None:
        raise ApiError(404, "Perfume not found.")
    rows = db.execute(
        """SELECT id, rating, title, body, author_name, created_at, shop_reply FROM reviews
           WHERE perfume_id = ? AND hidden=0 AND direction='customer_to_perfume' ORDER BY rowid DESC""",
        (perfume_id,),
    ).fetchall()
    reviews = [dict(row) for row in rows]
    average = (
        round(sum(r["rating"] for r in reviews) / len(reviews), 2)
        if reviews
        else None
    )
    return {
        "perfume_id": perfume_id,
        "average": average,
        "count": len(reviews),
        "reviews": reviews,
    }


def list_wishlist(db, owner_key):
    rows = db.execute(
        """SELECT perfume_id FROM wishlist_items WHERE owner_key = ?
           ORDER BY rowid DESC""",
        (owner_key,),
    ).fetchall()
    return [{"perfume_id": row[0]} for row in rows]


def add_wishlist(db, owner_key, user_id, perfume_id):
    if not isinstance(perfume_id, str):
        raise ApiError(400, "Missing perfume.")
    perfume = db.execute(
        "SELECT id, published FROM perfumes WHERE id = ?", (perfume_id,)
    ).fetchone()
    if perfume is None or not perfume["published"]:
        raise ApiError(404, "Perfume not found.")
    db.execute(
        "INSERT OR IGNORE INTO wishlist_items(owner_key, user_id, perfume_id) VALUES (?, ?, ?)",
        (owner_key, user_id, perfume_id),
    )
    return {"perfume_id": perfume_id}


def remove_wishlist(db, owner_key, perfume_id):
    db.execute(
        "DELETE FROM wishlist_items WHERE owner_key = ? AND perfume_id = ?",
        (owner_key, perfume_id),
    )
    return {"perfume_id": perfume_id}


# ---- Shop product management (host listing flow) ----

def _owned_perfume(db, shop_id, perfume_id, *, require_owner=False):
    row = db.execute(
        """SELECT p.* FROM perfumes p WHERE p.id = ?
           AND (p.owner_shop_id = ? OR EXISTS (
             SELECT 1 FROM offers o WHERE o.perfume_id = p.id AND o.shop_id = ?))""",
        (perfume_id, shop_id, shop_id),
    ).fetchone()
    if row is None or (require_owner and row["owner_shop_id"] != shop_id):
        raise ApiError(404, "Product not found.")
    return row


def _product_dict(db, row, shop_id):
    offers = []
    for o in db.execute(
        """SELECT * FROM offers WHERE perfume_id = ? AND shop_id = ?
           ORDER BY rowid""",
        (row["id"], shop_id),
    ):
        offers.append(
            {
                "id": o["id"],
                "shop": o["shop_name"],
                "size": o["size"],
                "price": o["price"],
                "available": bool(o["available"]),
                "stock": o["stock"],
                "published": bool(o["published"]),
                "confirmed": o["confirmed"],
                "channel": o["channel"],
                "contact": o["contact"],
            }
        )
    import json as _json

    return {
        "id": row["id"],
        "brand": row["brand"],
        "name": row["name"],
        "family": row["family"],
        "occasion": row["occasion"],
        "description": row["description"],
        "descriptionEn": row["description_en"],
        "notes": _json.loads(row["notes"] or "[]"),
        "color": row["color"],
        "images": _json.loads(row["images"] or "[]"),
        "published": bool(row["published"]),
        "owner_shop_id": row["owner_shop_id"],
        "offers": offers,
    }


def list_shop_products(db, shop_id):
    rows = db.execute(
        """SELECT DISTINCT p.* FROM perfumes p
           WHERE p.owner_shop_id = ? OR EXISTS (
             SELECT 1 FROM offers o WHERE o.perfume_id = p.id AND o.shop_id = ?)
           ORDER BY p.rowid DESC""",
        (shop_id, shop_id),
    ).fetchall()
    return [_product_dict(db, row, shop_id) for row in rows]


def _validate_product_data(data, partial=False):
    fields = ("brand", "name", "family", "occasion")
    for field in fields:
        if field in data or not partial:
            value = data.get(field)
            if not isinstance(value, str) or not value.strip():
                raise ApiError(400, f"Missing or invalid field: {field}")
    for field in ("notes", "images"):
        if field in data:
            value = data[field]
            if not isinstance(value, list) or not all(
                isinstance(x, str) for x in value
            ):
                raise ApiError(400, f"Invalid field: {field}")
            if len(value) > 20:
                raise ApiError(400, f"Too many values for: {field}")


def create_product(db, shop_id, data):
    from .catalog import unique_perfume_id

    _validate_product_data(data)
    try:
        perfume_id = unique_perfume_id(
            db, data["brand"], data["name"], data.get("id") or None
        )
    except ValueError as error:
        raise ApiError(400, str(error)) from None
    import json as _json

    description = data.get("description") or ""
    db.execute(
        """INSERT INTO perfumes
           (id, owner_shop_id, brand, name, family, occasion, description,
            description_en, notes, color, images, published)
           VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0)""",
        (
            perfume_id,
            shop_id,
            data["brand"].strip(),
            data["name"].strip(),
            data["family"].strip(),
            data["occasion"].strip(),
            description,
            data.get("description_en") or description,
            _json.dumps(data.get("notes", []), ensure_ascii=False),
            data.get("color") or "ffe9e4da",
            _json.dumps(data.get("images", []), ensure_ascii=False),
        ),
    )
    row = db.execute(
        "SELECT * FROM perfumes WHERE id = ?", (perfume_id,)
    ).fetchone()
    return _product_dict(db, row, shop_id)


def update_product(db, shop_id, perfume_id, data):
    original = _owned_perfume(db, shop_id, perfume_id, require_owner=True)
    _validate_product_data(data, partial=True)
    import json as _json

    columns = {
        "brand": "brand",
        "name": "name",
        "family": "family",
        "occasion": "occasion",
        "description": "description",
        "description_cn": "description_en",
        "description_en": "description_en",
        "color": "color",
    }
    sets, params = [], []
    for key, column in columns.items():
        if key in data and isinstance(data[key], str):
            sets.append(f"{column} = ?")
            params.append(data[key].strip())
    for field in ("notes", "images"):
        if field in data:
            sets.append(f"{field} = ?")
            params.append(_json.dumps(data[field], ensure_ascii=False))
    if ("images" in data and data["images"] != _json.loads(original["images"])
            and os.getenv("SCENTLY_ENV") == "production"):
        sets.extend(("photo_license = ''", "published = 0"))
    if sets:
        db.execute(
            f"UPDATE perfumes SET {', '.join(sets)}, "
            "updated_at = CURRENT_TIMESTAMP WHERE id = ?",
            [*params, perfume_id],
        )
    row = db.execute(
        "SELECT * FROM perfumes WHERE id = ?", (perfume_id,)
    ).fetchone()
    return _product_dict(db, row, shop_id)


def delete_product(db, shop_id, perfume_id):
    _owned_perfume(db, shop_id, perfume_id, require_owner=True)
    db.execute("DELETE FROM perfumes WHERE id = ?", (perfume_id,))


def set_product_published(db, shop_id, perfume_id, published):
    perfume = _owned_perfume(db, shop_id, perfume_id, require_owner=True)
    if published:
        if os.getenv("SCENTLY_ENV") == "production" and not perfume["photo_license"]:
            raise ApiError(403, "An admin must approve the photo rights before publishing.")
        verified = db.execute("SELECT verified FROM shops WHERE id=?", (shop_id,)).fetchone()
        if not verified or not verified["verified"]:
            raise ApiError(403, "Shop approval is required before publishing.")
        count = db.execute(
            "SELECT COUNT(*) FROM offers WHERE perfume_id = ? AND shop_id = ?",
            (perfume_id, shop_id),
        ).fetchone()[0]
        if count < 1:
            raise ApiError(
                400, "Add at least one sample offer before publishing."
            )
    db.execute(
        """UPDATE perfumes SET published = ?, updated_at = CURRENT_TIMESTAMP
           WHERE id = ?""",
        (1 if published else 0, perfume_id),
    )
    row = db.execute(
        "SELECT * FROM perfumes WHERE id = ?", (perfume_id,)
    ).fetchone()
    return _product_dict(db, row, shop_id)


def create_offer(db, shop_id, perfume_id, data):
    _owned_perfume(db, shop_id, perfume_id)
    size = (data.get("size") or "").strip()
    price = data.get("price")
    if not size:
        raise ApiError(400, "Missing or invalid field: size")
    if type(price) is not int or price <= 0:
        raise ApiError(400, "Missing or invalid field: price")
    stock = data.get("stock")
    if stock is not None and (type(stock) is not int or not 0 <= stock <= 1_000_000):
        raise ApiError(400, "Stock must be a whole number from 0 to 1,000,000.")
    shop = db.execute(
        "SELECT name FROM shops WHERE id = ?", (shop_id,)
    ).fetchone()
    offer_id = data.get("id") or None
    if offer_id:
        if not isinstance(offer_id, str) or db.execute(
            "SELECT 1 FROM offers WHERE id = ?", (offer_id,)
        ).fetchone():
            raise ApiError(400, "Invalid or duplicate offer id.")
    else:
        from .catalog import slugify

        base = slugify(f"{perfume_id}-{size}")
        offer_id = f"{base}-{secrets.token_hex(3)}"
        while db.execute(
            "SELECT 1 FROM offers WHERE id = ?", (offer_id,)
        ).fetchone():
            offer_id = f"{base}-{secrets.token_hex(3)}"
    db.execute(
        """INSERT INTO offers
           (id, perfume_id, shop_id, shop_name, size, price, available,
            published, confirmed, channel, contact, stock)
           VALUES (?, ?, ?, ?, ?, ?, ?, 1, ?, ?, ?, ?)""",
        (
            offer_id,
            perfume_id,
            shop_id,
            shop["name"],
            size,
            price,
            1 if data.get("available", True) else 0,
            data.get("confirmed") or "",
            data.get("channel") or "",
            data.get("contact") or "",
            stock,
        ),
    )
    row = db.execute(
        "SELECT * FROM perfumes WHERE id = ?", (perfume_id,)
    ).fetchone()
    return _product_dict(db, row, shop_id)


def _owned_offer(db, shop_id, offer_id):
    row = db.execute(
        "SELECT * FROM offers WHERE id = ? AND shop_id = ?",
        (offer_id, shop_id),
    ).fetchone()
    if row is None:
        raise ApiError(404, "Offer not found.")
    return row


def update_offer(db, shop_id, offer_id, data):
    _owned_offer(db, shop_id, offer_id)
    sets, params = [], []
    if "size" in data:
        if not isinstance(data["size"], str) or not data["size"].strip():
            raise ApiError(400, "Missing or invalid field: size")
        sets.append("size = ?")
        params.append(data["size"].strip())
    if "price" in data:
        if type(data["price"]) is not int or data["price"] <= 0:
            raise ApiError(400, "Missing or invalid field: price")
        sets.append("price = ?")
        params.append(data["price"])
    for field in ("channel", "contact", "confirmed"):
        if field in data and isinstance(data[field], str):
            sets.append(f"{field} = ?")
            params.append(data[field])
    if "stock" in data:
        stock = data["stock"]
        if type(stock) is not int or not 0 <= stock <= 1_000_000:
            raise ApiError(400, "Stock must be a whole number from 0 to 1,000,000.")
        sets.append("stock = ?")
        params.append(stock)
    if "available" in data:
        sets.append("available = ?")
        params.append(1 if data["available"] else 0)
    if "published" in data:
        sets.append("published = ?")
        params.append(1 if data["published"] else 0)
    if sets:
        db.execute(
            f"UPDATE offers SET {', '.join(sets)}, "
            "updated_at = CURRENT_TIMESTAMP WHERE id = ?",
            [*params, offer_id],
        )
    perfume_id = db.execute(
        "SELECT perfume_id FROM offers WHERE id = ?", (offer_id,)
    ).fetchone()[0]
    row = db.execute(
        "SELECT * FROM perfumes WHERE id = ?", (perfume_id,)
    ).fetchone()
    return _product_dict(db, row, shop_id)


def delete_offer(db, shop_id, offer_id):
    _owned_offer(db, shop_id, offer_id)
    db.execute("DELETE FROM offers WHERE id = ?", (offer_id,))


def create_requester_review(db, shop_id, data):
    """Shop reviews the customer who requested (Airbnb two-way reviews)."""
    request_id = data.get("request_id")
    rating = data.get("rating")
    body = (data.get("body") or "").strip()
    if not isinstance(request_id, str) or type(rating) is not int or not 1 <= rating <= 5:
        raise ApiError(400, "Choose a rating from 1 to 5.")
    if len(body) > 1000:
        raise ApiError(400, "Review is too long.")
    request = db.execute(
        "SELECT * FROM sample_requests WHERE id = ? AND shop_id = ?",
        (request_id, shop_id),
    ).fetchone()
    if request is None:
        raise ApiError(404, "Request not found for this shop.")
    if request["status"] != "completed":
        raise ApiError(
            409, "You can review the requester after the request is completed."
        )
    if not request["perfume_id"]:
        raise ApiError(409, "This perfume is no longer available.")
    shop = db.execute(
        "SELECT name FROM shops WHERE id = ?", (shop_id,)
    ).fetchone()
    existing = db.execute(
        "SELECT id FROM reviews WHERE request_id = ? AND direction = 'shop_to_requester'",
        (request_id,),
    ).fetchone()
    if existing:
        db.execute(
            """UPDATE reviews SET rating = ?, body = ?,
               updated_at = CURRENT_TIMESTAMP WHERE id = ?""",
            (rating, body, existing[0]),
        )
    else:
        db.execute(
            """INSERT INTO reviews
               (perfume_id, user_id, owner_key, author_name, rating, body,
                direction, request_id, shop_id)
               VALUES (?, NULL, ?, ?, ?, ?, 'shop_to_requester', ?, ?)""",
            (
                request["perfume_id"],
                f"shop:{shop_id}",
                shop["name"],
                rating,
                body,
                request_id,
                shop_id,
            ),
        )
    row = db.execute(
        """SELECT rating, body, author_name, created_at FROM reviews
           WHERE request_id = ? AND direction = 'shop_to_requester'""",
        (request_id,),
    ).fetchone()
    return dict(row)


def list_requester_reviews(db, owner_key):
    rows = db.execute(
        """SELECT rating, body, author_name, created_at, perfume_id, request_id
           FROM reviews WHERE direction = 'shop_to_requester' AND owner_key = ?
           ORDER BY rowid DESC""",
        (owner_key,),
    ).fetchall()
    return [dict(row) for row in rows]
