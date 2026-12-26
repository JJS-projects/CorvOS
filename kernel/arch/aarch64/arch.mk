# AArch64 (porting plan phase 3, decision 232): what the Makefile and the test harness take from the architecture.
# Another architecture gives the same names in kernel/arch/<arch>/arch.mk, chosen with `make ARCH=<arch>`.

CROSS ?= aarch64-linux-gnu-
QEMU  ?= qemu-system-aarch64
ARCH_ASFLAGS := -march=armv8-a

# The kernel's assembly, in link order: the image is laid out in this order, so it is a list and not a wildcard
# (harness/arch_sources checks that it names every .s here once).
ARCH_DIR  := kernel/arch/aarch64
ARCH_SRCS := $(ARCH_DIR)/actors.s $(ARCH_DIR)/cpu.s $(ARCH_DIR)/domain.s $(ARCH_DIR)/mmu.s $(ARCH_DIR)/rings.s \
             $(ARCH_DIR)/rtstubs.s $(ARCH_DIR)/start.s $(ARCH_DIR)/uart.s $(ARCH_DIR)/vectors.s \
             $(ARCH_DIR)/panic.s $(ARCH_DIR)/test_hooks.s

# The test probes, linked into the Rook test kernel only (after ARCH_SRCS).
ARCH_TEST_SRCS := $(ARCH_DIR)/test/print.s $(ARCH_DIR)/test/domain_test.s
