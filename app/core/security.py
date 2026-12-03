"""Authentication helpers.

For the MVP we support JWT bearer tokens. Tokens are normally minted by AWS
Cognito (or Firebase Auth); this module verifies them and exposes the current
user identity to route handlers. A local HS256 path exists for development so
engineers can work without standing up Cognito.
"""

from __future__ import annotations

import ipaddress
import socket
from datetime import UTC, datetime, timedelta
from typing import Any
from urllib.parse import urlparse

import bleach
import jwt
from fastapi import Depends, HTTPException, status
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from firebase_admin import auth as firebase_auth

from app.core.config import settings
from app.models.schemas import TokenPayload

_bearer = HTTPBearer(auto_error=False)


def validate_url_ssrf(url: str) -> str:
    """
    Validates a URL against Server-Side Request Forgery (SSRF) vulnerabilities.

    - Enforces scheme in ('http', 'https').
    - Resolves hostname via DNS.
    - Blocks loopback, private networks (10/8, 172.16/12, 192.168/16), link-local /
      cloud metadata (169.254.169.254), multicast, reserved, and unspecified IPs.

    Raises ValueError if unsafe, returns the validated url string if safe.
    """
    if not url or not isinstance(url, str):
        raise ValueError("URL must be a non-empty string.")

    parsed = urlparse(url)
    scheme = parsed.scheme.lower()
    if scheme not in ("http", "https"):
        raise ValueError(f"Invalid URL scheme '{scheme}'. Only HTTP and HTTPS are permitted.")

    hostname = parsed.hostname
    if not hostname:
        raise ValueError("Invalid URL: missing hostname.")

    clean_host = hostname.strip("[]")

    try:
        addr_info = socket.getaddrinfo(
            clean_host,
            parsed.port or (443 if scheme == "https" else 80),
            proto=socket.IPPROTO_TCP,
        )
    except socket.gaierror as err:
        raise ValueError(f"Could not resolve hostname '{hostname}': {err}") from err

    for entry in addr_info:
        ip_str = entry[4][0]
        try:
            ip = ipaddress.ip_address(ip_str)
        except ValueError as err:
            raise ValueError(f"Invalid IP address resolved: {ip_str}") from err

        if ip.is_loopback:
            raise ValueError(f"SSRF blocked: Hostname resolves to loopback IP ({ip_str}).")
        if ip.is_private:
            raise ValueError(f"SSRF blocked: Hostname resolves to private IP ({ip_str}).")
        if ip.is_link_local:
            raise ValueError(f"SSRF blocked: Hostname resolves to link-local IP ({ip_str}).")
        if ip.is_multicast:
            raise ValueError(f"SSRF blocked: Hostname resolves to multicast IP ({ip_str}).")
        if ip.is_reserved:
            raise ValueError(f"SSRF blocked: Hostname resolves to reserved IP ({ip_str}).")
        if ip.is_unspecified:
            raise ValueError(f"SSRF blocked: Hostname resolves to unspecified IP ({ip_str}).")
        if str(ip).startswith("169.254."):
            raise ValueError(f"SSRF blocked: Hostname resolves to cloud metadata IP ({ip_str}).")

    return url


def sanitize_html(text: str) -> str:
    """Sanitize string input using bleach to prevent XSS attacks."""
    if not isinstance(text, str):
        return text
    return bleach.clean(text, tags=[], strip=True)



def create_access_token(subject: str, extra_claims: dict[str, Any] | None = None) -> str:
    """Mint a local development JWT (HS256). Not used when Firebase is configured."""
    now = datetime.now(UTC)
    claims: dict[str, Any] = {
        "sub": subject,
        "iat": now,
        "exp": now + timedelta(minutes=settings.ACCESS_TOKEN_EXPIRE_MINUTES),
        "iss": "facebyyou-local",
    }
    if extra_claims:
        claims.update(extra_claims)
    return jwt.encode(claims, settings.JWT_SECRET, algorithm=settings.JWT_ALGORITHM)


def _decode_token(token: str) -> TokenPayload:
    try:
        # verification against the user pool's well-known keys.
        payload = jwt.decode(
            token,
            settings.JWT_SECRET,
            algorithms=[settings.JWT_ALGORITHM],
            options={"verify_aud": False},
        )
    except jwt.ExpiredSignatureError as exc:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Token has expired",
        ) from exc
    except jwt.PyJWTError as exc:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Could not validate credentials",
        ) from exc

    subject = payload.get("sub")
    role = payload.get("role")
    if not subject:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Token missing subject",
        )
    return TokenPayload(sub=subject, email=payload.get("email"), role=role, claims=payload)


async def get_current_user(
    credentials: HTTPAuthorizationCredentials | None = Depends(_bearer),
) -> TokenPayload:
    """
    FastAPI dependency that resolves the authenticated user from a bearer token.
    Supports BOTH Firebase production tokens and local Dev tokens.
    """
    credentials_exception = HTTPException(
        status_code=status.HTTP_401_UNAUTHORIZED,
        detail="Could not validate credentials",
        headers={"WWW-Authenticate": "Bearer"},
    )

    if credentials is None or not credentials.credentials:
        raise credentials_exception
    token = credentials.credentials

    # Try Firebase (Production Flow)
    try:
        decoded_token = firebase_auth.verify_id_token(token)
        return TokenPayload(sub=decoded_token["uid"], email=decoded_token.get("email", ""))
    except Exception:
        # If Firebase rejects it, try the Local Dev Token flow
        try:
            return _decode_token(token)

        except Exception as local_error:
            # If BOTH fail, the token is truly invalid or expired
            raise credentials_exception from local_error
