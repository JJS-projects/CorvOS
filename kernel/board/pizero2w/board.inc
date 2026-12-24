// The board's addresses, for the assembly: the Raspberry Pi Zero 2 W (BCM2837; QEMU's raspi3b and raspi3ap).
// Pulled in with `.include "board.inc"`; the Makefile finds it through -I kernel/board/$(BOARD) (decision 222,
// docs/porting.md, the board contract). The same facts for Rook are in raven/trusted/board.rook, and
// harness/board_assembly checks that the two agree and that no file under kernel/ writes one of these addresses itself.
//
// The names first; then, as macros, the code that touches these registers (which bit, which core's register), so
// that another board replaces this file and the code that includes it stays the same.

// Where the firmware loads kernel8.img and jumps to its first byte (kernel/link.ld places the image there).
    .equ KERNEL_START,          0x80000

// The RAM every supported board has: 512 MB, mapped by the MMU from 0 (mmu.s).
    .equ RAM_BYTES,             0x20000000

// The BCM2837 peripherals: 16 MB of device registers, up to the ARM local peripherals.
    .equ PERIPHERALS_BASE,      0x3F000000
    .equ PERIPHERALS_END,       0x40000000
    .equ UART0_BASE,            PERIPHERALS_BASE + 0x201000     // the PL011
    .equ IRQ_PENDING_2,         PERIPHERALS_BASE + 0xB208       // the interrupt controller: pending, sources 32 to 63
    .equ IRQ_ENABLE_2,          PERIPHERALS_BASE + 0xB214       // enable, sources 32 to 63 (write 1s)
    .equ IRQ_DISABLE_2,         PERIPHERALS_BASE + 0xB220       // disable, sources 32 to 63 (write 1s)

// The ARM local peripherals (the per-core interrupt routing and the mailboxes between cores): 1 GB from here is
// mapped as Device memory. Each per-core register below is core 0's; core n's is 4 * n (16 * n for a mailbox) further.
    .equ LOCAL_PERIPHERALS_BASE, 0x40000000
    .equ CORE0_TIMER_IRQCNTL,   0x40000040      // which of core 0's timers interrupt it
    .equ CORE0_MBOX_IRQCNTL,    0x40000050      // which of core 0's mailboxes interrupt it
    .equ CORE0_IRQ_SOURCE,      0x40000060      // why core 0 was interrupted
    .equ CORE0_MBOX0_SET,       0x40000080      // core 0's mailbox 0, write-set: raises its interrupt
    .equ CORE0_MBOX0_CLEAR,     0x400000C0      // core 0's mailbox 0, write-clear

// The firmware's spin table: core 1 waits for an address at SPIN_TABLE, cores 2 and 3 at the next two words.
    .equ SPIN_TABLE,            0xe0

// ---- The board's interrupt and mailbox code, as macros (decision 225) ----
// Macros, not calls, so the hot paths stay as they were. Registers are passed by number (`0` means x0, or w0 where a
// 32-bit register is needed): each macro uses only those, and a caller passes registers it may clobber. A label
// argument is where to go when the macro's case does not hold (a local label such as `3f` works: of these, only
// board_cores_release defines a numeric label, `1`, and it takes no label). Another board gives these the same names, arguments and effect.

// board_mailbox_take a, b, off, not_mailbox: in an IRQ, if what interrupted this core is its mailbox 0 (another core
// put a record in a ring for it, board_mailbox_raise), clears it and falls through, leaving x\off = 16 * this core's
// number (the test builds' count reads it, decision 224). Otherwise branches to \not_mailbox. Uses x\a, x\b, x\off.
    .macro board_mailbox_take a, b, off, not_mailbox
    mrs     x\off, mpidr_el1
    and     x\off, x\off, #3
    lsl     x\off, x\off, #2            // 4 * core: this core's CORE0_IRQ_SOURCE
    ldr     x\a, =CORE0_IRQ_SOURCE
    ldr     w\b, [x\a, x\off]
    tbz     w\b, #4, \not_mailbox       // bit 4: mailbox 0
    ldr     x\a, =CORE0_MBOX0_CLEAR
    lsl     x\off, x\off, #2            // 16 * core: this core's mailboxes
    mov     w\b, #-1                    // write-clear: every bit
    str     w\b, [x\a, x\off]
    .endm

// board_peripherals_take a, bits, b, none: in an IRQ that is not the mailbox, puts in x\bits the peripheral sources
// that have fired (bit n is line 32 + n, as board_peripheral_enable numbers them; the 32-bit load zero-extends) and
// switches them off at the controller, so they cannot fire again until enabled. With none pending (a level-triggered
// source withdrew before we looked), branches to \none. Uses x\a, x\bits, x\b.
    .macro board_peripherals_take a, bits, b, none
    ldr     x\a, =IRQ_PENDING_2         // sources 32 to 63
    ldr     w\bits, [x\a]
    cbz     w\bits, \none
    ldr     x\b, =IRQ_DISABLE_2         // switch off what fired
    str     w\bits, [x\b]
    .endm

// board_peripheral_enable line, bit, a: lets peripheral interrupt x\line (32 to 63) through the controller. Uses
// x\line, x\bit, x\a.
    .macro board_peripheral_enable line, bit, a
    sub     x\line, x\line, #32
    mov     w\bit, #1
    lsl     w\bit, w\bit, w\line
    ldr     x\a, =IRQ_ENABLE_2
    str     w\bit, [x\a]
    .endm

// board_mailbox_raise core, a, b: raises core x\core's mailbox 0 interrupt (0 to 3), which wakes it from `wfi` and is
// taken by board_mailbox_take there. The caller makes its record visible first (a `dsb st`: this is a Device write).
// Uses x\a and x\b; x\core is left as it was.
    .macro board_mailbox_raise core, a, b
    ldr     x\a, =CORE0_MBOX0_SET
    add     x\a, x\a, x\core, lsl #4    // 16 bytes on for each core
    mov     w\b, #1
    str     w\b, [x\a]
    .endm

// board_interrupts_route a, b, core: lets this core's physical timer (the handler budget), its virtual timer (the idle
// backstop, actors.s) and its mailbox 0 (board_mailbox_raise) interrupt it, through its own registers of the ARM
// local peripherals (4 bytes on for each core, decision 178). Uses x\a, x\b, x\core.
    .macro board_interrupts_route a, b, core
    ldr     x\a, =CORE0_TIMER_IRQCNTL
    mrs     x\core, mpidr_el1
    and     x\core, x\core, #3
    add     x\a, x\a, x\core, lsl #2
    mov     w\b, #10                    // nCNTPNSIRQ (bit 1) and nCNTVIRQ (bit 3) -> IRQ
    str     w\b, [x\a]
    ldr     x\a, =CORE0_MBOX_IRQCNTL
    add     x\a, x\a, x\core, lsl #2
    mov     w\b, #1                     // mailbox 0 -> IRQ
    str     w\b, [x\a]
    .endm

// board_cores_release entry, a, n: lets cores 1 to 3 go to the address in x\entry (at EL2 or EL1, MMU and caches off).
// The firmware holds them in a loop that waits for an address in its spin table, one word each; the table is cleaned
// to memory, as they read it with their caches off, and `sev` wakes them. Uses x\a and x\n; x\entry is left as it was.
    .macro board_cores_release entry, a, n
    mov     x\a, #SPIN_TABLE
    mov     x\n, #3                     // cores 1, 2 and 3
1:  str     x\entry, [x\a]
    dc      civac, x\a
    add     x\a, x\a, #8
    subs    x\n, x\n, #1
    b.ne    1b
    dsb     sy
    sev
    .endm
