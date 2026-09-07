/* Handler scopes and resumptions are graph values. An append-only owner node
 * stores shared resumption authority after its ordinary graph slot retires;
 * aliases carry that owner index, never a host pointer or independent token. */
uint mv_scope(CX uint port) {
 uint value=mv_unwrap(CA mv_value_at(CA port));if(value==MV_NONE) return MV_NONE;
 if(d[value+4u]==MV_I64 && d[value+16u]==6u) return value;
 if(d[value+4u]!=MV_HANDLER || d[value+17u]>=d[H_OP_COUNT]) return MV_NONE-1u;
 uint op=mv_op(CA d[value+17u]);if(d[op]!=14u || d[value+7u]!=d[op+13u]+4u) return MV_NONE-1u;
 return value;
}
void mv_borrow(CX uint from,uint to) {
 uint share=mv_n(CA mv_fresh(CA 0u,2u,1u));mv_move(CA from,d[share+5u]);
 mv_connect(CA mv_aux(CA share,0u),from);mv_connect(CA mv_aux(CA share,1u),to);
}
void mv_erase(CX uint from) {
 uint eraser=mv_n(CA mv_fresh(CA 2u,0u,1u));mv_move(CA from,d[eraser+5u]);
}
bool mv_effect_space(CX uint size) {
 if(size>1048576u) return false;uint count=64u+size*8u;
 return mv_space(CA count,count*4u,count*4u,count*3u);
}
uint mv_capture_push(CX uint port,MV_REF(pending),uint count) {
 if(d[mv_p(CA port)+7u]!=1u) return count;
 if(count==MV_NONE || count==512u || d[mv_p(CA port)+5u]==MV_NONE) return MV_NONE;
 MV_AT(pending,count++)=mv_other(CA port);return count;
}
uint mv_affine(CX uint input) {
 MV_LOCAL(pending,512,P_TRAVERSAL);uint count=mv_capture_push(CA input,pending,0u),result=0u,visited=0u;
 for(uint i=0u;i<d[H_NODES];i++) d[mv_n(CA i)+31u]=0u;
 while(count!=0u) {
  if(count==MV_NONE || ++visited>65536u) {result=2u;break;}
  uint incoming=MV_AT(pending,--count),port=mv_p(CA incoming),id=d[port+4u];if(id==MV_NONE) continue;
  uint n=mv_n(CA id),kind=d[n+4u];
  if(kind==1u && incoming==mv_aux(CA n,1u) && d[mv_p(CA d[n+5u])+7u]==0u) continue;
  if(d[n+31u]!=0u) continue;d[n+31u]=1u;
  /* Opaque native resources use the same affine Cell alias owner. They may
   * move through a one-shot continuation, never a multi-shot capture/store. */
  if(kind==MV_RESUMPTION || (kind==MV_CELL && d[n+7u]==0u)) {
   uint owner=mv_n(CA d[n+29u]),flags=d[owner+30u];
   if((flags&3u)==0u && (kind==MV_CELL || (flags&4u)==0u)) {result=1u;break;}
  }
  if(kind==1u) {
   if(d[mv_p(CA d[n+5u])+7u]==0u) count=mv_capture_push(CA mv_aux(CA n,0u),pending,count);
   else {count=mv_capture_push(CA d[n+5u],pending,count);count=mv_capture_push(CA mv_aux(CA n,1u),pending,count);}
  } else if(kind==0u && d[mv_p(CA d[n+5u])+7u]==1u) count=mv_capture_push(CA d[n+5u],pending,count);
  else if(kind==MV_DEMAND) count=mv_capture_push(CA d[n+5u],pending,count);
  else if(kind!=2u) for(uint i=0u;i<d[n+7u];i++) count=mv_capture_push(CA mv_aux(CA n,i),pending,count);
 }
 for(uint i=0u;i<d[H_NODES];i++) d[mv_n(CA i)+31u]=0u;
 return result;
}
/* Claim affine authority by sibling root. A single root may move it; two
 * concurrently evaluated roots may not share the same owner. Word 31 keeps a
 * temporary high-bit visit mark and the low-bit root ordinal, then is cleared
 * by the join preflight before any publication. */
