################################################################################
#
# jarvis-chibi
#
################################################################################

# chibi-runtime 0.6.0 (its main of 2026-12-24); 0002 adds NEON and rayon to crates/core
JARVIS_CHIBI_VERSION = 5108208f8384fe90f5bcc4cec58a6d9a9b08fb5d
JARVIS_CHIBI_SITE = $(call github,simulacra-inc,chibi-runtime,$(JARVIS_CHIBI_VERSION))
# LexiBit-Yomi v0.1.1, what reads the text for chibi-tts; 0003 adds NEON
JARVIS_CHIBI_LEXIBIT_VERSION = dec1eee153dd7f4d9178674b88a3db9667156a59
JARVIS_CHIBI_LEXIBIT_SOURCE = lexibit-yomi-$(JARVIS_CHIBI_LEXIBIT_VERSION).tar.gz
JARVIS_CHIBI_LICENSE = Apache-2.0 (chibi-runtime, LexiBit-Yomi, server), MIT or Apache-2.0 (Rust standard library and crates), Unicode-3.0 (Unicode tables)
JARVIS_CHIBI_DEPENDENCIES = host-jarvis-rust

# The crates of src/Cargo.lock (all of them, though some are for build machines or other targets only: cargo wants
# every locked crate in a vendored source). Fetched as Buildroot downloads, so that the build itself is offline.
JARVIS_CHIBI_CRATES = \
	block-buffer@0.12.3 \
	cfg-if@1.0.5 \
	const-oid@0.10.3 \
	cpufeatures@0.3.2 \
	crc32fast@1.5.6 \
	crossbeam-deque@0.8.8 \
	crossbeam-epoch@0.9.21 \
	crossbeam-utils@0.8.23 \
	crypto-common@0.2.2 \
	digest@0.11.3 \
	either@1.19.0 \
	hybrid-array@0.4.16 \
	itoa@1.0.19 \
	libc@0.2.192 \
	lzma-rust2@0.26.1 \
	memchr@2.8.4 \
	proc-macro2@1.0.107 \
	quote@1.0.47 \
	rayon@1.12.0 \
	rayon-core@1.13.0 \
	serde@1.0.230 \
	serde_core@1.0.230 \
	serde_derive@1.0.230 \
	serde_json@1.0.157 \
	sha2@0.11.3 \
	syn@3.0.10 \
	tinyvec@1.13.3 \
	typenum@1.20.1 \
	unicode-ident@1.0.27 \
	unicode-normalization@0.1.26 \
	zmij@1.0.23
