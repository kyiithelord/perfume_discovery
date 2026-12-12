"""Catalog layer: validation, normalized import, and query/assembly.

The public JSON shape returned here is unchanged from v1 so existing
clients keep working: a bare list of perfume objects with embedded
offers (or an {items,total,...} envelope when search params are used).
"""

import json
import re
import secrets
from pathlib import Path


def slugify(text):
    slug = re.sub(r"[^a-z0-9]+", "-", (text or "").lower()).strip("-")
    return slug[:40] or "item"


def unique_perfume_id(db, brand, name, requested=None):
    if requested:
        if not isinstance(requested, str) or not re.fullmatch(
            r"[a-z0-9][a-z0-9-]*", requested
        ):
            raise ValueError("Invalid perfume id.")
        exists = db.execute(
            "SELECT 1 FROM perfumes WHERE id = ?", (requested,)
        ).fetchone()
        if exists:
            raise ValueError("A perfume with this id already exists.")
        return requested
    base = slugify(f"{brand}-{name}")
    candidate = base
    while db.execute(
        "SELECT 1 FROM perfumes WHERE id = ?", (candidate,)
    ).fetchone():
        candidate = f"{base}-{secrets.token_hex(3)}"
    return candidate


def validate_perfume(p, require_id=True):
    if not isinstance(p, dict):
        raise ValueError("Expected perfume objects")
    fields = ("name", "brand", "family", "occasion")
    if require_id:
        fields = ("id",) + fields
    for field in fields:
        if not isinstance(p.get(field), str) or not p[field].strip():
            raise ValueError(f"Missing or invalid perfume field: {field}")
    for field in ("notes", "images"):
        value = p.get(field, [])
        if not isinstance(value, list) or not all(
            isinstance(x, str) for x in value
        ):
            raise ValueError(f"Invalid perfume field: {field}")
    offer_ids = set()
    for offer in p.get("offers", []):
        if not isinstance(offer, dict):
            raise ValueError("Expected offer objects")
        for field in ("id", "shop", "size"):
            if not isinstance(offer.get(field), str) or not offer[field].strip():
                raise ValueError(f"Missing or invalid offer field: {field}")
        if offer["id"] in offer_ids or type(offer.get("price")) is not int or offer["price"] <= 0:
            raise ValueError(f"Duplicate offer or invalid price: {offer['id']}")
        stock = offer.get("stock")
        if stock is not None and (type(stock) is not int or stock < 0):
            raise ValueError(f"Invalid stock for offer: {offer['id']}")
        offer_ids.add(offer["id"])


def validate_items(items):
    if not isinstance(items, list):
        raise ValueError("Expected an array of perfumes")
    ids = set()
    for p in items:
        validate_perfume(p)
        if p["id"] in ids:
            raise ValueError(f"Duplicate perfume: {p['id']}")
        ids.add(p["id"])


def _shop_id(db, offer):
    row = db.execute(
        """INSERT INTO shops(name, channel, contact) VALUES (?, ?, ?)
           ON CONFLICT(name) DO UPDATE SET
             channel = CASE WHEN excluded.channel <> '' THEN excluded.channel ELSE shops.channel END,
             contact = CASE WHEN excluded.contact <> '' THEN excluded.contact ELSE shops.contact END
           RETURNING id""",
        (
            offer["shop"],
            offer.get("channel") or "",
            offer.get("contact") or "",
        ),
    ).fetchone()
    return row[0]


