# Quickstart for agents

Read this page first. It is enough to start; open the full docs only for what the
task touches (map at the bottom). `CLAUDE.md` has the rules that never change.

## State

- Milestones 1–4 are merged: boot, Fledgling (the Python bootstrap compiler in
  `bootstrap/fledgling/`), actors and Raven (`raven/`, trusted parts in `raven/trusted/`),
  ownership, imports, the capability demo.
- Milestone 7 (supervision): restarts (7a, decision 148), `watch` (7b, 149), `stop`/`Gone`/`stopped`
  (7c, 150) and a supervisor written in Rook (7d, 151; `tests/rook/supervisor_demo.rook`,
  `docs/fault-tolerance.md`) are done. 7e (decision 182): a `separate` actor whose `new` takes a `val Mmio` has those device pages mapped into its domain (`separate_device*`). 7f (decision 183): `Irq.route` to a `separate` actor on any core, core 0 wakes for ring records through its mailbox interrupt (`separate_interrupt*`). 7g (decision 184): the UART driver as a `separate` actor, killed mid-use and restarted (`separate_uart_driver`). 7h (decision 185): `dma_window` (raven/trusted/dma.rook) checks a DMA buffer named as an offset into a driver's pool; 7j (decision 189): `DmaService` copies inside a driver's pool through QEMU's DMA controller (`trusted/dma_copy`). Milestone 7 is complete.
