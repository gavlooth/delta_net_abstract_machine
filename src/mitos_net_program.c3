module delta_net_abstract_machine;

import delta_net_abstract_machine::mitos;

// These are local graph rewrite rules. User bodies live on Fan/Replicator/Eraser
// wires; an operation never contains a source-expression or executable-body ID.
enum DeltaNetOperationKind : uint
{
 NET_CALL,
 NET_GENERIC_CALL,
 NET_CONSTRUCT,
 NET_MATCH,
 NET_PRIMITIVE,
 NET_TYPE_VALUE,
 NET_TYPE_OF,
 NET_ASSERT_TYPE,
 NET_SPREAD,
 NET_GATHER,
 NET_ARRAY_OF,
 NET_ARRAY_LENGTH,
 NET_ARRAY_AT,
 NET_FOR_EACH,
 NET_HANDLE,
 NET_PERFORM,
 NET_RESUME,
 NET_ABORT,
 NET_JOIN,
 NET_RETURN,
 NET_HANDLER_RETURN,
 NET_FOR_EACH_NEXT,
 NET_JOIN_WAIT,
 // Control application binds whole values, unlike lifted source application.
 NET_INVOKE,
 NET_AUTO_JOIN,
}

// Parameters, continuation, and handler scope are connected graph operands.
// A generic template also binds its resolved type variables before parameters.
// Captured lexical values remain connected to their binders on sharing wires.
struct DeltaNetSignature
{
 mitos::MethodTypePattern[] parameters;
 mitos::MethodTypePattern result;
 String[] type_variables;
 // Owned names aligned with NET_FUNCTION auxiliaries after the Fan body.
 String[] captured_type_variables;
 // Non-type lexical capture auxiliaries follow captured_type_variables.
 // They expose only values actually used by a source lambda, for lifting.
 uint lexical_captures;
 mitos::ResolvedEffectRow effects;
 mitos::TypeId runtime_type;
 uint span;
 // Immutable application descriptor matching this callable's explicit arity.
 uint call_operation;
 bool internal;
}

struct DeltaNetClause
{
 mitos::EffectId effect;
 mitos::OperationId operation;
 mitos::TypeId[] parameters;
 mitos::TypeId result;
 uint span;
 bool multi;
}

// Metadata is immutable and pointer-free when serialized. All branch bodies,
// continuations, captured variables and handler parents are graph connections,
// not callbacks or offsets into an expression interpreter.
struct DeltaNetOperation
{
 DeltaNetOperationKind kind;
 uint span;
 uint target;
 uint arity;
 ulong source_order;
 ulong origin;
 mitos::TypeId type_id;
 mitos::EffectId effect;
 mitos::TypeId[] parameters;
 uint[] constructors;
 uint[] branch_arities;
 DeltaNetClause[] clauses;
 bool stateful;
 bool internal;
}

struct DeltaNetTemplate
{
 Net graph;
 NetRef root;
 uint signature;
 uint source_function;
 bool initialized;
}

struct DeltaExecutableImage
{
 Allocator allocator;
 DeltaNetTemplate[] methods;
 DeltaNetSignature[] signatures;
 DeltaNetOperation[] operations;
 uint return_call;
 uint result_assertion;
 uint continuation_signature;
 uint handler_return;
 uint for_each_next;
 Net entry;
 NetRef root;
 bool entry_initialized;
}

struct DeltaNetCompileResult
{
 Allocator allocator;
 DeltaExecutableImage image;
 mitos::MitosDiagnostic[] diagnostics;
}

// A rule context owns diagnostics, not a parallel expression interpreter.
// Pending computation and values remain in the mutable Net.
struct DeltaNetRuntime
{
	Allocator allocator;
	mitos::DeltaProgram* program;
	DeltaExecutableImage* image;
	Net* net;
	DeltaHostService* host;
	DeltaNetEffectControl* effects;
	DeltaNetExecution* execution;
	// Non-global owned-practical lane context. It is installed only for the
	// duration of one execution-owned preparation/commit transaction.
	void* owned_lane_context;
	DeltaDiagnostic diagnostic;
	bool failed;
	// Runtime-only origin allocator; source assignment origins are unchanged.
	ulong next_origin;
	// Publisher-owned D04 phase version. Initialized nonzero at execution init
	// and incremented at each serial phase transition (delta_serial_run owns
	// the increment via delta_net_advance_phase).
	ulong phase_version;
}

fn bool DeltaNetCompileResult.ok(&self)
{
 return self.diagnostics.len == 0 && self.image.entry_initialized;
}

fn void DeltaNetSignature.deinit(&self, Allocator allocator)
{
 foreach (&parameter : self.parameters) parameter.deinit(allocator);
 alloc::free(allocator, self.parameters);
 self.result.deinit(allocator);
 foreach (name : self.type_variables) alloc::free(allocator, name);
 alloc::free(allocator, self.type_variables);
 foreach (name : self.captured_type_variables) { alloc::free(allocator, name); }
 alloc::free(allocator, self.captured_type_variables);
 self.effects.deinit(allocator);
 *self = {};
}

fn void DeltaNetOperation.deinit(&self, Allocator allocator)
{
 alloc::free(allocator, self.constructors);
 alloc::free(allocator, self.parameters);
 alloc::free(allocator, self.branch_arities);
 foreach (&clause : self.clauses) alloc::free(allocator, clause.parameters);
 alloc::free(allocator, self.clauses);
 *self = {};
}

fn void DeltaNetTemplate.deinit(&self)
{
 if (self.initialized) { self.graph.free(); }
 *self = {};
}

fn void DeltaExecutableImage.deinit(&self)
{
 if (!self.allocator) { return; }
 foreach (&method : self.methods) method.deinit();
 alloc::free(self.allocator, self.methods);
 foreach (&signature : self.signatures) signature.deinit(self.allocator);
 alloc::free(self.allocator, self.signatures);
 foreach (&operation : self.operations) operation.deinit(self.allocator);
 alloc::free(self.allocator, self.operations);
 if (self.entry_initialized) { self.entry.free(); }
 *self = {};
}

fn void DeltaNetCompileResult.deinit(&self)
{
 self.image.deinit();
 foreach (&diagnostic : self.diagnostics) diagnostic.deinit();
 alloc::free(self.allocator, self.diagnostics);
 *self = {};
}
