# A handheld: CorvOS on the ESP32-S31 (proposal)

**State: a proposal (decision 230). Nothing here is built, and nothing changes the
portability plan until the owner settles the decisions in section 6.**

## 1. The goal

A pocket device, mostly text, that runs for days on a battery: a programmable
calculator with a command line. Programs are written and run on the device itself, and
small tools are scripted together. The first version syncs with a computer over USB;
Wi-Fi comes later.

- **Board:** Waveshare ESP32-S31-Zero (28 × 18 mm; 16 or 32 MB PSRAM, 16 or 32 MB flash).
- **Screen:** memory-in-pixel LCD on SPI: it holds its picture with next to no current.
- **Keyboard:** to be chosen (a key matrix on GPIOs, or a keyboard controller on I2C).
- **Battery:** a LiPo cell; about 1000 mAh is the size the numbers below assume.

## 2. Why this chip

CorvOS protects actors by running each `separate` actor in a domain: user mode, with
its own page tables (milestone 6). The ESP32-S31 has what that needs, with sleep
currents measured in microamps (datasheet v0.6, preliminary):

| Feature | ESP32-S31 | What CorvOS uses it for |
|---|---|---|
| CPU | two RV32IMAFC cores at up to 320 MHz, plus a 40 MHz low-power RV32IMAC core | a core per scheduler, as on the Pi |
| Privilege modes | machine, supervisor, user | Raven in supervisor mode, domains in user mode |
| Address translation | Sv32 (two-level page tables, 4 KB pages, 4 MB megapages) | each domain's map |
| Protection | 32 PMP and 16 PMA regions | Raven's own memory, below the page tables |
| Atomics | the A extension | the rings between cores |
| Interrupts | CLINT and CLIC, an interrupt matrix | interrupts as messages, a core waking another |
| Time | a 52-bit system timer | the counter and the handler budget |
| Memory | 512 KB HP SRAM, 32 KB LP SRAM, PSRAM in the package | arenas, pools, the compiler (section 4) |
| USB | a USB Serial/JTAG controller (a fixed-function serial port), and a USB 2.0 OTG port | sync and the console (section 5); flashing and a debugger on the same cable |

The chip's radio is never switched on, and nothing of Espressif's is linked in: the
sleep figures below are with the radio off.

## 3. The power budget

From the datasheet's tables (3.3 V):

| State | Current | What is kept |
|---|---|---|
| Both cores waiting (`wfi`), 320 MHz | 25 mA | everything |
| Both cores waiting, 40 MHz | 13 mA | everything |
| Light sleep | 0.05 mA | the 512 KB HP SRAM |
| Light sleep, PSRAM kept | about 0.22 mA, plus the PSRAM's own | SRAM and PSRAM |
| Deep sleep | 0.012 mA | only the 32 KB LP SRAM |

Three days on 1000 mAh is an average of about 14 mA, so "days" is met even by an
awake core at 40 MHz. The plan is better than that:

- **Raven sleeps the chip when nothing can run.** An actor system knows exactly when
  every mailbox is empty and only a timer or an interrupt is left. Where Raven now
  executes `wfi`, it puts the chip in light sleep instead, and a key or a timer wakes it.
  Between keystrokes the device draws a fraction of a milliamp, so standby lasts weeks.
- **The PSRAM stays powered** in the first version: 0.2 mA is small against the budget,
  and keeping it means nothing has to be saved before sleeping.
- **Deep sleep, and saving actors' state through it, is later research**, not needed for
  days of use.

What the board adds (its regulator, LED and USB parts) is not in these figures; it is
the first thing to measure on the real board.

## 4. Writing and running programs on the device

This needs four things CorvOS does not have yet:

1. **A shell.** Each tool is an actor; a pipe between tools is a stream of messages, as
   `stream.rook` and `ByteSink` already are. The shape of a pipe is decision H3.
2. **Storage** in flash, for programs and notes (decision H4).
3. **Loading a program while running.** Today an image is built whole. A program built on
   the device runs in a domain of its own, so a fault in it restarts it, not the device
   (decision H5).
4. **The compiler on the device.** The self-hosted compiler is 10,600 lines of Rook; on
   AArch64 its images are about 720 KB. It runs from PSRAM, only while compiling. How
   much working memory it needs on a real program is not yet measured: that comes first.

## 5. Sync over USB first, Wi-Fi later

- **USB:** the USB Serial/JTAG controller appears to a computer as a standard serial port
  (CDC-ACM, 12 Mbit/s), with no driver on the computer and no USB stack in CorvOS: to
  Raven it is a byte device, like the UART it uses now. Sync is an actor on the device
  and a host tool in `tools/`, speaking a small protocol over that byte stream. It syncs
  while plugged in, so it costs no battery. Both halves can be built and tested now, on
  the Pi image in QEMU over its UART.
