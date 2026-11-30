# FaceByYou infrastructure (Terraform)

Full guide: **[docs/DEVOPS.md](../../docs/DEVOPS.md)** (architecture, security model, step-by-step provisioning, runbooks).

| Directory | Applied by | Purpose |
|---|---|---|
| `bootstrap/` | an admin, once per AWS account | state bucket (S3 native locking), GitHub OIDC provider, `gha-tf-plan` / `gha-tf-apply` roles |
| `envs/dev/` | `terraform.yml` (`dev-infra` environment) | dev account `708761843741`; `imports.tf` adopts the pre-existing dev resources |
| `envs/prod/` | `terraform.yml` (`production` environment, approval required) | prod account |
| `modules/network` | | VPC, public/private subnets, NAT, S3/DynamoDB endpoints, flow logs |
| `modules/data` | | 7 DynamoDB tables (+GSIs/TTL/PITR), uploads bucket |
| `modules/app` | | ECR, ALB + ACM, ASG + launch template, instance role, SSM config, secrets, log groups |
| `modules/monitoring` | | SNS alarms + dashboard |
| `modules/github_deploy` | | OIDC deploy role per environment (+ dev ECR pull role for promotion) |

`envs/dev` and `envs/prod` share identical `main.tf`, `variables.tf`, `providers.tf` and `outputs.tf`; edit both (CI enforces it). Environment differences live only in `terraform.tfvars`.

```bash
cd envs/dev
terraform init -backend-config=backend.hcl
terraform plan

# Offline checks (no AWS credentials needed), same as CI:
terraform init -backend=false && terraform validate && terraform test
```
