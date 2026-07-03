DRIVER_VERSION  ?= 470.256.02
SOURCE_SUITE    ?= noble
TARGET_SUITE    ?= resolute
PACKAGING_VERSION ?= 470.239.06
IMAGE_NAME      ?= nvidia-470-builder
OUTPUT_DIR      ?= $(CURDIR)/output
DOCKER          ?= docker
BUILDKIT        ?= DOCKER_BUILDKIT=1
APPLY_PATCHES_TEMPLATE := scripts/apply-patches.sh.in
APPLY_PATCHES_SCRIPT   := scripts/apply-patches.sh

.PHONY: all build test clean distclean fetch-patches _fetch-patches shell help

all: build

## Build the .deb packages inside a Docker container.
## Output lands in ./output/
build: $(OUTPUT_DIR) $(APPLY_PATCHES_SCRIPT)
	$(BUILDKIT) $(DOCKER) build \
	    --platform linux/amd64 \
	    --target output \
	    --output type=local,dest=$(OUTPUT_DIR) \
	    --build-arg DRIVER_VERSION=$(DRIVER_VERSION) \
	    --build-arg SOURCE_SUITE=$(SOURCE_SUITE) \
	    --build-arg TARGET_SUITE=$(TARGET_SUITE) \
	    --build-arg PACKAGING_VERSION=$(PACKAGING_VERSION) \
	    --progress=plain \
	    .

## Run DKMS build test: install packages into Ubuntu 26.04 + kernel 7.0 headers and compile the module.
test: $(APPLY_PATCHES_SCRIPT)
	$(BUILDKIT) $(DOCKER) build \
	    --platform linux/amd64 \
	    --target test \
	    --build-arg DRIVER_VERSION=$(DRIVER_VERSION) \
	    --build-arg SOURCE_SUITE=$(SOURCE_SUITE) \
	    --build-arg TARGET_SUITE=$(TARGET_SUITE) \
	    --build-arg PACKAGING_VERSION=$(PACKAGING_VERSION) \
	    --progress=plain \
	    .

## Refresh all patches from upstream (joanbm/nvidia-470xx-linux-mainline).
## Run this to update patches when a newer kernel compatibility fix is released.
fetch-patches:
	@$(MAKE) --no-print-directory _fetch-patches

PATCH_BASE := https://raw.githubusercontent.com/joanbm/nvidia-470xx-linux-mainline/refs/heads/master/patches
PATCH_FILES := \
    0001-Fix-conftest-to-ignore-implicit-function-declaration.patch \
    0002-Fix-conftest-to-use-a-short-wchar_t.patch \
    0003-Fix-conftest-to-use-nv_drm_gem_vmap-which-has-the-se.patch \
    kernel-6.10.patch \
    kernel-6.12.patch \
    nvidia-470xx-fix-linux-6.13.patch \
    nvidia-470xx-fix-linux-6.14.patch \
    nvidia-470xx-fix-linux-6.15.patch \
    nvidia-470xx-fix-linux-6.17.patch \
    nvidia-470xx-fix-gcc-15.patch \
    nvidia-470xx-fix-linux-6.19-part1.patch \
    nvidia-470xx-fix-linux-6.19-part2.patch \
    nvidia-470xx-fix-linux-7.0.patch

$(APPLY_PATCHES_SCRIPT): $(APPLY_PATCHES_TEMPLATE) Makefile
	@awk -v patches='$(PATCH_FILES)' '\
	    /@PATCHES@/ { \
	        n = split(patches, p, /[[:space:]]+/); \
	        for (i = 1; i <= n; i++) if (p[i] != "") printf "    \"%s\"\n", p[i]; \
	        next; \
	    } \
	    { print } \
	' $< > $@
	@chmod +x $@

_fetch-patches:
	@for p in $(PATCH_FILES); do \
	    echo "Fetching $$p ..."; \
	    curl -sSf "$(PATCH_BASE)/$$p" -o "patches/$$p" || exit 1; \
	done
	@echo "Patches updated."

## Open a shell inside the build container for debugging.
shell: $(APPLY_PATCHES_SCRIPT)
	$(BUILDKIT) $(DOCKER) build \
	    --platform linux/amd64 \
	    --target build \
	    -t $(IMAGE_NAME)-debug \
	    --build-arg DRIVER_VERSION=$(DRIVER_VERSION) \
	    --build-arg SOURCE_SUITE=$(SOURCE_SUITE) \
	    --build-arg TARGET_SUITE=$(TARGET_SUITE) \
	    --build-arg PACKAGING_VERSION=$(PACKAGING_VERSION) \
	    .
	$(DOCKER) run --rm -it $(IMAGE_NAME)-debug bash

$(OUTPUT_DIR):
	mkdir -p $@

## Remove build output.
clean:
	rm -rf $(OUTPUT_DIR)

## Remove build output and cached Docker images.
distclean: clean
	$(DOCKER) rmi $(IMAGE_NAME)-debug 2>/dev/null || true

help:
	@grep -E '^## ' Makefile | sed 's/^## //'
