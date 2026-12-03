# DynamoDB tables. Shapes mirror app/services/dynamodb_schema.py (keep in sync);
# GSIs come from the application's real access patterns:
#   users.status-index               pending-deletion sweep (cleanup.py)
#   analyses.user_id-created_at-index history / trends, newest first
#   sessions|images.user_id-index     account purge
#   analytics.user_id-timestamp-index account purge, per-user activity
#   audit-logs.entity_id-index        account purge
#   admin-users.email-index           admin lookup by email
#
# All tables: on-demand capacity (spiky, low-volume traffic; no capacity
# planning or throttling from under-provisioning), encryption at rest
# (AWS-managed KMS key), point-in-time recovery. prevent_destroy blocks
# accidental deletion through Terraform in every environment.

locals {
  tables = {
    users = {
      hash_key  = "user_id"
      range_key = null
      gsis      = [{ name = "status-index", hash_key = "status", range_key = null }]
      ttl       = null
    }
    analyses = {
      hash_key  = "user_id"
      range_key = "analysis_id"
      gsis      = [{ name = "user_id-created_at-index", hash_key = "user_id", range_key = "created_at" }]
      ttl       = null
    }
    sessions = {
      hash_key  = "session_id"
      range_key = null
      gsis      = [{ name = "user_id-index", hash_key = "user_id", range_key = null }]
      ttl       = "ttl"
    }
    images = {
      hash_key  = "image_id"
      range_key = null
      gsis      = [{ name = "user_id-index", hash_key = "user_id", range_key = null }]
      ttl       = null
    }
    analytics = {
      hash_key  = "event_id"
      range_key = null
      gsis      = [{ name = "user_id-timestamp-index", hash_key = "user_id", range_key = "timestamp" }]
      ttl       = null
    }
    audit-logs = {
      hash_key  = "audit_id"
      range_key = null
      gsis      = [{ name = "entity_id-index", hash_key = "entity_id", range_key = null }]
      ttl       = null
    }
    admin-users = {
      hash_key  = "user_id"
      range_key = null
      gsis      = [{ name = "email-index", hash_key = "email", range_key = null }]
      ttl       = null
    }
  }

  # Every attribute used in a table or index key must be declared once.
  table_attributes = {
    for name, t in local.tables : name => distinct(compact(concat(
      [t.hash_key, t.range_key],
      flatten([for g in t.gsis : [g.hash_key, g.range_key]]),
    )))
  }
}

resource "aws_dynamodb_table" "this" {
  for_each = local.tables

  name                        = "${var.name_prefix}-${each.key}-${var.environment}"
  billing_mode                = "PAY_PER_REQUEST"
  hash_key                    = each.value.hash_key
  range_key                   = each.value.range_key
  deletion_protection_enabled = var.deletion_protection

  dynamic "attribute" {
    for_each = local.table_attributes[each.key]
    content {
      name = attribute.value
      type = "S"
    }
  }

  dynamic "global_secondary_index" {
    for_each = each.value.gsis
    content {
      name            = global_secondary_index.value.name
      hash_key        = global_secondary_index.value.hash_key
      range_key       = global_secondary_index.value.range_key
      projection_type = "ALL"
    }
  }

  dynamic "ttl" {
    for_each = each.value.ttl == null ? [] : [each.value.ttl]
    content {
      enabled        = true
      attribute_name = ttl.value
    }
  }

  point_in_time_recovery {
    enabled = true
  }

  server_side_encryption {
    enabled = true
  }

  tags = { Table = each.key }

  lifecycle {
    prevent_destroy = true
  }
}
