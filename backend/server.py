"""Scently API entry point (CLI + server).

Run behind HTTPS outside development. Set SCENTLY_SECRET in production
and SCENTLY_ORIGIN to the Flutter web origin.
"""

import argparse
import json
import os
import sys
import sqlite3
from pathlib import Path
from urllib.parse import urlsplit
from getpass import getpass
from contextlib import closing
from http.server import ThreadingHTTPServer

from scently import catalog, domain, release
from scently.db import connect, init_db
from scently.errors import ApiError
from scently.security import DEV_SECRET, secret
from scently.web import make_handler


def main(argv=None):
    os.umask(0o077)
    parser = argparse.ArgumentParser()
    parser.add_argument("--db", default=os.environ.get("SCENTLY_DB", str(Path(__file__).resolve().with_name("scently.sqlite3"))))
    commands = parser.add_subparsers(dest="command", required=True)
    serve = commands.add_parser("serve")
    serve.add_argument("--host", default="127.0.0.1")
    serve.add_argument("--port", type=int, default=8787)
    serve.add_argument(
        "--origin",
        default=os.environ.get("SCENTLY_ORIGIN", "http://localhost:8080"),
    )
    load = commands.add_parser("import")
    load.add_argument("catalog")
    commands.add_parser("requests")
    commands.add_parser("audit-catalog")
    loyalty = commands.add_parser("loyalty")
    loyalty.add_argument("shop")
    loyalty.add_argument("discount", type=int, help="MMK per credit; 0 disables redemption")
    promotion = commands.add_parser("promotion")
    promotion.add_argument("shop")
    promotion.add_argument("code")
    promotion.add_argument("percent", type=int, help="1–99 discount percent; use 0 to remove")

    commands.add_parser("maintenance")
    backup = commands.add_parser("backup")
    backup.add_argument("destination")
    restore = commands.add_parser("restore-check")
    restore.add_argument("snapshot")
    restore.add_argument("destination")
    update = commands.add_parser("status")
    update.add_argument("id")
    update.add_argument(
        "value", choices=("confirmed", "declined", "cancelled", "completed")
    )
    shop_key = commands.add_parser(
        "shop-key", help="Create or replace a shop access key"
    )
    shop_key.add_argument("shop")
    create_user = commands.add_parser(
        "create-user", help="Create a customer/shop/admin user"
    )
    create_user.add_argument("email")
    create_user.add_argument("name")
    create_user.add_argument(
        "role", nargs="?", default="customer",
        choices=("customer", "shop", "admin"),
    )
    password = commands.add_parser("set-password", help="Change an existing account password as the server operator")
    password.add_argument("email")
    args = parser.parse_args(argv)
    production = os.getenv("SCENTLY_ENV") == "production"
    if production and args.command == "serve":
        origin = urlsplit(args.origin)
        if (len(secret()) < 43 or not os.getenv("SCENTLY_SECRET") or not origin.hostname
                or origin.scheme != "https" or origin.username or origin.path or origin.query or origin.fragment
                or origin.hostname in ("localhost", "127.0.0.1") or "*" in args.origin):
            parser.error("Production requires a random SCENTLY_SECRET and exactly one HTTPS web origin.")
    try:
        if args.command in ("backup", "restore-check"):
            source = Path(args.db if args.command == "backup" else args.snapshot).resolve()
            dest = Path(args.destination)
            with closing(sqlite3.connect(source.as_uri() + "?mode=ro", uri=True)) as original:
                dest.touch(mode=0o600, exist_ok=False)
                try:
                    with closing(sqlite3.connect(dest)) as copy:
                        original.backup(copy)
                        if copy.execute("PRAGMA integrity_check").fetchone()[0] != "ok":
                            raise ValueError("Snapshot failed integrity check.")
                        copy.execute("SELECT COUNT(*) FROM sample_requests").fetchone()
                except Exception:
                    dest.unlink()
                    raise
            print(dest)
            return 0
        with closing(connect(args.db)) as db, db:
            init_db(db)
            if args.command == "maintenance":
                with db:
                    domain.expire_requests(db)
                release.send_pending(db)
            elif args.command == "loyalty":
                if not 0 <= args.discount <= 1_000_000:
                    raise ValueError("Set a discount between 0 and 1,000,000 MMK.")
                if not db.execute("UPDATE shops SET loyalty_discount=? WHERE name=? AND verified=1",
                                  (args.discount, args.shop)).rowcount:
                    raise ValueError("Verified shop not found.")
            elif args.command == "promotion":
                shop = db.execute("SELECT id FROM shops WHERE name=? AND verified=1", (args.shop,)).fetchone()
                code = args.code.strip().upper()
                if not shop or not code.isascii() or not code.isalnum() or not 1 <= len(code) <= 32 or not 0 <= args.percent <= 99:
                    raise ValueError("Choose a verified shop, alphanumeric code and percent from 0 to 99.")
                if args.percent:
                    db.execute("""INSERT INTO promotions VALUES (?, ?, ?)
                                 ON CONFLICT(shop_id,code) DO UPDATE SET percent=excluded.percent""",
                               (shop["id"], code, args.percent))
                else:
                    db.execute("DELETE FROM promotions WHERE shop_id=? AND code=?", (shop["id"], code))
            elif args.command == "audit-catalog":
                release.audit_catalog(db)
                print("Catalog data checks passed. Confirm photo rights separately.")
            elif args.command == "import":
                catalog.import_catalog(db, args.catalog)
            elif args.command == "requests":
                for row in db.execute(
                    f"SELECT {domain.PUBLIC_REQUEST}, contact FROM sample_requests "
                    "ORDER BY rowid DESC"
                ):
                    print(json.dumps(dict(row), ensure_ascii=False))
            elif args.command == "shop-key":
                shop = args.shop.strip()
                if not shop:
                    parser.error("Enter the shop name used in the catalog.")
                print(domain.create_shop_key(db, shop))
            elif args.command == "status":
                domain.admin_set_status(db, args.id, args.value)
            elif args.command == "set-password":
                email = args.email.strip().lower()
                if not db.execute("SELECT 1 FROM users WHERE email=?", (email,)).fetchone():
                    raise ApiError(404, "Account not found. Check the email and database path.")
                new_password = getpass("New password: ")
                if new_password != getpass("Confirm new password: "):
                    raise ApiError(400, "Passwords do not match.")
                domain.update_password(db, email, new_password, verify_current=False)
                print("Password updated. Sign in again with the new password.")
            elif args.command == "create-user":
                result = domain.register_user(
                    db,
                    {
                        "email": args.email,
                        "name": args.name,
                        "password": getpass("Password: "),
                    },
                )
                if args.role != "customer":
                    db.execute(
                        "UPDATE users SET role = ? WHERE email = ?",
                        (args.role, args.email.lower()),
                    )
                print(json.dumps(result["user"], ensure_ascii=False))
    except (ApiError, ValueError, OSError, sqlite3.Error) as error:
        print(f"Error: {error}", file=sys.stderr)
        return 1
    if args.command == "serve":
        if secret() == DEV_SECRET:
            print(
                "WARNING: SCENTLY_SECRET is not set; using the development "
                "secret. Set it before any real deployment.",
                file=sys.stderr,
            )
        with ThreadingHTTPServer(
            (args.host, args.port), make_handler(args.db, args.origin)
        ) as server:
            print(f"Scently API at http://{args.host}:{args.port}", flush=True)
            server.serve_forever()
    return 0


if __name__ == "__main__":
    sys.exit(main())
