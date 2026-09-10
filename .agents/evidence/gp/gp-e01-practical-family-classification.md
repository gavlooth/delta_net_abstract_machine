# GP-E01 — Practical rule family classification

Exhaustive classification of every practical rule family across the Mitos
runtime. Production API: `DeltaPracticalFamily` (7 families),
`DeltaPracticalEligibility` (3 states), `DeltaPracticalFamilyProperties`
(bounds + representation needs), `delta_practical_classify(type,
operation_kind, has_host_effect)`, `delta_practical_family_properties(family)`
in `src/net_model.c3`.

Explicit check: **no arithmetic slice is called full practical coverage.**
Fixed-shape arithmetic is one family among seven; the remaining six families
(dispatch, selection, spread/gather, handlers/state, cells, opaque native)
are documented below with equal weight.
The classifier takes the operation kind as `DeltaNetOperationKind` directly
(same module; named `case NET_*` in the switch, no raw numbers). Per the
production table: INVOKE groups with CALL/GENERIC_CALL/AUTO_JOIN as nominal
dispatch (control application binding, needs callee template); RETURN groups
with the generic-selection kinds as resilient result forwarding.


## 1. Fixed-shape arithmetic / comparisons

- Practical agent types and operations: `I64_AGENT` values; `NET_OPERATION_AGENT`
  with `NET_PRIMITIVE` (kind 4: `DELTA_PRIMITIVE_ADD/SUBTRACT/MULTIPLY/DIVIDE/
  REMAINDER/EQUAL/LESS/LESS_EQUAL/GREATER/GREATER_EQUAL`).
- Read set: the two operand value nodes, their `payload`/`type_id`, the
  operation descriptor (`target` into the primitive table).
- Mutations / Write set: erases the operation node and both operand edges;
  creates one `I64_AGENT` result node with its principal + wire. No storage,
  no text, no new authorities.
- Allocation bounds: max_nodes 4, max_ports 7, max_wires 1,
  max_payload_bytes 15 * sizeof(NetRef).
- Retained resources: none (no String, no storage handle, no authority).
- Possible errors & diagnostics: divide/remainder by zero (RULE_ERROR);
  invalid primitive descriptor; inconsistent spread assignments on lifted
  operands; metadata/allocation exhaustion.
- Effect behavior & concurrency: pure and parallel. No effect row, no host
  coordination, no ordering constraints; commutes with disjoint work.
- Representation needs: none of callee template, heap payload, host
  coordination.
- Eligibility status: `ELIGIBLE_OWNED_PLAN` — first owned-plan family in
  GP-E02+.

## 2. Nominal / closure dispatch

- Practical agent types and operations: `NET_FUNCTION_AGENT` closures;
  `NET_OPERATION_AGENT` with `NET_CALL`, `NET_GENERIC_CALL`, `NET_INVOKE`,
  `NET_AUTO_JOIN`.
- Read set: callee function node (auxiliaries = body wire, bound variable,
  lexical captures, type-variable bindings), call-site argument ports,
  callee signature descriptor (`DeltaNetSignature`: arity, captured type
  variables, lexical capture count, effects row), generic method table for
  `NET_GENERIC_CALL`.
- Mutations / Write set: instantiates the callee template body (beta);
  creates sharing replicators over lexical captures; retires the call node
  and its application edges; binds fresh occurrence orders on wrappers.
- Allocation bounds: max_nodes 64, max_ports 256, max_wires 256,
  max_payload_bytes 64 * 8 * sizeof(NetRef).
- Retained resources: callee template reference (immutable image data, not
  owned); copied capture wires; effect authority aliases when the closure
  carries an effect epoch.
- Possible errors & diagnostics: arity mismatch; unready callee/arguments
  (BLOCKED, not an error); invalid signature descriptor; incompatible spread
  assignments across alternatives; closure identity space exhaustion;
  live-Cell duplication by capture lifting; allocation exhaustion.
- Effect behavior & concurrency: ordered coordinator. Dispatch instantiates
  shared structure and threads handler scope; must not interleave with a
  concurrent rewrite of the same callee wires.
