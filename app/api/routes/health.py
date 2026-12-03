"""Health endpoints used by the load balancer, deploy scripts and smoke tests.

- ``/health`` is a dependency-free liveness probe. The ALB uses it, so a brief
  DynamoDB problem does not mark every instance unhealthy at once.
- ``/health/ready`` also verifies DynamoDB is reachable with the instance's IAM
  role. The deploy script gates the blue/green switch on it.
"""

from __future__ import annotations

import asyncio

from fastapi import APIRouter
from fastapi.responses import JSONResponse

from app import __version__
from app.core.config import settings
from app.core.logging import get_logger
from app.models.schemas import HealthResponse
from app.services.aws import dynamodb_resource

router = APIRouter()
logger = get_logger(__name__)

READINESS_TIMEOUT_SECONDS = 3.0


def _health(status: str = "ok") -> HealthResponse:
    return HealthResponse(
        status=status,
        service=settings.PROJECT_NAME,
        environment=settings.ENVIRONMENT,
        version=__version__,
        build=settings.GIT_SHA,
    )


@router.get("/health", response_model=HealthResponse, summary="Liveness probe")
async def health() -> HealthResponse:
    return _health()


def _check_dynamodb() -> None:
    # A point read of a key that never exists: cheap, and exercises IAM + network.
    dynamodb_resource().Table(settings.DYNAMODB_USERS_TABLE).get_item(
        Key={"user_id": "__readiness_probe__"}
    )


@router.get(
    "/health/ready",
    response_model=HealthResponse,
    summary="Readiness probe (checks DynamoDB connectivity)",
    responses={503: {"model": HealthResponse}},
)
async def ready():
    try:
        await asyncio.wait_for(
            asyncio.to_thread(_check_dynamodb), timeout=READINESS_TIMEOUT_SECONDS
        )
    except Exception as exc:  # noqa: BLE001 - any failure means "not ready"
        logger.error("Readiness check failed", extra={"error": repr(exc)})
        return JSONResponse(status_code=503, content=_health("unavailable").model_dump())
    return _health()
