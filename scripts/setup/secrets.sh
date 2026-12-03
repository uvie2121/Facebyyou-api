#!/usr/bin/env bash
# Fill an environment's secrets in AWS Secrets Manager, interactively.
#
#   AWS_PROFILE=facebyyou scripts/setup/secrets.sh dev
#   AWS_PROFILE=<prod-profile> scripts/setup/secrets.sh prod
#
# - App secret (JSON): JWT_SECRET (kept if present, generated otherwise),
#   LLM_API_URL, LLM_API_KEY, FIREBASE_WEB_API_KEY, MIXPANEL_PROJECT_TOKEN. Press Enter to
#   keep a current value. Keys that Terraform manages as plain config
#   (table/bucket names, LOG_LEVEL, ...) are removed so they cannot override it.
# - Firebase Admin credential: path to the service-account JSON downloaded
#   from Firebase console > Project settings > Service accounts.
#
# Values are read without echo and never printed. If a release is already
# running, the script offers to apply the new values (zero-downtime refresh).
set -euo pipefail

ENV="${1:-}"
case "$ENV" in
  dev) APP_SECRET="facebyyou-dev-app-config" ;;
  prod) APP_SECRET="facebyyou-prod/app-secrets" ;;
  *)
    echo "usage: $0 dev|prod" >&2
    exit 2
    ;;
esac
FIREBASE_SECRET="facebyyou-$ENV/firebase-admin"
REGION="${AWS_REGION:-us-east-1}"
export AWS_REGION="$REGION"

for bin in aws jq openssl; do
  command -v "$bin" >/dev/null || {
    echo "missing required tool: $bin" >&2
    exit 1
  }
done

account="$(aws sts get-caller-identity --query Account --output text)"
echo "AWS account $account, environment $ENV, region $REGION"
read -r -p "Continue? [y/N] " ok
[[ "$ok" =~ ^[Yy]$ ]] || exit 1

# --- App secret ------------------------------------------------------------- #
current="$(aws secretsmanager get-secret-value --secret-id "$APP_SECRET" \
  --query SecretString --output text 2>/dev/null || true)"
echo "$current" | jq -e 'type == "object"' >/dev/null 2>&1 || current='{}'

# ask KEY "description": prompt without echo; Enter keeps the current value.
ask() {
  local key="$1" desc="$2" has value
  has="$(jq -r --arg k "$key" 'if (.[$k] // "") != "" then "set" else "empty" end' <<<"$current")"
  read -r -s -p "$key ($desc) [currently $has, Enter to keep]: " value
  echo
  if [ -n "$value" ]; then
    current="$(jq --arg k "$key" --arg v "$value" '.[$k] = $v' <<<"$current")"
  fi
}

echo "AI feedback: OpenAI-compatible chat endpoint, e.g. NVIDIA:"
echo "  https://integrate.api.nvidia.com/v1/chat/completions  (key from build.nvidia.com)"
ask LLM_API_URL "AI chat endpoint URL; Enter to skip"
ask LLM_API_KEY "AI provider API key, e.g. nvapi-...; Enter to skip"
ask FIREBASE_WEB_API_KEY "Firebase web API key, used for email/password sign-in"
ask MIXPANEL_PROJECT_TOKEN "optional analytics token"

if [ "$(jq -r '.JWT_SECRET // ""' <<<"$current")" = "" ]; then
  current="$(jq --arg v "$(openssl rand -hex 32)" '.JWT_SECRET = $v' <<<"$current")"
  echo "JWT_SECRET: generated a new random value."
else
  echo "JWT_SECRET: keeping the existing value."
fi

# Plain config lives in SSM (/facebyyou/<env>/config/*); drop stale copies.
removed="$(jq -r '[keys[] | select(test("^(DYNAMODB_.*|S3_UPLOAD_BUCKET|LOG_LEVEL|AWS_REGION|ENVIRONMENT|DEBUG|BACKEND_CORS_ORIGINS|LLM_MODEL_NAME)$"))] | join(", ")' <<<"$current")"
current="$(jq 'with_entries(select(.key | test("^(DYNAMODB_.*|S3_UPLOAD_BUCKET|LOG_LEVEL|AWS_REGION|ENVIRONMENT|DEBUG|BACKEND_CORS_ORIGINS|LLM_MODEL_NAME)$") | not))' <<<"$current")"
[ -n "$removed" ] && echo "Removed keys now managed by Terraform config: $removed"

