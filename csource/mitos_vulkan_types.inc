/* H_TYPE_EXT points into metadata. Extension: original TypeId limit, capacity,
 * descriptor offset, argument arena offset, used arguments, argument capacity,
 * signature extension offset, constructor extension offset, pattern begin/end.
 * Descriptor (8 words): kind, nominal parent, constructor, arity, argument
 * offset/count, reserved, reserved. Pattern: kind, TypeId/variable ordinal,
 * child count, followed by child offsets. All offsets are metadata-relative.
 * Only H_TYPE_COUNT, argument-used, appended descriptors/arguments and flags
 * are mutable. No pointer, source expression or host evaluator enters here. */
uint mv_tx(CX uint field) { return d[d[H_META_OFF]+d[H_TYPE_EXT]+field]; }
uint mv_td(CX uint type) { return d[H_META_OFF]+mv_tx(CA 2u)+type*8u; }
uint mv_sx(CX uint signature) { return d[H_META_OFF]+mv_tx(CA 6u)+((signature-mv_sig(CA 0u))/8u)*4u; }
bool mv_head_subtype(CX uint actual,uint expected) {
 if(actual==0u || expected==0u || actual>=d[H_TYPE_COUNT] || expected>=d[H_TYPE_COUNT]) return false;
 for(uint depth=0u;depth<d[H_TYPE_COUNT];depth++) {
  if(actual==expected) return true;uint t=mv_td(CA actual);
  actual=d[t]>=2u?d[t+2u]:d[t+1u];if(actual==0u) return false;
 }
 return false;
}
bool mv_compatible(CX uint actual,uint expected) {
 if(actual==0u || expected==0u || actual>=d[H_TYPE_COUNT] || expected>=d[H_TYPE_COUNT]) return false;
 uint original=d[H_TYPE_EXT]==0u?d[H_TYPE_COUNT]:mv_tx(CA 0u);
 if(actual<original && expected<original) {
  uint stride=(original+31u)/32u;
  return (d[d[H_META_OFF]+d[H_TYPE_OFF]+actual*stride+expected/32u]&(1u<<(expected%32u)))!=0u;
 }
 if(actual==expected || actual==2u || expected==1u) return true;
 uint a=mv_td(CA actual),b=mv_td(CA expected),head=d[a]>=2u?d[a+2u]:actual;
 uint target=d[b]==2u?d[b+2u]:expected,args=d[a+4u],count=d[a+5u];
 if(d[b]==3u) return false; /* Function instances are immutable original IDs. */
 for(uint depth=0u;depth<d[H_TYPE_COUNT];depth++) {
  if(head==target) {
   if(d[b]!=2u) return d[b+3u]==0u;
   if(count!=d[b+5u]) return false;
   for(uint i=0u;i<count;i++) if(d[d[H_META_OFF]+args+i]!=d[d[H_META_OFF]+d[b+4u]+i]) return false;
   return true;
  }
  uint h=mv_td(CA head),parent=d[h+1u];if(parent==0u) return false;
  uint p=mv_td(CA parent);
  if(d[p+3u]!=0u) {if(d[h+3u]!=d[p+3u] || count!=d[h+3u]) return false;}
  else count=0u;
  head=parent;
 }
 return false;
}
uint mv_intern(CX uint constructor,MV_REF(arguments),uint count) {
 if(d[H_TYPE_EXT]==0u || constructor==0u || constructor>=d[H_TYPE_COUNT] || count>256u) return 0u;
 uint base=mv_td(CA constructor);
 if(d[base]>=2u || d[base+3u]!=count) return 0u;
 for(uint i=0u;i<count;i++) if(MV_AT(arguments,i)==0u || MV_AT(arguments,i)>=d[H_TYPE_COUNT]) return 0u;
 for(uint id=1u;id<d[H_TYPE_COUNT];id++) {
  uint t=mv_td(CA id);if(d[t]!=2u || d[t+2u]!=constructor || d[t+5u]!=count) continue;
  bool equal=true;for(uint i=0u;i<count;i++) if(d[d[H_META_OFF]+d[t+4u]+i]!=MV_AT(arguments,i)) {equal=false;break;}
  if(equal) return id;
 }
 uint used=mv_tx(CA 4u),capacity=mv_tx(CA 5u);
 if(d[H_TYPE_COUNT]>=mv_tx(CA 1u) || used>capacity || count>capacity-used) {d[H_RULE_ERROR]=8u;return 0u;}
 uint id=d[H_TYPE_COUNT],t=mv_td(CA id),offset=mv_tx(CA 3u)+used;
 for(uint i=0u;i<count;i++) d[d[H_META_OFF]+offset+i]=MV_AT(arguments,i);
 d[t]=2u;d[t+1u]=d[base+1u];d[t+2u]=constructor;d[t+3u]=0u;d[t+4u]=offset;d[t+5u]=count;d[t+6u]=0u;d[t+7u]=0u;
 d[d[H_META_OFF]+d[H_TYPE_FLAGS]+id]=1u;
 d[d[H_META_OFF]+d[H_TYPE_EXT]+4u]=used+count;d[H_TYPE_COUNT]=id+1u;return id;
}
/* Bounded worklists implement recursive syntax without shader recursion. */
bool mv_unify(CX uint pattern,uint actual,MV_REF(bindings),bool nominal) {
 MV_LOCAL(patterns,512,P_TRAVERSAL);MV_LOCAL(types,512,P_TRAVERSAL+512u);uint used=1u,visited=0u;MV_AT(patterns,0)=pattern;MV_AT(types,0)=actual;
 while(used!=0u) {
  used--;uint p=d[H_META_OFF]+MV_AT(patterns,used),a=MV_AT(types,used),kind=d[p];
  if(++visited>65536u) {d[H_RULE_ERROR]=8u;return false;}
  if(a==0u || a>=d[H_TYPE_COUNT]) return false;
  if(kind==0u) continue;
  if(kind==1u) {if(!mv_compatible(CA a,d[p+1u])) return false;continue;}
  if(kind==2u) {uint v=d[p+1u];if(v>=256u || (MV_AT(bindings,v)!=0u && MV_AT(bindings,v)!=a)) return false;MV_AT(bindings,v)=a;continue;}
  uint t=mv_td(CA a),count=d[p+2u];
  if(kind!=3u || d[t]!=2u || d[t+5u]!=count) return false;
  if(count>512u-used) {d[H_RULE_ERROR]=8u;return false;}
  if(nominal?!mv_head_subtype(CA d[t+2u],d[p+1u]):d[t+2u]!=d[p+1u]) return false;
  for(uint i=0u;i<count;i++) {MV_AT(patterns,used)=d[p+3u+i];MV_AT(types,used++)=d[d[H_META_OFF]+d[t+4u]+i];}
 }
 return true;
}
uint mv_resolve(CX uint pattern,MV_REF(bindings)) {
 MV_LOCAL(patterns,256,P_TRAVERSAL);MV_LOCAL(positions,256,P_TRAVERSAL+256u);MV_LOCAL(starts,256,P_TRAVERSAL+512u);MV_LOCAL(values,256,P_TRAVERSAL+768u);uint depth=1u,used=0u,visited=0u,result=0u;
 MV_AT(patterns,0)=pattern;MV_AT(positions,0)=0u;MV_AT(starts,0)=0u;
 while(depth!=0u) {
  uint at=depth-1u,p=d[H_META_OFF]+MV_AT(patterns,at),kind=d[p];if(++visited>65536u) {d[H_RULE_ERROR]=8u;return 0u;}
  if(kind==3u && MV_AT(positions,at)<d[p+2u]) {
   if(depth==256u) {d[H_RULE_ERROR]=8u;return 0u;}uint child=d[p+3u+MV_AT(positions,at)++];MV_AT(patterns,depth)=child;MV_AT(positions,depth)=0u;MV_AT(starts,depth++)=used;continue;
  }
  if(kind==0u) result=1u;
  else if(kind==1u) result=d[p+1u];
  else if(kind==2u) result=MV_AT(bindings,d[p+1u]);
  else if(kind==3u) {
   uint count=d[p+2u];if(count>256u || used-MV_AT(starts,at)!=count) return 0u;
   result=mv_intern(CA d[p+1u],MV_SLICE(values,MV_AT(starts,at)),count);
  } else return 0u;
  if(result==0u) return 0u;used=MV_AT(starts,at);depth--;if(depth!=0u) {if(used==256u) {d[H_RULE_ERROR]=8u;return 0u;}MV_AT(values,used++)=result;}
 }
 return result;
}
/* Containment must preserve tuple-wide equalities, not merely compare each
 * argument with the concrete arguments of this particular invocation. */
