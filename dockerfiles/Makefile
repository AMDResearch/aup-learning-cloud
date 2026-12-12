# Copyright (C) 2025 Advanced Micro Devices, Inc. All rights reserved.

SHELL := /bin/bash


# Export to K3s image dir: off by default. Set SAVE_IMAGES=1 and K3S_IMAGES_DIR to enable.
SAVE_IMAGES ?=
K3S_IMAGES_DIR ?= /var/lib/rancher/k3s/agent/images

# Mirror configuration (optional)
# MIRROR_PREFIX: Registry mirror prefix (e.g., mirror.example.com)
#   Transforms: quay.io/image -> mirror.example.com/quay.io/image
# MIRROR_PIP: PyPI mirror URL
# MIRROR_NPM: npm registry URL
MIRROR_PREFIX ?=
MIRROR_PIP ?=
MIRROR_NPM ?=

# GPU target architecture (short AMD apt-repo name; e.g. gfx110x, gfx1150,
# gfx1151, gfx1152, gfx120x). Dockerfile.rocm maps this to the corresponding pip
# wheel path (gfx110X-all / gfx120X-all for the RDNA 3 / RDNA 4 buckets).
GPU_TARGET ?= gfx1151

ROCM_SDK_TARGET ?= $(GPU_TARGET)

# GPU base image used by course Dockerfiles (override to track a specific version)
GPU_BASE_IMAGE ?= ghcr.io/amdresearch/auplc-base:latest
CODE_GPU_BASE_IMAGE ?= ghcr.io/amdresearch/auplc-base:latest-$(GPU_TARGET)

# Build args for docker build (constructed from mirror settings)
BUILD_ARGS :=
ifneq ($(MIRROR_PREFIX),)
  BUILD_ARGS += --build-arg NODE_IMAGE=$(MIRROR_PREFIX)/docker.io/library/node:20-alpine
  BUILD_ARGS += --build-arg HUB_IMAGE=$(MIRROR_PREFIX)/quay.io/jupyterhub/k8s-hub:4.5.0
endif
ifneq ($(MIRROR_PIP),)
  BUILD_ARGS += --build-arg PIP_INDEX_URL=$(MIRROR_PIP)
endif
ifneq ($(MIRROR_NPM),)
  BUILD_ARGS += --build-arg NPM_REGISTRY=$(MIRROR_NPM)
endif

.PHONY: all base base-cpu base-rocm base-gfx1151 hub code code-cpu code-gpu courses cv dl llm physim hip-tutorial verify-resource-contracts

# Build all images
all: base hub code courses

verify-resource-contracts:
	python3 ../scripts/verify-resource-contracts.py

# --- Base Images ---
base: base-cpu base-rocm

base-cpu:
	@echo "-------------------------------------------"; \
	 	echo "Building Base Image (cpu)..."; \
		echo "-------------------------------------------";

	docker build $(BUILD_ARGS) \
		$(if $(MIRROR_PREFIX),--build-arg BASE_IMAGE=$(MIRROR_PREFIX)/quay.io/jupyter/base-notebook:python-3.12,) \
		-t ghcr.io/amdresearch/auplc-default:latest --file Base/Dockerfile.cpu ..
	$(MAKE) save-image IMAGE=ghcr.io/amdresearch/auplc-default:latest

base-rocm:
	@echo "-------------------------------------------"; \
	 	echo "Building Base Image (rocm, GPU_TARGET=$(GPU_TARGET))..."; \
		echo "-------------------------------------------";

	docker build $(BUILD_ARGS) \
		--build-arg GPU_TARGET=$(GPU_TARGET) \
		--build-arg ROCM_SDK_TARGET=$(ROCM_SDK_TARGET) \
		$(if $(MIRROR_PREFIX),--build-arg BASE_IMAGE=$(MIRROR_PREFIX)/docker.io/library/ubuntu:24.04,) \
		-t ghcr.io/amdresearch/auplc-base:latest --file Base/Dockerfile.rocm ..
	docker tag ghcr.io/amdresearch/auplc-base:latest ghcr.io/amdresearch/auplc-base:latest-$(GPU_TARGET)

# Deprecated alias — use base-rocm instead
base-gfx1151: base-rocm

# --- Hub Image ---
hub:
	@echo "-------------------------------------------"; \
	 	echo "Building Hub Image..."; \
		echo "-------------------------------------------";

	cd Hub && NODE_IMAGE="$(if $(MIRROR_PREFIX),$(MIRROR_PREFIX)/docker.io/library/node:20-alpine,)" \
		HUB_IMAGE="$(if $(MIRROR_PREFIX),$(MIRROR_PREFIX)/quay.io/jupyterhub/k8s-hub:4.5.0,)" \
		PIP_INDEX_URL="$(MIRROR_PIP)" \
		NPM_REGISTRY="$(MIRROR_NPM)" \
		bash ./build.sh
	$(MAKE) save-image IMAGE=ghcr.io/amdresearch/auplc-hub:latest

