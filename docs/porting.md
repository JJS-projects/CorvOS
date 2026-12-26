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
| Harness | `kernel/arch/$(ARCH)/arch.mk` and `kernel/board/$(BOARD)/board.mk`, which the Makefile and the harness's table of architectures (`architectures()` in `tests/run_tests.py`) both read (3.1, 3.2) | another QEMU binary, machine or cross toolchain |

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
  than `board.inc` names one of the registers behind them. The test probes in `kernel/arch/aarch64/test/`
  may (`probe_irq_registers` enables a UART line by hand). The macros are shaped by this
  board: a board with a GIC would read and end an interrupt by its number, and the
  peripheral sources are a 32-bit mask of lines 32 to 63. Those shapes are open to change
  with the second board, which is the first real test of this contract.

## The architecture contract

*Written in phase 2.1 (decision 226).* What `kernel/arch/$(ARCH)/` supplies, and what Raven
assumes of the instruction set. Raven's Rook code names no AArch64 register or mode: the
architecture's numbers it needs are in `raven/trusted/arch.rook` (2.2, decision 229), which a
port replaces:

| Name | What it is | AArch64 |
|---|---|---|
| `CALL_RESULT_ADDRESS_ARG` | the domain register `domain_call_arg` reads for a struct result's address | 8 (`x8`) |
| `TURN_RESULT_ARG` | the domain register that holds what a turn returned | 0 (`x0`) |
| `POOL_SHIFT` | from an offset in the pools to a pool's number (2 MB pools) | 21 |

`harness/arch_names` fails if a Rook file of Raven's says EL0 or EL1, or writes `shr 21`.

### The externs

Each of the 61 `extern fn`s of `raven/trusted/assembly.rook`, by group, with its
contract and its callers. A port supplies every one with this contract; the AArch64
assembly that meets it is named in `assembly.rook`. Callers are files in `raven/`, or
"tests only" (the trusted tests under `tests/rook/trusted/`). Seven that nothing called were
removed (decision 228): `domain_fault_elr`, `spawn_count`, `core_wait_event`,
`domain_actor`, `domain_set_actor`, `domain_wipe` and `rings_waiting`. `harness/arch_contract` fails if these tables and `assembly.rook` disagree.

#### Raven's memory and calls

Where Raven's actors live, and calling into Rook code so that a failure can be abandoned. (Not one of the plan's six groups: none of them fits.)

| Extern | Contract | Callers |
|---|---|---|
| `actor_arena_base() -> u64` | the start of this core's actor arena, the memory actors, mailboxes and Raven's tables are carved from | `actors.rook`, `mailbox.rook`, `region.rook` |
| `actor_arena_limit() -> u64` | the end of this core's actor arena | `mailbox.rook` |
| `raven_arena_address() -> u64` | core 0's actor arena, as a constant: it reads no core state, so a domain may call it (tests use it as an address a domain must not reach) | `mailbox.rook` |
| `call_dispatch(dispatcher, target, handler, payload)` | calls a dispatcher written by the compiler with the actor, the handler's number and the payload's address as its first three arguments; returns when it does | `domain_runtime.rook`, `mailbox.rook` |
| `call_protected(dispatcher, target, handler, payload) -> u64` | as `call_dispatch`, but a failure inside (a panic, an overrun of the budget) comes back here: 0 if the call returned, 1 if it was abandoned. Saves and restores the registers the calling convention preserves, and the stack. One at a time | `mailbox.rook` |
| `actor_failed()` | never returns. Inside `call_protected`, abandons that call (unmasking interrupts: it may run from the budget interrupt); otherwise halts the core | `mailbox.rook` |
| `handler_table_start() -> u64` | the start of the table the compiler writes of every handler, five words each (to name one that overran) | `mailbox.rook` |
| `handler_table_end() -> u64` | its end | `mailbox.rook` |
| `rook_budget_panic(name, budget_ms, file, line)` | never returns: prints that a handler ran over its budget, in the form of a panic (`name` and `file` are addresses of `Bytes`) | `mailbox.rook` |
| `image_rodata_start() -> u64` | the first page of the kernel's read-only constants | `mailbox.rook` |
| `image_rodata_end() -> u64` | the end of the kernel's constants | `mailbox.rook` |

