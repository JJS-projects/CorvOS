// Protection domains (milestone 6b-2a, decision 174): running code at EL0 in an address space of its own.
//
// Domain 0 is Raven and every plain actor: EL1, the identity map of mmu.s. Domains 1 to 3 are for `separate`
// actors. A domain has its own page tables and ASID, and a private 2 MB pool of memory. This file is the part
// that cannot be written in Rook: building the tables, entering EL0 and coming back. Raven's Rook code decides
// what to run and what the domain's requests mean (raven/trusted/assembly.rook declares the calls below).
//
// What a domain's table maps (all non-global, tagged with the domain's ASID):
//   the kernel image's code     read-only, executable at EL0 and EL1 (EL1 needs it: the exception vectors
//                               run while the domain's table is still in use)
//   the image's constants       read-only at EL0, never executed
//   domain_tramp (4 KB)         EL1 only: the exception stack, the saved registers and where Raven's context is
//   the domain's pool           read/write at EL0, never executed: page 0 is NOT mapped (a guard below the
//                               stack), pages 1-15 are the stack (it starts at 64 KB and grows down), page 16 is
//                               the control page (EL1 only: the actor's header and mailbox, which Raven never lets
//                               a domain touch), the rest is the domain's data (the actor's fields from 68 KB,
//                               the message being handled in the last page)
//   the runtime's entry points  the page of stubs (rtstubs.s) is replaced, in a domain's table, by a page of the
//                               same layout whose entries are `svc #n`: the same call lands in Raven's code for
//                               a plain actor and in a request to Raven for an actor in a domain
//   nothing else: Raven's data, the actor arena, the peripherals, and every other pool fault.
//
// An exception from EL0 arrives with SP_EL1 on domain_tramp, saves all of EL0's registers there, switches to
// Raven's table and returns to the caller of domain_enter or domain_resume with the reason in x0. So Raven
// sees a domain as a call that returns: DONE (the handler returned), CALL (it asked for something with `svc`,
// and can be continued with domain_resume), FAULT (it did something its table does not allow) or TIMEOUT
// (the time budget timer fired).

    .include "board.inc"                // the board's addresses (kernel/board/$(BOARD)/board.inc)

    .equ NDOMAINS,      3
    .equ POOL_BASE,     0x14000000          // physical; core c's domain d has its pool at POOL_BASE + (3 * c + d - 1) * 2 MB, above the 256 MB region
    .equ POOL_L2_FIRST, 160                 // POOL_BASE >> 21: the L2 index of domain 1's pool
    .equ STACK_TOP,     0x10000             // the stack starts 64 KB into the pool
    .equ CONTROL_PAGE,  16                  // the page of a pool that only EL1 reaches (0x10000)

    // Descriptors (see mmu.s for the bits). nG is set in all of them; AP is bits 7:6.
    .equ NX,            0x0060000000000000
    .equ D_TABLE,       0x3
    .equ D_CODE,        0x0000000000000FC7      // page, Normal, AF, nG, AP 11: read-only at EL0 and EL1, executable
    .equ D_CONST,       0x0060000000000FC7      // the same, never executed
    .equ D_TRAMP,       0x0060000000000F07      // AP 00: EL1 only, read/write, never executed
    .equ D_POOL,        0x0060000000000F47      // AP 01: read/write at EL0 and EL1, never executed
    .equ D_DEVICE,      0x0060000000000E43      // page, attribute 0 (Device-nGnRE), outer shareable, AF, nG, AP 01, never executed
    .equ DEVICE_FIRST,  PERIPHERALS_BASE >> 21  // L2 index of the peripherals' first 2 MB block (504 on this board)
    .equ DEVICE_LAST,   (PERIPHERALS_END >> 21) - 1   // ... and of their last (511)

    .equ REASON_DONE,    0
    .equ REASON_FAULT,   1
    .equ REASON_TIMEOUT, 2
    .equ REASON_CALL,    3

    // domain_tramp: [0, 96) Raven's x19-x30, [96] its sp, [104] Raven's TTBR0, [112] the running domain's TTBR0,
    // then the saved EL0 registers: a frame of 288 bytes at 224, whose end (512) is where SP_EL1 sits in EL0.
    .equ T_KSP,         96
    .equ T_KTTBR,       104
    .equ T_CURTTBR,     112
    .equ T_DAIF,        168                 // Raven's interrupt mask at domain_enter / domain_resume, put back on return
    .equ T_RUNNING,     152                 // 1 from domain_budget_begin to domain_budget_end: a domain handler's budget is running
    .equ T_TIMED_OUT,   160                 // the timer fired at EL1 meanwhile (vectors.s): stop the domain, do not continue it
    .equ T_ARENA,       176                 // this core's actor arena (Raven's tables and actors)
    .equ T_L1,          184                 // this core's array of domain tables (3 L1, 3 L2, 3 pool L3)
    .equ T_POOL0,       192                 // the physical address of this core's domain 1 pool
    .equ NCORES,        4
    .equ T_ACTORS,      128                 // NDOMAINS words: the actor living in each domain (0: the domain is free)
    .equ T_FRAME,       224
    .equ T_TOP,         512
    .equ FRAME_SIZE,    288
    .equ F_SP,          248                 // x0-x30 are at 8 * n; then SP_EL0, ELR, SPSR, ESR and FAR
    .equ F_ELR,         256
    .equ F_SPSR,        264
    .equ F_ESR,         272
    .equ F_FAR,         280

    .section .text

