# Scently Architecture

Scently follows Airbnb's product model, adapted to perfume samples:

| Airbnb | Scently |
| --- | --- |
| Listings | Perfumes (normalized catalog rows) |
| Hosts | Shops (partner sample shops) |
| Guests | Customers (device guests or registered accounts) |
| Reservation | Sample request (`pending → confirmed → completed`, or `declined` / `cancelled`) |
| Reviews (guests who stayed) | Reviews (only after a **completed** sample request) |
| Wishlist | Server-synced wishlist (device or account) |
| Search filters | Server query params (`q`, `family`, `occasion`, `max_price`, pagination) + client-side filtering |
| Payments / notifications | Shops arrange payment directly. A durable email queue delivers request updates through SMTP |

## Layers

```
Flutter app (lib/)
  main.dart            UI: discover, detail, quiz, saved, about
  sample_requests.dart API client + account/request/review pages
        |  HTTPS/JSON (Bearer: user token or device key)
        v
backend/scently/web.py      HTTP routing, JSON, CORS
        v
backend/scently/domain.py   business flows (auth, requests, reviews, wishlist)
        v
backend/scently/catalog.py  catalog import + query/assembly
backend/scently/db.py       SQLite connection, schema v2, v1 migration
backend/scently/security.py PBKDF2 passwords, hashed keys, signed tokens
        v
SQLite file (dev) — schema is standard SQL; swap connect() for Postgres in production
```

Entry points: `backend/server.py` (CLI + server), `backend/docker-compose.yml` (API + volume).

## Database schema (v2, normalized)

| Table | Purpose |
| --- | --- |
| `users` | Registered accounts (`customer` / `shop` / `admin` roles), PBKDF2 password hash |
| `shops` | Partner shops; offers reference them by FK |
| `perfumes` | Catalog columns (brand, name, family, occasion, notes/images as JSON, published flag) |
| `offers` | Per-shop sample offers (FK perfume+shop, price, availability, contact) |
| `sample_requests` | Orders with snapshot fields (perfume/shop names, size, price) so history survives catalog edits |
| `request_status_history` | Every status transition (from→to, actor, time) for timelines/audit |
| `reviews` | One review per customer+perfume, gated on a completed request |
| `wishlist_items` | Saved perfumes per owner (device or user) |
| `shop_access` | Hashed shop dashboard keys (one active key per shop) |

Indexes cover catalog family/occasion search, offer price filtering, and
request lookups by owner/shop/status. `PRAGMA user_version = 2` tracks the
schema version; a v1 database (perfumes stored as JSON blobs) is migrated
in place on startup — see the migration test in `backend/tests/test_api.py`.

## Business flows

1. **Guest (device) flow** — the original flow still works unchanged: the
   app creates a random device key, hashes travel as the Bearer token, and
   requests/wishlist are owned by `device:<sha256>`.
2. **Registered user flow** — `POST /auth/register` / `POST /auth/login`
   returns a 15-minute access token and a rotating refresh token tied to a revocable database session. With it, requests, wishlist and
   reviews are owned by `user:<id>` and follow the person across devices.
   In the app: profile menu (or About) → **Log in / Sign up** when
   `SCENTLY_API_URL` is configured. Right after login the client calls
   `POST /auth/claim` with its device key, moving any guest requests,
   wishlist items and reviews into the account (idempotent) — nothing
   disappears after signing in.
3. **Sample request lifecycle**
   `pending` —(shop confirm)→ `confirmed` —(shop complete)→ `completed`;
   shop can `decline` pending requests; the customer can `cancel` pending
   or confirmed requests; the admin CLI (`status` command) can move any
   non-terminal request. Every transition writes a history row, shown in
   the request detail. Creation is idempotent via a client nonce and
   re-validates perfume/offer availability and price server-side.
