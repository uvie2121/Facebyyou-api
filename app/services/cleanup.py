from datetime import UTC, datetime

from boto3.dynamodb.conditions import Key
from firebase_admin import auth as firebase_auth

from app.core.config import settings
from app.core.logging import get_logger
from app.services import database
from app.services.dynamodb_schema import USERS_BY_STATUS

logger = get_logger(__name__)


def process_pending_deletions():
    """Scans for users whose 30-day grace period has elapsed and hard-deletes them."""
    logger.info("Running scheduled task: checking for expired user accounts")

    table = database.dynamodb_resource().Table(settings.DYNAMODB_USERS_TABLE)

    # Query the sparse status GSI instead of scanning the whole users table.
    now = datetime.now(UTC)
    start_key = None

    while True:
        query_args = {
            "IndexName": USERS_BY_STATUS,
            "KeyConditionExpression": Key("status").eq("PENDING_DELETION"),
        }
        if start_key:
            query_args["ExclusiveStartKey"] = start_key
        response = table.query(**query_args)

        for user in response.get("Items", []):
            user_id = user.get("user_id")
            scheduled_str = user.get("deletion_scheduled_at")

            if not user_id or not scheduled_str:
                continue

            scheduled_date = datetime.fromisoformat(scheduled_str)

            if now >= scheduled_date:
                logger.info("Retention window elapsed; purging user", extra={"user_id": user_id})
                try:
                    firebase_auth.delete_user(user_id)
                except Exception as e:
                    logger.warning(
                        "Firebase user delete failed or already deleted",
                        extra={"user_id": user_id, "error": str(e)},
                    )

                database.purge_user_data(user_id)
                logger.info("Purged user", extra={"user_id": user_id})

        start_key = response.get("LastEvaluatedKey")
        if not start_key:
            break
