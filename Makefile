# NTFS for Mac — developer entry points.
PROJECT   := ntfs-for-mac.xcodeproj
DERIVED   := build/derived
DEST      := platform=macOS,arch=$(shell uname -m)
XCB       := xcodebuild -project $(PROJECT) -derivedDataPath $(DERIVED) -destination '$(DEST)'

.PHONY: generate test coverage leaks app icon release release-tag fixture clean

generate:            ## Regenerate the Xcode project from project.yml
	xcodegen generate --quiet

test:                ## Run the core unit tests with coverage
	./scripts/test.sh

coverage:            ## Per-file coverage of our code; fails below 90% (run `make test` first)
	./scripts/coverage.sh

leaks: generate      ## Run the whole test suite under leaks(1); fails on any leak
	./scripts/check-leaks.sh

app: generate        ## Build the app (Debug)
	$(XCB) -scheme ntfs-for-mac build -quiet

icon:                ## Re-render the app icon (+ docs/icon-1024.png)
	swift scripts/generate-icon.swift ntfs-for-mac/Assets.xcassets/AppIcon.appiconset docs/icon-1024.png

fixture:             ## Rebuild the NTFS test image with mkntfs
	./scripts/make-ntfs-fixture.sh

release:             ## Universal Release build → DMG in dist/ (VERSION=1.2.3 BUILD=n to stamp; see scripts/release.sh)
	./scripts/release.sh

release-tag:         ## Publish a release: tag main as vVERSION and push it (make release-tag VERSION=1.2.3)
	./scripts/tag-release.sh $(VERSION)

clean:
	rm -rf build $(PROJECT)
