.PHONY: help doctor test app build install update dmg open check-public forget-signing clean

help:
	@printf '%s\n' 'make doctor          Check this Mac offline' \
	  'make test            Run Swift tests and privacy lint' \
	  'make app, make build Build and sign build/Jarvis.app' \
	  'make install         Build and install Jarvis in Applications' \
	  'make update          Fast-forward, rebuild and install Jarvis' \
	  'make dmg             Create and verify build/Jarvis.dmg' \
	  'make open            Launch the last build' \
	  'make check-public    Scan tracked public files' \
	  'make forget-signing  Delete the local signing keychain (irreversible)' \
	  'make clean           Remove Swift build products, app and disk images'

doctor:
	@./scripts/doctor.sh

test:
	@./scripts/test.sh

app build:
	@./scripts/build-app.sh

install: app
	@./scripts/install-app.sh

update:
	@./scripts/update-app.sh

dmg: app
	@./scripts/build-dmg.sh

open:
	@open build/Jarvis.app

check-public:
	@./scripts/check-public.sh

forget-signing:
	@./scripts/local-identity.sh --forget

clean:
	@if pgrep -f 'build/Jarvis[.]app/Contents/MacOS/Jarvis' >/dev/null; then echo "Quit Jarvis first"; exit 1; fi
	@/usr/bin/swift package clean
	@rm -rf build/Jarvis.app
	@rm -f build/Jarvis*.dmg
