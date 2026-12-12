"""Release operations: notifications, catalog audit, and admin controls."""
import json
import os
import re
import smtplib
import ssl
from email.message import EmailMessage
from urllib.parse import urlsplit

from .errors import ApiError

EMAIL = re.compile(r"[^\s@,]+@[^\s@,]+\.[^\s@,]+")


def enqueue_notice(db, request_id, status):
    row = db.execute(
        """SELECT r.contact, r.perfume_name, r.shop_name, u.email AS customer_email,
                  s.notification_email,
                  (SELECT email FROM users WHERE shop_id=r.shop_id AND role='shop'
                   ORDER BY id LIMIT 1) AS shop_email
           FROM sample_requests r LEFT JOIN users u ON u.id=r.user_id
           LEFT JOIN shops s ON s.id=r.shop_id WHERE r.id=?""",
        (request_id,),
    ).fetchone()
    recipient = (row["notification_email"] or row["shop_email"]) if status == "pending" else (
        row["contact"] if EMAIL.fullmatch(row["contact"]) else row["customer_email"]
    )
    if not recipient or not EMAIL.fullmatch(recipient):
        return
    subject = "New Scently sample request" if status == "pending" else "Scently sample request update"
    body = f"Sample: {row['perfume_name']}\nShop: {row['shop_name']}\nRequest: {request_id}\nStatus: {status}\n\nOpen Scently to view the request."
    db.execute(
        "INSERT INTO email_outbox(request_id, recipient, subject, body) VALUES (?, ?, ?, ?)",
        (request_id, recipient, subject, body),
    )


def send_pending(db):
    host, sender = os.getenv("SCENTLY_SMTP_HOST"), os.getenv("SCENTLY_SMTP_FROM")
    if not host or not sender:
        raise ValueError("Set SCENTLY_SMTP_HOST and SCENTLY_SMTP_FROM.")
    rows = db.execute("SELECT * FROM email_outbox WHERE sent_at IS NULL ORDER BY id LIMIT 100").fetchall()
    if not rows:
        return 0
    context = ssl.create_default_context()
    with smtplib.SMTP(host, int(os.getenv("SCENTLY_SMTP_PORT", "587")), timeout=20) as client:
        client.starttls(context=context)
        if os.getenv("SCENTLY_SMTP_USER"):
            client.login(os.environ["SCENTLY_SMTP_USER"], os.environ["SCENTLY_SMTP_PASSWORD"])
        for row in rows:
            message = EmailMessage()
            message["From"], message["To"], message["Subject"] = sender, row["recipient"], row["subject"]
            message.set_content(row["body"])
            client.send_message(message)
            with db:
                db.execute("UPDATE email_outbox SET sent_at=CURRENT_TIMESTAMP, recipient='', body='' WHERE id=?", (row["id"],))
    return len(rows)


def release_photos(images):
    return bool(images) and all(
        (urlsplit(image).scheme == "https" and urlsplit(image).hostname)
        or re.fullmatch(r"/uploads/[a-f0-9]{32}\.(webp|png|jpg|gif)", image)
        for image in images
    )


def audit_catalog(db):
    """Reject demo content and incomplete inventory. Rights require human review."""
    perfumes = list(db.execute("SELECT * FROM perfumes WHERE published=1"))
    shops = set()
    if len(perfumes) < 30:
        raise ValueError("At least 30 published perfumes are required.")
    for p in perfumes:
        images = json.loads(p["images"])
        offers = list(db.execute(
            """SELECT o.*, s.verified, s.notification_email FROM offers o
               JOIN shops s ON s.id=o.shop_id WHERE o.perfume_id=? AND o.published=1""",
            (p["id"],),
        ))
        if (not release_photos(images)
                or not p["photo_license"].strip()):
            raise ValueError(f"{p['id']}: HTTPS photos and a rights reference are required.")
        if not offers or any(not o["verified"] or o["stock"] is None or o["stock"] < 0
                             or not EMAIL.fullmatch(o["notification_email"]) for o in offers):
            raise ValueError(f"{p['id']}: verified shop, notification email and stock required.")
        shops.update(o["shop_id"] for o in offers)
    if len(shops) < 2:
        raise ValueError("At least two verified shops with published offers are required.")


def admin_data(db, section):
    queries = {
        "diagnostics": "SELECT * FROM crash_events ORDER BY last_seen DESC LIMIT 200",
        "shops": "SELECT id, name, verified, notification_email FROM shops ORDER BY verified, name",
        "catalog": "SELECT id, brand, name, published, photo_license FROM perfumes ORDER BY name",
        "requests": "SELECT id, perfume_name, shop_name, status, created_at FROM sample_requests ORDER BY rowid DESC LIMIT 200",
        "reviews": """SELECT r.id, r.author_name, r.body, r.rating, r.hidden,
                      (SELECT COUNT(*) FROM review_reports WHERE review_id=r.id) AS reports
                      FROM reviews r ORDER BY reports DESC, r.id DESC LIMIT 200""",
    }
    if section not in queries:
        raise ApiError(404, "Unknown admin section.")
    return [dict(row) for row in db.execute(queries[section])]


def admin_change(db, section, data):
    record_id, enabled = data.get("id"), data.get("enabled")
    if type(enabled) is not bool or type(record_id) not in (int, str):
        raise ApiError(400, "Supply an ID and a boolean enabled value.")
    if section == "shops":
        email = data.get("notification_email", "")
        if email and (not isinstance(email, str) or not EMAIL.fullmatch(email)):
            raise ApiError(400, "Enter a valid notification email.")
        result = db.execute(
            """UPDATE shops SET verified=?, notification_email=COALESCE(NULLIF(?,''),notification_email)
               WHERE id=?""", (enabled, email, record_id)
        )
    elif section == "catalog":
        if enabled and db.execute(
            """SELECT 1 FROM perfumes p JOIN shops s ON p.owner_shop_id=s.id
               WHERE p.id=? AND s.verified=0""", (record_id,)
        ).fetchone():
            raise ApiError(403, "Approve the shop before publishing its catalog.")
        license_ref = data.get("photo_license")
        if license_ref is not None and (not isinstance(license_ref, str) or len(license_ref) > 400):
            raise ApiError(400, "Photo rights reference is too long.")
        if enabled and os.getenv("SCENTLY_ENV") == "production":
            p = db.execute("SELECT images, photo_license FROM perfumes WHERE id=?", (record_id,)).fetchone()
            if p is None or not release_photos(json.loads(p["images"])) or not (license_ref or p["photo_license"]).strip():
                raise ApiError(400, "Add licensed photos and their rights reference before publishing.")
        result = db.execute(
            "UPDATE perfumes SET published=?, photo_license=COALESCE(?, photo_license) WHERE id=?",
            (enabled, license_ref, record_id),
        )
    elif section == "reviews":
        result = db.execute("UPDATE reviews SET hidden=? WHERE id=?", (not enabled, record_id))
    else:
        raise ApiError(404, "Unknown admin action.")
    if not result.rowcount:
        raise ApiError(404, "Record not found.")
    return admin_data(db, section)
