Adding a logical database

make tunnel ENV=qa DB=primary                    # terminal 1, holds the foreground
make connect                                     # prints the password command
PGPASSWORD=$(...) psql "host=localhost port=5432 sslmode=require dbname=appdb user=dbadmin"

CREATE DATABASE checkout_suite OWNER dbadmin;

Per developer, once:


CREATE ROLE qa_readwrite;
GRANT CONNECT ON DATABASE appdb TO qa_readwrite;
GRANT USAGE, CREATE ON SCHEMA public TO qa_readwrite;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO qa_readwrite;

CREATE USER "giovanni.alfaro" WITH LOGIN;
GRANT rds_iam TO "giovanni.alfaro";
GRANT qa_readwrite TO "giovanni.alfaro";
Then connecting is passwordless:


make tunnel ENV=qa DB=primary
TOKEN=$(aws rds generate-db-auth-token \
  --hostname urbaniqa-qa-primary.xxxx.us-east-2.rds.amazonaws.com \
  --port 5432 --username giovanni.alfaro --region us-east-2)
PGPASSWORD="$TOKEN" psql "host=localhost port=5432 sslmode=require dbname=appdb user=giovanni.alfaro"