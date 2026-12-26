################################################################################
#
# jarvis-haas
#
################################################################################

JARVIS_HAAS_VERSION = br2-jarvis
JARVIS_HAAS_SITE = $(BR2_EXTERNAL_JARVIS_PATH)/package/jarvis-haas/src
JARVIS_HAAS_SITE_METHOD = local
JARVIS_HAAS_LICENSE = Apache-2.0 (server), MIT (cpp-httplib)
JARVIS_HAAS_LICENSE_FILES = LICENSE NOTICE
# jarvis-axllm for the AXERA MSP headers and StackFlow's httplib.h that it extracts (build time only)
JARVIS_HAAS_DEPENDENCIES = axera-npu-runtime jarvis-axllm

# The flags it was tested with; the decoder needs -O3 -ffast-math to be fast enough
define JARVIS_HAAS_BUILD_CMDS
	cp $(JARVIS_AXLLM_DIR)/projects/llm_framework/main_llm/src/runner/utils/httplib.h $(@D)/
	cd $(@D) && $(TARGET_CXX) $(TARGET_CXXFLAGS) -std=c++17 -O3 -ffast-math -fopenmp-simd -mcpu=cortex-a53 -pthread \
		-isystem $(JARVIS_AXLLM_DIR)/msp_include main.cpp \
		$(TARGET_LDFLAGS) -L$(STAGING_DIR)/opt/lib \
		-Wl,-rpath-link,$(STAGING_DIR)/opt/lib \
		-Wl,--disable-new-dtags,-rpath,/opt/lib \
		-lax_engine -lax_interpreter -lax_sys \
		-o jarvis-haas
endef

define JARVIS_HAAS_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0755 $(@D)/jarvis-haas $(TARGET_DIR)/usr/bin/jarvis-haas
endef

define JARVIS_HAAS_INSTALL_INIT_SYSTEMD
	$(INSTALL) -D -m 0644 $(JARVIS_HAAS_PKGDIR)/jarvis-haas.service \
		$(TARGET_DIR)/usr/lib/systemd/system/jarvis-haas.service
endef

$(eval $(generic-package))
