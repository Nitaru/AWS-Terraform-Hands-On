# Lets GitHub Actions in this repository run `terraform plan` against the account without any stored AWS keys.
# GitHub's OIDC token proves which repository, branch or pull request a job runs for; AWS trades it for short-lived credentials
# for one role, and only for this repository's pull requests and main branch. The role can read, not change: ReadOnlyAccess plus
# writing and deleting the plan's own lock file in the state bucket.
#
# Kept apart from envs/dev on purpose, so `make destroy` never removes it. Applied once by hand (README, "Plans in pull requests").
terraform {
  required_version = ">= 1.10"
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 6.0" }
  }
  # Bucket and region are passed at init time, as for envs/dev.
  backend "s3" {
    key          = "github-oidc/terraform.tfstate"
    encrypt      = true
    use_lockfile = true
  }
}

provider "aws" {
  region = var.region
  default_tags { tags = { Project = "aws-terraform-hands-on", ManagedBy = "terraform" } }
}

variable "region" {
  type    = string
  default = "eu-north-1"
}

variable "github_repository" {
  description = "owner/name of the only repository allowed to assume the role (used in descriptions)"
  type        = string
  default     = "Nitaru/AWS-Terraform-Hands-On"
}

# The repository issues "immutable" subjects: owner and repository IDs next to the names, so a renamed or re-created repository
# with the same name cannot assume the role. Read it with: gh api repos/<owner>/<repo>/actions/oidc/customization/sub
# (sub_claim_prefix). The first version used the plain "repo:owner/name" form and AWS refused every token (CloudTrail showed the
# real subject), see the README.
variable "github_subject_prefix" {
  description = "The token's sub claim up to the context, as GitHub issues it for this repository"
  type        = string
  default     = "repo:Nitaru@91903324/AWS-Terraform-Hands-On@1458251808"
}

variable "state_bucket" {
  description = "The Terraform state bucket (the one bootstrap created)"
  type        = string
}

resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}

resource "aws_iam_role" "plan" {
  name                 = "github-actions-terraform-plan"
  description          = "terraform plan from GitHub Actions (${var.github_repository}), read-only"
  max_session_duration = 3600
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Federated = aws_iam_openid_connect_provider.github.arn }
      Action    = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = { "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com" }
        StringLike = { "token.actions.githubusercontent.com:sub" = [
          "${var.github_subject_prefix}:pull_request",
          "${var.github_subject_prefix}:ref:refs/heads/main",
        ] }
      }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "read_only" {
  role       = aws_iam_role.plan.name
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

# S3-native locking writes a .tflock object next to the state; plan takes that lock, so it must create and delete it. Nothing else.
resource "aws_iam_role_policy" "state_lock" {
  name = "terraform-state-lock"
  role = aws_iam_role.plan.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["s3:PutObject", "s3:DeleteObject"]
      Resource = "arn:aws:s3:::${var.state_bucket}/dev/terraform.tfstate.tflock"
    }]
  })
}

output "plan_role_arn" { value = aws_iam_role.plan.arn }
