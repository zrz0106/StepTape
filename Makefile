BUILD ?= build
CACHE ?= $(CURDIR)/build/cache
APP = $(BUILD)/StepTape.app
BIN = $(APP)/Contents/MacOS
CORE = Sources/Tape.swift Sources/Replay.swift
SWIFTC = xcrun swiftc -O -target $(shell uname -m)-apple-macos14.0 -module-cache-path "$(CACHE)"

.PHONY: all test
all: $(BIN)/StepTape $(BIN)/steptape-cli Info.plist StepTape.icns LICENSE
	mkdir -p $(APP)/Contents/Resources
	cp Info.plist $(APP)/Contents/
	cp StepTape.icns LICENSE $(APP)/Contents/Resources/
	codesign --force --sign - $(BIN)/steptape-cli
	codesign --force --sign - $(APP)
	codesign --verify --deep --strict $(APP)

$(BIN)/StepTape: $(CORE) Sources/App.swift Makefile
	mkdir -p $(BIN)
	$(SWIFTC) $(filter %.swift,$^) -o $@

$(BIN)/steptape-cli: $(CORE) Sources/CLI.swift Makefile
	mkdir -p $(BIN)
	$(SWIFTC) $(filter %.swift,$^) -o $@

test: $(BUILD)/check
	$(BUILD)/check

$(BUILD)/check: $(CORE) Tests/Check.swift Makefile
	mkdir -p $(BUILD)
	$(SWIFTC) $(filter %.swift,$^) -o $@

.PHONY: test-cli
test-cli: all
	python3 Tests/cli.py $(BIN)/steptape-cli

.PHONY: notarize
notarize: all
	sh scripts/notarize.sh "$(APP)"