for k in LLM_API_URL FIREBASE_WEB_API_KEY; do
  [ "$(jq -r --arg k "$k" '.[$k] // ""' <<<"$current")" != "" ] ||
    echo "warning: $k is empty; the related feature will not work until it is set."
done

aws secretsmanager put-secret-value --secret-id "$APP_SECRET" \
  --secret-string "$current" --query VersionId --output text >/dev/null
echo "Saved $APP_SECRET (keys: $(jq -r 'keys | join(", ")' <<<"$current"))."

# --- Test the AI connection with the values just saved -------------------- #
llm_url="$(jq -r '.LLM_API_URL // ""' <<<"$current")"
llm_key="$(jq -r '.LLM_API_KEY // ""' <<<"$current")"
llm_model="$(aws ssm get-parameter --name "/facebyyou/$ENV/config/LLM_MODEL_NAME" \
  --query Parameter.Value --output text 2>/dev/null || true)"
if [ -n "$llm_url" ] && [ -n "$llm_model" ]; then
  code="$(curl -s -m 60 -o /dev/null -w '%{http_code}' "$llm_url" \
    -H "Content-Type: application/json" ${llm_key:+-H "Authorization: Bearer $llm_key"} \
    -d "$(jq -cn --arg m "$llm_model" '{model: $m, max_tokens: 5, messages: [{role: "user", content: "Reply OK"}]}')" || true)"
  if [ "$code" = "200" ]; then
    echo "AI connection test: OK (model $llm_model)."
  else
    echo "AI connection test: FAILED (HTTP $code, model $llm_model). The app will use generic feedback until this works."
  fi
fi

# --- Firebase Admin credential ---------------------------------------------- #
fb_versions="$(aws secretsmanager list-secret-version-ids --secret-id "$FIREBASE_SECRET" \
  --query 'Versions | length(@)' --output text)"
if [ "$fb_versions" != "0" ]; then
  read -r -p "Firebase Admin credential is already set. Replace it? [y/N] " replace
else
  replace=y
  echo "Firebase Admin credential is not set yet (the API cannot start without it)."
fi
if [[ "$replace" =~ ^[Yy]$ ]]; then
  while :; do
    read -r -p "Path to the Firebase service-account JSON: " fb_path
    fb_path="${fb_path/#\~/$HOME}"
    if [ -f "$fb_path" ] && jq -e '.type == "service_account" and (.private_key // "") != "" and (.client_email // "") != ""' "$fb_path" >/dev/null 2>&1; then
      break
    fi
    echo "That is not a Firebase service-account JSON file (needs type, private_key, client_email). Try again."
  done
  aws secretsmanager put-secret-value --secret-id "$FIREBASE_SECRET" \
    --secret-string "file://$fb_path" --query VersionId --output text >/dev/null
  echo "Saved $FIREBASE_SECRET (project $(jq -r .project_id "$fb_path"))."
fi

# --- Apply to running servers ----------------------------------------------- #
tag="$(aws ssm get-parameter --name "/facebyyou/$ENV/image_tag" --query Parameter.Value --output text 2>/dev/null || true)"
if [ -n "$tag" ] && [ "$tag" != "None" ] && [ "$tag" != "none" ]; then
  read -r -p "A release ($tag) is running. Apply the new secrets now (zero downtime)? [y/N] " now
  if [[ "$now" =~ ^[Yy]$ ]]; then
    aws ssm send-command --document-name AWS-RunShellScript \
      --targets "Key=tag:Service,Values=facebyyou-api" "Key=tag:Environment,Values=$ENV" \
      --max-concurrency 1 --max-errors 0 \
      --parameters 'commands=["/usr/local/bin/facebyyou-deploy --refresh"]' \
      --query Command.CommandId --output text
    echo "Refresh started (SSM command above)."
  fi
else
  echo "No release deployed yet; the first release will pick these up."
fi
echo "Done."
