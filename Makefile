.DEFAULT_GOAL := help

TF      ?= terraform
ENV     ?= qa

# One copy of each provider on the machine instead of one per stack. Without
# this, every stack directory holds its own 760 MB AWS provider — twice, since
# validate uses a separate data dir — and the checkout weighs 9 GB. With it,
# init symlinks into the cache. Anyone running terraform directly gets the same
# by putting plugin_cache_dir = "~/.terraform.d/plugin-cache" in ~/.terraformrc.
export TF_PLUGIN_CACHE_DIR ?= $(HOME)/.terraform.d/plugin-cache
WORKLOAD := stacks/20-workload
BACKEND  := $(WORKLOAD)/backends/$(ENV).hcl
VARFILE  := $(WORKLOAD)/envs/$(ENV).tfvars

# The state-bucket stack is per account too, so it takes the same ENV and its
# own var file. Optional, so the stack still works from bare defaults.
BACKEND_STACK   := stacks/00-backend
BACKEND_VARFILE := $(BACKEND_STACK)/envs/$(ENV).tfvars
BACKEND_VAR_ARG := $(if $(wildcard $(BACKEND_VARFILE)),-var-file=envs/$(ENV).tfvars,)

BACKEND_ARG := $(if $(wildcard $(BACKEND)),-backend-config=backends/$(ENV).hcl,)

# One application per state file, selected by APP rather than ENV. The two are
# independent: APP=checkout attaches to whichever environment its backend key
# and platform_state_key point at.
SECURITY_STACK   := stacks/15-account-security
SECURITY_BACKEND := $(SECURITY_STACK)/backends/$(ENV).hcl
SECURITY_VARFILE := $(SECURITY_STACK)/envs/$(ENV).tfvars

ORG_GUARDRAILS         := stacks/40-organization-guardrails
ORG_GUARDRAILS_BACKEND := $(ORG_GUARDRAILS)/backend.hcl

IDENTITY_STACK   := stacks/45-identity
IDENTITY_BACKEND := $(IDENTITY_STACK)/backend.hcl

# SES domain identities and the send policy. Account/region-scoped shared
# infra with a single committed backend.hcl and no per-ENV var file — its
# values are defaults in variables.tf — so it is applied plainly, like the
# organization and identity stacks.
SES_STACK   := stacks/25-ses
SES_BACKEND := $(SES_STACK)/backend.hcl

APP_STACK    := stacks/30-app
APP_BACKEND  := $(APP_STACK)/backends/$(APP).hcl
APP_VARFILE  := $(APP_STACK)/envs/$(APP).tfvars

# One Amplify app per state file, selected by APP, same pattern as 30-app.
AMPLIFY_STACK   := stacks/50-amplify
AMPLIFY_BACKEND := $(AMPLIFY_STACK)/backends/$(APP).hcl
AMPLIFY_VARFILE := $(AMPLIFY_STACK)/envs/$(APP).tfvars

# One API test runner per environment, keyed by ENV like the workload. It
# ships tests/api to CodeBuild, so `make ci-apply` is also how a change to the
# collections reaches CI.
CI_STACK   := stacks/35-ci
CI_BACKEND := $(CI_STACK)/backends/$(ENV).hcl
CI_VARFILE := $(CI_STACK)/envs/$(ENV).tfvars

# The observability proof of concept (AI troubleshooting assistant), keyed by
# ENV like the workload. Its Lambda code is zipped from the stack's lambda/
# directory at plan time, so `make obs-apply` is also how a code change ships.
OBS_STACK   := stacks/38-observability-poc
OBS_BACKEND := $(OBS_STACK)/backends/$(ENV).hcl
OBS_VARFILE := $(OBS_STACK)/envs/$(ENV).tfvars

API_TESTS          := tests/api
API_TIERS_DEFAULT  := health,public,authenticated

# The workload stack must never fall back to local state. Local state is shared
# by every ENV in the working copy, so pointing the stack at a second account
# without a backend config means the new plan refreshes the *previous*
# account's resources, and the first apply overwrites the only record of them —
# leaving a live environment with no state and nobody watching the bill.
#
# One backend config per environment keeps each account's state in its own
# object, which is the whole point of the file.
define require_backend
	@test -f $(BACKEND) || { 		echo ""; 		echo "  Missing $(BACKEND)"; 		echo ""; 		echo "  The workload stack needs its own remote state per environment."; 		echo "  Without it Terraform uses one local state file for every ENV and"; 		echo "  every account, and the next apply silently orphans whatever the"; 		echo "  previous one built."; 		echo ""; 		echo "  cp $(BACKEND).example $(BACKEND)"; 		echo "  \$$EDITOR $(BACKEND)      # set bucket, key and region"; 		echo ""; 		exit 1; 	}
endef

# Region and instance id are read back out of the state so the operations
# targets need no arguments beyond ENV.
TFOUT = $(TF) -chdir=$(WORKLOAD) output -raw

# The operations targets read state through whatever backend the workload
# directory was last initialised against. If that was another environment or
# another account, they would answer about the wrong one — or fail on a bucket
# that no longer exists — so each one first checks the record against ENV's
# backend file and says how to fix it.
define require_current_backend
	@test -f $(BACKEND) || { echo ""; echo "  No $(BACKEND): there is no environment called '$(ENV)' in this checkout."; echo "  Environments here: $$(ls -1 $(WORKLOAD)/backends/*.hcl 2>/dev/null | sed 's|.*/||;s|\.hcl$$||' | tr '\n' ' ')"; echo ""; exit 1; }
	@recorded=$$(python3 -c 'import json; c=json.load(open("$(WORKLOAD)/.terraform/terraform.tfstate")).get("backend",{}).get("config",{}); print(c.get("bucket","?")+"/"+c.get("key","?"))' 2>/dev/null); \
	wanted=$$(awk -F'"' '/^bucket[[:space:]]*=/{b=$$2} /^key[[:space:]]*=/{k=$$2} END{print b"/"k}' $(BACKEND) 2>/dev/null); \
	test -n "$$recorded" -a "$$recorded" = "$$wanted" || { \
		echo ""; \
		echo "  $(WORKLOAD) is initialised against:  $${recorded:-nothing}"; \
		echo "  ENV=$(ENV) expects:                    $$wanted"; \
		echo ""; \
		echo "  Re-point it first:  make workload-init ENV=$(ENV)"; \
		echo ""; \
		exit 1; \
	}
