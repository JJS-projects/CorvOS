# A handheld: CorvOS on the ESP32-S31 (proposal)

**State: a proposal (decision 230); its route is settled (decision 231): RV64 first, then
RV32, with Rook unchanged. Nothing here is built.**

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

## 6. Decisions

### Settled by the owner (decision 231)

**H1. RV64 first, then RV32, sharing one RISC-V backend.** The first port is the one the
portability plan prepares: RV64 on QEMU's `virt` machine (Sv39), where Rook's `u64` fits a
register, so the port has only the instruction set to get right. RV32 on QEMU's `virt`
machine (`qemu-system-riscv32 -M virt`: Sv32 and supervisor mode, as on the S31) follows,
adding the register pairs of H2 and Sv32. RISC-V's traps, privilege modes, interrupts and
atomics are the same at both widths, so the second step is mostly those two. Both run the
whole test suite in CI; only the S31 board layer is tested by hand. *Weighed against:* RV32
first, the shorter path to the device, but its first port would do two hard things at once,
and a failing test could be either.

**H2. `u64` in register pairs on RV32; Rook does not change.** An address stays a `u64`.
On RV32 the backend keeps each `u64` in two registers:

```rook
// raven/trusted/mailbox.rook line 430, unchanged on every target
pr_index: u64 = (pr_address - domain_pools_start()) shr POOL_SHIFT
```

*Why:* RV32 needs the pairs whatever is chosen, since time, the counter, generations and
reference words need 64 bits. Addresses are a small part of the `u64`s: about 240 of
Raven's trusted code's 1,061 mentions, and about 100 of the compiler's 1,545 (which uses
`u32` twice). Safe Rook never holds an address: a driver reaches its device through an
`Mmio` and offsets. So a pointer-sized `uword` (B) or a `u32` address (C) would change the
language and the trusted code for a fifth of the cost, and C would also change the AArch64
images, cap every target at 4 GB, and fill trusted code with conversions between `u32`
addresses and `u64` offsets. `u64` says 64 bits on every target, so its cost on a 32-bit
machine is visible in the type (principles 6, 8 and 9).

*The cost, to measure:* on RV32 a `u64` operation takes about two to five instructions
instead of one or two (an add with Rook's overflow check about five), and stored values
double. The RV32 step measures it under `ICOUNT` (deterministic counts), on compiling a
program and on handler times. If it is too slow, hot counts and indices are declared `u32`,
which Rook already has; B and C come back only with those numbers.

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

## 8. The route

1. Phases 3 and 4 of the portability plan (unchanged).
2. On the Pi, in QEMU, tested in CI: storage, the shell, and sync with its host tool.
3. RV64 on QEMU's `virt` machine (H1): the whole test suite runs there.
4. RV32 on QEMU's `virt` machine: `u64` in register pairs (H2) and Sv32; the suite runs
   there too, and the pairs' cost is measured.
5. The ESP32-S31-Zero: boot, UART and USB serial, the timer, interrupts, two cores, light
   sleep; then the screen and keyboard.
6. The compiler on the device, then loading programs (H5).
7. Wi-Fi through a separate module.
