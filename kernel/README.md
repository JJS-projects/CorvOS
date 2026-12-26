# kernel

Raven, the CorvOS microkernel. It also schedules actors and delivers messages; there is no separate runtime. See ../docs/design.md, section 6.

- `link.ld`: memory layout (loaded at 0x80000, the board's `KERNEL_START`)
- `board/pizero2w/board.inc`: the board's addresses (interrupt controller, local peripherals, UART, spin table, RAM) and, as macros, the code that touches its interrupt, mailbox and spin-table registers (decision 225), pulled in by the `.s` files with `.include "board.inc"`; `make BOARD=...` picks another directory (decision 222, ../docs/porting.md)
- `arch/aarch64/arch.mk`: what the Makefile takes from the architecture (cross prefix, QEMU, assembler flags, the sources in link order); `make ARCH=...` picks another directory (decision 232)
- `arch/aarch64/start.s`: boot entry, core parking, drop to EL1, BSS, stack
- `arch/aarch64/vectors.s`: exception vectors (currently: report and halt)
- `arch/aarch64/uart.s`: early PL011 console
- `arch/aarch64/panic.s`: `rook_panic`, called by compiled Rook code on overflow and similar bugs
- `arch/aarch64/test_hooks.s`: the test hooks `kernel_main` calls (test builds)
- `arch/aarch64/test/`: output functions and probes for Rook test programs (test images only)
