#!/usr/bin/env bash
# Rolling deploy of an image tag to every API instance of one environment via
# SSM Run Command, followed by an end-to-end smoke test through the ALB.
# Automatically rolls back to the last known good tag on failure.
#
# Called by .github/workflows/_deploy.yml with short-lived OIDC credentials.
#
# Required env:
#   ENVIRONMENT    dev | prod                 (instance tag Environment=<value>)
#   IMAGE_TAG      image tag to deploy (the git SHA)
#   API_BASE_URL   e.g. https://api-dev.example.com
#   AWS_REGION
# Optional env:
#   SNS_TOPIC_ARN  notified when a deploy fails / is rolled back
#   SMOKE_CHECKS   number of successful health checks required (default 6)
set -euo pipefail

: "${ENVIRONMENT:?}" "${IMAGE_TAG:?}" "${API_BASE_URL:?}" "${AWS_REGION:?}"
PARAM="/facebyyou/$ENVIRONMENT/image_tag"
SMOKE_CHECKS="${SMOKE_CHECKS:-6}"
[[ "$IMAGE_TAG" =~ ^[A-Za-z0-9._-]{1,128}$ ]] || {
  echo "invalid IMAGE_TAG" >&2
  exit 2
}

log() { echo "[ssm-deploy] $*"; }
summary() { [ -n "${GITHUB_STEP_SUMMARY:-}" ] && echo "$*" >>"$GITHUB_STEP_SUMMARY" || true; }

# Run facebyyou-deploy <tag> on every instance, one at a time, stopping at the
# first failure. Returns non-zero if any instance failed or none were targeted.
run_on_fleet() {
  local tag="$1" cmd_id status targets
  cmd_id="$(aws ssm send-command \
    --region "$AWS_REGION" \
    --document-name AWS-RunShellScript \
    --targets "Key=tag:Service,Values=facebyyou-api" "Key=tag:Environment,Values=$ENVIRONMENT" \
    --max-concurrency 1 --max-errors 0 \
    --timeout-seconds 900 \
    --comment "facebyyou deploy ${tag:0:40}" \
    --parameters "$(jq -cn --arg c "/usr/local/bin/facebyyou-deploy $tag" \
      '{commands: [$c], executionTimeout: ["900"]}')" \
    --query Command.CommandId --output text)"
  log "SSM command $cmd_id: deploying $tag"
  summary "- SSM command \`$cmd_id\` → \`$tag\`"

  while :; do
    read -r status targets < <(aws ssm list-commands --region "$AWS_REGION" --command-id "$cmd_id" \
      --query 'Commands[0].[Status,TargetCount]' --output text)
    case "$status" in
      Pending | InProgress | Cancelling) sleep 10 ;;
      *) break ;;
    esac
  done

  aws ssm list-command-invocations --region "$AWS_REGION" --command-id "$cmd_id" --details \
    --query 'CommandInvocations[].{instance:InstanceId,status:Status,output:CommandPlugins[0].Output}' \
    --output json | jq -r '.[] | "::group::\(.instance) \(.status)\n\(.output)\n::endgroup::"'

  log "command status=$status targets=$targets"
  [ "$status" = "Success" ] && [ "${targets:-0}" -gt 0 ]
}

# Hit the public endpoint until SMOKE_CHECKS consecutive responses come from
# the expected build and readiness passes (covers every instance behind the ALB).
smoke_test() {
  local tag="$1" ok=0 attempt build
  for attempt in $(seq 1 40); do
    build="$(curl -fsS -m 10 "$API_BASE_URL/api/v1/health" | jq -r '.build // empty' || true)"
    if [ "$build" = "$tag" ] && curl -fsS -m 10 -o /dev/null "$API_BASE_URL/api/v1/health/ready"; then
      ok=$((ok + 1))
      [ "$ok" -ge "$SMOKE_CHECKS" ] && {
        log "smoke test passed ($ok checks)"
        return 0
      }
    else
      ok=0
      log "attempt $attempt: build='${build:-<none>}' expected '$tag'"
    fi
    sleep 5
  done
  return 1
}

notify() {
  [ -n "${SNS_TOPIC_ARN:-}" ] || return 0
  aws sns publish --region "$AWS_REGION" --topic-arn "$SNS_TOPIC_ARN" \
    --subject "FaceByYou $ENVIRONMENT deploy failed" --message "$1" >/dev/null || true
}

PREVIOUS="$(aws ssm get-parameter --region "$AWS_REGION" --name "$PARAM" \
  --query Parameter.Value --output text)"
log "environment=$ENVIRONMENT previous=$PREVIOUS new=$IMAGE_TAG"
summary "### Deploy \`$IMAGE_TAG\` → $ENVIRONMENT (previous: \`$PREVIOUS\`)"

if run_on_fleet "$IMAGE_TAG" && smoke_test "$IMAGE_TAG"; then
  aws ssm put-parameter --region "$AWS_REGION" --name "$PARAM" --value "$IMAGE_TAG" \
    --type String --overwrite >/dev/null
  summary "✅ deployed and verified; \`$PARAM\` = \`$IMAGE_TAG\`"
  exit 0
fi

log "deploy of $IMAGE_TAG failed"
if [ "$PREVIOUS" != "none" ] && [ "$PREVIOUS" != "$IMAGE_TAG" ]; then
  log "rolling back to $PREVIOUS"
  if run_on_fleet "$PREVIOUS" && smoke_test "$PREVIOUS"; then
    summary "⚠️ deploy failed; rolled back to \`$PREVIOUS\`"
    notify "Deploy of $IMAGE_TAG failed; rolled back to $PREVIOUS. Run: ${GITHUB_SERVER_URL:-}/${GITHUB_REPOSITORY:-}/actions/runs/${GITHUB_RUN_ID:-}"
  else
    summary "🚨 deploy failed AND rollback to \`$PREVIOUS\` failed; manual action required"
    notify "Deploy of $IMAGE_TAG failed and rollback to $PREVIOUS ALSO failed. Manual action required."
  fi
else
  summary "❌ deploy failed; no previous release to roll back to"
  notify "Deploy of $IMAGE_TAG failed; no previous release to roll back to."
fi
exit 1
