.PHONY: build test badge-test badge-native-test native-test integration-test widget-build xcode-project package dmg release-package public-release-check install run docs-screenshot clean

CODEX_BADGE_NODE ?= $(or $(firstword $(wildcard /Applications/ChatGPT.app/Contents/Resources/cua_node/bin/node /Applications/Codex.app/Contents/Resources/cua_node/bin/node)),node)

build:
	swift build

test:
	swift run CodexUsageVerifier

badge-test:
	"$(CODEX_BADGE_NODE)" --test Tests/codex_usage_badge_health.test.cjs Tests/codex_usage_badge_shared_quota.test.cjs Tests/codex_usage_badge_runtime.test.cjs Tests/codex_usage_badge_ui.test.cjs Tests/codex_usage_badge_tokens.test.cjs Tests/codex_usage_badge_wallpaper.test.cjs
	STARTUP_CONTROLLER_PATH="$(CURDIR)/Resources/CodexUsageBadge/macos/startup/controller.cjs" "$(CODEX_BADGE_NODE)" ThirdParty/codex-usage-badge/tests/startup-controller.cjs
	python3 -m unittest discover -s Tests -p 'test_badge_packaging.py'
	python3 -m unittest discover -s Tests -p 'test_release_*.py'

# Requires a logged-in macOS desktop; uses a disposable app, never ChatGPT.
native-test:
	/bin/bash Scripts/test_native.sh

badge-native-test:
	"$(CODEX_BADGE_NODE)" --test Tests/codex_usage_badge_startup_native.test.cjs

integration-test:
	swift run CodexUsageVerifier --integration

widget-build:
	swift build --product CodexUsageWidget

xcode-project:
	./Scripts/generate-project.sh

package:
	./Scripts/package.sh

dmg: package
	./Scripts/create_dmg.sh

release-package:
	./Scripts/release_package.sh

public-release-check:
	./Scripts/public_release_check.py

install:
	./Scripts/install.sh

run: package
	open "dist/Codex Monitor.app"

docs-screenshot:
	./Scripts/render-documentation-snapshot.sh

clean:
	swift package clean
	rm -rf dist