- Representation needs: callee template (yes); heap payload (no); host
  coordination (no).
- Eligibility status: `ELIGIBLE_ORDERED_COORDINATOR` — runs under the
  coordinator, explicitly ordered, no GP-G/GP-I prerequisite.

## 3. Generic selection

- Practical agent types and operations: `CONSTRUCTOR_AGENT`,
  `TYPE_VALUE_AGENT`, `STRING_AGENT` (immutable scalar values),
  `NET_BRANCH_AGENT`, `NET_DEMAND_AGENT`; `NET_OPERATION_AGENT` with
  `NET_CONSTRUCT`, `NET_MATCH`, `NET_TYPE_VALUE`, `NET_TYPE_OF`,
  `NET_ASSERT_TYPE`, `NET_ARRAY_LENGTH`, `NET_ARRAY_AT`, `NET_RETURN`.
- Read set: scrutinee value node + its constructor tag/payload, branch
  table (`constructors`, `branch_arities`), selected arm body wire,
  asserted/queried `type_id`, array length/payload for indexing.
- Mutations / Write set: replaces the match/construct node with the selected
  arm wiring; erases non-taken arm edges; creates at most one wrapper
  replicator per alternative. Fixed small fan-out.
- Allocation bounds: max_nodes 16, max_ports 64, max_wires 16,
  max_payload_bytes 16 * 2 * sizeof(NetRef).
- Retained resources: immutable String bytes for `STRING_AGENT` (copied on
  share); no storage handle; no authority.
- Possible errors & diagnostics: no matching arm; constructor arity/layout
  mismatch; type assertion failure with measured diagnostic; array
  out-of-bounds; live Cell embedded in a constructor value; allocation
  exhaustion.
- Effect behavior & concurrency: pure (selection itself performs no effect).
  Arm bodies may be effectful, but the selection step only rewires.
- Representation needs: none of callee template, heap payload, host
  coordination.
- Eligibility status: `ELIGIBLE_OWNED_PLAN` — pure fixed-shape selection,
  owned-plan eligible alongside arithmetic.

## 4. Spread lift / gather

- Practical agent types and operations: `ARRAY_AGENT`,
  `NET_ITERATION_CURSOR_AGENT`; `NET_OPERATION_AGENT` with `NET_SPREAD`,
  `NET_GATHER`, `NET_ARRAY_OF`, `NET_FOR_EACH`, `NET_FOR_EACH_NEXT`,
  `NET_JOIN`, `NET_JOIN_WAIT`.
- Read set: source alternative replicator (arity = branch count, origin,
  delta levels), per-alternative element types (must agree on one concrete
  element type), iteration cursor state, array storage metadata for
  `ARRAY_OF`.
- Mutations / Write set: lifts one operation per alternative (Cartesian
  fan-out over branches); creates child replicators/erasers per branch;
  gather flattens coordinates into an `ARRAY_AGENT`; retires the spread
  node. Scales with `DELTA_NET_MAX_ALTERNATIVES`-class fan-out.
- Allocation bounds: max_nodes 256, max_ports 1024, max_wires 1024,
  max_payload_bytes 1024 * 2 * sizeof(NetRef).
- Retained resources: array storage handles (`agent_type_supports_storage`);
  per-branch sharing wires; observable origin identities.
- Possible errors & diagnostics: incompatible spread assignments; mixed
  element types; spread with no compatible alternatives; gather without a
  spread / exceeding bounded alternative count; live Cell replication;
  origin space exhaustion; allocation exhaustion.
- Effect behavior & concurrency: impure (fan-out creates shared structure)
  but coordinator-ordered, not host-bound. Branches reduce independently
  after lifting.
- Representation needs: heap payload (yes, alternative plan arrays +
  storage); callee template (no); host coordination (no).
- Eligibility status: `ELIGIBLE_ORDERED_COORDINATOR` — explicitly ordered
  under the coordinator.

## 5. Handlers / State / Resumptions

- Practical agent types and operations: `NET_HANDLER_SCOPE_AGENT`,
  `NET_RESUMPTION_AGENT`; `NET_OPERATION_AGENT` with `NET_HANDLE`,
  `NET_PERFORM`, `NET_RESUME`, `NET_ABORT`, `NET_HANDLER_RETURN`.
