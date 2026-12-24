# Porting CorvOS

What a new board, a new architecture or a new compiler backend must supply, and what
Raven and Rook assume of each. The plan that fills this page is
[porting-plan.md](porting-plan.md) (decision 220); this is its skeleton (phase 0), and each
section says which phase writes it.

Today there is one of each: the Raspberry Pi Zero 2 W (BCM2837) board, the AArch64
architecture, and an AArch64 backend in both compilers. Everything runs in QEMU's
`raspi3b` and `raspi3ap` machines ([hardware.md](hardware.md) for the real board).

## The layers

| Layer | Where it lives (after the plan) | Changes for |
|---|---|---|
| Board | `raven/trusted/board.rook`, `kernel/board/$(BOARD)/` | another board with the same architecture |
| Architecture | `kernel/arch/$(ARCH)/`, the externs of `raven/trusted/assembly.rook`, `raven/trusted/arch.rook` | another instruction set |
| Backend | `target_$(ARCH)` in each compiler | another instruction set |
| Harness | the architecture table in `tests/run_tests.py` and the Makefile | another QEMU binary, machine or cross toolchain |

Raven's Rook code above these layers is the same on every port.

## The board contract

*Written in phase 1* (done: Rook in 1.1, decision 221; the assembly's names in 1.2,
decision 222; its code, as macros, in 1.3, decision 225). The facts a board supplies, and where:

- in Rook, `raven/trusted/board.rook`, public constants (numbers only; decision 221):

  | Name | What it is | Pi Zero 2 W |
  |---|---|---|
  | `PERIPHERALS_BASE`, `PERIPHERALS_SIZE` | the device registers, as the MMU-off physical range the root `Mmio` covers | `0x3F000000`, 16 MB |
  | `UART0_OFFSET`, `GPIO_OFFSET` | where the console UART (a PL011) and the GPIO block sit in the peripherals | `0x201000`, `0x200000` |
  | `DMA_BUS_ALIAS` | added to a physical RAM address to give a device's address for it | `0xC0000000` (uncached alias) |
  | `RAM_BYTES` | the RAM every supported board has (no Rook code reads it yet) | 512 MB |
  | `REGION_BASE`, `REGION_SIZE` | the batch-job region (`region.rook`), inside RAM, clear of the kernel image and the GPU's part | 256 MB at 64 MB |
  | `COUNTER_DEFAULT_HZ` | the counter's rate if the firmware leaves it unset | 19.2 MHz |

  `harness/board_numbers` fails if `board.rook` lacks one of these, or if one of its numbers is
  written as a literal in another of Raven's Rook files or in the compiler (`compiler/`,
  whose programs take the UART's place from it: decision 223). `0x200000` is exempt by
  value: it is also the size of a 2 MB pool. The tests still write the UART's offset
  themselves, and the error tests write board addresses on purpose (a forged `Mmio`);
