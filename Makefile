APP        := macos_indicator
BUNDLE     := build/$(APP).app
BIN        := $(BUNDLE)/Contents/MacOS/$(APP)
BUNDLE_ID  := com.nekoh.macos-indicator
VERSION    := $(shell git describe --tags --always --dirty 2>/dev/null || echo 0.0.0-dev)
LDFLAGS    := -ldflags "-X main.version=$(VERSION)"

.PHONY: all build bundle sign run install uninstall clean fmt vet tidy

all: bundle

build:
	@mkdir -p $(dir $(BIN))
	CGO_ENABLED=1 go build $(LDFLAGS) -o $(BIN) ./cmd/$(APP)

bundle: build
	@cp build/Info.plist $(BUNDLE)/Contents/Info.plist
	@echo "Bundled -> $(BUNDLE)"

sign: bundle
	codesign -s - --force --deep $(BUNDLE)

run: build
	$(BIN)

install: sign
	@cp -R $(BUNDLE) /Applications/
	@echo "Installed -> /Applications/$(APP).app"

uninstall:
	rm -rf /Applications/$(APP).app

clean:
	rm -rf $(BUNDLE)

fmt:
	go fmt ./...

vet:
	go vet ./...

tidy:
	go mod tidy
