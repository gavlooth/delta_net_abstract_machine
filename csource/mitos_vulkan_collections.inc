uint mv_element(CX uint value) {
 MV_LOCAL(pending,512,P_TRAVERSAL);uint used=1u,element=0u,visited=0u;MV_AT(pending,0)=value;
 while(used!=0u) {
  uint n=mv_unwrap(CA MV_AT(pending,--used));if(n==MV_NONE || ++visited>65536u) return 0u;
  if(d[n+4u]==0u) {
   if(d[n+7u]==0u || d[n+7u]>512u-used) return 0u;
   for(uint i=0u;i<d[n+7u];i++) MV_AT(pending,used++)=mv_value_at(CA mv_aux(CA n,i));
  } else {
   uint type=d[n+16u];if(type==0u || type==1u || (element!=0u&&element!=type)) return 0u;element=type;
  }
 }
 return element;
}
uint mv_runtime_type(CX uint value) {
 value=mv_unwrap(CA value);if(value==MV_NONE) return 0u;
 return d[value+4u]==0u?mv_unary(CA 10u,mv_element(CA value)):d[value+16u];
}
uint mv_spread_make(CX uint n,uint op) {
 uint arity=d[op+1u];uint64_t origin=mv_u64(CA op+6u);
 if(arity==0u || origin==uint64_t(0) || origin>uint64_t(0x7ffffffffffffffful)) return 3u;
 uint element=0u;
 for(uint i=0u;i<arity;i++) {
  uint next=mv_element(CA mv_value_at(CA mv_aux(CA n,i)));if(next==0u || (element!=0u&&element!=next)) return 3u;element=next;
 }
 if(!mv_space(CA arity*2u+2u,arity*3u+5u,arity+1u,arity*2u+3u)) return 2u;
 uint spread=mv_n(CA mv_fresh(CA 0u,arity,0u));d[spread+11u]=1u;mv_set64(CA spread+12u,origin);
 for(uint i=0u;i<arity;i++) {
  uint wrapper=mv_wrapper(CA origin,i,mv_runtime_type(CA mv_value_at(CA mv_aux(CA n,i))));
  mv_move(CA mv_aux(CA n,i),mv_aux(CA wrapper,0u));mv_connect(CA d[wrapper+5u],mv_aux(CA spread,i));
 }
 mv_finish(CA n,spread);d[H_PRACTICAL]++;return 1u;
}
bool mv_contains(CX MV_REF(values),uint count,uint value) {
 for(uint i=0u;i<count;i++) if(MV_AT(values,i)==value) return true;return false;
}
uint mv_gather(CX uint n,uint op) {
 if(d[op+1u]!=1u) return 3u;
 uint input=mv_value_at(CA mv_aux(CA n,0u));uint bare=mv_unwrap(CA input);
 if(bare==MV_NONE || d[bare+4u]!=0u) return 3u;
 MV_LOCAL(nodes,512,P_LEAF);MV_LOCAL(positions,512,P_LEAF+512u);MV_LOCAL(counts,512,P_LEAF+1024u);MV_LOCAL(containers,512,P_LEAF+1536u);MV_LOCAL(leaves,512,P_LEAF+2048u);
 uint depth=1u,container_count=0u,leaf_count=0u,element=0u,visited=0u;
 MV_LOCAL(origins,128,P_COORDS);MV_LOCAL(branches,64,P_COORDS+128u);
 MV_AT(nodes,0)=input;MV_AT(positions,0)=0u;MV_AT(counts,0)=0u;
 while(depth!=0u) {
  uint at=depth-1u,value=MV_AT(nodes,at),kind=d[value+4u];
  if(++visited>65536u) return 2u;
  if(MV_AT(positions,at)==0u) {
   if(kind==MV_BRANCH || kind==0u) {
    if(container_count==512u) return 2u;MV_AT(containers,container_count++)=value;
   } else {
    uint type=mv_runtime_type(CA value);if(type==0u || (element!=0u&&element!=type)) return 3u;element=type;
    if(leaf_count==512u) return 2u;MV_AT(leaves,leaf_count++)=value;depth--;continue;
   }
  }
  uint children=d[value+7u];
  if(MV_AT(positions,at)>=children) {depth--;continue;}
  uint child=mv_value_at(CA mv_aux(CA value,MV_AT(positions,at)++));if(child==MV_NONE) return 3u;
  uint used=MV_AT(counts,at);
  if(kind==MV_BRANCH) {
   uint64_t origin=mv_u64(CA value+18u);uint branch=d[value+21u],position=0u;
   while(position<used && mv_scratch64(CA origins,position)!=origin) position++;
   if(position<used && MV_AT(branches,position)!=branch) {depth--;continue;}
   if(position==used) {
    if(used==64u) return 2u;
    mv_scratch_set64(CA origins,used,origin);MV_AT(branches,used++)=branch;
   }
  }
  if(depth==512u) return 2u;MV_AT(nodes,depth)=child;MV_AT(positions,depth)=0u;MV_AT(counts,depth)=used;depth++;
 }
 if(leaf_count==0u) return 3u;
 uint array_type=mv_unary(CA 8u,element);if(array_type==0u) return 3u;
 uint erasers=0u;
 for(uint i=0u;i<container_count;i++) erasers+=d[MV_AT(containers,i)+7u];
 if(!mv_space(CA 2u+erasers,leaf_count+5u,1u,leaf_count+3u)) return 2u;
 uint array=mv_n(CA mv_fresh(CA MV_ARRAY,leaf_count,0u));d[array+16u]=array_type;
 for(uint i=0u;i<leaf_count;i++) mv_move(CA mv_other(CA d[MV_AT(leaves,i)+5u]),mv_aux(CA array,i));
 for(uint i=0u;i<container_count;i++) {
  uint value=MV_AT(containers,i);
  for(uint j=0u;j<d[value+7u];j++) {
   uint port=mv_aux(CA value,j),p=mv_p(CA port);
   if(d[p+5u]!=MV_NONE) {
    uint peer=mv_p(CA mv_other(CA port));
    uint owner=d[peer+4u]==MV_NONE?MV_NONE:mv_n(CA d[peer+4u]);
    if(!mv_contains(CA containers,container_count,owner)) {uint eraser=mv_node(CA 2u,port,0u);continue;}
    d[mv_w(CA d[p+5u])+2u]=0u;d[peer+5u]=MV_NONE;d[p+5u]=MV_NONE;
   }
   d[p+2u]=0u;
  }
  uint p=mv_p(CA d[value+5u]);
  if(d[p+5u]!=MV_NONE) {uint peer=mv_p(CA mv_other(CA d[value+5u]));d[peer+5u]=MV_NONE;d[mv_w(CA d[p+5u])+2u]=0u;}
  d[p+2u]=0u;d[value+2u]=0u;
 }
 mv_finish(CA n,array);d[H_PRACTICAL]++;return 1u;
}
