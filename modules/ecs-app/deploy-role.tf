# ---------------------------------------------------------------------------
# Deploying from GitHub Actions, without a key
#
# A workflow run asks GitHub's OIDC issuer for a token that says which
# repository, and which branch or environment, it is running for. It trades
# that token with STS for one hour of this role. Nothing is stored in GitHub;
# the role ARN is not a secret. The trust policy is what makes it safe: it
# names the platform's provider, requires the token's audience to be STS, and
# matches the subject against this repository and these environments only —
# so a workflow in any other repository, or on an unprotected branch, gets
# nothing at all.
#
# The role can push this app's image and roll its service. It cannot register
# a task definition: Terraform owns those, and a deploy is a push to the tag
# the task definition already names plus --force-new-deployment.
# ---------------------------------------------------------------------------

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

locals {
  deploy_enabled = var.github_repository != null

  deploy_organization    = try(var.github_oidc.organization, null)
  deploy_organization_id = try(var.github_oidc.organization_id, null)
  deploy_repository      = local.deploy_enabled ? "${coalesce(local.deploy_organization, "?")}/${var.github_repository}" : ""

  # With the organization id known, the token's subject is expected to carry
  # it first — which needs the repository's subject template changed; see
  # github_subject_command below. Without it, GitHub's default subject.
  deploy_subject_prefix = local.deploy_organization_id != null ? "repository_owner_id:${local.deploy_organization_id}:" : ""

  deploy_subjects = local.deploy_enabled ? concat(
    [for e in var.github_deploy_environments : "${local.deploy_subject_prefix}repo:${local.deploy_repository}:environment:${e}"],
    [for b in var.github_deploy_branches : "${local.deploy_subject_prefix}repo:${local.deploy_repository}:ref:refs/heads/${b}"],
  ) : []

  deploy_role_name = "${var.name}-deploy"

  ecs_arn_prefix = "arn:${data.aws_partition.current.partition}:ecs:${var.region}:${data.aws_caller_identity.current.account_id}"
  service_arn    = "${local.ecs_arn_prefix}:service/${module.service.cluster_name}/${module.service.service_name}"

  docker_platform = var.cpu_architecture == "ARM64" ? "linux/arm64" : "linux/amd64"
}

data "aws_iam_policy_document" "deploy_trust" {
  count = local.deploy_enabled ? 1 : 0

  statement {
    sid     = "GitHubActionsForThisRepository"
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [try(var.github_oidc.provider_arn, "")]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringLike"
      variable = "token.actions.githubusercontent.com:sub"
      values   = local.deploy_subjects
    }
  }

  lifecycle {
    precondition {
      condition     = var.github_oidc != null
      error_message = "github_repository is set but the platform has no GitHub OIDC provider. Set enable_github_oidc = true and github_organization in stacks/20-workload/envs/qa.tfvars, apply the platform, then this app."
    }

    precondition {
      condition     = length(local.deploy_subjects) > 0
      error_message = "github_repository needs at least one github_deploy_environments or github_deploy_branches entry, or the trust policy would match nothing."
    }
  }
}

resource "aws_iam_role" "deploy" {
  count = local.deploy_enabled ? 1 : 0

  name                 = local.deploy_role_name
  description          = "GitHub Actions deploy role for ${var.app}, assumable only from ${local.deploy_repository}"
  assume_role_policy   = data.aws_iam_policy_document.deploy_trust[0].json
  max_session_duration = 3600

  tags = merge(local.tags, { Name = local.deploy_role_name })

  lifecycle {
    precondition {
      condition     = length(var.ecr_repository_arns) > 0
      error_message = "github_repository needs ecr_repository_arns: the deploy role pushes this app's image there, and with none listed there is nothing to grant push on."
    }
  }
}

