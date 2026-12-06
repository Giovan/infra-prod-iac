#!/usr/bin/env bash
#
# create-ecr-pipeline.sh — stamp out one "repo -> ECR -> ECS" unit that mirrors
# the working urbani-prod-auth pipeline and takes it two stages further:
#
#   Source   CodeConnections checkout of the branch
#   Build    CodeBuild builds a MULTI-ARCHITECTURE image (linux/amd64 +
#            linux/arm64 under one tag) and pushes it
#   Deploy   CodeBuild forces a new deployment of the app's ECS service and
#            waits for the circuit breaker's verdict
#   Test     CodeBuild runs tests/api for this one app (stacks/35-ci); absent
#            until that stack exists
#
# Why CodeBuild and not the managed ECRBuildAndPublish action: that action has
# no control over build architecture and always produces amd64. Fargate here
# runs ARM64 (Graviton, ~20% cheaper) while the team's laptops are x86, so one
# tag has to carry both. buildx does that in a single build, with QEMU for the
# non-native half.
#
# Why Deploy is a force-new-deployment and not the managed ECS deploy action:
# Terraform owns the task definition. The managed action registers a revision
# of its own, which Terraform then sees as drift and reverts on the next apply.
# Everything is tagged latest, so a new deployment of the same task definition
# pulls the image that was just pushed.
#
# Idempotent: safe to re-run. Existing resources are reused, not duplicated.
# An existing pipeline is left alone unless UPDATE_EXISTING=1 is set
# (create-all.sh --migrate), in which case its stages are rewritten to what
# this script produces. A pipeline owned by a CloudFormation stack is never
# touched.
#
# Usage:
#   AWS_PROFILE=urbani-prod ./create-ecr-pipeline.sh <app> <full_repo_id> [branch]
#
# Example:
#   AWS_PROFILE=urbani-prod ./create-ecr-pipeline.sh checkout Urbani-App/urbani_app_checkout prod-main
#
# Args:
#   app            short name; the ECR repo becomes urbani-prod/<app>, pipeline urbani-prod-<app>,
#                  and the ECS service urbani-prod-<app>-svc in cluster urbani-prod-<app>-cluster
#   full_repo_id   GitHub "<org>/<repo>" as it appears in the CodeConnections connection
#   branch         branch to build (default: prod-main)

set -euo pipefail

# ---- fixed inputs for this account/environment ----------------------------
ACCOUNT_ID="562974826616"
REGION="us-east-2"
CONNECTION_ARN="arn:aws:codeconnections:us-east-2:562974826616:connection/83fef737-910b-420b-9b5e-21ed19c24d83"
ECR_PREFIX="urbani-prod"          # ECR repo = <ECR_PREFIX>/<app>
PIPELINE_PREFIX="urbani-prod"     # pipeline = <PIPELINE_PREFIX>-<app>
# What stacks/30-app names things: <project>-<environment>-<app>-cluster / -svc.
ECS_NAME_PREFIX="urbani-prod"
# The runner stacks/35-ci creates. Empty string: no Test stage at all.
API_TESTS_PROJECT="${API_TESTS_PROJECT:-urbani-prod-api-tests}"
PLATFORMS="linux/amd64,linux/arm64"                     # what every image is built for
# All ECS in this environment runs ARM64 (Graviton); x86 is only for local dev
# machines. Build on a NATIVE ARM CodeBuild host so the arm64 image is built
# natively (fast) instead of under QEMU emulation, which took ~20-50 min and
# occasionally OOM'd on the old x86 SMALL host. The amd64 half is emulated here
# (for local x86 use) but that leg was always the fast one.
BUILD_TYPE="ARM_CONTAINER"
BUILD_IMAGE="aws/codebuild/amazonlinux2-aarch64-standard:3.0"
BUILD_COMPUTE="BUILD_GENERAL1_LARGE"
BUILD_TIMEOUT_MINUTES=60
# The deploy step is a few API calls and a wait; the smallest host there is.
DEPLOY_COMPUTE="BUILD_GENERAL1_SMALL"
# A rollout of one task takes a minute or two; the circuit breaker needs a few
# failed task starts before it gives up, which is where the rest goes.
DEPLOY_TIMEOUT_MINUTES=20
# ---------------------------------------------------------------------------

app="${1:?usage: create-ecr-pipeline.sh <app> <full_repo_id> [branch]}"
full_repo_id="${2:?missing full_repo_id for app ${1}, e.g. Urbani-App/urbani_app_checkout}"
branch="${3:-prod-main}"

# Checked here as well as in create-all.sh, because this script is also run by
# hand. ECR repository names and S3 bucket names are lowercase-only: an app
# like "delRio" fails at repository creation, after the bucket and roles for it
# already exist.
if [[ ! "${app}" =~ ^[a-z][a-z0-9-]{1,23}$ ]]; then
  echo "app \"${app}\" must be lowercase letters, digits and hyphens, 2-24 characters." >&2
  echo "ECR repository names and S3 bucket names reject capitals; use e.g. del-rio for delRio." >&2
  exit 1
