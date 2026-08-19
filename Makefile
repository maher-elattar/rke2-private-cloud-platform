# RKE2 Private Cloud Platform — repository tasks
#
# Everything here operates on the repository itself. Nothing needs a cluster,
# a hypervisor or any credential.

SHELL       := /bin/bash
.SHELLFLAGS := -eu -o pipefail -c
.DEFAULT_GOAL := help

D2_SRC  := $(wildcard docs/diagrams/sources/*.d2)
D2_SVG  := $(patsubst docs/diagrams/sources/%.d2,docs/diagrams/%.svg,$(D2_SRC))
D2_OPTS := --layout elk --theme 0 --pad 40

.PHONY: help
help: ## Show this help
	@echo "RKE2 Private Cloud Platform"
	@echo
	@grep -E '^[a-zA-Z0-9_-]+:.*?## ' $(MAKEFILE_LIST) \
		| awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-24s\033[0m %s\n", $$1, $$2}'
	@echo
	@echo "Before publishing, run: make publish-check"

# ---------------------------------------------------------------------------
# Checks
# ---------------------------------------------------------------------------

.PHONY: check
check: lint links structure check-safety ## Run all checks that need no extra tools

.PHONY: lint
lint: ## Lint Markdown
	@command -v markdownlint-cli2 >/dev/null 2>&1 \
		&& markdownlint-cli2 "**/*.md" "#node_modules" \
		|| npx --yes markdownlint-cli2 "**/*.md" "#node_modules"

.PHONY: links
links: ## Check internal Markdown links resolve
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
structure: ## Verify the expected repository structure exists
	@echo "checking repository structure..."
	@fail=0; \
	for p in README.md LICENSE SECURITY.md CONTRIBUTING.md ROADMAP.md Makefile \
	         .editorconfig .gitignore .gitattributes .markdownlint.json .gitleaks.toml \
	         config/README.md config/examples/lab.yaml \
	         terraform/README.md ansible/README.md helmfile/README.md \
	         kubernetes/README.md scripts/README.md scripts/check-public-safety.sh \
	         tests/README.md evidence/README.md \
	         docs/README.md docs/architecture.md docs/network-design.md \
	         docs/traffic-flows.md docs/failure-model.md docs/storage-design.md \
	         docs/security-model.md docs/case-study.md docs/articles.md \
	         docs/adr/README.md docs/diagrams/README.md docs/runbooks/README.md \
	         .github/workflows/docs.yml .github/workflows/security.yml \
	         .github/pull_request_template.md .github/ISSUE_TEMPLATE/config.yml; do \
	  [ -f "$$p" ] || { echo "  MISSING  $$p"; fail=1; }; \
	done; \
	for n in 0001 0002 0003 0004 0005 0006 0007 0008; do \
	  ls docs/adr/$$n-*.md >/dev/null 2>&1 || { echo "  MISSING  docs/adr/$$n-*.md"; fail=1; }; \
	done; \
	for d in architecture-overview network-routing gateway-tls-flow \
	         storage-failure-domains private-access; do \
	  [ -f "docs/diagrams/$$d.svg" ] || { echo "  MISSING  docs/diagrams/$$d.svg"; fail=1; }; \
	  [ -f "docs/diagrams/sources/$$d.d2" ] || { echo "  MISSING  docs/diagrams/sources/$$d.d2"; fail=1; }; \
	done; \
	[ $$fail -eq 0 ] && echo "  structure ok" || exit 1

.PHONY: check-safety
check-safety: ## Publication safety scan (working tree)
	@bash scripts/check-public-safety.sh

.PHONY: check-safety-history
check-safety-history: ## Publication safety scan, including all Git history
	@bash scripts/check-public-safety.sh --history

.PHONY: gitleaks
gitleaks: ## Secret scan with Gitleaks
	@command -v gitleaks >/dev/null 2>&1 \
		|| { echo "gitleaks not installed: https://github.com/gitleaks/gitleaks"; exit 2; }
	@gitleaks detect --source . --config .gitleaks.toml --redact --verbose

.PHONY: publish-check
publish-check: check gitleaks check-safety-history diagrams-check ## Full pre-publication audit
	@echo
	@echo "Pre-publication audit complete."
	@echo "Also confirm by hand:"
	@echo "  - git remote -v      is the remote intended?"
	@echo "  - git log --format='%an <%ae>'   is the author identity intended?"
	@echo "  - .public-safety-identifiers existed for the scan above"

# ---------------------------------------------------------------------------
# Diagrams
# ---------------------------------------------------------------------------

.PHONY: diagrams
diagrams: $(D2_SVG) ## Render all diagrams from their D2 sources

docs/diagrams/%.svg: docs/diagrams/sources/%.d2
	@command -v d2 >/dev/null 2>&1 \
		|| { echo "d2 not installed: https://d2lang.com/tour/install"; exit 2; }
	@echo "rendering $< -> $@"
	@d2 $(D2_OPTS) "$<" "$@"

.PHONY: diagrams-check
diagrams-check: ## Verify every D2 source compiles and has a committed SVG
	@command -v d2 >/dev/null 2>&1 \
		|| { echo "  SKIP  d2 not installed — cannot verify diagram sources"; exit 0; }
	@fail=0; \
	for f in $(D2_SRC); do \
	  out="docs/diagrams/$$(basename "$$f" .d2).svg"; \
	  d2 $(D2_OPTS) "$$f" /dev/null >/dev/null 2>&1 \
	    || { echo "  FAILED TO COMPILE  $$f"; fail=1; }; \
	  [ -f "$$out" ] || { echo "  NO COMMITTED SVG  $$out"; fail=1; }; \
	done; \
	[ $$fail -eq 0 ] && echo "  all diagram sources compile and have committed SVGs" || exit 1

.PHONY: diagrams-clean
diagrams-clean: ## Remove rendered SVGs (they are committed — use with care)
	@rm -f $(D2_SVG)
