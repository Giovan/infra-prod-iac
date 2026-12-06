# ---------------------------------------------------------------------------
# Interface endpoint policies
#
# An interface endpoint with no policy carries the AWS default: every action,
# every principal, every resource. That is a data path out of the VPC as much
# as a way in — anything inside the VPC can use your own endpoint to reach a
# resource in an account you do not control.
#
# The policy below draws the account perimeter and nothing more. It is
# deliberately not a least-privilege IAM policy: an endpoint policy that tries
# to enumerate actions fails in a confusing way the first time a legitimate
# caller needs one that was not foreseen, and the identity-side restrictions
# already live where they can be reasoned about — the task execution role, the
# bastion operator policy, and the KMS key policy.
#
# What this does stop: using this VPC's endpoint to read a secret belonging to
# somebody else's account, which is the exfiltration path an endpoint without a
# policy quietly provides.
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "secretsmanager_endpoint" {
  count = var.secretsmanager_endpoint_account_perimeter ? 1 : 0

  statement {
    sid    = "ThisAccountsPrincipalsAndSecretsOnly"
    effect = "Allow"

    principals {
      type        = "AWS"
      identifiers = ["*"]
    }

    actions = ["secretsmanager:*"]

    # Only secrets that live in this account, in this region.
    resources = ["arn:aws:secretsmanager:${var.region}:${local.account_id}:secret:*"]

    # And only when the caller belongs to this account, so a set of credentials
    # from elsewhere cannot be used from inside this VPC.
    condition {
      test     = "StringEquals"
      variable = "aws:PrincipalAccount"
      values   = [local.account_id]
    }
  }
}

locals {
  # Only services actually being created can carry a policy; the module filters
  # again on its side, so an entry for a service that is switched off is inert
  # rather than an error.
  interface_endpoint_policies = merge(
    var.secretsmanager_endpoint_account_perimeter ? {
      secretsmanager = data.aws_iam_policy_document.secretsmanager_endpoint[0].json
    } : {},
  )
}
