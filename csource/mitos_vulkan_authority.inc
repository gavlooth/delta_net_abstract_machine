void mv_cell_release(CX uint owner) {
 if((d[owner+30u]&16u)!=0u) return; /* Native lease release is host-commit-only. */
 uint id=d[owner+22u];if(id==MV_NONE) return;
 uint holder=mv_n(CA id),principal=d[holder+5u],content=mv_aux(CA holder,0u);
 uint root=d[H_ROFF]+d[owner+24u]*MV_ROOT_WORDS,boundary=d[root],wire=d[mv_p(CA principal)+5u];
 d[mv_w(CA wire)+2u]=0u;d[mv_p(CA principal)+2u]=0u;d[mv_p(CA principal)+5u]=MV_NONE;
 d[mv_p(CA boundary)+2u]=0u;d[mv_p(CA boundary)+5u]=MV_NONE;d[root+2u]=0u;
 if(d[mv_p(CA content)+5u]==MV_NONE) {d[mv_p(CA content)+2u]=0u;d[holder+2u]=0u;}
 else {
  d[holder+4u]=2u;d[holder+5u]=content;d[holder+7u]=0u;d[mv_p(CA content)+6u]=0u;d[mv_p(CA content)+12u]=0u;
#ifdef MV_DEVICE_SCHEDULE
  mv_note_eraser(holder);
#endif
 }
 d[owner+22u]=MV_NONE;d[owner+23u]=0u;d[owner+24u]=MV_NONE;
}
bool mv_authority_shareable(CX uint source,uint copies) {
 uint kind=d[source+4u];if(kind!=MV_CELL && kind!=MV_RESUMPTION) return true;
 if(kind==MV_CELL && d[source+7u]!=0u) return false;
 uint owner=mv_n(CA d[source+29u]),aliases=d[owner+25u];
 return (d[owner+30u]&3u)!=2u && aliases!=0u && aliases<=65536u && copies<=65536u-aliases+1u;
}
void mv_authority_shared(CX uint source,uint copies) {
 uint kind=d[source+4u];if(kind!=MV_CELL && kind!=MV_RESUMPTION) return;
 uint owner=mv_n(CA d[source+29u]);d[owner+25u]+=copies-1u;
 if(d[owner+25u]==0u) {d[owner+30u]=(d[owner+30u]&~3u)|2u;if(kind==MV_CELL) mv_cell_release(CA owner);}
}
