Move the file into the VPC

Why this works here without new plumbing: the VPC already has an S3 gateway endpoint on the app-tier route tables (modules/network/main.tf:181). An instance in an app subnet reaches S3 without touching the NAT gateway — that is ~$3.40 of NAT charges avoided on 76 GB, and no internet round trip.

Why not the bastion: t4g.micro with a 20 GB root volume (modules/bastion/variables.tf:33). It cannot hold the file, and bastion_root_volume_size isn't even exposed at the stack level — only bastion_instance_type is. A throwaway loader is less work than growing it.

1a. Bucket, once

export AWS_PROFILE=urbani-qa AWS_DEFAULT_REGION=us-east-2
B=urbaniqa-qa-imports-701179923456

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
aws s3 cp data_prod-urbani-app-db-cluster-21_09_2026.sql.zst s3://$B/
aws s3 cp resumes nothing on failure, so for an upload this size prefer aws s3 sync on the directory — it skips what already landed.

1c. A loader instance that can already reach the database
The database security group allows Postgres by referenced security group only — the ECS tasks SG and the bastion SG (data-access.tf:29). So give the loader the bastion's security group and it is allowed on day one, with no Terraform change. That SG already permits 443 out (S3) and the data-tier ports to the VPC CIDR.

Name the role urbaniqa-qa-* and the KMS key policy lets it decrypt the master secret for free — that is the naming convention the key policy matches.

BASTION_SG=$(aws ec2 describe-instances --instance-ids i-0fdde5419f1b20914 \
  --query 'Reservations[0].Instances[0].SecurityGroups[0].GroupId' --output text)
SUBNET=$(aws ec2 describe-instances --instance-ids i-0fdde5419f1b20914 \
  --query 'Reservations[0].Instances[0].SubnetId' --output text)   # app subnet, has the S3 route

# role: SSM to get in, S3 to read the dump, Secrets Manager for the password
aws iam create-role --role-name urbaniqa-qa-loader --assume-role-policy-document \
  '{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"ec2.amazonaws.com"},"Action":"sts:AssumeRole"}]}'
aws iam attach-role-policy --role-name urbaniqa-qa-loader \
  --policy-arn arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore
# Guard: $B must be set, or the Resource ARNs render as "arn:aws:s3:::" (empty
# bucket) and the role gets a policy that matches nothing -> 403 on GetObject.
: "${B:?Set B=urbaniqa-qa-imports-701179923456 first; an empty B writes a broken policy}"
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
  --subnet-id "$SUBNET" --security-group-ids "$BASTION_SG" \
  --no-associate-public-ip-address \
  --iam-instance-profile Name=urbaniqa-qa-loader \
  --block-device-mappings '[{"DeviceName":"/dev/xvda","Ebs":{"VolumeSize":100,"VolumeType":"gp3","Iops":6000,"Throughput":500,"DeleteOnTermination":true}}]' \
  --tag-specifications 'ResourceType=instance,Tags=[{Key=Name,Value=urbaniqa-qa-loader}]'
c7g.xlarge is 4 Graviton vCPU — enough to feed the database and to run pg_restore -j. It costs about $0.145/hour; terminate it when the load finishes.

1d. Load, from inside

aws ssm start-session --target <loader-id>          # no tunnel, no port forward, no timeout to raise
sudo dnf install -y postgresql16 zstd
SECRET=$(aws secretsmanager list-secrets --query "SecretList[?contains(Name,'rds!db')].ARN | [0]" --output text)
export PGPASSWORD=$(aws secretsmanager get-secret-value --secret-id "$SECRET" \
  --query SecretString --output text | python3 -c 'import json,sys;print(json.load(sys.stdin)["password"])')
export PGHOST=urbaniqa-qa-primary.c6xk2icwyqec.us-east-2.rds.amazonaws.com
export PGUSER=dbadmin PGDATABASE=appdb PGSSLMODE=require

# straight through, no local disk at all
# ONLY for a plain-SQL dump (*.sql.zst). A *.tar.zst file is a tar of a
# pg_dump directory (-Fd) archive: piping it into psql feeds tar/binary bytes
# to psql ("invalid command ...", then Broken pipe). For *.tar.zst, do NOT use
# this command — download to disk, untar, and pg_restore (see section 2b).
aws s3 cp s3://$B/data_prod-urbani-app-db-cluster-21_09_2026.sql.zst - \
  | zstd -dc \
  | psql -v ON_ERROR_STOP=1
Run it under screen or tmux so that losing the SSM session does not lose the import — that is the last remaining reason a session timeout could hurt you, and it costs one word.

Load as dbadmin, not postgres: postgres is NOLOGIN, and dbadmin is a member of it, so every OWNER TO postgres in the dump resolves.

1e. Afterwards

aws ec2 terminate-instances --instance-ids <loader-id>
aws s3 rm s3://$B/data_prod-urbani-app-db-cluster-21_09_2026.sql.zst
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

For a *.tar.zst directory archive (the -Fd path above, e.g.
full_urbani_app_database_13_10_2026.tar.zst) you cannot stream into psql or
pg_restore — pg_restore -j must seek, so it reads a directory on disk. Land it,
untar, then restore the extracted directory:

aws s3 cp s3://$B/full_urbani_app_database_13_10_2026.tar.zst /mnt/dump.tar.zst
cd /mnt && zstd -dc dump.tar.zst | tar -xf -     # creates /mnt/<dumpdir>/ (see: tar -tf)
pg_restore -d appdb -j 8 --no-owner=false --verbose /mnt/<dumpdir>
Where the speed actually comes from. A plain .sql file is one long serial transaction stream: psql parses, sends, waits, repeats, on one connection. pg_restore -j 8 opens eight connections and runs table loads and — the expensive part — index and constraint builds concurrently. On a dataset this size the index phase usually dominates, and it is the phase that parallelises best.

2c. Two settings that matter more than the parallelism
Apply these to the instance for the duration of the load, then put them back:

ALTER SYSTEM SET maintenance_work_mem = '2GB';   -- index builds; the default 64MB is the single
ALTER SYSTEM SET max_wal_size = '16GB';          -- biggest cause of a slow restore
SELECT pg_reload_conf();
On RDS these go in a parameter group, not ALTER SYSTEM — and maintenance_work_mem = 2GB is not available to you on a db.t4g.micro, which has 1 GB of RAM in total.

Which is the part that no transport choice fixes: urbaniqa-qa-primary is a db.t4g.micro with a 20 GB volume and 16.6 GB free. Raise allocated_storage and the instance class before any of the above, or the import fails on disk inside the first few minutes regardless of how efficiently it got there.
