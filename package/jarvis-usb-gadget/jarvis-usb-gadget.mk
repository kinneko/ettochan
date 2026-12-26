################################################################################
#
# jarvis-usb-gadget
#
################################################################################

JARVIS_USB_GADGET_VERSION = br2-jarvis
JARVIS_USB_GADGET_SITE = $(BR2_EXTERNAL_JARVIS_PATH)/package/jarvis-usb-gadget/src
JARVIS_USB_GADGET_SITE_METHOD = local
JARVIS_USB_GADGET_LICENSE = MIT
JARVIS_USB_GADGET_LICENSE_FILES = LICENSE

define JARVIS_USB_GADGET_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0755 $(@D)/jarvis-usb-gadget $(TARGET_DIR)/usr/sbin/jarvis-usb-gadget
	$(INSTALL) -D -m 0644 $(@D)/jarvis-usb-gadget.default $(TARGET_DIR)/etc/default/jarvis-usb-gadget
	$(INSTALL) -D -m 0644 $(@D)/72-jarvis-usb-gadget.rules $(TARGET_DIR)/usr/lib/udev/rules.d/72-jarvis-usb-gadget.rules
	$(INSTALL) -D -m 0644 $(@D)/61-usb0-gadget.network $(TARGET_DIR)/usr/lib/systemd/network/61-usb0-gadget.network
endef

define JARVIS_USB_GADGET_INSTALL_INIT_SYSTEMD
	$(INSTALL) -D -m 0644 $(@D)/jarvis-usb-gadget.service \
		$(TARGET_DIR)/usr/lib/systemd/system/jarvis-usb-gadget.service
endef

# login prompt on the CDC ACM serial port
define JARVIS_USB_GADGET_SERIAL_GETTY
	mkdir -p $(TARGET_DIR)/etc/systemd/system/getty.target.wants
	ln -sf /usr/lib/systemd/system/serial-getty@.service \
		$(TARGET_DIR)/etc/systemd/system/getty.target.wants/serial-getty@ttyGS0.service
endef
JARVIS_USB_GADGET_TARGET_FINALIZE_HOOKS += JARVIS_USB_GADGET_SERIAL_GETTY

$(eval $(generic-package))
