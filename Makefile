.PHONY: build test app dmg smoke verify clean run

build:
	swift build

test:
	swift test

app:
	./Scripts/build-app.sh

dmg:
	./Scripts/create-dmg.sh

smoke: app
	./Scripts/smoke-test-app.sh

verify: test smoke

run: app
	open ./dist/ShiftIME.app

clean:
	swift package clean
	rm -rf dist
