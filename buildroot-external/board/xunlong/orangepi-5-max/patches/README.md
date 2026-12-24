Place board-specific kernel/U-Boot patches here (e.g. linux/, uboot/ subdirectories).

The `linux/` patches are 6.1.99 BSP variants that differ from the shared
`buildroot-external/patches/linux/` patches (written for mainline 6.18).
`buildroot-external/external.mk` excludes the shared linux patch directory
only for this board's kernel packages, while other packages keep using the
shared patches.
