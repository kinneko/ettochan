################################################################################
#
# linux: make the buildroot kernel configuration actually reach the build
#
################################################################################
#
# The M5Stack kernel tarball (dianjixz/module_LLM_linux) is a wrapper: its
# makefile forwards every target to `make -C build/linux-4.19.125`, which
# builds with its own build/linux-4.19.125/.config. Buildroot merges
# BR2_LINUX_KERNEL_CONFIG_FRAGMENT_FILES (and its own systemd fixups) into the
# outer $(LINUX_DIR)/.config only, so none of them reached the kernel.
# Before building, copy the outer .config into the inner tree and let the
# inner kconfig resolve it (olddefconfig). Done only when the outer .config
# changed since the last sync.

JARVIS_LINUX_INNER_DIR = $(LINUX_DIR)/build/linux-4.19.125

define JARVIS_LINUX_SYNC_INNER_CONFIG
	if ! cmp -s $(LINUX_DIR)/.config $(LINUX_DIR)/.config.jarvis-synced; then \
		echo ">>> br2-jarvis: syncing kernel .config into $(JARVIS_LINUX_INNER_DIR)"; \
		cp $(LINUX_DIR)/.config $(JARVIS_LINUX_INNER_DIR)/.config && \
		$(LINUX_MAKE_ENV) $(MAKE) $(LINUX_MAKE_FLAGS) -C $(JARVIS_LINUX_INNER_DIR) olddefconfig && \
		cp $(LINUX_DIR)/.config $(LINUX_DIR)/.config.jarvis-synced || exit 1; \
	fi
endef
LINUX_PRE_BUILD_HOOKS += JARVIS_LINUX_SYNC_INNER_CONFIG

# Patches for the inner kernel tree (linux/patches/*.patch, -p1 relative to
# build/linux-4.19.125). Buildroot's own patch step runs before the wrapper
# has extracted that tree, so apply them here, once per extracted tree.
JARVIS_LINUX_PATCHES = $(sort $(wildcard $(BR2_EXTERNAL_JARVIS_PATH)/linux/patches/*.patch))

define JARVIS_LINUX_APPLY_INNER_PATCHES
	for p in $(JARVIS_LINUX_PATCHES); do \
		stamp=$(JARVIS_LINUX_INNER_DIR)/.jarvis-applied-$$(basename $$p); \
		[ -f $$stamp ] && continue; \
		echo ">>> br2-jarvis: applying $$(basename $$p) to the inner kernel tree"; \
		patch -p1 -N -d $(JARVIS_LINUX_INNER_DIR) < $$p && touch $$stamp || exit 1; \
	done
endef
LINUX_PRE_BUILD_HOOKS += JARVIS_LINUX_APPLY_INNER_PATCHES
