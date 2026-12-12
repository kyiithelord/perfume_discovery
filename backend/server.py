"""Scently API entry point (CLI + server).

Run behind HTTPS outside development. Set SCENTLY_SECRET in production
and SCENTLY_ORIGIN to the Flutter web origin.
"""

import argparse
import json
import os
import sys
from contextlib import closing
from http.server import ThreadingHTTPServer

from scently import catalog, domain
from scently.db import connect, init_db
from scently.errors import ApiError
from scently.security import DEV_SECRET, secret
from scently.web import make_handler


def main(argv=None):
    os.umask(0o077)
    parser = argparse.ArgumentParser()
    parser.add_argument("--db", default="backend/scently.sqlite3")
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
    create_user.add_argument("password")
    create_user.add_argument("name")
    create_user.add_argument(
        "role", nargs="?", default="customer",
        choices=("customer", "shop", "admin"),
    )
    args = parser.parse_args(argv)
    try:
        with closing(connect(args.db)) as db, db:
            init_db(db)
            if args.command == "import":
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
            elif args.command == "create-user":
                result = domain.register_user(
                    db,
                    {
                        "email": args.email,
                        "name": args.name,
                        "password": args.password,
                    },
                )
                if args.role != "customer":
                    db.execute(
                        "UPDATE users SET role = ? WHERE email = ?",
                        (args.role, args.email.lower()),
                    )
                print(json.dumps(result["user"], ensure_ascii=False))
    except ApiError as error:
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
