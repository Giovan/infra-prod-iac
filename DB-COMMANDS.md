What to share
dist/team-kit/ as it stands — three files, and I scanned them: no credentials, no keys, no tokens. The only sensitive-looking word in them is the prose "password" in the instructions. The aws-config.ini carries your real start URL (ssoins-6684ece0af340a79), which matches ~/.aws/config, so it will work unmodified.

What you send separately, per person and out of band, is their database password. Never the folder.

Nothing will work yet, and it isn't the database's fault
The kit's profile asks for a role named UrbaniQA-Developer. That permission set does not exist. Your organization has only the five AWS-predefined sets. I proved the consequence rather than assuming it:


ssm:StartSession            implicitDeny     ← the tunnel qa-db opens
ec2:DescribeInstances       allowed
ssm:DescribeInstanceInformation  allowed

That is a policy simulation against the ReadOnlyAccess role your Backend group already holds on UrbaniQA. They can see the bastion and not reach it. So creating database roles first would give your teammates a password they cannot use.

Identity Center — what exists, what doesn't
State
Instance ssoins-6684ece0af340a79 ("UrbaniProd"), store d-9a67597038, us-east-2	exists
Users: giovanni_alfaro, arturo_lara, fernando_mauro, brandon_trujillo	exist
Groups IoT, Administrators, QA, Backend, DevOps	exist
Group urbaniqa-developers	missing
Permission sets UrbaniQA-Admin / UrbaniQA-Developer	missing
Policies urbaniqa-qa-developer, urbaniqa-qa-bastion-operator in 701179923456	exist — prerequisite met
State bucket in the management account	missing — the actual blocker

Your identity source is Identity Center's own directory, not an external provider: the users carry no SCIM ExternalIds and were created by you. So Terraform can create the groups; I set create_groups = true accordingly.

Today on UrbaniQA: you hold AdministratorAccess, SystemAdministrator and SecurityAudit; brandon_trujillo holds PowerUserAccess and SecurityAudit; the Backend group holds ReadOnlyAccess.

What I prepared
stacks/45-identity/terraform.tfvars — filled from the live instance, and stacks/45-identity/backend.hcl — with the bucket-creation commands in its header, because the management account has no Terraform state bucket at all (47 buckets, none for state). Both are gitignored by this repo's rules, which is deliberate for organization-level values.

One deliberate choice worth your disagreement: I did not point the developer grant at the existing DevOps group, even though it already contains exactly your three teammates and would save a step. DevOps is organization-wide — anyone added to it later would silently gain UrbaniQA access. A dedicated group costs two commands and keeps that decision explicit.

The sequence

export AWS_PROFILE=giovanni_alfaro          # management account
# 1. the state bucket — commands are in backend.hcl's header
# 2. make identity-plan   ← read this one
#    make identity-apply
# 3. add the three teammates to urbaniqa-developers:
aws identitystore create-group-membership --identity-store-id d-9a67597038 \
  --group-id <new urbaniqa-developers id> --member-id UserId=b16be5f0-5071-70e9-fa80-d4945abab25b   # arturo_lara
Then, you run the database roles — not me:

export AWS_PROFILE=urbani-qa
make db-user NAME=arturo_lara DB=primary
db-user.sh prints the generated password exactly once and stores it nowhere. If I run it, that password lands in this transcript. Run it in your own terminal and hand each one over directly.

One detail that will otherwise cost you a support round: qa-db defaults the Postgres user to the teammate's laptop whoami, not their Identity Center username. Either name each role after their local username, or tell them to export PGUSER=arturo_lara. The kit's README mentions it, but it is easy to skim past.

Last thing, since you are about to onboard people: Identity Center MFA is still a console setting nobody has turned on (Settings → Authentication → Always-on). Worth doing before the first teammate signs in rather than after.

Code. master_username now defaults to postgres in modules/rds-postgres/variables.tf:24 and stacks/20-workload/variables.tf:444. db-user.sh and team-kit.py read the name from Terraform outputs, so they follow it with no edit.

Live databases. postgres now exists on both instances — NOLOGIN, carrying rds_superuser, and granted to dbadmin so dbadmin can assign ownership to it. On the primary I also created the other thirteen roles the dump references: app_admin, app_readwrite, app_readonly, readaccess, read_only, urbani_app, dms_replica, and the people vanessa_silva, juan_pablo, mario_rodriguez, roberto_rendon, diana, claudia_jaramillo.

I proved the thing that actually matters rather than assuming it:

CREATE TABLE public._owner_probe(id int);
ALTER TABLE public._owner_probe OWNER TO postgres;   → owner is postgres
DROP TABLE public._owner_probe;
NOLOGIN is deliberate. Existing is all the dump needs, and a second admin login whose password RDS does not rotate is a credential nobody asked for. make db-user upgrades any of these to LOGIN with a password later — enrique_aguirre already had one from your run, and the IF NOT EXISTS guard left it untouched.

One correction on my side: my first pass created a single malformed role because zsh does not word-split an unquoted $4 the way bash does. I dropped it and re-ran under bash; the verification query confirms zero roles with spaces in their names on either instance.

What is still yours to decide. The 105 tables already in appdb are owned by dbadmin, because they were restored before postgres existed. Two ways to fix that, neither of which I ran:

REASSIGN OWNED BY dbadmin TO postgres;    -- in appdb, moves everything dbadmin owns
or re-run the dump now that the roles resolve. The first is one statement but reassigns every object dbadmin owns in that database, so look at what that covers before running it.

The README now records why dbadmin appears throughout its examples and postgres will appear in the next environment.