- Milestone 8 (verification, timers, reclaiming): 8a (decision 195) the model checker, `ICOUNT`, fault injection; 8b (196) timers as messages and the watchdog; 8c (decision 197) **a reference is address (low 32 bits) plus generation (high 32); an ended actor's memory and a `separate` actor's domain are given back**: `actor_address(x)` is the address, `actor_reference(x)` (trusted code) the whole word, `self` calls `raven_self`; a stale reference is `Gone`/dropped/ignored (`actors_reuse`, `trusted/handle_*`, `separate_recycle*`); 8d (decision 198): a quota is a library proxy actor, `meter: Metered` (a `ByteSink` that forwards while a token bucket lasts and tells an `Overdrawn` owner once each time it runs out; `meter_flood`, `meter_refill`); 8e (decision 199): a DMA service stops being the authority of a driver that has ended; 9b (decision 202): `new_domain()`, `spawn X() in d`, `stop(d)`: several `separate` actors share a domain, a core and a restart (`domain_share`, `domain_places`, `domain_fail_together`, `domain_stop`, `domain_limits`, `domain_talk`, `domain_dma_window`); 9c-1 (decision 203): the actors' runtime is in the domain (`raven/trusted/domain_runtime.rook`, EL0): ring, mailboxes and run queue in the top of the pool, Raven counts and clamps (`domain_mailbox_full`, `domain_ended_not_run`, `domain_liar`); 10a (decision 207): `revoke(ref)` by the spawner cuts off every reference to an actor and returns a new one (`revoke_basic`, `revoke_not_spawner`, `revoke_domain`); 10b (decision 208): every number a domain gives Raven is bounded before Raven does arithmetic on it, so a lie fails the domain and never panics Raven (`domain_forged_spawn_words`, `domain_liar_restart`, `domain_liar_queue`); 10b (decision 209): the generation of an actor in a domain comes from one counter per domain slot that only grows, so a slot can be given back any number of times and an actor revoked any number of times (`domain_tenant_65536`, `domain_generations_used_up`, `revoke_many`); 10b (decision 210): a start that releases messages holds its domain, and an end counts only ring messages as finished (`domain_start_hold`, `domain_spawn_hold`, `domain_clear_fast`); 10b (decision 211): a domain is given back by its own core, asked by a record from core 0 (`domain_given_back_by_own_core`, the model `give_back`); 10b (decision 212): a lone domain's restart keeps its actor's arguments in the actor's header page, and the DMA control block has its own place after them (`separate_restart_long_args`); 10b (decision 213): reusing an ended actor's block never clears its size, which another core's walk of the arena reads (`arena_reuse_walk`); 10b (decision 214): a domain's lost messages are counted once (`domain_lost_restart`), and a missing test image is reported, not a crash (`harness/missing_image`); 10b (decision 215, the owner's choice): `spawn`, `stop`, `watch` and `revoke` only in an actor's `new` or handlers or in `test_main` (error tests `spawn_in_function` and four more; rook.md 11.18b); 10c (decision 216): a timer's token no longer overwrites a domain's counter of generations, and a timer core 0 cannot arm for another core is counted as dropped (`timer_token_block`, `timer_full_remote`); 10c (decision 217): watches keep the watcher's whole reference (`watch_stale_watcher`), an actor in a domain cannot `stop` or `watch` (error tests `stop_in_domain` and two more), and three fixes for the board (hardware.md items 30 to 32); 10c (decisions 218 and 219, the owner's choices): every watch is kept by core 0, so a full table fails the watcher and not a core (`watch_many_remote`), and the watchdog holds one timer at most and says it expired if it cannot arm one (`watchdog_fed_often`, `watchdog_no_timer`); 9d-2 (decision 206): an actor in a domain can `spawn X(...) in d` in a handler, with a `Domain` it holds, into its own domain (`domain_spawn`, `domain_spawn_restart`, `domain_spawn_full`, `domain_spawn_devices`, `separate_spawns`); 9d-1 (decision 205): an interrupt for an actor in a shared domain and a DMA service for one of its actors work with no new code (`separate_interrupt_shared`, `domain_dma_shared`); 9c-2 (decision 204): a send inside a domain is put in the mailbox by the stub, without a call to Raven (`domain_fast_send`, `domain_fast_ended`; `domain_send_cost` prints the measurement); 9a (decision 201): the design of several actors in a domain with the runtime inside it and a `Domain` capability (design and model only: `python3 tools/modelcheck.py` has `inbound` and `restart_ring`; 9b and 9c build it); 8f (decision 200): generic interfaces and actors in both compilers (`generic_actors`, `generic_actors_files`; library `stream: ItemSink, Quota`).
- Milestone 5 (self-hosting) is done ([self-hosting.md](self-hosting.md)). The compiler is written in Rook
  (`compiler/`, `compiler/lib/`: lexer, parser, generics pass, checker, code generator; `make selfhost-check`
  compares each stage with Fledgling). It compiles itself twice with identical output (5e, `selfhost/stage2`,
  decision 169), and the kernel and the compiler programs are built by it (5f: `make bootstrap`,
  `tools/rookc.py`, `make rook-kernel`, decision 170). The test programs are still built by Fledgling, which
  stays as the seed and the reference. Ownership 4c (`freeze`/pool) is deferred.
- Milestone 6 (protection domains, multicore) has started: 6a is built (the MMU and caches on, one EL1 identity map, `kernel/arch/aarch64/mmu.s`, decision 171); 6b-1 (`separate actor`, the front end, decisions 172 and 173) is built, 6b-2a (EL0 machinery: `kernel/arch/aarch64/domain.s`, decision 174; the `domain_*` tests) is built; 6b-2b (a compiled `separate` actor runs in a domain of its own, decision 175; the `separate_*` tests) is built; 6b-2c (a failing domain restarts as a unit, its memory wiped, decision 176; `separate_supervised`) is built; 6c (isolation tests: [isolation.md](isolation.md)) is built; 6d-1 (cores 1-3 come up, each with its own state, decision 178; `cores_online`) is built; 6d-2 (a `separate` actor is placed on a core by Raven, decision 180, and cores talk through rings, decision 181; `separate_cross_core_*`, `separate_placement`) is built; 6e (the two-core demo, `two_core_demo`, and the write-up [milestone6.md](milestone6.md)) is built, which finishes milestone 6.
- The portability plan ([porting-plan.md](porting-plan.md), decision 220; the scope and the thin emit layer are the owner's) prepares a RISC-V port without writing one: phase 0 (the plan, `tools/image-identity.py`, the skeleton of [porting.md](porting.md)) is done; 1.1 (decision 221: the board's numbers in the public `raven/trusted/board.rook`, `harness/board_numbers`) is done; 1.2 (decision 222: the board's addresses for the assembly in `kernel/board/$(BOARD)/board.inc`, `harness/board_assembly`) is done; the compiler programs take the UART's place from `board.rook` (decision 223); 1.3 starts with a test that a mailbox interrupt reaches its core (decision 224); the board's interrupt, mailbox and core-release code is in `board.inc`'s macros (decision 225); the architecture contract is written in porting.md (2.1, decision 226), and Raven's Rook code names no AArch64 register or mode, its numbers in `arch.rook` (2.2, decision 229). A handheld on the ESP32-S31 is proposed, nothing built ([handheld.md](handheld.md), decision 230); its route is RV64 first, then RV32 with `u64` in register pairs (decision 231). Phase 3: the Makefile takes the architecture from `kernel/arch/$(ARCH)/arch.mk` (3.1, decision 232, merged), and the harness builds its table of architectures from those files and `board.mk` (3.2, decision 233); phase 3 is done. Phase 4's backend contract, register roles and 45 operations that keep AArch64's output byte-identical, is agreed ([backend.md](backend.md), 4.1, decision 234); Fledgling's code generator writes no AArch64 text: `target_aarch64.py` does (4.2, decisions 235–237, done). The self-hosted compiler's moves to `compiler/lib/target_aarch64.rook` area by area (4.3: the first area, decision 238, merged; the second, decision 239, in review). Every step is a refactor proved by byte-identical images.
- `copy(x)` gives the copy storage of its own, the elements of a `List` included; a struct may declare a `copy { }` block, a struct's `new` may take `iso`, and `List.take()` moves a list (decision 240, [rook.md](rook.md) 11.24). `list.get(i)` still gives the element's words, not a copy.
- There is **no Pi hardware** in the loop: everything is QEMU. Say in every PR what
  is untested on a board.
- The latest decision number is in [decisions-index.md](decisions-index.md).

## Commands

| Command | What it does |
|---|---|
| `make test` | Build and run every test (about 4 minutes on 4 CPUs, decision 191). Quiet: failures, `slowest:` and a summary. Rook and error tests run in parallel (`-j N` / `JOBS=N`) |
| `make quick [T="rook/restart"]` | Only the tests named in T (names or prefixes); default every Rook and error test (~15 s). Not a substitute for `make test` before a push |
| `python3 tests/run_tests.py [-v] PREFIX...` | Run tests by name or prefix (`rook/restart`, `error/`); `-v` lists every test. Needs images from a `make test` |
| `make coverage` | Must exit 0 (compiler lines no test reaches, except `tools/coverage-gaps.txt`). About 5 minutes on 4 CPUs: it splits the work over `JOBS` processes (decision 192) |
| `python3 tools/selfhost-stage2.py` | The Rook compiler compiles itself, the result is built into an image that compiles it again; the two outputs must be identical (also a test, `selfhost/stage2`) |
| `make bootstrap` / `make rook-kernel` / `make rook-compilers` | The stage-2 compiler image; Raven's kernel and the compiler programs built by it (`tools/rookc.py`, cache in `build/cache/`) |
| `make selfhost-check` | Each self-hosted compiler stage against Fledgling on every Rook file (slow; not in `make test`) |
| `python3 -m fledgling FILES [--trusted DIR] --dump-tokens\|--dump-tree\|--dump-expanded\|--dump-declarations\|--dump-bodies [--no-bodies] [--all-bodies] [--ownership] [--actors]\|--dump-asm` | The text each self-hosted stage must print for the same input |
| `python3 -m fledgling FILES --report-copies` | Every send to a `separate` actor (it copies its message), with the size (decision 173) |
| `make difftest` | Random arithmetic against a Python model |
| `python3 tools/modelcheck.py [--trace]` | Model checker for the protocols between cores (full rings, waking a sleeping core, starting an actor): old forms must show their bug, current forms are verified (decision 195, [protocols.md](protocols.md)) |
| `ICOUNT=N python3 tests/run_tests.py TEST` | Run under QEMU's instruction counter: the cores take turns in a fixed pattern, so a race found by chance repeats exactly; another N, another schedule |
| `tools/soak.py [-n RUNS] [-j JOBS] TEST...` | Runs each test (names or prefixes) many times, different tests side by side, and lists those that failed at least once: how a race shows (decisions 178 to 191). `--list` shows what a prefix names |
| `tools/bringup-stages.py` | First-boot stage images for a board (after `make test`) in `build/sdcard/stages/`, with the serial output to expect (decision 187) |
| `python3 -m fledgling FILES --suggest-imports` | Which `import` lines files lack |
| `tools/new-error-test.py NAME "desc" < prog.rook` | Make an error test: writes a failing placeholder and shows the real error; read it, then `--accept NAME` fills the `// error:` line |
| `tools/image-identity.py --worktree DIR` | A refactor's proof: builds `origin/main` in a worktree at DIR (outside the repository) and this tree, and lists every image that is not byte for byte the same (`--save DIR`/`--against DIR` keep and reuse a set; decision 220) |
| `tools/bug-check.py FILE OLD NEW` | Break one thing, run `make test`, list failing tests, restore |
| `tools/bug-check-batch.py LIST` | Many bug checks from a file (format in its docstring), in the background; writes `build/bug-check-summary.md` |
| `tools/pr-body.py --summary … --tests OUT --bugs build/bug-check-summary.md [--open --title … --head …]` | Build (and open) the PR body from the template |
| `tools/decisions-index.py` | Regenerate `docs/decisions-index.md` after adding a decision |
| `MACHINES=raspi3b make test` | One QEMU machine only (use for bug checks) |

Long commands go in the background. `make test` once per change, not per edit.

## Tests (`tests/run_tests.py`)

- `rook/NAME` = `tests/rook/NAME.rook`: compiled with Raven, booted in QEMU, prints
  exactly the `// expect:` lines (also `expect-failure:`, `expect-panic:`, `expect-fault:`,
  `expect-qemu-log:`, `expect-line-count:`, `input:`/`expect-echo:`, `machines:`).
  Work out expected values by hand and say how in the header comment.
- `error/NAME` = `tests/rook/errors/NAME.rook`: the compiler must reject it with
  `// error: LINE:COL: message`. Compile the program first, **read** the message and
  caret, then write the line. `// alone` compiles without Raven.
- `tests/rook/trusted/` and `tests/rook/errors/trusted/`: tests that may use `unsafe`.
- `hosted/PROGRAM/CASE` = `tests/hosted/PROGRAM/CASE.in` fed to `compiler/PROGRAM.rook` on the UART (`asmdump`, a backend's output: `hosted/asmdump/aarch64/CASE`)
  (ended by byte 4; or a file listed in `PROGRAM/live.txt`, with Fledgling's output as the expectation); its output between `Hosted: begin`/`Hosted: end` must equal `CASE.out`
  ([self-hosting.md](self-hosting.md)).
- Timers (decision 196): `import actors: Tick, Timer, make_timer`; an actor that implements `Tick` (`lossy on tick(token: u64)`) is sent `tick` by `timer.after(ms, narrow(self, Tick), token)`; `val Timer` goes in `new`. `watchdog: Watchdog` is a deadman built on it.
- `test_mailbox_interrupts(core)` (`import print`, decision 224): how many mailbox interrupts a core has taken, counted in the test builds only; `mailbox_reaches_core` checks that a record wakes its own core and no other, `mailbox_reaches_domain` that it is counted while the core runs a domain; `harness/mailbox_icount` runs both under ICOUNT, where a bug in the count fails every time (decision 227).
- Test hooks for schedules between cores (decision 210, trusted tests): `test_hold_ring(core, source, held)` makes a core leave its ring from another core alone, `test_limit_turns(core, n)` lets it run n - 1 more turns and then none (`test_turns_left(core)` is 1 then; 0 lifts the limit). Use them to make a race happen every time instead of `retries`.
- `// retries: N` in a header lets a test of a timing race pass if one of up to N runs does (decision 188); a test whose handlers wait on ring room can be held past the 100 ms budget on a loaded machine. Do not use it to hide a failure.
- `boot/` and `harness/` tests are Python in `run_tests.py`.
- A panic expectation `at file.rook:N` is an exact line for the test's own file. For a
  panic inside Raven's files write `at mailbox.rook:*` (any line; the message stays exact).
- Logs: `build/test-logs/`; generated assembly: `build/rook-tests/*.s`.
- A bug-check batch edits source files: commit real work first (it refuses otherwise),
  never commit while it runs, wait for it to end, then `make test` again (images go stale).

## Rules that bite (Fledgling)

- Top-level names are global across a program. A local or parameter can't share a
  function's name (use `rt_` prefixes in tests).
- `actor`, `on`, `self`, `module`, `import`, `consume`, `narrow`, `interface`, `watch`, `stop` are keywords.
- `spawn`, `stop`, `watch` and `revoke` go only in an actor's `new` or handlers, or in `test_main`: not in a helper function (decision 215).
- A file uses another file's names only if it imports them
  (`import module: Name, Name`, bare, one module per line, top of file).
- Raven internals (mailbox, assembly) are closed modules. A new `pub` name in a public
  module must be added to `tests/public-surface.txt`.
- `unsafe` only under `raven/trusted/` (and `tests/rook/trusted/`).

## Workflow

- Never push to `main`. Branch `m<milestone>-<topic>`; PR from
  `.github/pull_request_template.md`; the owner squash-merges.
- Before a PR: `make test`, `make coverage` (exit 0), `make difftest`.
- Every behaviour change: a test, and a deliberate-bug check (table in the PR: bug →
  tests that fail). A bug no test catches means add a test and say so.
- Decisions: append to `decisions.md` (never rewrite), name the principle that settled it
  ([principles.md](principles.md)), mark ones you derived "derived; open to review",
  regenerate the index. Update the relevant design doc in the same PR.
- Language design questions: ask the owner one at a time with 2–3 legal Rook samples;
  build nothing until chosen.
- `gh` GraphQL is blocked here; use REST (`gh api repos/JJS-projects/CorvOS/pulls -X POST
  -f title=… -f head=… -f base=main -F body=@FILE`). Write bodies via a quoted heredoc.

## Rook cheat sheet

Full syntax table: [rook.md](rook.md) §2 (one screen). Beyond it:

```rook
// tests/rook/quickstart_sample.rook (compiled by the test suite, so it stays legal)
import actors: Sent, run_until_idle
import print: print_u64

interface Add {
    reliable on add(n: u64)
}

enum Reply {
    Go(value: u64)
    Failed
}

actor Counter: Add {
    mut count: u64

    new(start: u64) {
        .count = start
    }

    reliable on add(n: u64) {
        .count += n
    }

    pub lossy on show() {
        print_u64(.count)
    }
}

fn report(result: Sent) {
    match result {
        Delivered => print_u64(1)
        MailboxFull => panic("full")
        Gone => panic("full")
    }
}

fn unwrap(r: Reply) -> u64 {
    match r {
        Go(value: v) => return v
        Failed => return 0
    }
}

fn test_main() {
    c: Counter = spawn Counter(10)
    adder: Add = narrow(c, Add)
    report(adder.add(1))
    discard adder.add(2)
    c.show()
    print_u64(unwrap(Go(value: 7)))
    run_until_idle()
}
```

- Sends only queue a message; handlers run in `run_until_idle()`. The test entry is `fn test_main()`.
- Handlers: `reliable on` / `lossy on`; `new(...)` initialises; `.field` is the actor's
  own; `self` is its reference; `narrow(x, Interface)` hands out fewer handlers.
- Every loop is named: `name: loop cond { }`, `break name`. `} name` may close a block.
- `a as u64` only if lossless; `x wrap u8` keeps low bits. Unused results need `discard`.
- Text is `"..."` (`Bytes`). `panic("msg")` ends the handler (the actor restarts, 148).
- Messages carry `val`, `iso` and small structs/enums (up to 8 words copied).
- Failure and restarts: rook.md §4.3 and §11.16.
- `Option<T>`/`Result<T, E>` (`import option: Option, Result`; variants `Some`, `None`, `Ok`, `Err` are taken) and `Text` (`import text: Text`; `t: Text = Text(region: region)`, `push`, `append("..")`, `append_dec`, `equals`, `hash`).
- `TextMap<V>` (`import textmap: TextMap`): `put(text, v)`, `find(text) -> Option<V>`, `contains`, `len`, `key_at(i)`, `value_at(i)`.
- `List<T>` (`import region: List, Region, make_region`): `l: List<u64> = List(region: region)`, `push`, `get`, `set`, `pop`, `len`, `clear` (§11.21).
- A struct can declare `new(...)` like an actor and is then built only as `Name(arg: value, ...)` (§11.20).
- Generics (structs, enums, interfaces and actors): `enum Option<T> { Some(value: T)  None }`, used as `x: Option<u64> = Some(value: 3)`; the type comes from the place the value goes to, never from the arguments (§11.19). An actor or interface: `actor Quota<T>: ItemSink<T>`, `spawn Quota<u64>(...)`, `narrow(q, ItemSink<u64>)` (`import stream: Quota, ItemSink`, §11.19a).

## Where to read more (only what the task touches)

| Task touches | Read |
|---|---|
| Any decision's reasons | the entry in [decisions.md](decisions.md) (find it in [decisions-index.md](decisions-index.md)) |
| Language rules, a new feature | [rook.md](rook.md): §4 actors, §7 capabilities, §11 Fledgling's subset (by step) |
| Kernel/Raven structure, memory, scheduling | [design.md](design.md) |
| Security argument, what an untrusted actor can reach | [capabilities.md](capabilities.md) |
| Why a choice was made | [principles.md](principles.md) |
| Board assumptions, first boot | [hardware.md](hardware.md) |
| The self-hosted compiler (milestone 5) | [self-hosting.md](self-hosting.md) |
| What a protection domain guarantees, and the test behind each claim (milestone 6) | [isolation.md](isolation.md); what milestone 6 shows: [milestone6.md](milestone6.md) |
| Failure, restarts, supervisors | [fault-tolerance.md](fault-tolerance.md) |
| Next steps | [roadmap.md](roadmap.md) |
| Porting to another board, architecture or backend | [porting.md](porting.md); the plan: [porting-plan.md](porting-plan.md); the code generators' operations: [backend.md](backend.md) |
| The handheld (ESP32-S31, proposed) | [handheld.md](handheld.md) |
| Full workflow and test details | [workflow.md](workflow.md) |
