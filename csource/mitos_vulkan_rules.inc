/* Compiled as C for the indexed reference and GLSL for device execution.
 * CX/CA pass the word buffer in C; GLSL uses its descriptor-backed array. */
/* Layout offsets are immutable throughout a validated device lease. Counts
 * and type-table contents remain live; only these seven addresses are cached. */
#ifdef MV_DEVICE_SCHEDULE
#define MV_NOFF mv_layout_noff
#define MV_POFF mv_layout_poff
#define MV_WOFF mv_layout_woff
#define MV_LOFF mv_layout_loff
#define MV_META_OFF mv_layout_meta_off
#define MV_ROFF mv_layout_roff
#define MV_QOFF mv_layout_qoff
#else
#define MV_NOFF d[H_NOFF]
#define MV_POFF d[H_POFF]
#define MV_WOFF d[H_WOFF]
#define MV_LOFF d[H_LOFF]
#define MV_META_OFF d[H_META_OFF]
#define MV_ROFF d[H_ROFF]
#define MV_QOFF d[H_QOFF]
#endif
uint mv_n(CX uint i) { return MV_NOFF + i * MV_NODE_WORDS; }
uint mv_p(CX uint i) { return MV_POFF + i * MV_PORT_WORDS; }
uint mv_w(CX uint i) { return MV_WOFF + i * MV_WIRE_WORDS; }
uint mv_aux(CX uint n, uint i) { return d[MV_LOFF + d[n+6u] + i]; }
uint64_t mv_u64(CX uint p) { return uint64_t(d[p]) | (uint64_t(d[p+1u]) << 32); }
void mv_set64(CX uint p, uint64_t v) { d[p] = uint(v); d[p+1u] = uint(v >> 32); }
uint mv_other(CX uint p) {
 uint w = mv_w(CA d[mv_p(CA p)+5u]);
 return d[w+4u] == p ? d[w+5u] : d[w+4u];
}
void mv_splice(CX uint a, uint b) {
 uint pa = mv_p(CA a), pb = mv_p(CA b);
 uint wa = mv_w(CA d[pa+5u]), wb = mv_w(CA d[pb+5u]);
 if (wa == wb) { d[wa+2u]=0u; }
 else {
  uint ea = mv_other(CA a), eb = mv_other(CA b);
  d[wa+4u] = ea; d[wa+5u] = eb;
  d[mv_p(CA ea)+5u] = d[pa+5u];
  d[mv_p(CA eb)+5u] = d[pa+5u];
  d[wb+2u] = 0u;
 }
 d[pa+5u]=MV_NONE; d[pb+5u]=MV_NONE;
}
bool mv_space(CX uint ns, uint ps, uint ws, uint ls) {
 return ns <= d[H_NCAP]-d[H_NODES] && ps <= d[H_PCAP]-d[H_PORTS]
  && ws <= d[H_WCAP]-d[H_WIRES] && ls <= d[H_LCAP]-d[H_LINKS];
}
uint mv_node(CX uint kind, uint principal, uint count) {
 uint id=d[H_NODES]++, n=mv_n(CA id);
 for(uint i=0u;i<MV_NODE_WORDS;i++) d[n+i]=0u;
 d[n]=1u; d[n+2u]=1u; d[n+4u]=kind; d[n+5u]=principal;
 d[n+6u]=d[H_LINKS]; d[n+7u]=count; d[H_LINKS]+=count;
 uint p=mv_p(CA principal); d[p+4u]=id; d[p+6u]=0u; d[p+12u]=0u;
 return id;
}
uint mv_port(CX uint owner, uint slot, uint polarity, uint model) {
 uint id=d[H_PORTS]++, p=mv_p(CA id);
 for(uint i=0u;i<MV_PORT_WORDS;i++) d[p+i]=0u;
 if(model!=MV_NONE) {for(uint i=8u;i<13u;i++) d[p+i]=d[mv_p(CA model)+i];d[p+12u]=1u;}
 d[p]=1u; d[p+2u]=1u; d[p+4u]=owner; d[p+5u]=MV_NONE;
 d[p+6u]=slot; d[p+7u]=polarity;
 return id;
}
void mv_connect(CX uint a, uint b) {
 uint id=d[H_WIRES]++, w=mv_w(CA id);
 for(uint i=0u;i<MV_WIRE_WORDS;i++) d[w+i]=0u;
 d[w]=1u; d[w+2u]=1u; d[w+4u]=a; d[w+5u]=b;
 d[mv_p(CA a)+5u]=id; d[mv_p(CA b)+5u]=id;
}
void mv_link(CX uint n, uint i, uint port) { d[MV_LOFF+d[n+6u]+i]=port; }
void mv_rep_metadata(CX uint dst, uint src, uint64_t level, bool observable) {
 mv_set64(CA dst+8u,level); d[dst+10u]=d[src+10u];
 d[dst+11u]=observable?1u:0u;
 mv_set64(CA dst+12u,observable?mv_u64(CA src+12u):uint64_t(0));
}
void mv_retire_pair(CX uint a, uint b, uint wire) {
 d[mv_p(CA d[a+5u])+2u]=0u; d[mv_p(CA d[b+5u])+2u]=0u;
 d[a+2u]=0u; d[b+2u]=0u; d[mv_w(CA wire)+2u]=0u;
}
#include "mitos_vulkan_practical.inc"
uint mv_auxiliary_demand(CX uint eraser) {
 if(d[eraser+2u]==0u || d[eraser+4u]!=2u) return MV_NONE;
 uint endpoint=mv_other(CA d[eraser+5u]),peer=mv_p(CA endpoint);
 if(d[peer+4u]==MV_NONE || d[peer+6u]!=3u) return MV_NONE;
 uint demand=mv_n(CA d[peer+4u]);
 if(d[demand+2u]==0u || d[demand+4u]!=MV_DEMAND
  || d[demand+7u]!=1u || mv_aux(CA demand,0u)!=endpoint) return MV_NONE;
 return demand;
}
uint mv_erase_demand_aux(CX uint eraser) {
 uint demand=mv_auxiliary_demand(CA eraser);
 if(demand==MV_NONE) return 0u;
 uint principal=d[demand+5u],aux=mv_aux(CA demand,0u);
 mv_splice(CA principal,aux);
 d[mv_p(CA principal)+2u]=0u;d[mv_p(CA aux)+2u]=0u;d[demand+2u]=0u;
 d[H_PRACTICAL]++;return 1u;
}

