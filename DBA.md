1. Move the file into the VPC
Why this works here without new plumbing: the VPC already has an S3 gateway endpoint on the app-tier route tables (modules/network/main.tf:181). An instance in an app subnet reaches S3 without touching the NAT gateway — that is ~$3.40 of NAT charges avoided on 76 GB, and no internet round trip.

Why not the bastion: t4g.micro with a 20 GB root volume (modules/bastion/variables.tf:33). It cannot hold the file, and bastion_root_volume_size isn't even exposed at the stack level — only bastion_instance_type is. A throwaway loader is less work than growing it.

1a. Bucket, once

export AWS_PROFILE=urbani-qa AWS_DEFAULT_REGION=us-east-2
export B=urbaniqa-qa-imports-701179923456

aws s3api create-bucket --bucket $B
aws s3api put-public-access-block --bucket $B \
  --public-access-block-configuration BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
aws s3api put-bucket-encryption --bucket $B \
  --server-side-encryption-configuration '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"},"BucketKeyEnabled":true}]}'
# a dump is not something to keep around
aws s3api put-bucket-lifecycle-configuration --bucket $B --lifecycle-configuration \
  '{"Rules":[{"ID":"expire-imports","Status":"Enabled","Filter":{"Prefix":""},"Expiration":{"Days":7}}]}'
1b. Compress, then upload
Do not upload 76 GB of text. zstd -T0 on a pg_dump plain file typically gives 8–12×, so this is the difference between a day and an hour on your uplink:

cd /Users/giovanni/Documents/repos/urb/backups/urbani-app/2026
zstd -T0 -12 data_prod-urbani-app-db-cluster-21_09_2026.sql   # → ~7-9 GB .zst

aws configure set default.s3.multipart_chunksize 256MB
aws configure set default.s3.max_concurrent_requests 20
aws s3 cp FILENAME.zst s3://$B/
aws s3 cp full_urbani_app_database_13_10_2026.tar.zst s3://$B/
aws s3 cp resumes nothing on failure, so for an upload this size prefer aws s3 sync on the directory — it skips what already landed.

1c. A loader instance that can already reach the database
The database security group allows Postgres by referenced security group only — the ECS tasks SG and the bastion SG (data-access.tf:29). So give the loader the bastion's security group and it is allowed on day one, with no Terraform change. That SG already permits 443 out (S3) and the data-tier ports to the VPC CIDR.

Name the role urbaniqa-qa-* and the KMS key policy lets it decrypt the master secret for free — that is the naming convention the key policy matches.


BASTION=$(aws ec2 describe-instances \
  --filters "Name=tag:Name,Values=urbaniqa-qa-bastion" "Name=instance-state-name,Values=running" \
  --query 'Reservations[].Instances[].InstanceId' --output text)
BASTION_SG=$(aws ec2 describe-instances --instance-ids "$BASTION" \
  --query 'Reservations[0].Instances[0].SecurityGroups[0].GroupId' --output text)
SUBNET=$(aws ec2 describe-instances --instance-ids "$BASTION" \
  --query 'Reservations[0].Instances[0].SubnetId' --output text)   # app subnet, has the S3 route

# role: SSM to get in, S3 to read the dump, Secrets Manager for the password
aws iam create-role --role-name urbaniqa-qa-loader --assume-role-policy-document \
  '{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"ec2.amazonaws.com"},"Action":"sts:AssumeRole"}]}'
aws iam attach-role-policy --role-name urbaniqa-qa-loader \
  --policy-arn arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore
