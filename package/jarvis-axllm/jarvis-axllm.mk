################################################################################
#
# jarvis-axllm
#
################################################################################

# LLM runner: m5stack/StackFlow projects/llm_framework/main_llm/src/runner (MIT)
JARVIS_AXLLM_VERSION = 6d71fc70f7c2ff2587c73ded06407d01c4cd20f1
JARVIS_AXLLM_SITE = $(call github,m5stack,StackFlow,$(JARVIS_AXLLM_VERSION))
JARVIS_AXLLM_LICENSE = MIT
JARVIS_AXLLM_LICENSE_FILES = LICENSE
JARVIS_AXLLM_DEPENDENCIES = axera-npu-runtime

# AXERA MSP headers (AX620E BSP V2.0.0_P7). Build time only, nothing is installed.
JARVIS_AXLLM_BSP_VERSION = 2.0.0_P7
JARVIS_AXLLM_BSP_SOURCE = ax620e_bsp_sdk-$(JARVIS_AXLLM_BSP_VERSION).tar.gz
JARVIS_AXLLM_EXTRA_DOWNLOADS = \
	$(call github,AXERA-TECH,ax620e_bsp_sdk,v$(JARVIS_AXLLM_BSP_VERSION))/$(JARVIS_AXLLM_BSP_SOURCE)

JARVIS_AXLLM_RUNNER = $(@D)/projects/llm_framework/main_llm/src/runner

define JARVIS_AXLLM_EXTRACT_MSP_HEADERS
	mkdir -p $(@D)/msp_include
	$(TAR) xzf $(JARVIS_AXLLM_DL_DIR)/$(JARVIS_AXLLM_BSP_SOURCE) -C $(@D)/msp_include \
		--strip-components=5 --wildcards '*/msp/out/arm64_glibc/include/*.h'
	cp -a $(JARVIS_AXLLM_PKGDIR)/src $(@D)/jarvis-src
endef
JARVIS_AXLLM_POST_EXTRACT_HOOKS += JARVIS_AXLLM_EXTRACT_MSP_HEADERS

define JARVIS_AXLLM_BUILD_CMDS
	cd $(@D) && $(TARGET_CXX) $(TARGET_CXXFLAGS) -O2 -std=c++17 -pthread \
		-I $(JARVIS_AXLLM_RUNNER) -I $(JARVIS_AXLLM_RUNNER)/utils -I $(@D)/msp_include \
		jarvis-src/main.cpp jarvis-src/tokenizer_ids.cpp \
		$(JARVIS_AXLLM_RUNNER)/ax_model_runner/ax_model_runner_ax650.cpp \
		$(JARVIS_AXLLM_RUNNER)/ax_model_runner/legacy/ax_model_runner_ax650.cpp \
		$(JARVIS_AXLLM_RUNNER)/utils/memory_utils.cpp \
		$(JARVIS_AXLLM_RUNNER)/utils/cqdm.cpp \
		$(TARGET_LDFLAGS) -L$(STAGING_DIR)/opt/lib \
		-Wl,-rpath-link,$(STAGING_DIR)/opt/lib \
		-Wl,--disable-new-dtags,-rpath,/opt/lib \
		-lax_engine -lax_interpreter -lax_sys \
		-o $(@D)/axllm-p128
endef

define JARVIS_AXLLM_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0755 $(@D)/axllm-p128 $(TARGET_DIR)/usr/bin/axllm-p128
endef

define JARVIS_AXLLM_INSTALL_INIT_SYSTEMD
	$(INSTALL) -D -m 0644 $(JARVIS_AXLLM_PKGDIR)/axllm-p128.service \
		$(TARGET_DIR)/usr/lib/systemd/system/axllm-p128.service
endef

$(eval $(generic-package))