def import_items(db, items):
    """Full-sync import into normalized tables. Caller owns the transaction."""
    validate_items(items)
    ids = [p["id"] for p in items]
    # Full-sync only admin-managed rows; shop-created products survive import.
    if ids:
        placeholders = ",".join("?" * len(ids))
        db.execute(
            f"DELETE FROM perfumes WHERE owner_shop_id IS NULL AND id NOT IN ({placeholders})",
            ids,
        )
    else:
        db.execute("DELETE FROM perfumes WHERE owner_shop_id IS NULL")
    for p in items:
        description = p.get("description") or ""
        description_en = p.get("descriptionEn") or description
        db.execute(
            """INSERT INTO perfumes
               (id, owner_shop_id, brand, name, family, occasion, description,
                description_en, notes, color, images, published)
               VALUES (?, NULL, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
               ON CONFLICT(id) DO UPDATE SET
                 brand = excluded.brand, name = excluded.name,
                 family = excluded.family, occasion = excluded.occasion,
                 description = excluded.description,
                 description_en = excluded.description_en,
                 notes = excluded.notes, color = excluded.color,
                 images = excluded.images, published = excluded.published,
                 updated_at = CURRENT_TIMESTAMP""",
            (
                p["id"],
                p["brand"],
                p["name"],
                p["family"],
                p["occasion"],
                description,
                description_en,
                json.dumps(p.get("notes", []), ensure_ascii=False),
                p.get("color") or "ffe9e4da",
                json.dumps(p.get("images", []), ensure_ascii=False),
                0 if p.get("published") is False else 1,
            ),
        )
        db.execute("DELETE FROM offers WHERE perfume_id = ?", (p["id"],))
        for offer in p.get("offers", []):
            db.execute(
                """INSERT INTO offers
                   (id, perfume_id, shop_id, shop_name, size, price, available,
                    published, confirmed, channel, contact, stock)
                   VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)""",
                (
                    offer["id"],
                    p["id"],
                    _shop_id(db, offer),
                    offer["shop"],
                    offer["size"],
                    offer["price"],
                    1 if offer.get("available") is True else 0,
                    0 if offer.get("published") is False else 1,
                    offer.get("confirmed") or "",
                    offer.get("channel") or "",
                    offer.get("contact") or "",
                ),
            )


def import_catalog(db, path):
    items = json.loads(Path(path).read_text(encoding="utf-8"))
    import_items(db, items)


def _perfume_dict(db, row):
    offers = []
    for o in db.execute(
        """SELECT o.* FROM offers o WHERE o.perfume_id = ? AND o.published = 1
           ORDER BY o.rowid""",
        (row["id"],),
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
    return {
        "id": row["id"],
        "brand": row["brand"],
        "name": row["name"],
        "family": row["family"],
        "occasion": row["occasion"],
        "description": row["description"],
        "descriptionEn": row["description_en"],
        "notes": json.loads(row["notes"] or "[]"),
        "color": row["color"],
        "images": json.loads(row["images"] or "[]"),
        "published": bool(row["published"]),
        "offers": offers,
    }


def query_catalog(db, q="", family="", occasion="", max_price=None,
                  limit=None, offset=0):
    """Published catalog with optional search/filter/pagination."""
    where = ["p.published = 1"]
    params = []
    if q:
        like = f"%{q.strip().lower()}%"
        where.append("(lower(p.name) LIKE ? OR lower(p.brand) LIKE ?)")
        params += [like, like]
    if family and family != "All":
        where.append("p.family = ?")
        params.append(family)
    if occasion and occasion != "All":
        where.append("p.occasion = ?")
        params.append(occasion)
    if max_price is not None:
        where.append(
            """EXISTS (SELECT 1 FROM offers o WHERE o.perfume_id = p.id
                       AND o.published = 1 AND o.available = 1 AND o.price <= ?)"""
        )
        params.append(max_price)
    clause = " AND ".join(where)
    total = db.execute(
        f"SELECT COUNT(*) FROM perfumes p WHERE {clause}", params
    ).fetchone()[0]
    effective_limit = -1 if limit is None else max(0, limit)
    rows = db.execute(
        f"SELECT p.* FROM perfumes p WHERE {clause} ORDER BY p.rowid LIMIT ? OFFSET ?",
        [*params, effective_limit, max(0, offset)],
    ).fetchall()
    return [_perfume_dict(db, row) for row in rows], total
