#include "mitos_vulkan_scratch.inc"
bool mv_kind(uint k) {
 return k<=2u || k==MV_I64 || k==MV_STRING || k==MV_CONSTRUCTOR || k==MV_TYPE || k==MV_ARRAY
  || k==MV_OPERATION || k==MV_DEMAND || k==MV_FUNCTION || k==MV_HANDLER || k==MV_BRANCH || k==MV_CURSOR || k==MV_RESUMPTION || k==MV_CELL;
}
uint mv_op(CX uint descriptor) { return MV_META_OFF+descriptor*MV_OP_WORDS; }
uint mv_sig(CX uint descriptor) { return MV_META_OFF+d[H_OP_COUNT]*MV_OP_WORDS+descriptor*MV_SIG_WORDS; }
#include "mitos_vulkan_types.inc"
void mv_move(CX uint from, uint to) {
 uint a=mv_p(CA from),b=mv_p(CA to),w=mv_w(CA d[a+5u]);
 if(d[w+4u]==from) d[w+4u]=to;else d[w+5u]=to;
 d[b+5u]=d[a+5u];d[a+5u]=MV_NONE;
}
void mv_drop(CX uint n) {
 uint principal=d[n+5u],p=mv_p(CA principal);
 for(uint i=0u;i<=d[n+7u];i++) {
  uint id=i==0u?principal:mv_aux(CA n,i-1u);p=mv_p(CA id);
  if(d[p+5u]!=MV_NONE) {
   uint other=mv_other(CA id);d[mv_p(CA other)+5u]=MV_NONE;d[mv_w(CA d[p+5u])+2u]=0u;
  }
  d[p+2u]=0u;
 }
 d[n+2u]=0u;
}
uint mv_fresh(CX uint kind,uint arity,uint polarity) {
 uint principal=mv_port(CA MV_NONE,0u,polarity,MV_NONE);
 uint id=mv_node(CA kind,principal,arity),n=mv_n(CA id);
 for(uint i=0u;i<arity;i++) {
  uint p=mv_port(CA id,kind==1u?i+1u:3u,kind==1u?(i==0u?1u-polarity:polarity):1u-polarity,MV_NONE);
  if(kind!=1u) { d[mv_p(CA p)+12u]=1u;mv_set64(CA mv_p(CA p)+8u,uint64_t(i)); }
  mv_link(CA n,i,p);
 }
 return id;
}
bool mv_value_kind(CX uint n) {
 uint k=d[n+4u];return k==MV_I64 || k==MV_STRING || k==MV_TYPE || k==MV_CONSTRUCTOR || k==MV_ARRAY || k==MV_FUNCTION || k==MV_HANDLER || k==MV_BRANCH || k==MV_CURSOR || k==MV_RESUMPTION || k==MV_CELL || (k==0u&&d[n+11u]!=0u);
}
uint mv_value_at(CX uint port) {
 uint p=mv_p(CA mv_other(CA port));if(d[p+4u]==MV_NONE || d[p+6u]!=0u || d[p+7u]!=0u) return MV_NONE;
 uint n=mv_n(CA d[p+4u]);return mv_value_kind(CA n)?n:MV_NONE;
}
/* Bounded structural readiness, not evaluation. Function bodies are never
 * traversed; only their explicit capture connections are demanded. */
uint mv_unwrap(CX uint n);
bool mv_ready(CX uint value) {
 if(value==MV_NONE || !mv_value_kind(CA value)) return false;
 uint kind=d[value+4u],first=kind==MV_FUNCTION?1u:0u;
 if(kind==MV_CURSOR || kind==MV_CELL || d[value+7u]==first) return true;
 /* Frames bound nesting, not collection width; a wide flat array needs one
  * frame rather than one pending slot per element. */
 MV_LOCAL(nodes,512,P_TRAVERSAL);MV_LOCAL(positions,512,P_TRAVERSAL+512u);
 uint depth=1u,visited=1u;MV_AT(nodes,0)=value;MV_AT(positions,0)=first;
 while(depth!=0u) {
  uint at=depth-1u,n=MV_AT(nodes,at),i=MV_AT(positions,at);
  if(i==d[n+7u]) {depth--;continue;}
  MV_AT(positions,at)=i+1u;
  uint child=mv_value_at(CA mv_aux(CA n,i));
  if(child==MV_NONE || ++visited>1000000u) return false;
  uint bare=mv_unwrap(CA child);
  if(d[n+4u]==MV_FUNCTION && (bare==MV_NONE || d[bare+4u]==0u)) return false;
  kind=d[child+4u];first=kind==MV_FUNCTION?1u:0u;
  if(kind==MV_CURSOR || kind==MV_CELL || d[child+7u]==first) continue;
  if(depth==512u) return false;
  MV_AT(nodes,depth)=child;MV_AT(positions,depth)=first;depth++;
 }
 return true;
}
/* Read-only demand discovery shared by leaf execution and device traversal.
 * Effect/control rules own their validation order and are never bypassed. */
