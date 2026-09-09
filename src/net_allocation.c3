module delta_net_abstract_machine;

import delta_net_abstract_machine::mitos;
import std::collections::list;

// Non-graph buffers retain their admission until their final owner retires.
alias DeltaWorkspaceReserve = fn bool(usz, void*);
alias DeltaWorkspaceRelease = fn void(usz, void*);

struct DeltaDiagnostic
{
 Allocator allocator;
 String message;
 mitos::MitosSpan span;
 usz workspace_bytes;
 DeltaWorkspaceRelease release_workspace;
 void* workspace_context;
}

fn DeltaDiagnostic* DeltaDiagnostic.init(
 &self,
 Allocator allocator,
 String message,
 mitos::MitosSpan span = {}
)
{
 *self = {
  .allocator = allocator,
  .message = message.copy(allocator),
  .span = span,
 };
 return self;
}

fn bool DeltaDiagnostic.init_admitted(
 &self, Allocator allocator, String message, mitos::MitosSpan span,
 DeltaWorkspaceReserve reserve, DeltaWorkspaceRelease release, void* context
)
{
 if (!self.allocate_admitted(allocator, message.len, span, reserve, release, context))
 { return false; }
 ((char[])self.message)[..] = ((char[])message)[..];
 return true;
}

fn bool DeltaDiagnostic.allocate_admitted(
 &self, Allocator allocator, usz bytes, mitos::MitosSpan span,
 DeltaWorkspaceReserve reserve, DeltaWorkspaceRelease release, void* context
)
{
 *self = { .span = span };
 if (!reserve || !release)
 {
  self.message = "Incomplete Delta diagnostic metadata admission";
  return false;
 }
 if (bytes > (usz)sz::max || !reserve(bytes, context))
 {
  self.message = "Delta diagnostic metadata limit exceeded";
  return false;
 }
 char[]? buffer = alloc::new_array_try(allocator, char, (sz)bytes);
 if (catch buffer)
 {
  release(bytes, context);
  self.message = "Could not allocate Delta diagnostic";
  return false;
 }
 *self = { .allocator = allocator, .message = (String)buffer, .span = span,
  .workspace_bytes = bytes, .release_workspace = release,
  .workspace_context = context };
 return true;
}

fn void DeltaDiagnostic.deinit(&self)
{
	if (self.allocator) { alloc::free(self.allocator, self.message); }
	if (self.release_workspace && self.workspace_bytes)
	{ self.release_workspace(self.workspace_bytes, self.workspace_context); }
	*self = { };
}

const usz DELTA_MAX_MATERIALIZATION_BYTES = 64 * 1024 * 1024;

fn bool delta_charge_materialization_bytes(
	usz* bytes,
	usz amount,
	DeltaDiagnostic* diagnostic,
	Allocator allocator
) @private
{
	if (amount > DELTA_MAX_MATERIALIZATION_BYTES
		|| *bytes > DELTA_MAX_MATERIALIZATION_BYTES - amount)
	{
		diagnostic.init(
			allocator,
			"DeltaProgram graph exceeds the total materialization byte limit"
		);
		return false;
	}
	*bytes += amount;
	return true;
}

fn bool delta_charge_materialization_items(
	usz* bytes,
	usz count,
	usz item_size,
	DeltaDiagnostic* diagnostic,
	Allocator allocator
) @private
{
	if (count && item_size > DELTA_MAX_MATERIALIZATION_BYTES / count)
	{
		diagnostic.init(
			allocator,
			"DeltaProgram graph exceeds the total materialization byte limit"
		);
		return false;
	}
	return delta_charge_materialization_bytes(
		bytes, count * item_size, diagnostic, allocator
	);
}

