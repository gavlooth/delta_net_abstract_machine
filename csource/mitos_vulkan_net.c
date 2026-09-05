#include "mitos_vulkan_bridge.h"
#include "mitos_vulkan_layout.h"
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <limits.h>

typedef uint32_t uint;
#define uint(x) ((uint32_t)(x))
#define INOUT
#define uint64_t(x) ((uint64_t)(x))
#define int64_t(x) ((int64_t)(x))
#define CX uint32_t *d,
#define CA d,
#define MV_COUNT(index) (d[(index)]++)
#include "mitos_vulkan_rules.inc"
#undef MV_COUNT
#undef CX
#undef CA
#undef uint
#undef uint64_t
#undef int64_t
#include "mitos_vulkan_template_validation.inc"
#include "mitos_vulkan_type_validation.inc"

static int invalid(char *message, size_t capacity, const char *reason) {
 if (message && capacity) snprintf(message, capacity, "%s", reason);
 return MITOS_VULKAN_INVALID_ARGUMENT;
}
static bool little_endian(void) { const uint32_t one=1; return *(const unsigned char *)&one==1; }
static bool layout(const MitosVulkanNetLimits *l, uint32_t *d, size_t *count) {
 uint64_t size=MV_HEADER;
 const uint32_t caps[]={l->node_capacity,l->port_capacity,l->wire_capacity,l->link_capacity,l->root_capacity,l->queue_capacity,l->host_capacity,l->metadata_words};
 const uint32_t strides[]={MV_NODE_WORDS,MV_PORT_WORDS,MV_WIRE_WORDS,1,MV_ROOT_WORDS,MV_QUEUE_WORDS,MV_QUEUE_WORDS,1};
 const uint32_t offsets[]={H_NOFF,H_POFF,H_WOFF,H_LOFF,H_ROFF,H_QOFF,H_HOST_OFF,H_META_OFF};
 for(unsigned i=0;i<8;i++) {
  if(d) d[offsets[i]]=(uint32_t)size;
  size+=(uint64_t)caps[i]*strides[i];
  if(size>UINT32_MAX || size>SIZE_MAX/sizeof(uint32_t)) return false;
 }
 *count=(size_t)size; return true;
}
uint32_t *mitos_vulkan_net_create(const MitosVulkanNetLimits *l, size_t *count) {
 if(count) *count=0;
 if(!l || !count || !little_endian() || !layout(l,NULL,count)) return NULL;
 uint32_t *d=calloc(*count,sizeof(uint32_t)); if(!d) { *count=0;return NULL; }
 layout(l,d,count); d[H_MAGIC]=MV_MAGIC;d[H_VERSION]=MV_VERSION;d[H_WORDS]=(uint32_t)*count;
 d[H_NCAP]=l->node_capacity;d[H_PCAP]=l->port_capacity;d[H_WCAP]=l->wire_capacity;
 d[H_LCAP]=l->link_capacity;d[H_ROOT_CAP]=l->root_capacity;d[H_QCAP]=l->queue_capacity;d[H_HOST_CAP]=l->host_capacity;
 d[H_META_WORDS]=l->metadata_words;
 return d;
}
void mitos_vulkan_net_free(uint32_t *d) { free(d); }
int mitos_vulkan_net_validate(const uint32_t *input, size_t count, char *message, size_t capacity) {
 if(message && capacity) message[0]=0;
 if(!input || count<MV_HEADER || (!message&&capacity) || !little_endian()) return invalid(message,capacity,"invalid indexed graph buffer/endianness");
 /* Rule helpers only read in this function. */
 uint32_t *d=(uint32_t *)input;
 if(d[H_MAGIC]!=MV_MAGIC || d[H_VERSION]!=MV_VERSION || d[H_WORDS]!=count) return invalid(message,capacity,"indexed graph ABI/size mismatch");
 MitosVulkanNetLimits limits={d[H_NCAP],d[H_PCAP],d[H_WCAP],d[H_LCAP],d[H_ROOT_CAP],d[H_QCAP],d[H_HOST_CAP],d[H_META_WORDS]};
 uint32_t expected[MV_HEADER]={0};size_t expected_count;
 if(!layout(&limits,expected,&expected_count) || expected_count!=count) return invalid(message,capacity,"indexed graph capacity overflow");
 const uint32_t offsets[]={H_NOFF,H_POFF,H_WOFF,H_LOFF,H_ROFF,H_QOFF,H_HOST_OFF,H_META_OFF};
 for(unsigned i=0;i<8;i++) if(d[offsets[i]]!=expected[offsets[i]]) return invalid(message,capacity,"noncanonical/overlapping indexed graph offsets");
 if(d[H_NODES]>d[H_NCAP] || d[H_PORTS]>d[H_PCAP] || d[H_WIRES]>d[H_WCAP] || d[H_LINKS]>d[H_LCAP] || d[H_ROOTS]>d[H_ROOT_CAP]
  || d[H_QUEUED]>d[H_QCAP] || d[H_HOST_COUNT]>d[H_HOST_CAP] || d[H_INFLIGHT] || d[H_CLAIM]
  || d[H_ACTIVE_REWRITES] || d[H_FRONTIER_COUNT] || d[H_STATE]>MV_CANCELLED)
  return invalid(message,capacity,"nonquiescent or overflowing indexed graph");
 if(!d[H_ROOTS] || d[H_ROOT_INDEX]>=d[H_ROOTS]
  || (uint64_t)d[H_OP_COUNT]*MV_OP_WORDS+(uint64_t)d[H_SIG_COUNT]*MV_SIG_WORDS>d[H_META_WORDS])
  return invalid(message,capacity,"invalid root or immutable metadata bounds");
 if(d[d[H_ROFF]+d[H_ROOT_INDEX]*MV_ROOT_WORDS+1]!=0 || d[d[H_ROFF]+d[H_ROOT_INDEX]*MV_ROOT_WORDS+2]!=1)
  return invalid(message,capacity,"execution root must be a live result boundary");
 if(!type_extension_valid(d)) return invalid(message,capacity,"invalid indexed type graph or pattern metadata");
 uint32_t original_types=d[H_TYPE_EXT]?mv_tx(d,0):d[H_TYPE_COUNT];
 if(d[H_TYPE_COUNT]>65536 || d[H_TYPE_OFF]>d[H_META_WORDS]
  || (uint64_t)original_types*((original_types+31u)/32u)>d[H_META_WORDS]-d[H_TYPE_OFF]
  || d[H_TEMPLATE_OFF]>d[H_META_WORDS] || d[H_TEMPLATE_COUNT]>d[H_META_WORDS]-d[H_TEMPLATE_OFF])
  return invalid(message,capacity,"invalid type relation or template table bounds");
 if(d[H_UNARY_OFF]>d[H_META_WORDS] || d[H_UNARY_COUNT]>(d[H_META_WORDS]-d[H_UNARY_OFF])/3
  || d[H_TYPE_FLAGS]>d[H_META_WORDS] || d[H_TYPE_COUNT]>d[H_META_WORDS]-d[H_TYPE_FLAGS])
  return invalid(message,capacity,"invalid unary type or concrete-type metadata bounds");
 for(uint32_t i=0;i<d[H_OP_COUNT];i++) {
  uint32_t op=mv_op(d,i);
  if(d[op+1]>65536 || d[op+2]>1 || d[op+8]>d[H_META_WORDS]
   || d[op+9]>d[H_META_WORDS]-d[op+8] || (d[op]==2 && d[op+9]!=d[op+1]))
   return invalid(message,capacity,"invalid operation descriptor bounds");
  if(d[op+10]>d[H_META_WORDS] || d[op+11]>(d[H_META_WORDS]-d[op+10])/2)
   return invalid(message,capacity,"invalid generic candidate table bounds");
  uint32_t stride=d[op]==14?8:d[op]==15?1:4;
  if(d[op+12]>d[H_META_WORDS] || d[op+13]>(d[H_META_WORDS]-d[op+12])/stride
   || (d[op]==3 && d[op+1]!=d[op+13]+1))
   return invalid(message,capacity,"invalid operation clause/parameter metadata bounds");
  if(d[op]==14) {
   if(d[op+1]!=d[op+13]+3 || d[op+14]>1 || d[op+15]>=d[H_OP_COUNT])
    return invalid(message,capacity,"invalid handler metadata");
   for(uint32_t j=0;j<d[op+13];j++) {
    uint32_t clause=d[H_META_OFF]+d[op+12]+j*8;
    if(d[clause+4]>1 || d[clause+6]>d[H_META_WORDS]
     || d[clause+2]>d[H_META_WORDS]-d[clause+6])
     return invalid(message,capacity,"invalid handler clause parameter bounds");
   }
  }
  if(d[op]==15 && d[op+9]) {
   if(d[op+9]!=1 || d[op+10]>d[H_META_WORDS] || d[H_META_WORDS]-d[op+10]<3)
    return invalid(message,capacity,"invalid resolved Cell metadata bounds");
   uint32_t cell=d[H_META_OFF]+d[op+10];
   if(d[cell]>3 || !d[cell+1] || d[cell+1]>=d[H_TYPE_COUNT] || !d[cell+2] || d[cell+2]>=d[H_TYPE_COUNT])
    return invalid(message,capacity,"invalid resolved Cell operation types");
  }
  for(uint32_t j=0;j<d[op+11];j++) {
   uint32_t entry=d[H_META_OFF]+d[op+10]+j*2;
   if((d[entry]!=MV_NONE && d[entry]>=d[H_SIG_COUNT])
    || (d[entry+1]!=MV_NONE && d[entry+1]>=d[H_TEMPLATE_COUNT]))
    return invalid(message,capacity,"invalid generic candidate signature/template");
  }
 }
 for(uint32_t i=0;i<d[H_SIG_COUNT];i++) {
  uint32_t s=mv_sig(d,i);
  if(d[s]>1 || d[s+1]>1024 || d[s+2]>1024 || d[s+5]>d[H_META_WORDS]
   || d[s+1]>d[H_META_WORDS]-d[s+5] || d[s+6]>=d[H_OP_COUNT] || d[s+7]>1)
   return invalid(message,capacity,"invalid signature descriptor bounds");
 }
 for(uint32_t i=0;i<d[H_TEMPLATE_COUNT];i++)
  if(!template_valid(d,d[d[H_META_OFF]+d[H_TEMPLATE_OFF]+i]))
   return invalid(message,capacity,"invalid immutable graph template topology");
 unsigned char *owned=calloc(d[H_PORTS]?d[H_PORTS]:1,1);
 if(!owned) return MITOS_VULKAN_OUT_OF_MEMORY;
 uint32_t *references=calloc(d[H_NODES]?(size_t)d[H_NODES]*2:1,sizeof(uint32_t));
 if(!references) {free(owned);return MITOS_VULKAN_OUT_OF_MEMORY;}
 const char *error=NULL;
#define BAD(reason) do {error=reason;goto done;} while(0)
 for(uint32_t i=0;i<d[H_NODES];i++) {
  uint32_t n=mv_n(d,i);if(!d[n+2]) continue;
  if(d[n+2]!=1 || d[n+3] || !mv_u64(d,n) || !mv_kind(d[n+4]) || d[n+5]>=d[H_PORTS]
   || d[n+6]>d[H_LINKS] || d[n+7]>d[H_LINKS]-d[n+6] || d[n+10]>1 || d[n+11]>1 || d[n+14])
   BAD("invalid/unsupported indexed node");
  if((d[n+4]==1 && d[n+7]!=2) || (d[n+4]==2 && d[n+7]!=0)) BAD("invalid core node arity");
  if((d[n+4]==MV_OPERATION && (d[n+17]>=d[H_OP_COUNT]
    || d[mv_op(d,d[n+17])+1]>d[n+7]))
   || (d[n+4]==MV_FUNCTION && (d[n+17]>=d[H_SIG_COUNT] || !d[n+7]))
   || (d[n+4]==MV_DEMAND && d[n+7]!=1)
   || ((d[n+4]==MV_I64 || d[n+4]==MV_STRING || d[n+4]==MV_TYPE) && d[n+7])
   || (d[n+4]==MV_BRANCH && (d[n+7]!=1 || (int64_t)mv_u64(d,n+18)<=0)))
   BAD("invalid practical descriptor or arity");
  if((d[n+4]==MV_I64 || d[n+4]==MV_STRING || d[n+4]==MV_CONSTRUCTOR || d[n+4]==MV_TYPE || d[n+4]==MV_ARRAY)
   && (!d[n+16] || d[n+16]>=d[H_TYPE_COUNT])) BAD("invalid practical runtime TypeId");
  if(d[n+4]==MV_TYPE) {
   uint32_t t=mv_td(d,d[n+16]);
   if(d[n+19] || !d[n+18] || d[n+18]>=d[H_TYPE_COUNT] || d[t]!=2 || d[t+2]!=3 || d[t+5]!=1
    || d[d[H_META_OFF]+d[t+4]]!=d[n+18]) BAD("invalid reflected runtime type");
  }
  if(d[n+4]==MV_CURSOR && (d[n+7]!=2 || !mv_u64(d,n+18) || mv_u64(d,n+18)>65536))
   BAD("invalid iteration cursor");
  if(d[n+4]==MV_HANDLER && (d[n+17]>=d[H_OP_COUNT] || d[mv_op(d,d[n+17])]!=14
   || d[n+7]!=d[mv_op(d,d[n+17])+13]+4 || !mv_u64(d,n+22))) BAD("invalid handler scope");
  if(d[n+4]==MV_CELL && d[n+7]>1) BAD("invalid Cell graph arity");
  if(d[n+4]==MV_RESUMPTION || (d[n+4]==MV_CELL && !d[n+7])) {
   if((d[n+4]==MV_RESUMPTION && d[n+7]!=2) || d[n+29]>=d[H_NODES]) BAD("invalid authority alias");
   uint32_t owner=mv_n(d,d[n+29]),flags=d[owner+30];
   if(!mv_u64(d,owner) || d[owner+4]!=d[n+4] || d[owner+29]!=d[n+29]
    || (flags&~31u) || (flags&3u)>1 || ((flags&8u) && !(flags&1u))
    || !d[owner+28] || d[owner+28]>=d[H_TYPE_COUNT] || d[n+28]!=d[owner+28]
    || d[n+16]!=d[owner+16]) BAD("invalid shared graph authority");
   if((flags&16u) && (d[n+4]!=MV_CELL || flags!=16u || d[owner+22]!=MV_NONE
    || d[owner+23] || d[owner+24]!=MV_NONE || d[owner+28]!=d[owner+16]))
    BAD("invalid retained resource authority");
   if(d[n+4]==MV_RESUMPTION && (!mv_u64(d,owner+22) || mv_u64(d,n+22)!=mv_u64(d,owner+22)))
    BAD("invalid shared resumption identity");
   references[d[n+29]]++;
  }
  if(d[n+4]>2 && (d[H_RETURN]>=d[H_OP_COUNT] || d[H_ASSERT]>=d[H_OP_COUNT]
   || d[H_CONTINUATION]>=d[H_SIG_COUNT])) BAD("invalid continuation metadata");
  if(d[n+4]==MV_STRING && (d[n+24]>d[H_META_WORDS]
   || ((uint64_t)d[n+25]+3)/4>d[H_META_WORDS]-d[n+24])) BAD("invalid immutable String payload bounds");
  uint32_t p=mv_p(d,d[n+5]);
  if(!d[p+2] || d[p+4]!=i || d[p+6]!=0 || owned[d[n+5]]++) BAD("invalid principal ownership");
  for(uint32_t j=0;j<d[n+7];j++) {
   uint32_t id=mv_aux(d,n,j);if(id>=d[H_PORTS] || owned[id]++) BAD("duplicate/invalid auxiliary index");
   uint32_t a=mv_p(d,id);
   if(!d[a+2] || d[a+4]!=i || d[a+6]!=(d[n+4]==1?j+1:3)) BAD("invalid auxiliary ownership or identity");
   if(d[n+4]!=1 && (!d[a+12] || mv_u64(d,a+8)!=j || d[a+7]==d[p+7])) BAD("invalid auxiliary metadata/polarity");
   if(d[n+4]==1 && d[a+7]!=(j==0?1u-d[p+7]:d[p+7])) BAD("invalid named Fan auxiliary polarity");
  }
 }
 for(uint32_t i=0;i<d[H_ROOTS];i++) {
  uint32_t r=d[H_ROFF]+i*MV_ROOT_WORDS,id=d[r];
  if(d[r+2]>1 || d[r+1]>2 || (!d[r+2] && (d[r+1]!=2 || i==d[H_ROOT_INDEX]))) BAD("invalid root liveness");
  if(!d[r+2]) continue;
  if(id>=d[H_PORTS] || owned[id]++) BAD("invalid root port ownership");
  uint32_t p=mv_p(d,id);if(!d[p+2] || d[p+4]!=MV_NONE) BAD("invalid boundary port");
 }
 for(uint32_t i=0;i<d[H_PORTS];i++) {
  uint32_t p=mv_p(d,i);if(!d[p+2]) continue;
  if(d[p+2]!=1 || d[p+3] || !mv_u64(d,p) || owned[i]!=1 || d[p+7]>1 || d[p+6]>3 || d[p+12]>1 || d[p+5]>=d[H_WIRES]) BAD("invalid/unowned/disconnected indexed port");
  uint32_t w=mv_w(d,d[p+5]);if(!d[w+2] || (d[w+4]!=i&&d[w+5]!=i)) BAD("invalid port/wire backreference");
 }
 for(uint32_t i=0;i<d[H_WIRES];i++) {
  uint32_t w=mv_w(d,i);if(!d[w+2]) continue;
  if(d[w+2]!=1 || d[w+3] || !mv_u64(d,w) || d[w+4]>=d[H_PORTS] || d[w+5]>=d[H_PORTS] || d[w+4]==d[w+5]) BAD("invalid indexed wire");
  uint32_t a=mv_p(d,d[w+4]),b=mv_p(d,d[w+5]);
  if(!d[a+2] || !d[b+2] || d[a+5]!=i || d[b+5]!=i || d[a+7]==d[b+7]) BAD("invalid wire polarity/connectivity");
 }
 for(uint32_t i=0;i<d[H_NODES];i++) {
  if(!references[i]) continue;uint32_t owner=mv_n(d,i);
  if(references[i]!=d[owner+25] || references[i]>65536) BAD("authority alias count mismatch");
  if(d[owner+4]!=MV_CELL) continue;
  if(d[owner+30]&16u) continue;
  if((d[owner+30]&3u)!=0) {
   if(d[owner+22]!=MV_NONE || d[owner+24]!=MV_NONE) BAD("frozen Cell retains mutable content");
   continue;
  }
  if(d[owner+22]>=d[H_NODES] || d[owner+23] || d[owner+24]>=d[H_ROOTS]) BAD("invalid Cell ownership indices");
  uint32_t holder=mv_n(d,d[owner+22]),root=d[H_ROFF]+d[owner+24]*MV_ROOT_WORDS;
  if(!d[holder+2] || d[holder+4]!=MV_CELL || d[holder+7]!=1 || d[holder+16]!=d[owner+16]
   || d[root+1]!=2 || d[root+2]!=1 || mv_other(d,d[root])!=d[holder+5]
   || references[d[H_NODES]+d[owner+22]]++) BAD("invalid or aliased Cell content root");
 }
 for(uint32_t i=0;i<d[H_NODES];i++) {
  uint32_t n=mv_n(d,i);
  if(d[n+2] && d[n+4]==MV_CELL && d[n+7]==1 && references[d[H_NODES]+i]!=1) BAD("unowned Cell content holder");
 }
 for(uint32_t i=0;i<d[H_QUEUED];i++) {
  uint32_t q=d[H_QOFF]+i*MV_QUEUE_WORDS;
  if(d[q]>=d[H_WIRES] || d[q+3]<MV_QUEUE_QUEUED || d[q+3]>MV_QUEUE_FAILED) BAD("invalid queued work");
  uint32_t w=mv_w(d,d[q]);if(d[q+1]!=d[w] || d[q+2]!=d[w+1]) BAD("stale queued generation");
 }
 for(uint32_t i=0;i<d[H_HOST_COUNT];i++) {
  uint32_t h=d[H_HOST_OFF]+i*MV_QUEUE_WORDS;
  if(d[h]>=d[H_NODES]) BAD("invalid host boundary node");
  uint32_t n=mv_n(d,d[h]);
  if(!d[n+2] || d[h+1]!=d[n] || d[h+2]!=d[n+1]) BAD("stale host boundary generation");
  if(d[h+3]!=MV_ERROR_UNSUPPORTED && d[h+3]!=MV_HOST_PENDING_PURE && d[h+3]!=MV_HOST_PENDING_ORDERED)
   BAD("invalid host boundary reason");
  if(d[h+3]==MV_HOST_PENDING_PURE || d[h+3]==MV_HOST_PENDING_ORDERED) {
   if(d[H_HOST_COUNT]>64 || d[n+4]!=MV_OPERATION || d[mv_op(d,d[n+17])]!=15)
    BAD("invalid pending native operation manifest");
   for(uint32_t j=0;j<i;j++) if(d[d[H_HOST_OFF]+j*MV_QUEUE_WORDS]==d[h])
    BAD("duplicate pending native operation");
  }
 }
 done: free(references);free(owned);
#undef BAD
 return error?invalid(message,capacity,error):MITOS_VULKAN_SUCCESS;
}
int mitos_vulkan_net_reference(uint32_t *d,size_t count,uint32_t steps,char *message,size_t capacity) {
 int status=mitos_vulkan_net_validate(d,count,message,capacity);if(status) return status;
 if(steps>UINT32_MAX-d[H_STEPS] || d[H_DISPATCHES]==UINT32_MAX) return invalid(message,capacity,"reference counter overflow");
 uint32_t *copy=malloc(count*sizeof(uint32_t));if(!copy) return MITOS_VULKAN_OUT_OF_MEMORY;
 memcpy(copy,d,count*sizeof(uint32_t));mv_batch(copy,steps);
 status=mitos_vulkan_net_validate(copy,count,message,capacity);
 if(!status) memcpy(d,copy,count*sizeof(uint32_t));free(copy);return status;
}