fi
if [[ ! "${full_repo_id}" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]]; then
  echo "full_repo_id \"${full_repo_id}\" is not <org>/<repo>, e.g. Urbani-App/urbani_app_checkout" >&2
  exit 1
fi

ecr_repo="${ECR_PREFIX}/${app}"
pipeline="${PIPELINE_PREFIX}-${app}"
ecr_arn="arn:aws:ecr:${REGION}:${ACCOUNT_ID}:repository/${ecr_repo}"
artifact_bucket="urbani-prod-${app}-pipeline-artifacts-${ACCOUNT_ID}"
pipeline_role="urbani-prod-${app}-pipeline-role"
build_action_role="urbani-prod-${app}-build-action-role"
source_action_role="urbani-prod-${app}-source-action-role"
deploy_action_role="urbani-prod-${app}-deploy-action-role"
codebuild_project="urbani-prod-${app}-build"
codebuild_role="urbani-prod-${app}-build-role"
deploy_project="urbani-prod-${app}-deploy"
deploy_role="urbani-prod-${app}-deploy-role"
log_group="/aws/codepipeline/${pipeline}"
build_log_group="/aws/codebuild/${codebuild_project}"
deploy_log_group="/aws/codebuild/${deploy_project}"
ecs_cluster="${ECS_NAME_PREFIX}-${app}-cluster"
ecs_service="${ECS_NAME_PREFIX}-${app}-svc"
service_arn="arn:aws:ecs:${REGION}:${ACCOUNT_ID}:service/${ecs_cluster}/${ecs_service}"
api_tests_arn="arn:aws:codebuild:${REGION}:${ACCOUNT_ID}:project/${API_TESTS_PROJECT}"

# --- Build-time secrets (opt-in, per app) ----------------------------------
#
# Some Dockerfiles need a BuildKit secret at build time (RUN --mount=type=secret
# ,id=NAME ...) — e.g. a private npm token. Those are NOT image env vars and must
# not be baked into layers. For an app that needs one, map it here:
#   build_secret_arn  the Secrets Manager secret to read at build time
#   build_secret_key  the JSON key inside that secret holding the token
#   build_secret_id   the BuildKit secret id the Dockerfile mounts (--mount=...,id=)
# When set, the build role is granted GetSecretValue on that ARN and the
# buildspec fetches the value and passes `docker buildx build --secret id=...`.
# Leave empty for every app that does not use a build secret (the default); the
# buildspec and policy then stay exactly as before.
build_secret_arn=""
build_secret_key=""
build_secret_id=""
case "${app}" in
  auth)
    # auth's Dockerfile mounts GUARDSQUARE_NPM_TOKEN for a private npm package.
    build_secret_arn="arn:aws:secretsmanager:${REGION}:${ACCOUNT_ID}:secret:prod/ci/guardsquare-npm-token-0XeWVN-QDIn5W"
    build_secret_key="GUARDSQUARE_NPM_TOKEN"
    build_secret_id="GUARDSQUARE_NPM_TOKEN"
    ;;
esac

echo ">> unit: app=${app} repo=${full_repo_id} branch=${branch}"
echo "   ECR=${ecr_repo}  pipeline=${pipeline}  build=${codebuild_project} (${PLATFORMS})  deploy=${ecs_service}"

# --- 1. ECR repository ------------------------------------------------------
if aws ecr describe-repositories --repository-names "${ecr_repo}" >/dev/null 2>&1; then
  echo "   [skip] ECR ${ecr_repo} exists"
else
  aws ecr create-repository \
    --repository-name "${ecr_repo}" \
    --image-tag-mutability MUTABLE \
    --image-scanning-configuration scanOnPush=true \
    --encryption-configuration encryptionType=AES256 >/dev/null
  echo "   [ok]   ECR ${ecr_repo} created"
fi

# --- 2. Artifact bucket (per unit; SSE-KMS aws/s3, TLS-only, public blocked) -
if aws s3api head-bucket --bucket "${artifact_bucket}" >/dev/null 2>&1; then
  echo "   [skip] bucket ${artifact_bucket} exists"
