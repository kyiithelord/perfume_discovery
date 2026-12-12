"""Database layer: connection, normalized schema (v2), and the legacy
v1 -> v2 migration (v1 stored each perfume as a single JSON payload).

Tables
------
users              registered customers / shop accounts / admins
shops              partner shops (offers reference them)
perfumes           catalog entries (columns, not blobs)
offers             per-shop sample offers (FK to perfume + shop)
sample_requests    sample orders (customer <-> shop business flow)
request_status_history  every status transition, for timelines/audit
reviews            post-completion reviews (one per customer+perfume)
wishlist_items     server-synced saved perfumes
shop_access        hashed shop dashboard keys (one active key per shop)
"""

import sqlite3

SCHEMA = """
CREATE TABLE IF NOT EXISTS users (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    email TEXT NOT NULL UNIQUE COLLATE NOCASE,
    name TEXT NOT NULL,
    shop_id INTEGER REFERENCES shops(id) ON DELETE SET NULL,
    password_hash TEXT NOT NULL,
    role TEXT NOT NULL DEFAULT 'customer'
        CHECK (role IN ('customer', 'shop', 'admin')),
    created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE TABLE IF NOT EXISTS shops (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    name TEXT NOT NULL UNIQUE,
    channel TEXT NOT NULL DEFAULT '',
    contact TEXT NOT NULL DEFAULT '',
    verified INTEGER NOT NULL DEFAULT 0,
    created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE TABLE IF NOT EXISTS perfumes (
    id TEXT PRIMARY KEY,
    owner_shop_id INTEGER REFERENCES shops(id) ON DELETE SET NULL,
    brand TEXT NOT NULL,
    name TEXT NOT NULL,
    family TEXT NOT NULL,
    occasion TEXT NOT NULL,
    description TEXT NOT NULL DEFAULT '',
    description_en TEXT NOT NULL DEFAULT '',
    notes TEXT NOT NULL DEFAULT '[]',
    color TEXT NOT NULL DEFAULT 'ffe9e4da',
    images TEXT NOT NULL DEFAULT '[]',
    published INTEGER NOT NULL DEFAULT 1,
    created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE TABLE IF NOT EXISTS offers (
    id TEXT PRIMARY KEY,
    perfume_id TEXT NOT NULL REFERENCES perfumes(id) ON DELETE CASCADE,
    shop_id INTEGER REFERENCES shops(id) ON DELETE SET NULL,
    shop_name TEXT NOT NULL,
    size TEXT NOT NULL,
    price INTEGER NOT NULL CHECK (price > 0),
    available INTEGER NOT NULL DEFAULT 0,
    published INTEGER NOT NULL DEFAULT 1,
    confirmed TEXT NOT NULL DEFAULT '',
    channel TEXT NOT NULL DEFAULT '',
    contact TEXT NOT NULL DEFAULT '',
    stock INTEGER,
    created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    UNIQUE (perfume_id, shop_name, size)
);
CREATE TABLE IF NOT EXISTS sample_requests (
    id TEXT PRIMARY KEY,
    owner_key TEXT NOT NULL,
    user_id INTEGER REFERENCES users(id) ON DELETE SET NULL,
    nonce TEXT NOT NULL,
    perfume_id TEXT REFERENCES perfumes(id) ON DELETE SET NULL,
    offer_id TEXT REFERENCES offers(id) ON DELETE SET NULL,
    perfume_name TEXT NOT NULL,
    shop_id INTEGER REFERENCES shops(id) ON DELETE SET NULL,
    shop_name TEXT NOT NULL,
    size TEXT NOT NULL,
    price INTEGER NOT NULL,
    contact TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT 'pending'
        CHECK (status IN ('pending','confirmed','declined','cancelled','completed')),
    created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    UNIQUE (owner_key, nonce)
);
CREATE TABLE IF NOT EXISTS request_status_history (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    request_id TEXT NOT NULL REFERENCES sample_requests(id) ON DELETE CASCADE,
    from_status TEXT,
    to_status TEXT NOT NULL,
    actor TEXT NOT NULL,
    created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE TABLE IF NOT EXISTS reviews (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    perfume_id TEXT NOT NULL REFERENCES perfumes(id) ON DELETE CASCADE,
    user_id INTEGER REFERENCES users(id) ON DELETE SET NULL,
    owner_key TEXT NOT NULL,
    author_name TEXT NOT NULL DEFAULT 'Guest',
    rating INTEGER NOT NULL CHECK (rating BETWEEN 1 AND 5),
    title TEXT NOT NULL DEFAULT '',
    body TEXT NOT NULL DEFAULT '',
    direction TEXT NOT NULL DEFAULT 'customer_to_perfume'
        CHECK (direction IN ('customer_to_perfume', 'shop_to_requester')),
    request_id TEXT REFERENCES sample_requests(id) ON DELETE CASCADE,
    shop_id INTEGER REFERENCES shops(id) ON DELETE SET NULL,
    created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    UNIQUE (owner_key, perfume_id)
);
CREATE TABLE IF NOT EXISTS wishlist_items (
    owner_key TEXT NOT NULL,
    user_id INTEGER REFERENCES users(id) ON DELETE CASCADE,
    perfume_id TEXT NOT NULL REFERENCES perfumes(id) ON DELETE CASCADE,
    created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY (owner_key, perfume_id)
);
CREATE TABLE IF NOT EXISTS shop_access (
    shop_id INTEGER PRIMARY KEY REFERENCES shops(id) ON DELETE CASCADE,
    key_hash TEXT NOT NULL UNIQUE
);
CREATE TABLE IF NOT EXISTS request_messages (
    id INTEGER PRIMARY KEY,
    request_id TEXT NOT NULL REFERENCES sample_requests(id) ON DELETE CASCADE,
    sender TEXT NOT NULL CHECK (sender IN ('customer', 'shop')),
    body TEXT NOT NULL,
    created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE INDEX IF NOT EXISTS idx_request_messages ON request_messages(request_id, id);
CREATE TABLE IF NOT EXISTS promotions (
    shop_id INTEGER NOT NULL REFERENCES shops(id) ON DELETE CASCADE,
    code TEXT NOT NULL,
    percent INTEGER NOT NULL CHECK (percent BETWEEN 1 AND 99),
    PRIMARY KEY (shop_id, code)
);
CREATE TABLE IF NOT EXISTS crash_events (
    fingerprint TEXT PRIMARY KEY,
    type TEXT NOT NULL,
    count INTEGER NOT NULL,
    last_seen TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS sessions (
    id TEXT PRIMARY KEY,
    user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    refresh_hash TEXT NOT NULL UNIQUE,
    expires_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS email_outbox (
    id INTEGER PRIMARY KEY,
    request_id TEXT NOT NULL REFERENCES sample_requests(id) ON DELETE CASCADE,
    recipient TEXT NOT NULL,
    subject TEXT NOT NULL,
    body TEXT NOT NULL,
    sent_at TEXT
);
CREATE TABLE IF NOT EXISTS review_reports (
    review_id INTEGER NOT NULL REFERENCES reviews(id) ON DELETE CASCADE,
    owner_key TEXT NOT NULL,
    PRIMARY KEY (review_id, owner_key)
);
CREATE INDEX IF NOT EXISTS idx_perfumes_family ON perfumes(family, occasion, published);
CREATE INDEX IF NOT EXISTS idx_offers_perfume ON offers(perfume_id, available, published);
CREATE INDEX IF NOT EXISTS idx_requests_owner ON sample_requests(owner_key, status);
CREATE INDEX IF NOT EXISTS idx_requests_shop ON sample_requests(shop_id, status);
CREATE INDEX IF NOT EXISTS idx_reviews_perfume ON reviews(perfume_id, created_at);
"""

