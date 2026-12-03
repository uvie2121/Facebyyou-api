#!/usr/bin/env bash
# Run the FaceByYou API locally without Docker.
#
# Reproduces what `docker compose up --build` gives you:
#   - Python deps from requirements.txt in a .venv          (Dockerfile: pip install)
#   - config loaded from .env                                (compose: env_file)
#   - an in-memory DynamoDB on localhost:8001                (compose: dynamodb-local)
#   - the same AWS/DynamoDB overrides the api service gets   (compose: environment)
#   - uvicorn serving app.main:app on port 8000              (Dockerfile: CMD)
#
# Two things compose does not provide but the app needs to start, added here:
#   - a local S3 (same emulator, same port) with the upload bucket created
#   - a Firebase Admin credential; if none is configured a FAKE one is generated
#     so the server boots. Use /auth/dev-login with it; real Firebase sign-in
#     needs FIREBASE_ADMIN_CREDENTIALS_PATH and FIREBASE_WEB_API_KEY in .env.
#
# Usage:
#   ./run.sh              start everything, Ctrl+C stops everything
#   ./run.sh --reload     same, with uvicorn auto-reload on code changes
#   ./run.sh --no-install skip the dependency check
#
# Overridable: HOST (127.0.0.1), PORT (8000), AWS_EMULATOR_PORT (8001), WORKERS (1)

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")"

HOST="${HOST:-127.0.0.1}"
PORT="${PORT:-8000}"
AWS_EMULATOR_PORT="${AWS_EMULATOR_PORT:-8001}"
WORKERS="${WORKERS:-1}"
RUN_DIR=".run"
VENV=".venv"
MOTO_VERSION="5.0.26" # keep in sync with requirements-dev.txt

RELOAD=0
INSTALL=1
for arg in "$@"; do
  case "$arg" in
    --reload) RELOAD=1 ;;
    --no-install) INSTALL=0 ;;
    -h | --help)
      sed -n '2,23p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "Unknown option: $arg (try --help)" >&2
      exit 2
      ;;
  esac
done

log() { printf '\033[1;36m[run.sh]\033[0m %s\n' "$*"; }
die() {
  printf '\033[1;31m[run.sh]\033[0m %s\n' "$*" >&2
  exit 1
}

port_in_use() { lsof -nP -iTCP:"$1" -sTCP:LISTEN >/dev/null 2>&1; }

# --- 1. Preflight --------------------------------------------------------- #
[ -f face_landmarker.task ] || die "face_landmarker.task is missing from the project root."
port_in_use "$PORT" && die "Port $PORT is already in use. Stop that process or set PORT=..."
port_in_use "$AWS_EMULATOR_PORT" &&
  die "Port $AWS_EMULATOR_PORT is already in use. Stop that process or set AWS_EMULATOR_PORT=..."

mkdir -p "$RUN_DIR"

# --- 2. Python environment (Dockerfile: python:3.12 + pip install) -------- #
if [ ! -x "$VENV/bin/python" ]; then
  PY=""
  for candidate in python3.12 /opt/homebrew/bin/python3.12 /usr/local/bin/python3.12; do
    if command -v "$candidate" >/dev/null 2>&1; then
      PY="$candidate"
      break
    fi
  done
  [ -n "$PY" ] || die "Python 3.12 not found. Install it (e.g. 'brew install python@3.12')."
  log "Creating $VENV with $PY"
  "$PY" -m venv "$VENV"
fi
PYTHON="$VENV/bin/python"

if [ "$INSTALL" = 1 ]; then
  # Reinstall only when requirements.txt (or the emulator pin) changes.
  want="$(cat requirements.txt | shasum | cut -d' ' -f1)-moto-$MOTO_VERSION"
  stamp="$VENV/.run-sh-stamp"
  if [ "$(cat "$stamp" 2>/dev/null || true)" != "$want" ]; then
    log "Installing dependencies (first run takes a few minutes)"
    "$PYTHON" -m pip install --quiet --disable-pip-version-check \
      -r requirements.txt "moto[server]==$MOTO_VERSION"
    echo "$want" >"$stamp"
  fi
fi

# --- 3. .env (compose: env_file) ------------------------------------------ #
if [ ! -f .env ]; then
  log "No .env found, creating one from .env.example"
  cp .env.example .env
fi

# Read a single key from .env without sourcing it; real env vars win.
env_value() {
  local key="$1"
  if [ -n "${!key:-}" ]; then
    printf '%s' "${!key}"
    return
  fi
  "$PYTHON" -c 'import sys; from dotenv import dotenv_values; print(dotenv_values(".env").get(sys.argv[1]) or "", end="")' "$key"
}

