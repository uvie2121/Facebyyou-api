#!/usr/bin/env bash
# Blue/green deploy of the FaceByYou API container on one EC2 host.
#
# Installed to /usr/local/bin/facebyyou-deploy by the EC2 bootstrap (user_data)
# and invoked by GitHub Actions through SSM Run Command. Runs as root.
#
#   facebyyou-deploy <image-tag>   deploy that tag from this environment's ECR repo
#   facebyyou-deploy --refresh     re-render config/secrets and redeploy the current tag
#
# Flow: render config -> pull image -> start it on the idle colour (blue=8001,
# green=8002) -> wait for /api/v1/health/ready -> switch the Nginx upstream
# (graceful reload) -> stop the old colour. If the new colour never becomes
# ready it is stopped, the old colour keeps serving, and we exit non-zero.
set -euo pipefail

# shellcheck source=/dev/null
source /etc/facebyyou/host.env # ENVIRONMENT AWS_REGION ECR_REPOSITORY_URI PARAM_PREFIX APP_SECRET_ID FIREBASE_SECRET_ID API_LOG_GROUP

STATE_DIR=/etc/facebyyou
SHARE_DIR=/usr/local/share/facebyyou
READY_TIMEOUT_SECONDS="${READY_TIMEOUT_SECONDS:-240}"
DRAIN_SECONDS="${DRAIN_SECONDS:-15}"
APP_UID=1001 # 'appuser' inside the image (see Dockerfile)

log() { echo "[facebyyou-deploy] $(date -u +%FT%TZ) $*"; }
die() {
  log "ERROR: $*" >&2
  exit 1
}

exec 9>/run/facebyyou-deploy.lock
flock -w 600 9 || die "another deploy is still running"

case "${1:-}" in
  --refresh)
    TAG="$(cat "$STATE_DIR/current_tag" 2>/dev/null || true)"
    [ -n "$TAG" ] || die "--refresh: nothing deployed yet"
    ;;
  "" | -h | --help)
    sed -n '2,14p' "$0"
    exit 2
    ;;
  *) TAG="$1" ;;
esac
[[ "$TAG" =~ ^[A-Za-z0-9._-]{1,128}$ ]] || die "invalid image tag: $TAG"
IMAGE="$ECR_REPOSITORY_URI:$TAG"

# --- 1. Configuration: SSM parameters (non-secret) + Secrets Manager -------- #
render_config() {
  local params secrets tmp
  params="$(aws ssm get-parameters-by-path --region "$AWS_REGION" \
    --path "$PARAM_PREFIX/config/" --recursive --with-decryption \
    --query 'Parameters[].{k:Name,v:Value}' --output json |
    jq 'map({key: (.k | split("/") | last), value: .v}) | from_entries')"

  secrets="$(aws secretsmanager get-secret-value --region "$AWS_REGION" \
    --secret-id "$APP_SECRET_ID" --query SecretString --output text)" ||
    die "app secret $APP_SECRET_ID has no value; set it (see docs/DEVOPS.md)"
  echo "$secrets" | jq -e 'type == "object"' >/dev/null ||
    die "app secret $APP_SECRET_ID must be a JSON object"

  tmp="$(mktemp "$STATE_DIR/app.env.XXXXXX")"
  chmod 600 "$tmp"
  # Secrets override parameters on key collisions. GIT_SHA is baked into the image.
  jq -rn --argjson p "$params" --argjson s "$secrets" \
    '($p + $s) | del(.GIT_SHA) | to_entries[] | "\(.key)=\(.value)"' >"$tmp"
  mv -f "$tmp" "$STATE_DIR/app.env"

  tmp="$(mktemp "$STATE_DIR/firebase.json.XXXXXX")"
  aws secretsmanager get-secret-value --region "$AWS_REGION" \
    --secret-id "$FIREBASE_SECRET_ID" --query SecretString --output text >"$tmp" ||
    die "firebase secret $FIREBASE_SECRET_ID has no value; set it (see docs/DEVOPS.md)"
  jq -e '.type == "service_account"' "$tmp" >/dev/null ||
    die "firebase secret is not a service-account JSON document"
  chown "$APP_UID:$APP_UID" "$tmp"
  chmod 400 "$tmp"
  mv -f "$tmp" "$STATE_DIR/firebase.json"
}

log "deploying $IMAGE (environment=$ENVIRONMENT)"
render_config

# --- 2. Pull image ----------------------------------------------------------- #
aws ecr get-login-password --region "$AWS_REGION" |
  docker login --username AWS --password-stdin "${ECR_REPOSITORY_URI%%/*}" >/dev/null
docker pull --quiet "$IMAGE"

# --- 3. Start on the idle colour --------------------------------------------- #
ACTIVE="$(cat "$STATE_DIR/active_color" 2>/dev/null || echo none)"
if [ "$ACTIVE" = blue ]; then NEW=green; else NEW=blue; fi
if [ "$NEW" = blue ]; then PORT=8001; else PORT=8002; fi

printf 'IMAGE=%s\nPORT=%s\n' "$IMAGE" "$PORT" >"$STATE_DIR/$NEW.env"
systemctl restart "facebyyou-api@$NEW"

log "waiting up to ${READY_TIMEOUT_SECONDS}s for $NEW on :$PORT to become ready"
deadline=$((SECONDS + READY_TIMEOUT_SECONDS))
until curl -fsS -m 5 "http://127.0.0.1:$PORT/api/v1/health/ready" >/dev/null 2>&1; do
  if [ "$SECONDS" -ge "$deadline" ] || ! systemctl is-active --quiet "facebyyou-api@$NEW"; then
    log "new container failed readiness; last logs:"
    journalctl -u "facebyyou-api@$NEW" -n 50 --no-pager || true
    systemctl stop "facebyyou-api@$NEW" || true
    die "deploy of $TAG aborted; $ACTIVE colour left serving"
  fi
  sleep 3
done

# --- 4. Switch traffic -------------------------------------------------------- #
tmp="$(mktemp /etc/nginx/conf.d/.upstream.XXXXXX)"
printf 'upstream facebyyou_api {\n    server 127.0.0.1:%s;\n    keepalive 16;\n}\n' "$PORT" >"$tmp"
chmod 644 "$tmp"
mv -f "$tmp" /etc/nginx/conf.d/facebyyou-upstream.conf
install -m 644 "$SHARE_DIR/nginx-api.conf" /etc/nginx/conf.d/facebyyou.conf
nginx -t -q
systemctl reload nginx

echo "$NEW" >"$STATE_DIR/active_color"
echo "$TAG" >"$STATE_DIR/current_tag"
systemctl enable --quiet "facebyyou-api@$NEW"
log "traffic switched to $NEW ($TAG)"

# --- 5. Retire the old colour ------------------------------------------------ #
if [ "$ACTIVE" != none ] && [ "$ACTIVE" != "$NEW" ]; then
  sleep "$DRAIN_SECONDS" # let in-flight requests on the old upstream finish
  systemctl disable --quiet --now "facebyyou-api@$ACTIVE" || true
fi

# Keep recently used images for fast rollback; drop the rest.
docker image prune -af --filter "until=168h" >/dev/null || true
log "deploy of $TAG complete"