fn bool delta_materialization_arena_growth(
	SlotId next_id,
	SlotId free_head,
	sz pages_size,
	sz pages_capacity,
	usz page_capacity,
	usz page_size,
	usz count,
	usz* growth
) @private
{
	*growth = 0;
	if (!count) return true;
	// Materialization only appends to fresh Nets. Refuse a reused arena rather
	// than guess how many free-list pushes avoid page allocation.
	if (free_head != stable_slot_arena::INVALID_SLOT_ID
		|| next_id > (SlotId)usz::max
		|| pages_size < 0
		|| pages_capacity < pages_size
		|| !page_capacity
		|| !page_size
		|| count > usz::max - (usz)next_id) return false;
	usz final_next_id = (usz)next_id + count;
	usz required_pages = final_next_id / page_capacity;
	if (final_next_id % page_capacity) required_pages++;
	usz existing_pages = (usz)pages_size;
	if (required_pages < existing_pages) return false;
	usz new_pages = required_pages - existing_pages;
	if (new_pages > DELTA_MAX_MATERIALIZATION_BYTES / page_size) return false;
	usz page_bytes = new_pages * page_size;

	usz old_capacity = (usz)pages_capacity;
	usz new_capacity = old_capacity;
	while (new_capacity < required_pages)
	{
		if (!new_capacity)
		{
			new_capacity = 16;
		}
		else
		{
			if (new_capacity > (usz)sz::max / 2) return false;
			new_capacity *= 2;
		}
	}
	usz added_pointers = new_capacity - old_capacity;
	if (added_pointers > DELTA_MAX_MATERIALIZATION_BYTES / (usz)void*::size)
	{
		return false;
	}
	usz pointer_bytes = added_pointers * (usz)void*::size;
	if (pointer_bytes > DELTA_MAX_MATERIALIZATION_BYTES - page_bytes) return false;
	*growth = page_bytes + pointer_bytes;
	return true;
}

fn bool delta_charge_materialization_arena(
	usz* bytes,
	SlotId next_id,
	SlotId free_head,
	sz pages_size,
	sz pages_capacity,
	usz page_capacity,
	usz page_size,
	usz count,
	DeltaDiagnostic* diagnostic,
	Allocator allocator
) @private
{
	usz growth;
	if (!delta_materialization_arena_growth(
		next_id,
		free_head,
		pages_size,
		pages_capacity,
		page_capacity,
		page_size,
		count,
		&growth
	))
	{
		diagnostic.init(
			allocator,
			"DeltaProgram graph exceeds the total materialization byte limit"
		);
		return false;
	}
	return delta_charge_materialization_bytes(
		bytes, growth, diagnostic, allocator
	);
}

// Match the persistent allocations made by Net constructors: StableSlotArena
// page growth (including page-pointer List capacity) and owned auxiliary refs.
fn bool delta_charge_materialized_agents(
	Net* net,
	usz* bytes,
	usz arity,
	usz agent_count,
	usz wire_count,
	DeltaDiagnostic* diagnostic,
	Allocator allocator
) @private
{
	if (arity == usz::max
		|| agent_count > usz::max / (arity + 1)
		|| (arity && agent_count > usz::max / arity))
	{
		diagnostic.init(
			allocator,
			"DeltaProgram graph exceeds the total materialization byte limit"
		);
		return false;
	}
	usz port_count = agent_count * (arity + 1);
	usz auxiliary_count = agent_count * arity;
	return delta_charge_materialization_arena(
			bytes,
			net.nodes.next_id,
			net.nodes.free_head,
			net.nodes.pages.size,
			net.nodes.pages.capacity,
			stable_slot_arena::STABLE_SLOT_PAGE_CAPACITY{Node},
			(usz)stable_slot_arena::StableSlotPage{Node}::size,
			agent_count,
			diagnostic,
			allocator
		)
		&& delta_charge_materialization_arena(
			bytes,
			net.ports.next_id,
			net.ports.free_head,
			net.ports.pages.size,
			net.ports.pages.capacity,
			stable_slot_arena::STABLE_SLOT_PAGE_CAPACITY{Port},
			(usz)stable_slot_arena::StableSlotPage{Port}::size,
			port_count,
			diagnostic,
			allocator
		)
		&& delta_charge_materialization_items(
			bytes, auxiliary_count, (usz)NetRef::size, diagnostic, allocator
		)
		&& delta_charge_materialization_arena(
			bytes,
			net.wires.next_id,
			net.wires.free_head,
			net.wires.pages.size,
			net.wires.pages.capacity,
			stable_slot_arena::STABLE_SLOT_PAGE_CAPACITY{Wire},
			(usz)stable_slot_arena::StableSlotPage{Wire}::size,
			wire_count,
			diagnostic,
			allocator
		);
}

