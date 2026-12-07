# Upstream versions (ggml must match the ggml that llama.cpp is synced to,
# see llama.cpp/scripts/sync-ggml.last)
GGML_VERSION    ?= v1.2.0
LLAMA_VERSION   ?= v1.1.1
WHISPER_VERSION ?= v1.9.6

# Platform: generic (amd64/arm64, CUDA + Vulkan) or jetson (arm64, L4T CUDA)
PLATFORM ?= generic
ARCH     ?= $(shell uname -m | sed -e 's/x86_64/amd64/' -e 's/aarch64/arm64/')

ifeq ($(PLATFORM),jetson)
  BASE_IMAGE         ?= ubuntu:24.04
  CUDA_VERSION       ?= 12.6
  L4T_VERSION        ?= r36.4
  IMAGE_GGML_VULKAN  ?= OFF
  IMAGE_CUDA_ARCHITECTURES ?= 87
  # Orin CPU is Cortex-A78AE; one variant, built with GCC 13 (nvcc 12.6 rejects GCC 14)
  IMAGE_CPU_ARM_ARCH       ?= armv8.2-a+dotprod+fp16
  SUFFIX             := -jetson
else
  BASE_IMAGE         ?= ubuntu:24.04
  CUDA_VERSION       ?= 12.9
  L4T_VERSION        ?= r36.4
  IMAGE_GGML_VULKAN  ?= ON
  ifeq ($(ARCH),amd64)
    # Device code for Turing to consumer Blackwell, so these run on any
    # 12.x driver without a JIT; 90 PTX covers newer GPUs (driver >= 575)
    IMAGE_CUDA_ARCHITECTURES ?= 75-real;80-real;86-real;89-real;90-real;120a-real;90-virtual
  else
    # ggml's default list (Grace Hopper, Blackwell, DGX Spark)
    IMAGE_CUDA_ARCHITECTURES ?=
  endif
  IMAGE_CPU_ARM_ARCH       ?=
  SUFFIX             :=
endif

# Image names: <registry>/ml-{dev,rt}:<version>[-jetson]-<arch>
DOCKER          ?= docker
DOCKER_REGISTRY ?= ghcr.io/mutablelogic
VERSION         ?= $(shell git describe --tags --always 2>/dev/null | sed 's/^v//')
TAG             := $(VERSION)$(SUFFIX)
IMAGE_DEV       := $(DOCKER_REGISTRY)/ml-dev:$(TAG)-$(ARCH)
IMAGE_RT        := $(DOCKER_REGISTRY)/ml-rt:$(TAG)-$(ARCH)

# Extra flags for docker buildx build (e.g. --cache-from / --cache-to)
DOCKER_BUILD_FLAGS ?=

BUILD_ARGS := $(DOCKER_BUILD_FLAGS) \
  --platform linux/$(ARCH) \
  --build-arg BASE_IMAGE=$(BASE_IMAGE) \
  --build-arg PLATFORM=$(PLATFORM) \
  --build-arg CUDA_VERSION=$(CUDA_VERSION) \
  --build-arg L4T_VERSION=$(L4T_VERSION) \
  --build-arg GGML_VERSION=$(GGML_VERSION) \
  --build-arg LLAMA_VERSION=$(LLAMA_VERSION) \
  --build-arg WHISPER_VERSION=$(WHISPER_VERSION) \
  --build-arg GGML_VULKAN=$(IMAGE_GGML_VULKAN) \
  --build-arg "CUDA_ARCHITECTURES=$(or $(CUDA_ARCHITECTURES),$(IMAGE_CUDA_ARCHITECTURES))" \
  --build-arg "CPU_ARM_ARCH=$(or $(CPU_ARM_ARCH),$(IMAGE_CPU_ARM_ARCH))"

.PHONY: all docker docker-dev docker-rt docker-push test info ggml llama whisper install clean

all: docker

info:
	@echo "PLATFORM=$(PLATFORM) ARCH=$(ARCH) BASE_IMAGE=$(BASE_IMAGE) CUDA=$(CUDA_VERSION)"
	@echo "ggml=$(GGML_VERSION) llama.cpp=$(LLAMA_VERSION) whisper.cpp=$(WHISPER_VERSION)"
	@echo "$(IMAGE_DEV)"
	@echo "$(IMAGE_RT)"

