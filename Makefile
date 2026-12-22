# The Command Line Tools lack the SwiftUI macro plugin required by the macOS 27 SDK: build with Xcode's toolchain.
DEVELOPER_DIR ?= /Applications/Xcode.app/Contents/Developer
export DEVELOPER_DIR

APP := build/PixelsMatters.app

# Signed with a stable local identity, the app keeps its Accessibility permission across rebuilds.
# Without one (see `make identity`), it is signed ad hoc and macOS forgets the permission at each build.
IDENTITY := PixelsMatters
SIGN := $(shell security find-identity -p codesigning 2>/dev/null | grep -q '"$(IDENTITY)"' && echo '$(IDENTITY)' || echo -)

# The sources hold no version: the bundle gets the latest tag (v0.0.1 gives 0.0.1, 0.0.0 before the first
# release) and, as its build number, the number of commits.
VERSION := $(or $(patsubst v%,%,$(shell git describe --tags --abbrev=0 --match 'v[0-9]*' 2>/dev/null)),0.0.0)
BUILD := $(or $(shell git rev-list --count HEAD 2>/dev/null),0)

DMG := build/PixelsMatters-$(VERSION).dmg

.PHONY: app dmg run install test coverage test-allocations lint strings dump lab bench clean identity

app:
	swift build -c release
	rm -rf $(APP)
	mkdir -p $(APP)/Contents/MacOS $(APP)/Contents/Resources
	cp "$$(swift build -c release --show-bin-path)/PixelsMatters" $(APP)/Contents/MacOS/
	cp Resources/Info.plist $(APP)/Contents/
	cp Resources/AppIcon.icns $(APP)/Contents/Resources/
	@# The French strings, in fr.lproj, shown on a Mac in French; the English ones are the sources' own.
	xcrun xcstringstool compile Resources/Localizable.xcstrings --output-directory $(APP)/Contents/Resources
	plutil -replace CFBundleShortVersionString -string "$(VERSION)" $(APP)/Contents/Info.plist
	plutil -replace CFBundleVersion -string "$(BUILD)" $(APP)/Contents/Info.plist
	@# Hardened runtime: no other process can inject code into the app, nor read its memory. It holds the Accessibility
	@# and Screen Recording permissions, which injected code would get too.
	codesign --force --options runtime --sign "$(SIGN)" $(APP)

# What a release ships: the app next to a link to /Applications, with the app's icon on the volume.
# Not `hdiutil makehybrid`: it gives every file Finder info, which a drag to /Applications carries along
# and which breaks the app's signature.
dmg: app
	rm -rf build/dmg build/dmg-rw.dmg $(DMG)
	mkdir -p build/dmg
	ditto $(APP) build/dmg/PixelsMatters.app
	cp Resources/AppIcon.icns build/dmg/.VolumeIcon.icns
	ln -s /Applications build/dmg/Applications
	hdiutil create -quiet -volname PixelsMatters -srcfolder build/dmg -fs HFS+ -format UDRW build/dmg-rw.dmg
	@# Mounted: the volume takes the icon (-srcfolder drops the flag), and the app is checked as users get it.
	mnt=$$(mktemp -d) && hdiutil attach -quiet -nobrowse -mountpoint "$$mnt" build/dmg-rw.dmg && \
		xcrun SetFile -a C "$$mnt" && codesign --verify --strict "$$mnt/PixelsMatters.app" && \
		codesign -dv "$$mnt/PixelsMatters.app" 2>&1 | grep -q 'flags=.*runtime'; status=$$?; \
		hdiutil detach -quiet "$$mnt"; rmdir "$$mnt"; exit $$status
	hdiutil convert -quiet build/dmg-rw.dmg -format UDZO -imagekey zlib-level=9 -o $(DMG)
	rm -rf build/dmg build/dmg-rw.dmg
	@echo "$(DMG)"

# Wait for the previous instance to exit, or LaunchServices refuses to open the new one (-600).
run: app
	-pkill -x PixelsMatters && sleep 1
	open $(APP)

install: app
	-pkill -x PixelsMatters && sleep 1
	rm -rf /Applications/PixelsMatters.app
	cp -R $(APP) /Applications/
	open /Applications/PixelsMatters.app