else
  aws s3api create-bucket --bucket "${artifact_bucket}" --region "${REGION}" \
    --create-bucket-configuration LocationConstraint="${REGION}" >/dev/null
  aws s3api put-bucket-encryption --bucket "${artifact_bucket}" \
    --server-side-encryption-configuration \
    '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"aws:kms"}}]}' >/dev/null
  aws s3api put-public-access-block --bucket "${artifact_bucket}" \
    --public-access-block-configuration \
    BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true >/dev/null
  aws s3api put-bucket-policy --bucket "${artifact_bucket}" --policy "$(cat <<POLICY
{"Version":"2012-10-17","Statement":[{"Sid":"DenyInsecureTransport","Effect":"Deny","Principal":{"AWS":"*"},"Action":"s3:*","Resource":["arn:aws:s3:::${artifact_bucket}","arn:aws:s3:::${artifact_bucket}/*"],"Condition":{"Bool":{"aws:SecureTransport":"false"}}}]}
POLICY
)" >/dev/null
  echo "   [ok]   bucket ${artifact_bucket} created"
fi

trust_pipeline='{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"codepipeline.amazonaws.com"},"Action":"sts:AssumeRole"}]}'
trust_account="{\"Version\":\"2012-10-17\",\"Statement\":[{\"Effect\":\"Allow\",\"Principal\":{\"AWS\":\"arn:aws:iam::${ACCOUNT_ID}:root\"},\"Action\":\"sts:AssumeRole\"}]}"
trust_codebuild='{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"codebuild.amazonaws.com"},"Action":"sts:AssumeRole"}]}'

create_role () {  # name trust
  local name="$1" trust="$2"
  if aws iam get-role --role-name "${name}" >/dev/null 2>&1; then
    echo "   [skip] role ${name} exists"
  else
    aws iam create-role --role-name "${name}" --assume-role-policy-document "${trust}" >/dev/null
    echo "   [ok]   role ${name} created"
  fi
}

put_policy () {  # role policyName jsonDoc
  aws iam put-role-policy --role-name "$1" --policy-name "$2" --policy-document "$3" >/dev/null
  echo "   [ok]   policy $2 -> $1"
}

# Create or update a CodeBuild project from a JSON definition.
#
# CodeBuild checks that it can assume the service role at creation time, and a
# role created seconds ago is usually not visible to it yet: the call fails
# with "CodeBuild is not authorized to perform: sts:AssumeRole". Nothing is
# wrong with the role; IAM is eventually consistent. Retry for up to a minute.
upsert_project () {  # name roleName jsonDef
  local name="$1" role="$2" def="$3" attempt=0 out
  if aws codebuild batch-get-projects --names "${name}" --query 'projects[0].name' --output text 2>/dev/null | grep -qx "${name}"; then
    # update-project keeps the buildspec and settings in step with this script
    aws codebuild update-project --cli-input-json "${def}" >/dev/null
    echo "   [ok]   CodeBuild ${name} updated"
    return 0
  fi
  until out="$(aws codebuild create-project --cli-input-json "${def}" 2>&1 >/dev/null)"; do
    attempt=$((attempt + 1))
    if [ "${attempt}" -ge 6 ]; then
      echo "${out}" >&2
      echo "   [FAIL] CodeBuild ${name} could not be created after ${attempt} attempts" >&2
      exit 1
    fi
    echo "   ...    CodeBuild does not see role ${role} yet (attempt ${attempt}/6); waiting 10s"
    sleep 10
  done
  echo "   [ok]   CodeBuild ${name} created"
}

# --- 3. Roles ---------------------------------------------------------------
create_role "${pipeline_role}"      "${trust_pipeline}"
create_role "${source_action_role}" "${trust_account}"
create_role "${build_action_role}"  "${trust_account}"
create_role "${deploy_action_role}" "${trust_account}"

# pipeline role: artifacts + assume the three action roles + its own logs
put_policy "${pipeline_role}" "pipeline" "$(cat <<J
{"Version":"2012-10-17","Statement":[
 {"Sid":"Artifacts","Effect":"Allow","Action":["s3:Abort*","s3:DeleteObject*","s3:GetBucket*","s3:GetObject*","s3:List*","s3:PutObject*"],"Resource":["arn:aws:s3:::${artifact_bucket}","arn:aws:s3:::${artifact_bucket}/*"]},
 {"Sid":"Kms","Effect":"Allow","Action":["kms:Decrypt","kms:GenerateDataKey"],"Resource":"*","Condition":{"StringEquals":{"kms:ViaService":"s3.${REGION}.amazonaws.com"}}},
 {"Sid":"AssumeActions","Effect":"Allow","Action":"sts:AssumeRole","Resource":["arn:aws:iam::${ACCOUNT_ID}:role/${source_action_role}","arn:aws:iam::${ACCOUNT_ID}:role/${build_action_role}","arn:aws:iam::${ACCOUNT_ID}:role/${deploy_action_role}"]},
 {"Sid":"Logs","Effect":"Allow","Action":["logs:CreateLogGroup","logs:CreateLogStream","logs:PutLogEvents"],"Resource":["arn:aws:logs:${REGION}:${ACCOUNT_ID}:log-group:${log_group}","arn:aws:logs:${REGION}:${ACCOUNT_ID}:log-group:${log_group}:*"]}
]}
J
)"

