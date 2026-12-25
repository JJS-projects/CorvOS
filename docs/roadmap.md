# Roadmap

Time budget: a few hours a week, so each milestone is meant to end in something
that runs and can be shown. The order puts the first real test of the security
hypothesis (milestone 4) before self-hosting, so the idea is tested as early as possible.

## 1. Boot and UART in QEMU

- AArch64 boot code in assembly: park three cores, set up a stack, drop to EL1.
- Exception vectors.
- Write "hello" over the UART.
- Run in QEMU `raspi3b`; scripts in `tools/`.

**Done when:** `make test` boots the kernel in QEMU, sees the UART output, and
checks that a deliberate fault is reported by the exception vectors.

## 2. Fledgling, the bootstrap compiler

- Python compiler in `bootstrap/` for a minimal subset of Rook: functions, integers,
  structs, pointers, `unsafe`.
- Own AArch64 code generation, linked with the milestone 1 boot code.
- Rewrite the UART output in Rook.

**Done when:** the UART hello is written in Rook and boots in QEMU.

## 2½. Hardening, before milestone 3

Milestone 2 has only ever run in QEMU, and Fledgling will build the self-hosted
compiler at milestone 5. This step makes both more trustworthy without real
hardware, in several small PRs (listed under *Progress*).

- **QEMU closer to the board.** Run the Rook tests on QEMU's `raspi3ap` (512 MB,
  like the Zero 2 W) as well as `raspi3b` (1 GB), and turn on QEMU's logging of
  accesses to unimplemented or misused devices (`-d unimp,guest_errors`), with
  any such report failing the test.
- **Compiler coverage.** Run the suite under a coverage tool, and add tests for
  the checker and code-generator paths no test reaches.
- **Differential testing.** Generate random arithmetic expressions over all eight
  integer types, compute the expected result (or panic) in Python, and compare
  with the compiled code running in QEMU.
- **Bring-up checklist** (`docs/hardware.md`): everything QEMU accepts that real
  hardware may not: `config.txt` (64-bit mode, PL011 on GPIO 14/15, the UART
  clock), the baud divisors, the transmit-FIFO wait QEMU can't exercise. Each is
  checked against the BCM2837 peripherals manual and known-working bare-metal
  projects.
- **A sign of life without serial.** Blink the activity LED from Rook, so a
  first boot on the board shows how far Raven got even without a serial adapter.
- **The serial test harness, ready for hardware.** Boot tests can read a serial
  port instead of QEMU's output; tested now with QEMU's serial on a
  pseudo-terminal, so the real board is a one-line swap later.

**Progress:**

1. *Test harness* (done): the Makefile rebuilds on change; tests run on `raspi3b`
   and `raspi3ap` and fail on QEMU device reports; `make coverage` reports the
   compiler lines no test reaches (93.0% at the start).
2. *Tests for those gaps* (done): coverage of the compiler is 99.4%, and `make coverage` now fails on any new gap.
3. *Differential testing* (done): `make difftest`, run in CI with a fixed seed.
4. *Bring-up checklist, activity LED and serial harness* (done): `docs/hardware.md`, `raven/led.rook`, and `CORVOS_SERIAL` in the test harness.

**Done when:** all of the above is merged and green in CI.

### Later: real hardware in CI

When a Pi Zero 2 W, a 3.3 V USB-serial adapter and a way to power-cycle the board
(a hub that `uhubctl` can switch, or a relay) are connected to a PC, that PC
becomes a self-hosted GitHub Actions runner. Each run powers the board off and
on, sends `kernel8.img` over USB with `rpiboot` (no SD card), and checks the
serial output with the same expectations as the QEMU tests. Because the
repository is public, the hardware job runs only for branches in this
repository, never for pull requests from forks, so nobody else can run code on
that PC.

## 3. Actors and messages

- `actor`, `spawn`, `new`, `on` handlers (each `lossy` or `reliable`, decision 112),
  bounded mailboxes.
- Scheduler in Raven (there is no separate runtime), on core 0 only, with Raven's
  tables written as one core's own (decision 111). Handlers run to completion, and a
  handler that exceeds its time budget is a failure (decision 121); until supervision
  exists, that is reported like a panic.
- Every send goes through Raven; a mailbox belongs to one core and is laid out so a
  same-domain fast path can be added later.
- Ownership and moves in the compiler; freezing plus refcounted frozen data.
- Measure the cost of a kernel-mediated send.

**Progress:**

