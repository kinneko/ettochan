################################################################################
#
# jarvis-tether
#
################################################################################

JARVIS_TETHER_VERSION = br2-jarvis
JARVIS_TETHER_SITE = $(BR2_EXTERNAL_JARVIS_PATH)/package/jarvis-tether/src
JARVIS_TETHER_SITE_METHOD = local
JARVIS_TETHER_LICENSE = MIT
JARVIS_TETHER_LICENSE_FILES = LICENSE

define JARVIS_TETHER_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0755 $(@D)/thinklet-tether.sh $(TARGET_DIR)/usr/sbin/thinklet-tether.sh
	$(INSTALL) -D -m 0755 $(@D)/thinklet-tether-watch.sh $(TARGET_DIR)/usr/sbin/thinklet-tether-watch.sh
	$(INSTALL) -D -m 0644 $(@D)/70-rndis-name.rules $(TARGET_DIR)/usr/lib/udev/rules.d/70-rndis-name.rules
	$(INSTALL) -D -m 0644 $(@D)/71-thinklet-tether.rules $(TARGET_DIR)/usr/lib/udev/rules.d/71-thinklet-tether.rules
	$(INSTALL) -D -m 0644 $(@D)/60-rndis0.network $(TARGET_DIR)/usr/lib/systemd/network/60-rndis0.network
endef

define JARVIS_TETHER_INSTALL_INIT_SYSTEMD
	$(foreach u,thinklet-tether.service thinklet-tether-watch.service thinklet-tether-watch.timer,
		$(INSTALL) -D -m 0644 $(@D)/$(u) $(TARGET_DIR)/usr/lib/systemd/system/$(u)
	)
endef

$(eval $(generic-package))
