# The checks of CI that run on your machine, with the same pinned tools (make tools).
SHELL := /bin/bash
.DEFAULT_GOAL := help

export PATH := $(CURDIR)/.tools/bin:$(PATH)
export HELM_PLUGINS := $(CURDIR)/.tools/helm-plugins

.PHONY: help tools check workflows-check scripts-check charts-check ci-chart-tests docs-links docs-shell-lint docs-check docs-style-check secrets-check scripts-test

help: ## List these commands
	@awk -F':.*## ' '/^[a-z-]+:.*## / {printf "  %-16s %s\n", $$1, $$2}' $(MAKEFILE_LIST)

tools: ## Install the pinned tools into ./.tools
	@scripts/tools.sh install

check: workflows-check scripts-check charts-check scripts-test docs-links docs-shell-lint docs-check docs-style-check secrets-check ## Run all the checks

workflows-check: ## actionlint and zizmor (offline)
	@actionlint
	@zizmor --offline --no-progress .github

scripts-check: ## shellcheck and shfmt -d
	@shellcheck -x scripts/*.sh app-lib/files/*.sh deletion-guard/files/*.sh tests/scripts/*.bats
	@shfmt -d -i 2 -ci scripts/*.sh app-lib/files/*.sh deletion-guard/files/*.sh

scripts-test: ## The shell tests (tests/scripts)
	@bats tests/scripts

charts-check: ## helm lint and the chart tests of each chart
	@helm lint app-lib
	@helm lint tenant -f tenant/ci/identity.yaml
	@helm lint secret-store -f secret-store/ci/identity.yaml
	@helm lint deletion-guard -f deletion-guard/ci/identity.yaml
	@for chart in app-lib tenant secret-store deletion-guard; do $(MAKE) --no-print-directory ci-chart-tests CHART=$$chart || exit 1; done

# The chart gate of CI calls this once for each chart, CHART naming its folder, with its own helm and helm-unittest.
ci-chart-tests: ## The tests of one chart (CHART=app-lib)
	@test -n "$(CHART)" || { echo 'ci-chart-tests: set CHART=<folder>' >&2; exit 2; }
	@CHART="$(CHART)" scripts/chart-tests.sh

docs-links: ## Check the relative links and anchors of the Markdown files, offline
	@lychee --offline --no-progress --include-fragments --exclude-path '\.tools' --root-dir "$(CURDIR)" '**/*.md'

docs-shell-lint: ## Check that the shell blocks of the Markdown files parse
	@for f in $$(git ls-files '*.md'); do awk '/^```(bash|sh)$$/ {p = 1; next} /^```/ {p = 0} p' "$$f" | bash -n || { echo "$$f: a shell block does not parse" >&2; exit 1; }; done

# The page checks come from the organization's .github repository, at a commit and with a sha256. They are not copied into
# this repository: the shared CI would take a repository with Python for a service. New version: the three values below.
PAGES_COMMIT := 2f20d9ad63ec4242d5664eddeb36961fca25efd4
PAGES := .tools/pages/$(PAGES_COMMIT)
$(PAGES)/docs_check.py: SHA256 := 17e10125c45918ae8191e8fa3ee7e090065d573b60f099655bf54ec34fbb4eae
$(PAGES)/naming_copy.py: SHA256 := e06e55bb40d907db03990c271ebadbebe2d46738e7ce834f1ff3a21b57d04dcd
$(PAGES)/%.py:
	@mkdir -p $(@D)
	@curl -fsSL --retry 7 --retry-connrefused --connect-timeout 15 --max-time 60 --proto =https --proto-redir =https \
	  -o $@.new https://raw.githubusercontent.com/lodestar-platform/.github/$(PAGES_COMMIT)/tools/$*.py
	@python3 -I -c 'import hashlib, sys; sys.exit(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest() != sys.argv[2])' \
	  $@.new $(SHA256) || { echo "$*.py: checksum mismatch; not used" >&2; exit 1; }
	@mv $@.new $@

docs-check: $(PAGES)/docs_check.py $(PAGES)/naming_copy.py ## Check what the pages name: commands, paths, options, variables
	@python3 -I $(PAGES)/naming_copy.py check NAMING.md
	@python3 -I $(PAGES)/docs_check.py

# markdownlint-cli2 v0.25.0. Nothing updates this pin by itself: take the digest of the new version from Docker Hub.
MARKDOWNLINT_IMAGE := davidanson/markdownlint-cli2@sha256:b08223e17462fa15145e5ec429cd965cda4f9bc006ead6cd4dacc7de1a4edb06

# The container reads the checkout and nothing else: no network, no write access, no rights.
docs-style-check: ## markdownlint over the pages (needs Docker)
	@command -v docker >/dev/null || { echo "docs-style-check needs Docker" >&2; exit 127; }
	@docker run --rm --network none --read-only --cap-drop ALL --security-opt no-new-privileges \
	  -v "$(CURDIR):/workdir:ro" $(MARKDOWNLINT_IMAGE) '**/*.md'

secrets-check: ## gitleaks over the whole history
	@gitleaks git --redact --no-banner .
