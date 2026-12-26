################################################################################
#
# jarvis-onnxruntime
#
################################################################################

JARVIS_ONNXRUNTIME_VERSION = 1.28.0
JARVIS_ONNXRUNTIME_SITE = https://github.com/microsoft/onnxruntime/releases/download/v$(JARVIS_ONNXRUNTIME_VERSION)
JARVIS_ONNXRUNTIME_SOURCE = onnxruntime-linux-aarch64-$(JARVIS_ONNXRUNTIME_VERSION).tgz
JARVIS_ONNXRUNTIME_LICENSE = MIT
JARVIS_ONNXRUNTIME_LICENSE_FILES = LICENSE ThirdPartyNotices.txt
JARVIS_ONNXRUNTIME_INSTALL_STAGING = YES

define JARVIS_ONNXRUNTIME_INSTALL_LIB
	$(INSTALL) -D -m 0755 $(@D)/lib/libonnxruntime.so.$(JARVIS_ONNXRUNTIME_VERSION) \
		$(1)/usr/lib/libonnxruntime.so.$(JARVIS_ONNXRUNTIME_VERSION)
	ln -sf libonnxruntime.so.$(JARVIS_ONNXRUNTIME_VERSION) $(1)/usr/lib/libonnxruntime.so.1
endef

define JARVIS_ONNXRUNTIME_INSTALL_STAGING_CMDS
	$(call JARVIS_ONNXRUNTIME_INSTALL_LIB,$(STAGING_DIR))
	ln -sf libonnxruntime.so.1 $(STAGING_DIR)/usr/lib/libonnxruntime.so
	mkdir -p $(STAGING_DIR)/usr/include/onnxruntime
	cp $(@D)/include/*.h $(STAGING_DIR)/usr/include/onnxruntime/
endef

define JARVIS_ONNXRUNTIME_INSTALL_TARGET_CMDS
	$(call JARVIS_ONNXRUNTIME_INSTALL_LIB,$(TARGET_DIR))
endef

$(eval $(generic-package))
