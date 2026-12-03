"""DynamoDB table schemas: keys, global secondary indexes and TTL.

This is the Python source of truth for table *shape*, derived from the access
patterns in ``app/services/database.py`` and ``app/services/cleanup.py``. It is
used to create tables against local DynamoDB / moto (``initialize_database``) and
in tests. In AWS, tables are created by Terraform
(``infra/terraform/modules/data/dynamodb.tf``); keep the two in sync.

Index names are exported as constants so queries cannot drift from the schema.
"""

from __future__ import annotations

from dataclasses import dataclass, field

from app.core.config import settings

# GSI names used by database.py / cleanup.py queries.
USERS_BY_STATUS = "status-index"
ANALYSES_BY_USER_CREATED = "user_id-created_at-index"
SESSIONS_BY_USER = "user_id-index"
IMAGES_BY_USER = "user_id-index"
ANALYTICS_BY_USER_TIME = "user_id-timestamp-index"
AUDIT_BY_ENTITY = "entity_id-index"
ADMINS_BY_EMAIL = "email-index"


@dataclass(frozen=True)
class Index:
    name: str
    hash_key: str
    range_key: str | None = None


@dataclass(frozen=True)
class TableSpec:
    settings_attr: str  # Settings field holding the environment-specific table name
    hash_key: str
    range_key: str | None = None
    indexes: tuple[Index, ...] = field(default_factory=tuple)
    ttl_attribute: str | None = None

    @property
    def table_name(self) -> str:
        return str(getattr(settings, self.settings_attr))

    def create_table_kwargs(self) -> dict:
        """Arguments for ``dynamodb.create_table`` (on-demand billing)."""

        def key_schema(hash_key: str, range_key: str | None) -> list[dict]:
            keys = [{"AttributeName": hash_key, "KeyType": "HASH"}]
            if range_key:
                keys.append({"AttributeName": range_key, "KeyType": "RANGE"})
            return keys

        attributes = {self.hash_key, *(filter(None, [self.range_key]))}
        for index in self.indexes:
            attributes.update(filter(None, [index.hash_key, index.range_key]))

        kwargs: dict = {
            "TableName": self.table_name,
            "KeySchema": key_schema(self.hash_key, self.range_key),
            "AttributeDefinitions": [
                {"AttributeName": name, "AttributeType": "S"} for name in sorted(attributes)
            ],
            "BillingMode": "PAY_PER_REQUEST",
        }
        if self.indexes:
            kwargs["GlobalSecondaryIndexes"] = [
                {
                    "IndexName": index.name,
                    "KeySchema": key_schema(index.hash_key, index.range_key),
                    "Projection": {"ProjectionType": "ALL"},
                }
                for index in self.indexes
            ]
        return kwargs


TABLES: tuple[TableSpec, ...] = (
    TableSpec(
        "DYNAMODB_USERS_TABLE",
        hash_key="user_id",
        indexes=(Index(USERS_BY_STATUS, "status"),),
    ),
    TableSpec(
        "DYNAMODB_ANALYSES_TABLE",
        hash_key="user_id",
        range_key="analysis_id",
        indexes=(Index(ANALYSES_BY_USER_CREATED, "user_id", "created_at"),),
    ),
    TableSpec(
        "DYNAMODB_SESSIONS_TABLE",
        hash_key="session_id",
        indexes=(Index(SESSIONS_BY_USER, "user_id"),),
        ttl_attribute="ttl",
    ),
    TableSpec(
        "DYNAMODB_IMAGES_TABLE",
        hash_key="image_id",
        indexes=(Index(IMAGES_BY_USER, "user_id"),),
    ),
    TableSpec(
        "DYNAMODB_ANALYTICS_TABLE",
        hash_key="event_id",
        indexes=(Index(ANALYTICS_BY_USER_TIME, "user_id", "timestamp"),),
    ),
    TableSpec(
        "DYNAMODB_AUDIT_TABLE",
        hash_key="audit_id",
        indexes=(Index(AUDIT_BY_ENTITY, "entity_id"),),
    ),
    TableSpec(
        "DYNAMODB_ADMIN_TABLE",
        hash_key="user_id",
        indexes=(Index(ADMINS_BY_EMAIL, "email"),),
    ),
)
