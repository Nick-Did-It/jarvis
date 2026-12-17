.PHONY: help doctor test app build open check-public forget-signing clean

help:
	@printf '%s\n' 'make doctor          Check this Mac offline' \
	  'make test            Run Swift tests and privacy lint' \
	  'make app, make build Build and sign build/Jarvis.app' \
	  'make open            Launch the last build' \
	  'make check-public    Scan tracked public files' \
	  'make forget-signing  Delete the local signing keychain (irreversible)' \
	  'make clean           Remove Swift build products and the app'

doctor:
	@./scripts/doctor.sh

test:
	@./scripts/test.sh

app build:
	@./scripts/build-app.sh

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
