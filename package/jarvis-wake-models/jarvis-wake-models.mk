################################################################################
#
# jarvis-wake-models
#
################################################################################

JARVIS_WAKE_MODELS_VERSION = 343b26ea8881b5a01447a1659555941b25220d22
JARVIS_WAKE_MODELS_SITE = https://huggingface.co/TigreGotico/wakehubert-tiny/resolve/$(JARVIS_WAKE_MODELS_VERSION)
JARVIS_WAKE_MODELS_SOURCE = wakehubert.onnx
# The model card declares the licence; its text is in the licence files of jarvis-wake.
JARVIS_WAKE_MODELS_LICENSE = Apache-2.0

define JARVIS_WAKE_MODELS_EXTRACT_CMDS
	cp $(JARVIS_WAKE_MODELS_DL_DIR)/$(JARVIS_WAKE_MODELS_SOURCE) $(@D)/
endef

# The name is the "featurizer" of the manifest.json of the wake words.
define JARVIS_WAKE_MODELS_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0644 $(@D)/$(JARVIS_WAKE_MODELS_SOURCE) \
		$(TARGET_DIR)/usr/share/jarvis/wake/featurizers/wakehubert-tiny-343b26e.onnx
endef

$(eval $(generic-package))
