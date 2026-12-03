"""Application configuration.

All runtime configuration is loaded from environment variables (12-factor).
In production these values are injected from AWS Secrets Manager / SSM by the
EC2 bootstrap script, never committed to source control.
"""

from __future__ import annotations

import json
from functools import lru_cache
from typing import Annotated

from pydantic import Field, field_validator
from pydantic_settings import BaseSettings, NoDecode, SettingsConfigDict


class Settings(BaseSettings):
    """Centralized, validated application settings."""

    model_config = SettingsConfigDict(
        env_file=".env",
        env_file_encoding="utf-8",
        case_sensitive=False,
        extra="ignore",
    )

    # --- App ---
    PROJECT_NAME: str = "FaceByYou API"
    ENVIRONMENT: str = Field(default="dev", description="dev | staging | production")
    DEBUG: bool = True
    API_V1_PREFIX: str = "/api/v1"
    LOG_LEVEL: str = "INFO"
    # Git commit the running image was built from (set by the Docker build).
    GIT_SHA: str = "unknown"
    KILLSWITCH_ENABLED: bool = Field(
        default=False, description="Emergency killswitch to return 503 for non-health endpoints"
    )

    # --- Security / Auth ---
    # For the MVP we verify JWTs minted by Firebase(or AWS Cognito). The secret
    # is only used for locally-issued dev tokens; in prod we validate against the
    # provider's JWKS endpoint.
    JWT_SECRET: str = "change-me-in-secrets-manager"
    JWT_ALGORITHM: str = "HS256"
    ACCESS_TOKEN_EXPIRE_MINUTES: int = 60 * 24
    COGNITO_REGION: str | None = None
    COGNITO_USER_POOL_ID: str | None = None
    COGNITO_APP_CLIENT_ID: str | None = None
    FIREBASE_WEB_API_KEY: str | None = None
    FIREBASE_ADMIN_CREDENTIALS_PATH: str | None = None

    # --- CORS ---
    # NoDecode: parsed by _split_csv below, so plain "a,b" and "*" work in .env.
    BACKEND_CORS_ORIGINS: Annotated[list[str], NoDecode] = ["*"]

    # --- AWS ---
    AWS_REGION: str = "us-east-1"
    # boto3 resolves credentials from the EC2 instance profile (IAM role) in
    # production, so we never set AWS keys here.
    # Shared botocore client tuning (retries, timeouts, connection pool).
    AWS_RETRY_MODE: str = "standard"
    AWS_MAX_ATTEMPTS: int = 5
    AWS_CONNECT_TIMEOUT: float = 3.0
    AWS_READ_TIMEOUT: float = 10.0
    AWS_MAX_POOL_CONNECTIONS: int = 20

    # --- S3 (face image / video uploads) ---
    S3_UPLOAD_BUCKET: str = "facebyyou-uploads-dev"
    S3_PRESIGNED_URL_TTL_SECONDS: int = 900
    S3_PRESIGNED_READ_URL_TTL_SECONDS: int = 3600
    MAX_UPLOAD_SIZE_MB: int = 50
    ALLOWED_UPLOAD_CONTENT_TYPES: Annotated[list[str], NoDecode] = [
        "image/jpeg",
        "image/png",
        "image/heic",
        "video/mp4",
        "video/quicktime",
    ]

    # --- DynamoDB ---
    DYNAMODB_USERS_TABLE: str = "facebyyou-users-dev"
    DYNAMODB_ANALYSES_TABLE: str = "facebyyou-analyses-dev"
    DYNAMODB_SESSIONS_TABLE: str = "facebyyou-sessions-dev"
    DYNAMODB_ADMIN_TABLE: str = "facebyyou-admin-users-dev"
    DYNAMODB_AUDIT_TABLE: str = "facebyyou-audit-logs-dev"
    DYNAMODB_IMAGES_TABLE: str = "facebyyou-images-dev"
    DYNAMODB_ANALYTICS_TABLE: str = "facebyyou-analytics-dev"
    DYNAMODB_ENDPOINT_URL: str | None = None  # set to http://localhost:8001 for local DynamoDB

    # --- AI Services (Qwen / Hosted LLM) ---
    LLM_API_URL: str = Field(
        default="http://localhost:11434/api/chat",
        validation_alias="LLM_API_URL",
        description="Endpoint URL for the hosted Qwen/LLM completion API",
    )
    LLM_MODEL_NAME: str = Field(
        default="qwen2.5:latest",
        validation_alias="LLM_MODEL_NAME",
        description="Model name/id to pass to the LLM backend",
    )
    LLM_TIMEOUT_SECONDS: int = 60
    LLM_API_KEY: str | None = Field(
        default=None,
        description="Bearer token for hosted OpenAI-compatible APIs (unset for local Ollama)",
    )

    # Backwards-compatibility aliases for local Ollama environments
    OLLAMA_API_URL: str | None = None
    OLLAMA_MODEL_NAME: str | None = None

    # --- Mixpanel ---
    MIXPANEL_PROJECT_TOKEN: str | None = None

    @field_validator("BACKEND_CORS_ORIGINS", "ALLOWED_UPLOAD_CONTENT_TYPES", mode="before")
    @classmethod
    def _split_csv(cls, v: object) -> object:
        """Allow comma-separated or JSON-list env strings for list fields."""
        if isinstance(v, str):
            if v.strip().startswith("["):
                return json.loads(v)
            return [item.strip() for item in v.split(",") if item.strip()]
        return v

    @property
    def is_production(self) -> bool:
        return self.ENVIRONMENT.lower() in {"production", "prod"}


@lru_cache
def get_settings() -> Settings:
    """Return a cached Settings instance (loaded once per process)."""
    return Settings()


settings = get_settings()
