static bool template_valid(uint32_t *d,uint32_t offset) {
 if(offset==MV_NONE) return true;
 if(offset>d[H_META_WORDS] || d[H_META_WORDS]-offset<MV_HEADER) return false;
 uint32_t t=d[H_META_OFF]+offset,size=d[t+H_WORDS];
 if(size<MV_HEADER+4 || size>d[H_META_WORDS]-offset || d[t+H_ROOTS]!=1 || d[t+H_ROOT_INDEX]!=0) return false;
 uint64_t end=MV_HEADER;
 if(d[t+H_NOFF]!=end) return false;end+=(uint64_t)d[t+H_NODES]*MV_NODE_WORDS;
 if(d[t+H_POFF]!=end) return false;end+=(uint64_t)d[t+H_PORTS]*MV_PORT_WORDS;
 if(d[t+H_WOFF]!=end) return false;end+=(uint64_t)d[t+H_WIRES]*MV_WIRE_WORDS;
 if(d[t+H_LOFF]!=end) return false;end+=d[t+H_LINKS];
 if(d[t+H_ROFF]!=end || end+4!=size) return false;
 uint32_t ports=d[t+H_PORTS],nodes=d[t+H_NODES],wires=d[t+H_WIRES];
 unsigned char *owned=calloc(ports?ports:1,1);if(!owned) return false;
 bool ok=false;
#define TFAIL() goto finished
 for(uint32_t i=0;i<nodes;i++) {
  uint32_t n=t+d[t+H_NOFF]+i*MV_NODE_WORDS;if(!d[n+2]) continue;
  if(d[n+2]!=1 || d[n+3] || d[n+14] || d[n+10]>1 || d[n+11]>1 || !mv_kind(d[n+4]) || !mv_u64(d,n) || d[n+5]>=ports || d[n+6]>d[t+H_LINKS] || d[n+7]>d[t+H_LINKS]-d[n+6]) TFAIL();
  if((d[n+4]==1&&d[n+7]!=2) || (d[n+4]==2&&d[n+7]) || (d[n+4]==MV_DEMAND&&d[n+7]!=1)) TFAIL();
  if(d[n+4]==MV_OPERATION && (d[n+17]>=d[H_OP_COUNT] || d[mv_op(d,d[n+17])+1]>d[n+7])) TFAIL();
  if(d[n+4]==MV_FUNCTION && (d[n+17]>=d[H_SIG_COUNT] || !d[n+7])) TFAIL();
  if((d[n+4]==MV_I64 || d[n+4]==MV_STRING || d[n+4]==MV_TYPE) && d[n+7]) TFAIL();
  if(d[n+4]==MV_BRANCH && (d[n+7]!=1 || (int64_t)mv_u64(d,n+18)<=0)) TFAIL();
  if(d[n+4]==MV_CURSOR && (d[n+7]!=2 || !mv_u64(d,n+18) || mv_u64(d,n+18)>65536)) TFAIL();
  if(d[n+4]==MV_RESUMPTION || d[n+4]==MV_CELL) TFAIL(); /* Immutable templates cannot mint live authority. */
  if(d[n+4]==MV_STRING && (d[n+24]>d[H_META_WORDS] || ((uint64_t)d[n+25]+3)/4>d[H_META_WORDS]-d[n+24])) TFAIL();
  for(uint32_t j=0;j<=d[n+7];j++) {
   uint32_t id=j?d[t+d[t+H_LOFF]+d[n+6]+j-1]:d[n+5];if(id>=ports || owned[id]++) TFAIL();
   uint32_t p=t+d[t+H_POFF]+id*MV_PORT_WORDS;
   if(!d[p+2] || d[p+4]!=i || d[p+6]!=(j?(d[n+4]==1?j:3):0)) TFAIL();
   if(j && d[n+4]!=1 && (!d[p+12] || mv_u64(d,p+8)!=j-1)) TFAIL();
   uint32_t principal=t+d[t+H_POFF]+d[n+5]*MV_PORT_WORDS;
   if(j && d[p+7]!=(d[n+4]==1&&j==2?d[principal+7]:1u-d[principal+7])) TFAIL();
  }
 }
 uint32_t root=d[t+d[t+H_ROFF]];if(root>=ports || owned[root]++) TFAIL();
 if(d[t+d[t+H_ROFF]+1]!=0 || d[t+d[t+H_POFF]+root*MV_PORT_WORDS+4]!=MV_NONE) TFAIL();
 for(uint32_t i=0;i<ports;i++) {
  uint32_t p=t+d[t+H_POFF]+i*MV_PORT_WORDS;if(!d[p+2]) continue;
  if(d[p+2]!=1 || d[p+3] || !mv_u64(d,p) || owned[i]!=1 || d[p+5]>=wires || d[p+7]>1) TFAIL();
  uint32_t w=t+d[t+H_WOFF]+d[p+5]*MV_WIRE_WORDS;
  if(!d[w+2] || (d[w+4]!=i&&d[w+5]!=i)) TFAIL();
 }
 for(uint32_t i=0;i<wires;i++) {
  uint32_t w=t+d[t+H_WOFF]+i*MV_WIRE_WORDS;if(!d[w+2]) continue;
  if(d[w+2]!=1 || d[w+3] || !mv_u64(d,w) || d[w+4]>=ports || d[w+5]>=ports || d[w+4]==d[w+5]) TFAIL();
  uint32_t a=t+d[t+H_POFF]+d[w+4]*MV_PORT_WORDS,b=t+d[t+H_POFF]+d[w+5]*MV_PORT_WORDS;
  if(!d[a+2] || !d[b+2] || d[a+5]!=i || d[b+5]!=i || d[a+7]==d[b+7]) TFAIL();
 }
 ok=true;
 finished: free(owned);return ok;
#undef TFAIL
}