4. **Review gate** — `POST /reviews` returns 403 unless the same owner has
   a **completed** request for that perfume (Airbnb's "only guests who
   stayed can review" rule). Re-posting updates your existing review.
   Two-way reviews: after completion the shop can also review the
   requester (`POST /shop/requests/{id}/review`, one per request), shown
   in the customer's request timeline dialog.
5. **Catalog publishing** — edit the catalog JSON, run
   `python3 backend/server.py import <file>` (full-sync into normalized
   tables, validated), refresh the app. Unpublished perfumes/offers are
   hidden by the API.
6. **Shop onboarding** — a shop needs admin approval before publishing. Two ways in: (a) in the app, Shop dashboard →
   **Shop account → Create a shop account** (`POST /shop/register`),
   which shows the new access key once with a Copy button and signs the
   shop straight in; or (b) the admin CLI `shop-key "<Shop Name>"` for
   shops that already exist in the catalog. Keys are stored hashed,
   issuing a new one invalidates the old. Shops sign in with either the
   access key or their account token to confirm/decline/complete requests.

## API

| Method & path | Auth | Description |
| --- | --- | --- |
| `GET /health` | – | `{ok, version}` |
| `GET /catalog` | – | Bare list (client-compatible), or `{items,total,limit,offset}` when search params are present |
| `POST /auth/register`, `POST /auth/login` | – | Create account / get token |
| `POST /auth/claim` | user token + `{device_key}` | Move guest device data into the account after login |
| `GET /requests`, `POST /requests` | device or user | My requests / create (idempotent) |
| `GET /requests/{id}` | owner | Request + status history |
| `POST /requests/{id}/cancel` | owner | Cancel pending/confirmed |
| `GET /shop/requests`, `POST /shop/requests` | shop key or shop-account token | Shop inbox; confirm/decline/complete |
| `POST /shop/register` | – | Create shop + owner account; access key returned **once** |
| `GET/POST /shop/products`, `PATCH/DELETE /shop/products/{id}` | shop key/token | Shop's product listings (draft → publish) |
| `POST /shop/products/{id}/publish\|unpublish`, `POST /shop/products/{id}/offers` | shop key/token | Publish flow + offer management |
| `PATCH/DELETE /shop/offers/{id}` | shop key/token | Edit/delete own offers |
| `POST /shop/requests/{id}/review` | shop key/token | Shop reviews the requester (after completion) |
| `POST /shop/photos` | shop key/token | Multipart photo upload (PNG/JPEG/WebP/GIF, ≤5 MB) → stored file URL |
| `GET /uploads/{file}` | – | Serve an uploaded product photo |
| `GET /my-reviews` | device or user | Reviews shops wrote about you |
| `POST /shop/login` | – | Shop account sign-in (token tied to the shop) |
| `GET /perfumes/{id}/reviews` | – | Average + review list |
| `POST /reviews` | device or user | Create/update review (completed-only) |
| `GET/POST/DELETE /wishlist` | device or user | Synced wishlist |

## Running

Local (Python ≥3.10, install Pillow for photo uploads):

```bash
python3 -m venv .venv
source .venv/bin/activate
python3 -m pip install -r backend/requirements.txt
python3 backend/server.py import backend/demo_catalog.json
python3 backend/server.py serve          # http://127.0.0.1:8787
flutter run -d chrome --web-port=8080 \
  --dart-define=SCENTLY_API_URL=http://127.0.0.1:8787
```

Docker:

```bash
cd backend && docker compose up --build  # API on :8787, data in a volume
```

Environment: `SCENTLY_SECRET` (token signing — **required in production**),
`SCENTLY_ORIGIN` (allowed CORS origin, default `http://localhost:8080`),
`SCENTLY_DB` (SQLite path, Docker entrypoint only).

Tests:

```bash
python3 -m unittest discover -s backend/tests -t backend -v
flutter analyze && flutter test
# or everything at once:
./scripts/test_all.sh
./scripts/dev.sh   # import demo catalog (first run) + serve
```

## Security notes & known gaps

Done: PBKDF2 password hashing, hashed device/shop keys (raw keys never
stored), HMAC-signed expiring tokens, server-side price/availability
revalidation, request-size caps, CORS origin allowlist, file permissions
via `umask 077`. Run behind HTTPS in production (the auth/request headers
are bearer credentials).

See [RELEASE.md](RELEASE.md) for Docker/HTTPS, real catalog requirements,
the SMTP worker, daily SQLite backups, production admin features, and signing.
Payments are made directly to shops. Push, email verification and password reset
are outside this release.

---

## ရှင်းပြချက် (Burmese)

Airbnb မှာ **Listing → Reservation → Review** ဆိုတဲ့ flow ရှိသလိုပဲ Scently မှာလည်း
**Perfume (listing) → Sample Request (reservation လိုမျိုး) → Shop Confirm →
Completed → Review** ဆိုတဲ့ business flow ကို တည်ဆောက်ထားပါတယ်။

- **Database:** အရင်က perfume တစ်ခုလုံးကို JSON blob အနေနဲ့ သိမ်းတဲ့ v1 schema ကနေ
  `users`, `shops`, `perfumes`, `offers`, `sample_requests`, `reviews`,
  `wishlist_items` စတဲ့ table တွေနဲ့ **normalized schema v2** ကို ပြောင်းပြီးပါပြီ။
  Database အဟောင်း (v1) ရှိရင်လည်း server စဖွင့်တာနဲ့ table အသစ်တွေထဲသို့
  အလိုအလျောက် migrate လုပ်ပေးပါတယ် (test နဲ့ စမ်းပြီးသား)။
- **Architecture:** `web` (HTTP) → `domain` (business logic) → `catalog`/`db`
  (data) → SQLite ဆိုတဲ့ layer ခွဲထားပါတယ်။ `server.py` က CLI နဲ့ server
  entry point ဖြစ်ပြီး command အဟောင်းတွေ (`import`, `serve`, `requests`,
  `status`, `shop-key`) အားလုံး အလုပ်လုပ်နေဆဲပါ။
- **Business flow:** ဧည့်သည် (device key) အနေနဲ့ရော၊ registered account
  (register/login → token) အနေနဲ့ပါ sample request ပို့နိုင်ပါတယ်။ ဆိုင်က
  Confirm/Decline လုပ်ပြီး ပြီးစီးတဲ့အခါ **Completed** လုပ်နိုင်ပါတယ်။
  Customer က Pending/Confirmed အခြေအနေမှာ Cancel လုပ်နိုင်ပါတယ်။
  Review ကိုတော့ **Completed ဖြစ်ပြီးတဲ့ customer ပဲ** ရေးခွင့်ရှိပါတယ်
  (Airbnb ရဲ့ “နေခဲ့ဖူးမှ review ရေးနိုင်” စည်းမျဉ်းအတိုင်းပါ)။
  Wishlist ကိုလည်း device မှာသာမက account မှာပါ sync လုပ်ပေးထားပါတယ်။
- **Infrastructure:** Docker compose နဲ့ deploy လုပ်နိုင်အောင်
  `backend/Dockerfile` + volume ပါထည့်ထားပါတယ်။ Production မှာ
  `SCENTLY_SECRET` သတ်မှတ်ပြီး HTTPS နောက်မှာ run ပါ။
  Payment ကို ဆိုင်က တိုက်ရိုက် စီစဉ်ပါတယ်။ Email notification အတွက် SMTP worker ကို ပြင်ဆင်ပါ။