# source action role: use the connection + write source artifact
put_policy "${source_action_role}" "source" "$(cat <<J
{"Version":"2012-10-17","Statement":[
 {"Sid":"UseConnection","Effect":"Allow","Action":"codestar-connections:UseConnection","Resource":"${CONNECTION_ARN}"},
 {"Sid":"Artifacts","Effect":"Allow","Action":["s3:Abort*","s3:DeleteObject*","s3:GetBucket*","s3:GetObject*","s3:List*","s3:PutObject*"],"Resource":["arn:aws:s3:::${artifact_bucket}","arn:aws:s3:::${artifact_bucket}/*"]},
 {"Sid":"Kms","Effect":"Allow","Action":["kms:Decrypt","kms:GenerateDataKey"],"Resource":"*","Condition":{"StringEquals":{"kms:ViaService":"s3.${REGION}.amazonaws.com"}}}
]}
J
)"

# build action role: what CodePipeline assumes to run the CodeBuild project.
# It starts and watches the build; it does not touch ECR itself any more —
# the CodeBuild service role below does that, scoped to this one repository.
put_policy "${build_action_role}" "build" "$(cat <<J
{"Version":"2012-10-17","Statement":[
 {"Sid":"RunBuild","Effect":"Allow","Action":["codebuild:StartBuild","codebuild:BatchGetBuilds","codebuild:StopBuild"],"Resource":"arn:aws:codebuild:${REGION}:${ACCOUNT_ID}:project/${codebuild_project}"},
 {"Sid":"Artifacts","Effect":"Allow","Action":["s3:GetObject","s3:GetObjectVersion","s3:GetBucketLocation","s3:ListBucket","s3:PutObject"],"Resource":["arn:aws:s3:::${artifact_bucket}","arn:aws:s3:::${artifact_bucket}/*"]},
 {"Sid":"Kms","Effect":"Allow","Action":["kms:Decrypt","kms:GenerateDataKey"],"Resource":"*","Condition":{"StringEquals":{"kms:ViaService":"s3.${REGION}.amazonaws.com"}}},
 {"Sid":"Logs","Effect":"Allow","Action":["logs:CreateLogGroup","logs:CreateLogStream","logs:PutLogEvents"],"Resource":["arn:aws:logs:${REGION}:${ACCOUNT_ID}:log-group:${log_group}","arn:aws:logs:${REGION}:${ACCOUNT_ID}:log-group:${log_group}:*"]}
]}
J
)"

# deploy action role: starts and watches the deploy project and, when it
# exists, the shared API test runner. Deploying itself is the deploy project's
# service role, scoped to this app's one service.
put_policy "${deploy_action_role}" "deploy" "$(cat <<J
{"Version":"2012-10-17","Statement":[
 {"Sid":"RunBuilds","Effect":"Allow","Action":["codebuild:StartBuild","codebuild:BatchGetBuilds","codebuild:StopBuild"],"Resource":["arn:aws:codebuild:${REGION}:${ACCOUNT_ID}:project/${deploy_project}","${api_tests_arn}"]},
 {"Sid":"Artifacts","Effect":"Allow","Action":["s3:GetObject","s3:GetObjectVersion","s3:GetBucketLocation","s3:ListBucket"],"Resource":["arn:aws:s3:::${artifact_bucket}","arn:aws:s3:::${artifact_bucket}/*"]},
 {"Sid":"Kms","Effect":"Allow","Action":["kms:Decrypt","kms:GenerateDataKey"],"Resource":"*","Condition":{"StringEquals":{"kms:ViaService":"s3.${REGION}.amazonaws.com"}}},
 {"Sid":"Logs","Effect":"Allow","Action":["logs:CreateLogGroup","logs:CreateLogStream","logs:PutLogEvents"],"Resource":["arn:aws:logs:${REGION}:${ACCOUNT_ID}:log-group:${log_group}","arn:aws:logs:${REGION}:${ACCOUNT_ID}:log-group:${log_group}:*"]}
]}
J
)"

# --- 3b. CodeBuild: the build role and project ------------------------------
#
# The role is what runs inside the build: read the source artifact, write its
# own logs, push to THIS repository and nothing else. Same shape as the
# urbani-prod-auth-build-role that already works.

create_role "${codebuild_role}" "${trust_codebuild}"

# Optional build-secret grant: only when this app declared one above.
build_secret_stmt=""
if [ -n "${build_secret_arn}" ]; then
  build_secret_stmt=" {\"Sid\":\"BuildSecret\",\"Effect\":\"Allow\",\"Action\":[\"secretsmanager:GetSecretValue\"],\"Resource\":\"${build_secret_arn}\"},"
fi