/* Return 0 unsupported, 1 committed, 2 capacity, 3 semantic rule mismatch. */
uint mv_rewrite(CX uint wire) {
 uint w=mv_w(CA wire), ap=d[w+4u], bp=d[w+5u];
 uint a=mv_n(CA d[mv_p(CA ap)+4u]), b=mv_n(CA d[mv_p(CA bp)+4u]);
 uint ak=d[a+4u], bk=d[b+4u];
 if(ak>2u || bk>2u || (ak==0u&&d[a+11u]!=0u) || (bk==0u&&d[b+11u]!=0u)) return mv_practical_pair(CA a,b,wire,0u);
 /* Decay either side before interpreting a core pair's arity or deltas. */
 uint decay=mv_decay(CA a);if(decay!=0u) return decay;
 decay=mv_decay(CA b);if(decay!=0u) return decay;
 if(ak==2u || bk==2u) {
  if(ak==2u && bk==2u) { mv_retire_pair(CA a,b,wire);MV_COUNT(H_ERASER_ERASER);return 1u; }
  uint n=ak==2u?b:a, kind=d[n+4u], count=d[n+7u];
  if(!mv_space(CA count,0u,0u,0u)) return 2u;
  for(uint i=0u;i<count;i++) { uint unused=mv_node(CA 2u,mv_aux(CA n,i),0u); }
  mv_retire_pair(CA a,b,wire); d[kind==1u?H_FAN_ERASURE:H_REP_ERASURE]++; return 1u;
 }
 if(ak==1u && bk==1u) {
  if(d[mv_p(CA ap)+7u]!=0u) { uint t=a;a=b;b=t; }
  for(uint i=0u;i<2u;i++) {
   uint x=mv_aux(CA a,i), y=mv_aux(CA b,i);
   mv_splice(CA x,y); d[mv_p(CA x)+2u]=0u; d[mv_p(CA y)+2u]=0u;
  }
  mv_retire_pair(CA a,b,wire);MV_COUNT(H_BETA);return 1u;
 }
 if(ak==1u || bk==1u) {
  uint r=ak==0u?a:b, f=ak==1u?a:b, count=d[r+7u];
  if(count>0x3fffffffu || !mv_space(CA count+2u,count*4u,count*2u,count*4u)) return 2u;
  uint fl=mv_aux(CA f,0u), fr=mv_aux(CA f,1u);
  uint l=mv_node(CA 0u,fl,count), rr=mv_node(CA 0u,fr,count);
  uint ln=mv_n(CA l), rn=mv_n(CA rr);
  mv_rep_metadata(CA ln,r,mv_u64(CA r+8u),d[r+11u]!=0u && d[mv_p(CA fl)+7u]==0u);
  mv_rep_metadata(CA rn,r,mv_u64(CA r+8u),d[r+11u]!=0u && d[mv_p(CA fr)+7u]==0u);
  if(d[r+10u]==0u) { d[ln+10u]=1u; d[rn+10u]=1u; }
  for(uint i=0u;i<count;i++) {
   uint old=mv_aux(CA r,i);
   uint lp=mv_port(CA l,3u,1u-d[mv_p(CA fl)+7u],old);
   uint rp=mv_port(CA rr,3u,1u-d[mv_p(CA fr)+7u],old);
   mv_link(CA ln,i,lp); mv_link(CA rn,i,rp);
   uint fan=mv_node(CA 1u,old,2u), fnn=mv_n(CA fan);
   uint left=mv_port(CA fan,1u,1u-d[mv_p(CA lp)+7u],MV_NONE);
   uint right=mv_port(CA fan,2u,1u-d[mv_p(CA rp)+7u],MV_NONE);
   mv_link(CA fnn,0u,left); mv_link(CA fnn,1u,right);
   mv_connect(CA left,lp); mv_connect(CA right,rp);
  }
  mv_retire_pair(CA a,b,wire); d[H_FAN_REPLICATION]++; return 1u;
 }
 bool ao=d[a+11u]!=0u, bo=d[b+11u]!=0u;
 uint64_t al=mv_u64(CA a+8u), bl=mv_u64(CA b+8u);
 bool same=ao&&bo?mv_u64(CA a+12u)==mv_u64(CA b+12u):!ao&&!bo&&al==bl;
 if(same) {
  uint count=d[a+7u]; if(count!=d[b+7u]) return 3u;
  for(uint i=0u;i<count;i++) if(!ao&&!bo && mv_u64(CA mv_p(CA mv_aux(CA a,i))+10u)!=mv_u64(CA mv_p(CA mv_aux(CA b,i))+10u)) return 3u;
  for(uint i=0u;i<count;i++) {
   uint x=mv_aux(CA a,i),y=mv_aux(CA b,i); mv_splice(CA x,y);
   d[mv_p(CA x)+2u]=0u;d[mv_p(CA y)+2u]=0u;
  }
  mv_retire_pair(CA a,b,wire);MV_COUNT(H_REP_ANNIHILATION);return 1u;
 }
 bool higher=ao&&bo?mv_u64(CA a+12u)<mv_u64(CA b+12u):al>bl||(al==bl&&ao&&!bo);
 uint hi=higher?a:b,lo=higher?b:a, hc=d[hi+7u],lc=d[lo+7u];
 if(lc!=0u && hc>0x7fffffffu/lc) return 2u;
 uint cells=hc*lc;
 if(hc>0xffffffffu-lc || !mv_space(CA hc+lc,2u*cells,cells,2u*cells)) return 2u;
 uint64_t level=mv_u64(CA hi+8u);
 for(uint j=0u;j<lc;j++) {
  int64_t delta=int64_t(mv_u64(CA mv_p(CA mv_aux(CA lo,j))+10u));
  if(delta>=int64_t(0) ? uint64_t(delta)>~uint64_t(0)-level : uint64_t(-(delta+int64_t(1)))+uint64_t(1)>level) return 3u;
 }
 uint first=d[H_NODES];
 for(uint j=0u;j<lc;j++) {
  uint principal=mv_aux(CA lo,j), pp=mv_p(CA principal);
  uint64_t adjusted=level+mv_u64(CA pp+10u);
  uint id=mv_node(CA 0u,principal,hc), n=mv_n(CA id);
  mv_rep_metadata(CA n,hi,adjusted,d[hi+11u]!=0u);
  for(uint i=0u;i<hc;i++) {
   uint model=mv_aux(CA hi,i), p=mv_port(CA id,3u,d[mv_p(CA model)+7u],model); mv_link(CA n,i,p);
  }
 }
 for(uint i=0u;i<hc;i++) {
  uint id=mv_node(CA 0u,mv_aux(CA hi,i),lc), n=mv_n(CA id);
  mv_rep_metadata(CA n,lo,mv_u64(CA lo+8u),d[lo+11u]!=0u);
  for(uint j=0u;j<lc;j++) {
   uint model=mv_aux(CA lo,j), p=mv_port(CA id,3u,d[mv_p(CA model)+7u],model);
   mv_link(CA n,j,p); mv_connect(CA mv_aux(CA mv_n(CA first+j),i),p);
  }
 }
 mv_retire_pair(CA a,b,wire); d[H_REP_COMMUTATION]++; return 1u;
}
#include "mitos_vulkan_schedule.inc"