uint mv_leaf_dependency(CX uint n) {
 uint kind=d[n+4u],first=0u,count=d[n+7u];
 if(kind==MV_DEMAND) return mv_ready(CA mv_value_at(CA d[n+5u]))?MV_NONE:d[n+5u];
 if(kind==MV_OPERATION) {
  uint op=mv_op(CA d[n+17u]),operation=d[op];
  if((operation>=14u && operation<=18u) || (operation>=20u && operation<=22u) || operation==24u) return MV_NONE;
  count=(operation==0u || operation==23u || operation==3u)?count:d[op+1u];
 } else {
  if(!mv_value_kind(CA n) || kind==MV_CURSOR || kind==MV_CELL) return MV_NONE;
  first=kind==MV_FUNCTION?1u:0u;
 }
 for(uint i=first;i<count;i++) {
  uint port=mv_aux(CA n,i);
  if(!mv_ready(CA mv_value_at(CA port))) return port;
 }
 return MV_NONE;
}
#include "mitos_vulkan_spread.inc"
#include "mitos_vulkan_authority.inc"
/* Pivot zero is the source principal; other pivots are auxiliary index + 1.
 * Reuse external ports, but retain each clone's original principal/aux roles. */
uint mv_practical_pair(CX uint a,uint b,uint wire,uint pivot) {
 uint ak=d[a+4u],bk=d[b+4u];
 bool first_is_source=ak>2u || (ak==0u&&d[a+11u]!=0u);
 uint source=first_is_source?a:b,other=first_is_source?b:a;
 if((d[source+4u]<=2u && !(d[source+4u]==0u&&d[source+11u]!=0u)) || d[other+4u]>2u || d[other+4u]==1u) return 0u;
 uint count=d[other+4u]==2u?0u:d[other+7u],arity=d[source+7u];
 if(pivot>arity) return 3u;
 uint interacting=pivot==0u?d[source+5u]:mv_aux(CA source,pivot-1u);
 if(!mv_authority_shareable(CA source,count)) return 2u;
 if(d[other+4u]==0u && d[other+11u]!=0u) return 0u;
 if(count!=0u && arity>0x3fffffffu/count) return 2u;
 uint cells=count*arity;
 if(count>0xffffffffu-arity || !mv_space(CA count+arity,2u*cells,cells,2u*cells)) return 2u;
 uint64_t identity=mv_u64(CA source+22u);bool fresh_identity=d[source+4u]==MV_FUNCTION && count!=0u && identity==uint64_t(0);
 if(fresh_identity) {identity=mv_u64(CA 52u);if(identity==uint64_t(0)||identity==~uint64_t(0)) return 3u;}
 uint first=d[H_NODES];
 for(uint i=0u;i<count;i++) {
  uint branch=mv_aux(CA other,i),principal=branch;
  if(pivot!=0u) principal=mv_port(CA MV_NONE,0u,d[mv_p(CA d[source+5u])+7u],MV_NONE);
  uint copy=mv_node(CA d[source+4u],principal,arity),n=mv_n(CA copy);
  for(uint k=16u;k<MV_NODE_WORDS;k++) d[n+k]=d[source+k];
  if(d[source+4u]==MV_FUNCTION) mv_set64(CA n+22u,identity);
  if(d[source+4u]==0u) mv_rep_metadata(CA n,source,mv_u64(CA source+8u),true);
  for(uint j=0u;j<arity;j++) {
   uint model=mv_aux(CA source,j),p;
   if(j+1u==pivot) {
    p=branch;uint port=mv_p(CA p);d[port+4u]=copy;d[port+6u]=3u;d[port+7u]=d[mv_p(CA model)+7u];
   } else p=mv_port(CA copy,3u,d[mv_p(CA model)+7u],model);
   mv_link(CA n,j,p);
  }
 }
 for(uint j=0u;j<arity;j++) {
  uint slot=j<pivot?j:j+1u,port=slot==0u?d[source+5u]:mv_aux(CA source,slot-1u);
  uint child=mv_node(CA count==0u?2u:0u,port,count),n=mv_n(CA child);
  if(count!=0u) mv_rep_metadata(CA n,other,mv_u64(CA other+8u),false);
  for(uint i=0u;i<count;i++) {
   uint model=mv_aux(CA other,i),p=mv_port(CA child,3u,1u-d[mv_p(CA d[n+5u])+7u],model);
   uint copy=mv_n(CA first+i),target=slot==0u?d[copy+5u]:mv_aux(CA copy,slot-1u);
   mv_link(CA n,i,p);mv_connect(CA p,target);
  }
 }
 /* The reused pivot auxiliaries still held the duplicator's signed deltas
  * until every propagated Replicator copied them. Now restore source roles. */
 if(pivot!=0u) {
  uint model=mv_p(CA interacting);
  for(uint i=0u;i<count;i++) {
   uint port=mv_p(CA mv_aux(CA other,i));
   for(uint k=8u;k<13u;k++) d[port+k]=d[model+k];
  }
 }
 if(fresh_identity) mv_set64(CA 52u,identity+uint64_t(1));
 mv_authority_shared(CA source,count);
 d[mv_p(CA interacting)+2u]=0u;d[mv_p(CA d[other+5u])+2u]=0u;
 d[source+2u]=0u;d[other+2u]=0u;d[mv_w(CA wire)+2u]=0u;d[H_PRACTICAL]++;return 1u;
}
/* Decay is allocation-free and preserves the retained link allocation and
 * signed deltas. Unknown or observable Replicators must never decay. The
 * read-only predicate also excludes these transitions from parallel pairs. */