put_policy "${codebuild_role}" "build" "$(cat <<J
{"Version":"2012-10-17","Statement":[
${build_secret_stmt}
 {"Sid":"Logs","Effect":"Allow","Action":["logs:CreateLogGroup","logs:CreateLogStream","logs:PutLogEvents"],"Resource":["arn:aws:logs:${REGION}:${ACCOUNT_ID}:log-group:${build_log_group}","arn:aws:logs:${REGION}:${ACCOUNT_ID}:log-group:${build_log_group}:*"]},
 {"Sid":"SourceArtifact","Effect":"Allow","Action":["s3:GetObject","s3:GetObjectVersion","s3:GetBucketLocation","s3:ListBucket"],"Resource":["arn:aws:s3:::${artifact_bucket}","arn:aws:s3:::${artifact_bucket}/*"]},
 {"Sid":"Kms","Effect":"Allow","Action":["kms:Decrypt","kms:GenerateDataKey"],"Resource":"*","Condition":{"StringEquals":{"kms:ViaService":"s3.${REGION}.amazonaws.com"}}},
 {"Sid":"EcrRepo","Effect":"Allow","Action":["ecr:DescribeRepositories","ecr:DescribeImages","ecr:ListImages","ecr:BatchGetImage","ecr:GetDownloadUrlForLayer","ecr:BatchCheckLayerAvailability","ecr:CompleteLayerUpload","ecr:InitiateLayerUpload","ecr:PutImage","ecr:UploadLayerPart"],"Resource":"${ecr_arn}"},
 {"Sid":"EcrAuth","Effect":"Allow","Action":"ecr:GetAuthorizationToken","Resource":"*"}
]}
J
)"

# The buildspec lives in the project, not in each repository: thirteen repos
# would otherwise each carry a copy. The source is whatever the pipeline hands
# over (the checked-out branch), so the Dockerfile is read from the repo root.
#
#   binfmt      registers QEMU so the non-native platform can be built at all
#   buildx      one builder, both platforms, pushed as a single manifest list
#   imagetools  prints the manifest list at the end, so a build log shows both
#               architectures or it did not do its job
# Build-secret injection (opt-in): when this app declared build_secret_* above,
# add a pre_build line that fetches the token to a file, and a `--secret` flag
# on the buildx command so BuildKit mounts it (RUN --mount=type=secret,id=...).
# Apps without a build secret get the plain buildspec, byte-for-byte as before.
if [ -n "${build_secret_arn}" ]; then
  secret_fetch_line="      - aws secretsmanager get-secret-value --secret-id ${build_secret_arn} --region \$AWS_DEFAULT_REGION --query SecretString --output text | python3 -c \"import sys,json; sys.stdout.write(json.load(sys.stdin)['${build_secret_key}'])\" > /tmp/${build_secret_id}"
  secret_flag="--secret id=${build_secret_id},src=/tmp/${build_secret_id} "
  secret_cleanup_line="      - rm -f /tmp/${build_secret_id}"
else
  secret_fetch_line=""
  secret_flag=""
  secret_cleanup_line=""
fi

buildspec="version: 0.2
phases:
  pre_build:
    commands:
      - aws ecr get-login-password --region \$AWS_DEFAULT_REGION | docker login --username AWS --password-stdin \$ACCOUNT_ID.dkr.ecr.\$AWS_DEFAULT_REGION.amazonaws.com
      - docker run --privileged --rm public.ecr.aws/eks-distro-build-tooling/binfmt-misc:qemu-v9.2.2 --install all
      - docker buildx create --name multiarch --use
      - docker buildx inspect --bootstrap
${secret_fetch_line}
  build:
    commands:
      - docker buildx build --platform \$PLATFORMS -f ./Dockerfile ${secret_flag}-t \$ACCOUNT_ID.dkr.ecr.\$AWS_DEFAULT_REGION.amazonaws.com/\$IMAGE_REPO:\$IMAGE_TAG --push .
  post_build:
    commands:
${secret_cleanup_line}
      - docker buildx imagetools inspect \$ACCOUNT_ID.dkr.ecr.\$AWS_DEFAULT_REGION.amazonaws.com/\$IMAGE_REPO:\$IMAGE_TAG"

# Drop any blank lines left when the optional fetch/cleanup lines are empty.
buildspec="$(printf '%s\n' "${buildspec}" | grep -v '^$')"

