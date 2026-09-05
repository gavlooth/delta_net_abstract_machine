uint mv_lift(CX uint n,uint op) {
 uint arity=d[op+1u];if(d[op+2u]!=0u) return 0u;
 if(arity>128u) return 2u;
 MV_LOCAL(common_origins,128,P_COORDS);MV_LOCAL(common_branches,64,P_COORDS+128u);uint common=0u,position=MV_NONE,spread=MV_NONE;
 for(uint i=0u;i<arity;i++) {
  uint value=mv_value_at(CA mv_aux(CA n,i));
  common=mv_assignments(CA value,common_origins,common_branches,common);if(common>=MV_NONE-1u) return common==MV_NONE?2u:3u;
  uint bare=mv_unwrap(CA value);if(bare==MV_NONE) return 3u;
  if(spread==MV_NONE && d[bare+4u]==0u) {spread=bare;position=i;}
 }
 if(spread==MV_NONE) return 0u;
 uint branches=d[spread+7u];if(branches>512u) return 2u;
 uint count=0u,wrappers=0u;
 for(uint i=0u;i<branches;i++) {
  MV_LOCAL(origins,128,P_BRANCH_COORDS);MV_LOCAL(choices,64,P_BRANCH_COORDS+128u);
  for(uint j=0u;j<common;j++) {mv_scratch_set64(CA origins,j,mv_scratch64(CA common_origins,j));MV_AT(choices,j)=MV_AT(common_branches,j);}
  uint used=mv_assignments(CA mv_value_at(CA mv_aux(CA spread,i)),origins,choices,common);
  if(used==MV_NONE) return 2u;
  if(used!=MV_NONE-1u) {count++;wrappers+=used;}
 }
 if(count==0u) return 3u;
 uint64_t origin=mv_u64(CA 52u);if(origin==~uint64_t(0) || origin==uint64_t(0)) return 3u;
 uint extra_wrappers=count*common+wrappers;
 uint nodes=1u+arity+count*6u+extra_wrappers+(branches-count)+arity+1u;
 uint ports=count+1u+arity*(count+1u)+1u+count*(arity+14u)+extra_wrappers*2u+(branches-count)+4u;
 uint links=count+arity*count+1u+count*(arity+8u)+extra_wrappers+3u;
 if(!mv_space(CA nodes,ports,ports,links)) return 2u;
 uint output=mv_n(CA mv_fresh(CA 0u,count,0u));d[output+11u]=1u;mv_set64(CA output+12u,origin);
 MV_LOCAL(shares,129,P_LEAF);
 for(uint i=0u;i<=arity;i++) {
  MV_AT(shares,i)=MV_NONE;if(i==position) continue;
  MV_AT(shares,i)=mv_n(CA mv_fresh(CA 0u,count+(i==arity?1u:0u),1u));
  mv_move(CA mv_aux(CA n,i==arity?arity+1u:i),d[MV_AT(shares,i)+5u]);
 }
 uint out_index=0u;
 for(uint i=0u;i<branches;i++) {
  MV_LOCAL(origins,128,P_BRANCH_COORDS);MV_LOCAL(choices,64,P_BRANCH_COORDS+128u);
  for(uint j=0u;j<common;j++) {mv_scratch_set64(CA origins,j,mv_scratch64(CA common_origins,j));MV_AT(choices,j)=MV_AT(common_branches,j);}
  uint selected=mv_value_at(CA mv_aux(CA spread,i));
  uint used=mv_assignments(CA selected,origins,choices,common);
  if(used==MV_NONE-1u) {
   uint eraser=mv_n(CA mv_fresh(CA 2u,0u,1u));mv_move(CA mv_aux(CA spread,i),d[eraser+5u]);continue;
  }
  uint body=mv_n(CA mv_fresh(CA MV_OPERATION,arity+2u,0u));
  for(uint k=16u;k<MV_NODE_WORDS;k++) d[body+k]=d[n+k];
  uint identity=mv_identity(CA 0u);mv_connect(CA mv_aux(CA body,arity),d[identity+5u]);
  mv_wrap_port(CA mv_identity_port(CA identity),origins,choices,used);
  for(uint j=0u;j<=arity;j++) {
   if(j==position) continue;
   mv_connect(CA mv_aux(CA body,j==arity?arity+1u:j),mv_aux(CA MV_AT(shares,j),out_index));
  }
  uint wrapped=mv_wrap_value(CA selected,common_origins,common_branches,common);
  if(common==0u) mv_move(CA mv_aux(CA spread,i),mv_aux(CA body,position));
  else mv_connect(CA mv_aux(CA body,position),d[wrapped+5u]);
  mv_connect(CA d[body+5u],mv_aux(CA output,out_index++));
 }
 mv_connect(CA mv_aux(CA n,arity+1u),mv_aux(CA MV_AT(shares,arity),count));
 uint wrapped=mv_value_at(CA mv_aux(CA n,position));mv_drop_wrappers(CA wrapped,spread);mv_drop(CA spread);
 mv_set64(CA 52u,origin+uint64_t(1));mv_finish(CA n,output);d[H_PRACTICAL]++;return 1u;
}
