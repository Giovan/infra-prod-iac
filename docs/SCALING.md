# Scaling plan

How this stack grows, in the order things actually break.

Every section below is **signal → move → what it costs you**. The signal is a
metric and a threshold worth alarming on; the move names the variable in this
repo to change. Quota numbers are typical AWS defaults — verify yours in Service
Quotas before planning around them, since several are per-account and some are
raised on request with a lead time measured in days.

The one rule that matters: **change one dimension at a time and let it settle.**
Most of these moves are online, but several are not, and a stack that grew four
things at once has no way to tell which one helped.

---

## What breaks first

Not in order of how much traffic they handle — in order of how soon you hit
them.

A note on the baseline. This repo ships one environment, `envs/qa.tfvars`, at
QA sizing. The headroom figures below are measured from the **production-shaped
baseline** described in [T0](#t0--the-production-baseline) — `db.t4g.medium`
Multi-AZ, ten tasks on EC2, three brokers — because that is the config these
limits are worth planning against. QA runs well under all of them; read this
document when QA's numbers start moving toward T0, or when the same modules get
pointed at a production account.

| # | Limit | Default headroom | Move is online? |
|---|---|---|---|
| 1 | Database connections | ~250 conns on `db.t4g.medium` | Yes — add RDS Proxy |
| 2 | ECS container instance capacity | `ec2_max_size = 12` | Yes |
| 3 | Kafka broker CPU credits | `kafka.t3.small` is burstable | **No** — broker type change is a rolling replace |
| 4 | Task IP addresses | 753 across three `/24` app subnets | Yes — add a secondary CIDR |
| 5 | Postgres write throughput | One primary, vertical only | **No** — read replicas, then re-architecture |
| 6 | Cache memory | One shard | Yes — resharding is online |

Numbers 3 and 5 are the ones to plan ahead for. Everything else you can do
reactively.

---

## Compute: ECS tasks and capacity

The production account runs tasks on EC2 behind a capacity provider; dev runs
Fargate. They scale differently and hit different walls.

### Signal → move

| Signal | Move |
|---|---|
| Service CPU or memory holds above target for 15 min | Nothing. The target-tracking policy already scales tasks. Confirm it is not pinned at `task_max_count`. |
| Task count pinned at `task_max_count` | Raise `task_max_count`. |
| Tasks stuck in `PROVISIONING`, capacity provider at `ec2_max_size` | Raise `ec2_max_size`. This is the real ceiling, not `task_max_count`. |
| Deployments slow, new tasks wait for instances | Lower `ec2_target_capacity` (90 → 80). Buys warm headroom, costs idle instances. |
| Spot reclaims causing visible errors | Raise `ec2_on_demand_base_capacity`, or `ec2_on_demand_percentage_above_base` from 0 to 30-50. |
| Instances at high CPU but tasks idle | Task sizing is wrong, not fleet sizing. Lower `task_cpu`, raise `task_count`. |

### The two ceilings that are easy to confuse

`task_max_count` caps tasks. `ec2_max_size` caps the instances those tasks run
on. Raising the first without the second gets you tasks that never place. In
Fargate mode only `task_max_count` exists, which is precisely the thing you pay
Fargate for.

### Growing past the current shape

- **10 → 50 tasks.** Raise `task_max_count` and `ec2_max_size`. At 0.5 vCPU per
  task and 2 vCPU per `m7g.large`, budget roughly one instance per three tasks
  plus one for headroom. Nothing structural changes.
- **50 → 200 tasks.** Move `ec2_instance_types` up a size (`m7g.xlarge`,
  `m7g.2xlarge`). Fewer, larger instances bin-pack better and cut the per-instance
  overhead of the agent and the OS. Watch the ENI-per-task cost here — see
  *Network* below.
- **200+ tasks, or several teams deploying.** One service behind one target group
  stops being the right shape. Split into multiple services on the same cluster,
  each with its own target group, routed by ALB listener rules on path or host.
  That is a change to `modules/alb` (multiple target groups) and a second
  instantiation of `modules/ecs-service` sharing the cluster.
- **Bursty, spiky, or unpredictable.** Consider moving the burst portion back to
  Fargate: a capacity provider strategy can mix the EC2 provider with `FARGATE`
  so the baseline is cheap instances and the spike is serverless. The module
  already models strategies as a list; this is a `local.capacity_strategy` change.

### Cost lever, once the shape is stable

Buy a Compute Savings Plan covering the on-demand baseline — it applies to both
EC2 and Fargate. Do this only after the fleet size has been steady for a month;
a plan bought against a shape you are about to change is a worse deal than
on-demand.

---

## Ingress: the load balancer

The ALB scales itself. What runs out is configuration, not capacity.

| Signal | Move |
|---|---|
| `TargetResponseTime` up while task CPU is flat | Downstream. Look at the database and cache, not the ALB. |
| `RejectedConnectionCount` above zero | You are at the LCU connection ceiling. Open a support case. |
| `HTTPCode_ELB_5XX_Count` spiking during deploys | Raise `deregistration_delay` in `modules/alb` so in-flight requests drain. |
| Approaching 1000 targets in a target group | Split the service, as above. |
| Approaching 100 rules on a listener | Consolidate rules, or move to a second ALB per domain. |

Very sharp traffic steps — a launch, a broadcast — can outrun the ALB's own
scaling. AWS no longer pre-warms on request; the answer is a load test that ramps
the way real traffic will, run before the event.

**Beyond one region:** put the ALB behind CloudFront for static and cacheable
paths first — it absorbs a surprising amount of load for very little work. Global
Accelerator or latency-based Route 53 records come after, and only once there is
a second region to route to.

---

## Postgres

The hardest thing here to change late, and the one worth thinking about early.

### Connections come first

Ten tasks with a pool of ten each is 100 connections. A `db.t4g.medium` allows
roughly 250. The arithmetic breaks well before CPU does: **50 tasks at the same
pool size exhausts the instance regardless of how idle it is.**

| Signal | Move |
|---|---|
| `DatabaseConnections` above 60% of max | Put **RDS Proxy** in front. Multiplexes thousands of client connections onto a small pool, and shortens failover. Add it before you need it — retrofitting means a connection-string change across every task. |
| Connections still climbing after Proxy | Lower the per-task pool. Ten tasks with pools of 5 beats 5 tasks with pools of 50. |

### Then read throughput

| Signal | Move |
|---|---|
| `CPUUtilization` above 70% sustained, mostly `SELECT` | Add a read replica; point reporting and analytics traffic at it. `modules/rds-postgres` takes a new instance entry with `replicate_source_db`. |
| `ReadIOPS` at the gp3 baseline | Raise provisioned IOPS, or move to `io2` if latency-sensitive. |
| Replica lag growing under write load | Replicas are not the answer any more. See below. |

### Then writes, which is where it gets structural

Writes go to exactly one primary. That is the wall. In order of increasing
disruption:

1. **Vertical.** `db.t4g.medium` → `db.m7g.large` → `db.r7g.xlarge`. A reboot,
   a couple of minutes with Multi-AZ. Buys roughly an order of magnitude. Do this
   first, always.
2. **Aurora PostgreSQL.** Same wire protocol, so the application does not change.
   Up to 15 low-lag readers, storage that grows on its own, much faster failover.
   Migration is a snapshot restore or DMS — planned, with a maintenance window.
   This is the natural next home for `primary`.
3. **Split by domain.** A `reporting` instance is the first split, and the
   `databases` map takes it as one more key (QA carried one until 2026-09-29
   and dropped it unused). Keep pushing: move each bounded context onto its
   own instance. No distributed transactions, and each piece scales alone.
4. **Partition the big tables.** Native declarative partitioning by time or
   tenant. Application-visible, but it keeps indexes small and makes deleting old
   data a metadata operation instead of a `DELETE` that bloats the table.
5. **Shard.** Only when 1-4 are exhausted. It changes the application's data
   access layer permanently. Nothing in this repo makes it easier, and nothing
   should — it should stay hard enough that you do it deliberately.

**Storage:** `max_allocated_storage` already autoscales the volume, and
`modules/observability` alarms on `FreeStorageSpace` anyway; autoscaling has a
cooldown and cannot save you from a runaway write. The alarm threshold is a
percentage of `allocated_storage`, so it gets more conservative as the volume
grows rather than going stale.

---

## Cache

The cache is already in cluster mode with one shard. That was deliberate: the
client is cluster-aware from day one, so adding shards later is a config change
rather than a client rewrite. This is the single cheapest scaling decision in the
whole stack, and it was made by setting a variable.

| Signal | Move |
|---|---|
| `DatabaseMemoryUsagePercentage` above 75% | Vertical first: raise `cache_node_type`. Simplest and usually enough. |
| Memory high on a node type you do not want to grow | Raise `cache_shards`. Splits the keyspace; resharding is online. |
| `Evictions` climbing while memory is fine | The working set does not fit the policy. Review TTLs before adding hardware. |
| `EngineCPUUtilization` above 70% on one shard | Hot shard — a few keys taking all the traffic. More shards will not fix key skew; fix the key design. |
| Replica lag, or reads too slow | Raise `cache_replicas_per_shard` and read from replicas. |
| `CurrConnections` climbing | Check for a client that opens a connection per request instead of pooling. |

`cache_replicas_per_shard = 0` in dev is a deliberate cost trade: losing the node
loses the cache. Never carry that setting into production — without a replica
there is no failover, and the shard is unavailable until it rebuilds.

---

## Kafka

The one with the most expensive mistake available: `kafka.t3.small` is
**burstable**. It runs on CPU credits, and a sustained load that exhausts them
does not slow down gracefully — producer latency goes vertical. Changing broker
type is a rolling replacement, not a setting.

| Signal | Move |
|---|---|
| `CPUCreditBalance` trending down over a day | Leave `kafka.t3.small` now, before it hits zero. `kafka_broker_instance_type = "kafka.m7g.large"`. |
| `KafkaDataLogsDiskUsed` above 70% | Raise `kafka_broker_volume_size`, or lower `log_retention_hours`. Storage grows online; shrinking it does not. |
| Consumer lag growing while brokers are idle | Consumer-side. More partitions and more consumers — partitions are the unit of parallelism, and a consumer group cannot have more active consumers than partitions. |
| Consumer lag growing while brokers are busy | Broker-side. Bigger brokers, then more of them. |
| Approaching the partition ceiling per broker | Roughly 300 partitions per `t3.small` broker and ~1000 on `m5.large`-class. Bigger brokers, or fewer partitions per topic. |
| Retention needed in months, not days | **Tiered storage.** Offloads old segments to cheap storage transparently. Needs a broker class that supports it, which is another reason to leave `t3.small`. |

### Growing the cluster

Adding brokers is online — `kafka_brokers_per_az` from 1 to 2 takes three brokers
to six. **Partitions do not move on their own.** After expanding you must run a
partition reassignment, or the new brokers sit idle holding nothing. Budget for
that step; it is I/O-heavy and should be rate-limited on a live cluster.

Replication factor is derived from broker count and capped at 3, with
`min.insync.replicas` one below it. That combination — RF 3, min.insync 2 — is
what lets the cluster lose a broker without either losing acknowledged writes or
blocking producers. Do not lower it to save money; two brokers with RF 2 and
min.insync 1 will silently accept writes that a single failure can lose.

### When to stop using this cluster

One cluster shared by every team is fine for a long time. Split it when a single
team's throughput or retention forces a broker size the others do not need, or
when blast radius matters more than cost. `modules/msk` is instantiated per
account, so a second cluster is a second module block.

---

## Network and IP addresses

The quiet one. Nothing warns you until tasks stop placing.

Under `awsvpc` networking **every task consumes one IP from an app subnet.** At
the default `/16` with `subnet_newbits = 8`, each app subnet is a `/24` — 251
usable addresses — so three subnets hold about 753 task IPs, minus the container
instances' own ENIs, minus ENIs held during deployment overlap.

That sounds far away at 10 tasks. At 200 tasks with 200% deployment maximum, it
is closer than it looks.

| Signal | Move |
|---|---|
| Tasks failing to place with an ENI or address error | Out of IPs. |
| App subnet free addresses below 30% | Act now, not at 0%. |

**Before you build:** if you know the account will get large, set
`subnet_newbits = 6` from the start. That makes each tier a `/22` — 1019 usable
addresses — and the tier offsets of 10 and 20 still land cleanly inside a `/16`.
It costs nothing and it is by far the easiest time to do it.

**After you build:** subnets cannot be resized. Associate a secondary CIDR with
the VPC (`aws_vpc_ipv4_cidr_block_association`), add app subnets from it, and add
them to the ECS service's subnet list. Existing tasks are undisturbed.

**Also worth knowing:**

- ENI trunking is already enabled in EC2 mode. It raises ENIs *per instance*, not
  IPs per subnet — it defers instance-level density limits, not subnet
  exhaustion.
- The VPC CIDRs at Urbani do not overlap deliberately: `10.10/16` and
  `10.20/16` are already in use elsewhere, and QA holds `10.30/16`. Keep every
  new account and environment inside a planned block; overlapping ranges are
  what make Transit Gateway impossible later.
- The data tier route tables carry no default route. That is load-bearing for the
  security story. If something in the data tier ever "needs internet", the answer
  is a VPC endpoint, not a route.

---

## NAT and data transfer

Usually invisible until the bill arrives. NAT gateways charge per GB *processed*
on top of the hourly rate, so a chatty service can spend more moving bytes than
running.

| Signal | Move |
|---|---|
| NAT `BytesOutToDestination` high and growing | Find out what is talking. It is usually image pulls, log shipping or S3. |
| Cost dominated by NAT processing | Interface endpoints for the chatty AWS services — already available via `enable_interface_endpoints`. Endpoints have their own hourly cost, so this is a crossover, not a free win. |
| Cross-AZ transfer charges climbing | Traffic crossing AZs between tasks and their data. Worth measuring before optimising; AZ-affinity work usually costs more in complexity than it saves. |
| `ErrorPortAllocation` above zero | One NAT is saturating ports against a single destination. Move off `single_nat_gateway`, which QA uses. |

`single_nat_gateway = true`, which `envs/qa.tfvars` sets, saves roughly
$65/month per AZ dropped and makes one AZ a single point of failure. Correct
for QA, where an outage costs a rerun; never for production, which should set
it to `false`.

---

## Organization and accounts

This repo builds into accounts you already have, and `stacks/10-organization` is
optional. What follows is about when to add more accounts, whoever creates them.

Two accounts and two OUs is the right starting point. It stops being right at
predictable moments.

| Trigger | Move |
|---|---|
| Anyone wants to test a change to production infrastructure | A `Staging` account in a `Workloads` OU. Same `envs/*.tfvars` shape, another file. |
| Security telemetry needs somewhere that workload admins cannot reach | A `Security` OU with a log-archive and an audit account. Org-wide CloudTrail, Config and GuardDuty land here. This is the first gap listed in the README. |
| More than a handful of humans need access | IAM Identity Center with permission sets, replacing per-account roles. Do this before the count of hand-managed roles gets away from you. |
| A CI pipeline needs to deploy | GitHub OIDC provider plus a deploy role per account. No long-lived keys. |
| Shared resources appear — a registry, a hosted zone, a Transit Gateway | A `Shared Services` account, with RAM sharing outward. |
| Accounts need to talk to each other | Transit Gateway in the shared-services account. This is where the non-overlapping CIDR planning above pays for itself. |
| More than ~10 accounts, or compliance arrives | AWS Control Tower. It will want to take over parts of what `stacks/10-organization` does; migrating early is much easier than late. |

**The management account stays empty.** SCPs do not apply to it, which makes it
the one place a guardrail cannot protect you. Nothing but Organizations, billing,
and the state bucket should ever live there.

---

## Staged targets

Concrete configurations, so "the next size up" is a diff rather than a debate.
Costs are rough monthly `us-east-2` figures for the workload account, excluding
data transfer.

### T0 — the production baseline (~$700/mo)

10 tasks, 3 `m7g.large` (1 on-demand + Spot), 2 × `db.t4g.medium` Multi-AZ,
`cache.m7g.large` with one replica, 3 × `kafka.t3.small`.

Handles a real production workload of modest size. Everything is redundant across
AZs. Nothing here is a dead end.

### T1 — first real growth (~$1,500/mo)

```hcl
task_count     = 25
task_max_count = 75
ec2_min_size   = 6
ec2_max_size   = 24

databases = {
  primary   = { db_name = "appdb",       instance_class = "db.m7g.large",  multi_az = true }
  reporting = { db_name = "reportingdb", instance_class = "db.t4g.medium", multi_az = true }
}

kafka_broker_instance_type = "kafka.m7g.large"   # off the burstable class
```

Add RDS Proxy in front of `primary`. Add a read replica if reporting queries are
still hitting it. This is the tier where the burstable Kafka brokers must go.

### T2 — scale-out (~$5,000/mo)

```hcl
task_count         = 80
ec2_instance_types = ["m7g.2xlarge", "m6g.2xlarge"]
ec2_max_size       = 40

cache_shards             = 3
cache_replicas_per_shard = 1

kafka_brokers_per_az     = 2      # 6 brokers; reassign partitions afterwards
kafka_broker_volume_size = 500
```

`primary` moves to Aurora PostgreSQL with two readers. The single ECS service
splits into several behind ALB listener rules. Add a secondary VPC CIDR if app
subnets are past 70% used — and if you set `subnet_newbits = 6` at T0, skip this
line entirely.

### T3 — multi-region

A different kind of change, not a bigger version of the same one. In rough
dependency order:

1. Aurora Global Database for cross-region replication with a defined RPO.
2. The workload stack applied to a second region — it is already parameterised by
   `region`, and the state key already includes the environment.
3. Route 53 latency or failover routing, with health checks per region.
4. Decide, explicitly and in writing, whether the second region is active-active
   or warm standby. This is a data-consistency decision, not an infrastructure
   one, and it drives everything above it.
5. MSK Replicator for cross-region topic mirroring, if the streams matter to the
   failover story.

Do not start T3 because it seems like the next step. Start it because you have a
latency requirement a single region cannot meet, or an availability commitment
that survives losing one.

---

## Before any of it

Two things worth having in place first, because they are what tell you which
section of this document you are actually in:

- **Alarms on the signals above**, not on generic CPU. Most "Signal" rows below
  already have one: `modules/observability` ships them, and `alarm_thresholds`
  in `envs/*.tfvars` is where you move a number that turns out to be wrong for
  your traffic. A row here with no alarm is a gap worth closing.
- **A load test that ramps the way real traffic does.** Every number here is an
  estimate until something has actually pushed the stack over.

Scaling decisions made from a dashboard are cheap. Scaling decisions made from an
incident are not.