SCHEMA_VERSION = 2


def connect(path):
    db = sqlite3.connect(path)
    db.row_factory = sqlite3.Row
    db.execute("PRAGMA foreign_keys = ON")
    db.execute("PRAGMA journal_mode = WAL")
    return db


def _tables(db):
    return {
        row[0]
        for row in db.execute(
            "SELECT name FROM sqlite_master WHERE type = 'table'"
        )
    }


def _columns(db, table):
    return [row[1] for row in db.execute(f"PRAGMA table_info({table})")]


def init_db(db):
    """Create the v2 schema, migrating a legacy v1 database in place."""
    tables = _tables(db)
    if "perfumes" in tables and "payload" in _columns(db, "perfumes"):
        if "legacy_perfumes" not in tables:
            db.execute("ALTER TABLE perfumes RENAME TO legacy_perfumes")
        if "sample_requests" in tables and "legacy_sample_requests" not in tables:
            db.execute(
                "ALTER TABLE sample_requests RENAME TO legacy_sample_requests"
            )
        if "shop_access" in tables and "legacy_shop_access" not in tables:
            db.execute("ALTER TABLE shop_access RENAME TO legacy_shop_access")
        db.commit()
    db.executescript(SCHEMA)
    if "users" in _tables(db) and "shop_id" not in _columns(db, "users"):
        db.execute(
            "ALTER TABLE users ADD COLUMN shop_id INTEGER "
            "REFERENCES shops(id) ON DELETE SET NULL"
        )
        db.commit()
    if "perfumes" in _tables(db) and "owner_shop_id" not in _columns(
        db, "perfumes"
    ):
        db.execute(
            "ALTER TABLE perfumes ADD COLUMN owner_shop_id INTEGER "
            "REFERENCES shops(id) ON DELETE SET NULL"
        )
        db.commit()
    if "reviews" in _tables(db):
        cols = _columns(db, "reviews")
        if "direction" not in cols:
            db.execute(
                "ALTER TABLE reviews ADD COLUMN direction TEXT NOT NULL "
                "DEFAULT 'customer_to_perfume'"
            )
        if "request_id" not in cols:
            db.execute(
                "ALTER TABLE reviews ADD COLUMN request_id TEXT "
                "REFERENCES sample_requests(id) ON DELETE CASCADE"
            )
        if "shop_id" not in cols:
            db.execute(
                "ALTER TABLE reviews ADD COLUMN shop_id INTEGER "
                "REFERENCES shops(id) ON DELETE SET NULL"
            )
        db.execute(
            "CREATE UNIQUE INDEX IF NOT EXISTS idx_reviews_request "
            "ON reviews(request_id) WHERE request_id IS NOT NULL"
        )
        db.commit()
    if "shops" in _tables(db) and "verified" not in _columns(db, "shops"):
        db.execute(
            "ALTER TABLE shops ADD COLUMN verified INTEGER NOT NULL DEFAULT 0"
        )
        db.commit()
    if "offers" in _tables(db) and "stock" not in _columns(db, "offers"):
        db.execute("ALTER TABLE offers ADD COLUMN stock INTEGER")
        db.commit()
    for table, column, datatype in (
        ("shops", "loyalty_discount", "INTEGER NOT NULL DEFAULT 0"),
        ("sample_requests", "loyalty_used", "INTEGER NOT NULL DEFAULT 0"),
        ("shops", "notification_email", "TEXT NOT NULL DEFAULT ''"),
        ("perfumes", "photo_license", "TEXT NOT NULL DEFAULT ''"),
        ("reviews", "hidden", "INTEGER NOT NULL DEFAULT 0"),
        ("reviews", "shop_reply", "TEXT NOT NULL DEFAULT ''"),
        ("sample_requests", "promo_code", "TEXT NOT NULL DEFAULT ''"),
        ("sample_requests", "discount", "INTEGER NOT NULL DEFAULT 0"),
        ("sample_requests", "reserved_stock", "INTEGER NOT NULL DEFAULT 0"),
    ):
        if column not in _columns(db, table):
            db.execute(f"ALTER TABLE {table} ADD COLUMN {column} {datatype}")
    if "legacy_perfumes" in _tables(db):
        _migrate_legacy(db)
    db.execute(f"PRAGMA user_version = {SCHEMA_VERSION}")
    db.commit()