# Warnings fail the build: the code has none, keep it that way.
test:
	swift test --enable-code-coverage -Xswiftc -warnings-as-errors

# The share of each module's lines that `make test` ran, as a Markdown table. Views and calls into macOS count too:
# the number is there to be watched, not to be reached.
define COVERAGE_TABLE
[.data[0].files[] | select(.filename | startswith($$root))
  | {module: (.filename | ltrimstr($$root) | split("/")[0]), lines: .summary.lines}]
| group_by(.module)[]
| {module: .[0].module, covered: (map(.lines.covered) | add), count: (map(.lines.count) | add)}
| "| \(.module) | \(.covered * 100 / .count | floor)% | \(.covered) / \(.count) |"
endef
export COVERAGE_TABLE

coverage:
	@echo '| Module | Lines tested | |'
	@echo '|---|---:|---:|'
	@jq -r --arg root "$(CURDIR)/Sources/" "$$COVERAGE_TABLE" "$$(swift test --show-codecov-path)"

# The switcher's hot paths allocate nothing; the counts hold for optimized code only.
test-allocations:
	swift test -c release --scratch-path .build/allocations -Xswiftc -DBENCH -Xswiftc -enable-testing \
		-Xswiftc -warnings-as-errors --filter AllocationTests

# SwiftLint as CI runs it: a warning fails (.swiftlint.yml says which rules are off, and why).
lint:
	swiftlint lint --strict

# The strings the app shows, gathered from a release build into the catalog `make app` compiles (`#if DEBUG` code
# stays out). Built from scratch: an incremental build lists only the files it recompiles, and the sync would drop
# the others' strings. Fails on a string without French or one the sources no longer use: see to them in the
# catalog (Xcode edits it too), then run it again.
strings:
	rm -rf .build/strings .build/strings-data
	mkdir -p .build/strings-data
	swift build -c release --scratch-path .build/strings -Xswiftc -emit-localized-strings \
		-Xswiftc -emit-localized-strings-path -Xswiftc "$(CURDIR)/.build/strings-data"
	xcrun xcstringstool sync Resources/Localizable.xcstrings --stringsdata .build/strings-data/*.stringsdata
	@issues=$$(jq -r '.strings | to_entries[] | \
		if .value.extractionState == "stale" then "No longer in the sources: \(.key)" \
		elif .value.shouldTranslate == false then empty \
		elif .value.localizations.fr.stringUnit.state != "translated" then "No French: \(.key)" \
		else empty end' Resources/Localizable.xcstrings); \
	if [ -n "$$issues" ]; then echo "$$issues"; exit 1; fi

# What the app sees for each display (read-only).
dump:
	swift run PixelsMatters --dump

# The switcher in an ordinary window, with synthetic windows and an inspector (debug build).
lab:
	swift run PixelsMatters --lab

# The switcher's hot paths timed, and their allocations counted, on this Mac's windows. FILTER=capture for one.
bench:
	swift run -c release --scratch-path .build/bench -Xswiftc -DBENCH -Xswiftc -enable-testing PixelsMatters \
		--bench $(FILTER)

clean:
	rm -rf .build build

# Once per Mac: a self-signed code signing identity in the login keychain, usable by codesign only.
identity:
	@if security find-identity -p codesigning | grep -q '"$(IDENTITY)"'; then echo "$(IDENTITY) is already in the keychain"; exit 0; fi; \
	dir=$$(mktemp -d) && trap 'rm -rf "$$dir"' EXIT && \
	printf '[req]\ndistinguished_name=dn\nx509_extensions=ext\nprompt=no\n[dn]\nCN=$(IDENTITY)\n[ext]\nbasicConstraints=critical,CA:false\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=critical,codeSigning\n' > "$$dir/cert.cnf" && \
	/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$$dir/cert.cnf" -keyout "$$dir/key.pem" -out "$$dir/cert.pem" 2>/dev/null && \
	/usr/bin/openssl pkcs12 -export -name $(IDENTITY) -inkey "$$dir/key.pem" -in "$$dir/cert.pem" -out "$$dir/identity.p12" -passout pass:transient && \
	security import "$$dir/identity.p12" -k "$(HOME)/Library/Keychains/login.keychain-db" -P transient -T /usr/bin/codesign && \
	echo "$(IDENTITY) added to the login keychain"
