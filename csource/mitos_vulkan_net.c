#include "mitos_vulkan_bridge.h"
#include "mitos_vulkan_layout.h"
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <limits.h>

typedef uint32_t uint;
#define uint(x) ((uint32_t)(x))
#define uint64_t(x) ((uint64_t)(x))
#define int64_t(x) ((int64_t)(x))
#define CX uint32_t *d,
#define CA d,
#include "mitos_vulkan_rules.inc"
#undef CX
#undef CA
#undef uint
#undef uint64_t
#undef int64_t

static int invalid(char *message, size_t capacity, const char *reason) {
 if (message && capacity) snprintf(message, capacity, "%s", reason);
 return MITOS_VULKAN_INVALID_ARGUMENT;
}
static bool little_endian(void) { const uint32_t one=1; return *(const unsigned char *)&one==1; }
static bool layout(const MitosVulkanNetLimits *l, uint32_t *d, size_t *count) {
 uint64_t size=MV_HEADER;
 const uint32_t caps[]={l->node_capacity,l->port_capacity,l->wire_capacity,l->link_capacity,l->root_count,l->queue_capacity,l->host_capacity,l->metadata_words};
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
 d[H_LCAP]=l->link_capacity;d[H_ROOTS]=l->root_count;d[H_QCAP]=l->queue_capacity;d[H_HOST_CAP]=l->host_capacity;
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
 MitosVulkanNetLimits limits={d[H_NCAP],d[H_PCAP],d[H_WCAP],d[H_LCAP],d[H_ROOTS],d[H_QCAP],d[H_HOST_CAP],d[H_META_WORDS]};
 uint32_t expected[MV_HEADER]={0};size_t expected_count;
 if(!layout(&limits,expected,&expected_count) || expected_count!=count) return invalid(message,capacity,"indexed graph capacity overflow");
 const uint32_t offsets[]={H_NOFF,H_POFF,H_WOFF,H_LOFF,H_ROFF,H_QOFF,H_HOST_OFF,H_META_OFF};
 for(unsigned i=0;i<8;i++) if(d[offsets[i]]!=expected[offsets[i]]) return invalid(message,capacity,"noncanonical/overlapping indexed graph offsets");
 if(d[H_NODES]>d[H_NCAP] || d[H_PORTS]>d[H_PCAP] || d[H_WIRES]>d[H_WCAP] || d[H_LINKS]>d[H_LCAP]
  || d[H_QUEUED]>d[H_QCAP] || d[H_HOST_COUNT]>d[H_HOST_CAP] || d[H_INFLIGHT] || d[H_CLAIM] || d[H_STATE]>MV_CANCELLED)
  return invalid(message,capacity,"nonquiescent or overflowing indexed graph");
 if(!d[H_ROOTS] || d[H_ROOT_INDEX]>=d[H_ROOTS]
  || (uint64_t)d[H_OP_COUNT]*MV_OP_WORDS+(uint64_t)d[H_SIG_COUNT]*MV_SIG_WORDS>d[H_META_WORDS])
  return invalid(message,capacity,"invalid root or immutable metadata bounds");
 for(uint32_t i=0;i<d[H_OP_COUNT];i++) {
  uint32_t op=mv_op(d,i);
  if(d[op+1]>65536 || d[op+2]>1 || d[op+8]>d[H_META_WORDS]
   || d[op+9]>d[H_META_WORDS]-d[op+8] || (d[op]==2 && d[op+9]!=d[op+1]))
   return invalid(message,capacity,"invalid operation descriptor bounds");
 }
 for(uint32_t i=0;i<d[H_SIG_COUNT];i++) {
  uint32_t s=mv_sig(d,i);
  if(d[s]>1 || d[s+1]>1024 || d[s+2]>1024 || d[s+5]>d[H_META_WORDS]
   || d[s+1]>d[H_META_WORDS]-d[s+5] || d[s+6]>=d[H_OP_COUNT] || d[s+7]>1)
   return invalid(message,capacity,"invalid signature descriptor bounds");
 }
 unsigned char *owned=calloc(d[H_PORTS]?d[H_PORTS]:1,1);
 if(!owned) return MITOS_VULKAN_OUT_OF_MEMORY;
 const char *error=NULL;
#define BAD(reason) do {error=reason;goto done;} while(0)
 for(uint32_t i=0;i<d[H_NODES];i++) {
  uint32_t n=mv_n(d,i);if(!d[n+2]) continue;
  if(d[n+2]!=1 || d[n+3] || !mv_u64(d,n) || !mv_kind(d[n+4]) || d[n+5]>=d[H_PORTS]
   || d[n+6]>d[H_LINKS] || d[n+7]>d[H_LINKS]-d[n+6] || d[n+10]>1 || d[n+11]>1 || d[n+14]>1)
   BAD("invalid/unsupported indexed node");
  if((d[n+4]==1 && d[n+7]!=2) || (d[n+4]==2 && d[n+7]!=0)) BAD("invalid core node arity");
  if((d[n+4]==MV_OPERATION && (d[n+17]>=d[H_OP_COUNT]
    || d[mv_op(d,d[n+17])+1]>d[n+7]))
   || (d[n+4]==MV_FUNCTION && (d[n+17]>=d[H_SIG_COUNT] || !d[n+7]))
   || (d[n+4]==MV_DEMAND && d[n+7]!=1)
   || ((d[n+4]==MV_I64 || d[n+4]==MV_TYPE) && d[n+7]))
   BAD("invalid practical descriptor or arity");
  if(d[n+4]>2 && (d[H_RETURN]>=d[H_OP_COUNT] || d[H_ASSERT]>=d[H_OP_COUNT]
   || d[H_CONTINUATION]>=d[H_SIG_COUNT])) BAD("invalid continuation metadata");
  uint32_t p=mv_p(d,d[n+5]);
  if(!d[p+2] || d[p+4]!=i || d[p+6]!=0 || owned[d[n+5]]++) BAD("invalid principal ownership");
  for(uint32_t j=0;j<d[n+7];j++) {
   uint32_t id=mv_aux(d,n,j);if(id>=d[H_PORTS] || owned[id]++) BAD("duplicate/invalid auxiliary index");
   uint32_t a=mv_p(d,id);
   if(!d[a+2] || d[a+4]!=i || d[a+6]!=(d[n+4]==1?j+1:3)) BAD("invalid auxiliary ownership or identity");
   if(d[n+4]!=1 && (!d[a+12] || mv_u64(d,a+8)!=j || d[a+7]==d[p+7])) BAD("invalid auxiliary metadata/polarity");
  }
 }
 for(uint32_t i=0;i<d[H_ROOTS];i++) {
  uint32_t r=d[H_ROFF]+i*MV_ROOT_WORDS,id=d[r];
  if(id>=d[H_PORTS] || owned[id]++ || d[r+1]>1) BAD("invalid or resource-owned root");
  uint32_t p=mv_p(d,id); if(!d[p+2] || d[p+4]!=MV_NONE) BAD("invalid boundary port");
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
 }
 done: free(owned);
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
