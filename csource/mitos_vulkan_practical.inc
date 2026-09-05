#include "mitos_vulkan_scratch.inc"
bool mv_kind(uint k) {
 return k<=2u || k==MV_I64 || k==MV_STRING || k==MV_CONSTRUCTOR || k==MV_TYPE || k==MV_ARRAY
  || k==MV_OPERATION || k==MV_DEMAND || k==MV_FUNCTION || k==MV_HANDLER || k==MV_BRANCH || k==MV_CURSOR || k==MV_RESUMPTION || k==MV_CELL;
}
uint mv_op(CX uint descriptor) { return d[H_META_OFF]+descriptor*MV_OP_WORDS; }
uint mv_sig(CX uint descriptor) { return d[H_META_OFF]+d[H_OP_COUNT]*MV_OP_WORDS+descriptor*MV_SIG_WORDS; }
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
 if(kept==0u) d[n+4u]=2u;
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
      uint child=mv_aux(CA n,j),cp=mv_p(CA child);d[d[H_LOFF]+start+used++]=child;d[cp+4u]=d[peer+4u];
      mv_set64(CA cp+10u,mv_u64(CA cp+10u)+uint64_t(offset));
     }
    } else d[d[H_LOFF]+start+used++]=port;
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
uint mv_call(CX uint n,uint op) {
 uint arity=d[n+7u],operands=d[op+2u]!=0u?d[op+1u]+1u:d[op+1u];
 if(operands==0u || arity!=operands+(d[op+2u]!=0u?0u:2u)) return 3u;
 uint wrapped=mv_value_at(CA mv_aux(CA n,0u)),function=mv_unwrap(CA wrapped);if(function==MV_NONE || d[function+4u]!=MV_FUNCTION) return 3u;
 if(d[function+17u]>=d[H_SIG_COUNT]) return 3u;
 uint signature=mv_sig(CA d[function+17u]),sx=mv_sx(CA signature),fresh=d[signature+3u];
 uint captures=d[signature+2u]+d[sx+2u];MV_LOCAL(bindings,256,P_BINDINGS);MV_LOCAL(type_values,256,P_LEAF);
 for(uint i=0u;i<256u;i++) MV_AT(bindings,i)=0u;
 if(d[signature]!=d[op+2u] || d[signature+1u]!=operands-1u || d[function+7u]!=captures+1u) return 3u;
 for(uint i=0u;i<d[sx+2u];i++) {
  uint value=mv_unwrap(CA mv_value_at(CA mv_aux(CA function,i+1u)));
  if(value==MV_NONE || d[value+4u]!=MV_TYPE || d[value+19u]!=0u || d[value+18u]==0u || d[value+18u]>=d[H_TYPE_COUNT]) return 3u;
  MV_AT(bindings,fresh+i)=d[value+18u];
 }
 for(uint i=1u;i<operands;i++) {
  uint actual=mv_runtime_type(CA mv_value_at(CA mv_aux(CA n,i)));
  if(!mv_unify(CA d[d[H_META_OFF]+d[sx+1u]+i-1u],actual,bindings,true)) return 3u;
 }
 uint result_type=mv_resolve(CA d[sx],bindings);if(result_type==0u) return 3u;
 for(uint i=0u;i<fresh;i++) {
  if(MV_AT(bindings,i)==0u) return 3u;
  MV_AT(type_values,i)=mv_unary(CA 3u,MV_AT(bindings,i));if(MV_AT(type_values,i)==0u) return 3u;
 }
 uint applications=captures+fresh+arity-1u;
 if(applications==0u || applications>1024u) return 3u;
 MV_LOCAL(origins,128,P_COORDS);MV_LOCAL(branches,64,P_COORDS+128u);uint coordinates=0u;
 if(d[signature]==0u) {
  for(uint i=0u;i<operands;i++) {coordinates=mv_assignments(CA mv_value_at(CA mv_aux(CA n,i)),origins,branches,coordinates);if(coordinates>=MV_NONE-1u) return coordinates==MV_NONE?2u:3u;}
  for(uint i=1u;i<d[function+7u];i++) {coordinates=mv_assignments(CA mv_value_at(CA mv_aux(CA function,i)),origins,branches,coordinates);if(coordinates>=MV_NONE-1u) return coordinates==MV_NONE?2u:3u;}
 }
 bool check=d[signature]==0u && (result_type!=1u || coordinates!=0u);
 if(!mv_space(CA applications*2u+fresh+6u+coordinates,applications*5u+fresh+18u+coordinates*2u,applications*3u+fresh+9u+coordinates,applications*3u+12u+coordinates)) return 2u;
 uint assertion=MV_NONE,return_box=MV_NONE;
 if(check) {
  assertion=mv_n(CA mv_fresh(CA MV_OPERATION,3u,0u));d[assertion+17u]=d[H_ASSERT];mv_set64(CA assertion+18u,uint64_t(result_type));
  d[assertion+20u]=d[op+5u];return_box=mv_continuation(CA assertion,0u,2u);
  mv_wrap_port(CA mv_aux(CA assertion,0u),origins,branches,coordinates);
 }
 uint previous=MV_NONE;
 for(uint i=0u;i<applications;i++) {
  uint fan=mv_n(CA mv_fresh(CA 1u,2u,1u));uint shift=mv_n(CA mv_fresh(CA 0u,1u,1u));
  mv_set64(CA mv_p(CA mv_aux(CA shift,0u))+10u,uint64_t(1));
  mv_connect(CA mv_aux(CA shift,0u),mv_aux(CA fan,1u));
  if(previous==MV_NONE) mv_move(CA mv_aux(CA function,0u),d[fan+5u]);
  else mv_connect(CA mv_aux(CA previous,0u),d[fan+5u]);
  if(i<captures) mv_move(CA mv_aux(CA function,i+1u),d[shift+5u]);
  else if(i<captures+fresh) {
   uint index=i-captures,value=mv_n(CA mv_fresh(CA MV_TYPE,0u,0u));
   d[value+16u]=MV_AT(type_values,index);mv_set64(CA value+18u,uint64_t(MV_AT(bindings,index)));mv_connect(CA d[value+5u],d[shift+5u]);
  }
  else {
   uint index=i-captures-fresh+1u;
   if(check && index==operands) {mv_connect(CA d[mv_n(CA return_box)+5u],d[shift+5u]);mv_move(CA mv_aux(CA n,index),mv_aux(CA assertion,1u));}
   else mv_move(CA mv_aux(CA n,index),d[shift+5u]);
  }
  previous=fan;
 }
 mv_move(CA d[n+5u],mv_aux(CA previous,0u));mv_drop_wrappers(CA wrapped,function);mv_drop(CA function);mv_drop(CA n);d[H_PRACTICAL]++;return 1u;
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
#if !defined(MV_LEAF_KERNEL) || MV_LEAF_KERNEL == 25
 if(kind==MV_DEMAND) {
  uint aux=mv_aux(CA n,0u);mv_splice(CA d[n+5u],aux);d[mv_p(CA d[n+5u])+2u]=0u;d[mv_p(CA aux)+2u]=0u;d[n+2u]=0u;d[H_PRACTICAL]++;return 1u;
 }
#endif
#if !defined(MV_LEAF_KERNEL) || MV_LEAF_KERNEL < 25 || MV_LEAF_KERNEL == 26
 if(kind==MV_OPERATION) {
  uint op=mv_op(CA d[n+17u]);
#if defined(MV_LEAF_KERNEL) && MV_LEAF_KERNEL == 26
  if(d[op]<=24u) return 3u;
#elif defined(MV_LEAF_KERNEL)
  if(d[op]!=uint(MV_LEAF_KERNEL)) return 3u;
#endif
#if !defined(MV_LEAF_KERNEL) || MV_LEAF_KERNEL == 14
  if(d[op]==14u) return mv_handle(CA n,op);
#endif
#if !defined(MV_LEAF_KERNEL) || MV_LEAF_KERNEL == 15
  if(d[op]==15u) return mv_perform(CA n,op);
#endif
#if !defined(MV_LEAF_KERNEL) || MV_LEAF_KERNEL == 16 || MV_LEAF_KERNEL == 17
  if(d[op]==16u || d[op]==17u) return mv_resume(CA n,op,d[op]==17u);
#endif
#if !defined(MV_LEAF_KERNEL) || MV_LEAF_KERNEL == 20
  if(d[op]==20u) return mv_handler_return(CA n,op);
#endif
#if !defined(MV_LEAF_KERNEL) || MV_LEAF_KERNEL == 21
  if(d[op]==21u) return mv_for_each_next(CA n,op);
#endif
#if !defined(MV_LEAF_KERNEL) || MV_LEAF_KERNEL == 18
  if(d[op]==18u) return mv_join_begin(CA n,op);
#endif
#if !defined(MV_LEAF_KERNEL) || MV_LEAF_KERNEL == 22
  if(d[op]==22u) return mv_join_wait(CA n,op);
#endif
#if !defined(MV_LEAF_KERNEL) || MV_LEAF_KERNEL == 24
  if(d[op]==24u) return mv_auto_join(CA n,op);
#endif
#if !defined(MV_LEAF_KERNEL) || MV_LEAF_KERNEL == 2 || MV_LEAF_KERNEL == 8 || MV_LEAF_KERNEL == 9 || MV_LEAF_KERNEL == 10
  if(d[op]==2u || d[op]==8u || d[op]==9u || d[op]==10u) {
   for(uint i=0u;i<d[op+1u];i++) {uint affine=mv_affine(CA mv_aux(CA n,i));if(affine!=0u) return affine==2u?2u:3u;}
  }
#endif
#if !defined(MV_LEAF_KERNEL) || MV_LEAF_KERNEL <= 4
  if(d[op]<=4u && d[op+2u]==0u) {uint lifted=mv_lift(CA n,op);if(lifted!=0u) return lifted;}
#endif
#if !defined(MV_LEAF_KERNEL) || MV_LEAF_KERNEL == 8
  if(d[op]==8u) return mv_spread_make(CA n,op);
#endif
#if !defined(MV_LEAF_KERNEL) || MV_LEAF_KERNEL == 9
  if(d[op]==9u) return mv_gather(CA n,op);
#endif
#if !defined(MV_LEAF_KERNEL) || MV_LEAF_KERNEL == 13
  if(d[op]==13u) return mv_for_each_begin(CA n,op);
#endif
#if !defined(MV_LEAF_KERNEL) || MV_LEAF_KERNEL == 0 || MV_LEAF_KERNEL == 23
  if(d[op]==0u || d[op]==23u) return mv_call(CA n,op);
#endif
#if !defined(MV_LEAF_KERNEL) || MV_LEAF_KERNEL == 1
  if(d[op]==1u) return mv_generic(CA n,op);
#endif
#if !defined(MV_LEAF_KERNEL) || MV_LEAF_KERNEL == 3
  if(d[op]==3u) return mv_match(CA n,op);
#endif
#if !defined(MV_LEAF_KERNEL) || MV_LEAF_KERNEL == 2 || (MV_LEAF_KERNEL >= 4 && MV_LEAF_KERNEL <= 7) || (MV_LEAF_KERNEL >= 10 && MV_LEAF_KERNEL <= 12) || MV_LEAF_KERNEL == 19 || MV_LEAF_KERNEL == 26
  return mv_data(CA n,op);
#endif
 }
#endif
#if !defined(MV_LEAF_KERNEL) || MV_LEAF_KERNEL == 25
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
#endif
 return 0u;
}
uint mv_leaf(CX uint n) {
 uint types=d[H_TYPE_COUNT],arguments=d[H_TYPE_EXT]==0u?0u:mv_tx(CA 4u);
 uint status=mv_leaf_rule(CA n);
 if(status!=1u && status!=4u && d[H_TYPE_EXT]!=0u) {
  d[H_TYPE_COUNT]=types;d[d[H_META_OFF]+d[H_TYPE_EXT]+4u]=arguments;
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
