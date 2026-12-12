# Scently release guide

Production uses a lead generation model. Customers ask shops for samples. Shops handle payment, delivery and refunds. Password reset and email verification are out of scope. Existing app sessions from before the refresh-token change require one new sign-in.

## Catalog and shop approval

1. Get the current stock, size and MMK price from each shop. Obtain the retailer's or rights holder's permission for each photo.
2. Supply a JSON array in the same shape as `backend/demo_catalog.json`. For each release perfume, add a `photo_license` field referencing the written permission, and use licensed HTTPS image URLs or shop-uploaded photo URLs. Add numeric `stock` and unique stable IDs on each offer. Store rights records privately. The reference helps staff find them.
3. Import the catalog and sign in as an admin. In **Account → Scently admin → Shops**, approve the real shops and set each shop's notification email. Check shop identity, including any shop previously created under the same name. Shop listings start as drafts and unapproved shops cannot publish. Verify rights before publishing through **Catalog**.
4. Run `audit-catalog`. It checks for at least 30 published perfumes, two verified shops, photo references, stock and shop notification emails. It cannot certify photo ownership, stock accuracy or shop identity. Production starts with an empty DB and the production Flutter build does not display bundled demo photos.

Catalog imports replace the operator-managed catalog and leave shop-created listings alone. Treat a stock count in an import as the currently sellable count after existing reservations. Avoid changing an offer ID while bookings reference it.

## Host the app and API

Copy `backend/.env.production.example` to `backend/.env.production`. Use a real domain, its exact HTTPS origin, an SMTP provider with STARTTLS, and a strong unique secret from `python3 -c 'import secrets; print(secrets.token_urlsafe(48))'`. Keep the env file private. Point DNS at the host and open TCP ports 80 and 443. The API uses the internal Docker network and Caddy terminates TLS. Use these commands from the repo root on the host.

```bash
flutter pub get
flutter build web --dart-define-from-file=config/production.local.json
docker compose --env-file backend/.env.production -f backend/docker-compose.production.yml up -d --build
docker compose --env-file backend/.env.production -f backend/docker-compose.production.yml exec api \
  python3 server.py create-user ops@example.com 'Scently Ops' admin
```

Create `config/production.local.json` from the example with your real HTTPS `/api` URL and privacy contact. Use the same production flag for staging and substitute a staging hostname and SMTP sandbox. For development use `config/development.json`.

To import a real catalog, copy it into the API container, then run `python3 server.py import /tmp/catalog.json` there. Run `python3 server.py audit-catalog` there once the shops are approved.

The worker checks pending requests and the email queue every minute. Requests expire after 48 hours and return reserved stock. The shop receives a new-request email at its configured address. Status emails go to the request's email or, for a phone-only request from a signed-in customer, the account email. Guests with only a phone number can view updates in the app. Use a staging mailbox to verify both deliveries before launch. SMTP retries can produce duplicate mail if a provider accepts a message before a worker stops.

Shop promotion and credit values are off until a verified shop agrees to them. Configure them in the API container with `python3 server.py promotion '<shop name>' '<code>' <percent>` and `python3 server.py loyalty '<shop name>' <MMK-per-credit>`. A completed request earns one shop credit, and a pending or confirmed redemption reserves one credit. One reward or promotion applies per request. These values change the sample quote; shops collect payment directly.

The backup worker creates a daily SQLite snapshot on its separate volume using the SQLite backup API and restores it to a fresh temporary file for an integrity check. Set up protected off-host copies, a retention schedule, and backups for the uploads volume as well. Rehearse replacing the database on a staging instance with its matching uploads. To perform a manual drill, run `python3 backend/server.py restore-check <snapshot> <new-temporary-db>`. This command never writes over an existing destination.

## Privacy and Android release

- Add your operator name, support email and actual retention schedule to the policy before making `/privacy.html` public. Review `/terms.html` with the shops. `/delete-account.html` provides account deletion by password on the web. The app also has deletion in Account.
- Publish the web privacy and deletion URLs in Play Console. Complete the Data safety declaration based on the deployed configuration.
- Finish Android SDK setup. Create or supply your upload keystore and chosen production application ID. Copy `android/key.properties.example` to `android/key.properties`, and keep it and the keystore private. Run `flutter build appbundle --dart-define-from-file=config/production.local.json` to create the signed AAB. Verify install and splash on an Android device before uploading.
- To enable crash reporting, set `SCENTLY_CRASH_REPORTS=true` on the backend and in the HTTPS build config. **Scently admin → Diagnostics** then shows error type, fingerprint, count and last occurrence. The reporter sends no exception text, raw stack traces or account IDs. Web hosting logs and IP processing should still be covered by the deployment's privacy policy.

## Verify the demo locally

```bash
python3 -m venv .venv
source .venv/bin/activate
python3 -m pip install -r backend/requirements.txt
python3 -m unittest discover -s backend/tests -t backend -v
flutter analyze
flutter test
```