JARVIS_CHIBI_EXTRA_DOWNLOADS = \
	$(call github,sizumita,lexibit-yomi,$(JARVIS_CHIBI_LEXIBIT_VERSION))/$(JARVIS_CHIBI_LEXIBIT_SOURCE) \
	$(foreach c,$(JARVIS_CHIBI_CRATES),\
	https://static.crates.io/crates/$(firstword $(subst @, ,$(c)))/$(subst @,-,$(c)).crate)

# Licences of what is linked in
JARVIS_CHIBI_LICENSE_FILES = LICENSE jarvis-chibi/NOTICE \
	lexibit-yomi/LICENSE \
	vendor/cfg-if-1.0.5/LICENSE-MIT \
	vendor/crc32fast-1.5.6/LICENSE-MIT \
	vendor/lzma-rust2-0.26.1/LICENSE \
	vendor/sha2-0.11.3/LICENSE-MIT \
	vendor/digest-0.11.3/LICENSE-MIT \
	vendor/block-buffer-0.12.3/LICENSE-MIT \
	vendor/crypto-common-0.2.2/LICENSE-MIT \
	vendor/hybrid-array-0.4.16/LICENSE-MIT \
	vendor/typenum-1.20.1/LICENSE-MIT \
	vendor/const-oid-0.10.3/LICENSE-MIT \
	vendor/cpufeatures-0.3.2/LICENSE-MIT \
	vendor/libc-0.2.192/LICENSE-MIT \
	vendor/crossbeam-deque-0.8.8/LICENSE-MIT \
	vendor/crossbeam-epoch-0.9.21/LICENSE-MIT \
	vendor/crossbeam-utils-0.8.23/LICENSE-MIT \
	vendor/either-1.19.0/LICENSE-MIT \
	vendor/itoa-1.0.19/LICENSE-MIT \
	vendor/memchr-2.8.4/LICENSE-MIT \
	vendor/rayon-1.12.0/LICENSE-MIT \
	vendor/rayon-core-1.13.0/LICENSE-MIT \
	vendor/serde_core-1.0.230/LICENSE-MIT \
	vendor/serde_json-1.0.157/LICENSE-MIT \
	vendor/unicode-normalization-0.1.26/LICENSE-MIT \
	vendor/zmij-1.0.23/LICENSE-MIT \
	vendor/tinyvec-1.13.3/LICENSE-MIT.md \
	vendor/unicode-normalization-0.1.26/LICENSE-UNICODE

define JARVIS_CHIBI_ADD_SERVER
	cp -r $(JARVIS_CHIBI_PKGDIR)/src $(@D)/jarvis-chibi
	mkdir -p $(@D)/vendor $(@D)/.cargo $(@D)/lexibit-yomi
	$(TAR) -xzf $(JARVIS_CHIBI_DL_DIR)/$(JARVIS_CHIBI_LEXIBIT_SOURCE) -C $(@D)/lexibit-yomi --strip-components=1
	$(foreach c,$(subst @,-,$(JARVIS_CHIBI_CRATES)),
		$(TAR) -xzf $(JARVIS_CHIBI_DL_DIR)/$(c).crate -C $(@D)/vendor
		printf '{"files":{},"package":"%s"}' \
			$$(sha256sum $(JARVIS_CHIBI_DL_DIR)/$(c).crate | cut -d' ' -f1) \
			> $(@D)/vendor/$(c)/.cargo-checksum.json
	)
	printf '[source.crates-io]\nreplace-with = "vendor"\n[source.vendor]\ndirectory = "%s"\n' \
		$(@D)/vendor > $(@D)/.cargo/config.toml
endef
JARVIS_CHIBI_POST_EXTRACT_HOOKS += JARVIS_CHIBI_ADD_SERVER

JARVIS_CHIBI_TRIPLE = aarch64-unknown-linux-gnu

# The AX630C has no cryptographic instructions (AES, PMULL, SHA2), which rustc takes a Cortex-A53 to have.
define JARVIS_CHIBI_BUILD_CMDS
	cd $(@D)/jarvis-chibi && \
	PATH=$(JARVIS_RUST_DIR_HOST)/bin:$(BR_PATH) \
	CARGO_HOME=$(@D)/cargo-home \
	CARGO_TARGET_DIR=$(@D)/target \
	CARGO_TARGET_AARCH64_UNKNOWN_LINUX_GNU_LINKER=$(TARGET_CC) \
	CARGO_TARGET_AARCH64_UNKNOWN_LINUX_GNU_RUSTFLAGS="-C target-cpu=cortex-a53 -C target-feature=-aes$(comma)-sha2 --remap-path-prefix=$(@D)=." \
		cargo build --release --locked --offline --target $(JARVIS_CHIBI_TRIPLE)
endef

define JARVIS_CHIBI_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0755 $(@D)/target/$(JARVIS_CHIBI_TRIPLE)/release/jarvis-chibi \
		$(TARGET_DIR)/usr/bin/jarvis-chibi
endef

define JARVIS_CHIBI_INSTALL_INIT_SYSTEMD
	$(foreach s,chibi-tts,
		$(INSTALL) -D -m 0644 $(JARVIS_CHIBI_PKGDIR)/$(s).service \
			$(TARGET_DIR)/usr/lib/systemd/system/$(s).service
	)
endef

$(eval $(generic-package))
