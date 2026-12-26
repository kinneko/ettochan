################################################################################
#
# jarvis-llm-api
#
################################################################################

JARVIS_LLM_API_VERSION = br2-jarvis
JARVIS_LLM_API_SITE = $(BR2_EXTERNAL_JARVIS_PATH)/package/jarvis-llm-api/src
JARVIS_LLM_API_SITE_METHOD = local
JARVIS_LLM_API_LICENSE = MIT
JARVIS_LLM_API_LICENSE_FILES = LICENSE

define JARVIS_LLM_API_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0644 $(@D)/openai_server.py $(TARGET_DIR)/opt/jarvis/llm-api/openai_server.py
	$(INSTALL) -D -m 0644 $(@D)/qwen_tokenizer.py $(TARGET_DIR)/opt/jarvis/llm-api/qwen_tokenizer.py
endef

define JARVIS_LLM_API_INSTALL_INIT_SYSTEMD
	$(INSTALL) -D -m 0644 $(JARVIS_LLM_API_PKGDIR)/tinyswallow-api.service \
		$(TARGET_DIR)/usr/lib/systemd/system/tinyswallow-api.service
endef

$(eval $(generic-package))