endef

.PHONY: help
help: ## Show this help
	@grep -hE '^[a-zA-Z0-9_-]+:.*?## ' $(MAKEFILE_LIST) \
		| awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-24s\033[0m %s\n", $$1, $$2}'
	@echo ""
	@echo "  Workload targets take ENV=<name>, matching a file in $(WORKLOAD)/envs (default: $(ENV))."
	@echo ""
	@echo "  This repo targets one account: UrbaniQA (701179923456) in us-east-2,"
	@echo "  with one environment, qa. Credentials decide where every target"
	@echo "  builds, so run 'make whoami' first — account_id in envs/qa.tfvars"
	@echo "  is what stops an apply that resolves somewhere else."
	@echo ""
	@echo "    AWS_PROFILE=urbani-qa make workload-apply ENV=qa"
	@echo ""
	@echo "  Order for a new account: backend-apply, security-apply, workload-apply,"
	@echo "  identity-apply (management account), then app-apply per application."
	@echo "  The security baseline goes first so the first apply of anything else"
	@echo "  is already on the record; identity comes right after the platform so"
	@echo "  the credential that built it can be retired."
	@echo ""
	@echo "  App targets take APP=<name>, matching a file in $(APP_STACK)/envs."
	@echo "  Each app has its own state, so one app is never in another's plan:"
	@echo "    make apps                       # what exists"
	@echo "    make app-apply APP=checkout"

# --- Quality ---------------------------------------------------------------

.PHONY: fmt
fmt: ## Rewrite every file to canonical HCL
	$(TF) fmt -recursive

.PHONY: fmt-check
fmt-check: ## Fail if anything is unformatted
	$(TF) fmt -recursive -check -diff

# TF_DATA_DIR points somewhere other than .terraform on purpose. Once a stack
# has been initialised against its real S3 backend, that choice is recorded in
# .terraform, and `init -backend=false` reuses the record and tries to validate
# credentials against it — so validation would fail for anyone who has actually
# applied anything, with an expired-token error that has nothing to do with the
# configuration being valid. A separate data dir has no such record.
VALIDATE_DATA_DIR := .terraform-validate

.PHONY: validate
validate: ## Validate every stack against the provider schema. Needs no credentials.
	@mkdir -p $(TF_PLUGIN_CACHE_DIR)
	@for d in stacks/00-backend stacks/10-organization $(SECURITY_STACK) $(WORKLOAD) $(APP_STACK) $(CI_STACK) $(OBS_STACK) $(AMPLIFY_STACK) $(ORG_GUARDRAILS) $(IDENTITY_STACK); do \
		echo "==> $$d"; \
		TF_DATA_DIR=$(VALIDATE_DATA_DIR) $(TF) -chdir=$$d init -backend=false -input=false >/dev/null || exit 1; \
		TF_DATA_DIR=$(VALIDATE_DATA_DIR) $(TF) -chdir=$$d validate || exit 1; \
	done

.PHONY: whoami
whoami: ## Show which account and identity the current credentials resolve to
	@aws sts get-caller-identity --output table

# The S3 backend validates credentials during `init`, before any Terraform
# resource — the account guards included — is ever evaluated. So a shell with
# no AWS_PROFILE falls back to [default] in ~/.aws/credentials and the run dies
# with "InvalidClientTokenId: The security token included in the request is
# invalid", which says nothing about the actual cause. This turns that into a
# sentence naming the fix, before init runs.
define require_credentials
	@python3 tools/require-credentials.py || exit 1
endef

# --- Stage 1: state bucket (run once per account, local state) -------------

# This stack keeps local state on purpose — it is what creates the bucket the
# others store state in, so it cannot store its own state there. But that local
# state describes one account's bucket, so each account gets its own workspace
# instead of all of them fighting over terraform.tfstate. Without this, running
# it against a second account tries to refresh the first account's bucket and
# fails with AccessDenied on every read.
.PHONY: backend-init backend-plan backend-apply backend-output
backend-init: ## Initialise the state-bucket stack for ENV
	$(call require_credentials)
	@mkdir -p $(TF_PLUGIN_CACHE_DIR)
	$(TF) -chdir=$(BACKEND_STACK) init -input=false
	@$(TF) -chdir=$(BACKEND_STACK) workspace select -or-create $(ENV)

backend-plan: backend-init ## Plan the state bucket for ENV
	$(TF) -chdir=$(BACKEND_STACK) plan $(BACKEND_VAR_ARG)

backend-apply: backend-init ## Create the state bucket for ENV
	$(TF) -chdir=$(BACKEND_STACK) apply $(BACKEND_VAR_ARG)

backend-output: backend-init ## Print the bucket name and a ready-to-paste backend config
	$(TF) -chdir=$(BACKEND_STACK) output

.PHONY: backend-import
backend-import: backend-init ## Adopt an existing state bucket into ENV's workspace. BUCKET=name
	@test -n "$(BUCKET)" || { echo "Set BUCKET to the existing bucket name."; exit 1; }
	$(TF) -chdir=$(BACKEND_STACK) import $(BACKEND_VAR_ARG) aws_s3_bucket.state $(BUCKET)

# --- Stage 1b: account security baseline, once per account -----------------
#
# CloudTrail, GuardDuty, Config, Security Hub and the account-level defaults.
# Before the workload, so the first apply of anything else is already recorded.

define require_security_backend
	@test -f $(SECURITY_BACKEND) || { \
		echo ""; \
		echo "  Missing $(SECURITY_BACKEND)"; \
		echo "  cp $(SECURITY_BACKEND).example $(SECURITY_BACKEND)"; \
		echo ""; \
		exit 1; \
	}
endef

.PHONY: security-init security-plan security-apply security-output
security-init: ## Initialise the account security baseline for ENV
	$(call require_credentials)
	@mkdir -p $(TF_PLUGIN_CACHE_DIR)
	$(call require_security_backend)
	$(TF) -chdir=$(SECURITY_STACK) init -reconfigure -input=false -backend-config=backends/$(ENV).hcl

security-plan: security-init ## Plan CloudTrail, GuardDuty, Config, Security Hub and account defaults for ENV
	$(TF) -chdir=$(SECURITY_STACK) plan -var-file=envs/$(ENV).tfvars

security-apply: security-init ## Build the account security baseline for ENV
	$(TF) -chdir=$(SECURITY_STACK) apply -var-file=envs/$(ENV).tfvars

security-output: ## Show the alert topic, trail, detector and the manual steps left
	$(TF) -chdir=$(SECURITY_STACK) output

.PHONY: security-alarms
security-alarms: ## Show which security alarms are in ALARM right now
	@aws cloudwatch describe-alarms \
		--alarm-name-prefix "$$($(TF) -chdir=$(SECURITY_STACK) output -raw alarm_name_prefix)" \
		--region "$$($(TF) -chdir=$(SECURITY_STACK) output -raw region)" \
		--state-value ALARM \
		--query 'MetricAlarms[].{Alarm:AlarmName,Since:StateUpdatedTimestamp,Why:StateReason}' \
		--output table

# --- SES: domain identities and the send policy ----------------------------

.PHONY: ses-init ses-plan ses-apply ses-output
ses-init: ## Initialise the SES stack
	$(call require_credentials)
	@mkdir -p $(TF_PLUGIN_CACHE_DIR)
	$(TF) -chdir=$(SES_STACK) init -reconfigure -input=false -backend-config=backend.hcl

ses-plan: ses-init ## Plan the SES domain identities and send policy
	$(TF) -chdir=$(SES_STACK) plan

ses-apply: ses-init ## Create the SES identities and send policy
	$(TF) -chdir=$(SES_STACK) apply

ses-output: ## Show the Cloudflare records to publish and the send policy ARN
	$(TF) -chdir=$(SES_STACK) output

# --- Stage 2: workload, once per environment -------------------------------

.PHONY: workload-init workload-plan workload-apply workload-destroy workload-output
workload-init: ## Initialise the workload stack for ENV
	$(call require_credentials)
	@mkdir -p $(TF_PLUGIN_CACHE_DIR)
	$(call require_backend)
	$(TF) -chdir=$(WORKLOAD) init -reconfigure -input=false $(BACKEND_ARG)

workload-plan: workload-init ## Plan the VPC, ALB, ECS, databases, bastion and monitoring for ENV
	$(TF) -chdir=$(WORKLOAD) plan -var-file=envs/$(ENV).tfvars

workload-apply: workload-init ## Build the workload for ENV
	$(TF) -chdir=$(WORKLOAD) apply -var-file=envs/$(ENV).tfvars

workload-destroy: workload-init ## Tear down the workload for ENV
	$(TF) -chdir=$(WORKLOAD) destroy -var-file=envs/$(ENV).tfvars

workload-output: ## Show endpoints and connection commands for ENV
	$(call require_current_backend)
	$(TF) -chdir=$(WORKLOAD) output

# --- Optional: organization ------------------------------------------------
#
# Only for building an organization from scratch. Skip all of it when you
# already have accounts: the workload stack builds into whatever account your
# credentials point at.

ORG_BACKEND := stacks/10-organization/backend.hcl

.PHONY: org-init org-plan org-apply org-output
org-init: ## Initialise the optional organization stack
	@mkdir -p $(TF_PLUGIN_CACHE_DIR)
	@test -f $(ORG_BACKEND) || { \
		echo ""; \
		echo "  Missing $(ORG_BACKEND)"; \
		echo ""; \
		echo "  This stack owns an organization, so its state belongs in S3, not"; \
		echo "  on one laptop. Create the file with bucket, key and region before"; \
		echo "  initialising. See stacks/10-organization/versions.tf."; \
		echo ""; \
		echo "  Skip this stack entirely if you already have the accounts you need."; \
		echo ""; \
		exit 1; \
	}
	$(TF) -chdir=stacks/10-organization init -input=false -backend-config=backend.hcl

org-plan: org-init ## Plan the organization, OUs, accounts and guardrails
	$(TF) -chdir=stacks/10-organization plan

org-apply: org-init ## Create the organization, OUs, accounts and guardrails
	$(TF) -chdir=stacks/10-organization apply

org-output: ## Print the account ids the organization stack created
	$(TF) -chdir=stacks/10-organization output account_ids

# --- Stage 3: applications, once per app -----------------------------------
#
# The platform in stage 2 is built once. Each application is applied here with
# its own state, so creating, redeploying or destroying one app never puts
# another app or the platform itself in the plan.

define require_app
	@test -n "$(APP)" || { \
		echo ""; \
		echo "  Set APP to an application in $(APP_STACK)/envs."; \
		echo ""; \
		echo "  Existing:"; \
		ls -1 $(APP_STACK)/envs/*.tfvars 2>/dev/null | sed 's|.*/|    |;s|\.tfvars$$||' | grep . || echo "    (none yet)"; \
		echo ""; \
		echo "  New one:"; \
		echo "    cp $(APP_STACK)/envs/example.tfvars.example $(APP_STACK)/envs/<app>.tfvars"; \
		echo "    cp $(APP_STACK)/backends/example.hcl.example $(APP_STACK)/backends/<app>.hcl"; \
		echo ""; \
		exit 1; \
	}
	@test -f $(APP_VARFILE) || { echo "  Missing $(APP_VARFILE)"; exit 1; }
	@test -f $(APP_BACKEND) || { \
		echo ""; \
		echo "  Missing $(APP_BACKEND)"; \
		echo ""; \
		echo "  Each app needs its own state key, or applying this one adopts"; \
		echo "  and then destroys whichever app was applied before it."; \
		echo ""; \
		echo "  cp $(APP_STACK)/backends/example.hcl.example $(APP_BACKEND)"; \
		echo "  \$$EDITOR $(APP_BACKEND)      # key = app/$(APP)/terraform.tfstate"; \
		echo ""; \
		exit 1; \
	}
endef

# stacks/30-app is one directory serving many state files, one per APP. The
# init targets re-point it every time, but anything that only reads — or a
# bare `terraform plan` run by hand — uses whatever APP was initialised last,
# and would happily plan app A's variables against app B's (or an empty)
# state as "create everything". This refuses unless the record matches APP.
define require_app_backend
	@recorded=$$(python3 -c 'import json; c=json.load(open("$(APP_STACK)/.terraform/terraform.tfstate")).get("backend",{}).get("config",{}); print(c.get("bucket","?")+"/"+c.get("key","?"))' 2>/dev/null); \
	wanted=$$(awk -F'"' '/^bucket[[:space:]]*=/{b=$$2} /^key[[:space:]]*=/{k=$$2} END{print b"/"k}' $(APP_BACKEND) 2>/dev/null); \
	test -n "$$recorded" -a "$$recorded" = "$$wanted" || { \
		echo ""; \
		echo "  $(APP_STACK) is initialised against:  $${recorded:-nothing}"; \
		echo "  APP=$(APP) expects:                  $$wanted"; \
		echo ""; \
		echo "  Re-point it first:  make app-init APP=$(APP)"; \
		echo ""; \
		exit 1; \
	}
endef

.PHONY: app-new
app-new: ## Scaffold the two files a new application needs. APP=checkout
	@test -n "$(APP)" || { echo "Set APP to the new application's name."; exit 1; }
	@test ! -f $(APP_VARFILE) || { echo "$(APP_VARFILE) already exists."; exit 1; }
	@sed 's/checkout/$(APP)/g' $(APP_STACK)/envs/example.tfvars.example > $(APP_VARFILE)
	@sed 's/checkout/$(APP)/g' $(APP_STACK)/backends/example.hcl.example > $(APP_BACKEND)
	@echo "  Created $(APP_VARFILE)"
	@echo "  Created $(APP_BACKEND)"
	@echo ""
	@echo "  Now set, at minimum:"
	@echo "    container_image         the image this app runs"
	@echo "    ecr_repository_arns     so pull is scoped to that repository"
	@echo "    host_headers            what it answers on"
	@echo "    listener_rule_priority  unique — record it in $(APP_STACK)/README.md"
	@echo ""
	@echo "  Then: make app-plan APP=$(APP)"

.PHONY: apps app-init app-plan app-apply app-destroy app-output
apps: ## List the applications this working copy can build
	@found=$$(ls -1 $(APP_STACK)/envs/*.tfvars 2>/dev/null | sed 's|.*/||;s|\.tfvars$$||'); \
	if [ -n "$$found" ]; then echo "$$found"; \
	else echo "(none yet — cp $(APP_STACK)/envs/example.tfvars.example $(APP_STACK)/envs/<app>.tfvars)"; fi

app-init: ## Initialise the app stack for APP
	$(call require_credentials)
	@mkdir -p $(TF_PLUGIN_CACHE_DIR)
	$(call require_app)
	$(TF) -chdir=$(APP_STACK) init -reconfigure -input=false -backend-config=backends/$(APP).hcl

app-plan: app-init ## Plan one application. APP=checkout
	$(TF) -chdir=$(APP_STACK) plan -var-file=envs/$(APP).tfvars

app-apply: app-init ## Build or redeploy one application. APP=checkout
	$(TF) -chdir=$(APP_STACK) apply -var-file=envs/$(APP).tfvars

app-destroy: app-init ## Remove one application, leaving the platform alone. APP=checkout
	$(TF) -chdir=$(APP_STACK) destroy -var-file=envs/$(APP).tfvars

app-output: ## Show URLs and operational commands for APP
	$(call require_app)
	$(call require_app_backend)
	$(TF) -chdir=$(APP_STACK) output

# A Service Connect task resolves only the apps that had joined when it
# started, so after the apps join one by one, each needs one more start to
# see all the others. Same image and task definition; ECS rolls it like any
# deployment. APPS narrows it to a comma-separated list.
.PHONY: apps-redeploy
apps-redeploy: ## Start fresh tasks for every app, e.g. once all have joined Service Connect. [APPS=payments,recharges]
	$(call require_current_backend)
	@prefix=$$($(TF) -chdir=$(WORKLOAD) output -json platform | python3 -c 'import json,sys; print(json.load(sys.stdin)["name_prefix"])'); \
	region=$$($(TFOUT) region); \
	apps="$(APPS)"; \
	test -n "$$apps" || apps=$$(ls -1 $(APP_STACK)/envs/*.tfvars | sed 's|.*/||;s|\.tfvars$$||' | paste -sd, -); \
	for app in $$(echo "$$apps" | tr ',' ' '); do \
		printf '  %-16s ' "$$app"; \
		aws ecs update-service --region "$$region" \
			--cluster "$$prefix-$$app-cluster" --service "$$prefix-$$app-svc" \
			--force-new-deployment --query 'service.deployments[0].rolloutState' --output text 2>&1 | tail -1; \
	done

# --- Stage 5: Amplify Hosting apps, once per frontend ----------------------
#
# Git-connected web frontends (e.g. the Flutter web CRM). Standalone — no VPC,
# no platform dependency. One app per state file, selected by APP.
#
# The GitHub token for the repo connection is passed out of band and never
# committed:  TF_VAR_access_token=<gh token> make amplify-apply APP=<app>

define require_amplify
	@test -n "$(APP)" || { \
		echo ""; \
		echo "  Set APP to an Amplify app in $(AMPLIFY_STACK)/envs."; \
		echo ""; \
		echo "  Existing:"; \
		ls -1 $(AMPLIFY_STACK)/envs/*.tfvars 2>/dev/null | sed 's|.*/|    |;s|\.tfvars$$||' | grep . || echo "    (none yet)"; \
		echo ""; \
		exit 1; \
	}
	@test -f $(AMPLIFY_VARFILE) || { echo "  Missing $(AMPLIFY_VARFILE)"; exit 1; }
	@test -f $(AMPLIFY_BACKEND) || { \
		echo ""; \
		echo "  Missing $(AMPLIFY_BACKEND)"; \
		echo "  cp $(AMPLIFY_STACK)/backends/example.hcl.example $(AMPLIFY_BACKEND)"; \
		echo "  \$$EDITOR $(AMPLIFY_BACKEND)      # key = amplify/$(APP)/terraform.tfstate"; \
		echo ""; \
		exit 1; \
	}
endef

.PHONY: amplify-new amplifys amplify-init amplify-plan amplify-apply amplify-destroy amplify-output
amplify-new: ## Scaffold the two files a new Amplify app needs. APP=support-qa-crm
	@test -n "$(APP)" || { echo "Set APP to the new Amplify app's name."; exit 1; }
	@test ! -f $(AMPLIFY_VARFILE) || { echo "$(AMPLIFY_VARFILE) already exists."; exit 1; }
	@sed 's/example-web/$(APP)/g' $(AMPLIFY_STACK)/envs/example.tfvars.example > $(AMPLIFY_VARFILE)
	@sed 's|amplify/example/|amplify/$(APP)/|' $(AMPLIFY_STACK)/backends/example.hcl.example > $(AMPLIFY_BACKEND)
	@echo "  Created $(AMPLIFY_VARFILE)"
	@echo "  Created $(AMPLIFY_BACKEND)"
	@echo "  Then: TF_VAR_access_token=<gh token> make amplify-apply APP=$(APP)"

amplifys: ## List the Amplify apps this working copy can build
	@found=$$(ls -1 $(AMPLIFY_STACK)/envs/*.tfvars 2>/dev/null | sed 's|.*/||;s|\.tfvars$$||'); \
	if [ -n "$$found" ]; then echo "$$found"; \
	else echo "(none yet — cp $(AMPLIFY_STACK)/envs/example.tfvars.example $(AMPLIFY_STACK)/envs/<app>.tfvars)"; fi

amplify-init: ## Initialise the Amplify stack for APP
	$(call require_credentials)
	@mkdir -p $(TF_PLUGIN_CACHE_DIR)
	$(call require_amplify)
	$(TF) -chdir=$(AMPLIFY_STACK) init -reconfigure -input=false -backend-config=backends/$(APP).hcl

amplify-plan: amplify-init ## Plan one Amplify app. APP=support-qa-crm
	$(TF) -chdir=$(AMPLIFY_STACK) plan -var-file=envs/$(APP).tfvars

amplify-apply: amplify-init ## Build or update one Amplify app. APP=support-qa-crm
	$(TF) -chdir=$(AMPLIFY_STACK) apply -var-file=envs/$(APP).tfvars

amplify-destroy: amplify-init ## Remove one Amplify app. APP=support-qa-crm
	$(TF) -chdir=$(AMPLIFY_STACK) destroy -var-file=envs/$(APP).tfvars

amplify-output: ## Show the URLs for APP
	$(call require_amplify)
	$(TF) -chdir=$(AMPLIFY_STACK) output

# --- Organization guardrails: from the MANAGEMENT account ------------------
#
# Attaches controls to an organization that already exists: the org trail,
# delegated administrators, SCPs. Needs management-account credentials and its
# own backend.hcl. See stacks/40-organization-guardrails/README.md.

.PHONY: org-guardrails-init org-guardrails-plan org-guardrails-apply org-guardrails-output
org-guardrails-init: ## Initialise the organization guardrails stack (management account)
	$(call require_credentials)
	@mkdir -p $(TF_PLUGIN_CACHE_DIR)
	@test -f $(ORG_GUARDRAILS_BACKEND) || { \
		echo ""; \
		echo "  Missing $(ORG_GUARDRAILS_BACKEND)"; \
		echo ""; \
		echo "  This stack owns organization-wide controls; its state belongs in a"; \
		echo "  bucket in the management account. See $(ORG_GUARDRAILS)/versions.tf"; \
		echo "  and README.md for the one-time setup."; \
		echo ""; \
		exit 1; \
	}
	@test -f $(ORG_GUARDRAILS)/terraform.tfvars || { \
		echo "  Missing $(ORG_GUARDRAILS)/terraform.tfvars"; \
		echo "  cp $(ORG_GUARDRAILS)/terraform.tfvars.example $(ORG_GUARDRAILS)/terraform.tfvars"; \
		exit 1; \
	}
	$(TF) -chdir=$(ORG_GUARDRAILS) init -reconfigure -input=false -backend-config=backend.hcl

org-guardrails-plan: org-guardrails-init ## Plan the organization trail, delegations and SCPs
	$(TF) -chdir=$(ORG_GUARDRAILS) plan

org-guardrails-apply: org-guardrails-init ## Apply the organization trail, delegations and SCPs
	$(TF) -chdir=$(ORG_GUARDRAILS) apply

org-guardrails-output: ## Show what is delegated where and which SCPs attach to what
	$(TF) -chdir=$(ORG_GUARDRAILS) output

# --- Identity Center: from the MANAGEMENT account ---------------------------
#
# Two permission sets and their assignment to the QA account. Runs in Identity
# Center's home region (us-east-2), which is independent of the workload's.
# After the workload, because the developer set attaches policies the
# workload stack creates. See stacks/45-identity/README.md.

.PHONY: identity-init identity-plan identity-apply identity-output
identity-init: ## Initialise the Identity Center stack (management account)
	$(call require_credentials)
	@mkdir -p $(TF_PLUGIN_CACHE_DIR)
	@test -f $(IDENTITY_BACKEND) || { \
		echo ""; \
		echo "  Missing $(IDENTITY_BACKEND)"; \
		echo ""; \
		echo "  This stack is organization-level; its state belongs in a bucket in"; \
		echo "  the management account. See $(IDENTITY_STACK)/versions.tf."; \
		echo ""; \
		exit 1; \
	}
	@test -f $(IDENTITY_STACK)/terraform.tfvars || { \
		echo "  Missing $(IDENTITY_STACK)/terraform.tfvars"; \
		echo "  cp $(IDENTITY_STACK)/terraform.tfvars.example $(IDENTITY_STACK)/terraform.tfvars"; \
		exit 1; \
	}
	$(TF) -chdir=$(IDENTITY_STACK) init -reconfigure -input=false -backend-config=backend.hcl

identity-plan: identity-init ## Plan the permission sets and their assignment to UrbaniQA
	$(TF) -chdir=$(IDENTITY_STACK) plan

identity-apply: identity-init ## Create the permission sets and assign them
	$(TF) -chdir=$(IDENTITY_STACK) apply

identity-output: ## Print the CLI config to paste and the steps left to do by hand
	$(TF) -chdir=$(IDENTITY_STACK) output

# --- Team access ------------------------------------------------------------
#
# What a teammate needs is not this repository: a permission set, a personal
# database role, and three small files rendered from the platform's state.

KIT_DIR           ?= dist/team-kit
KIT_SSO_START_URL ?= https://identitycenter.amazonaws.com/ssoins-6684ece0af340a79
KIT_SSO_REGION    ?= us-east-2
KIT_SSO_SESSION   ?= urbani-qa-env
KIT_ROLE          ?= UrbaniQA-Developer
KIT_PROFILE       ?= urbani-qa-dev
KIT_GROUP         ?= urbaniqa-developers

.PHONY: team-kit
team-kit: ## Render the shareable database-access kit (qa-db script, README, AWS config) into dist/team-kit
	$(call require_current_backend)
	@mkdir -p $(KIT_DIR)
	@$(TF) -chdir=$(WORKLOAD) output -json > $(KIT_DIR)/.outputs.json
	@python3 tools/team-kit.py --outputs $(KIT_DIR)/.outputs.json --out $(KIT_DIR) \
		--sso-start-url "$(KIT_SSO_START_URL)" --sso-region "$(KIT_SSO_REGION)" --sso-session "$(KIT_SSO_SESSION)" \
		--role "$(KIT_ROLE)" --profile "$(KIT_PROFILE)" --group "$(KIT_GROUP)"
	@rm -f $(KIT_DIR)/.outputs.json
	@echo ""
	@echo "  Share $(KIT_DIR)/ as is (no secrets inside). Each teammate also needs:"
	@echo "    - membership of $(KIT_GROUP) in Identity Center  (stacks/45-identity assigns $(KIT_ROLE) to it)"
	@echo "    - a database role:  make db-user NAME=<username> DB=primary"

.PHONY: db-user db-user-drop
db-user: ## Create or reset a teammate's Postgres role through the bastion. NAME=alice DB=primary [MODE=readwrite|readonly] [DATABASES=all|appdb,eventos] [PASSWORD=keep]
	$(call require_current_backend)
	@test -n "$(NAME)" -a -n "$(DB)" || { echo "  Usage: make db-user NAME=alice DB=primary [MODE=readwrite|readonly] [DATABASES=all|appdb,eventos] [PASSWORD=keep]"; exit 1; }
	@TF="$(TF)" tools/db-user.sh $(WORKLOAD) "$(NAME)" "$(DB)" "$(or $(MODE),readwrite)" "$(DATABASES)"

db-user-drop: ## Remove a teammate's Postgres role. NAME=alice DB=primary
	$(call require_current_backend)
	@test -n "$(NAME)" -a -n "$(DB)" || { echo "  Usage: make db-user-drop NAME=alice DB=primary"; exit 1; }
	@TF="$(TF)" tools/db-user.sh $(WORKLOAD) "$(NAME)" "$(DB)" drop

# --- Image pipelines --------------------------------------------------------
#
# One CodePipeline per application repository, building a Docker image into its
# own ECR repository. Not Terraform: these are created with the AWS CLI and
# recorded in tools/ecr-pipelines/units.tsv, which is the only map from GitHub
# repository to ECR repository. See that directory's README.md.

ECR_PIPELINES := tools/ecr-pipelines

.PHONY: ecr-pipelines ecr-pipelines-check ecr-pipelines-migrate
ecr-pipelines-check: ## Validate units.tsv and show which image pipelines would be created
	@$(ECR_PIPELINES)/create-all.sh --dry-run

ecr-pipelines: ## Create any image pipeline listed in units.tsv that does not exist yet
	@$(ECR_PIPELINES)/create-all.sh

ecr-pipelines-migrate: ## Also update existing pipelines: CodeBuild multi-arch build, plus the Deploy and Test stages
	@$(ECR_PIPELINES)/create-all.sh --migrate

# --- API tests -------------------------------------------------------------
#
# tests/api runs the curated Postman collections against an environment's
# public hostnames: from a laptop here, and from CodeBuild through the stack
# below. The same script runs in both; only the environment variables differ.

.PHONY: api-test api-check api-collections
api-test: ## Run the API tests against ENV. [APP=all|slug,slug] [TIERS=health,public,authenticated]
	@API_TEST_ENV=$(ENV) API_TEST_APPS=$(or $(APP),all) API_TEST_TIERS=$(or $(TIERS),$(API_TIERS_DEFAULT)) $(API_TESTS)/run.sh

api-check: ## Validate tests/api: JSON, no credentials, environment and health collection match the app tfvars
	@$(API_TESTS)/check.sh

api-collections: ## Regenerate tests/api from the app tfvars and, when the Postman export is at the repo root, from it
	@python3 $(API_TESTS)/generate.py
	@if test -f urbani.postman_collection.json; then python3 $(API_TESTS)/curate.py; \
	else echo "no urbani.postman_collection.json at the repo root; curated collections left as committed"; fi

define require_ci_backend
	@test -f $(CI_BACKEND) || { \
		echo ""; \
		echo "  Missing $(CI_BACKEND)"; \
		echo "  cp $(CI_STACK)/backends/example.hcl.example $(CI_BACKEND)"; \
		echo ""; \
		exit 1; \
	}
endef

.PHONY: ci-init ci-plan ci-apply ci-output
ci-init: ## Initialise the API test runner stack for ENV
	$(call require_credentials)
	@mkdir -p $(TF_PLUGIN_CACHE_DIR)
	$(call require_ci_backend)
	$(TF) -chdir=$(CI_STACK) init -reconfigure -input=false -backend-config=backends/$(ENV).hcl

ci-plan: ci-init ## Plan the CodeBuild runner, its triggers and the identities secret for ENV
	$(TF) -chdir=$(CI_STACK) plan -var-file=envs/$(ENV).tfvars

ci-apply: api-check ci-init ## Build the API test runner for ENV and upload tests/api to it
	$(TF) -chdir=$(CI_STACK) apply -var-file=envs/$(ENV).tfvars

ci-output: ## Show the runner's project, ready-to-paste commands and the addresses to allow-list in Cloudflare
	$(TF) -chdir=$(CI_STACK) output

# --- Stage 4b: the observability proof of concept, once per environment ----
#
# Collector Lambda on a five-minute schedule, Bedrock with a guardrail, alert
# writer Lambda, DynamoDB, a read-only API for the dashboard. Depends on the
# workload (log groups, alert topic) and on nothing else.

define require_obs_backend
	@test -f $(OBS_BACKEND) || { \
		echo ""; \
		echo "  Missing $(OBS_BACKEND)"; \
		echo "  cp $(OBS_STACK)/backends/example.hcl.example $(OBS_BACKEND)"; \
		echo ""; \
		exit 1; \
	}
endef

.PHONY: obs-test obs-init obs-plan obs-apply obs-destroy obs-output
obs-test: ## Run the proof of concept's Lambda unit tests (no credentials needed)
	@cd $(OBS_STACK)/lambda && python3 -m py_compile collector/handler.py writer/handler.py api/handler.py common/obs_common.py
	@cd $(OBS_STACK)/lambda && PYTHONPATH=common python3 -m unittest discover -s tests

obs-init: ## Initialise the observability proof of concept stack for ENV
	$(call require_credentials)
	@mkdir -p $(TF_PLUGIN_CACHE_DIR)
	$(call require_obs_backend)
	$(TF) -chdir=$(OBS_STACK) init -reconfigure -input=false -backend-config=backends/$(ENV).hcl

obs-plan: obs-init ## Plan the collector, guardrail, writer, alerts table and API for ENV
	$(TF) -chdir=$(OBS_STACK) plan -var-file=envs/$(ENV).tfvars

obs-apply: obs-test obs-init ## Build or update the observability proof of concept for ENV
	$(TF) -chdir=$(OBS_STACK) apply -var-file=envs/$(ENV).tfvars

obs-destroy: obs-init ## Remove the proof of concept, leaving the platform alone
	$(TF) -chdir=$(OBS_STACK) destroy -var-file=envs/$(ENV).tfvars

obs-output: ## Show the API URL, the key command, and how to run the collector by hand
	$(TF) -chdir=$(OBS_STACK) output

# --- Operations ------------------------------------------------------------

.PHONY: bastion
bastion: ## Open a logged Session Manager shell on the ENV bastion
	$(call require_current_backend)
	@test -n "$$($(TFOUT) bastion_instance_id 2>/dev/null)" \
		|| { echo "No bastion in ENV=$(ENV). Is enable_bastion true, and has it been applied?"; exit 1; }
	@sh -c "$$($(TFOUT) bastion_shell_command)"

.PHONY: tunnel
tunnel: ## Forward a database to 127.0.0.1 through the bastion. DB=primary [PORT=15432]
	$(call require_current_backend)
	@cmds=$$($(TF) -chdir=$(WORKLOAD) output -json bastion_forward_commands 2>/dev/null); \
	test -n "$$cmds" -a "$$cmds" != "null" || { echo "  No bastion_forward_commands in ENV=$(ENV)'s state. Is enable_bastion true, and has the workload been applied?"; exit 1; }; \
	test -n "$(DB)" || { echo "  Set DB to one of: $$(echo "$$cmds" | python3 -c 'import json,sys; print(", ".join(json.load(sys.stdin)))')"; exit 1; }; \
	cmd=$$(echo "$$cmds" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("$(DB)", ""))'); \
	test -n "$$cmd" || { echo "  No database called '$(DB)' in ENV=$(ENV). Known: $$(echo "$$cmds" | python3 -c 'import json,sys; print(", ".join(json.load(sys.stdin)))')"; exit 1; }; \
	test -z "$(PORT)" || cmd="$$cmd --parameters '{\"localPortNumber\":[\"$(PORT)\"]}'"; \
	echo "  Forwarding $(DB) to 127.0.0.1$${PORT:+:$(PORT)}; leave this terminal open and connect from another one (make connect prints the psql command)."; \
	exec sh -c "$$cmd"

.PHONY: connect
connect: ## Print every ready-to-paste connection command for ENV
	$(call require_current_backend)
	$(TF) -chdir=$(WORKLOAD) output connect_commands

.PHONY: alarms
alarms: ## Show which of this environment's alarms are currently in ALARM
	$(call require_current_backend)
	@aws cloudwatch describe-alarms \
		--alarm-name-prefix "$$($(TFOUT) alarm_name_prefix)" \
		--region "$$($(TFOUT) region)" \
		--state-value ALARM \
		--query 'MetricAlarms[].{Alarm:AlarmName,Since:StateUpdatedTimestamp,Why:StateReason}' \
		--output table

.PHONY: monitoring
monitoring: ## Print the alert topic, dashboard link and log groups for ENV
	$(call require_current_backend)
	$(TF) -chdir=$(WORKLOAD) output monitoring

.PHONY: cost
cost: ## Print the cost guardrails in force for ENV
	$(call require_current_backend)
	$(TF) -chdir=$(WORKLOAD) output cost_guardrails

.PHONY: cloudflare-ranges-check
cloudflare-ranges-check: ## Compare the Cloudflare ingress preset with Cloudflare's published IPv4 ranges
	@ours=$$(mktemp); theirs=$$(mktemp); \
	grep -oE '"[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/[0-9]+"' $(WORKLOAD)/ingress-presets.tf | tr -d '"' | grep -v '^0\.0\.0\.0/0$$' | sort > $$ours; \
	curl -fsS https://www.cloudflare.com/ips-v4 | sort > $$theirs || { echo "could not fetch https://www.cloudflare.com/ips-v4"; exit 1; }; \
	if diff -u $$ours $$theirs; then echo "ingress-presets.tf matches Cloudflare's published IPv4 ranges"; \
	else echo ""; echo "  ingress-presets.tf is stale. Update cloudflare_ipv4_ranges from the diff above and apply the platform."; exit 1; fi; \
	rm -f $$ours $$theirs

.PHONY: data-access
data-access: ## List every security group rule granting access to the data tier
	$(call require_current_backend)
	@echo "Rules on the shared data-tier security groups. The platform's own are in"
	@echo "stacks/20-workload/data-access.tf; the rest were added by app stacks."
	@echo ""
	@for sg in $$($(TF) -chdir=$(WORKLOAD) output -json platform \
		| python3 -c 'import json,sys; p=json.load(sys.stdin); print(" ".join(filter(None, [p["databases"]["security_group_id"], (p["cache"] or {}).get("security_group_id"), (p["kafka"] or {}).get("security_group_id")])))'); do \
		aws ec2 describe-security-group-rules \
			--filters Name=group-id,Values=$$sg \
			--region "$$($(TFOUT) region)" \
			--query 'SecurityGroupRules[?IsEgress==`false`].{Group:GroupId,Port:FromPort,Source:ReferencedGroupInfo.GroupId,Why:Description}' \
			--output table; \
	done

.PHONY: clean
clean: ## Remove every stack's .terraform and plan files (backend records included; re-run the init targets after)
	find . -type d -name .terraform -prune -exec rm -rf {} +
	find . -type d -name $(VALIDATE_DATA_DIR) -prune -exec rm -rf {} +
	find . -type f -name '*.tfplan' -delete

.PHONY: slim
slim: ## Replace per-stack provider copies with symlinks into the shared cache. Needs no credentials.
	@mkdir -p $(TF_PLUGIN_CACHE_DIR)
	@# The backend record in .terraform/terraform.tfstate makes even `init
	@# -backend=false` validate credentials, so it is set aside while the
	@# providers are reinstalled and put back untouched afterwards.
	@for d in stacks/*/; do \
		echo "==> $$d"; \
		rm -rf $$d.terraform/providers $$d$(VALIDATE_DATA_DIR)/providers; \
		rec=$$d.terraform/terraform.tfstate; \
		[ -f $$rec ] && mv $$rec $$rec.slim; \
		$(TF) -chdir=$$d init -backend=false -input=false >/dev/null; rc=$$?; \
		[ -f $$rec.slim ] && mv $$rec.slim $$rec; \
		[ $$rc -eq 0 ] || exit $$rc; \
		TF_DATA_DIR=$(VALIDATE_DATA_DIR) $(TF) -chdir=$$d init -backend=false -input=false >/dev/null || exit 1; \
	done
	@du -sh . | sed 's/^/  checkout now: /'