#### Domain entry and exit

Running code in a protection domain (user mode, its own address space) and getting it back.

| Extern | Contract | Callers |
|---|---|---|
| `domain_enter(d, entry, a0, a1, a2) -> u64` | runs `entry` in user mode in domain `d` (1 to 3) of this core, with `a0` to `a2` as its first arguments, every other register zero, and a return address that ends the turn; returns why it stopped: 0 returned, 1 faulted, 2 budget ran out, 3 a call to Raven | `mailbox.rook` |
| `domain_resume(result) -> u64` | continues a domain stopped by a call, with `result` as the call's value; returns as `domain_enter` | `mailbox.rook` |
| `domain_call_number() -> u64` | which call a domain made (its system-call number) | `mailbox.rook` |
| `domain_call_arg(n) -> u64` | the domain's register `n` at the stop: its arguments from 0, a struct result's address (`CALL_RESULT_ADDRESS_ARG`) and a turn's result (`TURN_RESULT_ARG`) | `mailbox.rook` |
| `domain_fault_cause() -> u64` | why the domain faulted (the architecture's cause word; AArch64: `ESR_EL1`) | tests only (`trusted/domain_fault_*`, `domain_no_exec_data`) |
| `domain_fault_address() -> u64` | the address that faulted (AArch64: `FAR_EL1`) | tests only (`trusted/domain_fault_raven_memory`, `domain_stack_overflow`) |
| `domain_timed_out() -> u64` | 1 once the budget has expired while Raven was serving the domain | tests only (`trusted/domain_timeout_*`) |
| `domain_budget_begin()` | from here, a budget that expires while Raven serves the domain (or before it is entered) is noted, and the next `domain_enter` or `domain_resume` stops it with 2, instead of being the overrun of a protected call | `mailbox.rook` |
| `domain_budget_end()` | ends that | `mailbox.rook` |
| `domain_turn_address() -> u64` | the entry of the domain's runtime (`domain_runtime.rook`), given to `domain_enter` for a turn | `mailbox.rook` |
| `domain_tramp_address() -> u64` | where Raven keeps a stopped domain's registers (kernel only) | tests only (`trusted/domain_fault_tramp`) |
| `domain_report(message)` | prints `Raven: panic: <message>` for a domain that failed | `mailbox.rook` |
| `domain_report_panic(message, length, file, file_length, line)` | prints what a panic prints, for a panic inside a domain, and returns; preserves the registers it uses | `mailbox.rook` |
| `dt_program(n) -> u64` | the address of test program `n` (`kernel/arch/aarch64/test/domain_test.s`, test kernels only) | tests only (`trusted/domain_*`) |

#### Address spaces

Each core's domains: their 2 MB pools, which pages a domain reaches, and Raven's record of who lives in each. The `_of` forms reach another core's domains; core 0 uses them when it places an actor.

| Extern | Contract | Callers |
|---|---|---|
| `domain_pools_start() -> u64` | the start of every core's domain pools (physical) | `mailbox.rook` |
| `domain_pools_end() -> u64` | their end | `mailbox.rook` |
| `domain_pool_base(d) -> u64` | this core's domain `d`'s pool (physical, and the address Raven reaches it at) | `mailbox.rook` |
| `domain_pool_base_of(core, d) -> u64` | the same for another core | `dma.rook`, `mailbox.rook` |
| `domain_actor_of(core, d) -> u64` | the actor in domain `d` of core `core` (0: free), Raven's record of which domains are in use; read with an acquire | `mailbox.rook` |
| `domain_set_actor_of(core, d, who)` | sets it, with a release: a core that sees a domain free sees its wipe done | `mailbox.rook` |
| `domain_wipe_data(d)` | zeroes what the domain made of its pool (stack and data; not the control page) | `mailbox.rook` |
| `pool_wipe(base)` | zeroes 2 MB from `base` | `mailbox.rook` |
| `pool_wipe_range(start, bytes)` | zeroes `bytes` (a multiple of 16) from `start` | `mailbox.rook` |
| `domain_map_device_of(core, d, address) -> u64` | maps the 4 KB device page at `address` into the domain, read/write in user mode, as device memory, at the same address; 0, or 1 not a device address, 2 the domain has pages in another 2 MB block | `mailbox.rook` |
| `domain_unmap_devices_of(core, d)` | takes every device page away from the domain, and drops its translations on every core before returning | `mailbox.rook` |
| `domain_pool_page_kernel_only(core, d, page)` | makes page `page` of the pool kernel-only (a later actor's header and mailbox), dropping the domain's translations on every core before returning | `mailbox.rook` |
| `domain_reset_pool_map(core, d)` | puts the pool's map back as made: every page user read/write but the control page; drops the translations on every core | `mailbox.rook` |

#### Cores

Starting the other cores, knowing which one runs, and waiting.

| Extern | Contract | Callers |
|---|---|---|
| `cores_release()` | lets cores 1 to 3 start (the board's `board_cores_release`); each comes up in `raven_secondary` | `devices.rook` |
| `core_online_mark()` | this core says it is up, with its actor arena | `actors.rook`, `devices.rook` |
| `core_id() -> u64` | the core this runs on (0 to 3) | `mailbox.rook` |
| `core_online_arena(core) -> u64` | the arena a core reported (0: not up) | tests only (`trusted/cores_online`) |
| `core_online_state(core) -> u64` | how the core found itself when it marked itself (AArch64: exception level and the MMU and cache bits) | tests only (`trusted/cores_online`) |
| `core_block(core) -> u64` | a core's block, the page every domain's table maps kernel-only; three of its words are Raven's (`mailbox.rook` lists every byte) | `mailbox.rook` |
| `ring_scratch(i) -> u64` | this core's scratch record `i` (0 or 1), in its block | `mailbox.rook` |
| `core_stack_guard(core) -> u64` | the unmapped guard page below core `core`'s stack (1 to 3) | tests only (`trusted/core_stack_guard`) |
| `spawn_next_core() -> u64` | the core for the next `separate` actor: 1, 2, 3, 0, 1, ... (only core 0 spawns) | `mailbox.rook` |
| `idle_until_interrupt()` | sleeps until an interrupt arrives, unless one is pending; a ring record for this core raises one (`ring_push`), and a backstop wakes it within about 1 ms | `actors.rook` |
| `core_pause()` | a hint that the core is waiting in a loop | `mailbox.rook` |

#### Atomics and ordering

Rings between cores, the count of unfinished messages, and what a device sees.

| Extern | Contract | Callers |
|---|---|---|
| `ring_push(dst, record) -> u64` | copies the 16-word record into the ring from this core to `dst` and raises `dst`'s interrupt (the board's `board_mailbox_raise`); 1, or 0 if the ring is full. The slot is visible before the tail, and the record before the interrupt | `mailbox.rook` |
| `ring_pop(src, record) -> u64` | takes the oldest record from `src`'s ring to this core; 1, or 0 if it is empty | `mailbox.rook` |
| `ring_pending(dst) -> u64` | how many records wait in the ring from this core to `dst` (a bound, not a promise) | `mailbox.rook` |
| `pending_add(n)` | adds `n` to the count, over all cores, of messages no core has finished with (atomic) | `mailbox.rook` |
| `pending_sub(n)` | subtracts `n` (atomic) | `mailbox.rook` |
| `pending_load() -> u64` | reads it | `mailbox.rook` |
| `atomic_increment(address) -> u64` | adds 1 to the word at `address`, atomically across cores, with acquire and release, and returns the new value | `mailbox.rook` |
| `cache_flush_range(addr, len)` | writes back and invalidates the data cache over the range, so that a device reads what the CPU wrote and the CPU reads what the device wrote | `dma.rook` |

#### Time

The handler budget.

| Extern | Contract | Callers |
|---|---|---|
| `timer_arm(ticks)` | interrupts this core after `ticks` counts of the counter (`hardware` reads it) | `mailbox.rook` |
| `timer_disarm()` | cancels it | `mailbox.rook` |

#### Board

Peripheral interrupts, through the board's macros.

| Extern | Contract | Callers |
|---|---|---|
| `irq_enable_source(line)` | lets peripheral interrupt `line` (32 to 63) through (`board_peripheral_enable`) | `actors.rook`, `mailbox.rook` |
| `irq_take_pending() -> u64` | the peripheral sources that fired since the last call (bit `n` is line 32 + `n`), cleared; none can be lost halfway | `mailbox.rook` |

### What Raven assumes of an architecture

Each is a requirement a port must meet, then how AArch64 meets it. Where Raven's code
depends on it today is named, so a port knows what to check.

| Requirement | Why Raven needs it | AArch64 |
|---|---|---|
| 64-bit words and addresses, little-endian | every handle, reference and record is 64-bit words; byte layouts (`Bytes`, the records' payloads, `core_block`) are read in either size | AArch64 is 64-bit; Raven runs little-endian (`SCTLR_EL1.EE` = 0, the reset value) |
| 4 KB pages, and 2 MB blocks naturally aligned | a domain's pool is 2 MB, mapped by one table of 512 pages; Rook finds a pool from an address by `shr POOL_SHIFT`; a domain gets its device pages from one 2 MB block | the 4 KB granule: a level-3 table maps 2 MB, a level-2 entry is a 2 MB block |
| At least 8 argument registers, one more for a struct result's address, and a preserved set | Rook has at most 8 parameters, all passed in registers, and a struct result's address in the next (`CALL_RESULT_ADDRESS_ARG`); `call_protected` saves and restores the preserved registers to abandon a call | AAPCS64: `x0`-`x7` arguments, `x8` a struct result, `x19`-`x28` preserved, `x29` frame, `x30` link |
| User mode and kernel mode, with a system call that saves the user's registers | a domain runs in user mode and calls Raven; Raven reads its arguments and answers (`domain_call_number`, `domain_call_arg`, `domain_resume`) | EL0 and EL1; `svc` traps to EL1, which saves the registers in the core's block |
| Per-page rights: user read/write, kernel only, never executed, device | the control page and actors' headers are kernel-only in a domain's pool; data is never executed; device pages are mapped for drivers | the L3 descriptors' AP, PXN/UXN and AttrIndx bits (`domain.s`) |
| A domain switch leaves no stale translation, and a change to a live domain's map is complete on every core before Raven goes on | a page taken from a domain (`domain_unmap_devices_of`, `domain_pool_page_kernel_only`, `domain_reset_pool_map`) must not stay reachable through a translation a core kept. Address-space tags are not required (RISC-V may have none): a port without them flushes on each switch | each domain has an ASID (its number); a change is followed by `dsb ishst; tlbi aside1is; dsb ish; isb` |
| A ring's slot is visible to the reader before its tail | `ring_pop` reads the tail and then the slot; a reader must not see a tail past a slot not yet written | `stlr` of the tail, `ldar` by the reader |
| A domain's state is written with a release and read with an acquire | a core that sees a domain free must see its wipe done (decision 211) | `stlr` / `ldar` (`domain_set_actor_of`, `domain_actor_of`) |
| A ring record is visible before the interrupt that announces it | otherwise the reader wakes, finds nothing, and sleeps until the backstop (hardware.md item 32) | `dsb st` before the mailbox write in `ring_push` |
| Atomic add across cores | the count of unfinished messages and a domain slot's generations are bumped by two cores (decision 209) | `ldaxr` / `stlxr` loops (`pending_add`, `atomic_increment`) |
| A wait for an interrupt that cannot miss one that arrives during the look | an idle core checks for work with interrupts masked and then sleeps; a pending interrupt must wake it (`idle_until_interrupt`) | `wfi` wakes for a pending IRQ even while it is masked |
| A per-core timer that interrupts after a number of counter ticks, and a counter all cores share | the handler budget (`timer_arm`), the idle backstop, and `read_counter` | the generic timer: `cntp_*` (budget), `cntv_*` (backstop), `cntpct_el0` |
| Cache maintenance by address, for devices | DMA (`cache_flush_range`, decision 189) | `dc civac` over the range |

#### The hardware assumptions, restated

The items of [hardware.md](hardware.md) that a new architecture or board must meet too,
in the same form. hardware.md keeps the detail and what was checked; none is verified on
a board.

| Item | Requirement | AArch64 and this board |
|---|---|---|
| 22 | The secondary cores can be started at an address of Raven's, and their caches take part in coherency once running | the firmware's spin table, cleaned to memory, then `sev`; `CPUECTLR_EL1.SMPEN`, set by the firmware |
| 23 | Ordinary cacheable memory is coherent between the cores; the ring orderings above hold; an event signalled by one core is not lost by another that waits for it | inner-shareable write-back memory; `stlr`/`ldar`; `sev`/`wfe`; `ldaxr`/`stlxr` |
| 27 | Giving a domain back drops every translation of its device pages on every core before the domain is marked free | `tlbi aside1is` with `dsb ish; isb`, before the release of the free state |
| 28 | A page made kernel-only in a live domain is unreachable from it on every core before Raven clears and uses it | the same invalidation after rewriting the L3 entry |
| 29 | A domain's pool is ordinary coherent memory on every core, so a word written by Raven on one core and by the domain on another is seen; the state word is release and acquire; the generation counter is atomic | Normal, cacheable, Inner Shareable pools; `stlr`/`ldar`; `ldaxr`/`stlxr` |
| 32 | A ring record is visible before the interrupt that announces it reaches the other core | `dsb st` before the Device write to the mailbox |

## The backend contract

*Written in phase 4 ([backend.md](backend.md) once the owner has agreed it).* The
register roles (accumulator, arguments, indirect result, scratch, frame, link and stack)
and the operations a code generator asks a target for, each with its Rook meaning,
including the checked arithmetic that panics on overflow.

## What a port must supply

*Completed as the phases land.* For a new architecture, today's expectation (the end of
[porting-plan.md](porting-plan.md)):

1. a target in each compiler (`target_$(ARCH)`), meeting the backend contract;
2. `kernel/arch/$(ARCH)/`, meeting the architecture contract, with an `arch.mk` that gives
   the build its cross prefix (`CROSS`), QEMU binary (`QEMU`), assembler flags
   (`ARCH_ASFLAGS`) and the kernel's assembly in link order (`ARCH_SRCS`, and the test
   probes in `ARCH_TEST_SRCS`); `make ARCH=<arch>` picks it (3.1, decision 232), and
   `harness/arch_sources` checks that the lists name every `.s` of the directory once;
3. a board, meeting the board contract;
4. a board for it with a `board.mk` (`BOARD_ARCH`, and the QEMU machines in
   `QEMU_MACHINES`, among them `QEMU_BOARD_RAM_MACHINE`, the one with the board's own
   memory), which gives the harness's table its row (3.2, decision 233), and the `asmdump`
   cases of its backend in `tests/hosted/asmdump/<arch>/` (`harness/machines` fails without them).

A port is checked by the same tests as AArch64; none is written yet.