1. *Actors that run* (3a, done): `actor`, `new`, `lossy` handlers, `spawn`, `self`,
   sends; mailboxes, run queue and `run_until_idle` in Raven.
2. *Reliable sends* (3b, done): `reliable on` handlers; a send to one returns `Sent` (`Delivered` or `MailboxFull`).
3. *Interfaces and `narrow`* (3c, done): `interface`, `actor Name: Interface`, `narrow(x, Interface)`; not yet generic.
4. *The echo demo* (3d, done): a polling `UartReader` and a `UartWriter` in
   `raven/pl011.rook`, an `Echo` between them, a harness that types into QEMU's serial
   input, and the cost per send measured on QEMU (not a real time).
5. *The handler time budget* (3e, done): the generic timer interrupts a handler that runs
   over 100 ms and Raven reports it by name and line.
6. *UART interrupts as messages* (3f, done): `Irq`, `irq.route(narrow(self, Interrupt))`, a
   `UartListener`, and a scheduler that sleeps when idle.
7. Ownership, in three steps (decisions 135 to 137):
   *4a* (done): `consume`, `iso` parameters and fields, move checking in the compiler.
   *4b* (done): handlers take `iso` and `val` structs and enums; up to 8 words are copied
   into the message. *4c*: `freeze`, reference-counted `val` data, and a pool for larger data.

**Done when:** two actors echo UART input to each other by message passing, and
the cost per send is measured.

## 4. Capability demo (first hypothesis test) — done

*Built in decisions 142 to 146: `docs/capabilities.md` is the written argument, with the
test for every route. Unforgeable references and the closed Raven modules were the
groundwork; the demo is `tests/rook/capability_demo.rook` and `capability_revoke.rook`.*

- Enforce unforgeable references in the compiler.
- A trusted actor holds the UART reference; an untrusted actor without it cannot
  write to the UART by any means the language allows.
- Attenuation and revocation via a proxy actor.

**Done when:** the demo runs, with a written argument for why the untrusted actor
cannot reach the UART.

## 5. Self-hosting — done

*Plan and stages: [self-hosting.md](self-hosting.md). Steps 5a (the hosted runner and test kind), 5b (the region allocator), 5c (the library the compiler needs), 5d (the compiler in Rook: lexer, parser, generics pass, checker, code generator), 5e (it compiles itself twice with identical output) and 5f (the kernel and the compiler programs are built by it) are built. Left over, not scheduled: building the test programs with the Rook compiler too (it needs a faster compiler run first) and retiring Fledgling.*

- Write the real compiler in Rook, in `compiler/`.
- It compiles itself, twice with identical output (5e, built: `selfhost/stage2`). Fledgling stays as the seed and the reference (decision 169); 5f (built, decision 170) builds the kernel and the compiler programs with it; the test programs stay on Fledgling.

**Done when:** the compiler rebuilds itself and the result is identical.

## 6. Protection domains and multicore

*Built so far: 6a (the MMU and caches on, decision 171), 6b-1 (`separate actor` in both compilers, decisions 172 and 173) and 6b-2a (domains run code at EL0, decision 174). Next: 6b-2b (a compiled `separate` actor runs in a domain), 6b-2c (a failing domain restarts as a unit), 6c (isolation tests), 6d (cores 1 to 3), 6e (the two-core demo, [milestone6.md](milestone6.md)).*

- MMU set up per domain; cross-domain messages are copied.
- Raven runs on all four cores, one copy per core (decision 111); each domain is
  given a core, and a send to another core is a cross-domain send.
- Decide on the same-domain fast path using the milestone 3 measurements.

**Done when:** actors in two domains talk across the boundary on multiple cores,
and a domain cannot read another's memory.

## 7. Drivers as actors, and supervision

*Steps 7a (restarts), 7b (`watch`), 7c (`stop`, `Gone`, `stopped`) and 7d (a supervisor in Rook, the demo, [fault-tolerance.md](fault-tolerance.md)) are built, and 7e (a device's registers mapped into a domain, decision 182). 7f (interrupts as messages to a domain on any core, decision 183) and 7g (the UART driver in its own domain, killed mid-use and restarted, decision 184). and 7h (the DMA window check and the interface, decision 185) and 7j (the DMA service, decision 189, tested on QEMU's DMA controller; moving data to and from a device waits for the first DMA device). Milestone 7's "done when" is met by 7g.*

- Interrupts delivered as messages to driver actors in their own domains.
- Supervision trees; a domain restarts as a unit. Supervisors are ordinary actors
  built from `watch`, restarts that keep references valid, and the spawner's
  authority to stop (decisions 117 to 120); the way a restart policy is written is
  decided here.
