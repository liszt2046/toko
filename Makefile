ARGS ?=

.PHONY: build test install uninstall clean

build:
	scripts/build.sh $(ARGS)

test:
	swift test $(ARGS)

install:
	scripts/install.sh $(ARGS)

uninstall:
	scripts/uninstall.sh $(ARGS)

clean:
	swift package clean
	rm -rf dist
