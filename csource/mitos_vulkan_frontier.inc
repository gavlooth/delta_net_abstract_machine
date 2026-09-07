/* Device phases: discovery, priority claims, winner selection,
 * allocation-free rewrite, retirement, and a resumable rooted coordinator.
 * The persistent entry executes every phase within one workgroup. */
/* Resolve the one mutable owner from either wire endpoint. A principal pair
 * and an eligible unpaired merge retain their coordinator rule precedence.
 * A Demand discarded through its sole auxiliary is the same allocation-free
 * identity splice, but retains the practical-rule counter. */
bool mv_discarded_demand_host_touches(uint demand) {
 if(mv_host_touches(demand)) return true;
 uint peer=mv_p(mv_other(d[demand+5u])),owner=d[peer+4u];
 return owner!=MV_NONE && mv_host_touches(mv_n(owner));
}
uint mv_parallel_unary(uint wire) {
 uint w=mv_w(wire);if(d[w+2u]==0u) return MV_NONE;
 for(uint side=0u;side<2u;side++) {
  uint endpoint=d[w+4u+side],p=mv_p(endpoint);
  if(d[p+4u]==MV_NONE || d[p+6u]!=0u) continue;
  uint eraser=mv_n(d[p+4u]),demand=mv_auxiliary_demand(eraser);
  if(demand!=MV_NONE && !mv_discarded_demand_host_touches(demand)) return demand;
 }
 for(uint side=0u;side<2u;side++) {
  uint principal=d[w+4u+side],p=mv_p(principal),peer=mv_p(d[w+5u-side]);
  if(d[p+4u]==MV_NONE || d[p+6u]!=0u || (d[peer+4u]!=MV_NONE && d[peer+6u]==0u)) continue;
  uint n=mv_n(d[p+4u]);
  if(d[n+2u]==0u || d[n+4u]!=0u || d[n+5u]!=principal || d[n+7u]!=1u
   || d[n+10u]!=0u || d[n+11u]!=0u) continue;
  uint aux=mv_aux(n,0u),ap=mv_p(aux);
  if(mv_u64(ap+10u)!=uint64_t(0) || mv_host_touches(n)) continue;
  uint owner=d[peer+4u];
  if(owner!=MV_NONE && d[peer+6u]==3u) {
   uint other=mv_n(owner);
   if(other!=n && d[other+4u]==0u && d[other+10u]==0u && d[other+11u]==0u) continue;
  }
  owner=d[mv_p(mv_other(aux))+4u];
  if(owner!=MV_NONE && d[mv_n(owner)+4u]==2u) continue;
  return n;
 }
 return MV_NONE;
}
bool mv_parallel_pair(uint wire) {
 uint w=mv_w(wire);if(d[w+2u]==0u) return false;
 uint ap=mv_p(d[w+4u]),bp=mv_p(d[w+5u]);
 if(d[ap+4u]==MV_NONE || d[bp+4u]==MV_NONE || d[ap+6u]!=0u || d[bp+6u]!=0u) return false;
 uint a=mv_n(d[ap+4u]),b=mv_n(d[bp+4u]),ak=d[a+4u],bk=d[b+4u];
 if(mv_host_touches(a) || mv_host_touches(b)) return false;
 if(ak==1u&&bk==1u) return true;
 if(ak==2u&&bk==2u) return true;
 if(ak!=0u || bk!=0u || d[a+11u]!=0u || d[b+11u]!=0u || d[a+7u]!=d[b+7u] || d[a+7u]>32u || mv_u64(a+8u)!=mv_u64(b+8u)) return false;
 for(uint side=0u;side<2u;side++) {
  uint n=side==0u?a:b;
  if(mv_decay_ready(n)) return false;
 }
 for(uint i=0u;i<d[a+7u];i++) if(mv_u64(mv_p(mv_aux(a,i))+10u)!=mv_u64(mv_p(mv_aux(b,i))+10u)) return false;
 return true;
}
bool mv_parallel_eligible(uint wire) {
 return mv_parallel_unary(wire)!=MV_NONE || mv_parallel_pair(wire);
}
uint mv_frontier_push(uint port,uint used) {
 if(used==MV_NONE || used==512u) return MV_NONE;s[S_PENDING+used++]=mv_other(port);return used;
}
/* Only administrative calls may advance beyond the first demanded redex.
 * Prove concrete, unwrapped immutable captures and argument compatibility
 * before selecting a rule that could otherwise publish a later error. */