bool mv_decay_ready(CX uint n) {
 if(d[n+4u]!=0u || d[n+10u]!=0u || d[n+11u]!=0u) return false;
 uint count=d[n+7u];
 if(count==0u || (count==1u && mv_u64(CA mv_p(CA mv_aux(CA n,0u))+10u)==uint64_t(0))) return true;
 for(uint i=0u;i<count;i++) {
  uint peer=mv_p(CA mv_other(CA mv_aux(CA n,i))),owner=d[peer+4u];
  if(owner!=MV_NONE) {uint other=mv_n(CA owner);if(d[other+2u]!=0u && d[other+4u]==2u) return true;}
 }
 return false;
}
uint mv_decay(CX uint n) {
 if(!mv_decay_ready(CA n)) return 0u;
 uint count=d[n+7u],kept=0u;
 for(uint i=0u;i<count;i++) {
  uint port=mv_aux(CA n,i),p=mv_p(CA port),peer=mv_p(CA mv_other(CA port)),owner=d[peer+4u];
  if(owner!=MV_NONE) {
   uint other=mv_n(CA owner);
   if(d[other+2u]!=0u && d[other+4u]==2u) {
    d[other+2u]=0u;d[mv_w(CA d[p+5u])+2u]=0u;d[peer+2u]=0u;d[p+2u]=0u;continue;
   }
  }
  mv_link(CA n,kept,port);mv_set64(CA p+8u,uint64_t(kept++));
 }
 d[n+7u]=kept;
 if(kept==0u) {
  d[n+4u]=2u;
#ifdef MV_DEVICE_SCHEDULE
  mv_note_eraser(n);
#endif
 }
 else if(kept==1u && mv_u64(CA mv_p(CA mv_aux(CA n,0u))+10u)==uint64_t(0)) {
  uint principal=d[n+5u],aux=mv_aux(CA n,0u);
  mv_splice(CA principal,aux);d[mv_p(CA principal)+2u]=0u;d[mv_p(CA aux)+2u]=0u;d[n+2u]=0u;
 }
 d[H_DECAY]++;return 1u;
}
/* Unpaired unary/merge rules run before principal pairs, as in the serial
 * scheduler. They retain signed level deltas, not just the branch indices. */
uint mv_merge(CX uint n) {
 if(d[n+4u]!=0u || d[n+11u]!=0u) return 0u;
 uint p=d[n+5u],peer=mv_p(CA mv_other(CA p));
 if(d[peer+4u]!=MV_NONE && d[peer+6u]==3u) {
  uint a=mv_n(CA d[peer+4u]);
  int64_t offset=int64_t(mv_u64(CA peer+10u));
  uint64_t level=mv_u64(CA n+8u),parent_level=mv_u64(CA a+8u);
  bool promotable=d[n+10u]==0u || (offset>=int64_t(0) && level>=parent_level && level-parent_level<=uint64_t(offset));
  if(a!=n && d[a+4u]==0u && d[a+10u]==0u && d[a+11u]==0u && promotable) {
   uint old=d[a+7u],count=d[n+7u];if(old==0u || count>0xffffffffu-old+1u || !mv_space(CA 0u,0u,0u,old-1u+count)) return 2u;
   for(uint i=0u;i<count;i++) {
    int64_t delta=int64_t(mv_u64(CA mv_p(CA mv_aux(CA n,i))+10u));
    if((offset>int64_t(0)&&delta>int64_t(0x7ffffffffffffffful)-offset)||(offset<int64_t(0)&&delta<int64_t(0x8000000000000000ul)-offset)) return 3u;
   }
   uint start=d[H_LINKS],used=0u;d[H_LINKS]+=old-1u+count;
   for(uint i=0u;i<old;i++) {
    uint port=mv_aux(CA a,i);
    if(port==mv_other(CA p)) {
     for(uint j=0u;j<count;j++) {
      uint child=mv_aux(CA n,j),cp=mv_p(CA child);d[MV_LOFF+start+used++]=child;d[cp+4u]=d[peer+4u];
      mv_set64(CA cp+10u,mv_u64(CA cp+10u)+uint64_t(offset));
     }
    } else d[MV_LOFF+start+used++]=port;
   }
   uint bridge=mv_other(CA p);d[mv_w(CA d[mv_p(CA p)+5u])+2u]=0u;d[mv_p(CA p)+2u]=0u;d[mv_p(CA bridge)+2u]=0u;d[n+2u]=0u;
   d[a+6u]=start;d[a+7u]=used;
   for(uint i=0u;i<used;i++) mv_set64(CA mv_p(CA mv_aux(CA a,i))+8u,uint64_t(i));
   d[H_MERGE]++;return 1u;
  }
 }
 return mv_decay(CA n);
}
uint mv_continuation(CX uint operation,uint value_slot,uint handler_slot) {
 uint value=mv_fresh(CA 1u,2u,0u),handler=mv_fresh(CA 1u,2u,0u);
 uint vb=mv_fresh(CA 0u,1u,1u),hb=mv_fresh(CA 0u,1u,1u);
 uint box=mv_fresh(CA MV_FUNCTION,1u,0u),bn=mv_n(CA box);
 d[bn+16u]=9u;d[bn+17u]=d[H_CONTINUATION];
 uint vn=mv_n(CA value),hn=mv_n(CA handler),vbn=mv_n(CA vb),hbn=mv_n(CA hb);
 mv_set64(CA vbn+8u,uint64_t(1));mv_set64(CA hbn+8u,uint64_t(1));
 mv_set64(CA mv_p(CA mv_aux(CA vbn,0u))+10u,~uint64_t(0));mv_set64(CA mv_p(CA mv_aux(CA hbn,0u))+10u,~uint64_t(0));
 mv_connect(CA mv_aux(CA bn,0u),d[vn+5u]);mv_connect(CA mv_aux(CA vn,0u),d[hn+5u]);
 mv_connect(CA mv_aux(CA hn,0u),d[operation+5u]);
 mv_connect(CA mv_aux(CA vn,1u),d[vbn+5u]);mv_connect(CA mv_aux(CA vbn,0u),mv_aux(CA operation,value_slot));
 mv_connect(CA mv_aux(CA hn,1u),d[hbn+5u]);mv_connect(CA mv_aux(CA hbn,0u),mv_aux(CA operation,handler_slot));
 return box;
}

