.PHONY: build

build:
	@echo "Usage: make build-<image>"
	@echo "  make build-claude"
	@echo "  make build-opencode"

build-claude:
	docker build --no-cache -t claude-code -f docker/Dockerfile.claude docker/

build-opencode:
	docker build --no-cache -t opencode -f docker/Dockerfile.opencode docker/
