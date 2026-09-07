/* Graph cursor/collector transitions. Continuations carry the returned handler
 * wire; no host loop evaluates a callback or copies a remaining cursor tail. */
void mv_site(CX uint target,uint source,uint op) {
 d[target+20u]=d[op+5u]!=0u?d[op+5u]:d[source+20u];d[target+21u]=d[source+21u];
 d[target+26u]=d[source+26u];d[target+27u]=d[source+27u];
}
uint mv_callable(CX uint value,uint arity) {
 uint bare=mv_unwrap(CA value);if(bare==MV_NONE || d[bare+4u]!=MV_FUNCTION) return MV_NONE;
 uint signature=mv_sig(CA d[bare+17u]);
 if(d[signature]!=0u || d[signature+1u]!=arity || d[signature+6u]>=d[H_OP_COUNT]) return MV_NONE;
 return bare;
}
uint mv_stage_call(CX uint callable) {
 uint signature=mv_sig(CA d[callable+17u]);
 uint call=mv_n(CA mv_fresh(CA MV_OPERATION,d[signature+1u]+3u,0u));d[call+17u]=d[signature+6u];return call;
}
uint mv_for_each_begin(CX uint n,uint op) {
 if(d[op+1u]!=2u || d[n+7u]!=4u || d[op+2u]!=0u) return 3u;
 uint input=mv_value_at(CA mv_aux(CA n,0u)),array=mv_unwrap(CA input);
 uint action=mv_value_at(CA mv_aux(CA n,1u)),function=mv_callable(CA action,1u);
 if(array==MV_NONE || d[array+4u]!=MV_ARRAY || function==MV_NONE) return 3u;
 if(d[62u]>=d[H_OP_COUNT] || d[mv_op(CA d[62u])]!=21u) return 3u;
 uint count=d[array+7u];if(count>65536u) return 2u;
 if(count>1u) {uint affine=mv_affine(CA mv_aux(CA n,1u));if(affine!=0u) return affine==2u?2u:3u;}
 uint signature=mv_sig(CA d[function+17u]),sx=mv_sx(CA signature);MV_LOCAL(bindings,256,P_BINDINGS);
 for(uint i=0u;i<256u;i++) MV_AT(bindings,i)=0u;
 for(uint i=0u;i<d[sx+2u];i++) {
  uint value=mv_unwrap(CA mv_value_at(CA mv_aux(CA function,i+1u)));
  if(value==MV_NONE || d[value+4u]!=MV_TYPE || d[value+19u]!=0u || d[value+18u]==0u || d[value+18u]>=d[H_TYPE_COUNT]) return 3u;
  MV_AT(bindings,d[signature+3u]+i)=d[value+18u];
 }
 uint t=mv_td(CA d[array+16u]);
 if(d[t]!=2u || d[t+2u]!=8u || d[t+5u]!=1u) return 3u;
 uint element=d[MV_META_OFF+d[t+4u]];
 if(!mv_unify(CA d[MV_META_OFF+d[sx+1u]],element,bindings,true) || mv_resolve(CA d[sx],bindings)==0u) return 3u;
 MV_LOCAL(origins,128,P_COORDS);MV_LOCAL(branches,64,P_COORDS+128u);uint coordinates=mv_assignments(CA input,origins,branches,0u);
 if(coordinates<MV_NONE-1u) coordinates=mv_assignments(CA action,origins,branches,coordinates);
 if(coordinates>=MV_NONE-1u) return coordinates==MV_NONE?2u:3u;
 if(!mv_space(CA count+coordinates+3u,count*3u+coordinates*2u+8u,count*2u+coordinates+2u,count*2u+coordinates+5u)) return 2u;
 uint tail=mv_n(CA mv_fresh(CA MV_I64,0u,0u));d[tail+16u]=6u;
 tail=mv_wrap_value(CA tail,origins,branches,coordinates);
 for(uint i=count;i!=0u;i--) {
  uint cursor=mv_n(CA mv_fresh(CA MV_CURSOR,2u,0u));mv_set64(CA cursor+18u,uint64_t(count-i+1u));
  mv_move(CA mv_aux(CA array,i-1u),mv_aux(CA cursor,0u));mv_connect(CA d[tail+5u],mv_aux(CA cursor,1u));tail=cursor;
 }
 uint next=mv_n(CA mv_fresh(CA MV_OPERATION,5u,0u));d[next+17u]=d[62u];mv_site(CA next,n,op);
 uint ignored=mv_n(CA mv_fresh(CA MV_I64,0u,0u));d[ignored+16u]=6u;
 mv_connect(CA d[tail+5u],mv_aux(CA next,0u));mv_connect(CA d[ignored+5u],mv_aux(CA next,2u));
 mv_move(CA mv_aux(CA n,1u),mv_aux(CA next,1u));mv_move(CA mv_aux(CA n,2u),mv_aux(CA next,3u));
 mv_move(CA mv_aux(CA n,3u),mv_aux(CA next,4u));mv_move(CA d[n+5u],d[next+5u]);
 mv_drop_wrappers(CA input,array);mv_drop(CA array);mv_drop(CA n);d[H_PRACTICAL]++;return 1u;
}
uint mv_for_each_next(CX uint n,uint op) {
 if(d[op+1u]!=3u || d[n+7u]!=5u || d[op+2u]!=0u) return 3u;
 uint preceding=mv_aux(CA n,2u);if(!mv_ready(CA mv_value_at(CA preceding))) {d[H_ERROR_NODE]=preceding;return 0u;}
 uint cursor=mv_value_at(CA mv_aux(CA n,0u)),bare=mv_unwrap(CA cursor);
 if(bare==MV_NONE) {d[H_ERROR_NODE]=mv_aux(CA n,0u);return 0u;}
 if(d[bare+4u]==MV_I64 && d[bare+16u]==6u) {
  if(!mv_space(CA 4u,4u,1u,3u)) return 2u;mv_finish(CA n,cursor);d[H_PRACTICAL]++;return 1u;
 }
 if(cursor!=bare || d[bare+4u]!=MV_CURSOR || d[bare+7u]!=2u || mv_u64(CA bare+18u)==uint64_t(0) || mv_u64(CA bare+18u)>uint64_t(65536)) return 3u;
 uint action=mv_value_at(CA mv_aux(CA n,1u));if(!mv_ready(CA action)) {d[H_ERROR_NODE]=mv_aux(CA n,1u);return 0u;}
 uint function=mv_callable(CA action,1u);if(function==MV_NONE) return 3u;
 if(!mv_space(CA 9u,28u,10u,19u)) return 2u;
 bool last=mv_u64(CA bare+18u)==uint64_t(1);
 uint next=mv_n(CA mv_fresh(CA MV_OPERATION,5u,0u));d[next+17u]=d[n+17u];mv_site(CA next,n,op);
 uint call=mv_stage_call(CA function);mv_site(CA call,n,op);
 uint share=mv_n(CA mv_fresh(CA last?MV_I64:0u,last?0u:2u,last?0u:1u));if(last) d[share+16u]=6u;
 uint eraser=mv_n(CA mv_fresh(CA 2u,0u,1u));uint continuation=mv_n(CA mv_continuation(CA next,2u,4u));
 if(last) {mv_move(CA mv_aux(CA n,1u),mv_aux(CA call,0u));mv_connect(CA d[share+5u],mv_aux(CA next,1u));}
 else {mv_move(CA mv_aux(CA n,1u),d[share+5u]);mv_connect(CA mv_aux(CA share,0u),mv_aux(CA call,0u));mv_connect(CA mv_aux(CA share,1u),mv_aux(CA next,1u));}
 mv_move(CA mv_aux(CA bare,0u),mv_aux(CA call,1u));mv_move(CA mv_aux(CA bare,1u),mv_aux(CA next,0u));
 mv_move(CA preceding,d[eraser+5u]);mv_move(CA mv_aux(CA n,3u),mv_aux(CA next,3u));
 mv_move(CA mv_aux(CA n,4u),mv_aux(CA call,3u));mv_connect(CA d[continuation+5u],mv_aux(CA call,2u));
 mv_move(CA d[n+5u],d[call+5u]);mv_drop(CA bare);mv_drop(CA n);d[H_PRACTICAL]++;return 1u;
}
uint mv_join_begin(CX uint n,uint op) {
 uint operands=d[op+1u];if(operands==0u || operands>65536u || d[n+7u]!=operands+2u || d[op+2u]!=0u || d[op+3u]>=d[H_OP_COUNT]) return 3u;
 uint count=operands-1u,wait_op=mv_op(CA d[op+3u]);
 if(d[wait_op]!=22u || d[wait_op+1u]!=operands || d[wait_op+2u]!=0u) return 3u;
 for(uint i=0u;i<operands;i++) {
  uint value=mv_value_at(CA mv_aux(CA n,i));if(!mv_ready(CA value)) {d[H_ERROR_NODE]=mv_aux(CA n,i);return 0u;}
  if(mv_callable(CA value,i==count?count:0u)==MV_NONE) return 3u;
 }
 for(uint i=0u;i<d[H_NODES];i++) d[mv_n(CA i)+31u]=0u;
 for(uint i=0u;i<count;i++) {
  uint affine=mv_claim_affine(CA mv_aux(CA n,i),i+1u);
  if(affine!=0u) {
   for(uint j=0u;j<d[H_NODES];j++) d[mv_n(CA j)+31u]=0u;
   return affine==2u?2u:3u;
  }
 }
 for(uint i=0u;i<d[H_NODES];i++) d[mv_n(CA i)+31u]=0u;
 if(!mv_space(CA 2u+count*6u,count*18u+6u,count*8u+1u,count*11u+4u)) return 2u;
 uint collector=mv_n(CA mv_fresh(CA MV_OPERATION,count+3u,0u));d[collector+17u]=d[op+3u];mv_site(CA collector,n,op);
 uint share=mv_n(CA mv_fresh(CA 0u,count+1u,1u));mv_move(CA mv_aux(CA n,count+2u),d[share+5u]);
 for(uint i=0u;i<count;i++) {
  uint function=mv_callable(CA mv_value_at(CA mv_aux(CA n,i)),0u),call=mv_stage_call(CA function),identity=mv_identity(CA 0u);
  mv_site(CA call,function,op);d[call+21u]=i;
  mv_move(CA mv_aux(CA n,i),mv_aux(CA call,0u));mv_connect(CA d[identity+5u],mv_aux(CA call,1u));
  mv_connect(CA mv_aux(CA share,i),mv_aux(CA call,2u));mv_connect(CA d[call+5u],mv_aux(CA collector,i));
 }
 mv_move(CA mv_aux(CA n,count),mv_aux(CA collector,count));mv_move(CA mv_aux(CA n,count+1u),mv_aux(CA collector,count+1u));
 mv_connect(CA mv_aux(CA share,count),mv_aux(CA collector,count+2u));mv_move(CA d[n+5u],d[collector+5u]);
 mv_drop(CA n);d[H_PRACTICAL]++;return 1u;
}
uint mv_join_wait(CX uint n,uint op) {
 uint operands=d[op+1u];if(operands==0u || operands>65536u || d[n+7u]!=operands+2u || d[op+2u]!=0u) return 3u;
#ifdef MV_DEVICE_SCHEDULE
 /* Private rooted-demand marker; the scheduler only enumerates result slots
  * after this collector's complete layout validation, and only under a pure
  * pending host lease. The result function and lambda bodies are not demands. */
 if(s[S_HOST_COUNT]!=0u) d[mv_p(CA d[n+5u])+13u]=s[S_EPOCH]|1u;
#endif
 uint count=operands-1u;
 for(uint i=0u;i<operands;i++) if(!mv_ready(CA mv_value_at(CA mv_aux(CA n,i)))) {d[H_ERROR_NODE]=mv_aux(CA n,i);return 0u;}
 uint function=mv_callable(CA mv_value_at(CA mv_aux(CA n,count)),count);if(function==MV_NONE) return 3u;
 if(!mv_space(CA 1u,count+4u,0u,count+3u)) return 2u;
 uint call=mv_stage_call(CA function);mv_site(CA call,n,op);mv_move(CA mv_aux(CA n,count),mv_aux(CA call,0u));
 for(uint i=0u;i<count;i++) mv_move(CA mv_aux(CA n,i),mv_aux(CA call,i+1u));
 mv_move(CA mv_aux(CA n,count+1u),mv_aux(CA call,count+1u));mv_move(CA mv_aux(CA n,count+2u),mv_aux(CA call,count+2u));
 mv_move(CA d[n+5u],d[call+5u]);mv_drop(CA n);d[H_PRACTICAL]++;return 1u;
}
uint mv_auto_join(CX uint n,uint op) {
 uint operands=d[op+1u];if(operands==0u || operands>65536u || d[n+7u]!=operands+2u || d[op+2u]!=0u || d[op+3u]>=d[H_OP_COUNT]) return 3u;
 uint count=operands-1u;if(mv_u64(CA n+18u)>uint64_t(count)) return 3u;uint cursor=d[n+18u];
 uint wait_op=mv_op(CA d[op+3u]);if(d[wait_op]!=22u || d[wait_op+1u]!=operands) return 3u;
 uint scope=mv_value_at(CA mv_aux(CA n,count+2u));if(!mv_ready(CA scope)) {d[H_ERROR_NODE]=mv_aux(CA n,count+2u);return 0u;}
 if(cursor==0u && d[scope+4u]==MV_I64 && d[scope+16u]==6u) return mv_join_begin(CA n,op);
 if(cursor==count) return mv_join_wait(CA n,op);
 if(cursor!=0u && !mv_ready(CA mv_value_at(CA mv_aux(CA n,cursor-1u)))) {d[H_ERROR_NODE]=mv_aux(CA n,cursor-1u);return 0u;}
 uint thunk=mv_value_at(CA mv_aux(CA n,cursor));if(!mv_ready(CA thunk)) {d[H_ERROR_NODE]=mv_aux(CA n,cursor);return 0u;}
 uint function=mv_callable(CA thunk,0u);if(function==MV_NONE) return 3u;
 if(!mv_space(CA 7u,count+22u,8u,count+13u)) return 2u;
 uint next=mv_n(CA mv_fresh(CA MV_OPERATION,count+3u,0u));d[next+17u]=d[n+17u];mv_set64(CA next+18u,uint64_t(cursor+1u));mv_site(CA next,n,op);
 uint call=mv_stage_call(CA function);mv_site(CA call,n,op);uint continuation=mv_n(CA mv_continuation(CA next,cursor,count+2u));
 for(uint i=0u;i<count+2u;i++) if(i!=cursor) mv_move(CA mv_aux(CA n,i),mv_aux(CA next,i));
 mv_move(CA mv_aux(CA n,cursor),mv_aux(CA call,0u));mv_connect(CA d[continuation+5u],mv_aux(CA call,1u));
 mv_move(CA mv_aux(CA n,count+2u),mv_aux(CA call,2u));mv_move(CA d[n+5u],d[call+5u]);mv_drop(CA n);d[H_PRACTICAL]++;return 1u;
}