# --- 4. Environment overrides (compose: environment) ---------------------- #
EMULATOR_URL="http://127.0.0.1:$AWS_EMULATOR_PORT"
export DYNAMODB_ENDPOINT_URL="$EMULATOR_URL"
export AWS_ENDPOINT_URL_S3="$EMULATOR_URL" # not in compose: gives the app a local S3
export AWS_ACCESS_KEY_ID=local
export AWS_SECRET_ACCESS_KEY=local
export AWS_REGION=us-east-1
export AWS_DEFAULT_REGION=us-east-1
export GLOG_minloglevel=2 # Dockerfile: silence MediaPipe C++ logs
export PYTHONUNBUFFERED=1

BUCKET="$(env_value S3_UPLOAD_BUCKET)"
BUCKET="${BUCKET:-facebyyou-uploads-dev}"

# --- 5. Firebase Admin credential ----------------------------------------- #
FIREBASE_PATH="$(env_value FIREBASE_ADMIN_CREDENTIALS_PATH)"
if [ -n "$FIREBASE_PATH" ] && [ -f "$FIREBASE_PATH" ]; then
  log "Using Firebase credential: $FIREBASE_PATH"
else
  [ -n "$FIREBASE_PATH" ] && log "Firebase credential not found at '$FIREBASE_PATH'"
  FIREBASE_PATH="$PWD/$RUN_DIR/fake-firebase-credential.json"
  if [ ! -f "$FIREBASE_PATH" ]; then
    "$PYTHON" - "$FIREBASE_PATH" <<'PY'
import json
import sys

from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import rsa

key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
pem = key.private_bytes(
    serialization.Encoding.PEM,
    serialization.PrivateFormat.PKCS8,
    serialization.NoEncryption(),
).decode()
with open(sys.argv[1], "w") as fh:
    json.dump(
        {
            "type": "service_account",
            "project_id": "facebyyou-local-fake",
            "private_key_id": "0" * 40,
            "private_key": pem,
            "client_email": "local@facebyyou-local-fake.iam.gserviceaccount.com",
            "client_id": "0",
            "token_uri": "https://oauth2.googleapis.com/token",
        },
        fh,
    )
PY
    chmod 600 "$FIREBASE_PATH"
  fi
  log "Using a FAKE Firebase credential: only /auth/dev-login will work for sign-in."
fi
export FIREBASE_ADMIN_CREDENTIALS_PATH="$FIREBASE_PATH"

# --- 6. Local AWS emulator (compose: dynamodb-local, in memory) ----------- #
EMULATOR_PID=""
API_PID=""
cleanup() {
  trap - EXIT INT TERM
  for pid in "$API_PID" "$EMULATOR_PID"; do
    if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
      kill "$pid" 2>/dev/null || true
      wait "$pid" 2>/dev/null || true
    fi
  done
  log "Stopped API and local AWS emulator"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

log "Starting local DynamoDB + S3 on $EMULATOR_URL (in memory; log: $RUN_DIR/aws-emulator.log)"
"$PYTHON" -m moto.server -H 127.0.0.1 -p "$AWS_EMULATOR_PORT" >"$RUN_DIR/aws-emulator.log" 2>&1 &
EMULATOR_PID=$!

for _ in $(seq 1 40); do
  curl -sf -o /dev/null -m 1 "$EMULATOR_URL/moto-api/" && break
  kill -0 "$EMULATOR_PID" 2>/dev/null ||
    die "Local AWS emulator failed to start. See $RUN_DIR/aws-emulator.log"
  sleep 0.25
done
curl -sf -o /dev/null -m 1 "$EMULATOR_URL/moto-api/" ||
  die "Local AWS emulator did not become ready. See $RUN_DIR/aws-emulator.log"

"$PYTHON" -c 'import sys, boto3; boto3.client("s3").create_bucket(Bucket=sys.argv[1])' "$BUCKET"
log "Created S3 bucket '$BUCKET' (DynamoDB tables are created by the app on startup)"

# --- 7. API (Dockerfile: CMD uvicorn app.main:app) ------------------------ #
UVICORN_ARGS=(app.main:app --host "$HOST" --port "$PORT")
if [ "$RELOAD" = 1 ]; then
  UVICORN_ARGS+=(--reload --reload-dir app)
else
  UVICORN_ARGS+=(--workers "$WORKERS")
fi

log "API:  http://$HOST:$PORT/api/v1/health"
log "Docs: http://$HOST:$PORT/docs"
log "Ctrl+C to stop."
# Run in the background and wait, so Ctrl+C / kill reach the cleanup trap promptly.
"$PYTHON" -m uvicorn "${UVICORN_ARGS[@]}" &
API_PID=$!
wait "$API_PID"