data "aws_iam_policy_document" "deploy" {
  count = local.deploy_enabled ? 1 : 0

  # Registry login is account-wide by design of the API; the push below is not.
  statement {
    sid       = "LogInToTheRegistry"
    effect    = "Allow"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }

  statement {
    sid    = "PushThisAppsImage"
    effect = "Allow"

    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:BatchGetImage",
      "ecr:CompleteLayerUpload",
      "ecr:DescribeImages",
      "ecr:DescribeRepositories",
      "ecr:GetDownloadUrlForLayer",
      "ecr:InitiateLayerUpload",
      "ecr:ListImages",
      "ecr:PutImage",
      "ecr:UploadLayerPart",
    ]

    resources = var.ecr_repository_arns
  }

  statement {
    sid       = "RollThisService"
    effect    = "Allow"
    actions   = ["ecs:UpdateService", "ecs:DescribeServices"]
    resources = [local.service_arn]
  }

  statement {
    sid       = "WatchTheRollout"
    effect    = "Allow"
    actions   = ["ecs:DescribeTasks", "ecs:ListTasks"]
    resources = ["*"]

    condition {
      test     = "ArnEquals"
      variable = "ecs:cluster"
      values   = [module.service.cluster_arn]
    }
  }

  # Scoped to the two roles the service already runs as, and to ECS. A forced
  # deployment of the current task definition may not ask for this at all; if
  # it does, this is the narrowest answer, and it grants nothing the service
  # does not already have.
  statement {
    sid       = "PassOnlyThisAppsRoles"
    effect    = "Allow"
    actions   = ["iam:PassRole"]
    resources = [module.service.task_role_arn, module.service.execution_role_arn]

    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["ecs-tasks.amazonaws.com"]
    }
  }
}

resource "aws_iam_role_policy" "deploy" {
  count = local.deploy_enabled ? 1 : 0

  name   = "deploy"
  role   = aws_iam_role.deploy[0].name
  policy = data.aws_iam_policy_document.deploy[0].json
}

# ---------------------------------------------------------------------------
# What to commit in the repository
#
# Rendered here so `make app-output` hands over a workflow with every value
# already filled in. No GitHub expression syntax is used, so nothing has to be
# escaped and the file works as printed.
# ---------------------------------------------------------------------------

locals {
  deploy_environment_line = length(var.github_deploy_environments) > 0 ? "    environment: ${var.github_deploy_environments[0]}   # must match the trust policy; add required reviewers here for a manual gate" : "    # no environment: the trust policy matches the branch instead"

  # A heredoc cannot be one arm of a conditional, so the body is its own local.
  github_workflow = local.deploy_enabled ? local.github_workflow_body : null

  github_workflow_body = <<-EOT
    # .github/workflows/deploy-${var.app}.yml — in ${local.deploy_repository}
    name: deploy ${var.app}
    on:
      push:
        branches: [main]
    permissions:
      id-token: write   # lets the job request an OIDC token; without it there is nothing to trade for the role
      contents: read
    jobs:
      deploy:
        runs-on: ${var.cpu_architecture == "ARM64" ? "ubuntu-24.04-arm   # builds ${local.docker_platform} natively; on ubuntu-latest add docker/setup-qemu-action@v3 first" : "ubuntu-latest"}
    ${local.deploy_environment_line}
        steps:
          - uses: actions/checkout@v4
          - uses: aws-actions/configure-aws-credentials@v4
            with:
              role-to-assume: ${try(aws_iam_role.deploy[0].arn, "")}
              aws-region: ${var.region}
          - uses: aws-actions/amazon-ecr-login@v2
          - run: docker build --platform ${local.docker_platform} -t ${var.container_image} .
          - run: docker push ${var.container_image}
          - run: aws ecs update-service --cluster ${module.service.cluster_name} --service ${module.service.service_name} --force-new-deployment --no-cli-pager
          - run: aws ecs wait services-stable --cluster ${module.service.cluster_name} --service ${module.service.service_name}
  EOT

  # Only when the organization id is part of the trust: GitHub's default
  # subject does not carry it, so the repository has to be told to include it.
  github_subject_command = local.deploy_enabled && local.deploy_organization_id != null ? join(" ", [
    "gh api --method PUT repos/${local.deploy_repository}/actions/oidc/customization/sub",
    "-F use_default=false",
    "-f 'include_claim_keys[]=repository_owner_id'",
    "-f 'include_claim_keys[]=repo'",
    "-f 'include_claim_keys[]=context'",
  ]) : null
}