project_def="$(python3 - "${codebuild_project}" "${codebuild_role}" "${buildspec}" "${BUILD_TIMEOUT_MINUTES}" <<'PYJ'
import json, sys
name, role, spec, timeout = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4])
print(json.dumps({
  "name": name,
  "description": "Multi-architecture image build for " + name.replace("-build",""),
  "source": {"type": "NO_SOURCE", "buildspec": spec},
  "artifacts": {"type": "NO_ARTIFACTS"},
  "environment": {
    "type": "__BUILD_TYPE__",
    "image": "__BUILD_IMAGE__",
    "computeType": "__BUILD_COMPUTE__",
    "privilegedMode": True,
    "environmentVariables": [
      {"name": "ACCOUNT_ID", "value": "__ACCOUNT_ID__", "type": "PLAINTEXT"},
      {"name": "IMAGE_REPO", "value": "__ECR_REPO__",   "type": "PLAINTEXT"},
      {"name": "IMAGE_TAG",  "value": "latest",         "type": "PLAINTEXT"},
      {"name": "PLATFORMS",  "value": "__PLATFORMS__",  "type": "PLAINTEXT"}
    ]
  },
  "serviceRole": "arn:aws:iam::__ACCOUNT_ID__:role/" + role,
  "timeoutInMinutes": timeout,
  "logsConfig": {"cloudWatchLogs": {"status": "ENABLED", "groupName": "__BUILD_LOG_GROUP__"}}
}))
PYJ
)"
project_def="${project_def//__BUILD_TYPE__/${BUILD_TYPE}}"
project_def="${project_def//__BUILD_IMAGE__/${BUILD_IMAGE}}"
project_def="${project_def//__BUILD_COMPUTE__/${BUILD_COMPUTE}}"
project_def="${project_def//__ACCOUNT_ID__/${ACCOUNT_ID}}"
project_def="${project_def//__ECR_REPO__/${ecr_repo}}"
project_def="${project_def//__PLATFORMS__/${PLATFORMS}}"
project_def="${project_def//__BUILD_LOG_GROUP__/${build_log_group}}"

upsert_project "${codebuild_project}" "${codebuild_role}" "${project_def}"

# --- 3c. CodeBuild: the deploy role and project -----------------------------
#
# The role may describe and force-redeploy this app's one service, and nothing
# else. No iam:PassRole: the task definition is not changed, so no role is
# passed. The source artifact grant is there because CodePipeline downloads
# the input artifact into every CodeBuild action, used or not.

create_role "${deploy_role}" "${trust_codebuild}"

put_policy "${deploy_role}" "deploy" "$(cat <<J
{"Version":"2012-10-17","Statement":[
 {"Sid":"Logs","Effect":"Allow","Action":["logs:CreateLogGroup","logs:CreateLogStream","logs:PutLogEvents"],"Resource":["arn:aws:logs:${REGION}:${ACCOUNT_ID}:log-group:${deploy_log_group}","arn:aws:logs:${REGION}:${ACCOUNT_ID}:log-group:${deploy_log_group}:*"]},
 {"Sid":"SourceArtifact","Effect":"Allow","Action":["s3:GetObject","s3:GetObjectVersion","s3:GetBucketLocation","s3:ListBucket"],"Resource":["arn:aws:s3:::${artifact_bucket}","arn:aws:s3:::${artifact_bucket}/*"]},
 {"Sid":"Kms","Effect":"Allow","Action":["kms:Decrypt","kms:GenerateDataKey"],"Resource":"*","Condition":{"StringEquals":{"kms:ViaService":"s3.${REGION}.amazonaws.com"}}},
 {"Sid":"Service","Effect":"Allow","Action":["ecs:DescribeServices","ecs:UpdateService"],"Resource":"${service_arn}"}
]}
J
)"

# What a deploy is here: a new deployment of the service's current task
# definition, which pulls :latest again, followed by a wait on the ECS
# rollout state. COMPLETED means the new tasks passed their health checks and
# the old ones are gone; FAILED means the circuit breaker gave up and rolled
# back, and the pipeline goes red with the service's own events in the log.
#
# A unit whose service does not exist yet (image built before the app stack is
# applied) succeeds with a notice; set DEPLOY_REQUIRE_SERVICE=1 on the project
# to make that a failure instead.
#
# read -d '' rather than $(cat <<'B'): bash 3.2, which is what /usr/bin/env
# bash resolves to on a Mac without Homebrew's bash, mis-parses a quoted
# here-document inside a command substitution once the body carries nested
# $( ) and quotes, and expands ${APP} at script time ("APP: unbound variable").
# read returns 1 at end of input, hence the || true.
IFS= read -r -d '' deployspec <<'B' || true
version: 0.2
env:
  shell: bash