// void domains_init(void): builds the tables of every domain of every core, and each core's block (domain_tramp
// page: where it finds its arena, its tables and its pools). Once, at boot, by core 0, with the BSS zeroed. Keeps x19.
    .global domains_init
domains_init:
    mov     x15, #0                     // x15 = core
20: ldr     x9, =__text_end
    ldr     x8, =__rodata_end
    ldr     x7, =domain_tramp
    add     x7, x7, x15, lsl #12        // this core's tramp page ...
    lsr     x7, x7, #12                 // ... as a page number
    ldr     x10, =rt_stubs
    lsr     x10, x10, #12               // the page number of the runtime's entry points ...
    ldr     x11, =rt_gate               // ... and the page that stands in for it in a domain
    ldr     x6, =image_l3
    add     x6, x6, x15, lsl #13        // this core's image tables (8 KB each: the tramp page differs)
    mov     x0, #0                      // page index over 0 - 4 MB
1:  lsl     x1, x0, #12
    mov     x2, #0                      // default: not mapped (below the image, data and bss)
    cmp     x1, #KERNEL_START
    b.lo    4f
    cmp     x1, x9
    b.hs    2f
    ldr     x2, =D_CODE
    b       3f
2:  cmp     x1, x8
    b.hs    4f
    ldr     x2, =D_CONST
3:  orr     x2, x2, x1
4:  cmp     x0, x7
    b.ne    6f
    ldr     x2, =D_TRAMP
    orr     x2, x2, x1
6:  cmp     x0, x10
    b.ne    5f
    ldr     x2, =D_CODE
    orr     x2, x2, x11                 // the stubs' address, answered by the gate page
