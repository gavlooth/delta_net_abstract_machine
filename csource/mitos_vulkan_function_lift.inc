uint mv_function_lift(CX uint n) {
 uint arity=d[n+7u];if(arity==0u || arity>128u) return 2u;
 uint signature=mv_sig(CA d[n+17u]);
 if(arity!=d[signature+2u]+d[mv_sx(CA signature)+2u]+1u) return 3u;
 MV_LOCAL(common_origins,128,P_COORDS);MV_LOCAL(common_branches,64,P_COORDS+128u);uint common=0u,position=MV_NONE,spread=MV_NONE;
 for(uint i=1u;i<arity;i++) {
  uint value=mv_value_at(CA mv_aux(CA n,i));common=mv_assignments(CA value,common_origins,common_branches,common);
  if(common>=MV_NONE-1u) return common==MV_NONE?2u:3u;
  uint bare=mv_unwrap(CA value);if(bare==MV_NONE) return 3u;
  if(spread==MV_NONE && d[bare+4u]==0u) {spread=bare;position=i;}
 }
 if(spread==MV_NONE) return 0u;
 uint source_count=d[spread+7u];if(source_count>512u) return 2u;
 uint count=0u,wrappers=0u;
 for(uint i=0u;i<source_count;i++) {
  MV_LOCAL(origins,128,P_BRANCH_COORDS);MV_LOCAL(choices,64,P_BRANCH_COORDS+128u);for(uint j=0u;j<common;j++) {mv_scratch_set64(CA origins,j,mv_scratch64(CA common_origins,j));MV_AT(choices,j)=MV_AT(common_branches,j);}
  uint used=mv_assignments(CA mv_value_at(CA mv_aux(CA spread,i)),origins,choices,common);
  if(used==MV_NONE) return 2u;if(used!=MV_NONE-1u) {count++;wrappers+=used;}
 }
 if(count==0u) return 3u;
 if(count>1u) for(uint i=0u;i<arity;i++) {uint affine=mv_affine(CA mv_aux(CA n,i));if(affine!=0u) return affine==2u?2u:3u;}
 uint64_t origin=mv_u64(CA 52u),identity=mv_u64(CA n+22u);uint identities=identity==uint64_t(0)?2u:1u;
 if(origin==uint64_t(0) || origin>~uint64_t(0)-uint64_t(identities)) return 3u;
 if(identity==uint64_t(0)) identity=origin+uint64_t(1);
 wrappers+=count*common;uint rejected=source_count-count;
 uint nodes=1u+count+arity-1u+rejected+wrappers;
 uint ports=count+1u+count*(arity+1u)+(arity-1u)*(count+1u)+rejected+2u*wrappers;
 uint links=count+count*arity+(arity-1u)*count+wrappers;
 if(!mv_space(CA nodes,ports,count*arity+wrappers,links)) return 2u;
 uint output=mv_n(CA mv_fresh(CA 0u,count,0u));d[output+11u]=1u;mv_set64(CA output+12u,origin);
 MV_LOCAL(shares,128,P_LEAF);for(uint i=0u;i<arity;i++) {
  MV_AT(shares,i)=MV_NONE;if(i==position) continue;
  MV_AT(shares,i)=mv_n(CA mv_fresh(CA 0u,count,1u));mv_move(CA mv_aux(CA n,i),d[MV_AT(shares,i)+5u]);
 }
 uint out_index=0u;
 for(uint i=0u;i<source_count;i++) {
  MV_LOCAL(origins,128,P_BRANCH_COORDS);MV_LOCAL(choices,64,P_BRANCH_COORDS+128u);for(uint j=0u;j<common;j++) {mv_scratch_set64(CA origins,j,mv_scratch64(CA common_origins,j));MV_AT(choices,j)=MV_AT(common_branches,j);}
  uint selected=mv_value_at(CA mv_aux(CA spread,i)),used=mv_assignments(CA selected,origins,choices,common);
  if(used==MV_NONE-1u) {uint eraser=mv_n(CA mv_fresh(CA 2u,0u,1u));mv_move(CA mv_aux(CA spread,i),d[eraser+5u]);continue;}
  uint copy=mv_n(CA mv_fresh(CA MV_FUNCTION,arity,0u));for(uint k=16u;k<MV_NODE_WORDS;k++) d[copy+k]=d[n+k];mv_set64(CA copy+22u,identity);
  for(uint j=0u;j<arity;j++) if(j!=position) mv_connect(CA mv_aux(CA copy,j),mv_aux(CA MV_AT(shares,j),out_index));
  uint wrapped=mv_wrap_value(CA selected,common_origins,common_branches,common);
  if(common!=0u) mv_connect(CA mv_aux(CA copy,position),d[wrapped+5u]);
  else mv_move(CA mv_aux(CA spread,i),mv_aux(CA copy,position));
  uint result=mv_wrap_value(CA copy,origins,choices,used);mv_connect(CA d[result+5u],mv_aux(CA output,out_index++));
 }
 uint wrapped=mv_value_at(CA mv_aux(CA n,position));mv_drop_wrappers(CA wrapped,spread);mv_drop(CA spread);
 mv_move(CA d[n+5u],d[output+5u]);mv_drop(CA n);mv_set64(CA 52u,origin+uint64_t(identities));d[H_PRACTICAL]++;return 1u;
}