- in assembly, `kernel/board/$(BOARD)/board.inc` (1.2, decision 222), `.equ` names that the
  `.s` files under `kernel/arch/` pull in with `.include "board.inc"`; the Makefile adds
  `-I kernel/board/$(BOARD)`, with `BOARD ?= pizero2w`:

  | Name | What it is | Pi Zero 2 W |
  |---|---|---|
  | `KERNEL_START` | where the firmware loads the image and jumps (`link.ld` must agree) | `0x80000` |
  | `RAM_BYTES` | RAM, mapped from 0 by `mmu.s` | 512 MB |
  | `PERIPHERALS_BASE`, `PERIPHERALS_END` | the device registers (Device memory) | `0x3F000000` to `0x40000000` |
  | `UART0_BASE` | the early console's PL011 (`uart.s`) | `0x3F201000` |
  | `IRQ_PENDING_2`, `IRQ_ENABLE_2`, `IRQ_DISABLE_2` | the interrupt controller, peripheral sources 32 to 63 | `0x3F00B208`, `B214`, `B220` |
  | `LOCAL_PERIPHERALS_BASE` | per-core interrupt routing and mailboxes, mapped as 1 GB of Device memory | `0x40000000` |
  | `CORE0_TIMER_IRQCNTL`, `CORE0_MBOX_IRQCNTL`, `CORE0_IRQ_SOURCE`, `CORE0_MBOX0_SET`, `CORE0_MBOX0_CLEAR` | core 0's routing, cause and mailbox 0 registers; core n's are 4 n (16 n for a mailbox) further | `0x40000040` to `0x400000C0` |
  | `SPIN_TABLE` | where the firmware's stub waits for cores 1 to 3 | `0xe0` |

  `harness/board_assembly` fails if `board.inc` and `board.rook` (or `link.ld`) disagree, or
  if one of these addresses (64 KB or more) is written as a number in another file under
  `kernel/`.

  The same file holds, as GAS macros (1.3, decision 225), the code that touches the
  interrupt, mailbox and spin-table registers (which bit, the per-core strides). Macros, not
  calls, so the hot paths are the same instructions. Registers are passed by number (`0` is
  `x0`, or `w0` where 32 bits are meant), and each macro uses only those; a label argument
  is where to go when the macro's case does not hold. Another board defines the same macros,
  with the same arguments and effect:

  | Macro | Used in | What it does |
  |---|---|---|
  | `board_mailbox_take a, b, off, not_mailbox` | `irq_entry` (`vectors.s`), `domain_irq` (`domain.s`) | if this core's IRQ is its mailbox, clears it, leaving `x<off>` = 16 × core (the test builds' count reads it, decision 224); else branches |
  | `board_peripherals_take a, bits, b, none` | the same two | puts the peripheral sources that fired in `x<bits>` (bit n is line 32 + n) and switches them off; none: branches |
  | `board_peripheral_enable line, bit, a` | `irq_enable_source` (`actors.s`) | lets peripheral line `x<line>` (32 to 63) through |
  | `board_mailbox_raise core, a, b` | `ring_push` (`rings.s`) | raises core `x<core>`'s mailbox interrupt, waking it from `wfi` |
  | `board_interrupts_route a, b, core` | `irq_init` (`actors.s`) | routes this core's physical and virtual timers and its mailbox to its IRQ |
  | `board_cores_release entry, a, n` | `cores_release` (`start.s`) | sends cores 1 to 3 to `x<entry>` |

  `harness/board_macros` fails if `board.inc` lacks one of these, or if a kernel file other
  than `board.inc` names one of the registers behind them. The test probes in `kernel/test/`
  may (`probe_irq_registers` enables a UART line by hand). The macros are shaped by this
  board: a board with a GIC would read and end an interrupt by its number, and the
  peripheral sources are a 32-bit mask of lines 32 to 63. Those shapes are open to change
  with the second board, which is the first real test of this contract.

## The architecture contract

*Written in phase 2.*

### The externs

Each of the 68 `extern fn`s of `raven/trusted/assembly.rook`, by group, with its
contract and its callers. Groups: domain entry and exit; address spaces; cores; atomics
and ordering; time; board.

### What Raven assumes of an architecture

Each assumption as a requirement, then how AArch64 meets it: word size and byte order;
page and pool sizes and alignment; argument registers; no stale translation after a
domain switch; the orderings between cores (a ring slot before its tail, a domain's
state by release and acquire, a ring record before the interrupt that announces it,
atomic add). The board facts of [hardware.md](hardware.md) items 22, 23, 27–29 and 32,
restated the same way.

## The backend contract

*Written in phase 4 ([backend.md](backend.md) once the owner has agreed it).* The
register roles (accumulator, arguments, indirect result, scratch, frame, link and stack)
and the operations a code generator asks a target for, each with its Rook meaning,
including the checked arithmetic that panics on overflow.

## What a port must supply

*Completed as the phases land.* For a new architecture, today's expectation (the end of
[porting-plan.md](porting-plan.md)):

1. a target in each compiler (`target_$(ARCH)`), meeting the backend contract;
2. `kernel/arch/$(ARCH)/`, meeting the architecture contract;
3. a board, meeting the board contract;
4. a row in the harness's architecture table.

A port is checked by the same tests as AArch64; none is written yet.
