include $(sort $(wildcard $(BR2_EXTERNAL_HAOS_PATH)/package/*/*.mk))

# Orange Pi 5 Max uses the vendor 6.1 BSP kernel. Buildroot derives
# LINUX_VERSION / LINUX_HEADERS_VERSION from the git revision, so the generic
# patches/linux/*.patch (for mainline 6.18) would otherwise be selected
# alongside the board-specific 6.1 patches. Exclude only the shared linux
# patch directory for this board's kernel packages; other packages keep using
# the shared patches under buildroot-external/patches/.
ifeq ($(notdir $(call qstrip,$(BR2_DEFCONFIG))),orangepi_5_max_defconfig)
HAOS_SHARED_LINUX_PATCH_DIR := $(BR2_EXTERNAL_HAOS_PATH)/patches/linux
HAOS_SHARED_PATCH_ROOT := $(BR2_EXTERNAL_HAOS_PATH)/patches
$(eval HAOS_ORIG_PKG_PATCHES_DIRS = $(value pkg-patches-dirs))
pkg-patches-dirs = $(if $(filter LINUX,$(1)),\
	$(filter-out $(HAOS_SHARED_LINUX_PATCH_DIR) $(HAOS_SHARED_LINUX_PATCH_DIR)/%,\
		$(call HAOS_ORIG_PKG_PATCHES_DIRS,$(1))),\
	$(call HAOS_ORIG_PKG_PATCHES_DIRS,$(1)))
LINUX_HEADERS_PATCHES = $(call qstrip,$(BR2_LINUX_KERNEL_PATCH)) \
	$(wildcard $(addsuffix /linux,$(filter-out $(HAOS_SHARED_PATCH_ROOT),$(call qstrip,$(BR2_GLOBAL_PATCH_DIR)))))
endif

# GCC writes its pkgversion into every object file. Buildroot leaves it out of
# the ccache hash, so cached objects can carry the pkgversion of an older build.
# Use a pkgversion that does not change with the Buildroot version.
# HOST_GCC_COMMON_CONF_OPTS must stay recursive because per-package
# directories set HOST_DIR for each package.
HOST_GCC_PKGVERSION_OPT := --with-pkgversion="Buildroot $$(BR2_VERSION_FULL)"
ifeq ($(findstring $(HOST_GCC_PKGVERSION_OPT),$(value HOST_GCC_COMMON_CONF_OPTS)),)
$(error HOST_GCC_COMMON_CONF_OPTS has no $(HOST_GCC_PKGVERSION_OPT), update the override in external.mk)
endif
$(eval HOST_GCC_COMMON_CONF_OPTS = $(subst $(HOST_GCC_PKGVERSION_OPT),--with-pkgversion="Buildroot",$(value HOST_GCC_COMMON_CONF_OPTS)))

.PHONY: linux-check-dotconfig
linux-check-dotconfig: linux-check-configuration-done
	CC=$(TARGET_CC) LD=$(TARGET_LD) srctree=$(LINUX_SRCDIR) \
	ARCH=$(if $(BR2_x86_64),x86,$(if $(BR2_aarch64),arm64,$(ARCH))) \
	SRCARCH=$(if $(BR2_x86_64),x86,$(if $(BR2_aarch64),arm64,$(ARCH))) \
	 $(BR2_EXTERNAL_HAOS_PATH)/scripts/check-dotconfig.py \
		$(BR2_CHECK_DOTCONFIG_OPTS) \
		--src-kconfig $(LINUX_SRCDIR)Kconfig \
		--actual-config $(LINUX_SRCDIR).config \
		$(shell echo $(BR2_LINUX_KERNEL_CUSTOM_CONFIG_FILE) $(BR2_LINUX_KERNEL_CONFIG_FRAGMENT_FILES))
