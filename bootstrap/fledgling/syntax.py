"""Syntax tree for the Fledgling subset of Rook.

The checker fills in the fields marked "set by checker".
"""

from dataclasses import dataclass, field
from typing import Optional

from .errors import Pos


@dataclass
class TypeRef:
    name: str
    pos: Pos
    mut: bool = False           # `mut T` on a parameter: lent so it can be changed
    val: bool = False           # `val T` on an actor's field or `new` parameter: read-only data
    iso: bool = False           # `iso T` on an actor's field or a parameter: owned, the only reference
    args: list = field(default_factory=list)    # `Name<A, B>`: the type arguments (generics.py)
    visible_in: str = None      # set by generics.py: the file whose imports this name is checked in


# ---- expressions -------------------------------------------------------

@dataclass
class Expr:
    pos: Pos

    def __post_init__(self):
        self.ty = None          # set by checker
        self.parens = False     # set by parser: written inside ( )


@dataclass
class IntLit(Expr):
    value: int
    is_char: bool = False


@dataclass
class BoolLit(Expr):
    value: bool


@dataclass
class StrLit(Expr):
    """`"text"`: a `Bytes` value whose bytes live in read-only data."""
    data: bytes


@dataclass
class Name(Expr):
    ident: str

    def __post_init__(self):
        super().__post_init__()
        self.slot = None        # set by checker: local variable slot
        self.const_value = None  # set by checker: value if this names a const
        self.variant = None     # set by checker: if this is a variant without fields
        self.temp = None        # set by checker: frame slot for that variant's value
        self.const_str = None   # set by checker: the StrLit, if this names a text constant


@dataclass
class Unary(Expr):
    op: str                     # "-" or "not"
    operand: Expr


@dataclass
class Binary(Expr):
    op: str
    left: Expr
    right: Expr


@dataclass
class Call(Expr):
    callee: str
    args: list

    def __post_init__(self):
        super().__post_init__()
        self.temp = None        # set by checker: frame slot for a struct result
        self.number = None      # set by checker: `handler_number("name")`'s value
        self.stopped = 0        # set by checker for `watch`: the number of `stopped`, plus one
        self.words = 1          # set by checker for store_element/load_element: the value's size


@dataclass
class Cast(Expr):
    """`x as T` (never loses information) or `x wrap T` (keeps the low bits)."""
    expr: Expr
    target: TypeRef
    kind: str = "as"


@dataclass
class StructLit(Expr):
    """`Point(x: 1, y: 2)` or `Busy(job: 3)`: every field named, in declaration order."""
    name: str
    fields: list                # [(field name, Expr, Pos)]

    def __post_init__(self):
        super().__post_init__()
        self.temp = None        # set by checker: frame slot of the new value
        self.variant = None     # set by checker: the Variant, for an enum value
        self.new_sig = None     # set by checker: the struct's `new`, if the value is built by it


@dataclass
class FieldAccess(Expr):
    """`p.x`, or `.x` inside a method (obj is None: the method's own struct)."""
    obj: Optional[Expr]
    field: str


@dataclass
class MethodCall(Expr):
    """`p.m(args)`, or `.m(args)` inside a method."""
    obj: Optional[Expr]
    name: str
    args: list

    def __post_init__(self):
        super().__post_init__()
        self.temp = None        # set by checker: frame slot for a struct result
        self.sig = None         # set by checker
        self.send = False       # set by checker: a message to an actor, not a method call
        self.handler_index = None   # set by checker: which handler of the actor
        self.payload = None         # set by checker: frame slot of a message's payload words
        self.payload_words = 0


@dataclass
class Copy(Expr):
    """`copy(value)`: a new struct with the same fields."""
    value: Expr

    def __post_init__(self):
        super().__post_init__()
        self.temp = None        # set by checker: frame slot for the copy
        self.scalar = False     # set by checker: a number copied inside a generic type: nothing to do
        self.copier = None      # set by checker: the type's `copy` method, run on the new value (decision 240)


@dataclass
class Spawn(Expr):
    """`spawn Counter(args)`: creates an actor, runs its `new`, gives its reference."""
    name: str
    args: list
    type_args: list = field(default_factory=list)    # `spawn Name<A, B>(...)`: [TypeRef], rewritten away by generics.py
    domain: object = None       # `spawn Name(...) in d`: the `Domain` the actor is placed in (decision 201), or None

    def __post_init__(self):
        super().__post_init__()
        self.actor = None       # set by checker: the ActorType
        self.sig = None         # set by checker: the signature of `new`, or None
        self.temp = None        # set by checker: frame slot holding the new reference
        self.args_slot = None   # set by checker: frame slot of the arguments of `new`, as words
        self.args_words = 0


