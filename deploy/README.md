# EC2 host tooling

These files end up on every API instance. Terraform embeds them into the launch template's `user_data`, so changing any of them rolls the Auto Scaling group through an instance refresh. Full details: [docs/DEVOPS.md §6](../docs/DEVOPS.md#6-running-the-app-on-ec2).

| File | Installed as | Purpose |
|---|---|---|
| `user_data.sh.tftpl` | cloud-init user data | installs Docker, Nginx, CloudWatch agent; installs the files below; deploys the last known good release |
| `facebyyou-deploy.sh` | `/usr/local/bin/facebyyou-deploy` | renders config + secrets, pulls the image, blue/green swap gated on `/api/v1/health/ready` |
| `facebyyou-api@.service` | `/etc/systemd/system/facebyyou-api@.service` | runs the container for one colour (`blue` → :8001, `green` → :8002) |
| `nginx.conf` | `/etc/nginx/conf.d/facebyyou.conf` | reverse proxy to the active colour; real client IP from the ALB |

Releases are triggered by GitHub Actions (`scripts/ci/ssm_deploy.sh`) via SSM Run Command, never over SSH.

On a host: `facebyyou-deploy <sha>` deploys a tag; `facebyyou-deploy --refresh` re-reads config/secrets and redeploys the current tag.
