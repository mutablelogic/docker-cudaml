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
  GGML_VULKAN        ?= OFF
  CUDA_ARCHITECTURES ?= 87
  # Orin CPU is Cortex-A78AE; one variant, built with GCC 13 (nvcc 12.6 rejects GCC 14)
  CPU_ARM_ARCH       ?= armv8.2-a+dotprod+fp16
  SUFFIX             := -jetson
else
  BASE_IMAGE         ?= ubuntu:24.04
  CUDA_VERSION       ?= 12.9
  L4T_VERSION        ?= r36.4
  GGML_VULKAN        ?= ON
  ifeq ($(ARCH),amd64)
    # Device code for Turing to consumer Blackwell, so these run on any
    # 12.x driver without a JIT; 90 PTX covers newer GPUs (driver >= 575)
    CUDA_ARCHITECTURES ?= 75-real;80-real;86-real;89-real;90-real;120a-real;90-virtual
  else
    # ggml's default list (Grace Hopper, Blackwell, DGX Spark)
    CUDA_ARCHITECTURES ?=
  endif
  CPU_ARM_ARCH       ?=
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
  --build-arg GGML_VULKAN=$(GGML_VULKAN) \
  --build-arg "CUDA_ARCHITECTURES=$(CUDA_ARCHITECTURES)" \
  --build-arg "CPU_ARM_ARCH=$(CPU_ARM_ARCH)"

.PHONY: all docker docker-dev docker-rt docker-push test info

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