uint mv_claim_affine(CX uint input,uint root) {
 MV_LOCAL(pending,512,P_TRAVERSAL);
 for(uint i=0u;i<d[H_NODES];i++) d[mv_n(CA i)+31u]&=0x7fffffffu;
 uint count=mv_capture_push(CA input,pending,0u),visited=0u;
 while(count!=0u) {
  if(count==MV_NONE || ++visited>65536u) return 2u;
  uint incoming=MV_AT(pending,--count),port=mv_p(CA incoming),id=d[port+4u];
  if(id==MV_NONE) continue;
  uint n=mv_n(CA id),kind=d[n+4u];
  if(kind==1u && incoming==mv_aux(CA n,1u)
   && d[mv_p(CA d[n+5u])+7u]==0u) continue;
  if((d[n+31u]&0x80000000u)!=0u) continue;
  d[n+31u]|=0x80000000u;
  if(kind==MV_RESUMPTION || (kind==MV_CELL && d[n+7u]==0u)) {
   uint owner=mv_n(CA d[n+29u]),flags=d[owner+30u];
   if((flags&3u)==0u && (kind==MV_CELL || (flags&4u)==0u)) {
    uint claimed=d[owner+31u]&0x7fffffffu;
    if(claimed!=0u && claimed!=root) return 1u;
    d[owner+31u]=(d[owner+31u]&0x80000000u)|root;
   }
  }
  if(kind==1u) {
   if(d[mv_p(CA d[n+5u])+7u]==0u)
    count=mv_capture_push(CA mv_aux(CA n,0u),pending,count);
   else {
    count=mv_capture_push(CA d[n+5u],pending,count);
    count=mv_capture_push(CA mv_aux(CA n,1u),pending,count);
   }
  } else if(kind==0u && d[mv_p(CA d[n+5u])+7u]==1u)
   count=mv_capture_push(CA d[n+5u],pending,count);
  else if(kind==MV_DEMAND)
   count=mv_capture_push(CA d[n+5u],pending,count);
  else if(kind!=2u) for(uint i=0u;i<d[n+7u];i++)
   count=mv_capture_push(CA mv_aux(CA n,i),pending,count);
 }
 return 0u;
}

