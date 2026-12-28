# The checks of CI that run on your machine, with the same pinned tools (make tools).
SHELL := /bin/bash
.DEFAULT_GOAL := help

export PATH := $(CURDIR)/.tools/bin:$(PATH)

.PHONY: help tools check workflows-check scripts-check charts-check ci-chart-tests docs-links docs-shell-lint secrets-check

help: ## List these commands
	@awk -F':.*## ' '/^[a-z-]+:.*## / {printf "  %-16s %s\n", $$1, $$2}' $(MAKEFILE_LIST)

tools: ## Install the pinned tools into ./.tools
	@scripts/tools.sh install

check: workflows-check scripts-check charts-check docs-links docs-shell-lint secrets-check ## Run all the checks

workflows-check: ## actionlint and zizmor (offline)
	@actionlint
	@zizmor --offline --no-progress .github

scripts-check: ## shellcheck and shfmt -d
	@shellcheck -x scripts/*.sh
	@shfmt -d -i 2 -ci scripts/*.sh

charts-check: ## helm lint and the chart tests of each chart
	@helm lint app-lib
	@$(MAKE) --no-print-directory ci-chart-tests CHART=app-lib

# The chart gate of CI calls this once for each chart, CHART naming its folder. A library chart renders only inside a
# chart that uses it: tests/lib-user, with the library below its charts/. The dependency is written into the copy only:
# the chart checks of CI refuse a committed one that is not a signed package from a registry.
ci-chart-tests: ## The tests of one chart (CHART=app-lib)
	@test -n "$(CHART)" || { echo 'ci-chart-tests: set CHART=<folder>' >&2; exit 2; }
	@[[ "$(CHART)" != app-lib ]] || { t="$$(mktemp -d)" && cp -r app-lib/tests/lib-user/. "$$t" && mkdir "$$t/charts" && \
	  cp -r app-lib "$$t/charts/" && printf 'dependencies:\n  - {name: app-lib, version: ">=0.0.0-0"}\n' >>"$$t/Chart.yaml" && helm lint "$$t" && out="$$(helm template t "$$t")" && grep -q 'name: lib-user' <<<"$$out"; \
	  s=$$?; rm -rf "$$t"; exit $$s; }

docs-links: ## Check the relative links and anchors of the Markdown files, offline
	@lychee --offline --no-progress --include-fragments --exclude-path '\.tools' --root-dir "$(CURDIR)" '**/*.md'

docs-shell-lint: ## Check that the shell blocks of the Markdown files parse
	@for f in $$(git ls-files '*.md'); do awk '/^```(bash|sh)$$/ {p = 1; next} /^```/ {p = 0} p' "$$f" | bash -n || { echo "$$f: a shell block does not parse" >&2; exit 1; }; done

secrets-check: ## gitleaks over the whole history
	@gitleaks git --redact --no-banner .
