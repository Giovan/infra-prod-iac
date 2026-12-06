# ---------------------------------------------------------------------------
# State moves
#
# Renames that would otherwise be a destroy and a create. Each block is a
# one-time migration for an environment applied from an earlier version of
# this code; on a fresh account it matches nothing and does nothing.
# ---------------------------------------------------------------------------

# The load balancer's egress rule became one rule per target port. The
# environment's own service listens on 80, so the old single rule is that
# entry. Without this, Terraform would create the new port-80 rule while the
# old, identical one still exists, and AWS refuses the duplicate.
moved {
  from = module.alb.aws_vpc_security_group_egress_rule.to_targets
  to   = module.alb.aws_vpc_security_group_egress_rule.to_targets["80"]
}