docker: docker-dev docker-rt

docker-dev:
	$(DOCKER) buildx build $(BUILD_ARGS) --target dev --load --tag $(IMAGE_DEV) .

docker-rt:
	$(DOCKER) buildx build $(BUILD_ARGS) --target runtime --load --tag $(IMAGE_RT) .

docker-push: docker
	$(DOCKER) push $(IMAGE_DEV)
	$(DOCKER) push $(IMAGE_RT)

# Smoke test the runtime image: list the backends ggml can load on this host.
# Pass GPU flags with DOCKER_RUN_FLAGS, e.g.
#   DOCKER_RUN_FLAGS="--gpus all"          (NVIDIA)
#   DOCKER_RUN_FLAGS="--runtime nvidia"    (Jetson)
#   DOCKER_RUN_FLAGS="--device /dev/dri"   (Vulkan via Mesa)
test:
	$(DOCKER) run --rm $(DOCKER_RUN_FLAGS) $(IMAGE_RT) llama-cli --list-devices
	$(DOCKER) run --rm $(DOCKER_RUN_FLAGS) $(IMAGE_RT) whisper-cli --help > /dev/null 2>&1

###############################################################################
# Native builds, without Docker: build any of ggml, llama and whisper, then
# install them all to PREFIX, with headers, shared libraries, pkg-config
# files (ggml.pc, llama.pc, whisper.pc) and CMake package files:
#
#   make ggml whisper PREFIX=$HOME/.local
#   make install PREFIX=$HOME/.local
#
# Build and install with the same PREFIX: it is in the pkg-config files and
# the libraries' rpaths. llama and whisper build against a staged copy of
# ggml in BUILD_DIR, so nothing is installed until "make install".
#
# Sources are cloned at the pinned versions into SRC_DIR, unless they are
# there already (ggml-<version>, llama.cpp-<version>, whisper.cpp-<version>).
#
# Backends are detected on Linux (CUDA if nvcc is found, Vulkan if glslc and
# the Vulkan headers are), and are loaded at runtime (GGML_BACKEND_DL), with
# every CPU variant. macOS builds Metal and the native CPU into the library.
# Override any of GGML_CUDA, GGML_VULKAN, GGML_METAL, GGML_NATIVE,
# GGML_BACKEND_DL, CUDA_ARCHITECTURES or CPU_ARM_ARCH.

PREFIX    ?= /opt/ggml
BUILD_DIR ?= build
SRC_DIR   ?= $(BUILD_DIR)/src
JOBS      ?= $(shell getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)

OS        := $(shell uname -s)
BUILD     := $(abspath $(BUILD_DIR))
SRC       := $(abspath $(SRC_DIR))
STAGE     := $(BUILD)/stage
CMAKE     ?= cmake

ifeq ($(OS),Darwin)
  GGML_CUDA       ?= OFF
  GGML_VULKAN     ?= OFF
  GGML_METAL      ?= ON
  GGML_NATIVE     ?= ON
  GGML_BACKEND_DL ?= OFF
else
  GGML_CUDA       ?= $(if $(or $(shell command -v nvcc 2>/dev/null),$(wildcard /usr/local/cuda/bin/nvcc)),ON,OFF)
  GGML_VULKAN     ?= $(if $(shell command -v glslc >/dev/null 2>&1 && pkg-config --exists vulkan && echo y),ON,OFF)
  GGML_METAL      ?= OFF
  GGML_NATIVE     ?= OFF
  GGML_BACKEND_DL ?= ON
endif
LLAMA_OPENSSL ?= $(if $(shell pkg-config --exists openssl && echo y),ON,OFF)

# The image's CUDA architectures and CPU variant (above) are for Docker builds
# only: native builds take ggml's defaults for the installed toolkit
CUDA_ARCHITECTURES ?=
CPU_ARM_ARCH       ?=

# One CPU backend for CPU_ARM_ARCH, or every variant when backends are
# loaded at runtime and the build isn't native. Settings which aren't given
# are removed from the CMake cache (-U), so a rebuild with other options
# doesn't keep them
ifneq ($(CPU_ARM_ARCH),)
  GGML_CPU_FLAGS := -DGGML_CPU_ALL_VARIANTS=OFF -DGGML_CPU_ARM_ARCH=$(CPU_ARM_ARCH)