bool mv_tail_assignment_path(CX uint from,uint to) {
 uint peer=mv_p(CA mv_other(CA from)),target=mv_p(CA to);
 for(uint index=0u;index<=64u;index++) {
  if(peer==target) return true;
  if(d[peer+4u]==MV_NONE) return false;
  uint wrapper=mv_n(CA d[peer+4u]);
  if(d[wrapper+4u]!=MV_BRANCH || peer!=mv_p(CA d[wrapper+5u])
   || d[wrapper+7u]!=1u || mv_u64(CA wrapper+18u)==uint64_t(0)) return false;
  peer=mv_p(CA mv_other(CA mv_aux(CA wrapper,0u)));
 }
 return false;
}
bool mv_tail_assignments_equal(CX uint function,MV_REF(origins),MV_REF(branches),uint count);
/* Practical Function sharing may carry a generated continuation body through
 * unary, unobservable, unpaired Replicators. Follow only the exact auxiliary
 * to principal chain, with a fixed traversal bound, before matching the
 * generated assertion body. */
uint mv_tail_first_fan(CX uint function) {
 if(function==MV_NONE || d[function+4u]!=MV_FUNCTION || d[function+7u]!=1u) return MV_NONE;
 uint port=mv_p(CA mv_other(CA mv_aux(CA function,0u)));
 for(uint visited=0u;visited<=128u;visited++) {
  if(d[port+4u]==MV_NONE) return MV_NONE;
  uint node=mv_n(CA d[port+4u]),kind=d[node+4u];
  if(kind==1u) return mv_p(CA d[node+5u])==port?node:MV_NONE;
  if(visited==128u || kind!=0u || d[node+10u]!=0u || d[node+11u]!=0u
   || d[node+7u]!=1u || port!=mv_p(CA mv_aux(CA node,0u))
   || d[port+6u]!=3u || mv_u64(CA port+8u)!=uint64_t(0)) return MV_NONE;
  port=mv_p(CA mv_other(CA d[node+5u]));
 }
 return MV_NONE;
}
bool mv_tail_carriers_compactable(CX uint function) {
 uint port=mv_p(CA mv_other(CA mv_aux(CA function,0u)));uint64_t total=uint64_t(0);
 for(uint visited=0u;visited<=128u;visited++) {
  if(d[port+4u]==MV_NONE) return false;
  uint node=mv_n(CA d[port+4u]),kind=d[node+4u];
  if(kind==1u) return mv_p(CA d[node+5u])==port;
  if(visited==128u || kind!=0u || d[node+10u]!=0u || d[node+11u]!=0u
   || d[node+7u]!=1u || port!=mv_p(CA mv_aux(CA node,0u))
   || d[port+6u]!=3u || mv_u64(CA port+8u)!=uint64_t(0)) return false;
  uint64_t delta=mv_u64(CA port+10u),sum=total+delta;
  if(((~(total^delta)&(total^sum))>>63u)!=uint64_t(0)) return false;
  total=sum;port=mv_p(CA mv_other(CA d[node+5u]));
 }
 return false;
}
bool mv_compact_tail_carriers(CX uint function) {
 if(!mv_tail_carriers_compactable(CA function)) return false;
 for(uint visited=0u;visited<128u;visited++) {
  uint outer_port=mv_p(CA mv_other(CA mv_aux(CA function,0u)));
  uint outer=mv_n(CA d[outer_port+4u]);
  if(d[outer+4u]==1u) return true;
  uint inner_port=mv_p(CA mv_other(CA d[outer+5u]));
  uint inner=mv_n(CA d[inner_port+4u]);
  if(d[inner+4u]==1u) return true;
  uint outer_aux=mv_aux(CA outer,0u),inner_aux=mv_aux(CA inner,0u);
  uint outer_principal=d[outer+5u];
  uint64_t combined=mv_u64(CA mv_p(CA inner_aux)+10u)+mv_u64(CA mv_p(CA outer_aux)+10u);
  d[mv_p(CA outer_aux)+4u]=(inner-MV_NOFF)/MV_NODE_WORDS;
  mv_set64(CA mv_p(CA outer_aux)+8u,uint64_t(0));
  mv_set64(CA mv_p(CA outer_aux)+10u,combined);
  mv_link(CA inner,0u,outer_aux);mv_link(CA outer,0u,inner_aux);
  uint bridge=d[mv_p(CA inner_aux)+5u];
  d[mv_w(CA bridge)+2u]=0u;d[mv_p(CA inner_aux)+2u]=0u;
  d[mv_p(CA outer_principal)+2u]=0u;d[outer+2u]=0u;
 }
 return false;
}
void mv_drop_tail_carriers(CX uint function) {
 uint port=mv_p(CA mv_other(CA mv_aux(CA function,0u)));
 for(uint visited=0u;visited<128u && d[port+4u]!=MV_NONE;visited++) {
  uint carrier=mv_n(CA d[port+4u]);if(d[carrier+4u]!=0u) return;
  uint next=mv_p(CA mv_other(CA d[carrier+5u]));mv_drop(CA carrier);port=next;
 }
}

