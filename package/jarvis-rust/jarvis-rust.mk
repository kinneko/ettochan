################################################################################
#
# jarvis-rust
#
################################################################################

# Rust for jarvis-chibi (edition 2024 needs 1.85 or later; Buildroot 2023.02 has 1.67). The version is
# chibi-runtime's rust-toolchain.toml. Kept apart in $(HOST_DIR)/opt/jarvis-rust. x86_64 build hosts only.
JARVIS_RUST_VERSION = 1.95.0
JARVIS_RUST_SITE = https://static.rust-lang.org/dist
JARVIS_RUST_SOURCE = rustc-$(JARVIS_RUST_VERSION)-x86_64-unknown-linux-gnu.tar.xz
JARVIS_RUST_LICENSE = Apache-2.0 or MIT
JARVIS_RUST_LICENSE_FILES = LICENSE-APACHE LICENSE-MIT
HOST_JARVIS_RUST_EXTRAS = \
	cargo-$(JARVIS_RUST_VERSION)-x86_64-unknown-linux-gnu.tar.xz \
	rust-std-$(JARVIS_RUST_VERSION)-x86_64-unknown-linux-gnu.tar.xz \
	rust-std-$(JARVIS_RUST_VERSION)-aarch64-unknown-linux-gnu.tar.xz
HOST_JARVIS_RUST_EXTRA_DOWNLOADS = $(HOST_JARVIS_RUST_EXTRAS)

JARVIS_RUST_DIR_HOST = $(HOST_DIR)/opt/jarvis-rust

define HOST_JARVIS_RUST_EXTRACT_EXTRAS
	$(foreach f,$(HOST_JARVIS_RUST_EXTRAS),
		mkdir -p $(@D)/extra/$(f)
		$(TAR) -xJf $(HOST_JARVIS_RUST_DL_DIR)/$(f) -C $(@D)/extra/$(f) --strip-components=1
	)
endef
HOST_JARVIS_RUST_POST_EXTRACT_HOOKS += HOST_JARVIS_RUST_EXTRACT_EXTRAS

define HOST_JARVIS_RUST_INSTALL_CMDS
	$(foreach d,$(@D) $(addprefix $(@D)/extra/,$(HOST_JARVIS_RUST_EXTRAS)),
		cd $(d) && ./install.sh --prefix=$(JARVIS_RUST_DIR_HOST) --disable-ldconfig
	)
endef

$(eval $(host-generic-package))
