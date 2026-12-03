"""Lazy, cached AWS client/resource factories.

Centralizing boto3 construction keeps credential resolution and client tuning in
one place. In AWS, boto3 picks up the EC2 instance profile (IAM role)
automatically; no keys are ever passed in code.

Every client shares one botocore ``Config`` so retries (with backoff), timeouts
and the connection pool are consistent. Clients are cached per process, so the
underlying HTTP connections are reused across requests.
"""

from __future__ import annotations

from functools import lru_cache
from typing import Any

import boto3
from botocore.config import Config

from app.core.config import settings


@lru_cache
def client_config() -> Config:
    return Config(
        region_name=settings.AWS_REGION,
        retries={"mode": settings.AWS_RETRY_MODE, "max_attempts": settings.AWS_MAX_ATTEMPTS},
        connect_timeout=settings.AWS_CONNECT_TIMEOUT,
        read_timeout=settings.AWS_READ_TIMEOUT,
        max_pool_connections=settings.AWS_MAX_POOL_CONNECTIONS,
    )


@lru_cache
def s3_client() -> Any:
    return boto3.client("s3", region_name=settings.AWS_REGION, config=client_config())


@lru_cache
def dynamodb_resource() -> Any:
    kwargs: dict[str, Any] = {"region_name": settings.AWS_REGION, "config": client_config()}
    if settings.DYNAMODB_ENDPOINT_URL:
        kwargs["endpoint_url"] = settings.DYNAMODB_ENDPOINT_URL
    return boto3.resource("dynamodb", **kwargs)


@lru_cache
def secrets_client() -> Any:
    return boto3.client("secretsmanager", region_name=settings.AWS_REGION, config=client_config())
