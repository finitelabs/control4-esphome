# Control4 Driver Build System
# Run `make help` for available targets.

PROJECT_NAME  := control4-esphome
DISTRIBUTIONS := drivercentral oss
README_DRIVER := esphome
# A new repo has no driver until its first lands, and builds and verifies nothing.
DRIVERS       := $(wildcard drivers/*/driver.xml)

# Paths
VENV       := .venv
VENV_PY    := $(VENV)/bin/python3
VENV_BLACK := $(VENV)/bin/black
VENV_STAMP := $(VENV)/.requirements-installed
PACKAGER   := dist/driverpackager/dp3/driverpackager.py

STYLUA_ARGS := --indent-type Spaces --column-width 120 --line-endings Unix \
  --indent-width 2 --quote-style AutoPreferDouble

# OpenSSL detection (cross-platform)
OPENSSL_PREFIX := $(or \
  $(shell pkg-config --variable=prefix openssl 2>/dev/null), \
  $(shell brew --prefix openssl 2>/dev/null))

# Only set paths if we found OpenSSL outside standard locations
ifneq ($(OPENSSL_PREFIX),)
  export LDFLAGS  := -L$(OPENSSL_PREFIX)/lib
  export CFLAGS   := -I$(OPENSSL_PREFIX)/include -DPRAGMA_IGNORE_UNUSED_LABEL= -DPRAGMA_WARN_STRICT_PROTOTYPES=
  export SWIG_FEATURES := -cpperraswarn -I$(OPENSSL_PREFIX)/include
else
  export CFLAGS   := -DPRAGMA_IGNORE_UNUSED_LABEL= -DPRAGMA_WARN_STRICT_PROTOTYPES=
endif

# WeasyPrint (docs PDF) links GObject/Pango/Cairo native libs at runtime. On
# macOS these are Homebrew-installed outside the default dyld search path, so
# point WeasyPrint at them. On Linux (incl. CI) the libs are on the standard
# loader path and no override is needed.
ifeq ($(shell uname -s),Darwin)
  WEASYPRINT_ENV := DYLD_FALLBACK_LIBRARY_PATH=$(shell brew --prefix 2>/dev/null)/lib
else
  WEASYPRINT_ENV :=
endif

# ─── Help ─────────────────────────────────────────────────────────────────────

.PHONY: help
# grep -h so that with an -include'd Makefile.local in MAKEFILE_LIST, grep doesn't
# prefix `filename:` into the target-name column.
help: ## Show this help
	@grep -hE '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) | \
		awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-16s\033[0m %s\n", $$1, $$2}'

# ─── Init ─────────────────────────────────────────────────────────────────────

.PHONY: init check-deps
init: $(VENV_STAMP) $(PACKAGER) ## One-time setup: install all dependencies

# The stamp, not $(VENV), is what everything depends on. A bare `$(VENV):` rule
# is satisfied the moment the directory exists, so packages added by a later
# template release were never installed in an existing checkout -- `make init`
# just said "Nothing to be done" and the build failed later with a bare
# ImportError. Keying the stamp on requirements.txt means a changed dependency
# list re-runs the install. The stamp lives inside $(VENV) so clean-all takes it.
#
# The requirements install is deliberately not --upgrade: it adds what is
# missing and leaves working packages alone, so `make init` cannot drag in a
# breaking upstream release. Version needs belong in requirements.txt as
# constraints, which pip honors either way. Bootstrap tooling (pip, setuptools,
# wheel) is upgraded only when the venv is first created, for the same reason --
# setuptools is M2Crypto's build dependency, and a dependency-list change is no
# reason to bump it underneath a working build.
$(VENV_STAMP): requirements.txt
	@test -x $(VENV_PY) || { \
		python3 -m venv $(VENV) && \
		$(VENV_PY) -m pip install --upgrade pip setuptools wheel; \
	}
	$(VENV_PY) -m pip install -r requirements.txt
	@touch $@

# Safety net for drift the stamp cannot see (hand-removed package, interrupted
# install). Cheap: no network, stdlib only. Installs first if the stamp is
# stale, so this is "make the venv correct and prove it", not a pure read.
check-deps: $(VENV_STAMP) ## Install if needed, then verify the venv satisfies requirements.txt
	@$(VENV_PY) tools/deps.py check requirements.txt $(VENV_STAMP)

$(PACKAGER):
	rm -rf dist/driverpackager
	git clone https://github.com/finitelabs/drivers-driverpackager.git dist/driverpackager

# ─── Format ───────────────────────────────────────────────────────────────────

.PHONY: fmt fmt-lua fmt-py fmt-md
fmt: fmt-lua fmt-py fmt-md ## Format all code

# stylua is a standalone binary (brew install stylua; CI pins a release in build.yml).
fmt-lua:
	@dirs=""; for d in ./drivers ./src ./test ./tools ./vendor; do \
		[ -d "$$d" ] && dirs="$$dirs $$d"; \
	done; \
	[ -z "$$dirs" ] || stylua $(STYLUA_ARGS) -g '*.lua' -v $$dirs

fmt-py: $(VENV_STAMP)
	$(VENV_BLACK) tools/*.py

# docs.py fmt is mdformat, keeping a GitHub alert's marker on its own line.
fmt-md: $(VENV_STAMP)
	@files=""; for g in ./drivers/*/www/documentation/*.md documentation/*.md *.md resources/drivercentral/description.md; do \
		[ -e "$$g" ] && files="$$files $$g"; \
	done; \
	[ -z "$$files" ] || $(VENV_PY) tools/docs.py fmt --wrap 80 $$files

# Lossy but not visibly: run it after adding or exporting PNGs. resources/ is the
# template's images and the DriverCentral listing art, which ships in no .c4z.
# A second run changes nothing: pngquant skips a palette PNG (IHDR color type 3),
# which is what it writes, oxipng keeps the color type (--nc), and oxipng runs
# first so pngquant's size comparison can't come out differently next time.
.PHONY: images
images: ## Compress the repo's PNGs outside resources/ (brew install pngquant oxipng)
	@git ls-files --cached --others --exclude-standard '*.png' ':!:resources/**' | while IFS= read -r f; do \
		oxipng -q -o 4 --nc --strip safe "$$f" || exit 1; \
		if [ "$$(od -An -tu1 -j25 -N1 "$$f" | tr -d ' ')" != 3 ]; then \
			pngquant --quality 80-95 --skip-if-larger --strip --force --output "$$f" -- "$$f"; \
			code=$$?; [ $$code -eq 0 ] || [ $$code -eq 98 ] || [ $$code -eq 99 ] || exit 1; \
		fi; \
		oxipng -q -o 4 --nc --strip safe "$$f" || exit 1; \
	done

# ─── Check ────────────────────────────────────────────────────────────────────
# Assert-only mirror of fmt (--check, no rewrite), that the Build workflow
# passes the build secrets .env.default declares, and that every driver.xml
# conditional has a sort_order, as Composer lists them in order only then; this
# is what CI runs.

.PHONY: check check-lua check-py check-md check-docs check-globals check-secrets check-sort-order
check: check-lua check-py check-md check-docs check-globals check-secrets check-sort-order ## Assert all code is formatted, built docs space their lists evenly, no build reads a global its #ifdefs removed, build secrets match and every conditional has a sort_order (no rewrite)

check-lua:
	@dirs=""; for d in ./drivers ./src ./test ./tools ./vendor; do \
		[ -d "$$d" ] && dirs="$$dirs $$d"; \
	done; \
	[ -z "$$dirs" ] || stylua --check $(STYLUA_ARGS) -g '*.lua' $$dirs

check-py: $(VENV_STAMP)
	$(VENV_BLACK) --check tools/*.py

check-md: $(VENV_STAMP)
	@files=""; for g in ./drivers/*/www/documentation/*.md documentation/*.md *.md resources/drivercentral/description.md; do \
		[ -e "$$g" ] && files="$$files $$g"; \
	done; \
	[ -z "$$files" ] || $(VENV_PY) tools/docs.py fmt --check --wrap 80 $$files

# Each doc as both builds make it: a list spaced unevenly between its items is
# one a removed #ifdef/#endif line spaced out.
ifeq ($(DRIVERS),)
check-docs:
else
check-docs: preprocess $(VENV_STAMP)
	@files=""; for g in build/*/drivers/*/www/documentation/*.md build/*/documentation/*.md; do \
		[ -e "$$g" ] && files="$$files $$g"; \
	done; \
	[ -z "$$files" ] || $(VENV_PY) tools/docs.py check-lists $$files
endif

# Each build's Lua against its source, as LuaJIT compiles both: a global a build
# reads that one of its #ifdef/#ifndef branches took away is nil in that build only.
ifeq ($(DRIVERS),)
check-globals:
else
check-globals: preprocess
	python3 tools/globals.py $(addprefix build/,$(DISTRIBUTIONS))
endif

check-secrets:
	@./tools/preprocess.py --check-secrets

check-sort-order:
	@[ -z "$(DRIVERS)" ] || python3 tools/package.py check-sort-order $(DRIVERS)

# ─── Preprocess ───────────────────────────────────────────────────────────────

# oss is the one distribution a repo can't drop: release.yml builds the GitHub
# Release from it. DISTRIBUTIONS := oss is the supported narrowing (CONTRIBUTING.md,
# Distributions). Checked in the recipe, after Makefile.local has been read.
.PHONY: check-distributions
check-distributions:
	@case " $(DISTRIBUTIONS) " in *" oss "*) ;; *) \
		echo "Error: DISTRIBUTIONS is '$(DISTRIBUTIONS)', but it must include oss: releases are built from it. DISTRIBUTIONS := oss is the one supported narrowing (CONTRIBUTING.md, Distributions)." >&2; \
		exit 1;; \
	esac

.PHONY: preprocess
preprocess: check-distributions ## Run preprocessor for all distributions
	@for build in $(DISTRIBUTIONS); do \
		./tools/preprocess.py --$$build || exit 1; \
	done

# ─── Squishy ──────────────────────────────────────────────────────────────────

.PHONY: gen-squishy
gen-squishy: ## Auto-generate squishy files from .c4zproj
	@for build in $(DISTRIBUTIONS); do \
		for driver_dir in build/$$build/drivers/*/; do \
			(cd "$$driver_dir" && luajit ../../../../tools/gen-squishy.lua) || exit 1; \
		done; \
	done

# ─── Driver XML ───────────────────────────────────────────────────────────────

.PHONY: update-xml update-xml-version update-xml-modified
update-xml: update-xml-version update-xml-modified ## Stamp version + modified in driver.xml

# build.yml passes the tag's version on a tag build: the updater compares this with
# the release tag, and the runner's own date is UTC.
DRIVER_VERSION ?= $(shell date +'%Y%m%d')

update-xml-version: $(VENV_STAMP)
	@for build in $(DISTRIBUTIONS); do \
		for driver_dir in build/$$build/drivers/*/; do \
			$(VENV_PY) tools/package.py xml-set \
				"$${driver_dir}driver.xml" version "$(DRIVER_VERSION)"; \
		done; \
	done

update-xml-modified: $(VENV_STAMP)
	@for build in $(DISTRIBUTIONS); do \
		for driver_dir in build/$$build/drivers/*/; do \
			$(VENV_PY) tools/package.py xml-set \
				"$${driver_dir}driver.xml" modified "$$(date +'%m/%d/%Y %I:%M %p')"; \
		done; \
	done

# ─── Docs ─────────────────────────────────────────────────────────────────────

.PHONY: docs docs-html docs-pdf docs-extra docs-readme docs-drivercentral
docs: docs-readme docs-html docs-pdf docs-extra docs-drivercentral ## Generate all documentation

# The README is committed, so it comes from the OSS docs, which never carry the support contacts.

docs-readme: preprocess $(VENV_STAMP)
	rm -rf ./images
	@if [ -d build/oss/drivers/$(README_DRIVER)/www/documentation/images ]; then cp -r build/oss/drivers/$(README_DRIVER)/www/documentation/images .; fi
	$(VENV_PY) tools/docs.py readme \
		build/oss/drivers/$(README_DRIVER)/www/documentation/index.md README.md


# What a DriverCentral upload needs beyond the zip and the PDFs: the listing's
# description, Revisions tab and images. It sits beside the zip integrators
# download, not in it. An oss-only repo has no listing and writes nothing under
# dist/drivercentral, so CI uploads no drivercentral artifact. Makefile.local is
# included last, so the check is made in the recipe, which expands once every
# makefile is read: a prerequisite list here would still see the default.
docs-drivercentral: preprocess $(VENV_STAMP)
	$(if $(filter drivercentral,$(DISTRIBUTIONS)),$(DOCS_DRIVERCENTRAL),@echo "No drivercentral in DISTRIBUTIONS: no DriverCentral listing")

define DOCS_DRIVERCENTRAL
	@rm -rf dist/drivercentral/listing && mkdir -p dist/drivercentral/listing
	$(VENV_PY) tools/docs.py revisions \
		build/drivercentral/drivers/$(README_DRIVER)/www/documentation/index.md \
		dist/drivercentral/listing/revisions.html
	@if [ -f resources/drivercentral/description.md ]; then \
		$(VENV_PY) tools/docs.py description \
			resources/drivercentral/description.md dist/drivercentral/listing/description.html; \
	fi
	@if grep -q FACTS-STRIP-URL resources/drivercentral/description.md 2>/dev/null; then \
		echo "::warning file=resources/drivercentral/description.md::The facts strip isn't uploaded to DriverCentral yet, so description.html has no facts strip. Upload banners/facts-strip-1200x68.png through the description editor and put its URL in place of FACTS-STRIP-URL."; \
	fi
	@cd resources/drivercentral 2>/dev/null || exit 0; \
	for f in product-card-300x300.png banners/*.png photos/*.png; do \
		[ -f "$$f" ] || continue; \
		mkdir -p "$(CURDIR)/dist/drivercentral/listing/$$(dirname "$$f")"; \
		cp "$$f" "$(CURDIR)/dist/drivercentral/listing/$$f"; \
	done
endef

# Sets doc_name to "<name> Documentation", the title of driver_dir's document and its PDF's file name. The name is the
# "pdf" one in variants.json, which its variants share, or else the driver's own.
define SET_DOC_NAME
if [ -f "$${driver_dir}.variant_pdf" ]; then \
	doc_name=$$(cat "$${driver_dir}.variant_pdf"); \
else \
	doc_name=$$($(VENV_PY) tools/package.py xml-get-name "$${driver_dir}driver.xml"); \
fi; \
doc_name="$$doc_name Documentation"
endef

docs-html: $(VENV_STAMP)
	@for build in $(DISTRIBUTIONS); do \
		for driver_dir in build/$$build/drivers/*/; do \
			$(SET_DOC_NAME); \
			$(VENV_PY) tools/docs.py md2html \
				"$${driver_dir}www/documentation/index.md" \
				"$${driver_dir}www/documentation" "$$doc_name"; \
		done; \
	done

docs-pdf: $(VENV_STAMP)
	@for build in $(DISTRIBUTIONS); do \
		mkdir -p "dist/$$build/docs"; \
		for driver_dir in build/$$build/drivers/*/; do \
			$(SET_DOC_NAME); \
			pdf_output="dist/$$build/docs/$$doc_name.pdf"; \
			if [ -f "$$pdf_output" ]; then continue; fi; \
			$(WEASYPRINT_ENV) $(VENV_PY) tools/docs.py html2pdf \
				"$$(pwd)/$${driver_dir}www/documentation/index.html" \
				"$$pdf_output" || exit 1; \
		done; \
	done

# Each name in EXTRA_DOCS, set in Makefile.local, is a document beside the drivers' own: documentation/<name>.md, built
# after the preprocessor in every distribution into "<title>.pdf" in docs/, which the zip and the release carry. Its
# title is EXTRA_DOC_TITLE_<name>.
EXTRA_DOCS ?=

docs-extra: $(VENV_STAMP)
	@$(foreach name,$(EXTRA_DOCS),[ -n "$(EXTRA_DOC_TITLE_$(name))" ] || { echo "Error: EXTRA_DOCS names $(name), but EXTRA_DOC_TITLE_$(name) is not set" >&2; exit 1; };) \
	for build in $(DISTRIBUTIONS); do \
		mkdir -p "dist/$$build/docs"; \
		$(foreach name,$(EXTRA_DOCS),doc="build/$$build/documentation/$(name)"; \
		[ -f "$$doc.md" ] || { echo "Error: EXTRA_DOCS names $(name), but there is no documentation/$(name).md" >&2; exit 1; }; \
		$(VENV_PY) tools/docs.py md2html "$$doc.md" "$$doc.html" "$(EXTRA_DOC_TITLE_$(name))" && \
		$(WEASYPRINT_ENV) $(VENV_PY) tools/docs.py html2pdf "$$(pwd)/$$doc.html" \
			"dist/$$build/docs/$(EXTRA_DOC_TITLE_$(name)).pdf" || exit 1;) \
	done

# ─── Package ──────────────────────────────────────────────────────────────────

.PHONY: package
# The packager writes the .c4z into the output dir passed here (c4z/); the
# squished .lua goes to source/ via the squishy Output path (see gen-squishy.lua),
# so both subfolders are created up front. preprocess.py writes
# build/<build>/.encrypted for a DriverCentral build or one it substituted a secret into.
# Each oss package carries LICENSE, which preprocess.py lists in its build copy of driver.c4zproj.
# Each driver's squished source must load with only the modules it bundles (tools/check-loads.lua), checked before an
# encrypted build removes it.
package: $(VENV_STAMP) $(PACKAGER) ## Create .c4z driver packages
	@for build in $(DISTRIBUTIONS); do \
		mkdir -p "dist/$$build/c4z" "dist/$$build/source"; \
		for driver_dir in build/$$build/drivers/*/; do \
			dir=$$(basename "$$driver_dir"); \
			pwd_saved="$$(pwd)"; \
			cd "build/$$build/drivers/$$dir" && \
			"$$pwd_saved/$(VENV_PY)" "$$pwd_saved/$(PACKAGER)" . "$$pwd_saved/dist/$$build/c4z" driver.c4zproj && \
			cd "$$pwd_saved" || exit 1; \
		done; \
		for driver_dir in build/$$build/drivers/*/; do \
			dir=$$(basename "$$driver_dir"); \
			(cd "$$driver_dir" && luajit ../../../../tools/check-loads.lua "../../../../dist/$$build/source/$$dir.lua") \
				|| exit 1; \
		done; \
		if [ -e "build/$$build/.encrypted" ]; then \
			rm -rf "dist/$$build/source"; \
			echo "$$build: encrypted; removed the plain-text dist/$$build/source"; \
		fi; \
		$(VENV_PY) tools/package.py check-encrypted "$$build" || exit 1; \
		$(VENV_PY) tools/package.py check-license "$$build" || exit 1; \
	done

.PHONY: zip
zip: $(VENV_STAMP) ## Zip the c4z/ and docs/ subfolders per distribution
	@for build in $(DISTRIBUTIONS); do \
		(cd "dist/$$build" && \
			"$(CURDIR)/$(VENV_PY)" "$(CURDIR)/tools/package.py" zip \
				"$(PROJECT_NAME).zip" c4z docs); \
	done

# ─── Verify ───────────────────────────────────────────────────────────────────
# What CI checks once `make build` has run. The version is checked only when
# DRIVER_VERSION is given, as CI gives the tag's date on a tag build
# (tools/package.py tag-version): today's date can turn over between two runs.

VERIFY_VERSION := $(if $(filter environment command,$(origin DRIVER_VERSION)),verify-version)

.PHONY: verify verify-pdfs verify-size verify-version verify-clean
ifeq ($(DRIVERS),)
verify:
	@echo "No drivers/*/driver.xml yet: nothing to verify."
else
verify: verify-pdfs verify-size $(VERIFY_VERSION) verify-clean ## Check what the build made, as CI does
endif

verify-pdfs: $(VENV_STAMP)
	@for build in $(DISTRIBUTIONS); do \
		$(VENV_PY) tools/package.py check-pdfs "$$build" || exit 1; \
	done

# Only the OSS build: DriverCentral packages never go through the GitHub updater.
verify-size: $(VENV_STAMP)
	@$(VENV_PY) tools/package.py check-size oss

verify-version: $(VENV_STAMP)
	@for build in $(DISTRIBUTIONS); do \
		$(VENV_PY) tools/package.py check-version "$$build" "$(DRIVER_VERSION)" || exit 1; \
	done

verify-clean:
	@git diff --exit-code || { echo "Error: the build changed tracked files" >&2; exit 1; }
	@untracked=$$(git ls-files --others --exclude-standard); \
	if [ -n "$$untracked" ]; then \
		echo "Error: the build left untracked files:" >&2; \
		echo "$$untracked" >&2; \
		exit 1; \
	fi

# ─── Test ─────────────────────────────────────────────────────────────────────

.PHONY: test
# test/ is on LUA_PATH and c4_shim is preloaded, matching the environment
# test/run_test.sh sets up. Existing suites are written against that shim and
# fail on a bare `luajit <file>` with "attempt to index global 'C4'". A test that
# defines its own C4 still wins, since it assigns after the preload has run.
# tools/test_*.py are stdlib unittest, run with python3 as preprocess.py is, so need no .venv.
# test/*.test.mjs are node:test suites, run only in a repo that has them; it pins .node-version.
test: ## Run the Lua test suite (test/test_*.lua), the tools' tests (tools/test_*.py) and test/*.test.mjs
	@found=0; \
	for f in test/test_*.lua; do \
		[ -e "$$f" ] || continue; \
		found=1; \
		echo "==> $$f"; \
		LUA_PATH="$(CURDIR)/test/?.lua;$(CURDIR)/src/?.lua;$(CURDIR)/src/?/init.lua;$(CURDIR)/vendor/?.lua;$(CURDIR)/vendor/?/init.lua;;" \
			luajit -e "require('c4_shim')" "$$f" || exit 1; \
	done; \
	if [ "$$found" = "0" ]; then echo "No test/test_*.lua files found; nothing to run."; fi
	@for f in tools/test_*.py; do \
		[ -e "$$f" ] || continue; \
		echo "==> $$f"; \
		python3 "$$f" || exit 1; \
	done
	@set -- test/*.test.mjs; \
	if [ -e "$$1" ]; then echo "==> node --test $$*"; node --test "$$@" || exit 1; fi

.PHONY: next-tag
next-tag: ## Print the next release tag, past every tag on GitHub (PRE=1 for the next -rcN)
	@git fetch --tags --quiet || { echo "Error: couldn't fetch the tags from GitHub" >&2; exit 1; }
	@git tag --list 'v*' | python3 tools/package.py next-tag $(if $(PRE),--pre-release)

.PHONY: support-code
support-code: ## Print today's Support Code, which opens a DriverCentral build's Lua window
	@python3 tools/support_code.py

.PHONY: dc-release
dc-release: ## Download a release's DriverCentral upload into dist/release/<tag> (newest, or TAG=v...)
	@tag="$(TAG)"; \
	[ -n "$$tag" ] || tag=$$(gh release list --limit 1 --exclude-drafts --json tagName --jq '.[0].tagName // empty'); \
	[ -n "$$tag" ] || { echo "Error: no release found; pass TAG=v<date>" >&2; exit 1; }; \
	sha=$$(gh api "repos/{owner}/{repo}/commits/$$tag" --jq .sha) || { echo "Error: no commit for $$tag" >&2; exit 1; }; \
	run=$$(gh run list --workflow build.yml --branch "$$tag" --commit "$$sha" --status success --limit 20 --json databaseId,event \
		--jq '[.[] | select(.event == "push" or .event == "workflow_dispatch")][0].databaseId // empty'); \
	[ -n "$$run" ] || { echo "Error: $$tag has no successful Build run yet" >&2; exit 1; }; \
	out="dist/release/$$tag"; rm -rf "$$out"; mkdir -p "$$out"; \
	gh run download "$$run" --name drivercentral --dir "$$out" || { \
		echo "Error: no drivercentral artifact in Build run $$run. If it expired, run the Build workflow on $$tag again from the Actions tab." >&2; exit 1; }; \
	python3 tools/package.py check-encrypted drivercentral "$$out/c4z" || { echo "Error: don't upload $$out" >&2; exit 1; }; \
	echo "$$tag, Build run $$run: the DriverCentral upload is in $$out"; \
	ls "$$out"

# ─── Icons ────────────────────────────────────────────────────────────────────

# Control4's icon artboard to export, from the icon_style answer: shaped or square.
ICON_STYLE ?= shaped

.PHONY: icons
icons: ## Export the icons and doc images from resources/Driver Icons.sketch, then compress them (needs Sketch)
	python3 tools/icons.py --style $(ICON_STYLE)
	@$(MAKE) --no-print-directory images

# ─── Build ────────────────────────────────────────────────────────────────────

.PHONY: build build-nodocs
ifeq ($(DRIVERS),)
build build-nodocs:
	@echo "No drivers/*/driver.xml yet: nothing to build."
else
build: check-distributions check-deps clean-build fmt preprocess gen-squishy update-xml docs package zip ## Full build

build-nodocs: check-distributions check-deps clean-build fmt preprocess gen-squishy update-xml package ## Build without docs
endif

# ─── Clean ────────────────────────────────────────────────────────────────────

.PHONY: clean-build clean clean-all
clean-build: ## Remove build artifacts
	rm -rf build
	@for build in $(DISTRIBUTIONS); do rm -rf "dist/$$build"; done

clean: clean-build ## Remove build artifacts and dist
	rm -rf dist

clean-all: clean ## Remove everything (build, dist, deps, venv)
	rm -rf $(VENV)

# ─── Project-specific ─────────────────────────────────────────────────────────
# Optional, un-templated targets for this driver (e.g. codegen), kept in a separate
# Makefile.local so copier update never has to merge them. Included last so it can add
# targets and extend stock ones via extra prerequisites (test: test-project).
-include Makefile.local