def _migrate_legacy(db):
    import json

    from .catalog import import_items

    with db:
        items = [
            json.loads(row[0])
            for row in db.execute("SELECT payload FROM legacy_perfumes ORDER BY rowid")
        ]
        if items:
            import_items(db, items)
        tables = _tables(db)
        if "legacy_shop_access" in tables:
            for row in db.execute("SELECT shop, key_hash FROM legacy_shop_access"):
                db.execute(
                    "INSERT OR IGNORE INTO shops(name) VALUES (?)", (row[0],)
                )
                shop_id = db.execute(
                    "SELECT id FROM shops WHERE name = ?", (row[0],)
                ).fetchone()[0]
                db.execute(
                    """INSERT OR REPLACE INTO shop_access(shop_id, key_hash)
                       VALUES (?, ?)""",
                    (shop_id, row[1]),
                )
        if "legacy_sample_requests" in tables:
            for row in db.execute(
                "SELECT * FROM legacy_sample_requests ORDER BY rowid"
            ):
                perfume = db.execute(
                    "SELECT id FROM perfumes WHERE name = ? LIMIT 1",
                    (row["perfume"],),
                ).fetchone()
                perfume_id = perfume[0] if perfume else None
                shop = db.execute(
                    "SELECT id FROM shops WHERE name = ?", (row["shop"],)
                ).fetchone()
                shop_id = shop[0] if shop else None
                offer_id = None
                if perfume_id and shop_id:
                    offer = db.execute(
                        """SELECT id FROM offers WHERE perfume_id = ?
                           AND shop_id = ? AND size = ? AND price = ? LIMIT 1""",
                        (perfume_id, shop_id, row["size"], row["price"]),
                    ).fetchone()
                    offer_id = offer[0] if offer else None
                db.execute(
                    """INSERT OR IGNORE INTO sample_requests
                       (id, owner_key, user_id, nonce, perfume_id, offer_id,
                        perfume_name, shop_id, shop_name, size, price, contact,
                        status, created_at)
                       VALUES (?, ?, NULL, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)""",
                    (
                        row["id"],
                        "device:" + row["owner"],
                        row["nonce"],
                        perfume_id,
                        offer_id,
                        row["perfume"],
                        shop_id,
                        row["shop"],
                        row["size"],
                        row["price"],
                        row["contact"],
                        row["status"],
                        row["created_at"],
                    ),
                )
                db.execute(
                    """INSERT INTO request_status_history
                       (request_id, from_status, to_status, actor)
                       VALUES (?, NULL, ?, 'migration')""",
                    (row["id"], row["status"]),
                )
        db.execute("DROP TABLE IF EXISTS legacy_sample_requests")
        db.execute("DROP TABLE IF EXISTS legacy_shop_access")
        db.execute("DROP TABLE IF EXISTS legacy_perfumes")
