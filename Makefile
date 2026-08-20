# RKE2 Private Cloud Platform — task surface
#
# Two kinds of target live here.
#
#   Stages    Build or change a platform. They need credentials, a reachable
#             environment, and the declarative sources for that stage. Each
#             one maps to a stage in the deployment model in README.md.
#
#   Checks    Operate on this repository alone. They need no cluster, no
#             hypervisor and no credential, which is why pull-request CI can
#             run all of them.
#
# Select an environment with PLATFORM_ENV. The default is the worked example
# that ships with the repository, so every check runs out of the box:
#
#   make validate-config
#   make validate-config PLATFORM_ENV=production \
#        PLATFORM_CONFIG=config/environments/production.yaml

SHELL       := /bin/bash
.SHELLFLAGS := -eu -o pipefail -c
.DEFAULT_GOAL := help

PLATFORM_ENV     ?= lab
PLATFORM_CONFIG  ?= config/examples/$(PLATFORM_ENV).yaml
export PLATFORM_ENV
export PLATFORM_CONFIG

TF        := terraform -chdir=terraform/environments/$(PLATFORM_ENV)
ANSIBLE   := ansible-playbook -i ansible/inventories/$(PLATFORM_ENV)
HELMFILE  := helmfile -e $(PLATFORM_ENV) -f helmfile/helmfile.yaml.gotmpl