phases:
  build:
    commands:
      - |
        set -euo pipefail
        cluster="${ECS_NAME_PREFIX}-${APP}-cluster"
        service="${ECS_NAME_PREFIX}-${APP}-svc"
        status="$(aws ecs describe-services --cluster "${cluster}" --services "${service}" --query 'services[0].status' --output text 2>/dev/null || echo MISSING)"
        if [ "${status}" != "ACTIVE" ]; then
          echo "service ${service} in ${cluster} is ${status}: nothing to deploy."
          echo "The image is in ECR; apply stacks/30-app for ${APP} to create the service, then re-run this pipeline."
          if [ "${DEPLOY_REQUIRE_SERVICE:-0}" = "1" ]; then exit 1; fi
          exit 0
        fi
        deployment="$(aws ecs update-service --cluster "${cluster}" --service "${service}" --force-new-deployment \
          --query "service.deployments[?status=='PRIMARY'].id | [0]" --output text)"
        echo "deployment ${deployment} of ${service} started; waiting up to ${DEPLOY_TIMEOUT_MINUTES} minutes"
        deadline=$(( $(date +%s) + DEPLOY_TIMEOUT_MINUTES * 60 ))
        while :; do
          read -r state reason <<<"$(aws ecs describe-services --cluster "${cluster}" --services "${service}" \
            --query "services[0].deployments[?id=='${deployment}'] | [0].[rolloutState, rolloutStateReason]" --output text)"
          echo "$(date -u +%H:%M:%S)  ${state}  ${reason:-}"
          case "${state}" in
            COMPLETED)
              echo "deployed ${APP}: ${service} is running the image tagged latest as of this build"
              exit 0 ;;
            FAILED|None|"")
              echo "deployment ${deployment} failed: the circuit breaker rolled ${service} back. Recent service events:"
              aws ecs describe-services --cluster "${cluster}" --services "${service}" \
                --query 'services[0].events[:8].[createdAt,message]' --output table
              exit 1 ;;
          esac
          if [ "$(date +%s)" -ge "${deadline}" ]; then
            echo "deployment ${deployment} did not finish within ${DEPLOY_TIMEOUT_MINUTES} minutes"
            exit 1
          fi
          sleep 15
        done
B

deploy_def="$(python3 - "${deploy_project}" "${deploy_role}" "${deployspec}" "${DEPLOY_TIMEOUT_MINUTES}" <<'PYJ'
import json, sys
name, role, spec, timeout = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4])
print(json.dumps({
  "name": name,
  "description": "Force a new ECS deployment of " + name.replace("-deploy", "") + " and wait for the circuit breaker",
  "source": {"type": "NO_SOURCE", "buildspec": spec},
  "artifacts": {"type": "NO_ARTIFACTS"},
  "environment": {
    "type": "__BUILD_TYPE__",
    "image": "__BUILD_IMAGE__",
    "computeType": "__DEPLOY_COMPUTE__",
    "privilegedMode": False,
    "environmentVariables": [
      {"name": "APP",                    "value": "__APP__",             "type": "PLAINTEXT"},
      {"name": "ECS_NAME_PREFIX",        "value": "__ECS_NAME_PREFIX__", "type": "PLAINTEXT"},
      {"name": "DEPLOY_TIMEOUT_MINUTES", "value": "__DEPLOY_TIMEOUT__",  "type": "PLAINTEXT"},
      {"name": "DEPLOY_REQUIRE_SERVICE", "value": "0",                   "type": "PLAINTEXT"}
    ]
  },
  "serviceRole": "arn:aws:iam::__ACCOUNT_ID__:role/" + role,
  "timeoutInMinutes": timeout + 5,
  "logsConfig": {"cloudWatchLogs": {"status": "ENABLED", "groupName": "__DEPLOY_LOG_GROUP__"}}
}))
PYJ
)"
deploy_def="${deploy_def//__BUILD_TYPE__/${BUILD_TYPE}}"
deploy_def="${deploy_def//__BUILD_IMAGE__/${BUILD_IMAGE}}"
deploy_def="${deploy_def//__DEPLOY_COMPUTE__/${DEPLOY_COMPUTE}}"
deploy_def="${deploy_def//__APP__/${app}}"
deploy_def="${deploy_def//__ECS_NAME_PREFIX__/${ECS_NAME_PREFIX}}"
deploy_def="${deploy_def//__DEPLOY_TIMEOUT__/${DEPLOY_TIMEOUT_MINUTES}}"
deploy_def="${deploy_def//__ACCOUNT_ID__/${ACCOUNT_ID}}"
deploy_def="${deploy_def//__DEPLOY_LOG_GROUP__/${deploy_log_group}}"

upsert_project "${deploy_project}" "${deploy_role}" "${deploy_def}"

echo "   waiting 10s for IAM propagation..."
sleep 10

# --- 4. Pipeline ------------------------------------------------------------
#
# The Test stage runs the shared API test runner for this one app. It is only
# added when that project exists (make ci-apply); a pipeline that referenced a
# missing project would fail every run at that stage.
test_stage=""
wanted_stages="Source,Build,Deploy"
if [ -n "${API_TESTS_PROJECT}" ]; then
  if aws codebuild batch-get-projects --names "${API_TESTS_PROJECT}" --query 'projects[0].name' --output text 2>/dev/null | grep -qx "${API_TESTS_PROJECT}"; then
    wanted_stages="${wanted_stages},Test"
    test_stage="$(cat <<J
