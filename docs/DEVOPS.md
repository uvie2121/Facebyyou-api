# FaceByYou API: AWS infrastructure and delivery

This document covers how the API is hosted, built, deployed and operated, and how to stand it all up from scratch. It is written for the engineers who maintain it. It supersedes the infrastructure sections of `docs/developer-onboarding.*` and `docs/founder-infrastructure-overview.*`.

**Contents**
1. [Architecture](#1-architecture)
2. [Repository layout](#2-repository-layout)
3. [Environments](#3-environments)
4. [Security model](#4-security-model)
5. [Delivery pipeline](#5-delivery-pipeline)
6. [Running the app on EC2](#6-running-the-app-on-ec2)
7. [Configuration and secrets](#7-configuration-and-secrets)
8. [DynamoDB](#8-dynamodb)
9. [Monitoring and alarms](#9-monitoring-and-alarms)
10. [Provisioning from scratch (step by step)](#10-provisioning-from-scratch-step-by-step)
11. [Runbooks](#11-runbooks)
12. [Cost](#12-cost)
13. [Known limitations and next steps](#13-known-limitations-and-next-steps)

---

## 1. Architecture

```mermaid
flowchart LR
  dev[Developer] -->|pull request| GH[GitHub]
  GH -->|ci.yml, terraform.yml plan| CHECKS[Tests, types, lint,<br/>Docker build, TF plan]
  GH -->|merge to main: release.yml| BUILD[Build image :sha]
  BUILD -->|OIDC| ECRd
  BUILD --> DDEV[Deploy dev]
  DDEV --> GATE{{production<br/>reviewers approve}}
  GATE --> DPROD[Promote + deploy prod]

  subgraph DEVACC["AWS account: dev (708761843741)"]
    ECRd[(ECR)]
    ALBd[ALB :443<br/>api-dev.domain] --> ASGd["ASG (1–2) in private subnets<br/>Nginx → container blue/green"]
    ASGd --> DDBd[(DynamoDB ×7)]
    ASGd --> S3d[(S3 uploads)]
    ASGd --> CFGd[SSM params +<br/>Secrets Manager]
    ASGd --> CWd[CloudWatch logs,<br/>metrics, alarms → SNS]
  end

  subgraph PRODACC["AWS account: prod"]
    ECRp[(ECR)]
    ALBp[ALB :443<br/>api.domain] --> ASGp["ASG (2–6) across 2 AZs"]
    ASGp --> DDBp[(DynamoDB ×7<br/>deletion protection)]
    ASGp --> S3p[(S3 uploads)]
    ASGp --> CFGp[SSM params +<br/>Secrets Manager]
    ASGp --> CWp[CloudWatch → SNS]
  end

  DDEV -->|SSM Run Command| ASGd
  DPROD -->|copy same image| ECRp
  DPROD -->|SSM Run Command| ASGp
  ECRd -. read-only pull .-> DPROD
  APP[Mobile app] -->|HTTPS| ALBp
  APP -->|presigned POST| S3p
```

### Components

| Component | What it is | Why |
|---|---|---|
| **Separate AWS accounts** | dev (`708761843741`) and prod each hold their own copy of everything | Hard isolation: a dev credential, mistake or bug cannot touch prod data. |
| **VPC** (`modules/network`) | 2 AZs; public subnets for the ALB and NAT, private subnets for instances. S3 and DynamoDB gateway endpoints. | Instances have no public IPs. AWS data traffic stays on the AWS network at no cost. |
| **ALB + ACM** (`modules/app/alb.tf`) | HTTPS (TLS 1.2/1.3), HTTP→HTTPS redirect, health checks `/api/v1/health` | TLS termination, multi-AZ entry point, removes unhealthy instances automatically. |
| **Auto Scaling group** (`modules/app/compute.tf`) | Amazon Linux 2023, IMDSv2, encrypted gp3, CPU target tracking, instance refresh | Self-healing (unhealthy instances are replaced) and horizontal scaling. Host changes roll out without downtime. |
| **Docker + ECR** | One image per commit, tagged with the git SHA, immutable tags | The exact bytes tested in dev are what run in prod. Python and MediaPipe system libraries are identical everywhere. Rollback means redeploying an old tag. |
| **systemd + Nginx on each host** (`deploy/`) | `facebyyou-api@blue` / `@green` containers; Nginx switches between them | Zero-downtime deploys on a single host, with restart policies from systemd. |
| **DynamoDB** (`modules/data`) | 7 on-demand tables with GSIs, PITR and encryption | Serverless, with no capacity planning; indexes match the app's real queries. |
| **S3 uploads** | Private, encrypted, versioned, TLS-only, lifecycle-expired | Face images are uploaded directly by clients with presigned POSTs. |
| **SSM Parameter Store / Secrets Manager** | Non-secret config / secrets | Config changes don't need a rebuild. Secret values never enter Terraform state or Git. |
| **CloudWatch + SNS** (`modules/monitoring`) | Logs, agent metrics, alarms, dashboard | Fast detection of app errors, unhealthy hosts, latency, capacity and DynamoDB throttling. |
| **GitHub OIDC roles** (`bootstrap/`, `modules/github_deploy`) | Short-lived credentials per job | There are no AWS keys in GitHub, and each role is usable only from the intended GitHub environment. |

### Request path
Client → **ALB** (443) → instance security group (port 80 from the ALB SG only) → **Nginx** → active container on `127.0.0.1:8001|8002` → FastAPI. Outbound calls (the LLM API and Firebase) leave through **NAT**. DynamoDB and S3 use the gateway endpoints.

---

## 2. Repository layout

```
.github/workflows/
  ci.yml             PR quality gate (also reused by release.yml)
  terraform.yml      infra plan on PRs; apply dev, then prod (approval)
  release.yml        build → deploy dev → approval → deploy prod; manual redeploy/rollback
  _deploy.yml        reusable: promote image, rolling deploy, smoke test, auto-rollback
.github/dependabot.yml
app/                 FastAPI application
  services/aws.py              shared boto3 clients (retries, timeouts, pooling)
  services/dynamodb_schema.py  table keys/GSIs/TTL (Python source of truth)
  services/database.py         DynamoDB repository functions
deploy/                        files that end up on every EC2 host
  user_data.sh.tftpl           bootstrap (templated by Terraform)
  facebyyou-deploy.sh          blue/green deploy, installed as /usr/local/bin/facebyyou-deploy
  facebyyou-api@.service       systemd template unit (one per colour)
  nginx.conf                   Nginx site
scripts/ci/ssm_deploy.sh       CI-side rolling deploy + smoke test + rollback
infra/terraform/
  bootstrap/                   once per account: state bucket, OIDC provider, plan/apply roles
  modules/{network,data,app,monitoring,github_deploy}
  envs/dev/                    dev composition + tfvars + imports.tf (existing resources)
  envs/prod/                   prod composition + tfvars
  envs/*/tests/                mocked `terraform test` plans (run in CI)
```

The two env directories are deliberately identical except for `terraform.tfvars`, `backend.hcl` and dev's `imports.tf`, and CI fails if they drift. Separate directories (rather than Terraform workspaces) give each account its own backend, provider guard (`allowed_account_ids`) and approval path, so nobody can apply prod by being in the wrong workspace.

---

## 3. Environments

| | dev / testing | production |
|---|---|---|
| AWS account | `708761843741` | separate account |
| GitHub environments | `dev` (deploys), `dev-infra` (infra apply) | `production` (deploys and infra apply, **required reviewers**, `main` only) |
| Deploys | automatically on every merge to `main` | the same image, after approval |
| Instances | t3.medium **Spot** (or t3a/t2.medium), 1–2 | t3.large on-demand, 2–6 over 2 AZs |
| Instance subnets | public, with a public IP; **no NAT** (security group admits only the ALB) | private, 1 NAT per AZ |
| DynamoDB | PITR on | PITR on, **deletion protection** |
| ALB deletion protection | off | on |
| Log retention | 14 days | 90 days |
| VPC flow logs | off | on (rejected traffic) |
| Secret recovery window | 7 days | 30 days |
| Table / bucket names | `facebyyou-*-dev` | `facebyyou-*-prod` |

Nothing is shared between environments: accounts, state, VPCs, tables, buckets, secrets, ECR repositories, IAM roles and log groups are all separate. The only cross-account path is the **read-only** `facebyyou-dev-gha-ecr-pull` role, which production deploy jobs use to copy an image out of dev ECR.

---

## 4. Security model

**Identity and access**
- **No long-lived AWS keys anywhere.** GitHub Actions authenticates with OIDC. Every role's trust policy pins the repository and a specific subject:

  | Role (per account) | Who can assume it | Can do |
  |---|---|---|
  | `facebyyou-<env>-gha-tf-plan` | PRs and `main` | Read-only plus reading state. Explicitly denied reading S3 objects (other than state), DynamoDB items and secret values. |
  | `facebyyou-<env>-gha-tf-apply` | only the `dev-infra` / `production` GitHub environment | Infrastructure changes. Denied changing the state bucket, the CI roles, the OIDC provider, Organizations and IAM users or keys. |
  | `facebyyou-<env>-gha-deploy` | only the `dev` / `production` environment (dev also `main`, for image builds) | Push and pull its own ECR repo, `SendCommand` only on instances tagged `Service=facebyyou-api` and `Environment=<env>`, read/write the release tag, publish failure alerts. |
  | `facebyyou-dev-gha-ecr-pull` | only the `production` environment | Pull from dev ECR. |
  | `facebyyou-<env>-ec2-role` | EC2 instances | Its own 7 tables and their indexes, its own bucket, 2 secrets, `/facebyyou/<env>/*` parameters, ECR pull, its own log groups, SSM agent, CloudWatch agent. |

- Fork PRs never receive OIDC tokens, so they get CI but no AWS access.
- **Production cannot be deployed by accident.** You need a merge to `main`, then approval by a `production` reviewer, then an OIDC role that only trusts that environment. Terraform's `allowed_account_ids` also refuses to run a config against the wrong account.

**Network**
- In prod, instances are in private subnets with no public IP. In dev, to avoid the NAT gateway cost, they sit in public subnets with a public IP. In both, there is **no SSH** (no key pair, port 22 closed). Shell access is through SSM Session Manager, which is IAM-controlled and audited.
- The instance security group admits only port 80 from the ALB security group. The ALB admits 80 (which redirects) and 443. The default security group is emptied.
- IMDSv2 is required. The hop limit is 2 so the container can reach instance credentials.

**Data**
- DynamoDB: encryption at rest (KMS), PITR, `prevent_destroy` in Terraform, deletion protection in prod.
- S3: public access fully blocked, SSE, bucket policy denying non-TLS access, versioning with **noncurrent versions expired after 7 days** so deleted and purged face data really disappears. Raw uploads expire after 30 days.
- EBS volumes and Terraform state are encrypted; the state bucket is versioned and TLS-only.
- Secrets live only in Secrets Manager. Terraform creates *empty* secrets, so values never appear in state, Git or CI logs. On the host they are rendered into root-only files (`/etc/facebyyou/app.env` mode 600; the Firebase JSON mode 400, owned by the container user) and mounted read-only.

**Public repository caveat.** This repository is public, so workflow logs, including Terraform plan summaries, are visible to anyone. No secrets appear in plans by design, but plans do reveal resource names and account IDs. Consider making the repository private.

---

## 5. Delivery pipeline

### Pull request (`ci.yml`, `terraform.yml`)
- **Python:** `ruff check`, `mypy` (pydantic plugin; see `pyproject.toml`), `pytest` (API contract tests plus moto-backed DynamoDB tests).
- **Docker:** image build.
- **Terraform:** `fmt -check`, `validate` for bootstrap, dev and prod; mocked-provider `terraform test` plans for both environments; a check that dev and prod compositions are identical.
- **Shell:** `shellcheck` on every script.
- **Infra changes only:** a real `terraform plan` against dev and prod with the read-only role, shown in the job summary.

Protect `main` so these checks must pass before merging (see §10.6).

### Merge to `main`: application (`release.yml`)
1. **CI** runs again on the merged commit.
2. **Build:** `docker build --build-arg GIT_SHA=<sha>` → push `facebyyou-api:<sha>` to **dev ECR**. Tags are immutable; a commit that's already built is skipped.
3. **Deploy dev** (`_deploy.yml`, environment `dev`), then `scripts/ci/ssm_deploy.sh`:
   - reads the last known good tag from `/facebyyou/dev/image_tag`;
   - runs `facebyyou-deploy <sha>` on every instance tagged for the environment, **one at a time, stopping at the first failure**;
   - smoke-tests the public URL: `/api/v1/health` must report `build == <sha>` and `/api/v1/health/ready` must return 200, six times in a row, so every instance behind the ALB is covered;
   - **on success** records `<sha>` as the new last known good tag;
   - **on failure** redeploys the previous tag on every instance, verifies it, sends an SNS alert and fails the job.
4. **Deploy production:** the job waits for **required reviewers** on the `production` environment. After approval it copies the same image from dev ECR to prod ECR (same digest), then runs the same rolling deploy, smoke test and auto-rollback.

Deployment status and history appear under **GitHub → Environments**, and each run's job summary lists the image, SSM command IDs and the outcome.

### Merge to `main`: infrastructure (`terraform.yml`)
`plan (dev)` and `plan (prod)` run first, then `apply (dev)` (environment `dev-infra`), then `apply (prod)`, which waits for `production` reviewers. Reviewers should read the **plan (prod)** summary in the same run before approving. Plan files are not uploaded as artifacts because the repository is public; the apply job re-plans, so drift between plan and approval shows up in its log.

### Manual deploy, redeploy and rollback
Actions → **Release** → *Run workflow* → choose the environment and enter the **full git SHA** of a commit already built on `main`. Production still requires approval.

---

## 6. Running the app on EC2

**Boot** (`deploy/user_data.sh.tftpl`): installs Docker, Nginx, the CloudWatch agent and jq. It writes `/etc/facebyyou/host.env` (environment, region, ECR repository, parameter prefix, secret IDs, log group), installs `facebyyou-deploy`, the systemd unit and the Nginx site, loads the CloudWatch agent config from SSM, and finally deploys the tag in `/facebyyou/<env>/image_tag`.
- If no release exists yet, Nginx answers the ALB health check with `{"status":"bootstrap"}` and returns 503 for everything else, so new environments don't churn instances.
- If a release exists but this host fails to start it, the health check is made to fail so the ASG replaces the instance.

**Deploy** (`/usr/local/bin/facebyyou-deploy <tag>`, run as root through SSM):
1. Renders `/etc/facebyyou/app.env` from `/facebyyou/<env>/config/*` parameters, overlaid with the app secret JSON (secret keys win), and writes the Firebase service-account JSON.
2. Logs in to ECR and pulls the image.
3. Starts it as the idle colour: `facebyyou-api@blue` (`:8001`) or `@green` (`:8002`).
4. Waits up to 240 s for `/api/v1/health/ready`. **If that fails, it stops the new container; the old one never stopped serving.**
5. Points the Nginx upstream at the new port (graceful reload), enables the new unit for reboots, waits 15 s for in-flight requests, and stops the old colour.

**Process management:** systemd runs each container (`Restart=always`). Container stdout (structured JSON logs) goes directly to CloudWatch through Docker's `awslogs` driver.

**Health endpoints:**
- `/api/v1/health` is liveness. It has no dependencies and is used by the ALB, so a DynamoDB blip doesn't mark the whole fleet unhealthy at once.
- `/api/v1/health/ready` checks DynamoDB with the instance role. Deploys and smoke tests are gated on it.

**Host changes** (anything in `deploy/` or the launch template) go through `terraform.yml`: a new launch template version starts an **ASG instance refresh**. New instances launch, become healthy, then old ones terminate. If the refresh fails, it rolls back automatically.

---

## 7. Configuration and secrets

| Kind | Where | Managed by | Examples |
|---|---|---|---|
| Non-secret config | SSM `/facebyyou/<env>/config/<KEY>` | Terraform (`app_config` in tfvars + table/bucket names) | `ENVIRONMENT`, `DYNAMODB_*_TABLE`, `S3_UPLOAD_BUCKET`, `BACKEND_CORS_ORIGINS`, `LLM_MODEL_NAME` |
| App secrets | Secrets Manager `facebyyou-<env>/app-secrets` (dev: the existing `facebyyou-dev-app-config`) | Operators (CLI) | `JWT_SECRET`, `LLM_API_URL`, `LLM_API_KEY`, `FIREBASE_WEB_API_KEY`, `MIXPANEL_PROJECT_TOKEN` |
| Firebase Admin credential | Secrets Manager `facebyyou-<env>/firebase-admin` | Operators (CLI) | service-account JSON |
| Release pointer | SSM `/facebyyou/<env>/image_tag` | Deploy pipeline | `3f1c…` (full SHA) |

**Setting secrets:** run the interactive script. It keeps or generates `JWT_SECRET`, asks for the other values without echoing them, validates and uploads the Firebase service-account JSON, and removes stale config keys from the secret.
```bash
AWS_PROFILE=<profile> scripts/setup/secrets.sh dev    # or prod
```
**AI feedback provider.** The API calls any OpenAI-compatible chat endpoint (`LLM_API_URL` + `LLM_API_KEY` in the app secret, `LLM_MODEL_NAME` in tfvars `app_config`). It also accepts a local Ollama URL (`/api/chat`, no key). Dev uses NVIDIA's hosted API. A hosted pay-per-use API was chosen over self-hosting: running the model on the app servers has no GPU and is too slow, and a GPU server costs $700+/month. If the AI call fails, users get generic feedback and a warning is logged.

Changes take effect on the next deploy, or immediately with the *refresh* runbook (§11). Locally, `.env` (from `.env.example`) still configures everything, and `./run.sh` provides local DynamoDB and S3.

---

## 8. DynamoDB

**Integration** (`app/services/`):
- `aws.py` builds every boto3 client from one `botocore.Config`:
  - `standard` retry mode with backoff, 5 attempts;
  - 3 s connect and 10 s read timeouts;
  - a pool of 20 connections.

  Clients are cached per process, so connections are reused. Credentials come from the instance role and are never passed in code. All of these settings are overridable with `AWS_*` environment variables (`app/core/config.py`).
- `database.py` keeps its function-level API (routes call `database.get_user(...)` and so on), with shared `_table()` and `_paginate()` helpers. `ClientError`s are logged with the table name and re-raised.
- `dynamodb_schema.py` is the Python definition of keys, GSIs and TTL, used to create tables locally and in tests. **Terraform (`modules/data/dynamodb.tf`) mirrors it; change both together.** `tests/test_database.py` checks the Python side against moto.

**Tables and access patterns:**

| Table | Key | GSI | Serves |
|---|---|---|---|
| `users` | `user_id` | `status-index` (status) | profile reads and writes; daily pending-deletion sweep |
| `analyses` | `user_id` + `analysis_id` | `user_id-created_at-index` | history, trends, last feedback (newest first) |
| `sessions` | `session_id` | `user_id-index` | session lifecycle; account purge. TTL on `ttl` (24 h) |
| `images` | `image_id` | `user_id-index` | moderation; account purge |
| `analytics` | `event_id` | `user_id-timestamp-index` | event log; account purge |
| `audit-logs` | `audit_id` | `entity_id-index` | admin audit trail; account purge |
| `admin-users` | `user_id` | `email-index` | admin login by email |

**Capacity:** on-demand (`PAY_PER_REQUEST`) everywhere. Traffic is low and spiky, so there's nothing to provision and no throttling from under-provisioning. Revisit provisioned capacity with auto scaling only if steady traffic makes it cheaper. Throttling is alarmed (§9).

**Remaining scans** (admin-only, acceptable at MVP scale): `get_platform_aggregates`, `get_all_users`, `get_all_admins`, `get_user_images`. They are paginated; move them to aggregates or indexes as data grows.

---

## 9. Monitoring and alarms

Everything is per environment. Alarms go to SNS topic `facebyyou-<env>-alarms`; subscribe an email with `alarm_email` (AWS sends a confirmation email).

| Signal | Source | Alarm |
|---|---|---|
| Application errors | `ERROR`/`CRITICAL` lines in `/facebyyou/<env>/api` (metric filter → `FaceByYou/<env>:AppErrors`) | > 10 in 5 min |
| ALB 5xx | `HTTPCode_ELB_5XX_Count` | > 5 in 5 min |
| Instance 5xx | `HTTPCode_Target_5XX_Count` | > 5 in 5 min |
| Unhealthy instance | `UnHealthyHostCount` | > 0 for 5 min |
| Latency | `TargetResponseTime` p95 | > 15 s for 15 min (analysis includes an LLM call) |
| Capacity | `GroupInServiceInstances` | < ASG minimum for 10 min |
| EC2 health | `StatusCheckFailed`, CPU | failed check; CPU > 80 % for 15 min |
| Memory / disk | CloudWatch agent `mem_used_percent`, `disk_used_percent` | > 85 % |
| DynamoDB | `Read/WriteThrottleEvents` per table | any throttling |
| Deploy failed / rolled back | `scripts/ci/ssm_deploy.sh` | SNS message |

**Logs:**
- `/facebyyou/<env>/api`: app JSON logs, one stream per host and colour, with request IDs.
- `/facebyyou/<env>/nginx`: JSON access and error logs.
- `/facebyyou/<env>/system`: bootstrap log and `/var/log/messages`.

**Dashboard:** CloudWatch dashboard `facebyyou-<env>`, which shows traffic, errors, latency percentiles, fleet CPU, memory and disk, DynamoDB capacity and throttles, and recent app errors. Its link is the `dashboard` Terraform output.

---

## 10. Provisioning from scratch (step by step)

Prerequisites: Terraform ≥ 1.10, the AWS CLI, `jq`, and admin access to both AWS accounts. You'll also need a hostname for each environment (e.g. `api-dev.example.com`, `api.example.com`). Optionally, a Route53 hosted zone for each hostname in the same account; without one you create the DNS records by hand.

### 10.1 Bootstrap each account (once, as an admin)
**dev: done** (2026-11-30). State is at `s3://facebyyou-tfstate-708761843741/bootstrap/terraform.tfstate`. To change it later:
```bash
cd infra/terraform/bootstrap
cp dev.tfvars.example dev.tfvars
terraform init -backend-config="bucket=facebyyou-tfstate-708761843741" \
  -backend-config="key=bootstrap/terraform.tfstate" -backend-config="region=us-east-1"
terraform plan -var-file=dev.tfvars
```

**prod account (first time):** the state bucket doesn't exist yet, so the first apply uses local state through a temporary override file, and then moves that state into the bucket.
```bash
cd infra/terraform/bootstrap         # use a fresh checkout (no .terraform/ from dev)
cp prod.tfvars.example prod.tfvars   # fill in
printf 'terraform {\n  backend "local" {}\n}\n' > backend_override.tf
terraform init && terraform apply -var-file=prod.tfvars
terraform output                     # note tf_plan_role_arn, tf_apply_role_arn, state_bucket
rm backend_override.tf
terraform init -migrate-state -backend-config="bucket=<state_bucket>" \
  -backend-config="key=bootstrap/terraform.tfstate" -backend-config="region=us-east-1"
rm -f terraform.tfstate terraform.tfstate.backup
```
If the account already has a GitHub OIDC provider, import it before applying (as was done in dev): `terraform import -var-file=prod.tfvars aws_iam_openid_connect_provider.github arn:aws:iam::<account>:oidc-provider/token.actions.githubusercontent.com`.

### 10.2 Fill in environment settings
- `envs/dev/terraform.tfvars`: `alarm_email`. `domain_name` is `null` for now, so dev serves plain HTTP on the load balancer address. Set a hostname (and `route53_zone_id` if the zone is in the dev account) to switch to HTTPS.
- `envs/prod/terraform.tfvars`: every `REPLACE_ME`. Validation refuses placeholders.
- `envs/prod/backend.hcl`: the prod state bucket name.

### 10.3 Dev: check existing resources, then apply
The old single-environment stack created the dev bucket, the `users` and `analyses` tables, the app secret and the API log group. `envs/dev/imports.tf` adopts them so data is kept.
```bash
aws dynamodb list-tables     # in the dev account
```
For each of `facebyyou-{sessions,images,analytics,audit-logs,admin-users}-dev` that **exists**, uncomment its block in `imports.tf`. Then:
```bash
cd infra/terraform/envs/dev
terraform init -backend-config=backend.hcl
terraform plan
```
**Gate:** the plan must show the imports and **no `destroy` or `must be replaced`** on any table or the bucket. (Adding GSIs and changing settings in place is expected.) If a table shows a replacement, its key schema differs from the code; stop and investigate. Then run `terraform apply`. AWS adds GSIs one at a time; if apply reports a GSI limit error, re-run `terraform apply` until it completes. After a clean apply, delete `imports.tf` in a follow-up PR.

**Without a Route53 zone in the account:** the HTTPS listener needs a validated certificate. First run `terraform apply -target=module.app.aws_acm_certificate.api` and create the `certificate_validation_records` output as CNAMEs at your DNS provider. Once ACM shows *Issued*, run the full `terraform apply`. Finally, point `domain_name` at the `alb_dns_name` output.

### 10.4 Set secrets (both environments)
Use the commands in §7. The deploy script refuses to start without both secrets, and reports which one is missing.

### 10.5 Prod: apply
Same as dev, but without imports: `cd envs/prod && terraform init -backend-config=backend.hcl && terraform apply`.

### 10.6 Configure GitHub (Settings)
**Environments:**

| Environment | Protection | Variables |
|---|---|---|
| `dev` | deployment branches: `main` | `AWS_DEPLOY_ROLE_ARN`, `ECR_REPOSITORY_URI`, `API_BASE_URL` (`https://api-dev…`), `SNS_TOPIC_ARN` (dev outputs) |
| `dev-infra` | deployment branches: `main` | `TF_APPLY_ROLE_ARN` (dev bootstrap output) |
| `production` | **required reviewers** (≥ 1, prevent self-review), deployment branches: `main` | `AWS_DEPLOY_ROLE_ARN`, `ECR_REPOSITORY_URI`, `API_BASE_URL`, `SNS_TOPIC_ARN` (prod outputs), `TF_APPLY_ROLE_ARN` (prod bootstrap output) |

**Script:** a repository admin runs `scripts/setup/github.sh <reviewer-login>...`; it creates everything in this section (add `PROD_ACCOUNT_ID=… PROD_API_BASE_URL=…` once prod exists). The table below is what it sets.

**Repository variables:** `AWS_REGION=us-east-1`, plus the following from the dev and prod outputs:
- `DEV_TF_PLAN_ROLE_ARN`, `PROD_TF_PLAN_ROLE_ARN`
- `DEV_DEPLOY_ROLE_ARN` (dev `deploy_role_arn`)
- `DEV_ECR_REPOSITORY_URI` (dev `ecr_repository_url`)
- `DEV_ECR_PULL_ROLE_ARN` (dev `ecr_pull_role_arn`)

**Branch protection on `main`:** require a PR with at least one approval, and require these status checks: *Python (lint, types, tests)*, *Docker build*, *Terraform (fmt, validate, mocked plan)*, *Shell scripts (shellcheck)*. Disallow force pushes.

No secrets are needed in GitHub.

### 10.7 First release
Merge to `main` (or run **Release** manually). Watch the run:
1. dev deploys and its smoke test passes;
2. approve `production`;
3. prod deploys.

Then check `curl https://<domain>/api/v1/health`; it returns the commit SHA in `build`.

### 10.8 Cut over the existing dev environment
The old instance (`facebyyou-dev-api`) keeps running until you remove it, but the old `deploy.yml` workflow is gone. After the new dev ALB serves traffic and DNS points at it, delete the old stack's leftovers in the dev account:
- EC2 instance `facebyyou-dev-api`;
- security group `facebyyou-dev-api-sg`;
- instance profile `facebyyou-dev-api-profile`;
- IAM roles `facebyyou-dev-api-role` and `facebyyou-dev-github-deploy`, with their inline policies.

New resources use different names (`-ec2-role`, `-app-sg`, `-gha-deploy`), so nothing collides during the overlap.

---

## 11. Runbooks

| Task | How |
|---|---|
| **Roll back** | Actions → Release → Run workflow → environment + previous good SHA (GitHub → Environments shows the history). The deploy is verified and recorded like any other. |
| **Redeploy the current version** | Same, with the current SHA. |
| **Apply a secret/config change without a release** | `aws ssm send-command --document-name AWS-RunShellScript --targets Key=tag:Service,Values=facebyyou-api Key=tag:Environment,Values=<dev\|prod> --max-concurrency 1 --max-errors 0 --parameters 'commands=["/usr/local/bin/facebyyou-deploy --refresh"]'` (blue/green, no downtime). |
| **Shell on an instance** | `aws ssm start-session --target <instance-id>` (no SSH). Useful commands: `systemctl status 'facebyyou-api@*'`, `journalctl -u facebyyou-api@blue`, `cat /etc/facebyyou/current_tag`, `tail /var/log/facebyyou-bootstrap.log`. |
| **Emergency stop of the API** | Set `KILLSWITCH_ENABLED=true` in the app secret, then refresh. Every non-health endpoint returns 503. |
| **Scale** | Edit `asg_min_size` / `asg_max_size` / `instance_type` in tfvars and open a PR. CPU target tracking handles load in between. |
| **Replace all instances** (patch the OS / new AMI) | Any change to the launch template triggers an instance refresh. To force one: `aws autoscaling start-instance-refresh --auto-scaling-group-name facebyyou-<env>-api`. |
| **Investigate errors** | CloudWatch dashboard → *Recent application errors*, or Logs Insights on `/facebyyou/<env>/api`: `filter level = "ERROR" \| sort @timestamp desc`. Correlate with `request_id` across Nginx and app logs. |
| **Restore DynamoDB data** | Point-in-time recovery restores to a **new** table (`aws dynamodb restore-table-to-point-in-time`); copy back or swap the table name parameter, then refresh. |
| **Rotate JWT secret** | Update `JWT_SECRET` in the app secret, then refresh. Locally issued dev tokens become invalid. |
| **Test an alarm** | `aws cloudwatch set-alarm-state --alarm-name facebyyou-dev-alb-5xx --state-value ALARM --state-reason test` |

---

## 12. Cost

These are rough us-east-1 on-demand figures before data transfer and before DynamoDB, S3 and CloudWatch usage, which are small at MVP volume.

| Item | dev | prod |
|---|---|---|
| EC2 | 1 × t3.medium Spot ≈ $10 | 2 × t3.large ≈ $120 |
| NAT gateway(s) | none | 2 ≈ $66 |
| ALB | ≈ $18 | ≈ $18 |
| Public IPv4 addresses, EBS | ≈ $15 | ≈ $20 |
| **Fixed total** | **≈ $45 / month** | **≈ $225 / month** |

Dev savings come from Spot instances (`use_spot`) and no NAT (`enable_nat_gateway = false`); both are refused or unset for prod. Further levers: a schedule that scales dev to 0 outside working hours (≈ $7 less, but dev is then down at night); Savings Plans for the prod baseline.

---

## 13. Known limitations and next steps
- **Status (2026-11-30):** bootstrap and `envs/dev` are applied in the dev account. The dev server boots and passes load balancer health checks, but serves no release yet: the secrets in §7 and the GitHub setup in §10.6 come first. Prod isn't applied (no prod account yet), and the GitHub workflows haven't run end to end.
- **Dev table incident:** `facebyyou-users-dev` and `facebyyou-analyses-dev` had been archived by AWS on 2026-10-29 because their KMS key was inaccessible from 2026-10-22 (likely an account-level suspension). On 2026-11-30 they were deleted and restored from their archival backups (they held 0 items); the backups are kept.
- **Rendering:** `deploy/user_data.sh.tftpl` was rendered and shellchecked; the container and blue/green flow has not run on a real host yet. Do a rollback drill in dev: deploy a known-bad SHA with the manual workflow and confirm the previous version keeps serving.
- **Container hardening:** add `--read-only` with a tmpfs once it's verified that MediaPipe doesn't write to disk.
- **WAF:** consider AWS WAF managed rules on the prod ALB (rate limiting on auth endpoints).
- **Formatting:** `ruff format` isn't enforced because 12 existing files would be reformatted. Run it once in a dedicated PR, then add `ruff format --check` to CI.
- **Type debt:** `pyproject.toml` silences specific mypy error codes in six feature modules. Fix them and delete the overrides.
- **Provider lock files** are git-ignored (existing repo policy). Committing `.terraform.lock.hcl` (generated with `terraform providers lock -platform=linux_amd64 -platform=darwin_arm64`) would pin provider checksums.
- **ID collisions:** `audit_id` and `event_id` are timestamp-based and can collide under concurrency. Switch them to UUIDs.