MERMAID_DIR := docs/assets/diagrams/mermaid
MERMAID_SRC := $(wildcard $(MERMAID_DIR)/*.mmd)

# A stage refuses to half-run. If the declarative source for it is not
# committed yet, say which path is missing and stop, rather than applying a
# partial change and leaving an operator to work out what happened.
define require_sources
	@if [ -z "$$(find $(1) -mindepth 1 -not -name 'README.md' -print -quit 2>/dev/null)" ]; then \
	  printf 'no sources in %s yet.\n' '$(1)'; \
	  printf 'The contract this stage must satisfy is in %s/README.md\n' '$(1)'; \
	  exit 1; \
	fi
endef

.PHONY: help
help: ## Show this help
	@echo "RKE2 Private Cloud Platform"
	@echo
	@echo "Stages:"
	@grep -E '^[a-zA-Z0-9_-]+:.*?##@stage ' $(MAKEFILE_LIST) \
		| awk 'BEGIN {FS = ":.*?##@stage "}; {printf "  \033[36m%-18s\033[0m %s\n", $$1, $$2}'
	@echo
	@echo "Checks:"
	@grep -E '^[a-zA-Z0-9_-]+:.*?##@check ' $(MAKEFILE_LIST) \
		| awk 'BEGIN {FS = ":.*?##@check "}; {printf "  \033[36m%-18s\033[0m %s\n", $$1, $$2}'
	@echo
	@echo "PLATFORM_ENV=$(PLATFORM_ENV)  PLATFORM_CONFIG=$(PLATFORM_CONFIG)"
	@echo "Before publishing, run: make publish-check"

# ---------------------------------------------------------------------------
# Stages
# ---------------------------------------------------------------------------

.PHONY: validate-config
validate-config: ##@stage Stage 0 — check the configuration and tool versions
	@python3 scripts/validate-config --config "$(PLATFORM_CONFIG)"

.PHONY: plan
plan: validate-config ##@stage Show what would change, changing nothing
	$(call require_sources,terraform)
	@$(TF) plan
	$(call require_sources,helmfile)
	@$(HELMFILE) diff

.PHONY: underlay
underlay: validate-config ##@stage Stage 1 — fabrics, load balancer, virtual machines
	$(call require_sources,terraform)
	@$(TF) init -input=false
	@$(TF) apply

.PHONY: hosts
hosts: ##@stage Stage 2 — bridges, packages, sysctls, storage disks
	$(call require_sources,ansible)
	@$(ANSIBLE) ansible/playbooks/prepare-proxmox.yml
	@$(ANSIBLE) ansible/playbooks/prepare-nodes.yml

.PHONY: storage-disks
storage-disks: ##@stage Stage 2 — format and mount the dedicated storage disks
	$(call require_sources,ansible)
	@$(ANSIBLE) ansible/playbooks/prepare-longhorn-disks.yml -e confirm_destructive=true

.PHONY: cluster
cluster: ##@stage Stage 3 — three RKE2 servers with embedded etcd
	$(call require_sources,ansible)
	@$(ANSIBLE) ansible/playbooks/bootstrap-rke2.yml

.PHONY: cni
cni: ##@stage Stage 4 — Gateway API definitions and Cilium
	$(call require_sources,helmfile)
	@$(HELMFILE) --selector name=gateway-api-crds apply
	@$(HELMFILE) --selector name=cilium apply
	@kubectl -n kube-system rollout status ds/cilium --timeout=10m

.PHONY: edge
edge: ##@stage Stage 5 — the public application edge
	$(call require_sources,helmfile)
	@$(HELMFILE) --selector name=traefik apply
	@kubectl -n traefik-system rollout status ds/traefik --timeout=5m
	$(call require_sources,kubernetes)
	@kubectl apply -k kubernetes/platform/gateway-api

.PHONY: tls
tls: ##@stage Stage 5 — certificate automation and the ACME issuers
	$(call require_sources,helmfile)
	@$(HELMFILE) --selector name=cert-manager apply
	@kubectl -n cert-manager rollout status deploy/cert-manager --timeout=5m
	$(call require_sources,kubernetes)
	@kubectl apply -k kubernetes/platform/cert-issuers

.PHONY: storage
storage: ##@stage Stage 5 — replicated block storage and the default class
	$(call require_sources,helmfile)
	@$(HELMFILE) --selector name=longhorn apply
	$(call require_sources,kubernetes)
	@kubectl apply -k kubernetes/platform/storage

.PHONY: access
access: ##@stage Stage 6 — private administrative path and tenant boundaries
	$(call require_sources,kubernetes)
	@kubectl apply -k kubernetes/access/netbird
	@kubectl -n netbird rollout status deploy/netbird-router --timeout=5m
	@kubectl apply -k kubernetes/platform/tenant-rbac

.PHONY: verify
verify: ##@stage Stage 7 — assert every documented property
	$(call require_sources,tests)
	@bash tests/run.sh

.PHONY: evidence
evidence: ##@stage Capture a sanitized record of a verification run
	$(call require_sources,tests)
	@bash tests/collect-evidence.sh

.PHONY: bootstrap
bootstrap: underlay hosts cluster ##@stage Stages 1-3 in order

.PHONY: platform
platform: cni edge tls storage ##@stage Stages 4-5 in order

# ---------------------------------------------------------------------------
# Checks
# ---------------------------------------------------------------------------

.PHONY: check
check: lint links structure diagrams-check check-safety ##@check Everything that needs no extra tooling

.PHONY: lint
lint: ##@check Lint Markdown
	@command -v markdownlint-cli2 >/dev/null 2>&1 \
		&& markdownlint-cli2 "**/*.md" "#node_modules" \
		|| npx --yes markdownlint-cli2 "**/*.md" "#node_modules"

.PHONY: links
links: ##@check Check internal Markdown links resolve
	@echo "checking internal links..."
	@broken=$$( \
	  git ls-files '*.md' | while IFS= read -r f; do \
	    grep -oE '\]\(([^)#]+)(#[^)]*)?\)' "$$f" 2>/dev/null \
	      | sed -E 's/^\]\(//; s/\)$$//; s/#.*$$//' \
	      | grep -vE '^(https?|mailto):' \
	      | grep -v '^$$' \
	      | while IFS= read -r link; do \
	          [ -e "$$(dirname "$$f")/$$link" ] \
	            || echo "  BROKEN  $$f -> $$link"; \
	        done; \
	    : ; \
	  done \
	); \
	if [ -n "$$broken" ]; then \
	  echo "$$broken"; \
	  echo "internal link check FAILED"; \
	  exit 1; \
	fi; \
	echo "  all internal links resolve"

.PHONY: structure
structure: ##@check Verify the expected repository structure exists
	@echo "checking repository structure..."
	@fail=0; \
	for p in README.md LICENSE SECURITY.md CONTRIBUTING.md Makefile \
	         .editorconfig .gitignore .gitattributes .markdownlint.json .gitleaks.toml \
	         config/README.md config/schema.json config/examples/lab.yaml \
	         scripts/README.md scripts/check-public-safety.sh \
	         scripts/sync-diagrams.sh scripts/validate-config \
	         docs/README.md docs/architecture.md docs/network-design.md \
	         docs/traffic-flows.md docs/failure-model.md docs/storage-design.md \
	         docs/security-model.md docs/case-study.md docs/articles.md \
	         docs/adr/README.md docs/assets/diagrams/README.md \
	         docs/runbooks/README.md docs/runbooks/bootstrap.md \
	         docs/runbooks/upgrade.md docs/runbooks/node-failure.md \
	         docs/runbooks/etcd-restore.md docs/runbooks/longhorn-restore.md \
	         docs/runbooks/troubleshooting.md \
	         terraform/README.md ansible/README.md helmfile/README.md \
	         kubernetes/README.md tests/README.md evidence/README.md \
	         .github/workflows/docs.yml .github/workflows/security.yml \
	         .github/workflows/validate.yml \
	         .github/pull_request_template.md .github/ISSUE_TEMPLATE/config.yml; do \
	  [ -f "$$p" ] || { echo "  MISSING  $$p"; fail=1; }; \
	done; \
	for n in 0001 0002 0003 0004 0005 0006 0007 0008; do \
	  ls docs/adr/$$n-*.md >/dev/null 2>&1 || { echo "  MISSING  docs/adr/$$n-*.md"; fail=1; }; \
	done; \
	for d in architecture-overview network-routing private-access; do \
	  [ -f "$(MERMAID_DIR)/$$d.mmd" ] || { echo "  MISSING  $(MERMAID_DIR)/$$d.mmd"; fail=1; }; \
	done; \
	[ $$fail -eq 0 ] && echo "  structure ok" || exit 1

.PHONY: check-safety
check-safety: ##@check Publication safety scan (working tree)
	@bash scripts/check-public-safety.sh

.PHONY: check-safety-history
check-safety-history: ##@check Publication safety scan, including all Git history
	@bash scripts/check-public-safety.sh --history

.PHONY: gitleaks
gitleaks: ##@check Secret scan with Gitleaks
	@command -v gitleaks >/dev/null 2>&1 \
		|| { echo "gitleaks not installed: https://github.com/gitleaks/gitleaks"; exit 2; }
	@gitleaks detect --source . --config .gitleaks.toml --redact --verbose

.PHONY: publish-check
publish-check: check gitleaks check-safety-history ##@check Full pre-publication audit
	@echo
	@echo "Pre-publication audit complete."
	@echo "Also confirm by hand:"
	@echo "  - git remote -v                    is the remote intended?"
	@echo "  - git log --format='%an <%ae>'     is the author identity intended?"
	@echo "  - .public-safety-identifiers existed for the scan above"
	@echo "  - does the documentation claim anything not yet implemented?"
	@echo "    No scanner checks that one. It stays a human decision."

# ---------------------------------------------------------------------------
# Diagrams
# ---------------------------------------------------------------------------
#
# The .mmd files are the source of truth. The documentation embeds them as
# fenced mermaid blocks, which GitHub renders directly — so a reader needs no
# toolchain and the repository carries no generated images that can drift from
# the source they came from.

.PHONY: diagrams
diagrams: ##@check Write every diagram source into the documents that embed it
	@bash scripts/sync-diagrams.sh

.PHONY: diagrams-check
diagrams-check: ##@check Verify every embedded diagram matches its source
	@bash scripts/sync-diagrams.sh --check

.PHONY: diagrams-render
diagrams-render: ##@check Render diagrams locally to inspect them (needs npx)
	@mkdir -p .render
	@for f in $(MERMAID_SRC); do \
	  n=$$(basename "$$f" .mmd); \
	  echo "rendering $$f"; \
	  npx --yes @mermaid-js/mermaid-cli@11.12.0 -i "$$f" -o ".render/$$n.svg" \
	    >/dev/null 2>&1 || { echo "  FAILED  $$f"; exit 1; }; \
	done
	@echo "wrote .render/ — not committed, see .gitignore"