else ifeq ($(GGML_BACKEND_DL)$(GGML_NATIVE),ONOFF)
  GGML_CPU_FLAGS := -DGGML_CPU_ALL_VARIANTS=ON -UGGML_CPU_ARM_ARCH
else
  GGML_CPU_FLAGS := -DGGML_CPU_ALL_VARIANTS=OFF -UGGML_CPU_ARM_ARCH
endif

CMAKE_FLAGS := \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_INSTALL_PREFIX=$(PREFIX) \
  -DCMAKE_INSTALL_LIBDIR=lib \
  -DCMAKE_INSTALL_RPATH=$(PREFIX)/lib \
  $(if $(filter Darwin,$(OS)),-DCMAKE_INSTALL_NAME_DIR=$(PREFIX)/lib) \
  -DCMAKE_PREFIX_PATH=$(STAGE)$(PREFIX) \
  -DBUILD_SHARED_LIBS=ON

GGML_FLAGS := $(GGML_CPU_FLAGS) \
  -DGGML_NATIVE=$(GGML_NATIVE) \
  -DGGML_BACKEND_DL=$(GGML_BACKEND_DL) \
  $(if $(filter ON,$(GGML_BACKEND_DL)),-DGGML_BACKEND_DIR=$(PREFIX)/lib/ggml,-UGGML_BACKEND_DIR) \
  -DGGML_CUDA=$(GGML_CUDA) \
  $(if $(and $(filter ON,$(GGML_CUDA)),$(CUDA_ARCHITECTURES)),"-DCMAKE_CUDA_ARCHITECTURES=$(CUDA_ARCHITECTURES)",-UCMAKE_CUDA_ARCHITECTURES) \
  -DGGML_VULKAN=$(GGML_VULKAN) \
  -DGGML_METAL=$(GGML_METAL) \
  $(if $(filter ON,$(GGML_METAL)),-DGGML_METAL_EMBED_LIBRARY=ON) \
  -DGGML_BUILD_TESTS=OFF \
  -DGGML_BUILD_EXAMPLES=OFF

$(SRC)/ggml-$(GGML_VERSION):
	git clone --quiet --depth 1 --branch $(GGML_VERSION) https://github.com/ggml-org/ggml.git $@

$(SRC)/llama.cpp-$(LLAMA_VERSION):
	git clone --quiet --depth 1 --branch $(LLAMA_VERSION) https://github.com/ggml-org/llama.cpp.git $@

$(SRC)/whisper.cpp-$(WHISPER_VERSION):
	git clone --quiet --depth 1 --branch $(WHISPER_VERSION) https://github.com/ggml-org/whisper.cpp.git $@

# ggml is staged in BUILD_DIR, for llama and whisper to build against
ggml: $(SRC)/ggml-$(GGML_VERSION)
	@echo ">>> ggml $(GGML_VERSION): CUDA=$(GGML_CUDA) VULKAN=$(GGML_VULKAN) METAL=$(GGML_METAL) NATIVE=$(GGML_NATIVE) BACKEND_DL=$(GGML_BACKEND_DL) PREFIX=$(PREFIX)"
	$(CMAKE) -S $< -B $(BUILD)/ggml $(CMAKE_FLAGS) $(GGML_FLAGS)
	$(CMAKE) --build $(BUILD)/ggml -j $(JOBS)
	DESTDIR=$(STAGE) $(CMAKE) --install $(BUILD)/ggml > /dev/null

llama: ggml $(SRC)/llama.cpp-$(LLAMA_VERSION)
	@echo ">>> llama.cpp $(LLAMA_VERSION)"
	$(CMAKE) -S $(SRC)/llama.cpp-$(LLAMA_VERSION) -B $(BUILD)/llama $(CMAKE_FLAGS) \
	  -DLLAMA_USE_SYSTEM_GGML=ON -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_EXAMPLES=OFF \
	  -DLLAMA_BUILD_TOOLS=ON -DLLAMA_BUILD_SERVER=ON -DLLAMA_OPENSSL=$(LLAMA_OPENSSL)
	$(CMAKE) --build $(BUILD)/llama -j $(JOBS)

