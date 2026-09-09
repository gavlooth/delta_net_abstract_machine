module delta_net_abstract_machine;
import std::atomic::types;

// Work identities belong to an execution, not an arena address or slot generation.
// This issuer is separate from native-request and arena-reservation authorities.
Atomic{ulong} delta_work_execution_issuer @private;

struct DeltaWorkToken
{
 ulong execution;
}

struct DeltaWorkAuthority
{
 DeltaWorkToken token;
 DeltaWorkAuthority* owner;
 Net* net;
 bool live;
}

fn ulong delta_work_issue_execution(Atomic{ulong}* issuer) @private
{
 while (true)
 {
  ulong previous = issuer.load();
  if (previous >= ulong::max - 1) { return 0; }
  ulong expected = previous;
  if (issuer.compare_exchange(&expected, previous + 1)) { return previous + 1; }
 }
}

// The address-stable execution owns this single active ledger entry. Opening a
// fresh run always issues a new token, including when its Net address is reused.
fn bool DeltaWorkAuthority.open(&self, Net* net)
{
 if (self.live || !net) { return false; }
 ulong identity = delta_work_issue_execution(&delta_work_execution_issuer);
 if (!identity) { return false; }
 *self = { .token = { .execution = identity }, .owner = self, .net = net, .live = true };
 return true;
}

// Authenticate before exposing the graph. A rejected token causes no arena read.
fn Net* DeltaWorkAuthority.resolve(&self, DeltaWorkToken token)
{
 if (!self.live || self.owner != self || !token.execution || token.execution != self.token.execution)
 { return null; }
 return self.net;
}

// The execution calls this only after its work users quiesce and before Net.free.
// Revoked tokens never become valid again, even if this ledger entry is reopened.
fn void DeltaWorkAuthority.revoke(&self)
{
 if (self.owner != self) { return; }
 self.live = false;
 self.net = null;
}
