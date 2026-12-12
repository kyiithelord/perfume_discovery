"""Credentials and tokens.

- Passwords: PBKDF2-HMAC-SHA256 with a per-user salt (never stored plain).
- Device/shop keys: the client sends a random 64-hex key as a Bearer
  token; the database only stores its SHA-256 hash (as before).
- User sessions: compact HMAC-signed tokens (JWT-shaped):
  base64url(payload).base64url(hmac_sha256(secret, payload_b64)).
  The secret comes from SCENTLY_SECRET; without it a clearly-marked
  development default is used so local runs work out of the box.
"""

import base64
import hashlib
import hmac
import json
import os
import secrets
import time

from .errors import ApiError

DEV_SECRET = "dev-only-change-me-in-production"
PBKDF2_ITERATIONS = 120_000
TOKEN_TTL_SECONDS = 15 * 60
REFRESH_TTL_SECONDS = 30 * 24 * 3600


def secret():
    return os.environ.get("SCENTLY_SECRET") or DEV_SECRET


def hash_password(password):
    salt = secrets.token_bytes(16)
    digest = hashlib.pbkdf2_hmac(
        "sha256", password.encode(), salt, PBKDF2_ITERATIONS
    )
    return salt.hex() + "$" + digest.hex()


def verify_password(password, stored):
    try:
        salt_hex, expected = stored.split("$", 1)
        digest = hashlib.pbkdf2_hmac(
            "sha256", password.encode(), bytes.fromhex(salt_hex),
            PBKDF2_ITERATIONS,
        )
    except (ValueError, AttributeError):
        return False
    return hmac.compare_digest(digest.hex(), expected)


def hash_key(key):
    return hashlib.sha256(key.encode()).hexdigest()


def _b64encode(raw):
    return base64.urlsafe_b64encode(raw).rstrip(b"=").decode()


def _b64decode(text):
    return base64.urlsafe_b64decode(text + "=" * (-len(text) % 4))


def sign_token(user, session_id):
    payload = {
        "sub": user["id"],
        "sid": session_id,
        "email": user["email"],
        "name": user["name"],
        "role": user["role"],
        "exp": int(time.time()) + TOKEN_TTL_SECONDS,
    }
    body = _b64encode(json.dumps(payload, separators=(",", ":")).encode())
    sig = hmac.new(secret().encode(), body.encode(), hashlib.sha256).digest()
    return body + "." + _b64encode(sig)


def verify_token(token):
    """Return the payload dict, or None if invalid/expired."""
    try:
        body, sig = token.split(".", 1)
        expected = hmac.new(
            secret().encode(), body.encode(), hashlib.sha256
        ).digest()
        if not hmac.compare_digest(sig, _b64encode(expected)):
            return None
        payload = json.loads(_b64decode(body))
        if payload.get("exp", 0) < int(time.time()):
            return None
        return payload
    except Exception:
        return None


def create_session(db, user):
    session_id, refresh = secrets.token_hex(16), secrets.token_urlsafe(32)
    db.execute("DELETE FROM sessions WHERE expires_at <= ?", (int(time.time()),))
    db.execute("INSERT INTO sessions VALUES (?, ?, ?, ?)",
               (session_id, user["id"], hash_key(refresh), int(time.time()) + REFRESH_TTL_SECONDS))
    return {"token": sign_token(user, session_id), "refresh_token": refresh,
            "user": {k: user[k] for k in ("id", "email", "name", "role")}}


def rotate_session(db, refresh):
    if not isinstance(refresh, str) or not 30 <= len(refresh) <= 128:
        raise ApiError(401, "Invalid refresh token.")
    db.execute("BEGIN IMMEDIATE")
    session = db.execute(
        """SELECT u.*, s.id AS session_id FROM sessions s JOIN users u ON u.id=s.user_id
           WHERE s.refresh_hash=? AND s.expires_at>?""",
        (hash_key(refresh), int(time.time())),
    ).fetchone()
    if not session:
        raise ApiError(401, "Session expired. Sign in again.")
    db.execute("DELETE FROM sessions WHERE id=?", (session["session_id"],))
    return create_session(db, session)


def active_token(db, token):
    payload = verify_token(token)
    if not payload:
        return None
    return db.execute(
        """SELECT u.* FROM users u JOIN sessions s ON s.user_id=u.id
           WHERE u.id=? AND s.id=? AND s.expires_at>?""",
        (payload.get("sub"), payload.get("sid"), int(time.time())),
    ).fetchone()


def bearer(authorization):
    """Extract the token from an Authorization header value, or None."""
    if authorization and authorization.startswith("Bearer "):
        return authorization[7:].strip()
    return None


def resolve_owner(db, authorization):
    """Map an Authorization header to an owner identity.

    Returns (owner_key, user_row_or_None). Accepts either a signed user
    token ("user:<id>") or a 64-hex device key ("device:<sha256>"),
    which keeps the original device-only client flow working.
    """
    token = bearer(authorization)
    if token is None:
        raise ApiError(401, "Sign-in or device key required.")
    if "." in token:
        user = active_token(db, token)
        if user is None:
            raise ApiError(401, "Session expired or invalid. Please sign in again.")
        return f"user:{user['id']}", user
    import re

    if re.fullmatch(r"[a-f0-9]{64}", token):
        return "device:" + hash_key(token), None
    raise ApiError(401, "Sign-in or device key required.")
