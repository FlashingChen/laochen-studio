.PHONY: build test app release clean

build:
	swift build

test:
	swift test

app:
	scripts/build-app.sh

release:
	CONFIG=release scripts/build-app.sh

clean:
	rm -rf .build build
