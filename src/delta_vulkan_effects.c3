module delta_net_abstract_machine;
import delta_net_abstract_machine::mitos;

const uint DELTA_VK_RESOURCE_AUTHORITY = 16;

// The unchanged host authority table is the lease manifest during a dispatch.
// A resource authority already owns one service lease (not one per alias), so
// neither export nor a failed import acquires/releases a native callback. The
// coordinator must keep this runtime and its host service alive and exclusive.
fn bool delta_vk_resource_leases_valid(DeltaNetRuntime* runtime)
{
 usz[DELTA_HOST_MAX_RESOURCES] leases;
 bool resources = false;
 foreach (&record : runtime.effects.authorities[:runtime.effects.used])
 {
  if (record.kind != NET_AUTH_RESOURCE || !record.aliases) continue;
  if (record.state != NET_AUTH_LIVE || record.multi || record.aborted
   || record.resource_slot >= leases.len) return false;
  leases[record.resource_slot]++; resources = true;
 }
 if (!resources) return true;
 DeltaHostService* service = runtime.host;
 if (!service || !service.initialized || service.owner != service || service.runtime != runtime) return false;
 service.mutex.lock(); defer service.mutex.unlock();
 foreach (slot, count : leases)
 {
  if (!count) continue;
  DeltaHostResource* resource = &service.resources[slot];
  if (!resource.active || resource.leases < count || !resource.token.high || !resource.token.low
   || !resource.token.generation || resource.token.slot != (usz)slot) return false;
 }
 foreach (&record : runtime.effects.authorities[:runtime.effects.used])
 {
  if (record.kind == NET_AUTH_RESOURCE && record.aliases
   && service.resources[record.resource_slot].type_id != record.result_type) return false;
 }
 return true;
}

// Cells, resumptions and resources share append-only owner indices. Resource
// indices authenticate against the host manifest; slot numbers, native tokens,
// pointers and callback ownership never enter device memory.
fn bool delta_vk_export_authorities(DeltaNetRuntime* runtime, uint* d)
{
 uint[DELTA_NET_EFFECT_LIMIT] owners;
 uint[DELTA_NET_EFFECT_LIMIT] aliases;
 foreach (&owner : owners) *owner = uint::max;
 if (!delta_net_effect_control_valid(runtime) || !delta_vk_resource_leases_valid(runtime)) return false;
 Net* net = runtime.net;
 delta_vk_put64(d, 77, runtime.effects.ordered_commits);
 for (SlotId i = 0; i < net.nodes.next_id; i++)
 {
  if (!net.nodes.contains_id(i)) continue;
  Node* value = net.nodes.get_ref_id(i);
  if (value.type != NET_RESUMPTION_AGENT && (value.type != NET_CELL_AGENT || value.agent.practical.auxiliaries.len)) continue;
  NetRef node = net.nodes.generation_ref(i);
  DeltaNetAuthorityAlias* entry = delta_net_alias(runtime, node);
  DeltaNetAuthority* authority = delta_net_authority(runtime, node);
  if (!entry || !authority || authority.state == NET_AUTH_RELEASED || entry.authority >= owners.len
   || authority.aliases > DELTA_NET_EFFECT_ALIAS_LIMIT
   || (value.type == NET_RESUMPTION_AGENT) != (authority.kind == NET_AUTH_RESUME)) return false;
  aliases[entry.authority]++;
  usz n = d[6] + (usz)i * 32;
  if (owners[entry.authority] == uint::max) owners[entry.authority] = (uint)i;
  d[n + 29] = owners[entry.authority]; d[n + 25] = (uint)authority.aliases;
  d[n + 28] = (uint)(authority.kind == NET_AUTH_CELL ? authority.element_type : authority.result_type);
  d[n + 30] = (uint)authority.state | (authority.multi ? (uint)4 : 0) | (authority.aborted ? (uint)8 : 0);
  if (authority.kind == NET_AUTH_RESUME) { delta_vk_put64(d, n + 22, authority.scope_identity); }
  else
  {
   bool resource = authority.kind == NET_AUTH_RESOURCE;
   d[n + 22] = resource ? uint::max : delta_vk_index(authority.holder);
   d[n + 23] = 0; d[n + 24] = uint::max;
   if (resource)
   {
    if (value.agent.practical.type_id != (uint)authority.result_type) return false;
    d[n + 30] |= DELTA_VK_RESOURCE_AUTHORITY;
   }
   else if (authority.state == NET_AUTH_LIVE)
   {
    if (!net.nodes.contains_ref(authority.holder) || !net.interfaces.contains_ref(authority.root)) return false;
    uint port = delta_vk_index(net.interfaces.get_ref(authority.root).port);
    for (uint j = 0; j < d[16]; j++)
    {
     if (d[d[17] + j * 4] == port) { d[n + 24] = j; break; }
    }
    if (d[n + 24] == uint::max) return false;
   }
  }
 }
 foreach (index, &record : runtime.effects.authorities[:runtime.effects.used])
 { if (record.aliases != aliases[index]) return false; }
 return true;
}