5:  str     x2, [x6, x0, lsl #3]
    add     x0, x0, #1
    cmp     x0, #1024
    b.lo    1b

    // each domain: L1 -> L2 -> (image L3 for 0 - 2 MB and 2 - 4 MB, its own L3 for its pool)
    ldr     x5, =domain_l1
    mov     x0, #(12 << 12)
    madd    x5, x15, x0, x5             // this core's array of tables
    mov     x4, #1                      // x4 = domain number
10: sub     x0, x4, #1
    mov     x16, #NDOMAINS
    madd    x16, x15, x16, x0           // 3 * core + d - 1: the number of the pool
    add     x1, x5, x0, lsl #12         // L1 of this domain
    add     x2, x1, #(NDOMAINS << 12)   // L2 (the tables of the same kind are together: L1s, L2s, L3s)
    add     x3, x2, #(NDOMAINS << 12)   // the pool's L3
    orr     x9, x2, #D_TABLE
    str     x9, [x1]                    // L1[0] -> L2
    orr     x9, x6, #D_TABLE            // image L3, first half
    str     x9, [x2]
    add     x9, x6, #0x1000
    orr     x9, x9, #D_TABLE            // second half
    str     x9, [x2, #8]
    orr     x9, x3, #D_TABLE
    add     x10, x2, #(POOL_L2_FIRST * 8)
    str     x9, [x10, x16, lsl #3]      // L2[POOL_L2_FIRST + pool number] -> the pool's L3
    mov     x9, #POOL_BASE
    add     x9, x9, x16, lsl #21        // the pool's physical address
    mov     x12, #1                     // pages 1 - 511; page 0 stays unmapped
11: lsl     x13, x12, #12
    add     x13, x13, x9
    ldr     x14, =D_POOL
    cmp     x12, #CONTROL_PAGE
    b.ne    12f
    ldr     x14, =D_TRAMP               // the control page: EL1 only
12: orr     x13, x13, x14
    str     x13, [x3, x12, lsl #3]
    add     x12, x12, #1
    cmp     x12, #512
    b.lo    11b
    add     x4, x4, #1
    cmp     x4, #NDOMAINS
    b.ls    10b

    // this core's block
    ldr     x14, =domain_tramp
    add     x14, x14, x15, lsl #12
    str     x5, [x14, #T_L1]
    ldr     x0, =page_tables            // Raven's own TTBR0 (ASID 0), kept where the exception entry can find it
    str     x0, [x14, #T_KTTBR]
    mov     x0, #POOL_BASE
    mov     x1, #(NDOMAINS << 21)
    madd    x0, x15, x1, x0
    str     x0, [x14, #T_POOL0]
    ldr     x0, =actor_arena
    add     x0, x0, x15, lsl #16        // 64 KB of arena a core
    str     x0, [x14, #T_ARENA]
    add     x15, x15, #1
    cmp     x15, #NCORES
    b.lo    20b
    ret

// u64 domain_map_device_of(core, d, address): maps the 4 KB page at `address` (a peripheral's registers, page aligned)
// into domain d of core `core`, read/write at EL0, as Device memory, at the same virtual address (so an `Mmio` over it
// works unchanged). A domain has room for the pages of one 2 MB block of the peripherals (one device L3 table; the UART
// and the GPIO are in the same block). Returns 0, 1 if `address` is not in the peripherals, 2 if the domain already has
// pages in another block. Raven calls it before the domain's actor starts. A mapping is undone when the actor ends
// (domain_unmap_devices_of, decision 197); nothing here invalidates the TLB, because a translation that faulted is not cached.
    .global domain_map_device_of
domain_map_device_of:
    ldr     x3, =domain_l1
    mov     x4, #(12 << 12)
    madd    x3, x0, x4, x3              // core's tables
    sub     x4, x1, #1
    add     x3, x3, x4, lsl #12         // L1 of domain d
    add     x4, x3, #(NDOMAINS << 12)   // its L2
    add     x5, x4, #(6 << 12)          // its device L3: after the 3 L2 and the 3 pool L3 tables (= L1 + 9 pages)
    lsr     x6, x2, #21                 // the 2 MB block
    cmp     x6, #DEVICE_FIRST
    b.lo    8f
    cmp     x6, #DEVICE_LAST
    b.hi    8f
    and     x7, x2, #0xfff
    cbnz    x7, 8f                      // page aligned
    mov     x7, #DEVICE_FIRST
1:  cmp     x7, x6
    b.eq    2f
    ldr     x8, [x4, x7, lsl #3]
    cbnz    x8, 9f                      // another block of the peripherals is in use
2:  add     x7, x7, #1
    cmp     x7, #511
    b.ls    1b
    orr     x8, x5, #D_TABLE
    str     x8, [x4, x6, lsl #3]        // L2[block] -> the device L3
    ldr     x8, =D_DEVICE
    orr     x8, x8, x2
    ubfx    x7, x2, #12, #9             // the page's index in its block
    str     x8, [x5, x7, lsl #3]
    dsb     ishst                       // the walker (and any other core) sees the tables
    mov     x0, #0
    ret
8:  mov     x0, #1
    ret
9:  mov     x0, #2
    ret

// void domain_unmap_devices_of(core, d): takes the peripherals' registers away from domain d of core `core` (decision 197): its
// L2 entries for the peripherals and its device L3 table are cleared, and then every cached translation of its ASID is
// dropped on every core (`tlbi aside1is`, the `dsb` that completes it and an `isb`): without that a core that used the domain
// before could go on reaching a register through a translation it kept. Raven calls it when the domain's actor has ended and
// before the domain is given to another. (QEMU's TLB is flushed on every write of TTBR0 and cannot show the difference: this
// is hardware.md item 27.)
    .global domain_unmap_devices_of
domain_unmap_devices_of:
    ldr     x3, =domain_l1
    mov     x4, #(12 << 12)
    madd    x3, x0, x4, x3              // core's tables
    sub     x4, x1, #1
    add     x3, x3, x4, lsl #12         // L1 of domain d
    add     x4, x3, #(NDOMAINS << 12)   // its L2
    add     x5, x4, #(6 << 12)          // its device L3
    mov     x6, #DEVICE_FIRST           // L2 entries 504 to 511 are the peripherals
1:  str     xzr, [x4, x6, lsl #3]
    add     x6, x6, #1
    cmp     x6, #512
    b.lo    1b
    mov     x6, #0
2:  str     xzr, [x5, x6, lsl #3]       // the device L3: 512 entries
    add     x6, x6, #1
    cmp     x6, #512
    b.lo    2b
    dsb     ishst                       // the tables are written before the translations are dropped
    lsl     x1, x1, #48                 // the ASID is the domain number, in bits 63 to 48 of the operand
    tlbi    aside1is, x1
    dsb     ish                         // done on every core
    isb
    ret

// u64 domain_turn_address(void): where the actors' runtime of a domain starts (domain_runtime.rook, decision 203), the entry that
// Raven gives domain_enter for a turn of a domain.
    .global domain_turn_address
domain_turn_address:
    adrp    x0, domain_turn
    add     x0, x0, :lo12:domain_turn
    ret

// void domain_pool_page_el1(core, d, page): makes page `page` of domain d's pool (on core `core`) a page that only EL1 reaches,
// like the control page: it is where a later actor of the domain keeps its header and mailbox (decision 201). The domain's
// translations are dropped on every core (as in domain_unmap_devices_of) before this returns, so the domain no longer reaches it.
    .global domain_pool_page_el1
domain_pool_page_el1:
    ldr     x3, =domain_l1
    mov     x4, #(12 << 12)
    madd    x3, x0, x4, x3              // core's tables
    sub     x4, x1, #1
    add     x3, x3, x4, lsl #12         // L1 of domain d
    add     x3, x3, #(6 << 12)          // its pool's L3: after the 3 L1 and the 3 L2 tables
    mov     x5, #NDOMAINS
    madd    x5, x0, x5, x1
    sub     x5, x5, #1                  // the number of the pool
    mov     x6, #POOL_BASE
    add     x6, x6, x5, lsl #21         // the pool's physical address
    add     x6, x6, x2, lsl #12         // the page's
    ldr     x7, =D_TRAMP
    orr     x7, x7, x6
    str     x7, [x3, x2, lsl #3]
    dsb     ishst
    lsl     x1, x1, #48                 // the ASID is the domain number
    tlbi    aside1is, x1
    dsb     ish
    isb
    ret

// void domain_reset_pool_map(core, d): puts the pool of domain d (on core `core`) back as it is when the domain is made: every
// page read/write at EL0 except the control page (page 16), which only EL1 reaches. Pages made EL1-only by
// domain_pool_page_el1 are ordinary again; the domain's translations are dropped on every core.
    .global domain_reset_pool_map
domain_reset_pool_map:
    ldr     x3, =domain_l1
    mov     x4, #(12 << 12)
    madd    x3, x0, x4, x3
    sub     x4, x1, #1
    add     x3, x3, x4, lsl #12
    add     x3, x3, #(6 << 12)          // the pool's L3
    mov     x5, #NDOMAINS
    madd    x5, x0, x5, x1
    sub     x5, x5, #1
    mov     x6, #POOL_BASE
    add     x6, x6, x5, lsl #21         // the pool's physical address
    mov     x9, #1                      // pages 1 to 511; page 0 stays unmapped
1:  lsl     x10, x9, #12
    add     x10, x10, x6
    ldr     x11, =D_POOL
    cmp     x9, #CONTROL_PAGE
    b.ne    2f
    ldr     x11, =D_TRAMP               // the control page: EL1 only
2:  orr     x10, x10, x11
    str     x10, [x3, x9, lsl #3]
    add     x9, x9, #1
    cmp     x9, #512
    b.lo    1b
    dsb     ishst
    lsl     x1, x1, #48
    tlbi    aside1is, x1
    dsb     ish
    isb
    ret

// u64 domain_actor(d) / void domain_set_actor(d, actor): the actor that lives in domain d (0: free). Raven's
// record of which domains are in use; it is kept here, out of the domains' reach.
    .global domain_actor
domain_actor:
    mrs     x1, tpidr_el1
    add     x1, x1, #(T_ACTORS - 8)
    ldr     x0, [x1, x0, lsl #3]
    ret

    .global domain_set_actor
domain_set_actor:
    mrs     x2, tpidr_el1
    add     x2, x2, #(T_ACTORS - 8)
    str     x1, [x2, x0, lsl #3]
    ret

// u64 domain_pool_base(d): the physical address of domain d's pool (identity mapped for Raven)
    .global domain_pool_base
domain_pool_base:
    sub     x0, x0, #1
    mrs     x1, tpidr_el1
    ldr     x1, [x1, #T_POOL0]          // this core's pools
    add     x0, x1, x0, lsl #21
    ret

// void domain_wipe(d): zeroes domain d's pool (2 MB). Raven does this before a domain starts afresh.
    .global domain_wipe
domain_wipe:
    sub     x0, x0, #1
    mrs     x1, tpidr_el1
    ldr     x1, [x1, #T_POOL0]
    add     x1, x1, x0, lsl #21
    mov     x2, #0x200000
    add     x2, x1, x2
1:  stp     xzr, xzr, [x1], #16
    cmp     x1, x2
    b.lo    1b
    ret

// void domain_wipe_data(d): zeroes what a domain has made of its pool, the stack and the data (not the guard, which
// is not mapped, and not the control page, where Raven keeps the actor's header and mailbox). A domain restarts from
// nothing: whatever a failed domain left in its memory is gone.
    .global domain_wipe_data
domain_wipe_data:
    sub     x0, x0, #1
    mrs     x1, tpidr_el1
    ldr     x1, [x1, #T_POOL0]
    add     x1, x1, x0, lsl #21
    add     x2, x1, #STACK_TOP          // the stack: [pool + 4 KB, pool + 64 KB)
    add     x1, x1, #0x1000
1:  stp     xzr, xzr, [x1], #16
    cmp     x1, x2
    b.lo    1b
    sub     x1, x2, #STACK_TOP          // back to the pool's start
    add     x1, x1, #0x11000            // the data: [pool + 68 KB, pool + 2 MB)
    sub     x2, x2, #STACK_TOP
    mov     x3, #0x200000
    add     x2, x2, x3
2:  stp     xzr, xzr, [x1], #16
    cmp     x1, x2
    b.lo    2b
    ret

// Saves Raven's callee-saved registers and sp where an exception from EL0 will find them: after this, a
// return to our caller is made by leave_domain. Leaves x9 = domain_tramp.
    .macro save_kernel
    mrs     x9, tpidr_el1
    stp     x19, x20, [x9, #0]
    stp     x21, x22, [x9, #16]
    stp     x23, x24, [x9, #32]
    stp     x25, x26, [x9, #48]
    stp     x27, x28, [x9, #64]
    stp     x29, x30, [x9, #80]
    mov     x10, sp
    str     x10, [x9, #T_KSP]
    mrs     x10, daif                   // an exception from EL0 masks interrupts: Raven gets its own mask back
    str     x10, [x9, #T_DAIF]
    .endm

// void domain_budget_begin(void) / domain_budget_end(void): around timer_arm ... timer_disarm for a handler that runs
// in a domain. While it is on, a budget timer that fires at EL1 (Raven is serving the domain, or has not entered it
// yet) is noted, not treated as the overrun of a protected call (vectors.s); the next domain_enter or domain_resume
// then stops the domain with REASON_TIMEOUT instead of running it.
    .global domain_budget_begin
domain_budget_begin:
    mrs     x0, tpidr_el1
    mov     x1, #1
    str     x1, [x0, #T_RUNNING]
    str     xzr, [x0, #T_TIMED_OUT]
    ret

    .global domain_budget_end
domain_budget_end:
    mrs     x0, tpidr_el1
    str     xzr, [x0, #T_RUNNING]
    str     xzr, [x0, #T_TIMED_OUT]
    ret

// u64 domain_timed_out(void): 1 once the budget timer has fired at EL1 during a domain handler's budget (for tests,
// which wait for it).
    .global domain_timed_out
domain_timed_out:
    mrs     x0, tpidr_el1
    ldr     x0, [x0, #T_TIMED_OUT]
    ret

// u64 domain_enter(d, entry, a0, a1, a2): starts domain d at `entry` at EL0 with x0-x2 = a0-a2, every other
// register zero, and x30 pointing at a stub that ends the handler with `svc #0`: so the entry may be a function
// that returns. Returns why the domain stopped (REASON_*).
    .global domain_enter
domain_enter:
    save_kernel
    ldr     x10, [x9, #T_TIMED_OUT]
    cbnz    x10, timed_out_before
    sub     x11, x0, #1
    ldr     x12, [x9, #T_L1]
    add     x12, x12, x11, lsl #12
    orr     x12, x12, x0, lsl #48       // TTBR0: the L1 table, the domain number as the ASID
    str     x12, [x9, #T_CURTTBR]
    add     x12, x9, #T_FRAME
    mov     x13, x12
    .rept   18                          // zero the frame: 288 bytes
    stp     xzr, xzr, [x13], #16
    .endr
    stp     x2, x3, [x12, #0]           // x0, x1
    str     x4, [x12, #16]              // x2
    ldr     x13, =domain_return_stub
    str     x13, [x12, #240]            // x30
    ldr     x13, [x9, #T_POOL0]
    add     x13, x13, x11, lsl #21
    add     x13, x13, #STACK_TOP
    str     x13, [x12, #F_SP]
    str     x1, [x12, #F_ELR]
    mov     x13, #0x40                  // EL0t, IRQ and SError unmasked (the budget timer must be able to fire; an SError fails
    str     x13, [x12, #F_SPSR]         // the domain, domain_serror), FIQ masked: Raven uses none (decision 217)
    b       resume_current

// u64 domain_resume(result): continues a domain that stopped with REASON_CALL, with `result` in its x0.
    .global domain_resume
domain_resume:
    save_kernel
    ldr     x10, [x9, #T_TIMED_OUT]
    cbnz    x10, timed_out_before
    str     x0, [x9, #(T_FRAME + 0)]
    b       resume_current

// The budget ran out while Raven was at work: the domain is stopped without running (again).
timed_out_before:
    str     xzr, [x9, #T_TIMED_OUT]
    mov     x0, #REASON_TIMEOUT
    b       leave_domain

// Puts the running domain's table and registers back and returns to EL0. SP_EL1 ends on the top of the tramp
// page, where the next exception from EL0 will start.
resume_current:
    msr     daifset, #0xf               // No exception may land from here to the eret: it would overwrite ELR_EL1 and
                                        // SPSR_EL1 (the eret would go back into this code) and push onto the frame.
                                        // A timer that fires meanwhile waits, and is taken at EL0 after the eret.
    mrs     x9, tpidr_el1
    ldr     x10, [x9, #T_CURTTBR]
    msr     ttbr0_el1, x10
    isb
    add     x11, x9, #T_FRAME
    mov     sp, x11
    ldr     x0, [sp, #F_SP]
    msr     sp_el0, x0
    ldp     x0, x1, [sp, #F_ELR]        // ELR and SPSR
    msr     elr_el1, x0
    msr     spsr_el1, x1
    ldp     x0, x1, [sp, #0]
    ldp     x2, x3, [sp, #16]
    ldp     x4, x5, [sp, #32]
    ldp     x6, x7, [sp, #48]
    ldp     x8, x9, [sp, #64]
    ldp     x10, x11, [sp, #80]
    ldp     x12, x13, [sp, #96]
    ldp     x14, x15, [sp, #112]
    ldp     x16, x17, [sp, #128]
    ldp     x18, x19, [sp, #144]
    ldp     x20, x21, [sp, #160]
    ldp     x22, x23, [sp, #176]
    ldp     x24, x25, [sp, #192]
    ldp     x26, x27, [sp, #208]
    ldp     x28, x29, [sp, #224]
    ldr     x30, [sp, #240]
    add     sp, sp, #FRAME_SIZE
    eret

// Back to Raven: restores its registers and returns, with x0 = the reason, to whoever called domain_enter or
// domain_resume. Raven's table is already in use.
leave_domain:
    mrs     x9, tpidr_el1
    ldp     x19, x20, [x9, #0]
    ldp     x21, x22, [x9, #16]
    ldp     x23, x24, [x9, #32]
    ldp     x25, x26, [x9, #48]
    ldp     x27, x28, [x9, #64]
    ldp     x29, x30, [x9, #80]
    ldr     x10, [x9, #T_KSP]
    mov     sp, x10
    ldr     x10, [x9, #T_DAIF]
    msr     daif, x10
    ret

// The first thing an exception from EL0 does: SP_EL1 is on domain_tramp, so save EL0's registers there, then
// use Raven's table. (Uses only registers it has saved.)
    .macro save_user
    sub     sp, sp, #FRAME_SIZE
    stp     x0, x1, [sp, #0]
    stp     x2, x3, [sp, #16]
    stp     x4, x5, [sp, #32]
    stp     x6, x7, [sp, #48]
    stp     x8, x9, [sp, #64]
    stp     x10, x11, [sp, #80]
    stp     x12, x13, [sp, #96]
    stp     x14, x15, [sp, #112]
    stp     x16, x17, [sp, #128]
    stp     x18, x19, [sp, #144]
    stp     x20, x21, [sp, #160]
    stp     x22, x23, [sp, #176]
    stp     x24, x25, [sp, #192]
    stp     x26, x27, [sp, #208]
    stp     x28, x29, [sp, #224]
    str     x30, [sp, #240]
    mrs     x0, sp_el0
    str     x0, [sp, #F_SP]
    mrs     x0, elr_el1
    mrs     x1, spsr_el1
    stp     x0, x1, [sp, #F_ELR]
    mrs     x0, esr_el1
    mrs     x1, far_el1
    stp     x0, x1, [sp, #F_ESR]
    mrs     x0, tpidr_el1
    ldr     x1, [x0, #T_KTTBR]
    msr     ttbr0_el1, x1
    isb
    .endm

// Synchronous exception from EL0 (vector 8): `svc #0` ends a handler, `svc #n` is a request, anything else is
// the domain doing what its table or its rights do not allow.
    .global domain_sync
domain_sync:
    save_user
    ldr     x1, [sp, #F_ESR]
    lsr     x2, x1, #26                 // the exception class
    cmp     x2, #0x15                   // SVC from AArch64
    b.ne    fault
    ands    x1, x1, #0xffff             // the svc number
    mov     x0, #REASON_DONE
    b.eq    leave_domain
    mov     x0, #REASON_CALL
    b       leave_domain
fault:
    mov     x0, #REASON_FAULT
    b       leave_domain

// IRQ from EL0 (vector 9): the budget timer ends the run; any other interrupt is noted for the scheduler, as
// at EL1 (vectors.s), and the domain goes on.
    .global domain_irq
domain_irq:
    save_user
    mrs     x1, cntp_ctl_el0
    tbz     x1, #0, 1f                  // ENABLE and ISTATUS: armed and due (ISTATUS alone is UNKNOWN when disarmed, decision 217)
    tbz     x1, #2, 1f
    msr     cntp_ctl_el0, xzr           // disarm
    isb
    mov     x0, #REASON_TIMEOUT
    b       leave_domain
1:  mrs     x2, mpidr_el1               // a record for this core in a ring (mailbox 0, decision 183): clear it, the domain goes on
    and     x2, x2, #3
    lsl     x2, x2, #2
    ldr     x0, =CORE0_IRQ_SOURCE       // + 4 * core
    ldr     w1, [x0, x2]
    tbz     w1, #4, 3f
    ldr     x0, =CORE0_MBOX0_CLEAR      // + 16 * core
    lsl     x2, x2, #2
    mov     w1, #-1
    str     w1, [x0, x2]
.ifdef ROOK_TEST
    ldr     x0, =test_mailbox_counts    // the test builds count each core's mailbox interrupts (decision 224), read by
    add     x0, x0, x2, lsr #1          // test_mailbox_interrupts (kernel/test/print.s): this core's word, 8 * core on
    ldr     x1, [x0]                    // (x2 is 16 * core); only this core writes it
    add     x1, x1, #1
    str     x1, [x0]
.endif
    b       resume_current
3:  ldr     x0, =IRQ_PENDING_2          // sources 32 to 63
    ldr     w1, [x0]
    cbz     w1, 2f
    ldr     x2, =IRQ_DISABLE_2          // switch off what fired
    str     w1, [x2]
    mrs     x2, tpidr_el1
    ldr     x2, [x2, #T_ARENA]
    ldr     x3, [x2, #48]
    orr     x3, x3, x1
    str     x3, [x2, #48]
    b       resume_current
2:  b       resume_current              // nothing pending: the source withdrew before we looked (decision 183): go on

// SError from EL0 (vector 11): an asynchronous abort while a domain ran, such as a device access of its driver that the bus
// refused. It is the domain's: it fails (REASON_FAULT, "domain N faulted"), and the core goes on, instead of halting in
// exception_report as it did (decision 217). An SError at EL1 is Raven's and still halts.
    .global domain_serror
domain_serror:
    save_user
    mov     x0, #REASON_FAULT
    b       leave_domain

// What the stub at the end of a handler does: `svc #0`.
    .global domain_return_stub
domain_return_stub:
    svc     #0

// What the last stop was, for Raven. The registers are those saved at the stop.
    .global domain_tramp_address     // u64: where Raven keeps a stopped domain's registers (EL1 only)
domain_tramp_address:
    mrs     x0, tpidr_el1
    ret

    .global domain_call_number
domain_call_number:                     // u64: the svc number of a REASON_CALL
    mrs     x0, tpidr_el1
    ldr     x0, [x0, #(T_FRAME + F_ESR)]
    and     x0, x0, #0xffff
    ret

    .global domain_saved_x           // u64 domain_saved_x(n): EL0's register xn at the stop (n 0-30)
domain_saved_x:
    mrs     x1, tpidr_el1
    add     x1, x1, #T_FRAME
    ldr     x0, [x1, x0, lsl #3]
    ret

    .global image_rodata_end         // u64: the end of the kernel's constants (they begin at image_rodata_start)
image_rodata_end:
    ldr     x0, =__rodata_end
    ret

    .global domain_fault_esr         // u64: ESR_EL1 at the stop
domain_fault_esr:
    mrs     x0, tpidr_el1
    ldr     x0, [x0, #(T_FRAME + F_ESR)]
    ret

    .global domain_fault_far         // u64: FAR_EL1 at the stop (the address of a data or instruction abort)
domain_fault_far:
    mrs     x0, tpidr_el1
    ldr     x0, [x0, #(T_FRAME + F_FAR)]
    ret

    .global domain_fault_elr         // u64: where EL0 was (ELR_EL1)
domain_fault_elr:
    mrs     x0, tpidr_el1
    ldr     x0, [x0, #(T_FRAME + F_ELR)]
    ret

    .section .bss
    .balign 4096
    .global domain_tramp
domain_tramp:                           // a page for each core (see the layout above); EL1 only, in every domain's table
    .space  NCORES * 4096
domain_l1:                              // for each core: NDOMAINS L1 tables, NDOMAINS L2 tables, NDOMAINS pool L3 tables,
    .space  NCORES * 12 * 4096          // NDOMAINS device L3 tables (empty until domain_map_device_of fills one)
image_l3:                               // for each core, the image as a domain sees it: 2 tables cover 0 - 4 MB
    .space  NCORES * 2 * 4096
