# syntax=docker/dockerfile:1
#
# ggml + llama.cpp + whisper.cpp with dynamically loaded backends.
#
#   generic (amd64, arm64): ubuntu:24.04, CPU variants + CUDA + Vulkan
#   jetson  (arm64):        ubuntu:24.04, single CPU variant + CUDA (L4T / JetPack 6)
#
# Targets:
#   dev      toolchain + headers + libraries, for building things on top
#   runtime  shared libraries + tools only

ARG BASE_IMAGE=ubuntu:24.04

###############################################################################
# Toolchain

FROM ${BASE_IMAGE} AS toolchain
ARG PLATFORM=generic
ARG CUDA_VERSION=12.9
ARG L4T_VERSION=r36.4
COPY scripts/install-deps.sh /usr/local/sbin/install-deps.sh
RUN PLATFORM=${PLATFORM} CUDA_VERSION=${CUDA_VERSION} L4T_VERSION=${L4T_VERSION} \
    sh /usr/local/sbin/install-deps.sh dev
ENV PATH=/usr/local/cuda/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

###############################################################################
# Build ggml, llama.cpp, whisper.cpp

FROM toolchain AS build
ARG GGML_VERSION
ARG LLAMA_VERSION
ARG WHISPER_VERSION
ARG GGML_CUDA=ON
ARG GGML_VULKAN=ON
ARG CUDA_ARCHITECTURES=
ARG CPU_ARM_ARCH=
ADD --keep-git-dir=true https://github.com/ggml-org/ggml.git#${GGML_VERSION} /src/ggml-${GGML_VERSION}
ADD --keep-git-dir=true https://github.com/ggml-org/llama.cpp.git#${LLAMA_VERSION} /src/llama.cpp-${LLAMA_VERSION}
ADD --keep-git-dir=true https://github.com/ggml-org/whisper.cpp.git#${WHISPER_VERSION} /src/whisper.cpp-${WHISPER_VERSION}
COPY Makefile /src/Makefile
RUN make -C /src SRC_DIR=/src BUILD_DIR=/tmp/build PREFIX=/opt/ggml \
      GGML_VERSION=${GGML_VERSION} LLAMA_VERSION=${LLAMA_VERSION} WHISPER_VERSION=${WHISPER_VERSION} \
      GGML_CUDA=${GGML_CUDA} GGML_VULKAN=${GGML_VULKAN} \
      CUDA_ARCHITECTURES="${CUDA_ARCHITECTURES}" CPU_ARM_ARCH="${CPU_ARM_ARCH}" \
      ggml llama whisper install \
 && rm -rf /tmp/build

###############################################################################
# Development image

FROM toolchain AS dev
ARG PLATFORM=generic
ARG CUDA_VERSION=12.9
COPY --from=build /opt/ggml /opt/ggml
RUN echo /opt/ggml/lib > /etc/ld.so.conf.d/ggml.conf && ldconfig
ENV PATH=/opt/ggml/bin:/usr/local/cuda/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    PKG_CONFIG_PATH=/opt/ggml/lib/pkgconfig \
    CMAKE_PREFIX_PATH=/opt/ggml \
    GGML_PLATFORM=${PLATFORM} \
    NVIDIA_VISIBLE_DEVICES=all \
    NVIDIA_DRIVER_CAPABILITIES=compute,utility,graphics

###############################################################################
# Runtime image

FROM ${BASE_IMAGE} AS runtime
ARG PLATFORM=generic
ARG CUDA_VERSION=12.9
ARG L4T_VERSION=r36.4
COPY scripts/install-deps.sh /usr/local/sbin/install-deps.sh
RUN PLATFORM=${PLATFORM} CUDA_VERSION=${CUDA_VERSION} L4T_VERSION=${L4T_VERSION} \
    sh /usr/local/sbin/install-deps.sh runtime \
 && rm /usr/local/sbin/install-deps.sh
COPY --from=build /opt/ggml/bin /opt/ggml/bin
COPY --from=build /opt/ggml/lib /opt/ggml/lib
RUN echo /opt/ggml/lib > /etc/ld.so.conf.d/ggml.conf \
 && echo /usr/local/cuda/lib64 > /etc/ld.so.conf.d/cuda.conf \
 && ldconfig
ENV PATH=/opt/ggml/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    GGML_PLATFORM=${PLATFORM} \
    NVIDIA_VISIBLE_DEVICES=all \
    NVIDIA_DRIVER_CAPABILITIES=compute,utility,graphics
