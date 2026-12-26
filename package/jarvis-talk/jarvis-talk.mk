################################################################################
#
# jarvis-talk
#
################################################################################

JARVIS_TALK_VERSION = br2-jarvis
JARVIS_TALK_SITE = $(BR2_EXTERNAL_JARVIS_PATH)/package/jarvis-talk/src
JARVIS_TALK_SITE_METHOD = local
JARVIS_TALK_LICENSE = MIT
JARVIS_TALK_LICENSE_FILES = LICENSE

define JARVIS_TALK_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0755 $(@D)/jarvis-talk $(TARGET_DIR)/usr/bin/jarvis-talk
	$(INSTALL) -D -m 0644 $(JARVIS_TALK_PKGDIR)/jarvis-talk.default $(TARGET_DIR)/etc/default/jarvis-talk
endef

define JARVIS_TALK_INSTALL_INIT_SYSTEMD
	$(INSTALL) -D -m 0644 $(JARVIS_TALK_PKGDIR)/jarvis-talk.service \
		$(TARGET_DIR)/usr/lib/systemd/system/jarvis-talk.service
endef

$(eval $(generic-package))