aws iam put-role-policy --role-name urbaniqa-qa-loader --policy-name read-import \
  --policy-document "{\"Version\":\"2012-10-17\",\"Statement\":[
    {\"Effect\":\"Allow\",\"Action\":[\"s3:GetObject\",\"s3:ListBucket\"],
     \"Resource\":[\"arn:aws:s3:::$B\",\"arn:aws:s3:::$B/*\"]},
    {\"Effect\":\"Allow\",\"Action\":[\"secretsmanager:GetSecretValue\"],
     \"Resource\":\"*\"},
    {\"Effect\":\"Allow\",\"Action\":[\"kms:Decrypt\"],\"Resource\":\"*\"}]}"
aws iam create-instance-profile --instance-profile-name urbaniqa-qa-loader
aws iam add-role-to-instance-profile --instance-profile-name urbaniqa-qa-loader --role-name urbaniqa-qa-loader

aws ec2 run-instances \
  --image-id resolve:ssm:/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-arm64 \
  --instance-type c7g.xlarge \
  --subnet-id subnet-0136ab68e2ca19b6b \
  --security-group-ids sg-07df641f5fa09bed9 \
  --no-associate-public-ip-address \
  --iam-instance-profile Name=urbaniqa-qa-loader \
  --block-device-mappings '[{"DeviceName":"/dev/xvda","Ebs":{"VolumeSize":100,"VolumeType":"gp3","Iops":6000,"Throughput":500,"DeleteOnTermination":true}}]' \
  --tag-specifications 'ResourceType=instance,Tags=[{Key=Name,Value=urbaniqa-qa-loader}]'

c7g.xlarge is 4 Graviton vCPU — enough to feed the database and to run pg_restore -j. It costs about $0.145/hour; terminate it when the load finishes.

1d. Load, from inside

# --- ON YOUR LAPTOP -------------------------------------------------------
aws ssm start-session --target i-048a70ac0bcd88af1   # no tunnel, no port forward, no timeout to raise

# --- EVERYTHING BELOW RUNS ON THE LOADER ----------------------------------
#
# The loader authenticates as its instance profile, read from IMDS. It has no
# ~/.aws/config, so an AWS_PROFILE inherited from copying the laptop half of
# this runbook makes every aws call fail with "The config profile (urbani-qa)
# could not be found" — and because the failure is on stdout's producer, the
# visible error is zstd complaining about an unexpected end of file.
unset AWS_PROFILE
export AWS_DEFAULT_REGION=us-east-2
export B=urbaniqa-qa-imports-701179923456        # $B is also laptop-side; set it again here

sudo dnf install -y postgresql16 zstd

# Confirm the instance profile is what is answering before going further.
aws sts get-caller-identity --query Arn --output text   # .../urbaniqa-qa-loader/i-...

export SECRET='arn:aws:secretsmanager:us-east-2:701179923456:secret:rds!db-83a44f93-1ce8-4b2c-a4e5-1ebb8111f2eb-oeIJhE'
export PGPASSWORD=$(aws secretsmanager get-secret-value --secret-id "$SECRET" \
  --query SecretString --output text | python3 -c 'import json,sys;print(json.load(sys.stdin)["password"])')
export PGHOST=urbaniqa-qa-primary.c6xk2icwyqec.us-east-2.rds.amazonaws.com
# export PGUSER=dbadmin PGDATABASE=DB_name_to_import PGSSLMODE=require
export PGUSER=dbadmin PGDATABASE=qa_urbani_app_db PGSSLMODE=require

aws sso-admin provision-permission-set --region us-east-2 \
  --instance-arn arn:aws:sso:::instance/ssoins-6684ece0af340a79 \
  --permission-set-arn arn:aws:sso:::permissionSet/ssoins-6684ece0af340a79/ps-faf4cf2f7422363c \
  --target-type AWS_ACCOUNT --target-id 701179923456

## HOW TO GET the local file pg_dump -h prod-urbani-app-db.cluster-cysshtjmq8u5.us-east-2.rds.amazonaws.com -p 5432 -U postgres -Fc -f urbani_app_database_17_10_2026.custom urbani_app_database

aws s3 cp s3://urbaniqa-qa-imports-701179923456/urbani_app_database_13_10_2026.custom.zst - \
  | zstd -dc > urbani_app_database_13_10_2026.custom

pg_restore -d qa_urbani_app_db -j 4 --no-owner --verbose \
# pg_restore -d qa_urbani_app_db -j 4 --no-owner --verbose --exit-on-error \
  urbani_app_database_13_10_2026.custom

# straight through, no local disk at all. Under screen, so that losing the SSM
# session does not lose the import.
screen -S import
# aws s3 cp s3://$B/data_prod-urbani-app-db-cluster-21_09_2026.sql.zst - \
aws s3 cp s3://urbaniqa-qa-imports-701179923456/full_urbani_app_database_13_10_2026.tar.zst - \
  | zstd -dc \
  | psql -v ON_ERROR_STOP=1
# detach with ctrl-a d; come back with: screen -r import

screen -S import
aws s3 cp s3://urbaniqa-qa-imports-701179923456/data_prod-urbani-app-db-cluster-21_09_2026.sql.zst - \
  | zstd -dc \
  | psql -v ON_ERROR_STOP=1

aws s3 cp s3://urbaniqa-qa-imports-701179923456/urbani_app_database_13_10_2026.custom.zst -
zstd -dc
psql -v ON_ERROR_STOP=1
echo "${PIPESTATUS[@]}"

pg_restore -h urbaniqa-qa-primary.c6xk2icwyqec.us-east-2.rds.amazonaws.com -U postgres -j 7 -d qa_urbani_app_db urbani_app_database_13_10_2026.custom

aws s3 cp s3://urbaniqa-qa-imports-701179923456/data_prod-urbani-app-db-cluster-21_09_2026.sql.zst - \
  | zstd -dc \
  | pg_restore -h urbaniqa-qa-primary.c6xk2icwyqec.us-east-2.rds.amazonaws.com -U dbadmin -j 7 -d qa_urbani_app_db urbani_app_database_13_10_2026.custom -v ON_ERROR_STOP=1

# A pipeline reports the exit status of its LAST command, so psql succeeding
# hides an aws s3 cp that died halfway. Check both:
#   set -o pipefail    before running, or
#   echo "${PIPESTATUS[@]}"   after — three zeros or it did not finish.

Run it under screen or tmux so that losing the SSM session does not lose the import — that is the last remaining reason a session timeout could hurt you, and it costs one word.

Load as dbadmin, not postgres: postgres is NOLOGIN, and dbadmin is a member of it, so every OWNER TO postgres in the dump resolves.

1e. Afterwards

aws ec2 terminate-instances --instance-ids i-0d62e33ebe2f64492
aws s3 rm s3://urbaniqa-qa-imports-701179923456/data_prod-urbani-app-db-cluster-21_09_2026.sql.zst
aws iam remove-role-from-instance-profile --instance-profile-name urbaniqa-qa-loader --role-name urbaniqa-qa-loader
aws iam delete-instance-profile --instance-profile-name urbaniqa-qa-loader
aws iam delete-role-policy --role-name urbaniqa-qa-loader --policy-name read-import
aws iam detach-role-policy --role-name urbaniqa-qa-loader --policy-arn arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore
aws iam delete-role --role-name urbaniqa-qa-loader

2. Custom-format dump
The catch worth knowing before you plan around it: pg_restore -j needs to seek within the archive, so it will not read from a pipe. Streaming from S3 and parallel restore are mutually exclusive. The way to have both benefits is to put a small archive on the loader's disk — which is exactly what -Fc gives you, because it compresses as it writes.

2a. Re-dump at the source

# -Fc is compressed by default (zlib 6); 76 GB of text lands around 8-12 GB
pg_dump -h <prod-cluster-endpoint> -U <user> -d urbani_app \
  -Fc -Z 6 --no-privileges --verbose \
  -f data_prod_21_09_2026.dump
Or -Fd -j 8 for a directory archive, which dumps in parallel too and restores from the same -j:


pg_dump -h <prod-cluster-endpoint> -U <user> -d urbani_app \
  -Fd -j 8 -f data_prod_21_09_2026.dir
tar -cf - data_prod_21_09_2026.dir | zstd -T0 -9 > dump.tar.zst

Directory format is the faster of the two on both ends; custom format is one file, which is easier to move.

2b. Restore in parallel

aws s3 cp s3://$B/data_prod_21_09_2026.dump /mnt/dump.pgc     # ~10 GB onto the 100 GB volume
pg_restore -d appdb -j 8 --no-owner=false --verbose /mnt/dump.pgc
Where the speed actually comes from. A plain .sql file is one long serial transaction stream: psql parses, sends, waits, repeats, on one connection. pg_restore -j 8 opens eight connections and runs table loads and — the expensive part — index and constraint builds concurrently. On a dataset this size the index phase usually dominates, and it is the phase that parallelises best.

2c. Two settings that matter more than the parallelism
Apply these to the instance for the duration of the load, then put them back:


ALTER SYSTEM SET maintenance_work_mem = '2GB';   -- index builds; the default 64MB is the single
ALTER SYSTEM SET max_wal_size = '16GB';          -- biggest cause of a slow restore
SELECT pg_reload_conf();
On RDS these go in a parameter group, not ALTER SYSTEM — and maintenance_work_mem = 2GB is not available to you on a db.t4g.micro, which has 1 GB of RAM in total.

Which is the part that no transport choice fixes: urbaniqa-qa-primary is a db.t4g.micro with a 20 GB volume and 16.6 GB free. Raise allocated_storage and the instance class before any of the above, or the import fails on disk inside the first few minutes regardless of how efficiently it got there.


-----------------

kill 75428 2>/dev/null && echo "killed pid 75428 (port 25443) — that one was mine, from a verification script"
sleep 1
echo "=== still held ==="
for pid in $(pgrep -f session-manager-plugin); do
  port=$(lsof -nP -iTCP -sTCP:LISTEN -a -p "$pid" 2>/dev/null | awk 'NR>1{print $9}' | sed 's/.*://')
  echo "  pid $pid  port ${port:-none}  age $(ps -o etime= -p "$pid" | tr -d ' ')"
done

pid 28639  port 25432  age 01:59
pid 67183  port 15432  age 02:33:31

make db-user NAME=joshua_landa DB=primary PORT=25444    # step around it
kill 92897                                              # or free the default port

Role      joshua_landa  (readwrite) on appdb
  Password  ucgEhgkdDl4txxLWqluvfy7DYDLU
            Shown once; hand it over through a channel you would use for a password, then close this terminal.
            The user connects with:  qa-db psql primary      (PGUSER=joshua_landa if their login differs)

giovanni@Giovans-MacBook-Pro urbani-qa-aws-single-account % make db-user NAME=joshua_landa DB=primary PORT=25444

  Role      joshua_landa  (readwrite) on appdb
  Password  hVKbRx9Rqp5cQjN14vmAJl2DuOM1
            Shown once; hand it over through a channel you would use for a password, then close this terminal.
            The user connects with:  qa-db psql primary      (PGUSER=joshua_landa if their login differs)
---

## Valkey, from a laptop through the bastion

> Every command here takes the bastion from its tag, not from an id. The
> instance is replaced whenever its user_data changes or someone rebuilds it on
> purpose, and a hardcoded id in a runbook fails later with "target not
> connected", which names nothing useful. Set this once per shell:
>
> ```bash
> BASTION=$(aws ec2 describe-instances \
>   --filters "Name=tag:Name,Values=urbaniqa-qa-bastion" "Name=instance-state-name,Values=running" \
>   --query 'Reservations[].Instances[].InstanceId' --output text)
> ```

The cache takes no password: `transit_encryption_mode = "required"` and IAM
auth, so the client sends a 15-minute SigV4 token as the password and must
speak TLS. Verified end to end against `urbaniqa-qa-valkey` (Valkey 8.0.1).

### The tunnel

After `make workload-apply ENV=qa` picks up the new forward target:

```bash
make tunnel DB=valkey            # 127.0.0.1:16379
```

Until then, as an administrator, the AWS-managed document reaches it with no
apply. It is not the documented path on purpose — it tunnels to any address
the bastion can reach, which is what the per-target documents exist to prevent:

```bash
aws ssm start-session --target "$BASTION" \
  --document-name AWS-StartPortForwardingSessionToRemoteHost \
  --parameters '{"host":["master.urbaniqa-qa-valkey.eaw2ez.use1.cache.amazonaws.com"],
                 "portNumber":["6379"],"localPortNumber":["16379"]}'
```

### The client

```bash
redis-cli -h 127.0.0.1 -p 16379 --tls \
  --sni master.urbaniqa-qa-valkey.eaw2ez.use1.cache.amazonaws.com \
  --user urbaniqa-qa-appuser \
  --pass "$(./tools/valkey-token.py)" \
  PING
```

`--sni` is required, not cosmetic. Through the tunnel the server looks like
127.0.0.1, but its certificate is issued for the cache's real hostname; without
a name to verify against, the handshake fails. Reach for `--sni`, not
`--insecure` — the latter also disables the check that you are talking to the
cache at all.

`--pass` puts the token in the process list. On a shared host read it into a
variable first, or use `REDISCLI_AUTH`.

### Things that will look like faults and are not

- **`-ERR IAM Authentication service is not available.`** on the first
  connection after a long idle period. It succeeded on an immediate retry.
  Retry once before investigating.
- **`-WRONGPASS`** does not mean the password is wrong; there is no password.
  It means the token was rejected, and in order of likelihood:

  1. **AWS_PROFILE was not set**, so the token got signed by whatever `[default]`
     resolves to. The tell is the length — a token signed by an SSO session
     carries X-Amz-Security-Token and runs ~1500 characters; one signed without
     a session token is ~315. `valkey-token.py` now prints `signing as <arn>` to
     stderr for exactly this reason. Check it says account 701179923456.
  2. The token is older than 15 minutes. Generate it in the same command that
     uses it, as above.
  3. The signing principal has no `elasticache:Connect` on both the replication
     group and the user — see `urbaniqa-qa-cache-*`.

## More logical databases on the same instance

A Postgres instance holds many databases; the platform builds one per instance
and nothing stops you adding more. No Terraform, no new tunnel, no new secret:
the forward documents and the master secret are per *instance*, and a second
database on `urbaniqa-qa-primary` reaches you down the same tunnel on the same
port. Only the `dbname=` changes.

With `make tunnel DB=primary` running in another terminal:

```bash
PGPASSWORD=$(aws secretsmanager get-secret-value \
  --secret-id 'arn:aws:secretsmanager:us-east-2:701179923456:secret:rds!db-83a44f93-1ce8-4b2c-a4e5-1ebb8111f2eb-oeIJhE' \
  --query SecretString --output text | python3 -c 'import json,sys;print(json.load(sys.stdin)["password"])')
export PGPASSWORD

psql "host=127.0.0.1 port=15432 sslmode=require dbname=appdb user=dbadmin" <<'SQL'
CREATE ROLE checkout_app LOGIN PASSWORD 'generate-one-do-not-reuse';
CREATE DATABASE checkout OWNER checkout_app;
SQL

# Schema privileges are set inside the new database, not from appdb.
psql "host=127.0.0.1 port=15432 sslmode=require dbname=checkout user=dbadmin" <<'SQL'
GRANT CONNECT ON DATABASE checkout TO checkout_app;
GRANT ALL ON SCHEMA public TO checkout_app;
ALTER SCHEMA public OWNER TO checkout_app;
SQL
```

Four things that are easy to get wrong:

- **Teammates' roles do not follow.** `make db-user` grants on the platform's
  own database unless told otherwise, because table privileges live inside
  each database. After creating one, name it for every role that should see
  it: `make db-user NAME=alice DB=primary DATABASES=appdb,checkout
  PASSWORD=keep` (or `DATABASES=all`); `PASSWORD=keep` adds the grants
  without rotating her password. She reaches it with `PGDATABASE=checkout
  ./qa-db psql primary`. The master user must be a member of the database's
  owner role to grant anything there (`GRANT checkout_app TO dbadmin;`, once);
  the script checks and says so. With that in place it also sets the owner's
  default privileges, so tables the app's migrations create later are visible
  without running it again.
- **`CREATE DATABASE` cannot run inside a transaction.** Feed it as its own
  statement; psql heredocs are fine, a `BEGIN ... COMMIT` block is not.
- **Grants on `public` must be issued while connected to the new database.**
  Since Postgres 15 the `public` schema no longer grants CREATE to everyone, so
  a fresh database whose owner was never granted it fails on the first
  `CREATE TABLE` with a permission error that names the schema, not the role.
- **An app reaches it by changing `PGDATABASE` only.** The host, port, security
  group rule and `database_access = ["primary"]` in the app's tfvars all stay
  as they are — those describe the instance. `urbani_app_database` and
  `urbani_static_cdd` were both added this way.

CREATE ROLE media_manager_app LOGIN PASSWORD 'J8TRl16BgMT2y5tJoFDONQInSTKSnzD5p';
CREATE DATABASE media_manager OWNER media_manager_app;

CREATE ROLE eventos_app LOGIN PASSWORD 'ttu4zwZw5t6Vkbr75k7rAsbPEKyUogSQUB';
CREATE DATABASE eventos OWNER eventos_app;

GRANT ALL ON SCHEMA public TO checkout_app;
ALTER SCHEMA public OWNER TO checkout_app;