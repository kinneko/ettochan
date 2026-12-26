################################################################################
#
# jarvis-models
#
################################################################################

JARVIS_MODELS_VERSION = br2-jarvis
JARVIS_MODELS_SITE = $(BR2_EXTERNAL_JARVIS_PATH)/package/jarvis-models/src
JARVIS_MODELS_SITE_METHOD = local
JARVIS_MODELS_LICENSE = MIT
JARVIS_MODELS_LICENSE_FILES = LICENSE

define JARVIS_MODELS_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0755 $(@D)/jarvis-models $(TARGET_DIR)/usr/bin/jarvis-models
	$(INSTALL) -D -m 0644 $(@D)/models.sha256 $(TARGET_DIR)/usr/share/jarvis/models.sha256
	mkdir -p $(TARGET_DIR)/opt/jarvis/models
endef

$(eval $(generic-package))
