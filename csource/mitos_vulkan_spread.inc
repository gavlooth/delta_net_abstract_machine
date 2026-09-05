uint mv_runtime_type(CX uint value);
uint mv_unwrap(CX uint n) {
 for(uint depth=0u;depth<512u;depth++) {
  if(n==MV_NONE || d[n+4u]!=MV_BRANCH) return n;
  n=mv_value_at(CA mv_aux(CA n,0u));
 }
 return MV_NONE;
}
uint mv_unary(CX uint constructor,uint element) {
 uint table=d[H_META_OFF]+d[58u];
 for(uint i=0u;i<d[59u];i++) if(d[table+i*3u]==constructor && d[table+i*3u+1u]==element) return d[table+i*3u+2u];
 MV_LOCAL(args,1,P_UNARY);MV_AT(args,0)=element;return mv_intern(CA constructor,args,1u);
}
/* Coordinate arrays contain metadata only. Values remain graph endpoints. */
uint mv_assignments(CX uint value,MV_REF(origins),MV_REF(branches),uint used) {
 for(uint depth=0u;depth<512u;depth++) {
  if(value==MV_NONE) return MV_NONE;
  if(d[value+4u]!=MV_BRANCH) return used;
  uint64_t origin=mv_u64(CA value+18u);uint branch=d[value+21u];
  uint position=0u;while(position<used && mv_scratch64(CA origins,position)<origin) position++;
  if(position<used && mv_scratch64(CA origins,position)==origin) {if(MV_AT(branches,position)!=branch) return MV_NONE-1u;}
  else {
   if(used==64u) return MV_NONE;
   for(uint i=used;i>position;i--) {mv_scratch_set64(CA origins,i,mv_scratch64(CA origins,i-1u));MV_AT(branches,i)=MV_AT(branches,i-1u);}
   mv_scratch_set64(CA origins,position,origin);MV_AT(branches,position)=branch;used++;
  }
  value=mv_value_at(CA mv_aux(CA value,0u));
 }
 return MV_NONE;
}
uint mv_wrapper(CX uint64_t origin,uint branch,uint type) {
 uint n=mv_n(CA mv_fresh(CA MV_BRANCH,1u,0u));mv_set64(CA n+18u,origin);d[n+21u]=branch;d[n+16u]=type;return n;
}
uint mv_wrap_value(CX uint value,MV_REF(origins),MV_REF(branches),uint count) {
 for(uint i=count;i!=0u;i--) {
  uint wrapper=mv_wrapper(CA mv_scratch64(CA origins,i-1u),MV_AT(branches,i-1u),d[value+16u]);uint principal=d[value+5u];
  if(d[mv_p(CA principal)+5u]!=MV_NONE) mv_move(CA mv_other(CA principal),mv_aux(CA wrapper,0u));
  else mv_connect(CA principal,mv_aux(CA wrapper,0u));
  value=wrapper;
 }
 return value;
}
void mv_wrap_port(CX uint port,MV_REF(origins),MV_REF(branches),uint count) {
 if(count==0u) return;
 uint value=mv_value_at(CA port);uint first=MV_NONE,previous=MV_NONE;
 for(uint i=0u;i<count;i++) {
  uint wrapper=mv_wrapper(CA mv_scratch64(CA origins,i),MV_AT(branches,i),value==MV_NONE?0u:d[value+16u]);
  if(first==MV_NONE) first=wrapper;
  if(previous!=MV_NONE) mv_connect(CA mv_aux(CA previous,0u),d[wrapper+5u]);
  previous=wrapper;
 }
 mv_move(CA port,mv_aux(CA previous,0u));mv_connect(CA port,d[first+5u]);
}
void mv_drop_wrappers(CX uint wrapped,uint bare) {
 while(wrapped!=bare && wrapped!=MV_NONE) {
  uint next=mv_value_at(CA mv_aux(CA wrapped,0u));mv_drop(CA wrapped);wrapped=next;
 }
}
uint mv_identity(CX uint reserved) {
 uint first=mv_n(CA mv_fresh(CA 1u,2u,0u)),second=mv_n(CA mv_fresh(CA 1u,2u,0u));
 uint eraser=mv_n(CA mv_fresh(CA 2u,0u,1u)),binding=mv_n(CA mv_fresh(CA 0u,1u,1u));
 uint box=mv_n(CA mv_fresh(CA MV_FUNCTION,1u,0u));d[box+16u]=9u;d[box+17u]=d[H_CONTINUATION];
 mv_set64(CA binding+8u,uint64_t(1));mv_set64(CA mv_p(CA mv_aux(CA binding,0u))+10u,~uint64_t(0));
 mv_connect(CA mv_aux(CA box,0u),d[first+5u]);mv_connect(CA mv_aux(CA first,0u),d[second+5u]);
 mv_connect(CA mv_aux(CA first,1u),d[binding+5u]);mv_connect(CA mv_aux(CA second,0u),mv_aux(CA binding,0u));
 mv_connect(CA mv_aux(CA second,1u),d[eraser+5u]);return box;
}
uint mv_identity_port(CX uint box) {
 uint first=mv_n(CA d[mv_p(CA mv_other(CA mv_aux(CA box,0u)))+4u]);
 uint second=mv_n(CA d[mv_p(CA mv_other(CA mv_aux(CA first,0u)))+4u]);return mv_aux(CA second,0u);
}