uint mv_handle(CX uint n,uint op) {
 uint clauses=d[op+13u],arity=d[op+1u];
 if(arity!=clauses+3u || d[n+7u]!=arity+2u || d[op+2u]!=0u || d[op+15u]>=d[H_OP_COUNT]) return 3u;
 for(uint i=0u;i<arity;i++) {
  uint value=mv_value_at(CA mv_aux(CA n,i));if(value==MV_NONE) {d[H_ERROR_NODE]=mv_aux(CA n,i);return 0u;}
  if(i<arity-1u && d[value+4u]!=MV_FUNCTION) return 3u;
 }
 uint parent=mv_scope(CA mv_aux(CA n,arity+1u));if(parent==MV_NONE) {d[H_ERROR_NODE]=mv_aux(CA n,arity+1u);return 0u;}
 if(parent==MV_NONE-1u || mv_callable(CA mv_value_at(CA mv_aux(CA n,0u)),0u)==MV_NONE) return 3u;
 uint state=mv_value_at(CA mv_aux(CA n,arity-1u));if(!mv_ready(CA state)) {d[H_ERROR_NODE]=mv_aux(CA n,arity-1u);return 0u;}
 uint actual=mv_runtime_type(CA state);if(actual==0u) return 0u;if(!mv_compatible(CA actual,d[op+4u])) return 3u;
 uint64_t identity=mv_u64(CA 52u);if(identity==uint64_t(0) || identity==~uint64_t(0)) return 3u;
 if(!mv_effect_space(CA arity)) return 2u;
 uint scope=mv_n(CA mv_fresh(CA MV_HANDLER,clauses+4u,0u));d[scope+16u]=1u;d[scope+17u]=d[n+17u];mv_set64(CA scope+22u,identity);
 uint returned=mv_n(CA mv_fresh(CA MV_OPERATION,4u,0u));d[returned+17u]=d[op+15u];mv_site(CA returned,n,op);
 uint continuation=mv_n(CA mv_continuation(CA returned,0u,3u));uint call=mv_stage_call(CA mv_value_at(CA mv_aux(CA n,0u)));mv_site(CA call,n,op);
 mv_move(CA mv_aux(CA n,0u),mv_aux(CA call,0u));mv_move(CA mv_aux(CA n,arity+1u),mv_aux(CA scope,0u));
 mv_move(CA mv_aux(CA n,arity),mv_aux(CA scope,1u));
 for(uint i=0u;i<clauses+1u;i++) mv_move(CA mv_aux(CA n,i+1u),mv_aux(CA scope,i+2u));
 mv_move(CA mv_aux(CA n,arity-1u),mv_aux(CA scope,clauses+3u));mv_connect(CA d[continuation+5u],mv_aux(CA call,1u));
 uint share=mv_n(CA mv_fresh(CA 0u,2u,1u)),ignored=mv_n(CA mv_fresh(CA MV_I64,0u,0u));d[ignored+16u]=6u;
 mv_connect(CA d[scope+5u],d[share+5u]);mv_connect(CA mv_aux(CA share,0u),mv_aux(CA returned,1u));
 mv_connect(CA d[ignored+5u],mv_aux(CA returned,2u));mv_connect(CA mv_aux(CA share,1u),mv_aux(CA call,2u));
 mv_move(CA d[n+5u],d[call+5u]);mv_set64(CA 52u,identity+uint64_t(1));mv_drop(CA n);d[H_PRACTICAL]++;return 1u;
}
uint mv_handler_return(CX uint n,uint op) {
 if(d[n+7u]!=4u) return 3u;
 uint scope=mv_scope(CA mv_aux(CA n,3u));if(scope==MV_NONE) {d[H_ERROR_NODE]=mv_aux(CA n,3u);return 0u;}
 if(scope==MV_NONE-1u || d[scope+4u]!=MV_HANDLER) return 3u;
 uint saved=mv_value_at(CA mv_aux(CA n,1u));if(saved==MV_NONE) {d[H_ERROR_NODE]=mv_aux(CA n,1u);return 0u;}
 if(d[saved+4u]!=MV_HANDLER || mv_u64(CA saved+22u)!=mv_u64(CA scope+22u)) return 3u;
 uint handler=mv_op(CA d[scope+17u]),arity=d[handler+14u]!=0u?2u:1u;
 uint function=mv_value_at(CA mv_aux(CA scope,2u));if(function==MV_NONE) {d[H_ERROR_NODE]=mv_aux(CA scope,2u);return 0u;}
 if(mv_callable(CA function,arity)==MV_NONE) return 3u;
 if(!mv_effect_space(CA d[scope+7u])) return 2u;
 uint call=mv_stage_call(CA function);mv_site(CA call,n,op);mv_move(CA mv_aux(CA n,0u),mv_aux(CA call,1u));
 mv_borrow(CA mv_aux(CA scope,2u),mv_aux(CA call,0u));mv_borrow(CA mv_aux(CA scope,1u),mv_aux(CA call,arity+1u));
 mv_borrow(CA mv_aux(CA scope,0u),mv_aux(CA call,arity+2u));if(arity==2u) mv_borrow(CA mv_aux(CA scope,d[scope+7u]-1u),mv_aux(CA call,2u));
 for(uint i=1u;i<4u;i++) mv_erase(CA mv_aux(CA n,i));
 mv_move(CA d[n+5u],d[call+5u]);mv_drop(CA n);d[H_PRACTICAL]++;return 1u;
}
uint mv_perform(CX uint n,uint op) {
 uint arity=d[op+1u];if(d[n+7u]!=arity+2u || d[op+13u]!=arity || d[op+2u]!=0u) return 3u;
 for(uint i=0u;i<arity;i++) {
  uint argument=mv_value_at(CA mv_aux(CA n,i));if(!mv_ready(CA argument)) {d[H_ERROR_NODE]=mv_aux(CA n,i);return 0u;}
  uint bare=mv_unwrap(CA argument);if(bare==MV_NONE || d[bare+4u]==0u) return 3u;
  uint actual=mv_runtime_type(CA bare);if(actual==0u) return 0u;
  if(!mv_compatible(CA actual,d[MV_META_OFF+d[op+12u]+i])) return 3u;
 }
 uint cursor=mv_aux(CA n,arity+1u),selected=MV_NONE,clause=MV_NONE;bool ended=false;
 for(uint depth=0u;depth<512u;depth++) {
  uint scope=mv_scope(CA cursor);if(scope==MV_NONE) {d[H_ERROR_NODE]=cursor;return 0u;}
  if(scope==MV_NONE-1u) return 3u;if(d[scope+4u]==MV_I64) {ended=true;break;}
  uint handler=mv_op(CA d[scope+17u]),table=MV_META_OFF+d[handler+12u];bool handles=false;
  for(uint i=0u;i<d[handler+13u];i++) {
   uint entry=table+i*8u;if(d[entry]!=d[op+14u]) continue;handles=true;
   if(d[entry+1u]==d[op+15u]) {selected=scope;clause=i;break;}
  }
  if(handles) {if(selected==MV_NONE) return 3u;ended=true;break;}
  cursor=mv_aux(CA scope,0u);
 }
 if(!ended) return 2u;if(selected==MV_NONE) return d[op+9u]==1u?mv_cells(CA n,op):5u;
 uint handler=mv_op(CA d[selected+17u]),entry=MV_META_OFF+d[handler+12u]+clause*8u;
 if(d[entry+2u]!=arity || d[entry+3u]!=d[op+4u] || d[entry+4u]!=d[op+8u]) return 3u;
 for(uint i=0u;i<arity;i++) if(d[MV_META_OFF+d[entry+6u]+i]!=d[MV_META_OFF+d[op+12u]+i]) return 3u;
 uint call_arity=arity+(d[handler+14u]!=0u?2u:1u),function=mv_value_at(CA mv_aux(CA selected,clause+3u));
 if(function==MV_NONE) {d[H_ERROR_NODE]=mv_aux(CA selected,clause+3u);return 0u;}
 if(mv_callable(CA function,call_arity)==MV_NONE) return 3u;
 if(d[entry+4u]!=0u) {
  uint affine=mv_affine(CA mv_aux(CA n,arity));if(affine!=0u) return affine==2u?2u:3u;
  affine=mv_affine(CA mv_aux(CA n,arity+1u));if(affine!=0u) return affine==2u?2u:3u;
 }
 if(!mv_effect_space(CA arity+d[selected+7u])) return 2u;
 uint resume_id=mv_fresh(CA MV_RESUMPTION,2u,0u),resume=mv_n(CA resume_id);d[resume+16u]=1u;d[resume+17u]=d[selected+17u];
 mv_set64(CA resume+22u,mv_u64(CA selected+22u));d[resume+28u]=d[entry+3u];d[resume+29u]=resume_id;d[resume+30u]=d[entry+4u]!=0u?4u:0u;
 d[resume+25u]=1u;
 uint call=mv_stage_call(CA function);mv_site(CA call,n,op);
 mv_borrow(CA mv_aux(CA selected,clause+3u),mv_aux(CA call,0u));mv_borrow(CA mv_aux(CA selected,1u),mv_aux(CA call,call_arity+1u));
 mv_borrow(CA mv_aux(CA selected,0u),mv_aux(CA call,call_arity+2u));
 if(d[handler+14u]!=0u) mv_borrow(CA mv_aux(CA selected,d[selected+7u]-1u),mv_aux(CA call,arity+1u));
 for(uint i=0u;i<arity;i++) mv_move(CA mv_aux(CA n,i),mv_aux(CA call,i+1u));
 mv_move(CA mv_aux(CA n,arity),mv_aux(CA resume,0u));mv_move(CA mv_aux(CA n,arity+1u),mv_aux(CA resume,1u));
 mv_connect(CA d[resume+5u],mv_aux(CA call,call_arity));mv_move(CA d[n+5u],d[call+5u]);mv_drop(CA n);d[H_PRACTICAL]++;return 1u;
}
uint mv_resume(CX uint n,uint op,bool aborting) {
 bool stateful=d[op+14u]!=0u;uint arity=d[op+1u];if(arity!=(stateful&&!aborting?3u:2u) || d[n+7u]!=arity+2u) return 3u;
 uint captured=mv_value_at(CA mv_aux(CA n,0u));if(captured==MV_NONE) {d[H_ERROR_NODE]=mv_aux(CA n,0u);return 0u;}
 if(d[captured+4u]!=MV_RESUMPTION || d[captured+7u]!=2u) return 3u;
 uint owner=mv_n(CA d[captured+29u]),flags=d[owner+30u];bool multi=(flags&4u)!=0u;
 if((flags&8u)!=0u || ((flags&3u)!=0u && !(aborting&&(flags&3u)==1u))) return 3u;
 uint value=mv_value_at(CA mv_aux(CA n,1u));if(!mv_ready(CA value)) {d[H_ERROR_NODE]=mv_aux(CA n,1u);return 0u;}
 if(!aborting) {uint actual=mv_runtime_type(CA value);if(actual==0u) return 0u;if(!mv_compatible(CA actual,d[owner+28u])) return 3u;}
 MV_LOCAL(chain,512,P_LEAF);uint count=0u,cursor=mv_aux(CA captured,1u),size=arity;bool found=false;
 for(uint depth=0u;depth<512u;depth++) {
  uint scope=mv_scope(CA cursor);if(scope==MV_NONE) {d[H_ERROR_NODE]=cursor;return 0u;}
  if(scope==MV_NONE-1u || d[scope+4u]!=MV_HANDLER) return 3u;
  MV_AT(chain,count++)=scope;size+=d[scope+7u];if(mv_u64(CA scope+22u)==mv_u64(CA owner+22u)) {found=true;break;}
  cursor=mv_aux(CA scope,0u);
 }
 if(!found) return 2u;uint selected=MV_AT(chain,count-1u),handler=mv_op(CA d[selected+17u]);
 if(!aborting && (d[handler+14u]!=0u)!=stateful) return 3u;
 if(stateful&&!aborting) {
  uint state=mv_value_at(CA mv_aux(CA n,2u));if(!mv_ready(CA state)) {d[H_ERROR_NODE]=mv_aux(CA n,2u);return 0u;}
  uint actual=mv_runtime_type(CA state);if(actual==0u) return 0u;if(!mv_compatible(CA actual,d[handler+4u])) return 3u;
 }
 if(!aborting&&multi) {
  uint affine=mv_affine(CA mv_aux(CA captured,0u));if(affine!=0u) return affine==2u?2u:3u;
  affine=mv_affine(CA mv_aux(CA captured,1u));if(affine!=0u) return affine==2u?2u:3u;
  affine=mv_affine(CA mv_aux(CA n,1u));if(affine!=0u) return affine==2u?2u:3u;
  if(stateful) {affine=mv_affine(CA mv_aux(CA n,2u));if(affine!=0u) return affine==2u?2u:3u;}
 }
 if(!mv_effect_space(CA size)) return 2u;
 uint call=mv_n(CA mv_fresh(CA MV_OPERATION,3u,0u));d[call+17u]=d[H_RETURN];mv_site(CA call,n,op);mv_move(CA mv_aux(CA n,1u),mv_aux(CA call,1u));
 if(aborting) {mv_borrow(CA mv_aux(CA selected,1u),mv_aux(CA call,0u));mv_borrow(CA mv_aux(CA n,arity+1u),mv_aux(CA call,2u));}
 else {
  uint rebuilt=MV_NONE;
  for(uint reverse=count;reverse!=0u;reverse--) {
   uint old=MV_AT(chain,reverse-1u),fresh=mv_n(CA mv_fresh(CA MV_HANDLER,d[old+7u],0u));d[fresh+16u]=1u;d[fresh+17u]=d[old+17u];mv_set64(CA fresh+22u,mv_u64(CA old+22u));
   for(uint slot=0u;slot<d[old+7u];slot++) {
    if(reverse==count&&slot==0u) mv_borrow(CA mv_aux(CA n,arity+1u),mv_aux(CA fresh,slot));
    else if(reverse==count&&slot==1u) mv_borrow(CA mv_aux(CA n,arity),mv_aux(CA fresh,slot));
    else if(reverse==count&&slot==d[old+7u]-1u&&stateful) mv_move(CA mv_aux(CA n,2u),mv_aux(CA fresh,slot));
    else if(slot==0u) mv_connect(CA d[rebuilt+5u],mv_aux(CA fresh,slot));
    else mv_borrow(CA mv_aux(CA old,slot),mv_aux(CA fresh,slot));
   }
   rebuilt=fresh;
  }
  mv_borrow(CA mv_aux(CA captured,0u),mv_aux(CA call,0u));mv_connect(CA d[rebuilt+5u],mv_aux(CA call,2u));
 }
 for(uint i=0u;i<d[n+7u];i++) if(i!=1u && !(i==2u&&stateful&&!aborting)) mv_erase(CA mv_aux(CA n,i));
 mv_move(CA d[n+5u],d[call+5u]);if(aborting||!multi) d[owner+30u]=(flags&~3u)|1u|(aborting?8u:0u);
 mv_drop(CA n);d[H_PRACTICAL]++;return 1u;
}
