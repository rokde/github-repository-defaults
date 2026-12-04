.PHONY: test lint
test:
	bats tests/
lint:
	shellcheck bin/defaults lib/*.sh tests/fake-gh/gh
