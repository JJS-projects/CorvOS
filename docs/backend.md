# The backend contract: register roles and operations

**State: agreed by the owner (decision 234, porting plan 4.1).** Phase 4.2 builds it in
Fledgling, 4.3 in the self-hosted compiler, 4.4 adds a listing target. Built in Fledgling,
in `bootstrap/fledgling/target_aarch64.py`: the first area (decision 235: moving
immediates, temporaries, arithmetic, comparisons, normal form, branches on the
accumulator), the second (decision 236: control flow, calls, loads and stores, the
panic call) and the third (decision 237: frames, slots and data). `codegen.py` writes no
AArch64 text, and `harness/codegen_operations` keeps it that way. In the self-hosted
compiler, `compiler/lib/target_aarch64.rook` has the first area (4.3, decision 238);
`harness/codegen_rook_operations` checks `codegen.rook`'s methods outside
`CODEGEN_ROOK_NOT_YET`.

The code generators (Fledgling's `bootstrap/fledgling/codegen.py`, the self-hosted
`compiler/lib/codegen.rook`) keep their design: an accumulator, stack slots and pushed
temporaries. What changes is that they say *what* to do, and a target says how its
instruction set spells it. AArch64 becomes the first target; its output must stay
byte-identical, which shapes the operations (section 4).

## 1. Register roles

Every operation works on roles, not on register names. Its operands are implicit, as
in today's code: the **accumulator** holds the value being computed, the **second**
operand the right-hand side of a binary operation.

