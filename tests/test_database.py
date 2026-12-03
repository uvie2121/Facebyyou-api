"""DynamoDB service-layer tests against moto (an in-process AWS emulator).

These exercise the real boto3 calls in app/services/database.py against tables
created from app/services/dynamodb_schema.py, so key schemas, GSIs, pagination
and ordering are verified, not mocked away.
"""

from __future__ import annotations

from collections.abc import Iterator
from datetime import UTC, datetime, timedelta

import pytest
from moto import mock_aws

from app.core.config import settings
from app.models.schemas import AdminRole, AdminUser, AIFeedback
from app.services import aws, cleanup, database
from app.services.dynamodb_schema import TABLES
from tests.test_api import make_result

USER = "user-abc"
OTHER = "user-other"


def _clear_client_caches() -> None:
    for factory in (aws.client_config, aws.dynamodb_resource, aws.s3_client, aws.secrets_client):
        factory.cache_clear()


@pytest.fixture
def ddb(monkeypatch: pytest.MonkeyPatch) -> Iterator[None]:
    monkeypatch.setenv("AWS_ACCESS_KEY_ID", "testing")
    monkeypatch.setenv("AWS_SECRET_ACCESS_KEY", "testing")
    monkeypatch.setenv("AWS_DEFAULT_REGION", settings.AWS_REGION)
    monkeypatch.setattr(settings, "DYNAMODB_ENDPOINT_URL", None)
    _clear_client_caches()
    with mock_aws():
        aws.s3_client().create_bucket(Bucket=settings.S3_UPLOAD_BUCKET)
        database.create_tables()
        yield
    _clear_client_caches()


def _put(table_name: str, item: dict) -> None:
    aws.dynamodb_resource().Table(table_name).put_item(Item=item)


def _count(table_name: str) -> int:
    return aws.dynamodb_resource().Table(table_name).scan(Select="COUNT")["Count"]


def test_create_tables_matches_schema_and_is_idempotent(ddb) -> None:
    client = aws.dynamodb_resource().meta.client
    for spec in TABLES:
        desc = client.describe_table(TableName=spec.table_name)["Table"]
        assert {k["AttributeName"] for k in desc["KeySchema"]} == {
            k for k in (spec.hash_key, spec.range_key) if k
        }
        assert {i["IndexName"] for i in desc.get("GlobalSecondaryIndexes", [])} == {
            i.name for i in spec.indexes
        }
    ttl = client.describe_time_to_live(TableName=settings.DYNAMODB_SESSIONS_TABLE)
    assert ttl["TimeToLiveDescription"]["AttributeName"] == "ttl"

    database.create_tables()  # second run must not fail


def test_list_analyses_returns_newest_first(ddb) -> None:
    base = datetime(2026, 1, 1, tzinfo=UTC)
    # analysis_id ordering deliberately disagrees with created_at ordering.
    for analysis_id, days in (("zzz", 0), ("aaa", 2), ("mmm", 1)):
        result = make_result().model_copy(
            update={
                "user_id": USER,
                "analysis_id": analysis_id,
                "created_at": base + timedelta(days=days),
                "ai_feedback": AIFeedback(
                    glam_type="g",
                    strengths=[],
                    improvements=[f"imp-{analysis_id}"],
                    recommendations=[],
                ),
            }
        )
        database.save_analysis(result)

    assert [a.analysis_id for a in database.list_analyses(USER, limit=2)] == ["aaa", "mmm"]
    feedback = database.get_last_user_feedback(USER)
    assert feedback == {"improvements": ["imp-aaa"], "recommendations": []}
    assert database.get_last_user_feedback(OTHER) is None


def test_get_admin_by_email_uses_index(ddb) -> None:
    database.create_admin_user(
        AdminUser(
            user_id="admin-1",
            email="ops@facebyyou.ai",
            role=AdminRole.ADMIN,
            created_at=datetime.now(UTC),
        )
    )
    found = database.get_admin_by_email("ops@facebyyou.ai")
    assert found is not None and found.user_id == "admin-1"
    assert database.get_admin_by_email("nobody@facebyyou.ai") is None