fn bool delta_vk_prepare_authorities(DeltaNetRuntime* runtime, uint* d, uint[] owners, usz* count)
{
 if (!delta_net_effect_control_valid(runtime) || owners.len != d[4]
  || !delta_vk_resource_leases_valid(runtime)) return false;
 foreach (&owner : owners) *owner = uint::max;
 DeltaNetEffectControl* control = runtime.effects;
 uint[DELTA_NET_EFFECT_LIMIT] original;
 uint[DELTA_NET_EFFECT_LIMIT] references;
 bool[DELTA_NET_EFFECT_LIMIT] reserved;
 foreach (&owner : original) *owner = uint::max;
 *count = control.used; usz aliases = 0;
 // Recover the export owner from the still-unmodified host graph. In particular
 // a dead device owner remains authenticated by its original slot generation.
 for (SlotId i = 0; i < runtime.net.nodes.next_id; i++)
 {
  if (!runtime.net.nodes.contains_id(i)) continue;
  NetRef node = runtime.net.nodes.generation_ref(i);
  DeltaNetAuthorityAlias* entry = delta_net_alias(runtime, node);
  if (!entry) continue;
  if (entry.authority >= control.used || i >= d[4]) return false;
  uint index = (uint)entry.authority;
  if (original[index] != uint::max) continue;
  original[index] = (uint)i; owners[i] = index; reserved[index] = true;
  DeltaNetAuthority* record = &control.authorities[index];
  usz n = d[6] + (usz)i * 32;
  uint flags = d[n + 30];
  bool resource = record.kind == NET_AUTH_RESOURCE;
  if (delta_vk_get64(d, n) != node.generation || d[n + 29] != i
   || d[n + 4] != (uint)(record.kind == NET_AUTH_RESUME ? AgentType.NET_RESUMPTION_AGENT : AgentType.NET_CELL_AGENT)
   || d[n + 28] != (uint)(record.kind == NET_AUTH_CELL ? record.element_type : record.result_type)
   || d[n + 16] != runtime.net.nodes.get_ref(node).agent.practical.type_id
   || (flags & ~(uint)31) || ((flags & DELTA_VK_RESOURCE_AUTHORITY) != 0) != resource
   || (flags & 3) > 2 || ((flags & 4) != 0) != record.multi
   || record.aborted && !(flags & 8) || (uint)record.state > (flags & 3)) return false;
  if (record.kind == NET_AUTH_RESUME && delta_vk_get64(d, n + 22) != record.scope_identity) return false;
  if (resource && (d[n + 22] != uint::max || d[n + 23] || d[n + 24] != uint::max
   || flags != DELTA_VK_RESOURCE_AUTHORITY && flags != (DELTA_VK_RESOURCE_AUTHORITY | (uint)2))) return false;
 }
 foreach (index, &record : control.authorities[:control.used])
 { if (record.aliases && original[index] == uint::max) return false; }
 for (usz i = 0; i < d[4]; i++)
 {
  usz n = d[6] + i * 32;
  if (!d[n + 2] || (d[n + 4] != (uint)AgentType.NET_RESUMPTION_AGENT
   && (d[n + 4] != (uint)AgentType.NET_CELL_AGENT || d[n + 7]))) continue;
  uint owner = d[n + 29];
  if (owner >= d[4] || ++aliases > control.aliases.len) return false;
  usz o = d[6] + (usz)owner * 32;
  if (d[o + 29] != owner || d[o + 4] != d[n + 4] || (d[o + 30] & 3) == 2
   || d[n + 28] != d[o + 28] || d[n + 16] != d[o + 16]
   || (d[n + 30] & DELTA_VK_RESOURCE_AUTHORITY) != (d[o + 30] & DELTA_VK_RESOURCE_AUTHORITY)) return false;
  if (owners[owner] == uint::max)
  {
   // Only device-created Cell/resumption rules may introduce an owner. A new
   // resource owner, including one copied from a genuine token, is forbidden.
   if (owner < runtime.net.nodes.next_id || (d[o + 30] & DELTA_VK_RESOURCE_AUTHORITY)) return false;
   usz slot = *count;
   if (slot == control.authorities.len)
   {
    slot = 0;
    while (slot < control.used && (reserved[slot] || control.authorities[slot].aliases
     || control.authorities[slot].state != NET_AUTH_RELEASED)) slot++;
    if (slot == control.used) return false;
   }
   else { (*count)++; }
   owners[owner] = (uint)slot; reserved[slot] = true;
  }
  uint index = owners[owner]; references[index]++;
  // Existing aliases cannot switch to a different affine authority.
  if (i < runtime.net.nodes.next_id && runtime.net.nodes.contains_id((SlotId)i))
  {
   DeltaNetAuthorityAlias* previous = delta_net_alias(runtime, runtime.net.nodes.generation_ref((SlotId)i));
   if (previous && previous.authority != index) return false;
  }
 }
 foreach (owner, index : owners)
 {
  if (index == uint::max) continue;
  usz n = d[6] + (usz)owner * 32;
  if (d[n + 25] != references[index] || (!references[index]) != ((d[n + 30] & 3) == 2)) return false;
 }
 return true;
}