| Role | AArch64 (today) | RV64 (a proposal, settled in its port) | RV32 (a proposal, settled in its port; pairs from decision 231) |
|---|---|---|---|
| accumulator | `x0` | `a0` | `a0`:`a1` for a `u64` (a register pair), `a0` for 32 bits or fewer |
| second operand | `x1` | `a1` | `a2`:`a3` |
| arguments 0-7 | `x0`-`x7` | `a0`-`a7` | `a0`-`a7` hold four `u64`s as pairs; where the other four go (more registers or the stack) is settled in the RV32 port |
| indirect result (a struct's address) | `x8` | a register outside the arguments, e.g. `t3` | the same |
| two scratch registers | `x16`, `x17` | `t5`, `t6` | `t5`, `t6` (and a pair when a `u64` needs one) |
| frame pointer, link, stack | `x29`, `x30`, `sp` | `s0`, `ra`, `sp` | `s0`, `ra`, `sp` |

Rook's calling convention only has to match the assembly at the `assembly.rook`
boundary (decision 226), so RV32 is free to choose where its fifth to eighth `u64`
arguments go. Each target keeps its own row; `raven/trusted/arch.rook` (decision 229) names
the two numbers Raven reads from a domain's registers.

## 2. The operations

Each operation is one Rook meaning, not one instruction. 45, by kind:

| Kind | Operations |
|---|---|
| Moving values (8) | `load_imm(value)`, `move_to_second`, `load_slot(slot)`, `store_slot(slot)`, `load(width, signed)`, `store(width)`, `address_of(symbol)`, `slot_address(slot)` |
| Temporaries (2) | `push_temp`, `pop_temp(role)` |
| Checked arithmetic (8) | `add_checked(type)`, `sub_checked(type)`, `mul_checked(type)`, `neg_checked(type)`, `div_checked(type)`, `rem_checked(type)`, `shl_checked(type)`, `check_fits(type)` |
| Unchecked arithmetic (6) | `shr(type)`, `and`, `or`, `xor`, `not(type)`, `wrap(type)` |
| Normal form (1) | `normalise(type)`: a value of `type` in the accumulator in its normal form (after a call or a cast) |
| Compare and branch (6) | `compare_set(condition, signed)`, `branch(label)`, `branch_if_zero(label)`, `branch_if_nonzero(label)`, `branch_if(condition, signed, label)`, `label(name)` |
| Calls and frames (6) | `call(symbol)`, `call_indirect`, `return`, `prologue(frame size)`, `stack_guard`, `epilogue` |
| Data (6) | `section(kind)`, `align(bytes)`, `bytes(data)`, `word(value)`, `handler_entry(symbol, number, name, file, line)`, `global(symbol)` |
| Failure (2) | `panic_if(kind, condition)` and the panic stub, `trap` |

The plan's list (42, counted) becomes 45, from what today's code does:
- five are added: `load_slot` and `store_slot` (a slot is reached through the frame
  pointer, not through an address), `slot_address` (a struct's address), `check_fits`
  (the narrow-type check after exact arithmetic) and `stack_guard` (decision 164);
- `move` becomes `move_to_second`, the `mov x1, x0` of every binary operation;
- two fold into others: `large_frame` into `prologue`, and the panic stub into
  `panic_if`.

**The checked operations are single operations on purpose.** AArch64 checks overflow
with condition flags; RISC-V has none and needs a short sequence; RV32 needs a longer one
for a `u64` in a pair. Inside one operation, each target writes its own sequence.

### Changes to the list as built

4.2 adds these, each found where today's code does something no operation named
(section 6, point 2). The list is now 59, all in `target_aarch64.py`.

| Added | Why | Decision |
|---|---|---|
| `add_imm(value, role)` | an unchecked offset into a value (a field, a lent arm's binding) or a counter that cannot overflow (`for`'s step) | 236 |
| `drop_temps(count)` | a `break` or `continue` that leaves a value half made pops the temporaries pushed since its loop began | 236 |
| `load_tag`, `branch_if_tag(tag, label)` | a `match` on an enum loads the tag once and compares it with each arm's variant | 236 |
| `store_at_second` | stores a word where the second operand points; `store(width)` (a builtin) has the value in the second operand and the address in the accumulator | 236 |
| `element_address(size, index, base, into)` | `load_element` and `store_element`: base plus index times size | 236 |
| `move(into, source)` | a parameter from its argument register into the accumulator; a dispatcher keeping its payload's address (the plan's `move`, kept beside `move_to_second`) | 237 |
| `offset_address(into, base, offset)` | a dispatcher or start stub passing a struct argument as the address of its words in the payload | 237 |
| `branch_unless(role, value, label)` | a dispatcher choosing the handler by its number | 237 |
| `store_tag(tag)`, `clear_word(offset)` | an enum value's tag, and the words its variant does not use set to zero | 237 |
| `copy_words(n)` | a struct copied from one address to another | 237 |
| `begin_function(symbol)`, `jump(symbol)` | a function's start (global, aligned, labelled); a dispatcher's tail call into a handler | 237 |
| `literal_pool` | the constants of large loads, kept after each function so they stay in a load's reach | 237 |
| `ascii(text, label)`, `comment(text)` | panic messages and file names; the comments the output has always had | 237 |

Three of the agreed operations were not needed: `call_indirect` (Fledgling makes no
indirect call), `wrap` (`normalise` already keeps the low bits) and the handler-table
entry (`words`). `load` takes an offset, a role and a base (`load(bits, offset, role,
base)`); a load narrower than 64
bits zero-extends, so it needs no `signed`. The panic stub's call is `call_panic(file,
length, line)`.

### The self-hosted compiler's spelling (4.3)

`compiler/lib/target_aarch64.rook` has the same operations, with these differences in
spelling only (decision 238):

- Rook keeps `and`, `or`, `xor`, `not`, `shr` and `panic` as its own words. So these
  operations are `bit_and`, `bit_or`, `bit_xor`, `invert`, `shift_right` and `panic_to`.
- An operation takes a type's facts rather than the type, as `(bits, signed)` or `(is_bool,
  bits, signed)`, because the target has no checker to ask. Each call site in
  `codegen.rook` reads them with `.bits(ty)` and `.signed(ty)`.
- Roles are numbers: `TGT_ACC`, `TGT_SECOND`, `TGT_ARG0 + n` and `TGT_RESULT`. A
  condition is one of `TGT_EQ`, `TGT_NE`, `TGT_BELOW`, `TGT_BELOW_EQ`, `TGT_ABOVE` and
  `TGT_ABOVE_EQ`; whether it is signed is a separate argument.
- The target numbers the labels (`new_label`) and keeps the function's panic stubs
  (`clear_panics`, `panic_labels`), since an operation decides for itself whether it needs
  one. Fledgling's target asks its code generator for both instead. A Rook struct cannot
  hold the code generator that holds it, so here the target owns them, and `codegen.rook`
  asks the target.
- A symbol or label is a `Text` (decision 239). Rook has no formatting, so `codegen.rook`
  builds `.Lbytes_N` or `Actor__Dispatch` itself, and makes a runtime function's name a
  `Text` with `text_of` before `call(...)`. A `bits`, `offset` or `role` is a number, and
  Fledgling's default arguments are written out: `load(64, 0, TGT_ACC, TGT_ACC)` is
  Fledgling's `load()`.
- The slot operations (`load_slot`, `store_slot`, `slot_address`) came with the second
  area rather than the third. A role turned into a register in `codegen.rook` would have
  been a second copy of the target's table of registers.

## 3. Before and after

**A `u64` add** (`codegen.py`, `add_sub`):

```python
# before
self.emit("adds x0, x0, x1")
self.panic_branch("b.vs" if ty.signed else "b.cs", "overflow", e.pos)

