# The Command Line Tools lack the SwiftUI macro plugin required by the macOS 27 SDK: build with Xcode's toolchain.
DEVELOPER_DIR ?= /Applications/Xcode.app/Contents/Developer
export DEVELOPER_DIR

APP := build/PixelsMatters.app

.PHONY: app run install test dump clean

app:
	swift build -c release
	rm -rf $(APP)
	mkdir -p $(APP)/Contents/MacOS
	cp "$$(swift build -c release --show-bin-path)/PixelsMatters" $(APP)/Contents/MacOS/
	cp Resources/Info.plist $(APP)/Contents/
	codesign --force --sign - $(APP)

# Wait for the previous instance to exit, or LaunchServices refuses to open the new one (-600).
run: app
	-pkill -x PixelsMatters && sleep 1
	open $(APP)

install: app
	-pkill -x PixelsMatters && sleep 1
	rm -rf /Applications/PixelsMatters.app
	cp -R $(APP) /Applications/
	open /Applications/PixelsMatters.app

test:
	swift test

# What the app sees for each display (read-only).
dump:
	swift run PixelsMatters --dump

clean:
	rm -rf .build build
