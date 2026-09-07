bool mv_signature_matches(CX uint n,uint signature,uint arity) {
 if(d[signature+1u]!=arity) return false;
 uint sx=mv_sx(CA signature);MV_LOCAL(bindings,256,P_BINDINGS);for(uint i=0u;i<256u;i++) MV_AT(bindings,i)=0u;
 if(d[sx+2u]!=0u) return false;
 for(uint i=0u;i<arity;i++) {
  uint value=mv_value_at(CA mv_aux(CA n,i));
  if(value==MV_NONE || !mv_unify(CA d[MV_META_OFF+d[sx+1u]+i],mv_runtime_type(CA value),bindings,true)) return false;
 }
 return true;
}
bool mv_tuple_contained(CX uint a,uint b,uint arity) {
 uint ax=mv_sx(CA a),bx=mv_sx(CA b);MV_LOCAL(first,256,P_BINDINGS);for(uint i=0u;i<256u;i++) MV_AT(first,i)=MV_NONE;
 for(uint i=0u;i<arity;i++)
  if(!mv_patterns_contained(CA d[MV_META_OFF+d[ax+1u]+i],d[MV_META_OFF+d[bx+1u]+i],first)) return false;
 return true;
}
bool mv_more_specific(CX uint a,uint b,uint arity) {
 return mv_tuple_contained(CA a,b,arity) && !mv_tuple_contained(CA b,a,arity);
}
/* Instantiate one immutable closed definition, never a mutable program/net.
 * Template slots are local indices; the append-only bases relocate all edges.
 * The template's interface is consumed by the caller's existing CHILD port. */
void mv_instantiate(CX uint t,uint destination) {
 uint nb=d[H_NODES],pb=d[H_PORTS],wb=d[H_WIRES],lb=d[H_LINKS];
 d[H_NODES]+=d[t+H_NODES];d[H_PORTS]+=d[t+H_PORTS];d[H_WIRES]+=d[t+H_WIRES];d[H_LINKS]+=d[t+H_LINKS];
 for(uint i=0u;i<d[t+H_NODES];i++) {
  uint source=t+d[t+H_NOFF]+i*MV_NODE_WORDS,target=mv_n(CA nb+i);
  for(uint j=0u;j<MV_NODE_WORDS;j++) d[target+j]=d[source+j];
  if(d[target+2u]==0u) continue;
  d[target]=1u;d[target+1u]=0u;d[target+3u]=0u;
  d[target+5u]+=pb;d[target+6u]+=lb;
 }
 for(uint i=0u;i<d[t+H_PORTS];i++) {
  uint source=t+d[t+H_POFF]+i*MV_PORT_WORDS,target=mv_p(CA pb+i);
  for(uint j=0u;j<MV_PORT_WORDS;j++) d[target+j]=d[source+j];
  if(d[target+2u]==0u) continue;
  d[target]=1u;d[target+1u]=0u;d[target+3u]=0u;
  if(d[target+4u]!=MV_NONE) d[target+4u]+=nb;
  d[target+5u]+=wb;
 }
 for(uint i=0u;i<d[t+H_WIRES];i++) {
  uint source=t+d[t+H_WOFF]+i*MV_WIRE_WORDS,target=mv_w(CA wb+i);
  for(uint j=0u;j<MV_WIRE_WORDS;j++) d[target+j]=d[source+j];
  if(d[target+2u]==0u) continue;
  d[target]=1u;d[target+1u]=0u;d[target+3u]=0u;d[target+4u]+=pb;d[target+5u]+=pb;
 }
 for(uint i=0u;i<d[t+H_LINKS];i++) d[MV_LOFF+lb+i]=d[t+d[t+H_LOFF]+i]+pb;
 uint root=pb+d[t+d[t+H_ROFF]];mv_move(CA root,destination);d[mv_p(CA root)+2u]=0u;
}
uint mv_generic(CX uint n,uint op) {
 uint arity=d[op+1u],count=d[op+11u],list=MV_META_OFF+d[op+10u];
 if(d[op+2u]!=0u || d[n+7u]!=arity+2u) return 3u;
 uint selected=MV_NONE;
 for(uint i=0u;i<count;i++) {
  uint sid=d[list+i*2u];if(sid==MV_NONE) return 0u;
  uint signature=mv_sig(CA sid);
  bool applicable=mv_signature_matches(CA n,signature,arity);
  if(d[H_RULE_ERROR]==8u) return 2u;
  if(!applicable) continue;
  bool dominated=false;
  for(uint j=0u;j<count;j++) {
   uint other_id=d[list+j*2u];if(other_id==MV_NONE) return 0u;
   uint other=mv_sig(CA other_id);
   bool more=mv_signature_matches(CA n,other,arity) && mv_more_specific(CA other,signature,arity);
   if(d[H_RULE_ERROR]==8u) return 2u;
   if(more) {dominated=true;break;}
  }
  if(!dominated) {if(selected!=MV_NONE) {d[H_RULE_ERROR]=5u;d[H_ERROR_DETAIL_A]=selected;d[H_ERROR_DETAIL_B]=i;return 3u;}selected=i;}
 }
 if(selected==MV_NONE) {d[H_RULE_ERROR]=6u;return 3u;}
 uint template_index=d[list+selected*2u+1u];if(template_index==MV_NONE) return 0u;
 uint offset=d[MV_META_OFF+d[H_TEMPLATE_OFF]+template_index];if(offset==MV_NONE) return 0u;
 uint t=MV_META_OFF+offset;
 if(d[t+H_NODES]==MV_NONE || d[t+H_PORTS]>MV_NONE-arity-4u || d[t+H_LINKS]>MV_NONE-arity-3u
  || !mv_space(CA d[t+H_NODES]+1u,d[t+H_PORTS]+arity+4u,d[t+H_WIRES],d[t+H_LINKS]+arity+3u)) return 2u;
 uint next=mv_n(CA mv_fresh(CA MV_OPERATION,arity+3u,0u));
 uint signature=mv_sig(CA d[list+selected*2u]);d[next+17u]=d[signature+6u];d[next+20u]=d[n+20u];
 mv_instantiate(CA t,mv_aux(CA next,0u));
 for(uint i=0u;i<arity+2u;i++) mv_move(CA mv_aux(CA n,i),mv_aux(CA next,i+1u));
 mv_move(CA d[n+5u],d[next+5u]);mv_drop(CA n);d[H_PRACTICAL]++;return 1u;
}
