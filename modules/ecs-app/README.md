# ecs-app

One containerised application in an account that already has a platform: a VPC,
a load balancer, a data tier and a KMS key built by `stacks/20-workload`.

What it adds per application:

- Its own ECS cluster, service, task definition, task role and execution role,
  by way of the shared [`ecs-service`](../ecs-service) module — so an app here
  behaves exactly like the platform's own service, because it is the same code.
- A target group and a **host-based listener rule** on the shared load
  balancer, so N applications share one ALB instead of paying for N.
- Opt-in reachability to the shared Postgres, Valkey and MSK, granted one
  service at a time rather than by default.
- Five alarms on the shared alert topic.

What it deliberately does not do:

- **Create the ECR repository.** The image URI is an input. The repository
  ARNs are a separate input, used to scope the execution role's pull
  permission to those repositories instead of the account-wide managed policy.
- **Touch the load balancer's security group.** The ALB may only forward to
  the ports listed in the platform's `alb_target_ports`, declared once in the
  shared stack. A security group rule is identified by protocol, port and
  source, so letting each app add its own would mean the second app on port
  8080 fails on a duplicate rule.

See [`stacks/30-app`](../../stacks/30-app) for the stack that calls this.
