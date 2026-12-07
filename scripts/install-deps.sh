#!/bin/sh
# Install system packages for the dev (build) or runtime image.
#
# Usage: install-deps.sh dev|runtime
#
# Environment:
#   PLATFORM      generic (amd64/arm64 with CUDA + Vulkan) or jetson (L4T CUDA)
#   CUDA_VERSION  e.g. 12.9 (generic) or 12.6 (jetson)
#   L4T_VERSION   Jetson apt repository release, e.g. r36.4 (jetson only)
set -eu

MODE="${1:?usage: install-deps.sh dev|runtime}"
PLATFORM="${PLATFORM:-generic}"
CUDA_VERSION="${CUDA_VERSION:?CUDA_VERSION must be set}"
CUDA_PKG="$(echo "${CUDA_VERSION}" | tr . -)"
CUDA_MAJOR="${CUDA_VERSION%%.*}"
ARCH="$(dpkg --print-architecture)"
. /etc/os-release
export DEBIAN_FRONTEND=noninteractive

apt-get update
apt-get install -y --no-install-recommends ca-certificates curl gnupg

# NVIDIA apt repository
case "${PLATFORM}" in
generic)
  DISTRO="ubuntu$(echo "${VERSION_ID}" | tr -d .)"
  case "${ARCH}" in
    amd64) REPO=x86_64 ;;
    arm64) REPO=sbsa ;;
    *) echo "Unsupported architecture: ${ARCH}" >&2; exit 1 ;;
  esac
  curl -fsSL -o /tmp/cuda-keyring.deb \
    "https://developer.download.nvidia.com/compute/cuda/repos/${DISTRO}/${REPO}/cuda-keyring_1.1-1_all.deb"
  dpkg -i /tmp/cuda-keyring.deb
  rm /tmp/cuda-keyring.deb
  ;;
jetson)
  [ "${ARCH}" = "arm64" ] || { echo "jetson requires arm64" >&2; exit 1; }
  L4T_VERSION="${L4T_VERSION:?L4T_VERSION must be set}"
  curl -fsSL https://repo.download.nvidia.com/jetson/jetson-ota-public.asc \
    | gpg --dearmor -o /usr/share/keyrings/jetson-ota.gpg
  echo "deb [signed-by=/usr/share/keyrings/jetson-ota.gpg] https://repo.download.nvidia.com/jetson/common ${L4T_VERSION} main" \
    > /etc/apt/sources.list.d/nvidia-jetson.list
  ;;
*)
  echo "Unknown PLATFORM: ${PLATFORM}" >&2; exit 1 ;;
esac
apt-get update

# libssl was renamed for the 64-bit time_t transition in 24.04
if [ "${VERSION_ID}" = "22.04" ]; then LIBSSL=libssl3; else LIBSSL=libssl3t64; fi

case "${MODE}" in
dev)
  PKGS="build-essential cmake ninja-build git pkg-config libssl-dev
        cuda-nvcc-${CUDA_PKG} cuda-cudart-dev-${CUDA_PKG} libcublas-dev-${CUDA_PKG}
        cuda-nvml-dev-${CUDA_PKG} libcudnn9-dev-cuda-${CUDA_MAJOR}"
  [ "${PLATFORM}" = "generic" ] && PKGS="${PKGS} libvulkan-dev glslc spirv-headers mesa-vulkan-drivers"
  # GCC 14 is needed for the armv9.2 SME CPU variant (also used for nvcc host
  # code). Not on Jetson: it builds one CPU variant, and nvcc 12.6 rejects GCC 14.
  [ "${PLATFORM}" = "generic" ] && [ "${VERSION_ID}" = "24.04" ] && PKGS="${PKGS} gcc-14 g++-14"
  ;;
runtime)
  # Only the CUDA libraries ggml-cuda links against (cudart, cublas, cublasLt),
  # plus cuDNN for ONNX Runtime's CUDA execution provider; libcuda.so itself
  # is injected from the host by the NVIDIA container runtime.
  PKGS="libgomp1 ${LIBSSL} cuda-cudart-${CUDA_PKG} libcublas-${CUDA_PKG}
        libcudnn9-cuda-${CUDA_MAJOR}"
  [ "${PLATFORM}" = "generic" ] && PKGS="${PKGS} libvulkan1 mesa-vulkan-drivers"
  ;;
*)
  echo "Unknown mode: ${MODE}" >&2; exit 1 ;;
esac

# shellcheck disable=SC2086
apt-get install -y --no-install-recommends ${PKGS}
if [ -x /usr/bin/gcc-14 ]; then
  update-alternatives --install /usr/bin/gcc gcc /usr/bin/gcc-14 100 \
    --slave /usr/bin/g++ g++ /usr/bin/g++-14
fi
apt-get clean
rm -rf /var/lib/apt/lists/*