@dataclass
class Consume(Expr):
    """`consume(x)`: gives `x` away. Its value is a new value that nothing else holds,
    and `x` can't be used until it is assigned again."""
    value: Expr


@dataclass
class Narrow(Expr):
    """`narrow(actor, Interface)`: the same reference, good only for the
    interface's handlers."""
    value: Expr
    interface: str
    interface_pos: Pos
    type_args: list = field(default_factory=list)    # `narrow(x, Name<A>)`: [TypeRef], rewritten away by generics.py


@dataclass
class SelfRef(Expr):
    """`self` inside an actor: a reference to the actor itself."""


@dataclass
class SelfValue(Expr):
    """`.` on its own inside a method: the method's whole struct or enum."""


@dataclass
class Pattern:
    """One pattern in a `match` arm. A variant pattern has `name` (and
    `bindings` if written with brackets); a value pattern has `value` (and
    `end` for a range `value..end`)."""
    pos: Pos
    name: Optional[str] = None
    bindings: Optional[list] = None     # [(field name, binding name or "_", Pos)]
    value: Optional[Expr] = None
    end: Optional[Expr] = None

    def __post_init__(self):
        self.variant = None     # set by checker: the Variant matched
        self.slots = []         # set by checker: [(binding slot, field offset, is_aggregate)]
        self.lo = None          # set by checker: the values matched are lo <= v < hi
        self.hi = None


@dataclass
class Arm:
    """`patterns => body`. `patterns` is None for `else`. `body` is an Expr in
    a match used as a value (or a Return/Break/Continue that leaves it), and a
    Block or a single statement otherwise."""
    pos: Pos
    patterns: Optional[list]
    body: object


@dataclass
class MatchExpr(Expr):
    """`match value { arms }` used as a value."""
    subject: Expr
    arms: list

    def __post_init__(self):
        super().__post_init__()
        self.subject_slot = None    # set by checker: the subject's value or address


@dataclass
class MutArg(Expr):
    """`mut place` passed to a `mut` parameter."""
    place: Expr


@dataclass
class IfExpr(Expr):
    """`if c { a } else { b }` used as a value: each branch is one expression."""
    cond: Expr
    then: Expr
    else_: Expr


# ---- statements --------------------------------------------------------

@dataclass
class Stmt:
    pos: Pos


@dataclass
class Decl(Stmt):
    """`name: type = value` or `mut name: type = value`."""
    name: str
    mutable: bool
    type: TypeRef
    init: Expr

    def __post_init__(self):
        self.slot = None        # set by checker


@dataclass
class Assign(Stmt):
    target: Expr                # a place: Name, FieldAccess or SelfValue
    op: str                     # "=", "+=", ...
    value: Expr                 # checker rewrites `x += e` to `x = x + e`


@dataclass
class ExprStmt(Stmt):
    expr: Expr
    discard: bool = False       # `discard f()`: the value is thrown away on purpose


@dataclass
class Block:
    stmts: list
    pos: Pos


@dataclass
class If(Stmt):
    cond: Expr
    then: Block
    else_: object = None        # Block, If, or None


@dataclass
class Loop(Stmt):
    """`label: loop { }` (cond is None) or `label: loop cond { }`."""
    label: str
    cond: Optional[Expr]
    body: Block


@dataclass
class ForRange(Stmt):
    """`label: loop i in start..end { }`: i goes from start up to, not including, end."""
    label: str
    var: str
    type: TypeRef
    start: Expr
    end: Expr
    body: Block

    def __post_init__(self):
        self.slot = None        # set by checker: the loop variable
        self.end_slot = None    # set by checker: the end value, evaluated once
        self.ty = None          # set by checker


@dataclass
class Match(Stmt):
    """`match value { arms }` as a statement."""
    subject: Expr
    arms: list

    def __post_init__(self):
        self.subject_slot = None    # set by checker


@dataclass
class Unsafe(Stmt):
    """`unsafe { ... }`: code the compiler can't check. Only in trusted files."""
    body: "Block"


@dataclass
class Break(Stmt):
    label: str


@dataclass
class Continue(Stmt):
    label: str


@dataclass
class Return(Stmt):
    value: Optional[Expr]


# ---- top level ---------------------------------------------------------

@dataclass
class Param:
    name: str
    type: TypeRef
    pos: Pos

    def __post_init__(self):
        self.slot = None        # set by checker
        self.ty = None          # set by checker