uint mv_tail_assertion_body(CX uint function) {
 uint first=mv_tail_first_fan(CA function);
 if(first==MV_NONE) return MV_NONE;
 uint second_port=mv_p(CA mv_other(CA mv_aux(CA first,0u)));
 if(d[second_port+4u]==MV_NONE) return MV_NONE;
 uint second=mv_n(CA d[second_port+4u]);
 if(d[second+4u]!=1u || mv_p(CA d[second+5u])!=second_port) return MV_NONE;
 uint operation_port=mv_p(CA mv_other(CA mv_aux(CA second,0u)));
 uint value_port=mv_p(CA mv_other(CA mv_aux(CA first,1u)));
 uint handler_port=mv_p(CA mv_other(CA mv_aux(CA second,1u)));
 if(d[operation_port+4u]==MV_NONE || d[value_port+4u]==MV_NONE
  || d[handler_port+4u]==MV_NONE) return MV_NONE;
 uint operation=mv_n(CA d[operation_port+4u]);
 uint value=mv_n(CA d[value_port+4u]),handler=mv_n(CA d[handler_port+4u]);
 return operation_port==mv_p(CA d[operation+5u])
  && d[operation+4u]==MV_OPERATION && d[operation+17u]==d[H_ASSERT]
  && d[operation+7u]==3u && d[value+4u]==0u && d[handler+4u]==0u
  && value_port==mv_p(CA d[value+5u]) && handler_port==mv_p(CA d[handler+5u])
  && d[value+11u]==0u && d[handler+11u]==0u
  && d[value+7u]==1u && d[handler+7u]==1u
  && mv_tail_assignment_path(CA mv_aux(CA operation,0u),mv_aux(CA value,0u))
  && mv_other(CA mv_aux(CA handler,0u))==mv_aux(CA operation,2u)
  ? operation : MV_NONE;
}
uint mv_tagged_tail_continuation(CX uint continuation) {
 uint function=mv_unwrap(CA continuation);
 return function!=MV_NONE && function==continuation
  && d[function+17u]==d[H_CONTINUATION] && d[function+18u]!=0u
  && mv_tail_assertion_body(CA function)!=MV_NONE ? function : MV_NONE;
}
bool mv_tail_assignments_equal(CX uint function,MV_REF(origins),MV_REF(branches),uint count) {
 uint operation=mv_tail_assertion_body(CA function);
 if(operation==MV_NONE) return false;
 uint first=mv_tail_first_fan(CA function);
 uint value=mv_n(CA d[mv_p(CA mv_other(CA mv_aux(CA first,1u)))+4u]);
 uint peer=mv_p(CA mv_other(CA mv_aux(CA operation,0u)));
 uint target=mv_p(CA mv_aux(CA value,0u)),index=0u;
 while(peer!=target && index<=64u) {
  if(d[peer+4u]==MV_NONE || index>=count) return false;
  uint wrapper=mv_n(CA d[peer+4u]);
  if(d[wrapper+4u]!=MV_BRANCH || peer!=mv_p(CA d[wrapper+5u])
   || mv_u64(CA wrapper+18u)!=mv_scratch64(CA origins,index)
   || d[wrapper+21u]!=MV_AT(branches,index)) return false;
  peer=mv_p(CA mv_other(CA mv_aux(CA wrapper,0u)));index++;
 }
 return peer==target && index==count;
}
uint mv_reusable_tail_continuation(CX uint continuation,uint expected,
 MV_REF(origins),MV_REF(branches),uint count) {
 uint function=mv_tagged_tail_continuation(CA continuation);
 return function!=MV_NONE && mv_u64(CA function+18u)==uint64_t(expected)
  && mv_tail_assignments_equal(CA function,origins,branches,count)
  && mv_tail_carriers_compactable(CA function) ? function : MV_NONE;
}
bool mv_drop_tail_assertion(CX uint function) {
 uint operation=mv_tail_assertion_body(CA function);
 if(operation==MV_NONE) return false;
 uint first=mv_tail_first_fan(CA function);
 uint second=mv_n(CA d[mv_p(CA mv_other(CA mv_aux(CA first,0u)))+4u]);
 uint value=mv_n(CA d[mv_p(CA mv_other(CA mv_aux(CA first,1u)))+4u]);
 uint handler=mv_n(CA d[mv_p(CA mv_other(CA mv_aux(CA second,1u)))+4u]);
 uint assignment_port=mv_p(CA mv_other(CA mv_aux(CA operation,0u)));
 uint target=mv_p(CA mv_aux(CA value,0u));
 mv_splice(CA d[function+5u],mv_aux(CA operation,1u));
 while(assignment_port!=target) {
  uint wrapper=mv_n(CA d[assignment_port+4u]);
  uint next=mv_p(CA mv_other(CA mv_aux(CA wrapper,0u)));
  mv_drop(CA wrapper);assignment_port=next;
 }
 mv_drop_tail_carriers(CA function);
 mv_drop(CA operation);mv_drop(CA value);mv_drop(CA handler);
 mv_drop(CA second);mv_drop(CA first);mv_drop(CA function);
 return true;
}
uint mv_operation_demand(CX uint operation) {
 uint port=mv_p(CA mv_other(CA d[operation+5u]));
 if(d[port+4u]==MV_NONE) return MV_NONE;
 uint demand=mv_n(CA d[port+4u]);
 return d[demand+4u]==MV_DEMAND && mv_p(CA d[demand+5u])==port && d[demand+7u]==1u ? demand : MV_NONE;
}
void mv_drop_operation_demands(CX uint operation) {
 for(uint visited=0u;visited<128u;visited++) {
  uint demand=mv_operation_demand(CA operation);if(demand==MV_NONE) return;
  uint aux=mv_aux(CA demand,0u);mv_splice(CA d[demand+5u],aux);
  d[mv_p(CA d[demand+5u])+2u]=0u;d[mv_p(CA aux)+2u]=0u;d[demand+2u]=0u;
 }
}
bool mv_type_is_subtype(CX uint actual,uint expected) { return mv_head_subtype(CA actual,expected); }

