################################################################################
#
# jarvis-wake
#
################################################################################

JARVIS_WAKE_VERSION = br2-jarvis
JARVIS_WAKE_SITE = $(BR2_EXTERNAL_JARVIS_PATH)/package/jarvis-wake/src
JARVIS_WAKE_SITE_METHOD = local
JARVIS_WAKE_LICENSE = MIT (scoring library), Apache-2.0 (wake word)
JARVIS_WAKE_LICENSE_FILES = LICENSE LICENSE-APACHE-2.0 NOTICE

JARVIS_WAKE_DEPENDENCIES = jarvis-onnxruntime jarvis-wake-models

define JARVIS_WAKE_BUILD_CMDS
	$(TARGET_CC) $(TARGET_CFLAGS) -Wall -fPIC -shared -I$(STAGING_DIR)/usr/include/onnxruntime \
		-o $(@D)/libjarvis-wake.so $(@D)/jarvis_wake.c $(TARGET_LDFLAGS) -lonnxruntime -lm
endef

define JARVIS_WAKE_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0755 $(@D)/libjarvis-wake.so $(TARGET_DIR)/usr/lib/libjarvis-wake.so
	$(INSTALL) -d -m 0755 $(TARGET_DIR)/usr/share/jarvis/wake
	cp -r $(@D)/wake/. $(TARGET_DIR)/usr/share/jarvis/wake/
endef

$(eval $(generic-package))