// No failure is possible after publication begins. Keep original authority
// indices and resource records; rebuilding aliases never transfers their lease.
fn void delta_vk_commit_authorities(DeltaNetRuntime* runtime, uint* d, NetRef[] nodes, NetRef[] roots, uint[] owners, usz count)
{
 DeltaNetEffectControl* control = runtime.effects;
 foreach (&entry : control.aliases) *entry = {};
 control.used = count; control.alias_count = 0;
 control.ordered_commits = delta_vk_get64(d, 77);
 foreach (i, index : owners)
 {
  if (index == uint::max) continue;
  usz n = d[6] + (usz)i * 32;
  uint flags = d[n + 30];
  DeltaNetAuthority* record = &control.authorities[index];
  if (flags & DELTA_VK_RESOURCE_AUTHORITY)
  {
   record.aliases = 0;
   record.state = (DeltaNetAuthorityState)(flags & 3);
   if (record.state == NET_AUTH_RELEASED)
   {
    runtime.host.mutex.lock();
    delta_host_release_resource(runtime.host, record.resource_slot);
    runtime.host.mutex.unlock();
   }
   continue;
  }
  bool cell = d[n + 4] == (uint)AgentType.NET_CELL_AGENT;
  *record = { .kind = cell ? NET_AUTH_CELL : NET_AUTH_RESUME, .state = (DeltaNetAuthorityState)(flags & 3),
   .multi = (flags & 4) != 0, .aborted = (flags & 8) != 0,
   .root = cell && d[n + 24] != uint::max ? roots[d[n + 24]] : INVALID_NET_REF,
   .holder = cell && d[n + 22] != uint::max ? nodes[d[n + 22]] : INVALID_NET_REF,
   .element_type = cell ? (mitos::TypeId)d[n + 28] : mitos::TYPE_ID_INVALID,
   .result_type = (mitos::TypeId)(cell ? d[n + 16] : d[n + 28]),
   .scope_identity = cell ? 0 : delta_vk_get64(d, n + 22) };
 }
 for (usz i = 0; i < d[4]; i++)
 {
  usz n = d[6] + i * 32;
  if (!d[n + 2] || (d[n + 4] != (uint)AgentType.NET_RESUMPTION_AGENT
   && (d[n + 4] != (uint)AgentType.NET_CELL_AGENT || d[n + 7]))) continue;
  DeltaNetAuthorityAlias* entry = delta_net_alias(runtime, nodes[i], true);
  assert(entry && !entry.live);
  usz authority = owners[d[n + 29]];
  *entry = { .node = nodes[i], .authority = authority, .live = true, .occupied = true };
  control.authorities[authority].aliases++; control.alias_count++;
 }
}
