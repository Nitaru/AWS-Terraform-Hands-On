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
  description = "owner/name of the only repository allowed to assume the role"
  type        = string
  default     = "Nitaru/AWS-Terraform-Hands-On"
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
          "repo:${var.github_repository}:pull_request",
          "repo:${var.github_repository}:ref:refs/heads/main",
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
