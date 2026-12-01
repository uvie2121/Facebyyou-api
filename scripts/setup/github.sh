#!/usr/bin/env bash
# Configure GitHub for the delivery pipeline: environments, variables and
# branch protection (docs/DEVOPS.md §10.6). Needs a repository ADMIN:
#
#   gh auth login                      # as a repo admin
#   scripts/setup/github.sh <reviewer-login> [<reviewer-login> ...]
#
# Reviewers are the GitHub users allowed to approve production deploys.
# Re-running is safe: everything is created or overwritten in place.
#
# Dev values are the dev account's Terraform outputs (not secrets). Prod values
# are only set when provided, after the prod account exists:
#   PROD_ACCOUNT_ID=123456789012 PROD_API_BASE_URL=https://api.example.com \
#     scripts/setup/github.sh <reviewer-login>
set -euo pipefail

REPO="${REPO:-uvie2121/Facebyyou-api}"
REGION="${AWS_REGION:-us-east-1}"
DEV_ACCOUNT="708761843741"
DEV_API_BASE_URL="${DEV_API_BASE_URL:-http://facebyyou-dev-alb-1740543872.us-east-1.elb.amazonaws.com}"
PROD_ACCOUNT_ID="${PROD_ACCOUNT_ID:-}"
PROD_API_BASE_URL="${PROD_API_BASE_URL:-}"

[ "$#" -ge 1 ] || {
  echo "usage: $0 <production-reviewer-login> [...]" >&2
  exit 2
}
for bin in gh jq; do
  command -v "$bin" >/dev/null || {
    echo "missing required tool: $bin" >&2
    exit 1
  }
done

admin="$(gh api "repos/$REPO" --jq .permissions.admin)"
[ "$admin" = "true" ] || {
  echo "The logged-in GitHub account ($(gh api user --jq .login)) is not an admin of $REPO." >&2
  echo "Ask the repository owner to run this script." >&2
  exit 1
}

reviewers="[]"
for login in "$@"; do
  id="$(gh api "users/$login" --jq .id)"
  reviewers="$(jq --argjson id "$id" '. + [{type: "User", id: $id}]' <<<"$reviewers")"
done

# environment NAME [REVIEWERS_JSON]: only `main` may deploy; optional reviewers.
environment() {
  local name="$1" rv="${2:-[]}"
  jq -n --argjson rv "$rv" '{
      deployment_branch_policy: {protected_branches: false, custom_branch_policies: true},
      reviewers: $rv,
      prevent_self_review: false
    }' | gh api -X PUT "repos/$REPO/environments/$name" --input - >/dev/null
  gh api -X POST "repos/$REPO/environments/$name/deployment-branch-policies" \
    -f name=main -f type=branch >/dev/null 2>&1 || true # already present
  echo "environment $name: ok"
}

var() { # var NAME VALUE [ENV]
  if [ -n "${3:-}" ]; then
    gh variable set "$1" --repo "$REPO" --env "$3" --body "$2"
  else
    gh variable set "$1" --repo "$REPO" --body "$2"
  fi
}

environment dev
environment dev-infra
environment production "$reviewers"

dev_role() { echo "arn:aws:iam::$DEV_ACCOUNT:role/facebyyou-dev-$1"; }
DEV_ECR="$DEV_ACCOUNT.dkr.ecr.$REGION.amazonaws.com/facebyyou-api"

# Repository-wide
var AWS_REGION "$REGION"
var DEV_TF_PLAN_ROLE_ARN "$(dev_role gha-tf-plan)"
var DEV_DEPLOY_ROLE_ARN "$(dev_role gha-deploy)"
var DEV_ECR_REPOSITORY_URI "$DEV_ECR"
var DEV_ECR_PULL_ROLE_ARN "$(dev_role gha-ecr-pull)"

# dev / dev-infra
var AWS_DEPLOY_ROLE_ARN "$(dev_role gha-deploy)" dev
var ECR_REPOSITORY_URI "$DEV_ECR" dev
var API_BASE_URL "$DEV_API_BASE_URL" dev
var SNS_TOPIC_ARN "arn:aws:sns:$REGION:$DEV_ACCOUNT:facebyyou-dev-alarms" dev
var TF_APPLY_ROLE_ARN "$(dev_role gha-tf-apply)" dev-infra

# production (only once the prod account exists)
if [ -n "$PROD_ACCOUNT_ID" ] && [ -n "$PROD_API_BASE_URL" ]; then
  prod_role() { echo "arn:aws:iam::$PROD_ACCOUNT_ID:role/facebyyou-prod-$1"; }
  var PROD_TF_PLAN_ROLE_ARN "$(prod_role gha-tf-plan)"
  var AWS_DEPLOY_ROLE_ARN "$(prod_role gha-deploy)" production
  var ECR_REPOSITORY_URI "$PROD_ACCOUNT_ID.dkr.ecr.$REGION.amazonaws.com/facebyyou-api" production
  var API_BASE_URL "$PROD_API_BASE_URL" production
  var SNS_TOPIC_ARN "arn:aws:sns:$REGION:$PROD_ACCOUNT_ID:facebyyou-prod-alarms" production
  var TF_APPLY_ROLE_ARN "$(prod_role gha-tf-apply)" production
  echo "production variables: ok"
else
  echo "production variables: skipped (set PROD_ACCOUNT_ID and PROD_API_BASE_URL once prod exists)."
  echo "  Until then, release and terraform workflows run dev only."
fi

# Branch protection on main: PR + 1 approval + green CI, no force pushes.
jq -n '{
    required_status_checks: {
      strict: true,
      contexts: [
        "Python (lint, types, tests)",
        "Docker build",
        "Terraform (fmt, validate, mocked plan)",
        "Shell scripts (shellcheck)"
      ]
    },
    enforce_admins: false,
    required_pull_request_reviews: {required_approving_review_count: 1},
    restrictions: null,
    allow_force_pushes: false,
    allow_deletions: false
  }' | gh api -X PUT "repos/$REPO/branches/main/protection" --input - >/dev/null
echo "branch protection on main: ok"
echo "Done. Merge the open DevOps PR to build the image and deploy dev."
