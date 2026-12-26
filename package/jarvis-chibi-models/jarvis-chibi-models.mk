################################################################################
#
# jarvis-chibi-models
#
################################################################################

# The revisions chibi-runtime 0.6.0 and chibi-runtime-lexibit 0.1.1 pin
JARVIS_CHIBI_MODELS_VERSION = 0.6.0
JARVIS_CHIBI_MODELS_HF = https://huggingface.co/simulacra-inc
JARVIS_CHIBI_MODELS_LEXIBIT = https://huggingface.co/sizumita/lexibit-yomi/resolve/914dcb443df73823dca5252a6bb9c82f0a2f37f8
JARVIS_CHIBI_MODELS_YOMI = $(JARVIS_CHIBI_MODELS_HF)/chibi-yomi/resolve/d76d99c3c193db5bdd3086cb1723e80fb70749fd
JARVIS_CHIBI_MODELS_SITE = $(JARVIS_CHIBI_MODELS_HF)/chibi-tts/resolve/f1d97065f3bd87586e2af41aef24e9acc8569c95/chibi-runtime
JARVIS_CHIBI_MODELS_SOURCE = chibi-tts-int8.gguf
JARVIS_CHIBI_MODELS_EXTRA_DOWNLOADS = \
	$(JARVIS_CHIBI_MODELS_YOMI)/chibi-runtime/chibi-yomi-int8.gguf \
	$(JARVIS_CHIBI_MODELS_YOMI)/words.tsv \
	$(JARVIS_CHIBI_MODELS_LEXIBIT)/dictionary.lyx \
	$(JARVIS_CHIBI_MODELS_LEXIBIT)/lexibit-runtime/lexibit-yomi-standard.lbq \
	$(JARVIS_CHIBI_MODELS_LEXIBIT)/NOTICE.txt
JARVIS_CHIBI_MODELS_LICENSE = Apache-2.0 (chibi models), CC-BY-SA-4.0 (LexiBit-Yomi dictionary and model)
JARVIS_CHIBI_MODELS_LICENSE_FILES = NOTICE.txt

JARVIS_CHIBI_MODELS_FILES = $(JARVIS_CHIBI_MODELS_SOURCE) $(notdir $(JARVIS_CHIBI_MODELS_EXTRA_DOWNLOADS))

define JARVIS_CHIBI_MODELS_EXTRACT_CMDS
	cp $(addprefix $(JARVIS_CHIBI_MODELS_DL_DIR)/,$(JARVIS_CHIBI_MODELS_FILES)) $(@D)/
endef

define JARVIS_CHIBI_MODELS_INSTALL_TARGET_CMDS
	$(foreach f,$(JARVIS_CHIBI_MODELS_FILES),
		$(INSTALL) -D -m 0644 $(@D)/$(f) $(TARGET_DIR)/opt/jarvis/chibi/$(if $(filter NOTICE.txt,$(f)),lexibit-yomi-)$(f)
	)
endef

$(eval $(generic-package))
