static bool type_pattern_valid(uint32_t *d,uint32_t root,uint32_t variables) {
 uint32_t pending[512],depths[512],used=1,visited=0,begin=mv_tx(d,8),end=mv_tx(d,9);
 pending[0]=root;depths[0]=0;
 while(used) {
  --used;uint32_t offset=pending[used],depth=depths[used];
  if(++visited>65536 || depth>=256 || offset<begin || offset>end || end-offset<3) return false;
  uint32_t p=d[H_META_OFF]+offset,kind=d[p],count=d[p+2],value=d[p+1];
  if(kind>3 || count>256 || count>end-offset-3 || (kind!=3 && count)) return false;
  if(kind==2 && value>=variables) return false;
  if(kind==1 || kind==3) {
   if(!value || value>=mv_tx(d,0)) return false;
   uint32_t t=mv_td(d,value);
   if(kind==3 && (d[t]>=2 || d[t+3]!=count)) return false;
  }
  if(count>512-used) return false;
  for(uint32_t i=0;i<count;i++) {
   uint32_t child=d[p+3+i];if(child<offset+3+count) return false;
   pending[used]=child;depths[used++]=depth+1;
  }
 }
 return true;
}
static bool type_extension_valid(uint32_t *d) {
 if(!d[H_TYPE_EXT]) return d[H_TYPE_COUNT]==0 && d[H_SIG_COUNT]==0;
 uint32_t ext=d[H_TYPE_EXT],words=d[H_META_WORDS];
 if(ext>words || words-ext<10) return false;
 uint32_t original=mv_tx(d,0),capacity=mv_tx(d,1),used=mv_tx(d,4),args=mv_tx(d,5);
 if(original<12 || original>d[H_TYPE_COUNT] || d[H_TYPE_COUNT]>capacity || capacity>65536
  || used>args || (uint64_t)d[H_TYPE_OFF]+(uint64_t)original*((original+31)/32)!=ext
  || (uint64_t)d[H_TYPE_FLAGS]+capacity!=d[H_TYPE_OFF]
  || (uint64_t)ext+10!=mv_tx(d,2)
  || (uint64_t)mv_tx(d,2)+(uint64_t)capacity*8!=mv_tx(d,3)
  || (uint64_t)mv_tx(d,3)+args!=mv_tx(d,6)
  || (uint64_t)mv_tx(d,6)+(uint64_t)d[H_SIG_COUNT]*4!=mv_tx(d,7)
  || (uint64_t)mv_tx(d,7)+(uint64_t)d[H_OP_COUNT]*4!=mv_tx(d,8)
  || mv_tx(d,8)>mv_tx(d,9) || mv_tx(d,9)>words) return false;
 for(uint32_t id=1;id<d[H_TYPE_COUNT];id++) {
  uint32_t t=mv_td(d,id),kind=d[t],parent=d[t+1],constructor=d[t+2],offset=d[t+4],count=d[t+5];
  if(kind>3 || parent>=original || constructor>=original || d[t+3]>256 || count>256 || d[t+6] || d[t+7]
   || offset<mv_tx(d,3) || offset-mv_tx(d,3)>used || count>used-(offset-mv_tx(d,3))) return false;
  if(kind==2) {
   if(!constructor || d[mv_td(d,constructor)]>=2 || d[mv_td(d,constructor)+3]!=count || d[t+3]
    || parent!=d[mv_td(d,constructor)+1]) return false;
  } else if(count || (id>=original) || (kind<2 && constructor)) return false;
  for(uint32_t j=0;j<count;j++) {
   uint32_t argument=d[d[H_META_OFF]+offset+j];
   if(!argument || argument>=d[H_TYPE_COUNT] || (id>=original && argument>=id)) return false;
  }
  uint32_t head=id;
  for(uint32_t depth=0;;depth++) {
   if(depth>=original) return false;
   uint32_t next=d[mv_td(d,head)+1];if(!next) break;
   if(d[mv_td(d,next)]>=2) return false;head=next;
  }
  if(id>=original) {
   if(d[d[H_META_OFF]+d[H_TYPE_FLAGS]+id]!=1) return false;
   for(uint32_t earlier=1;earlier<id;earlier++) {
    uint32_t e=mv_td(d,earlier);if(d[e]!=2 || d[e+2]!=constructor || d[e+5]!=count) continue;
    bool equal=true;for(uint32_t j=0;j<count;j++)
     if(d[d[H_META_OFF]+d[e+4]+j]!=d[d[H_META_OFF]+offset+j]) {equal=false;break;}
    if(equal) return false;
   }
  }
 }
 for(uint32_t id=1;id<original;id++) {
  uint32_t path[256],positions[256],depth=1,visited=0;path[0]=id;positions[0]=0;
  while(depth) {
   uint32_t at=depth-1,t=mv_td(d,path[at]);
   if(++visited>65536) return false;
   if(positions[at]==d[t+5]) {depth--;continue;}
   uint32_t child=d[d[H_META_OFF]+d[t+4]+positions[at]++];
   for(uint32_t j=0;j<depth;j++) if(path[j]==child) return false;
   if(depth==256) return false;path[depth]=child;positions[depth++]=0;
  }
 }
 for(uint32_t i=0;i<d[H_SIG_COUNT];i++) {
  uint32_t s=mv_sig(d,i),x=mv_sx(d,s),variables=d[x+3],list=d[x+1];
  if(variables>256 || d[s+3]>variables || d[x+2]!=variables-d[s+3] || d[s+2]+d[x+2]>1024
   || list<mv_tx(d,8) || list>mv_tx(d,9) || d[s+1]>mv_tx(d,9)-list
   || !type_pattern_valid(d,d[x],variables)) return false;
  for(uint32_t j=0;j<d[s+1];j++) if(!type_pattern_valid(d,d[d[H_META_OFF]+list+j],variables)) return false;
 }
 for(uint32_t i=0;i<d[H_OP_COUNT];i++) {
  uint32_t op=mv_op(d,i),x=d[H_META_OFF]+mv_tx(d,7)+i*4;
  if(d[op]!=2) {if(d[x] || d[x+1] || d[x+2] || d[x+3]) return false;continue;}
  uint32_t variables=d[x],constructor=d[x+1],list=d[x+2];
  if(variables>256 || !constructor || constructor>=original || d[mv_td(d,constructor)]>=2
   || d[mv_td(d,constructor)+3]!=variables || d[x+3] || list<mv_tx(d,8)
   || list>mv_tx(d,9) || d[op+1]>mv_tx(d,9)-list) return false;
  for(uint32_t j=0;j<d[op+1];j++) if(!type_pattern_valid(d,d[d[H_META_OFF]+list+j],variables)) return false;
 }
 return true;
}