# --- Code Images ---
code: code-cpu code-gpu

code-cpu:
	@echo "-------------------------------------------"; \
		echo "Building Code CPU Image..."; \
		echo "-------------------------------------------";

	cd Code && IMAGE_FLAVOR=cpu \
		BASE_IMAGE=ghcr.io/amdresearch/auplc-default:latest \
		NODE_IMAGE="$(if $(MIRROR_PREFIX),$(MIRROR_PREFIX)/docker.io/library/node:22-bookworm-slim,)" \
		NPM_REGISTRY="$(MIRROR_NPM)" \
		bash ./build.sh
	$(MAKE) save-image IMAGE=ghcr.io/amdresearch/auplc-code-cpu:latest

code-gpu:
	@echo "-------------------------------------------"; \
		echo "Building Code GPU Image (GPU_TARGET=$(GPU_TARGET))..."; \
		echo "-------------------------------------------";

	cd Code && IMAGE_FLAVOR=gpu \
		BASE_IMAGE=$(CODE_GPU_BASE_IMAGE) \
		NODE_IMAGE="$(if $(MIRROR_PREFIX),$(MIRROR_PREFIX)/docker.io/library/node:22-bookworm-slim,)" \
		NPM_REGISTRY="$(MIRROR_NPM)" \
		bash ./build.sh
	docker tag ghcr.io/amdresearch/auplc-code-gpu:latest ghcr.io/amdresearch/auplc-code-gpu:latest-$(GPU_TARGET)
	$(MAKE) save-image IMAGE=ghcr.io/amdresearch/auplc-code-gpu:latest

# --- Course Images ---
# Course images build from the aup-teaching-labs submodule, with the same
# contexts as the build-courses job in .github/workflows/docker-build.yml
# (listed in the submodule's .github/build-config.json).
TEACHING_LABS := ../projects/aup-teaching-labs

courses: cv dl llm physim

# $(1) display name, $(2) image name, $(3) context under $(TEACHING_LABS)
define build-course
	@echo "-------------------------------------------"; \
		echo "Building $(1) Course Image..."; \
		echo "-------------------------------------------";

	@if [ ! -f "$(TEACHING_LABS)/$(3)/Dockerfile" ]; then \
		echo "$(TEACHING_LABS)/$(3)/Dockerfile not found; run: git submodule update --init projects/aup-teaching-labs" >&2; \
		exit 1; \
	fi
	docker build --build-arg BASE_IMAGE=$(GPU_BASE_IMAGE) --build-arg COURSE_NAME=$(notdir $(3)) \
		-t ghcr.io/amdresearch/$(2):latest $(TEACHING_LABS)/$(3)
	docker tag ghcr.io/amdresearch/$(2):latest ghcr.io/amdresearch/$(2):latest-$(GPU_TARGET)
	$(MAKE) save-image IMAGE=ghcr.io/amdresearch/$(2):latest
endef

cv:
	$(call build-course,CV,auplc-cv,projects/CV)

dl:
	$(call build-course,DL,auplc-dl,projects/DL)

llm:
	$(call build-course,LLM,auplc-llm,projects/LLM)

physim:
	$(call build-course,PhySim,auplc-physim,projects/Physical-AI/Physical-Simulation/Genesis-Simulation)

hip-tutorial:
	@echo "-------------------------------------------"; \
		echo "Building HIP Tutorial Image..."; \
		echo "-------------------------------------------";

	cd Courses/HIP-Tutorial && BASE_IMAGE=$(GPU_BASE_IMAGE) bash ./build.sh
	$(MAKE) save-image IMAGE=ghcr.io/amdresearch/auplc-hip-tutorial:latest

# --- Export Images ---
save-image:
	@if [ -n "$(SAVE_IMAGES)" ] && [ -n "$(K3S_IMAGES_DIR)" ]; then \
		echo "Exporting $(IMAGE) to $(K3S_IMAGES_DIR)..."; \
		filename=$$(basename $(IMAGE)); \
		filename=$$(echo $$filename | sed 's/:/-/g').tar; \
		out_path="$(K3S_IMAGES_DIR)/$$filename"; \
		echo "-------------------------------------------"; \
		echo "Export: $(IMAGE)"; \
		echo "Save to : $$out_path"; \
		sudo rm -f $$out_path; \
		sudo docker save "$(IMAGE)" -o "$$out_path" && echo "✅ Success" || (echo "❌ ERROR"; exit 1); \
		echo "-------------------------------------------"; \
	else \
		echo "Skipping export for $(IMAGE) (set SAVE_IMAGES=1 and K3S_IMAGES_DIR to enable)."; \
	fi
