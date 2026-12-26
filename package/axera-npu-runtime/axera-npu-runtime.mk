################################################################################
#
# axera-npu-runtime
#
################################################################################

# NPU user-space libraries: AXERA-TECH/ax620e_bsp_sdk v2.0.0_P7 (BSD-3-Clause),
# msp/out/arm64_glibc/lib. Byte-identical to the ones in the M5Stack release opt.tar.gz.
AXERA_NPU_RUNTIME_VERSION = 2.0.0_P7
AXERA_NPU_RUNTIME_SITE = $(call github,AXERA-TECH,ax620e_bsp_sdk,v$(AXERA_NPU_RUNTIME_VERSION))
AXERA_NPU_RUNTIME_SOURCE = ax620e_bsp_sdk-$(AXERA_NPU_RUNTIME_VERSION).tar.gz
AXERA_NPU_RUNTIME_LICENSE = BSD-3-Clause (NPU libraries)
AXERA_NPU_RUNTIME_LICENSE_FILES = LICENSE
AXERA_NPU_RUNTIME_DEPENDENCIES = linux
# staging: the libraries only, so that packages can link against them (-L$(STAGING_DIR)/opt/lib)
AXERA_NPU_RUNTIME_INSTALL_STAGING = YES

AXERA_NPU_RUNTIME_LIBS = libax_engine libax_interpreter libax_sys
# Kernel modules (M5Stack release soc.tar.gz): only with BR2_PACKAGE_AXERA_NPU_RUNTIME_KMODS.
# They declare MODULE_LICENSE("GPL") but no source is published, so such an image must not be
# passed on. Without them, install them after flashing with tools/push-axera-ko.sh.
ifeq ($(BR2_PACKAGE_AXERA_NPU_RUNTIME_KMODS),y)
AXERA_NPU_RUNTIME_EXTRA_DOWNLOADS = \
	https://github.com/m5stack/LLM_buildroot-external-m5stack/releases/download/v0.0.0/soc.tar.gz
AXERA_NPU_RUNTIME_KOS = ax_sys ax_cmm ax_pool ax_base ax_npu
AXERA_NPU_RUNTIME_LICENSE = BSD-3-Clause (NPU libraries), PROPRIETARY (kernel modules: binary only, declare GPL, no source)
AXERA_NPU_RUNTIME_REDISTRIBUTE = NO
endif

# Take only the files we need from the archives.
define AXERA_NPU_RUNTIME_EXTRACT_CMDS
	mkdir -p $(@D)/opt/lib $(@D)/soc
	$(TAR) xzf $(AXERA_NPU_RUNTIME_DL_DIR)/$(AXERA_NPU_RUNTIME_SOURCE) -C $(@D) --strip-components=1 \
		ax620e_bsp_sdk-$(AXERA_NPU_RUNTIME_VERSION)/LICENSE
	$(TAR) xzf $(AXERA_NPU_RUNTIME_DL_DIR)/$(AXERA_NPU_RUNTIME_SOURCE) -C $(@D)/opt/lib --strip-components=5 \
		$(foreach l,$(AXERA_NPU_RUNTIME_LIBS),ax620e_bsp_sdk-$(AXERA_NPU_RUNTIME_VERSION)/msp/out/arm64_glibc/lib/$(l).so)
	$(foreach l,$(AXERA_NPU_RUNTIME_LIBS),mv $(@D)/opt/lib/$(l).so $(@D)/opt/lib/$(l).so.0.0.0
	)
	$(if $(AXERA_NPU_RUNTIME_KOS),$(TAR) xzf $(AXERA_NPU_RUNTIME_DL_DIR)/soc.tar.gz -C $(@D)/soc \
		$(foreach k,$(AXERA_NPU_RUNTIME_KOS),./ko/$(k).ko))
endef

define AXERA_NPU_RUNTIME_INSTALL_STAGING_CMDS
	mkdir -p $(STAGING_DIR)/opt/lib
	$(foreach l,$(AXERA_NPU_RUNTIME_LIBS),
		$(INSTALL) -m 0755 $(@D)/opt/lib/$(l).so.0.0.0 $(STAGING_DIR)/opt/lib/
		ln -sf $(l).so.0.0.0 $(STAGING_DIR)/opt/lib/$(l).so
	)
endef

define AXERA_NPU_RUNTIME_INSTALL_TARGET_CMDS
	mkdir -p $(TARGET_DIR)/opt/lib $(TARGET_DIR)/usr/lib/axera/ko
	$(foreach l,$(AXERA_NPU_RUNTIME_LIBS),
		$(INSTALL) -m 0755 $(@D)/opt/lib/$(l).so.0.0.0 $(TARGET_DIR)/opt/lib/
		ln -sf $(l).so.0.0.0 $(TARGET_DIR)/opt/lib/$(l).so
	)
	$(foreach k,$(AXERA_NPU_RUNTIME_KOS),
		$(INSTALL) -m 0644 $(@D)/soc/ko/$(k).ko $(TARGET_DIR)/usr/lib/axera/ko/
	)
	$(INSTALL) -D -m 0644 $(AXERA_NPU_RUNTIME_PKGDIR)/files/axera-ko.sha256 \
		$(TARGET_DIR)/usr/share/jarvis/axera-ko.sha256
	$(INSTALL) -D -m 0755 $(AXERA_NPU_RUNTIME_PKGDIR)/files/axera-npu-init \
		$(TARGET_DIR)/usr/sbin/axera-npu-init
	$(INSTALL) -D -m 0644 $(AXERA_NPU_RUNTIME_PKGDIR)/files/axera-npu.conf \
		$(TARGET_DIR)/etc/default/axera-npu
endef

define AXERA_NPU_RUNTIME_INSTALL_INIT_SYSTEMD
	$(INSTALL) -D -m 0644 $(AXERA_NPU_RUNTIME_PKGDIR)/files/axera-npu.service \
		$(TARGET_DIR)/usr/lib/systemd/system/axera-npu.service
endef

$(eval $(generic-package))
