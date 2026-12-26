# The Pi Zero 2 W (porting plan phase 3, decision 233): what the Makefile and the test harness take from the board.
# Another board gives the same names in kernel/board/<board>/board.mk, chosen with `make BOARD=<board>`.

BOARD_ARCH := aarch64

# The QEMU machines every boot and Rook test runs on: a Pi 3B (1 GB) and a Pi 3A+ (512 MB, the Zero 2 W's amount).
# The first is the one `make run` boots. MACHINES="..." overrides the list for one run.
QEMU_MACHINES := raspi3b raspi3ap
# The one with the board's own amount of memory, so a test that fits a bigger machine but not the board fails.
QEMU_BOARD_RAM_MACHINE := raspi3ap
