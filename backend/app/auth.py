"""Static bearer-token auth. Compared in constant time.

No default token exists: the app refuses to start without
CLIPBOARD_API_TOKEN (see config.py).
"""

import secrets

from fastapi import HTTPException, Request

from .config import settings


async def require_auth(request: Request) -> None:
    header = request.headers.get("Authorization", "")
    if not header.startswith("Bearer "):
        raise HTTPException(status_code=401, detail="unauthorized")
    token = header[len("Bearer ") :]
    if not token or not secrets.compare_digest(token, settings.api_token):
        raise HTTPException(status_code=401, detail="unauthorized")
