"""Scently backend package.

Layers (see ARCHITECTURE.md):
  web.py     HTTP routing / JSON / CORS
  domain.py  business flows (auth, sample requests, reviews, wishlist)
  catalog.py catalog import + query/assembly
  db.py      SQLite connection, schema v2, legacy migration
  security.py passwords, key hashing, signed tokens
  errors.py  ApiError
"""
