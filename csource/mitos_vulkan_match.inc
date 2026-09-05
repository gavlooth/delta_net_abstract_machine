uint mv_match(CX uint n,uint op) {
 uint count=d[op+13u],arity=d[op+1u],entries=d[H_META_OFF]+d[op+12u];
 if(d[op+2u]!=0u || arity!=count+1u || d[n+7u]!=arity+2u) return 3u;
 uint wrapped=mv_value_at(CA mv_aux(CA n,0u)),value=mv_unwrap(CA wrapped);if(value==MV_NONE) return 3u;
 if(d[value+4u]==0u) return 0u;
 uint selected=MV_NONE;
 for(uint i=0u;i<count;i++) {
  uint entry=entries+i*4u,constructor=d[entry];
  bool matches=constructor==MV_NONE || (d[value+4u]==MV_CONSTRUCTOR && d[value+17u]==constructor);
  if(d[value+4u]==MV_I64 && d[value+16u]==d[entry+2u])
   matches=d[entry+2u]==6u || (d[entry+2u]==5u && mv_u64(CA value+18u)==uint64_t(d[entry+3u]));
  if(matches) {selected=i;break;}
 }
 if(selected==MV_NONE) {d[H_RULE_ERROR]=7u;return 3u;}
 uint entry=entries+selected*4u,fields=d[entry+1u];bool wildcard=d[entry]==MV_NONE;
 if((wildcard&&fields>1u) || (!wildcard&&fields!=d[value+7u])) return 3u;
 uint function=mv_unwrap(CA mv_value_at(CA mv_aux(CA n,selected+1u)));if(function==MV_NONE || d[function+4u]!=MV_FUNCTION) return 3u;
 uint signature=mv_sig(CA d[function+17u]);
 if(d[signature]!=0u || d[signature+1u]!=fields) return 3u;
 MV_LOCAL(origins,128,P_COORDS);MV_LOCAL(branches,64,P_COORDS+128u);uint coordinates=mv_assignments(CA wrapped,origins,branches,0u);
 if(coordinates>=MV_NONE-1u) return coordinates==MV_NONE?2u:3u;
 if(!mv_space(CA arity+7u+coordinates,fields+22u+coordinates*2u,8u+coordinates,fields+15u+coordinates)) return 2u;
 uint next=mv_n(CA mv_fresh(CA MV_OPERATION,fields+3u,0u));d[next+17u]=d[signature+6u];d[next+20u]=d[n+20u];
 uint assertion=MV_NONE,return_box=MV_NONE;
 if(coordinates!=0u) {
  assertion=mv_n(CA mv_fresh(CA MV_OPERATION,3u,0u));d[assertion+17u]=d[H_ASSERT];mv_set64(CA assertion+18u,uint64_t(1));
  return_box=mv_continuation(CA assertion,0u,2u);mv_wrap_port(CA mv_aux(CA assertion,0u),origins,branches,coordinates);
 }
 mv_move(CA d[n+5u],d[next+5u]);mv_move(CA mv_aux(CA n,selected+1u),mv_aux(CA next,0u));
 if(wildcard && fields!=0u) mv_move(CA mv_aux(CA n,0u),mv_aux(CA next,1u));
 else if(!wildcard) {
  for(uint i=0u;i<fields;i++) mv_move(CA mv_aux(CA value,i),mv_aux(CA next,i+1u));
  mv_drop_wrappers(CA wrapped,value);mv_drop(CA value);
 }
 if(coordinates!=0u) {mv_connect(CA d[mv_n(CA return_box)+5u],mv_aux(CA next,fields+1u));mv_move(CA mv_aux(CA n,arity),mv_aux(CA assertion,1u));}
 else mv_move(CA mv_aux(CA n,arity),mv_aux(CA next,fields+1u));
 mv_move(CA mv_aux(CA n,arity+1u),mv_aux(CA next,fields+2u));
 for(uint i=0u;i<arity;i++) {
  uint port=mv_aux(CA n,i);
  if(d[mv_p(CA port)+5u]!=MV_NONE) {uint eraser=mv_node(CA 2u,port,0u);}
  else d[mv_p(CA port)+2u]=0u;
 }
 d[mv_p(CA d[n+5u])+2u]=0u;d[mv_p(CA mv_aux(CA n,arity))+2u]=0u;d[mv_p(CA mv_aux(CA n,arity+1u))+2u]=0u;d[n+2u]=0u;
 d[H_PRACTICAL]++;return 1u;
}