uint mv_call(CX uint n,uint op) {
 uint arity=d[n+7u],operands=d[op+2u]!=0u?d[op+1u]+1u:d[op+1u];
 if(operands==0u || arity!=operands+(d[op+2u]!=0u?0u:2u)) return 3u;
 uint wrapped=mv_value_at(CA mv_aux(CA n,0u)),function=mv_unwrap(CA wrapped);
 if(function==MV_NONE || d[function+4u]!=MV_FUNCTION) return 3u;
 if(d[function+17u]>=d[H_SIG_COUNT]) return 3u;
 uint signature=mv_sig(CA d[function+17u]),sx=mv_sx(CA signature),fresh=d[signature+3u];
 uint captures=d[signature+2u]+d[sx+2u];
 MV_LOCAL(bindings,256,P_BINDINGS);MV_LOCAL(type_values,256,P_LEAF);
 for(uint i=0u;i<256u;i++) MV_AT(bindings,i)=0u;
 if(d[signature]!=d[op+2u] || d[signature+1u]!=operands-1u || d[function+7u]!=captures+1u) return 3u;
 for(uint i=0u;i<d[sx+2u];i++) {
  uint value=mv_unwrap(CA mv_value_at(CA mv_aux(CA function,i+1u)));
  if(value==MV_NONE || d[value+4u]!=MV_TYPE || d[value+19u]!=0u || d[value+18u]==0u || d[value+18u]>=d[H_TYPE_COUNT]) return 3u;
  MV_AT(bindings,fresh+i)=d[value+18u];
 }
 for(uint i=1u;i<operands;i++) {
  uint actual=mv_runtime_type(CA mv_value_at(CA mv_aux(CA n,i)));
  if(!mv_unify(CA d[MV_META_OFF+d[sx+1u]+i-1u],actual,bindings,true)) return 3u;
 }
 uint result_type=mv_resolve(CA d[sx],bindings);if(result_type==0u) return 3u;
 for(uint i=0u;i<fresh;i++) {
  if(MV_AT(bindings,i)==0u) return 3u;
  MV_AT(type_values,i)=mv_unary(CA 3u,MV_AT(bindings,i));if(MV_AT(type_values,i)==0u) return 3u;
 }
 uint applications=captures+fresh+arity-1u;
 if(applications==0u || applications>1024u) return 3u;
 MV_LOCAL(origins,128,P_COORDS);MV_LOCAL(branches,64,P_COORDS+128u);MV_LOCAL(redundant,128,P_UNARY);
 uint coordinates=0u;
 if(d[signature]==0u) {
  for(uint i=0u;i<operands;i++) {coordinates=mv_assignments(CA mv_value_at(CA mv_aux(CA n,i)),origins,branches,coordinates);if(coordinates>=MV_NONE-1u) return coordinates==MV_NONE?2u:3u;}
  for(uint i=1u;i<d[function+7u];i++) {coordinates=mv_assignments(CA mv_value_at(CA mv_aux(CA function,i)),origins,branches,coordinates);if(coordinates>=MV_NONE-1u) return coordinates==MV_NONE?2u:3u;}
 }
 bool check=d[signature]==0u;
 uint continuation=d[signature]==0u?mv_value_at(CA mv_aux(CA n,operands)):MV_NONE;
 uint tagged=continuation!=MV_NONE?mv_tagged_tail_continuation(CA continuation):MV_NONE;
 uint reused=mv_reusable_tail_continuation(CA continuation,result_type,
  origins,branches,coordinates);
 uint redundant_count=0u,visited_count=0u;
 if(tagged!=MV_NONE && reused==MV_NONE && result_type!=1u) {
  uint cursor=tagged;
  while(cursor!=MV_NONE && visited_count++<128u && redundant_count<128u) {
   uint assertion=mv_tail_assertion_body(CA cursor);
   uint downstream=assertion!=MV_NONE?mv_value_at(CA mv_aux(CA assertion,1u)):MV_NONE;
   if(assertion!=MV_NONE && mv_type_is_subtype(CA result_type,uint(mv_u64(CA cursor+18u)))
    && mv_tail_assignments_equal(CA cursor,origins,branches,coordinates)) MV_AT(redundant,redundant_count++)=cursor;
   cursor=downstream!=MV_NONE?mv_tagged_tail_continuation(CA downstream):MV_NONE;
  }
 }
 if(!mv_space(CA applications*2u+fresh+6u+coordinates,applications*5u+fresh+18u+coordinates*2u,applications*3u+fresh+9u,applications*3u+12u+coordinates)) return 2u;
 uint assertion=MV_NONE,return_box=MV_NONE;
 if(check && reused==MV_NONE) {
  assertion=mv_n(CA mv_fresh(CA MV_OPERATION,3u,0u));d[assertion+17u]=d[H_ASSERT];mv_set64(CA assertion+18u,uint64_t(result_type));d[assertion+20u]=d[op+5u];
  return_box=mv_continuation(CA assertion,0u,2u);uint box=mv_n(CA return_box);mv_set64(CA box+18u,uint64_t(result_type));d[box+20u]=d[op+5u];
  mv_wrap_port(CA mv_aux(CA assertion,0u),origins,branches,coordinates);
 }
 bool drop_tail_demands=tagged!=MV_NONE;
 if(reused!=MV_NONE && !mv_compact_tail_carriers(CA reused)) return 3u;
 for(uint i=0u;i<redundant_count;i++) mv_drop_tail_assertion(CA MV_AT(redundant,i));
 uint previous=MV_NONE;
 for(uint i=0u;i<applications;i++) {
  uint fan=mv_n(CA mv_fresh(CA 1u,2u,1u)),shift=mv_n(CA mv_fresh(CA 0u,1u,1u));mv_set64(CA mv_p(CA mv_aux(CA shift,0u))+10u,uint64_t(1));mv_connect(CA mv_aux(CA shift,0u),mv_aux(CA fan,1u));
  if(previous==MV_NONE) mv_move(CA mv_aux(CA function,0u),d[fan+5u]);else mv_connect(CA mv_aux(CA previous,0u),d[fan+5u]);
  if(i<captures) mv_move(CA mv_aux(CA function,i+1u),d[shift+5u]);
  else if(i<captures+fresh) {uint index=i-captures,value=mv_n(CA mv_fresh(CA MV_TYPE,0u,0u));d[value+16u]=MV_AT(type_values,index);mv_set64(CA value+18u,uint64_t(MV_AT(bindings,index)));mv_connect(CA d[value+5u],d[shift+5u]);}
  else {uint index=i-captures-fresh+1u;if(check && reused==MV_NONE && index==operands) {mv_connect(CA d[mv_n(CA return_box)+5u],d[shift+5u]);mv_move(CA mv_aux(CA n,index),mv_aux(CA assertion,1u));}else mv_move(CA mv_aux(CA n,index),d[shift+5u]);}
  previous=fan;
 }
 if(drop_tail_demands) mv_drop_operation_demands(CA n);
 mv_move(CA d[n+5u],mv_aux(CA previous,0u));
 if(reused!=MV_NONE) {uint reused_assertion=mv_tail_assertion_body(CA reused);if(reused_assertion!=MV_NONE) {d[reused+20u]=d[op+5u];d[reused_assertion+20u]=d[op+5u];}}
 mv_drop_wrappers(CA wrapped,function);mv_drop(CA function);mv_drop(CA n);d[H_PRACTICAL]++;return 1u;
}
void mv_finish(CX uint n,uint value) {
 uint arity=d[n+7u]-2u;
 uint call=mv_n(CA mv_fresh(CA MV_OPERATION,3u,0u));d[call+17u]=d[H_RETURN];d[call+20u]=d[n+20u];
 uint principal=d[value+5u];
 if(d[mv_p(CA principal)+5u]!=MV_NONE) mv_move(CA mv_other(CA principal),mv_aux(CA call,1u));
 else mv_connect(CA principal,mv_aux(CA call,1u));
 mv_move(CA d[n+5u],d[call+5u]);mv_move(CA mv_aux(CA n,arity),mv_aux(CA call,0u));mv_move(CA mv_aux(CA n,arity+1u),mv_aux(CA call,2u));
 for(uint i=0u;i<arity;i++) {
  uint port=mv_aux(CA n,i);if(d[mv_p(CA port)+5u]!=MV_NONE) {uint eraser=mv_node(CA 2u,port,0u);}
  else d[mv_p(CA port)+2u]=0u;
 }
 d[mv_p(CA d[n+5u])+2u]=0u;d[mv_p(CA mv_aux(CA n,arity))+2u]=0u;d[mv_p(CA mv_aux(CA n,arity+1u))+2u]=0u;d[n+2u]=0u;
}
uint mv_affine(CX uint input);
uint mv_claim_affine(CX uint input,uint root);
#include "mitos_vulkan_collections.inc"
#include "mitos_vulkan_data.inc"
#include "mitos_vulkan_dispatch_rules.inc"
#include "mitos_vulkan_match.inc"
#include "mitos_vulkan_lift.inc"
#include "mitos_vulkan_function_lift.inc"
#include "mitos_vulkan_iteration.inc"
uint mv_cells(CX uint n,uint op);
#include "mitos_vulkan_effects.inc"
#include "mitos_vulkan_cells.inc"
/* A leaf returns a CHILD dependency through H_ERROR_NODE only while blocked;
 * no CPU callback decides or executes this graph computation. */
