# The checks of CI that run on your machine, with the same pinned tools (make tools).
SHELL := /bin/bash
.DEFAULT_GOAL := help

export PATH := $(CURDIR)/.tools/bin:$(PATH)
export HELM_PLUGINS := $(CURDIR)/.tools/helm-plugins

.PHONY: help tools check workflows-check scripts-check charts-check ci-chart-tests docs-links docs-shell-lint secrets-check scripts-test

help: ## List these commands
	@awk -F':.*## ' '/^[a-z-]+:.*## / {printf "  %-16s %s\n", $$1, $$2}' $(MAKEFILE_LIST)

tools: ## Install the pinned tools into ./.tools
	@scripts/tools.sh install

check: workflows-check scripts-check charts-check scripts-test docs-links docs-shell-lint secrets-check ## Run all the checks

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

secrets-check: ## gitleaks over the whole history
	@gitleaks git --redact --no-banner .