- Settle the DMA question (see design.md, section 9).

**Done when:** killing a driver domain mid-use restarts it and the system carries on.

## 8. Real hardware and write-up

- Boot on a real Pi Zero 2 W from an SD card.
- Write up what was learned against all four claims: security, fault tolerance,
  simplicity, concurrency safety.

## Proposed: a handheld

A battery-powered text device on the ESP32-S31, with a shell, programs written on the device and sync over USB:
[handheld.md](handheld.md) (decision 230). A proposal; its decisions are the owner's.

## What next (agreed ranking, milestone 8 and after)

A MoSCoW ranking of the options for the rest of the project, agreed with the owner (2026-11-14). The criterion: does the
research claim, and the write-up against the four claims, hold up without it? Anything that is only a performance or a
convenience gain counts against it. Decision 195 starts it.

**M, must have.** (1) Reclaimable actors and domains, by handle tables with generations (a handle is one word, an index and a
generation, so neither compiler changes). (2) Capacity limits that live in the capability (credits carried by a reference,
no sender identity needed). (3) Timers as messages (a `Timer` capability). Outside the list: boot the stages on the board
([tools/bringup-stages.py](../tools/bringup-stages.py)) and the final write-up ([writeup.md](writeup.md)).

**S, should have.** Raven schedules domains and the actor runtime moves into each domain (after the handle tables); real
revocation through the handle table (done in 10a, decision 207: `revoke(ref)`); model-checking the protocols between cores ([protocols.md](protocols.md), done as a
start); deterministic multicore scheduling in QEMU (`ICOUNT`, done); fault injection in the test harness (done: `inject_failures`);
a watchdog actor (after timers); bounce-buffer DMA; generics over actors (generic interfaces and actors done in 8f, decision 200).

**Plan of the domain work (decision 201; the scope and the `Domain` capability are the owner's).** 9a design and model (done); 9b (done, decision 202) several actors
in a domain, Raven still keeping the mailboxes: `Domain`, `new_domain`, `spawn ... in d`, `stop(d)`, the table, restart of a group, in both
compilers; 9c-1 (done, decision 203) the runtime inside the domain: the inbound ring, local mailboxes, a run queue, Raven scheduling domains; 9c-2 (done, decision 204) the fast path
for a send inside a domain and the measurement of it against a send across; 9d limits and write-up (9d-1 done, decision 205: the interrupt and the DMA service for a shared domain; 9d-2 done, decision 206: `spawn ... in d` from inside a domain; the write-up is done: docs/writeup.md, 9d-3). The domain work is finished; what it did not build is listed in the write-up.

**Plan of the portability work (decision 220; the scope and the thin emit layer are the owner's).** Prepares a later
RISC-V port (an instance of "a second QEMU target" below) so that it is mostly additive, without writing RISC-V code:
0 groundwork (in review: the plan, [porting-plan.md](porting-plan.md), and `tools/image-identity.py`); 1 a board layer; 2
the architecture contract ([porting.md](porting.md)) and no AArch64 names in Rook code; 3 a harness with a table of
architectures; 4 a thin emit layer in both compilers, whose operation list goes to the owner first. Every step is a
refactor: the built images stay byte for byte the same.

**C, could have.** Zero-copy `val` and `iso`; page-granular ownership; CPU time as a capability; typestate or session types;
effect annotations; declarative supervision trees; checkpoint and restore; message priorities; copy-on-write snapshots;
driver generation from register descriptions; per-core interrupt routing; a second QEMU target; trace viewer, audit log,
record and replay of messages, property-based compiler tests; incremental compilation and test impact analysis; publish-subscribe
as a library.

**W, won't have (this phase).** Remote references; hot code upgrade; persistent mailboxes; selective receive; cooperative
preemption points; work stealing and actor migration; attestation; power states; mitigations for speculation and side channels
(the write-up states the limit); a proof of the trusted core.

**Order.** (1) Test and verification infrastructure: done in 8a. (2) Timers as messages and the watchdog (done in 8b, decision 196: the API form was the owner's choice). (3) Handle tables with generations, modelled first (done in 8c, decision 197). (4) Quotas in the capability (done in 8d, decision 198: the language-level question went to the owner, who chose a library
proxy, `Metered`, over a counted reference kept by Raven). (5) Bounce-buffer DMA, generics over actors, and the decision on moving actor scheduling into the domains.
