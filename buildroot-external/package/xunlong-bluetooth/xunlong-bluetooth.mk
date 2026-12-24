################################################################################
#
# Xunlong Bluetooth
#
################################################################################

XUNLONG_BLUETOOTH_VERSION = 1.0.0
XUNLONG_BLUETOOTH_LICENSE = Apache License 2.0
XUNLONG_BLUETOOTH_LICENSE_FILES = $(BR2_EXTERNAL_HAOS_PATH)/../LICENSE
XUNLONG_BLUETOOTH_SITE = $(BR2_EXTERNAL_HAOS_PATH)/package/xunlong-bluetooth
XUNLONG_BLUETOOTH_SITE_METHOD = local

define XUNLONG_BLUETOOTH_INSTALL_TARGET_CMDS
	$(INSTALL) -d $(TARGET_DIR)/usr/bin
	$(INSTALL) -m 0755 $(@D)/xunlong-btattach $(TARGET_DIR)/usr/bin/

	$(INSTALL) -d $(TARGET_DIR)/usr/lib/systemd/system
	$(INSTALL) -m 0644 $(@D)/xunlong-bt.service $(TARGET_DIR)/usr/lib/systemd/system/

	$(INSTALL) -d $(TARGET_DIR)/etc/systemd/system/haos-hardware.target.wants
	ln -sf /usr/lib/systemd/system/xunlong-bt.service \
		$(TARGET_DIR)/etc/systemd/system/haos-hardware.target.wants/xunlong-bt.service
endef

$(eval $(generic-package))