bool mv_frontier_value(uint value) {
 if(value==MV_NONE) return false;
 uint used=1u,visited=0u;
 MV_LOCAL(pending,512,P_TRAVERSAL);MV_AT(pending,0)=value;
 while(used!=0u) {
  uint n=MV_AT(pending,--used),kind=d[n+4u];
  if(++visited>65536u) return false;
  if(kind==MV_I64 || kind==MV_STRING || kind==MV_TYPE) continue;
  if(kind!=MV_ARRAY && kind!=MV_CONSTRUCTOR) return false;
  if(d[n+7u]>512u-used) return false;
  for(uint i=0u;i<d[n+7u];i++) {
   uint child=mv_value_at(mv_aux(n,i));if(child==MV_NONE) return false;
   MV_AT(pending,used++)=child;
  }
 }
 return true;
}
bool mv_frontier_call(uint n) {
 if(d[n+4u]!=MV_OPERATION || mv_host_pending((n-MV_NOFF)/MV_NODE_WORDS)!=0u) return false;
 uint peer=mv_p(mv_other(d[n+5u]));
 if(d[peer+4u]!=MV_NONE && d[peer+6u]==0u) {
  uint kind=d[mv_n(d[peer+4u])+4u];if(kind==0u || kind==2u) return false;
 }
 uint op=mv_op(d[n+17u]),arity=d[n+7u],operands=d[op+1u]+(d[op+2u]!=0u?1u:0u);
 if((d[op]!=0u && d[op]!=23u) || operands==0u || arity!=operands+(d[op+2u]!=0u?0u:2u)) return false;
 uint function=mv_value_at(mv_aux(n,0u));
 if(function==MV_NONE || d[function+4u]!=MV_FUNCTION || d[function+17u]>=d[H_SIG_COUNT]) return false;
 uint sig=mv_sig(d[function+17u]),sx=mv_sx(sig);
 if(d[sig+7u]==0u || d[sig]!=d[op+2u] || d[sig+1u]!=operands-1u || d[sig+3u]!=0u
  || d[sx+2u]!=0u || d[function+7u]!=d[sig+2u]+1u
  || d[function+7u]+arity>1025u || d[MV_META_OFF+d[sx]]>1u) return false;
 for(uint i=1u;i<d[function+7u];i++) if(!mv_frontier_value(mv_value_at(mv_aux(function,i)))) return false;
 for(uint i=1u;i<arity;i++) {
  uint value=mv_value_at(mv_aux(n,i));
  if(value==MV_NONE || mv_unwrap(value)!=value || !mv_ready(value)) return false;
  if(i<operands) {
   if(!mv_frontier_value(value)) return false;
   uint pattern=MV_META_OFF+d[MV_META_OFF+d[sx+1u]+i-1u];
   if(d[pattern]>1u || (d[pattern]==1u && !mv_compatible(d[value+16u],d[pattern+1u]))) return false;
  }
 }
 return true;
}
void mv_frontier_enqueue(uint wire) {
 uint w=mv_w(wire),q=MV_QOFF+d[H_FRONTIER_COUNT]++*MV_QUEUE_WORDS;
 d[q]=wire;d[q+1u]=d[w];d[q+2u]=d[w+1u];d[q+3u]=MV_QUEUE_QUEUED;d[w+6u]=s[S_EPOCH];
}
void mv_frontier_prepare(uint stop,INOUT uint discovery_delay) {
 if(s[S_MODE]!=S_IDLE) return;
 d[H_FRONTIER_COUNT]=0u;d[H_FRONTIER_COMMITTED]=0u;d[H_QUEUED]=0u;
 if(d[H_STATE]==MV_FAILED || d[H_STATE]==MV_BOUNDARY || d[H_STATE]==MV_CANCELLED || d[H_STATE]==MV_QUIESCENT || d[H_STEPS]>=stop) return;
 if(d[H_CANCEL]!=0u) {d[H_STATE]=MV_CANCELLED;return;}
 if(mv_host_ordered()) {mv_host_boundary();return;}
 d[H_DEFERRED]=0u;d[H_HOST_COUNT]=0u;
 s[S_CLAIM_COUNT]=0u;
 // During the delay, a valid append-only watermark proves index completeness.
 // In-place eraser conversions register themselves; lookup rejects dead entries.
 // Refresh on new records, invalidity/saturation, or the next rooted discovery.
 if(discovery_delay==0u || s[S_ERASER_VALID]==0u
  || s[S_ERASER_SCANNED]!=d[H_NODES]) mv_refresh_erasers();
 // A recent empty frontier permits bounded serial work, not skipped rule,
 // cancellation, native-ordering, or eraser checks. New erasers were indexed
 // above; the complete descending lookup remains available on saturation.
 if(discovery_delay!=0u) {
  discovery_delay--;s[S_ERASER_CURSOR]=d[H_NODES];mv_serial_begin();return;
 }
 mv_traversal_begin();
 uint used=mv_frontier_push(d[MV_ROFF+d[H_ROOT_INDEX]*MV_ROOT_WORDS],0u),visited=0u;
 uint maximum=min(d[H_QCAP],stop-d[H_STEPS]);
 /* With no queued pair this loop visits every node without mutation. Retain
  * its live-eraser upper bound for the descending serial scan; in particular,
  * an eraser-free graph needs no second node scan. Zero capacity skips discovery. */
 s[S_ERASER_CURSOR]=maximum==0u?d[H_NODES]:0u;
 uint erasers=s[S_ERASER_VALID]!=0u?s[S_ERASER_COUNT]:d[H_NODES];
 for(uint i=0u;i<erasers && d[H_FRONTIER_COUNT]<maximum;i++) {
  uint id=s[S_ERASER_VALID]!=0u?s[S_ERASER_NODES+i]:i,n=mv_n(id);
  if(d[n+2u]==0u || d[n+4u]!=2u) continue;
  s[S_ERASER_CURSOR]=id+1u;
  uint wire=d[mv_p(d[n+5u])+5u];
  if(d[mv_w(wire)+6u]!=s[S_EPOCH] && mv_parallel_eligible(wire)) mv_frontier_enqueue(wire);
 }
 while(used!=0u && used!=MV_NONE && d[H_FRONTIER_COUNT]<maximum) {
  if(++visited>65536u) {used=MV_NONE;break;}
  uint incoming=s[S_PENDING+--used],p=mv_p(incoming);if((d[p+13u]&~1u)==s[S_EPOCH]) continue;d[p+13u]=s[S_EPOCH];
  if(d[p+4u]==MV_NONE) continue;
  uint n=mv_n(d[p+4u]),principal=d[n+5u],pp=mv_p(principal),wire=d[pp+5u],w=mv_w(wire),kind=d[n+4u];
  if(d[w+6u]!=s[S_EPOCH] && mv_parallel_eligible(wire)) mv_frontier_enqueue(wire);
  if(incoming==principal && d[H_FRONTIER_COUNT]==1u && s[S_PREPARATIONS]<32u && mv_frontier_call(n)) {
   uint q=MV_QOFF;
   d[q]=wire;d[q+1u]=d[w];d[q+2u]=d[w+1u];d[q+3u]=MV_QUEUE_INFLIGHT;
   d[H_FRONTIER_COUNT]=0u;d[H_QUEUED]=1u;d[H_INFLIGHT]=1u;
   s[S_ROOT]=mv_other(d[MV_ROFF+d[H_ROOT_INDEX]*MV_ROOT_WORDS]);
   s[S_USED]=0u;s[S_ERASER_CURSOR]=0u;s[S_INCOMING]=principal;s[S_NODE]=n;
   s[S_MODE]=S_LEAF;s[S_PREPARATIONS]++;return;
  }
  if(kind==1u) {
   if(d[pp+7u]==1u && incoming==mv_aux(n,0u)) {used=mv_frontier_push(mv_aux(n,1u),used);used=mv_frontier_push(principal,used);}
  } else if(kind==0u) {
   if(d[pp+7u]==1u) used=mv_frontier_push(principal,used);
   else for(uint i=d[n+7u];i!=0u;i--) used=mv_frontier_push(mv_aux(n,i-1u),used);
  } else if(kind==MV_DEMAND) used=mv_frontier_push(principal,used);
  else if(kind!=2u && kind!=MV_CURSOR) {
   uint first=kind==MV_FUNCTION?1u:0u;
   for(uint i=d[n+7u];i>first;i--) used=mv_frontier_push(mv_aux(n,i-1u),used);
  }
 }
 d[H_QUEUED]=d[H_FRONTIER_COUNT];
 s[S_PREPARATIONS]=0u;
 if(d[H_FRONTIER_COUNT]==0u) {
  // Exhaustion, not a bounded/overflowed partial traversal, proves emptiness.
  if(used==0u && maximum!=0u) discovery_delay=15u;
  mv_serial_begin();
 }
 else {d[H_STATE]=MV_YIELDED;d[H_DISPATCHES]++;}
}
bool mv_claim_word(uint word,uint priority,bool claim) {
 if(claim) {
  // Exactly the first claimant logs this word. The shared atomic count and
  // coherent SSBO log are both published by the phase barrier before selection;
  // bounded-log overflow retains the complete table-clear retirement path.
  if(atomicMax(d[word],priority)==0u) {
   uint index=atomicAdd(s[S_CLAIM_COUNT],1u);
   if(index<MV_CLAIM_WORD_CAPACITY) scheduler[S_CLAIM_WORDS+index]=word;
  }
  return true;
 }
 return d[word]==priority;
}
bool mv_footprint(uint wire,uint priority,bool claim) {
 uint w=mv_w(wire),unary=mv_parallel_unary(wire),a=unary,b=MV_NONE;
 if(unary==MV_NONE) {
  if(!mv_parallel_pair(wire)) return false;
  a=mv_n(d[mv_p(d[w+4u])+4u]);b=mv_n(d[mv_p(d[w+5u])+4u]);
 }
 /* Boundary owners are immutable during these allocation-free rules. Claim
  * each touched endpoint, not its whole collector. A rule consuming that
  * collector claims every owned port, so it still conflicts with this job. */
 for(uint side=0u;side<(unary==MV_NONE?2u:1u);side++) {
  uint n=side==0u?a:b;
  if(!mv_claim_word(n+3u,priority,claim)) return false;
  for(uint i=0u;i<=d[n+7u];i++) {
   uint id=i==0u?d[n+5u]:mv_aux(n,i-1u),p=mv_p(id),peer=mv_p(mv_other(id));
   if(!mv_claim_word(p+3u,priority,claim) || !mv_claim_word(peer+3u,priority,claim)
    || !mv_claim_word(mv_w(d[p+5u])+3u,priority,claim)) return false;
  }
 }
 return true;
}
bool mv_frontier_valid(uint q) {
 uint wire=d[q];if(wire>=d[H_WIRES]) return false;
 uint w=mv_w(wire);
 return d[w+2u]!=0u && d[w]==d[q+1u] && d[w+1u]==d[q+2u];
}
void mv_frontier_claim(uint index) {
 if(index>=d[H_FRONTIER_COUNT]) return;
 uint q=MV_QOFF+index*MV_QUEUE_WORDS,priority=MV_NONE-index;
 if(mv_frontier_valid(q)) mv_footprint(d[q],priority,true);
}
void mv_frontier_select(uint index) {
 if(index>=d[H_FRONTIER_COUNT]) return;
 uint q=MV_QOFF+index*MV_QUEUE_WORDS,priority=MV_NONE-index;
 bool winner=mv_frontier_valid(q) && mv_footprint(d[q],priority,false);
 if(winner) {
  d[q+3u]=MV_QUEUE_INFLIGHT;uint concurrent_count=atomicAdd(d[H_INFLIGHT],1u)+1u;atomicMax(d[H_PEAK_CLAIMS],concurrent_count);
 } else {d[q+3u]=MV_QUEUE_DEFERRED;atomicAdd(d[H_DEFERRED],1u);atomicAdd(d[H_CLAIM_CONFLICTS],1u);}
}
uint mv_parallel_apply(uint wire) {
 uint unary=mv_parallel_unary(wire);
 if(unary!=MV_NONE) {
  uint principal=d[unary+5u],aux=mv_aux(unary,0u),kind=d[unary+4u];
  mv_splice(principal,aux);
  d[mv_p(principal)+2u]=0u;d[mv_p(aux)+2u]=0u;d[unary+2u]=0u;
  if(kind==MV_DEMAND) MV_COUNT(H_PRACTICAL);else MV_COUNT(H_DECAY);
  return 1u;
 }
 if(!mv_parallel_pair(wire)) return 3u;
 uint w=mv_w(wire),a=mv_n(d[mv_p(d[w+4u])+4u]),b=mv_n(d[mv_p(d[w+5u])+4u]);
 uint kind=d[a+4u];
 if(kind==2u) {mv_retire_pair(a,b,wire);MV_COUNT(H_ERASER_ERASER);return 1u;}
 uint count=kind==1u?2u:d[a+7u];
 for(uint i=0u;i<count;i++) {
  uint x=mv_aux(a,i),y=mv_aux(b,i);mv_splice(x,y);
  d[mv_p(x)+2u]=0u;d[mv_p(y)+2u]=0u;
 }
 mv_retire_pair(a,b,wire);
 if(kind==1u) {MV_COUNT(H_BETA);} else {MV_COUNT(H_REP_ANNIHILATION);}
 return 1u;
}
void mv_frontier_rewrite(uint index) {
 if(index>=d[H_FRONTIER_COUNT]) return;uint q=MV_QOFF+index*MV_QUEUE_WORDS;
 if(d[q+3u]!=MV_QUEUE_INFLIGHT) return;
 uint concurrent_count=atomicAdd(d[H_ACTIVE_REWRITES],1u)+1u;atomicMax(d[H_PEAK_REWRITES],concurrent_count);memoryBarrierBuffer();
 uint action=mv_frontier_valid(q)?mv_parallel_apply(d[q]):3u;
 memoryBarrierBuffer();atomicAdd(d[H_ACTIVE_REWRITES],MV_NONE);
 if(action==1u) {
  d[q+3u]=MV_QUEUE_COMPLETED;atomicAdd(d[H_COMPLETED],1u);atomicAdd(d[H_STEPS],1u);
  atomicAdd(d[H_PARALLEL_STEPS],1u);atomicAdd(d[H_FRONTIER_COMMITTED],1u);
 } else {
  d[q+3u]=MV_QUEUE_FAILED;atomicExchange(d[H_STATE],MV_FAILED);atomicExchange(d[H_ERROR],MV_ERROR_RULE);atomicAdd(d[H_FAILED],1u);
 }
}
void mv_frontier_retire(uint index,uint stride) {
 if(s[S_MODE]!=S_IDLE) return;
 uint claims=s[S_CLAIM_COUNT];
 if(claims<=MV_CLAIM_WORD_CAPACITY) {
  for(uint i=index;i<claims;i+=stride) d[scheduler[S_CLAIM_WORDS+i]]=0u;
 } else {
  for(uint i=index;i<d[H_NODES];i+=stride) d[mv_n(i)+3u]=0u;
  for(uint i=index;i<d[H_PORTS];i+=stride) d[mv_p(i)+3u]=0u;
  for(uint i=index;i<d[H_WIRES];i+=stride) d[mv_w(i)+3u]=0u;
 }
 if(index==0u) {
  if(d[H_FRONTIER_COMMITTED]>1u) d[H_PARALLEL_ROUNDS]++;
  d[H_FRONTIER_COUNT]=0u;d[H_INFLIGHT]=0u;d[H_QUEUED]=0u;
 }
}
