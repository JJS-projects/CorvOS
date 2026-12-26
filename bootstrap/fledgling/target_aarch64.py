"""The AArch64 target: how the operations of docs/backend.md (decision 234) are spelt in
GNU AArch64 assembly.

The code generator (`codegen.py`) says what to do; this file says how AArch64 does it. The
operations' operands are implicit, as in the code generator's design: the accumulator
(x0) holds the value being computed and the second operand (x1) the right-hand side of a
binary operation. x16 and x17 are the scratch registers (AAPCS64's IP0 and IP1).

The text written here must be exactly what `codegen.py` wrote before the operations
existed (porting plan 4.2): the hosted `asmdump` cases and the byte-identical images prove
it. So an operation's boundaries follow today's instruction sequences (backend.md
section 4).

Built so far (4.2, the first area): moving an immediate, the second operand, temporaries,
arithmetic, comparisons, branches on the accumulator and normal form. The rest of `codegen.py` still writes its own text until the
later 4.2 PRs move it here.
"""

from .rtypes import BOOL, is_int

MASK64 = (1 << 64) - 1

# Register roles (backend.md section 1): the accumulator, the second operand, the
# arguments (the accumulator is argument 0, as AAPCS64 has it) and the indirect result.
ROLES = {"acc": "x0", "second": "x1", "result": "x8", **{f"arg{i}": f"x{i}" for i in range(8)}}

# compare_set's and branch_if's conditions (backend.md section 2), with the AArch64
# condition code for each: unsigned conditions use the carry flag, signed ones N and V.
SIGNED_CONDITIONS = {"eq": "eq", "ne": "ne", "below": "lt", "below_eq": "le", "above": "gt",
                     "above_eq": "ge"}
UNSIGNED_CONDITIONS = {"eq": "eq", "ne": "ne", "below": "lo", "below_eq": "ls", "above": "hi",
                       "above_eq": "hs"}

SIGN_EXTEND = {8: "sxtb", 16: "sxth", 32: "sxtw"}