,
  {"name":"Test","actions":[{
    "name":"API_Tests",
    "actionTypeId":{"category":"Test","owner":"AWS","provider":"CodeBuild","version":"1"},
    "runOrder":1,
    "configuration":{"ProjectName":"${API_TESTS_PROJECT}","EnvironmentVariables":"[{\\"name\\":\\"API_TEST_APPS\\",\\"value\\":\\"${app}\\",\\"type\\":\\"PLAINTEXT\\"}]"},
    "inputArtifacts":[{"name":"SourceOutput"}],
    "roleArn":"arn:aws:iam::${ACCOUNT_ID}:role/${deploy_action_role}"}]}
J
)"
  else
    echo "   [note] CodeBuild project ${API_TESTS_PROJECT} does not exist; no Test stage. Apply stacks/35-ci, then re-run with --migrate to add it."
  fi
fi

pipeline_def="$(cat <<J
{"pipeline":{
 "name":"${pipeline}",
 "roleArn":"arn:aws:iam::${ACCOUNT_ID}:role/${pipeline_role}",
 "executionMode":"QUEUED","pipelineType":"V2",
 "artifactStore":{"type":"S3","location":"${artifact_bucket}"},
 "stages":[
  {"name":"Source","actions":[{
    "name":"CodeConnections",
    "actionTypeId":{"category":"Source","owner":"AWS","provider":"CodeStarSourceConnection","version":"1"},
    "runOrder":1,
    "configuration":{"ConnectionArn":"${CONNECTION_ARN}","FullRepositoryId":"${full_repo_id}","BranchName":"${branch}"},
    "outputArtifacts":[{"name":"SourceOutput"}],
    "roleArn":"arn:aws:iam::${ACCOUNT_ID}:role/${source_action_role}"}]},
  {"name":"Build","actions":[{
    "name":"Docker_Build_Tag_and_Push",
    "actionTypeId":{"category":"Build","owner":"AWS","provider":"CodeBuild","version":"1"},
    "runOrder":1,
    "configuration":{"ProjectName":"${codebuild_project}"},
    "inputArtifacts":[{"name":"SourceOutput"}],
    "roleArn":"arn:aws:iam::${ACCOUNT_ID}:role/${build_action_role}"}]},
  {"name":"Deploy","actions":[{
    "name":"ECS_Force_New_Deployment",
    "actionTypeId":{"category":"Build","owner":"AWS","provider":"CodeBuild","version":"1"},
    "runOrder":1,
    "configuration":{"ProjectName":"${deploy_project}"},
    "inputArtifacts":[{"name":"SourceOutput"}],
    "roleArn":"arn:aws:iam::${ACCOUNT_ID}:role/${deploy_action_role}"}]}${test_stage}
 ]
}}
J
)"

if aws codepipeline get-pipeline --name "${pipeline}" >/dev/null 2>&1; then
  current_provider="$(aws codepipeline get-pipeline --name "${pipeline}" \
      --query "pipeline.stages[?name=='Build'].actions[0].actionTypeId.provider | [0]" --output text 2>/dev/null)"
  current_stages="$(aws codepipeline get-pipeline --name "${pipeline}" \
      --query "pipeline.stages[].name" --output text 2>/dev/null | tr '\t' ',')"
  owner_stack="$(aws cloudformation describe-stack-resources --physical-resource-id "${pipeline}" \
      --query 'StackResources[0].StackName' --output text 2>/dev/null || true)"
  if [ -n "${owner_stack}" ] && [ "${owner_stack}" != "None" ]; then
    echo "   [skip] pipeline ${pipeline} is owned by CloudFormation stack ${owner_stack}; add the Deploy and Test stages there"
  elif [ "${current_provider}" = "CodeBuild" ] && [ "${current_stages}" = "${wanted_stages}" ]; then
    echo "   [skip] pipeline ${pipeline} is up to date (${current_stages})"
  elif [ "${UPDATE_EXISTING:-0}" = "1" ]; then
    aws codepipeline update-pipeline --cli-input-json "${pipeline_def}" >/dev/null
    echo "   [ok]   pipeline ${pipeline} updated: ${current_stages} (build on ${current_provider}) -> ${wanted_stages} (build on CodeBuild)"
  else
    echo "   [skip] pipeline ${pipeline} exists with ${current_stages} (build on ${current_provider}); re-run with UPDATE_EXISTING=1 (create-all.sh --migrate) for ${wanted_stages}"
  fi
else
  aws codepipeline create-pipeline --cli-input-json "${pipeline_def}" >/dev/null
  echo "   [ok]   pipeline ${pipeline} created (${wanted_stages})"
fi

echo ">> done: ${pipeline} builds ${full_repo_id}@${branch} -> ${ecr_arn} -> ${ecs_service}"