uint mv_leaf_rule(CX uint n) {
 d[H_ERROR_NODE]=mv_leaf_dependency(CA n);
 if(d[H_ERROR_NODE]!=MV_NONE) return 0u;
 uint kind=d[n+4u];
 if(kind==MV_DEMAND) {
  uint aux=mv_aux(CA n,0u);mv_splice(CA d[n+5u],aux);d[mv_p(CA d[n+5u])+2u]=0u;d[mv_p(CA aux)+2u]=0u;d[n+2u]=0u;d[H_PRACTICAL]++;return 1u;
 }
 if(kind==MV_OPERATION) {
  uint op=mv_op(CA d[n+17u]);
  if(d[op]==14u) return mv_handle(CA n,op);
  if(d[op]==15u) return mv_perform(CA n,op);
  if(d[op]==16u || d[op]==17u) return mv_resume(CA n,op,d[op]==17u);
  if(d[op]==20u) return mv_handler_return(CA n,op);
  if(d[op]==21u) return mv_for_each_next(CA n,op);
  if(d[op]==18u) return mv_join_begin(CA n,op);
  if(d[op]==22u) return mv_join_wait(CA n,op);
  if(d[op]==24u) return mv_auto_join(CA n,op);
  if(d[op]==2u || d[op]==8u || d[op]==9u || d[op]==10u) {
   for(uint i=0u;i<d[op+1u];i++) {uint affine=mv_affine(CA mv_aux(CA n,i));if(affine!=0u) return affine==2u?2u:3u;}
  }
  if(d[op]<=4u && d[op+2u]==0u) {uint lifted=mv_lift(CA n,op);if(lifted!=0u) return lifted;}
  if(d[op]==8u) return mv_spread_make(CA n,op);
  if(d[op]==9u) return mv_gather(CA n,op);
  if(d[op]==13u) return mv_for_each_begin(CA n,op);
  if(d[op]==0u || d[op]==23u) return mv_call(CA n,op);
  if(d[op]==1u) return mv_generic(CA n,op);
  if(d[op]==3u) return mv_match(CA n,op);
  return mv_data(CA n,op);
 }
 if(mv_value_kind(CA n)) {
  if(kind==MV_CURSOR || kind==MV_CELL) return 4u;
  if(kind==MV_BRANCH) {
   uint type=mv_runtime_type(CA mv_value_at(CA mv_aux(CA n,0u)));if(type==0u) return 0u;
   if(type!=d[n+16u]) {d[n+16u]=type;d[H_PRACTICAL]++;return 1u;}
  }
  if(kind==0u && mv_element(CA n)==0u) return 3u;
  if(kind==MV_FUNCTION) {uint lifted=mv_function_lift(CA n);if(lifted!=0u) return lifted;}
  return 4u;
 }
 return 0u;
}
uint mv_leaf(CX uint n) {
 uint types=d[H_TYPE_COUNT],arguments=d[H_TYPE_EXT]==0u?0u:mv_tx(CA 4u);
 uint status=mv_leaf_rule(CA n);
 if(status!=1u && status!=4u && d[H_TYPE_EXT]!=0u) {
  d[H_TYPE_COUNT]=types;d[MV_META_OFF+d[H_TYPE_EXT]+4u]=arguments;
 }
 if(d[H_RULE_ERROR]==8u) return 2u;
 /* A blocked practical operand may meet a duplicator at an auxiliary rather
  * than the principal. Distribute this box before demanding through that Rep,
  * exactly as for a principal sharing pair; never execute its copied bodies. */
 uint demand=d[H_ERROR_NODE];
 if(status==0u && d[n+4u]>2u && demand!=MV_NONE && demand<d[H_PORTS]) {
  uint port=mv_p(CA demand);
  if(d[port+4u]!=MV_NONE && mv_n(CA d[port+4u])==n && d[port+5u]!=MV_NONE) {
   uint peer=mv_p(CA mv_other(CA demand));
   if(d[peer+4u]!=MV_NONE && d[peer+6u]==0u) {
    uint sharing=mv_n(CA d[peer+4u]);
    if(d[sharing+4u]==0u && d[sharing+11u]==0u) {
     uint pivot=demand==d[n+5u]?0u:MV_NONE;
     if(pivot==MV_NONE) for(uint i=0u;i<d[n+7u];i++) if(mv_aux(CA n,i)==demand) {pivot=i+1u;break;}
     if(pivot!=MV_NONE) {
      status=mv_practical_pair(CA n,sharing,d[port+5u],pivot);
      if(status==1u) d[H_ERROR_NODE]=MV_NONE;
     }
    }
   }
  }
 }
 return status;
}