- **Wi-Fi (later):** a separate Wi-Fi module on SPI or UART that runs its own firmware.
  CorvOS sends it commands and can cut its power completely. Espressif's on-chip radio
  needs their closed driver running on the main cores, which principle 7 rules out.
  Wi-Fi draws about 110 mA listening and up to about 300 mA sending, so it is switched on
  only to sync.

## 6. Decisions for the owner

### H1. The route: port to RV32 instead of RV64 first

The portability plan prepares a first port to RV64 on QEMU's `virt` machine (Sv39).
For the handheld, the first port would be **RV32 on QEMU's `virt` machine**
(`qemu-system-riscv32 -M virt`: Sv32 and supervisor mode, as on the S31), so the whole
test suite keeps running in CI; only the S31 board layer is tested by hand. Phases 3 and 4
of the plan are unchanged; what changes is the target its last section names
(`target_riscv32`, Sv32), and H2 comes before the port.

**Recommended.** RV64 would come later, if at all.

### H2. Addresses on a 32-bit machine (a language question)

Rook has no pointer-sized type: an address is a `u64`, and Raven's Rook code uses `u64`
about 900 times, most of them addresses, offsets and sizes. On RV32 a register holds 32
bits. Three ways, shown on lines 430 and 324 of `raven/trusted/mailbox.rook`:

**A. Rook unchanged; the RV32 backend keeps each `u64` in a pair of registers.**

```rook
// unchanged, on every target
pr_index: u64 = (pr_address - domain_pools_start()) shr POOL_SHIFT
```

Every program carries over untouched. But every address costs two registers and two
to four instructions per operation, unseen in the source (against principle 8, costs
are visible), and the trusted code doubles its address arithmetic.

**B. A new pointer-sized type, `uword`: 64 bits on AArch64, 32 on RV32.**

```rook
pr_index: uword = (pr_address - domain_pools_start()) shr POOL_SHIFT
rd_generation: u64 = next_place_generation(rd_core, rd_domain)   // stays u64: a count, not an address
```

Addresses cost one register on each target. But it adds a type whose size depends on
the target (against principle 6, few concepts, and principle 4: the same program means
two things), and each of the ~900 uses must be sorted into address or number.

**C. An address is a `u32` on every target.**

```rook
pr_index: u32 = (pr_address - domain_pools_start()) shr POOL_SHIFT
rd_generation: u64 = next_place_generation(rd_core, rd_domain)   // stays u64
```

One meaning everywhere: no type that changes with the target, and a 32-bit operation
is one instruction on both AArch64 and RV32. It matches what CorvOS already does: an
actor reference is an address in its low 32 bits and a generation in its high 32
(decision 197), and every supported board has 512 MB. It caps memory at 4 GB on every
target, and it changes the AArch64 images (a step of its own, proved by tests, not by
byte-identity).

**Recommended: C** (principles 6 and 8; derived, open to review). Settling it opens a
Rook design step, with its own samples, before anything is built.

### Later decisions (each comes with code samples when its step starts)

- **H3. The shape of a pipe:** bytes (`byte(b: u8)` and `end()`, as Unix pipes), or typed
  items (`ItemSink<Line>`), or both.
- **H4. Storage:** how files live in flash, and how a program is given authority over
  some of them (a capability per file or directory, as everything else in CorvOS).
- **H5. Loading a program while running:** how code built on the device is put in a
  domain and started, and what it may hold.

## 7. To confirm before any port work depends on it

1. **The page tables reach the PSRAM.** The datasheet says Sv32, not whether it maps
   PSRAM (which is reached through a cache). If it does not, domains live in the 512 KB
   SRAM. The Technical Reference Manual settles it.
2. **The Zero's USB-C goes to the USB Serial/JTAG controller**, not the OTG port. If it
   goes to the OTG port, USB sync needs a USB stack. Waveshare's schematic settles it.
3. **Booting a bare image:** the ROM bootloader's image format, and the watchdogs it
   leaves running.
4. **The board's own current** in light sleep (regulator, LED, USB parts), and whether
   it charges a LiPo.
5. **The figures themselves:** the datasheet is preliminary (v0.6), and Espressif's own
   SDK supports the chip only as a preview target.

## 8. The route, once H1 and H2 are settled

1. Phases 3 and 4 of the portability plan (unchanged).
2. On the Pi, in QEMU, tested in CI: storage, the shell, and sync with its host tool.
3. The Rook step for H2.
4. RV32 on QEMU's `virt` machine: the whole test suite runs there.
5. The ESP32-S31-Zero: boot, UART and USB serial, the timer, interrupts, two cores, light
   sleep; then the screen and keyboard.
6. The compiler on the device, then loading programs (H5).
7. Wi-Fi through a separate module.
