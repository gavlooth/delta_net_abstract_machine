uint mv_cells(CX uint n,uint op) {
 uint metadata=d[H_META_OFF]+d[op+10u],ordinal=d[metadata],element=d[metadata+1u],cell_type=d[metadata+2u],arity=d[op+1u];
 if(ordinal>3u || arity!=(ordinal==2u?2u:1u)) return 3u;
 uint owner=MV_NONE,holder=MV_NONE;
 if(ordinal!=0u) {
  uint cell=mv_unwrap(CA mv_value_at(CA mv_aux(CA n,0u)));
  if(cell==MV_NONE || d[cell+4u]!=MV_CELL || d[cell+7u]!=0u || d[cell+16u]!=cell_type) return 3u;
  owner=mv_n(CA d[cell+29u]);if((d[owner+30u]&19u)!=0u || d[owner+28u]!=element || d[owner+22u]==MV_NONE) return 3u;
  holder=mv_n(CA d[owner+22u]);
 }
 if(ordinal==0u || ordinal==2u) {
  uint port=mv_aux(CA n,ordinal==2u?1u:0u),value=mv_value_at(CA port);
  if(!mv_ready(CA value)) {d[H_ERROR_NODE]=port;return 0u;}
  uint affine=mv_affine(CA port);if(affine!=0u) return affine==2u?2u:3u;
  uint bare=mv_unwrap(CA value);if(bare==MV_NONE || d[bare+4u]==MV_RESUMPTION || d[bare+4u]==MV_HANDLER) return 3u;
 }
 if(ordinal==0u && d[H_ROOTS]==d[H_ROOT_CAP]) return 2u;
 uint64_t ordered=mv_u64(CA H_ORDERED_COMMITS);if(ordered==~uint64_t(0)) return 3u;
 if(!mv_effect_space(CA arity+4u)) return 2u;
 uint call=mv_n(CA mv_fresh(CA MV_OPERATION,3u,0u));d[call+17u]=d[H_RETURN];mv_site(CA call,n,op);
 if(ordinal==0u) {
  uint holder_id=mv_fresh(CA MV_CELL,1u,0u),cell_id=mv_fresh(CA MV_CELL,0u,0u);holder=mv_n(CA holder_id);owner=mv_n(CA cell_id);
  d[holder+16u]=cell_type;d[owner+16u]=cell_type;d[owner+22u]=holder_id;d[owner+28u]=element;d[owner+29u]=cell_id;d[owner+25u]=1u;
  uint root_index=d[H_ROOTS]++,root=d[H_ROFF]+root_index*MV_ROOT_WORDS,port=mv_port(CA MV_NONE,0u,1u,MV_NONE);
  d[root]=port;d[root+1u]=2u;d[root+2u]=1u;d[root+3u]=0u;d[owner+24u]=root_index;
  mv_connect(CA port,d[holder+5u]);mv_move(CA mv_aux(CA n,0u),mv_aux(CA holder,0u));mv_connect(CA d[owner+5u],mv_aux(CA call,1u));
 } else {
  uint content=mv_aux(CA holder,0u);
  if(ordinal==1u) mv_borrow(CA content,mv_aux(CA call,1u));
  else if(ordinal==2u) {
   uint unit=mv_n(CA mv_fresh(CA MV_I64,0u,0u));d[unit+16u]=6u;
   mv_erase(CA content);mv_move(CA mv_aux(CA n,1u),content);mv_connect(CA d[unit+5u],mv_aux(CA call,1u));
  } else mv_move(CA content,mv_aux(CA call,1u));
  mv_erase(CA mv_aux(CA n,0u));
 }
 mv_move(CA mv_aux(CA n,arity),mv_aux(CA call,0u));mv_move(CA mv_aux(CA n,arity+1u),mv_aux(CA call,2u));mv_move(CA d[n+5u],d[call+5u]);
 if(ordinal==3u) {d[owner+30u]=(d[owner+30u]&~3u)|1u;mv_cell_release(CA owner);}
 mv_set64(CA H_ORDERED_COMMITS,ordered+uint64_t(1));mv_drop(CA n);d[H_PRACTICAL]++;return 1u;
}
