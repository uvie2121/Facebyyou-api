# IAM roles GitHub Actions assumes through OIDC to ship releases. No long-lived
# AWS keys exist anywhere in GitHub.
#
# deploy role (one per environment):
#   trusted only for jobs running in the matching GitHub environment
#   (`environment:dev` / `environment:production`), plus `main` for the dev
#   build job. Can push to this environment's ECR repo, run the deploy command
#   on this environment's API instances, and record the released tag.
#
# ecr-pull role (dev account only, optional):
#   lets the protected production job read the image it is promoting from
#   dev ECR. Read-only on one repository.

variable "name" {
  description = "Name prefix, e.g. facebyyou-dev."
  type        = string
}

variable "environment" {
  description = "dev | prod (matches the instances' Environment tag)."
  type        = string
}

variable "github_repo" {
  type = string
}

variable "github_environment" {
  description = "GitHub environment whose jobs may deploy (dev | production)."
  type        = string
}

variable "allow_main_branch" {
  description = "Also trust workflow runs on main outside an environment (dev image build/push)."
  type        = bool
  default     = false
}

variable "ecr_repository_arn" {
  type = string
}

variable "image_tag_parameter_arn" {
  type = string
}

variable "service_tag" {
  type = string
}

variable "sns_topic_arn" {
  description = "Topic the deploy script notifies on failed deploys / rollbacks."
  type        = string
}

variable "ecr_pull_trusted_environments" {
  description = "GitHub environments allowed to pull from this repo through a separate read-only role (dev: [\"production\"])."
  type        = list(string)
  default     = []
}

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

locals {
  oidc_host         = "token.actions.githubusercontent.com"
  oidc_provider_arn = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:oidc-provider/${local.oidc_host}"
  region            = data.aws_region.current.name
  account_id        = data.aws_caller_identity.current.account_id

  deploy_subjects = concat(
    ["repo:${var.github_repo}:environment:${var.github_environment}"],
    var.allow_main_branch ? ["repo:${var.github_repo}:ref:refs/heads/main"] : [],
  )
}

data "aws_iam_policy_document" "deploy_trust" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [local.oidc_provider_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:aud"
      values   = ["sts.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:sub"
      values   = local.deploy_subjects
    }
  }
}

resource "aws_iam_role" "deploy" {
  name                 = "${var.name}-gha-deploy"
  assume_role_policy   = data.aws_iam_policy_document.deploy_trust.json
  max_session_duration = 3600
}

data "aws_iam_policy_document" "deploy" {
  statement {
    sid       = "EcrAuth"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }

  statement {
    sid = "EcrPushPull"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:BatchGetImage",
      "ecr:CompleteLayerUpload",
      "ecr:DescribeImages",
      "ecr:GetDownloadUrlForLayer",
      "ecr:InitiateLayerUpload",
      "ecr:PutImage",
      "ecr:UploadLayerPart",
    ]
    resources = [var.ecr_repository_arn]
  }

  # Run only the stock shell document, only on this environment's API fleet.
  statement {
    sid       = "SsmDeployDocument"
    actions   = ["ssm:SendCommand"]
    resources = ["arn:aws:ssm:${local.region}::document/AWS-RunShellScript"]
  }

  statement {
    sid       = "SsmDeployTargets"
    actions   = ["ssm:SendCommand"]
    resources = ["arn:aws:ec2:${local.region}:${local.account_id}:instance/*"]
    condition {
      test     = "StringEquals"
      variable = "ssm:resourceTag/Service"
      values   = [var.service_tag]
    }
    condition {
      test     = "StringEquals"
      variable = "ssm:resourceTag/Environment"
      values   = [var.environment]
    }
  }

  statement {
    sid = "SsmReadResults"
    actions = [
      "ssm:ListCommands",
      "ssm:ListCommandInvocations",
      "ssm:GetCommandInvocation",
    ]
    resources = ["*"]
  }

  statement {
    sid       = "ReleaseTag"
    actions   = ["ssm:GetParameter", "ssm:PutParameter"]
    resources = [var.image_tag_parameter_arn]
  }

  statement {
    sid       = "NotifyFailures"
    actions   = ["sns:Publish"]
    resources = [var.sns_topic_arn]
  }
}

resource "aws_iam_role_policy" "deploy" {
  name   = "deploy"
  role   = aws_iam_role.deploy.id
  policy = data.aws_iam_policy_document.deploy.json
}

# --- Optional cross-account promotion source -------------------------------- #
data "aws_iam_policy_document" "pull_trust" {
  count = length(var.ecr_pull_trusted_environments) > 0 ? 1 : 0

  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [local.oidc_provider_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:aud"
      values   = ["sts.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:sub"
      values   = [for e in var.ecr_pull_trusted_environments : "repo:${var.github_repo}:environment:${e}"]
    }
  }
}

resource "aws_iam_role" "ecr_pull" {
  count                = length(var.ecr_pull_trusted_environments) > 0 ? 1 : 0
  name                 = "${var.name}-gha-ecr-pull"
  assume_role_policy   = data.aws_iam_policy_document.pull_trust[0].json
  max_session_duration = 3600
}

data "aws_iam_policy_document" "pull" {
  statement {
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }
  statement {
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:BatchGetImage",
      "ecr:DescribeImages",
      "ecr:GetDownloadUrlForLayer",
    ]
    resources = [var.ecr_repository_arn]
  }
}

resource "aws_iam_role_policy" "ecr_pull" {
  count  = length(var.ecr_pull_trusted_environments) > 0 ? 1 : 0
  name   = "ecr-pull"
  role   = aws_iam_role.ecr_pull[0].id
  policy = data.aws_iam_policy_document.pull.json
}

output "deploy_role_arn" {
  value = aws_iam_role.deploy.arn
}

output "ecr_pull_role_arn" {
  value = try(aws_iam_role.ecr_pull[0].arn, null)
}