def test_purge_user_data_removes_only_that_user(ddb) -> None:
    now = datetime.now(UTC).isoformat()
    for uid in (USER, OTHER):
        _put(settings.DYNAMODB_USERS_TABLE, {"user_id": uid})
        _put(
            settings.DYNAMODB_ANALYSES_TABLE,
            {"user_id": uid, "analysis_id": f"a-{uid}", "created_at": now},
        )
        _put(settings.DYNAMODB_SESSIONS_TABLE, {"session_id": f"s-{uid}", "user_id": uid})
        _put(settings.DYNAMODB_IMAGES_TABLE, {"image_id": f"i-{uid}", "user_id": uid})
        _put(
            settings.DYNAMODB_ANALYTICS_TABLE,
            {"event_id": f"e-{uid}", "user_id": uid, "timestamp": now},
        )
        _put(settings.DYNAMODB_AUDIT_TABLE, {"audit_id": f"au-{uid}", "entity_id": uid})
        aws.s3_client().put_object(
            Bucket=settings.S3_UPLOAD_BUCKET, Key=f"uploads/{uid}/x.jpg", Body=b"x"
        )

    database.purge_user_data(USER)

    for spec in TABLES:
        if spec.settings_attr == "DYNAMODB_ADMIN_TABLE":
            continue
        assert _count(spec.table_name) == 1, spec.table_name
    keys = aws.s3_client().list_objects_v2(Bucket=settings.S3_UPLOAD_BUCKET).get("Contents", [])
    assert [k["Key"] for k in keys] == [f"uploads/{OTHER}/x.jpg"]


def test_paginated_scans_return_every_item(ddb, monkeypatch: pytest.MonkeyPatch) -> None:
    for i in range(7):
        _put(settings.DYNAMODB_USERS_TABLE, {"user_id": f"u{i}", "email": f"u{i}@x.io"})

    real_table = database._table

    def small_pages(name: str):
        table = real_table(name)
        original_scan = table.scan
        table.scan = lambda **kw: original_scan(Limit=2, **kw)
        return table

    monkeypatch.setattr(database, "_table", small_pages)
    assert len(database.get_all_users()) == 7
    assert database.get_platform_aggregates()["total_users"] == 7


def test_pending_deletions_query_status_index(ddb, monkeypatch: pytest.MonkeyPatch) -> None:
    expired = (datetime.now(UTC) - timedelta(days=1)).isoformat()
    future = (datetime.now(UTC) + timedelta(days=5)).isoformat()
    _put(
        settings.DYNAMODB_USERS_TABLE,
        {"user_id": "gone", "status": "PENDING_DELETION", "deletion_scheduled_at": expired},
    )
    _put(
        settings.DYNAMODB_USERS_TABLE,
        {"user_id": "grace", "status": "PENDING_DELETION", "deletion_scheduled_at": future},
    )
    _put(settings.DYNAMODB_USERS_TABLE, {"user_id": "active", "status": "ACTIVE"})

    purged: list[str] = []
    monkeypatch.setattr(cleanup.database, "purge_user_data", purged.append)
    monkeypatch.setattr(cleanup.firebase_auth, "delete_user", lambda _uid: None)
    cleanup.process_pending_deletions()
    assert purged == ["gone"]


def test_readiness_reports_dynamodb_state(ddb, client, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(settings, "GIT_SHA", "abc123")
    ok = client.get("/api/v1/health/ready")
    assert ok.status_code == 200
    assert ok.json()["build"] == "abc123"

    aws.dynamodb_resource().meta.client.delete_table(TableName=settings.DYNAMODB_USERS_TABLE)
    failing = client.get("/api/v1/health/ready")
    assert failing.status_code == 503
    assert failing.json()["status"] == "unavailable"