bool mv_force_equal(CX uint left,uint right) {
 MV_LOCAL(lhs,512,P_TRAVERSAL);MV_LOCAL(rhs,512,P_TRAVERSAL+512u);uint used=1u,visited=0u;MV_AT(lhs,0)=left;MV_AT(rhs,0)=right;
 while(used!=0u) {
  used--;uint a=d[H_META_OFF]+MV_AT(lhs,used),b=d[H_META_OFF]+MV_AT(rhs,used),kind=d[a];
  if(++visited>65536u) {d[H_RULE_ERROR]=8u;return false;}
  if(kind!=d[b] || d[a+1u]!=d[b+1u]) return false;
  if(kind==2u) continue;
  if(kind==1u) {uint t=mv_td(CA d[a+1u]);if(d[t]!=1u || d[t+3u]!=0u || d[a+1u]==9u) return false;continue;}
  if(kind!=3u || d[mv_td(CA d[a+1u])]!=1u || d[a+2u]!=d[b+2u]) return false;
  if(d[a+2u]>512u-used) {d[H_RULE_ERROR]=8u;return false;}
  for(uint i=0u;i<d[a+2u];i++) {MV_AT(lhs,used)=d[a+3u+i];MV_AT(rhs,used++)=d[b+3u+i];}
 }
 return true;
}
bool mv_patterns_contained(CX uint available,uint required,MV_REF(first)) {
 MV_LOCAL(lhs,512,P_CONTAINMENT);MV_LOCAL(rhs,512,P_CONTAINMENT+512u);uint used=1u,visited=0u;MV_AT(lhs,0)=available;MV_AT(rhs,0)=required;
 while(used!=0u) {
  used--;uint ai=MV_AT(lhs,used),a=d[H_META_OFF]+ai,b=d[H_META_OFF]+MV_AT(rhs,used),ak=d[a],bk=d[b];
  if(++visited>65536u) {d[H_RULE_ERROR]=8u;return false;}
  if(bk==2u) {uint v=d[b+1u];if(MV_AT(first,v)!=MV_NONE && !mv_force_equal(CA MV_AT(first,v),ai)) return false;MV_AT(first,v)=ai;continue;}
  if(bk==0u) continue;
  if(ak==0u || ak==2u) return false;
  if(ak==1u && bk==1u) {if(!mv_compatible(CA d[a+1u],d[b+1u])) return false;continue;}
  if(ak==3u && bk==1u) {if(d[a+1u]==d[b+1u] || !mv_head_subtype(CA d[a+1u],d[b+1u])) return false;continue;}
  if(ak!=3u || bk!=3u || d[a+2u]!=d[b+2u] || !mv_head_subtype(CA d[a+1u],d[b+1u])) return false;
  if(d[a+2u]>512u-used) {d[H_RULE_ERROR]=8u;return false;}
  for(uint i=0u;i<d[a+2u];i++) {MV_AT(lhs,used)=d[a+3u+i];MV_AT(rhs,used++)=d[b+3u+i];}
 }
 return true;
}