whisper: ggml $(SRC)/whisper.cpp-$(WHISPER_VERSION)
	@echo ">>> whisper.cpp $(WHISPER_VERSION)"
	$(CMAKE) -S $(SRC)/whisper.cpp-$(WHISPER_VERSION) -B $(BUILD)/whisper $(CMAKE_FLAGS) \
	  -DWHISPER_USE_SYSTEM_GGML=ON -DWHISPER_BUILD_TESTS=OFF \
	  -DWHISPER_BUILD_EXAMPLES=ON -DWHISPER_BUILD_SERVER=ON
	$(CMAKE) --build $(BUILD)/whisper -j $(JOBS)

# A pkg-config file for a library llama.cpp installs without one, at the
# version in the shell variable $ver: $(call pc,name,description,libs,include subdirectory)
pc = printf '%s\n' 'prefix=$(PREFIX)' 'libdir=$${prefix}/lib' 'includedir=$${prefix}/include' '' \
  'Name: $(1)' 'Description: $(2)' "Version: $$ver" 'Requires: llama' \
  'Libs: -L$${libdir} $(3)' 'Cflags: -I$${includedir}$(4)'

# Headers of llama.cpp's common library which aren't installed: they are only
# used inside it, and depend on its build (subproc.h changes layout with
# LLAMA_SUBPROCESS) or on vendored headers (http.h needs cpp-httplib)
COMMON_PRIVATE_HEADERS := http.h subproc.h

# Install what has been built, refusing a PREFIX it wasn't built for. llama.cpp's
# common library (chat templates, the tts prompt) is installed with its headers
# in include/llama-common, from the source tree and at the version llama was
# configured with: it has no stable API. DESTDIR stages the install.
install:
	@test -f $(BUILD)/ggml/CMakeCache.txt || { echo "Nothing built: run make ggml, llama or whisper first" >&2; exit 1; }
	@for p in ggml llama whisper; do \
	  test -f $(BUILD)/$$p/CMakeCache.txt || continue; \
	  grep -qxF 'CMAKE_INSTALL_PREFIX:PATH=$(PREFIX)' $(BUILD)/$$p/CMakeCache.txt || { \
	    echo "$$p was built for another PREFIX: build it again with PREFIX=$(PREFIX)" >&2; exit 1; }; \
	done
	@for p in ggml llama whisper; do \
	  test -f $(BUILD)/$$p/CMakeCache.txt || continue; \
	  echo ">>> installing $$p to $(PREFIX)"; \
	  $(CMAKE) --install $(BUILD)/$$p > /dev/null || exit 1; \
	done
	@test -f $(BUILD)/llama/CMakeCache.txt || exit 0; \
	  src=$$(sed -n 's/^CMAKE_HOME_DIRECTORY:INTERNAL=//p' $(BUILD)/llama/CMakeCache.txt); \
	  ver=$$(sed -n 's/^Version: //p' $(BUILD)/llama/llama.pc); \
	  dest="$(DESTDIR)$(PREFIX)"; \
	  test -d "$$src/common" -a -n "$$ver" || { echo "llama's build has no source tree or version: build it again" >&2; exit 1; }; \
	  echo ">>> installing llama.cpp's common headers, mtmd.pc and llama-common.pc"; \
	  install -d "$$dest/include/llama-common/jinja" "$$dest/lib/pkgconfig" || exit 1; \
	  for h in "$$src"/common/*.h; do \
	    case " $(COMMON_PRIVATE_HEADERS) " in *" $${h##*/} "*) continue ;; esac; \
	    install -m 644 "$$h" "$$dest/include/llama-common/" || exit 1; \
	  done; \
	  install -m 644 "$$src"/common/jinja/*.h "$$dest/include/llama-common/jinja/" && \
	  $(call pc,mtmd,llama.cpp multimodal and audio generation,-lmtmd,) > "$$dest/lib/pkgconfig/mtmd.pc" && \
	  $(call pc,llama-common,llama.cpp common library (no stable API),-lllama-common,/llama-common) > "$$dest/lib/pkgconfig/llama-common.pc"

clean:
	rm -rf $(BUILD)
