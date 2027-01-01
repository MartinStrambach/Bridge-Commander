.DEFAULT_GOAL := help

SHELL := /bin/bash
SCRIPTS := scripts

.PHONY: help build test check secrets hooks bump build-release notarize-app dmg notarize-dmg release publish clean check-tools

help:
	@echo "Development:"
	@echo "  make build          Build the app (Debug); prints only errors, warnings and the result"
	@echo "  make test           Test packages changed since origin/main, and the"
	@echo "                      dependents of those whose public API changed"
	@echo "                      (PKG=all for every package, PKG=\"GitCore AppUI\" for some)"
	@echo "  make check          Package setup, docs and secrets checks, then build and test"
	@echo "  make secrets        Scan the branch's history for secrets (needs betterleaks)"
	@echo "  make hooks          Turn on the pre-push secrets scan for this clone"
	@echo ""
	@echo "Release (RELEASE.md):"
	@echo "  make bump           Set the next YYYY.M.PATCH version and commit (VERSION=2027.1.0 to choose)"
	@echo "  make check-tools    Verify signing identity, notary profile, and required CLIs"
	@echo "  make build-release  Archive + export a Developer ID signed .app"
	@echo "  make notarize-app   Submit the .app to Apple notary and staple"
	@echo "  make dmg            Wrap the stapled .app in a signed DMG"
	@echo "  make notarize-dmg   Submit the DMG to Apple notary and staple"
	@echo "  make release        Full pipeline (check-tools, build, notarize, dmg, notarize)"
	@echo "  make publish        Tag the commit and publish the DMG as a GitHub release"
	@echo "  make clean          Remove build/ and dist/"

build:
	@bash $(SCRIPTS)/build.sh

test:
	@bash $(SCRIPTS)/test.sh $(PKG)

# Runs every step even when one fails, so one run reports everything.
check:
	@status=0; \
	bash $(SCRIPTS)/check-packages.sh || status=1; \
	python3 $(SCRIPTS)/check-docs.py || status=1; \
	bash $(SCRIPTS)/check-secrets.sh || status=1; \
	bash $(SCRIPTS)/build.sh || status=1; \
	bash $(SCRIPTS)/test.sh $(PKG) || status=1; \
	exit $$status

secrets:
	@bash $(SCRIPTS)/check-secrets.sh

# Relative, so each linked worktree runs the hook of the branch it has checked out. git says
# nothing when a branch from before the hook existed has none.
hooks:
	@command -v betterleaks >/dev/null || { echo "Install Betterleaks first: brew install betterleaks"; exit 1; }
	@git config core.hooksPath .githooks
	@echo "Pushes are now scanned for secrets, from every worktree whose branch contains .githooks/pre-push."

bump:
	@bash $(SCRIPTS)/bump-version.sh $(VERSION)

check-tools:
	@bash $(SCRIPTS)/check-tools.sh

build-release:
	@bash $(SCRIPTS)/build-release.sh

notarize-app: build-release
	@bash $(SCRIPTS)/notarize-app.sh

dmg: notarize-app
	@bash $(SCRIPTS)/make-dmg.sh

notarize-dmg: dmg
	@bash $(SCRIPTS)/notarize-dmg.sh

release: check-tools notarize-dmg
	@echo "Release complete."

# Intentionally not dependent on `release` — publishing should not silently
# rebuild. The script verifies the DMG exists, is stapled, and is not stale.
publish:
	@bash $(SCRIPTS)/publish-github.sh

clean:
	@rm -rf build dist
	@echo "Removed build/ and dist/"
