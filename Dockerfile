# syntax=docker/dockerfile:1.4

ARG DRIVER_VERSION=470.256.02
ARG SOURCE_SUITE=noble
ARG TARGET_SUITE=resolute
ARG PACKAGING_VERSION=470.239.06

# Stage 1a: Fetch the driver source from jammy-updates.
# Both jammy and noble ship the driver as a transitional stub that redirects to 535,
# BUT the .orig.tar.gz (273 MB) still contains the real NVIDIA .run file.
# We only need the driver binary tree from this stage; the debian/ is discarded below.
FROM --platform=linux/amd64 ubuntu:22.04 AS source-driver
ARG DRIVER_VERSION

RUN apt-get update && \
    apt-get install -y --no-install-recommends dpkg-dev ca-certificates \
    && rm -rf /var/lib/apt/lists/*

RUN echo "deb-src http://archive.ubuntu.com/ubuntu jammy restricted" >> /etc/apt/sources.list && \
    echo "deb-src http://archive.ubuntu.com/ubuntu jammy-updates restricted" >> /etc/apt/sources.list && \
    echo "deb-src http://security.ubuntu.com/ubuntu jammy-security restricted" >> /etc/apt/sources.list && \
    apt-get update && \
    mkdir /source && cd /source && \
    apt-get source --download-only nvidia-graphics-drivers-470 && \
    dpkg-source -x *.dsc src

# Stage 1b: Fetch the packaging source for its real (non-transitional)
# debian/ packaging.  We'll graft this onto the driver tree and rewrite the
# version references so the build picks up the correct .run file.
FROM --platform=linux/amd64 ubuntu:${SOURCE_SUITE} AS source-packaging
ARG SOURCE_SUITE
ARG PACKAGING_VERSION

RUN apt-get update && \
    apt-get install -y --no-install-recommends dpkg-dev ca-certificates \
    && rm -rf /var/lib/apt/lists/*

RUN echo "deb-src http://archive.ubuntu.com/ubuntu ${SOURCE_SUITE} restricted" >> /etc/apt/sources.list && \
    apt-get update && \
    mkdir /source && cd /source && \
    apt-get source --download-only nvidia-graphics-drivers-470=${PACKAGING_VERSION}-0ubuntu2 && \
    dpkg-source -x *.dsc src

# Assemble: driver tree + packaging debian/ with version rewritten.
FROM --platform=linux/amd64 ubuntu:${SOURCE_SUITE} AS source
ARG DRIVER_VERSION
ARG PACKAGING_VERSION

RUN apt-get update && \
    apt-get install -y --no-install-recommends python3 \
    && rm -rf /var/lib/apt/lists/*

COPY --from=source-driver     /source/src/ /source/src/
COPY --from=source-packaging  /source/src/debian/ /source/src/debian/

# Rewrite packaging version references so the build locates the driver .run file.
RUN find /source/src/debian -type f | \
    xargs grep -rl "${PACKAGING_VERSION}" | \
    xargs sed -i "s/${PACKAGING_VERSION}/${DRIVER_VERSION}/g"

# Stage 2: Build against the target Ubuntu suite with kernel 7.0 patches.
FROM --platform=linux/amd64 ubuntu:${TARGET_SUITE} AS build
ARG TARGET_SUITE

RUN apt-get update && \
    DEBIAN_FRONTEND=noninteractive \
    apt-get install -y --no-install-recommends \
        python3 \
        dpkg-dev \
        ca-certificates \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /build

COPY --from=source /source/src/ ./src/
COPY scripts/apply-patches.sh  /usr/local/bin/apply-patches
COPY scripts/patch-rules.py    /usr/local/bin/patch-rules
RUN chmod +x /usr/local/bin/apply-patches \
             /usr/local/bin/patch-rules

# execstack was removed from Ubuntu 26.04; drop it from Build-Depends before
# apt tries to resolve it.
RUN sed -i '/^[[:space:]]*execstack,\?[[:space:]]*$/d' /build/src/debian/control

# Install all build-dependencies declared in debian/control.
RUN apt-get update && \
    DEBIAN_FRONTEND=noninteractive apt-get -y build-dep ./src && \
    rm -rf /var/lib/apt/lists/*

COPY patches/ ./src/debian/patches/

# Inject apply-patches into the unpack-stamp target and stub execstack calls.
RUN patch-rules /build/src/debian/rules /build/src/debian/patches

# Retarget changelog suite to the build target.
RUN cd src && \
    sed -i "1s/) [^;]*;/) ${TARGET_SUITE};/" debian/changelog

# Build binary packages (no signing, parallel).
RUN cd src && \
    DEB_BUILD_OPTIONS="nocheck noautodbgsym" \
    dpkg-buildpackage -us -uc -b -j"$(nproc)"

# Export stage: collect .deb files for --output.
FROM scratch AS output
COPY --from=build /build/*.deb /

# Test stage: install DKMS packages and verify the kernel module compiles
# against the target Ubuntu suite's kernel headers.
FROM --platform=linux/amd64 ubuntu:${TARGET_SUITE} AS test
ARG DRIVER_VERSION

RUN apt-get update && \
    DEBIAN_FRONTEND=noninteractive \
    apt-get install -y --no-install-recommends \
        linux-headers-generic \
        dkms \
    && rm -rf /var/lib/apt/lists/*

COPY --from=build /build/*.deb /debs/

# Install kernel-source and kernel-common first (no DKMS auto-build triggered).
RUN apt-get update && \
    DEBIAN_FRONTEND=noninteractive \
    apt-get install -y --no-install-recommends \
        /debs/nvidia-kernel-source-470_*.deb \
        /debs/nvidia-kernel-common-470_*.deb \
    && rm -rf /var/lib/apt/lists/*

# Install the DKMS package; its postinst triggers an auto-build which may fail
# at this stage — ignore and run dkms build explicitly below so we get the
# full make.log on failure.
RUN apt-get update && \
    { \
        DEBIAN_FRONTEND=noninteractive \
        apt-get install -y --no-install-recommends /debs/nvidia-dkms-470_*.deb || \
        { \
            status=$?; \
            test -d "/usr/src/nvidia-${DRIVER_VERSION}" || exit "$status"; \
            echo "nvidia-dkms-470 installed its source tree; continuing after DKMS postinst failure"; \
        }; \
    } && \
    rm -rf /var/lib/apt/lists/*

RUN KVER=$(ls -d /usr/src/linux-headers-*-generic 2>/dev/null | head -1 | sed 's|.*/linux-headers-||') && \
    echo "--- Testing dkms build: nvidia/${DRIVER_VERSION} against kernel $KVER ---" && \
    if dkms build -m nvidia -v "${DRIVER_VERSION}" -k "$KVER"; then \
        echo "--- PASS: dkms build succeeded ---"; \
    else \
        echo "--- FAIL: dkms build failed, make.log: ---"; \
        cat "/var/lib/dkms/nvidia/${DRIVER_VERSION}/build/make.log" || true; \
        exit 1; \
    fi