class AArch64:
    def __init__(self, gen):
        self.g = gen            # the code generator: its emit, new_label and panic stubs

    def emit(self, text):
        self.g.emit(text)

    def panic(self, branch, kind, pos):
        """Branch to a new panic stub of `kind` (`branch` is e.g. "b.cs", "cbnz x16")."""
        label = self.g.new_label(f"panic_{kind}")
        self.g.panics.append((label, kind, pos.line))
        self.emit(f"{branch}, {label}" if branch.startswith("cb") else f"{branch} {label}")

    # ---- moving values ---------------------------------------------------

    def load_imm(self, value, role="acc"):
        """`value` (any integer, kept as its low 64 bits) into `role`."""
        reg = ROLES[role]
        value &= MASK64
        if value < 65536:
            self.emit(f"mov {reg}, #{value}")
        else:
            self.emit(f"ldr {reg}, ={value:#x}")

    def move_to_second(self):
        """The accumulator into the second operand."""
        self.emit("mov x1, x0")

    def push_temp(self):
        """Push the accumulator as a temporary (16 bytes, keeping sp aligned)."""
        self.emit("str x0, [sp, #-16]!")

    def pop_temp(self, role):
        """Pop the last temporary into `role`."""
        self.emit(f"ldr {ROLES[role]}, [sp], #16")

    # ---- branches --------------------------------------------------------

    def branch_if_zero(self, label):
        self.emit(f"cbz x0, {label}")

    def branch_if_nonzero(self, label):
        self.emit(f"cbnz x0, {label}")

    # ---- normal form -----------------------------------------------------

    def normalise(self, ty):
        """Bring the accumulator into normal form for `ty` (after casts and calls): unsigned
        types zero-extended, signed types sign-extended, bool as 0 or 1."""
        if ty == BOOL:
            self.emit("tst w0, #0xff")
            self.emit("cset x0, ne")
        elif is_int(ty) and ty.bits < 64:
            if ty.signed:
                self.emit(f"{SIGN_EXTEND[ty.bits]} x0, w0")
            elif ty.bits == 32:
                self.emit("mov w0, w0")
            else:
                self.emit(f"and x0, x0, #{(1 << ty.bits) - 1:#x}")

    def check_fits(self, ty, pos):
        """The accumulator holds an exact result (no 64-bit overflow happened); panic if it
        doesn't fit in `ty` (bits < 64)."""
        if ty.signed:
            self.emit(f"{SIGN_EXTEND[ty.bits]} x16, w0")
            self.emit("cmp x16, x0")
            self.panic("b.ne", "overflow", pos)
        else:
            self.emit(f"lsr x16, x0, #{ty.bits}")
            self.panic("cbnz x16", "overflow", pos)

    # ---- comparisons -----------------------------------------------------

    def compare_set(self, condition, signed):
        """The accumulator becomes 1 if `accumulator condition second` holds, else 0."""
        cond = (SIGNED_CONDITIONS if signed else UNSIGNED_CONDITIONS)[condition]
        self.emit("cmp x0, x1")
        self.emit(f"cset x0, {cond}")

    # ---- checked arithmetic: accumulator = accumulator op second -----------

    def add_checked(self, ty, pos):
        self._add_sub("adds" if ty.bits == 64 else "add", ty, pos)

    def sub_checked(self, ty, pos):
        if not ty.signed:
            self.emit("subs x0, x0, x1")
            self.panic("b.lo", "overflow", pos)
        else:
            self._add_sub("subs" if ty.bits == 64 else "sub", ty, pos)

    def _add_sub(self, insn, ty, pos):
        self.emit(f"{insn} x0, x0, x1")
        if ty.bits == 64:
            # adds: unsigned overflow sets carry; signed sets V.
            self.panic("b.vs" if ty.signed else "b.cs", "overflow", pos)
        else:
            self.check_fits(ty, pos)

    def mul_checked(self, ty, pos):
        if ty.bits == 64:
            self.emit(f"{'smulh' if ty.signed else 'umulh'} x16, x0, x1")
            self.emit("mul x0, x0, x1")
            if ty.signed:
                self.emit("cmp x16, x0, asr #63")
                self.panic("b.ne", "overflow", pos)
            else:
                self.panic("cbnz x16", "overflow", pos)
        else:
            self.emit("mul x0, x0, x1")     # exact: both fit in 32 bits
            self.check_fits(ty, pos)

    def div_checked(self, ty, pos):
        self.panic("cbz x1", "div0", pos)
        div = "sdiv" if ty.signed else "udiv"
        if ty.signed and ty.bits == 64:
            # MIN / -1 overflows; the hardware wouldn't trap.
            ok = self.g.new_label("divok")
            self.emit("cmn x1, #1")
            self.emit(f"b.ne {ok}")
            self.emit("mov x16, #0x8000000000000000")
            self.emit("cmp x0, x16")
            self.panic("b.eq", "overflow", pos)
            self.g.label(ok)
        self.emit(f"{div} x0, x0, x1")
        if ty.signed and ty.bits < 64:
            self.check_fits(ty, pos)

    def rem_checked(self, ty, pos):
        self.panic("cbz x1", "div0", pos)
        self.emit(f"{'sdiv' if ty.signed else 'udiv'} x16, x0, x1")
        self.emit("msub x0, x16, x1, x0")

    def shl_checked(self, ty, pos):
        self._shift_amount(ty, pos)
        # Panic if set bits are lost: shifting back must give the original value
        # (arithmetically, for signed types).
        self.emit("mov x17, x0")
        self.emit("lsl x0, x0, x1")
        self.normalise(ty)
        self.emit(f"{'asr' if ty.signed else 'lsr'} x16, x0, x1")
        self.emit("cmp x16, x17")
        self.panic("b.ne", "shiftlost", pos)

    def shr(self, ty, pos):
        """Checked only for the amount: a shift right loses bits by design."""
        self._shift_amount(ty, pos)
        self.emit(f"{'asr' if ty.signed else 'lsr'} x0, x0, x1")

    def _shift_amount(self, ty, pos):
        # Negative amounts are huge when compared unsigned, so this catches them too.
        self.emit(f"cmp x1, #{ty.bits}")
        self.panic("b.hs", "shift", pos)

    def neg_checked(self, ty, pos):
        """accumulator = -accumulator."""
        if ty.bits == 64:
            self.emit("negs x0, x0")
            self.panic("b.vs", "overflow", pos)
        else:
            self.emit("neg x0, x0")
            self.check_fits(ty, pos)

    # ---- unchecked: bitwise (normal form is kept) ----------------------------

    def and_(self):
        self.emit("and x0, x0, x1")

    def or_(self):
        self.emit("orr x0, x0, x1")

    def xor(self):
        self.emit("eor x0, x0, x1")

    def not_(self, ty):
        """accumulator = not accumulator: a bool's opposite, or an integer's bits flipped."""
        if ty == BOOL:
            self.emit("eor x0, x0, #1")
        else:
            self.emit("mvn x0, x0")
            self.normalise(ty)