@dataclass
class FnDecl:
    name: str
    params: list
    ret: Optional[TypeRef]
    body: Optional[Block]       # None for `extern fn`
    pos: Pos
    public: bool = False
    mutating: bool = False      # `mut fn`: a method that may change its struct or enum
    owner: Optional[str] = None  # the struct, enum or actor a method belongs to
    handler: Optional[str] = None   # "lossy" or "reliable" for an actor's `on` handler

    def __post_init__(self):
        self.file = None        # set by compile_program: the source file
        self.trusted = False    # set by compile_program: in a trusted directory
        self.nslots = 0         # set by checker: number of 8-byte local slots
        self.self_slot = None   # set by checker: methods' pointer to their struct
        self.result_slot = None  # set by checker: where a struct result goes (x8)
        self.number = None      # set by checker: a handler's number in messages

    @property
    def symbol(self):
        owner = self.owner and asm_name(self.owner)
        return f"{owner}__{self.name}" if self.owner else self.name


def asm_name(name):
    """A type's name as part of an assembler symbol: `Option<u64>` is `Option_L_u64_R_`."""
    return name.replace("<", "_L_").replace(">", "_R_").replace(",", "_C_")


@dataclass
class ConstDecl:
    """A top-level `NAME: type = value`."""
    name: str
    type: TypeRef
    value: Expr
    pos: Pos
    public: bool = False

    def __post_init__(self):
        self.file = None
        self.trusted = False


@dataclass
class Field:
    name: str
    type: TypeRef
    pos: Pos
    public: bool = False        # `pub`: usable outside the struct's file
    mutable: bool = False       # an actor's `mut` field: handlers may change it


@dataclass
class StructDecl:
    name: str
    fields: list                # [Field]
    methods: list               # [FnDecl]
    pos: Pos
    public: bool = False
    params: list = field(default_factory=list)      # `struct Name<T, U>`: the type parameters
    generic_base: str = None    # set by generics.py: the generic this is an instance of

    def __post_init__(self):
        self.file = None
        self.trusted = False


@dataclass
class ActorDecl:
    """`actor Name { fields, new(...), handlers }`."""
    name: str
    fields: list                # [Field]
    new: Optional["FnDecl"]     # runs once when the actor is spawned
    handlers: list              # [FnDecl], each with `handler` set
    pos: Pos
    public: bool = False
    implements: list = field(default_factory=list)   # [TypeRef]: `Interface` or `Interface<T>`
    separate: bool = False      # `separate actor`: its own protection domain (decision 172)
    params: list = field(default_factory=list)   # `actor Name<T, U>`: the type parameters (generics.py)
    generic_base: str = None    # set by generics.py: the generic this is an instance of

    def __post_init__(self):
        self.file = None
        self.trusted = False
        self.ty = None          # set by checker: the ActorType


@dataclass
class InterfaceDecl:
    """`interface Name { [lossy|reliable] on name(params) ... }`: handlers
    with no bodies."""
    name: str
    handlers: list              # [FnDecl] with no body, each with `handler` set
    pos: Pos
    public: bool = False
    params: list = field(default_factory=list)   # `interface Name<T>`: the type parameters (generics.py)
    generic_base: str = None    # set by generics.py: the generic this is an instance of

    def __post_init__(self):
        self.file = None
        self.trusted = False
        self.ty = None          # set by checker: the InterfaceType


@dataclass
class VariantDecl:
    name: str
    fields: Optional[list]      # [Field], or None for a variant written without brackets
    pos: Pos


@dataclass
class EnumDecl:
    name: str
    variants: list              # [VariantDecl]
    methods: list               # [FnDecl]
    pos: Pos
    public: bool = False
    params: list = field(default_factory=list)      # `enum Name<T>`: the type parameters
    generic_base: str = None    # set by generics.py: the generic this is an instance of

    def __post_init__(self):
        self.file = None
        self.trusted = False


@dataclass
class ModuleDecl:
    """`module public`: the first line of a file in a trusted directory that application
    code may import. Without it such a file is internal to Raven."""
    public: bool
    pos: Pos

    def __post_init__(self):
        self.file = None
        self.trusted = False


@dataclass
class Import:
    """`import module: Name, Name`: brings names defined in another file into this one."""
    module: str
    module_pos: Pos
    names: list                 # [(name, Pos)]
    pos: Pos

    def __post_init__(self):
        self.file = None
        self.trusted = False


@dataclass
class Program:
    items: list = field(default_factory=list)
    generics: dict = field(default_factory=dict)    # set by generics.py: name -> template
    instances: dict = field(default_factory=dict)   # set by generics.py: name -> instance