- Read set: handler scope node (clauses, parameters, stateful flag),
  performed effect operation descriptor, resumption continuations,
  effect authority table (`DeltaNetAuthority` aliases, epochs), handler
  parent links.
- Mutations / Write set: installs handler scope authorities; suspends the
  current continuation into a resumption agent on `PERFORM`; resumes/aborts
  continuations; retires consumed resumptions; converts cell holders on
  retirement.
- Allocation bounds: max_nodes 64, max_ports 256, max_wires 64,
  max_payload_bytes 64 * 8 * sizeof(NetRef).
- Retained resources: effect authority leases/aliases; resumption
  continuations; handler clause metadata (immutable image data).
- Possible errors & diagnostics: unhandled effect (no enclosing scope);
  unauthenticated/exhausted effect authority; unhandled external graph
  request; state/type mismatch on resume; allocation exhaustion.
- Effect behavior & concurrency: stateful and host-coordinated. Handler
  installation and resumption are ordered; external completions arrive via
  the host boundary and must be joined, never raced.
- Representation needs: heap payload (yes, authority/continuation records);
  host coordination (yes); callee template (no).
- Eligibility status: `ELIGIBLE_ORDERED_COORDINATOR` — explicitly ordered;
  stateful/host-effectful operations (op.stateful || op.effect != 0) instead
  classify `PRACTICAL_OPAQUE_NATIVE` (see family 7).

## 6. Affine Cells

- Practical agent types and operations: `NET_CELL_AGENT` (create/read/write/
  freeze lower to cell operations through the Cells effect surface).
- Read set: cell holder node, stored value, holder generation, freeze state.
- Mutations / Write set: create installs a holder; write replaces the stored
  value; read shares the value wire; freeze converts the holder and retires
  write capability. Exactly one live alias: duplication is refused.
- Allocation bounds: max_nodes 8, max_ports 32, max_wires 8,
  max_payload_bytes 8 * 8 * sizeof(NetRef).
- Retained resources: cell authority (affine, single owner); stored value
  ownership.
- Possible errors & diagnostics: duplicating a live Cell (capture lifting,
  constructor/array/gather/spread embedding each refuse); use after freeze;
  unauthenticated holder; allocation exhaustion.
- Effect behavior & concurrency: affine-stateful, host-coordinated. Cell
  operations serialize on the holder; never duplicated across branches.
- Representation needs: heap payload (yes, holder record); host coordination
  (yes); callee template (no).
- Eligibility status: `ELIGIBLE_AWAITS_PREREQUISITE` — awaits GP-G05 (cell
  ownership discipline) as the named prerequisite.

## 7. Opaque native / FFI calls

- Practical agent types and operations: any `NET_OPERATION_AGENT` with
  `has_host_effect` (op.stateful || op.effect != 0); non-practical core types
  (`FAN`, `REPLICATOR`, `ERASER`) also classify here as unknown/opaque;
  unknown future operation discriminants fall through here by default.
- Read set: host request descriptor (callback, lifetime, ABI version),
  argument values, host resource slots and their generations.
- Mutations / Write set: registers a host job and suspends (BLOCKED);
  on completion, installs the host-provided value and retires the request.
  Graph effects are opaque to the local rules.
- Allocation bounds: max_nodes 64, max_ports 256, max_wires 256,
  max_payload_bytes 64 * 8 * sizeof(NetRef).
- Retained resources: host job binding, retained completion context,
  resource tokens.
- Possible errors & diagnostics: unsupported host ABI; unregistered external
  operation; resource generation conflict; cancelled request; host worker
  start failure; allocation exhaustion.
- Effect behavior & concurrency: host-bound. Suspends the local frontier and
  waits on an external completion; cancellation and acknowledgement are
  host-mediated.
- Representation needs: heap payload (yes, job record); host coordination
  (yes); callee template (no).
- Eligibility status: `ELIGIBLE_AWAITS_PREREQUISITE` — awaits GP-G06/GP-I
  (FFI ownership / Vulkan native path) as the named prerequisite.
