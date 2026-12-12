"""Business logic (Airbnb-style flows):

    browse -> sign in -> request sample -> shop confirms -> completed
                                                     -> guest reviews
    guest can also request with a device key (backwards compatible)
    and cancel a pending/confirmed request at any time.

Every status change is recorded in request_status_history.
"""

import re
import secrets
import sqlite3

from .errors import ApiError
from .security import hash_key, hash_password, sign_token, verify_password

PUBLIC_REQUEST = """id, perfume_name AS perfume, shop_name AS shop, size, price,
                    status, created_at, updated_at, perfume_id, offer_id, shop_id"""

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
    return {"token": sign_token(_user_dict(user)), "user": _user_dict(user)}


def login_user(db, data):
    email = (data.get("email") or "").strip().lower()
    password = data.get("password") or ""
    user = db.execute("SELECT * FROM users WHERE email = ?", (email,)).fetchone()
    if user is None or not verify_password(password, user["password_hash"]):
        raise ApiError(401, "Invalid email or password.")
    return {"token": sign_token(_user_dict(user)), "user": _user_dict(user)}


def _begin(db):
    if not db.in_transaction:
        db.execute("BEGIN IMMEDIATE")


def _transition(db, request_id, to_status, actor, allowed_from, conflict_message):
    _begin(db)
    row = db.execute(
        "SELECT status FROM sample_requests WHERE id = ?", (request_id,)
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
        or offer is None
        or not offer["available"]
        or not offer["published"]
    ):
        raise ApiError(409, "This sample is no longer available.")
    if data.get("price") != offer["price"]:
        raise ApiError(409, "The price changed. Refresh the catalog and try again.")
    request_id = secrets.token_hex(8)
    db.execute(
        """INSERT INTO sample_requests
           (id, owner_key, user_id, nonce, perfume_id, offer_id, perfume_name,
            shop_id, shop_name, size, price, contact)
           VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)""",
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
            offer["price"],
            contact,
        ),
    )
    db.execute(
        """INSERT INTO request_status_history(request_id, from_status, to_status, actor)
           VALUES (?, NULL, 'pending', 'customer')""",
        (request_id,),
    )
    row = _fetch_request(db, "id = ?", (request_id,))
    return 201, dict(row)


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
        "token": sign_token(_user_dict(user)),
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
        "token": sign_token(_user_dict(user)),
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
        """SELECT 1 FROM sample_requests WHERE owner_key = ?
           AND perfume_id = ? AND status = 'completed' LIMIT 1""",
        (owner_key, perfume_id),
    ).fetchone()
    if completed is None:
        raise ApiError(
            403,
            "You can review after your sample request is completed.",
        )
    author = user["name"] if user else "Guest"
    db.execute(
        """INSERT INTO reviews(perfume_id, user_id, owner_key, author_name, rating, title, body)
           VALUES (?, ?, ?, ?, ?, ?, ?)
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
        """SELECT rating, title, body, author_name, created_at FROM reviews
           WHERE perfume_id = ? ORDER BY rowid DESC""",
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

def _owned_perfume(db, shop_id, perfume_id):
    row = db.execute(
        """SELECT p.* FROM perfumes p WHERE p.id = ?
           AND (p.owner_shop_id = ? OR EXISTS (
             SELECT 1 FROM offers o WHERE o.perfume_id = p.id AND o.shop_id = ?))""",
        (perfume_id, shop_id, shop_id),
    ).fetchone()
    if row is None:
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
    _owned_perfume(db, shop_id, perfume_id)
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
    _owned_perfume(db, shop_id, perfume_id)
    db.execute("DELETE FROM perfumes WHERE id = ?", (perfume_id,))


def set_product_published(db, shop_id, perfume_id, published):
    _owned_perfume(db, shop_id, perfume_id)
    if published:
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
            published, confirmed, channel, contact)
           VALUES (?, ?, ?, ?, ?, ?, ?, 1, ?, ?, ?)""",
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