# after
self.t.add_checked(ty, e.pos)
```

What each target writes for it (unsigned):

```asm
// AArch64 (byte-identical to today)       // RV64                        // RV32, u64 in a0:a1 and a2:a3
adds x0, x0, x1                            add  a0, a0, a1                add  a0, a0, a2
b.cs .Lpanic_overflow_12                   bltu a0, a1, .Lpanic_...       sltu t5, a0, a2      // carry
                                                                          add  a1, a1, a3
                                                                          bltu a1, a3, .Lpanic_...
                                                                          add  a1, a1, t5
                                                                          bltu a1, t5, .Lpanic_...
```

**A comparison** (`a < b`, unsigned, into a `bool`):

```python
# before
self.emit("cmp x0, x1")
self.emit(f"cset x0, {cond}")                 # cond is "lo"

# after
self.t.compare_set("below", signed=False)
```

AArch64 writes the same two lines; RV64 writes `sltu a0, a0, a1`.

**A function's prologue and stack guard** (`codegen.py`, `function`):

```python
# before
self.emit("stp x29, x30, [sp, #-16]!")
self.emit("mov x29, sp")
frame = (8 * fn.nslots + 15) // 16 * 16
if frame:
    if frame <= 4095:
        self.emit(f"sub sp, sp, #{frame}")
    else:
        self.emit(f"ldr x16, ={frame}")
        self.emit("sub sp, sp, x16")
self.emit("ldr x16, =boot_stack_limit")
self.emit("cmp sp, x16")
self.panic_branch("b.lo", "stack", fn.pos)

# after
self.t.prologue(8 * fn.nslots)
self.t.stack_guard(fn.pos)
```

The frame's rounding and the 4,095 limit of a `sub` immediate move into the AArch64 target;
the code generator only says how many slots the function needs.

## 4. What keeps AArch64 byte-identical

The AArch64 target must print exactly today's text, or phase 4 changes every image.
So an operation's boundaries follow today's instruction sequences. Where today's code
interleaves two meanings, the operation takes both. The signed 64-bit `mul_checked`,
for example, keeps `smulh`, `mul` and `cmp x16, x0, asr #63` together. The proof is the
plan's: the hosted `asmdump` cases, `selfhost/stage2` and `make selfhost-check` give
identical output, and every image is byte-identical.

## 5. How a target is chosen and checked

- **Fledgling:** `bootstrap/fledgling/target_aarch64.py` holds the text, and
  `codegen.py` calls the operations only. A `--target` option picks the target (default
  `aarch64`; the Makefile passes `$(ARCH)`).
- **The self-hosted compiler:** `compiler/lib/target_aarch64.rook`, the same operations.
- **A harness test** fails if `codegen.py` or `codegen.rook` contains an instruction
  mnemonic or a register name (4.2, 4.3).
- **A listing target** (4.4) prints each operation and its arguments instead of AArch64.
  Every test program is compiled with it, which proves the layer complete without any
  RISC-V.

## 6. What the owner agreed (decision 234)

1. **The register roles**, with the RV64 and RV32 columns as proposals settled in their
   ports.
2. **The 45 operations** (the list may still gain or merge one where 4.2 finds today's
   code does something it does not name; each change is recorded here), with implicit operands (the accumulator and the second
   operand) as today. *Weighed against:* operations naming their registers (`add(dst, a,
   b)`), which suits a register allocator CorvOS does not have and would change today's
   output.
3. **Operation boundaries follow today's AArch64 sequences**, so the output stays
   byte-identical. *Weighed against:* cleaner operations now, with every image changed
   once.
4. **`--target`**, defaulting to `aarch64`.

No Rook syntax changes.
