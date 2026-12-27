.PHONY: build test app release notarize clean

build:
	swift build

test:
	swift test

app:
	scripts/build-app.sh

release:
	CONFIG=release scripts/build-app.sh

notarize:
	scripts/notarize-release.sh

clean:
	rm -rf .build build
