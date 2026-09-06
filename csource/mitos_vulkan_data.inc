uint mv_equal(CX uint left,uint right) {
 MV_LOCAL(lhs,512,P_TRAVERSAL);MV_LOCAL(rhs,512,P_TRAVERSAL+512u);uint used=1u,visited=0u;MV_AT(lhs,0)=left;MV_AT(rhs,0)=right;
 while(used!=0u) {
  used--;uint a=mv_unwrap(CA MV_AT(lhs,used)),b=mv_unwrap(CA MV_AT(rhs,used));
  if(a==MV_NONE || b==MV_NONE || ++visited>65536u) return 2u;
  if(d[a+4u]!=d[b+4u] || d[a+16u]!=d[b+16u]) return 0u;
  uint kind=d[a+4u];
  if(kind==MV_I64 || kind==MV_TYPE) {if(mv_u64(CA a+18u)!=mv_u64(CA b+18u)) return 0u;continue;}
  if(kind==MV_STRING) {
   uint length=d[a+25u];if(length!=d[b+25u]) return 0u;
   uint whole=length/4u,left_words=MV_META_OFF+d[a+24u],right_words=MV_META_OFF+d[b+24u];
   for(uint i=0u;i<whole;i++) if(d[left_words+i]!=d[right_words+i]) return 0u;
   uint tail=length%4u;
   if(tail!=0u) {
    uint mask=(1u<<(tail*8u))-1u;
    if(((d[left_words+whole]^d[right_words+whole])&mask)!=0u) return 0u;
   }
   continue;
  }
  if(kind==MV_FUNCTION) {
   if(mv_u64(CA a+22u)==uint64_t(0) || mv_u64(CA a+22u)!=mv_u64(CA b+22u)) return 0u;
   MV_LOCAL(ao,128,P_BRANCH_COORDS);MV_LOCAL(ab,64,P_BRANCH_COORDS+128u);MV_LOCAL(bo,128,P_BRANCH_COORDS+192u);MV_LOCAL(bb,64,P_BRANCH_COORDS+192u+128u);uint ac=0u,bc=0u;
   for(uint i=1u;i<d[a+7u];i++) {ac=mv_assignments(CA mv_value_at(CA mv_aux(CA a,i)),ao,ab,ac);if(ac>=MV_NONE-1u) return 2u;}
   for(uint i=1u;i<d[b+7u];i++) {bc=mv_assignments(CA mv_value_at(CA mv_aux(CA b,i)),bo,bb,bc);if(bc>=MV_NONE-1u) return 2u;}
   if(ac!=bc) return 0u;for(uint i=0u;i<ac;i++) if(mv_scratch64(CA ao,i)!=mv_scratch64(CA bo,i) || MV_AT(ab,i)!=MV_AT(bb,i)) return 0u;
   continue;
  }
  if(kind!=MV_ARRAY && kind!=MV_CONSTRUCTOR) return 2u;
  if(kind==MV_CONSTRUCTOR && d[a+17u]!=d[b+17u]) return 0u;
  if(d[a+7u]!=d[b+7u]) return 0u;if(d[a+7u]>512u-used) return 2u;
  for(uint i=0u;i<d[a+7u];i++) {MV_AT(lhs,used)=mv_value_at(CA mv_aux(CA a,i));MV_AT(rhs,used++)=mv_value_at(CA mv_aux(CA b,i));}
 }
 return 1u;
}
uint mv_data(CX uint n,uint op) {
 uint kind=d[op],arity=d[op+1u];
 if(d[op+2u]!=0u || d[n+7u]!=arity+2u) return 3u;
 uint value=MV_NONE,result_kind=MV_I64,type=4u,fields=0u,first_field=0u,removed=MV_NONE;
 uint64_t payload=uint64_t(0);
 uint input=arity==0u?MV_NONE:mv_value_at(CA mv_aux(CA n,0u)),first=mv_unwrap(CA input);
 MV_LOCAL(origins,128,P_COORDS);MV_LOCAL(branches,64,P_COORDS+128u);uint coordinates=0u;
 if(kind==4u || kind==2u || kind==10u || kind==11u || kind==12u) {
  for(uint i=0u;i<arity;i++) {
   coordinates=mv_assignments(CA mv_value_at(CA mv_aux(CA n,i)),origins,branches,coordinates);
   if(coordinates>=MV_NONE-1u) return coordinates==MV_NONE?2u:3u;
  }
 }
 if(kind==19u || kind==7u) {
  if(arity!=1u) return 3u;
  if(kind==7u) {
   uint expected=mv_u64(CA n+18u)>uint64_t(0)?uint(mv_u64(CA n+18u)):d[op+4u];
   uint actual=mv_runtime_type(CA input);if(expected!=1u && actual==0u) return 0u;
   if(expected!=1u && !mv_compatible(CA actual,expected)) {
    d[H_RULE_ERROR]=9u;d[H_ERROR_ACTUAL]=actual;d[H_ERROR_EXPECTED]=expected;return 3u;
   }
  }
  value=input;
 } else if(kind==4u) {
  if(arity!=2u) return 3u;uint second=mv_unwrap(CA mv_value_at(CA mv_aux(CA n,1u))),primitive=d[op+3u];
  if(second==MV_NONE || first==MV_NONE) return 3u;
  if(primitive==5u) {
   uint equal=mv_equal(CA first,second);if(equal==2u) return 0u;payload=uint64_t(equal);type=5u;
  } else {
   if(d[first+4u]!=MV_I64 || d[second+4u]!=MV_I64 || d[first+16u]!=4u || d[second+16u]!=4u) return 3u;
   uint64_t a=mv_u64(CA first+18u),b=mv_u64(CA second+18u);
   if(primitive==0u) payload=a+b;
   else if(primitive==1u) payload=a-b;
   else if(primitive==2u) payload=a*b;
   else if(primitive==3u || primitive==4u) {
    if(b==uint64_t(0)) {d[H_RULE_ERROR]=primitive==3u?1u:2u;return 3u;}
    if(primitive==3u&&a==uint64_t(0x8000000000000000ul)&&b==~uint64_t(0)) {d[H_RULE_ERROR]=3u;return 3u;}
    if(a==uint64_t(0x8000000000000000ul)&&b==~uint64_t(0)) payload=uint64_t(0);
    else payload=uint64_t(primitive==3u?int64_t(a)/int64_t(b):int64_t(a)%int64_t(b));
   } else {
    type=5u;bool answer=false;
    if(primitive==6u) answer=int64_t(a)<int64_t(b);
    else if(primitive==7u) answer=int64_t(a)<=int64_t(b);
    else if(primitive==8u) answer=int64_t(a)>int64_t(b);
    else if(primitive==9u) answer=int64_t(a)>=int64_t(b);
    else return 0u;
    payload=answer?uint64_t(1):uint64_t(0);
   }
  }
 } else if(kind==11u || kind==12u) {
  if(arity!=(kind==11u?1u:2u) || first==MV_NONE || d[first+4u]!=MV_ARRAY) return 3u;
  if(kind==11u) payload=uint64_t(d[first+7u]);
  else {
   uint index=mv_unwrap(CA mv_value_at(CA mv_aux(CA n,1u)));
   if(index==MV_NONE || d[index+4u]!=MV_I64 || d[index+16u]!=4u) return 3u;
   uint64_t offset=mv_u64(CA index+18u);if(offset>=uint64_t(d[first+7u])) {d[H_RULE_ERROR]=4u;return 3u;}
   removed=uint(offset);value=mv_value_at(CA mv_aux(CA first,removed));
  }
 } else if(kind==2u) {
  uint cx=MV_META_OFF+mv_tx(CA 7u)+((op-mv_op(CA 0u))/16u)*4u;
  MV_LOCAL(bindings,256,P_BINDINGS);for(uint i=0u;i<256u;i++) MV_AT(bindings,i)=0u;
  for(uint i=0u;i<arity;i++) {
   uint actual=mv_runtime_type(CA mv_value_at(CA mv_aux(CA n,i)));
   if(!mv_unify(CA d[MV_META_OFF+d[cx+2u]+i],actual,bindings,false)) return 3u;
  }
  type=d[op+4u];
  if(d[cx]!=0u) {
   for(uint i=0u;i<d[cx];i++) if(MV_AT(bindings,i)==0u) return 3u;
   type=mv_intern(CA d[cx+1u],bindings,d[cx]);
  }
  if(type==0u) return 3u;
  result_kind=type==6u&&arity==0u?MV_I64:MV_CONSTRUCTOR;fields=arity;
 } else if(kind==5u || kind==6u) {
  if(arity!=(kind==5u?0u:1u)) return 3u;
  uint represented=kind==5u?(mv_u64(CA n+18u)>uint64_t(0)?uint(mv_u64(CA n+18u)):d[op+4u]):mv_runtime_type(CA input);
  if(represented==0u || represented>=d[H_TYPE_COUNT]) return 3u;
  type=mv_unary(CA 3u,represented);if(type==0u) return 3u;payload=uint64_t(represented);result_kind=MV_TYPE;
 } else if(kind==10u) {
  if(arity==0u || first==MV_NONE || d[first+4u]!=MV_TYPE) return 3u;
  uint element=uint(mv_u64(CA first+18u));
  if(element==0u || element>=d[H_TYPE_COUNT] || d[MV_META_OFF+d[60u]+element]==0u) return 3u;
  for(uint i=1u;i<arity;i++) if(mv_runtime_type(CA mv_value_at(CA mv_aux(CA n,i)))!=element) return 3u;
  type=mv_unary(CA 8u,element);if(type==0u) return 3u;result_kind=MV_ARRAY;fields=arity-1u;first_field=1u;
 } else return 0u;
 if(!mv_space(CA arity+2u+coordinates,fields+5u+coordinates*2u,1u+coordinates,fields+3u+coordinates)) return 2u;
 if(value==MV_NONE) {
  value=mv_n(CA mv_fresh(CA result_kind,fields,0u));d[value+16u]=type;mv_set64(CA value+18u,payload);d[value+17u]=d[op+3u];
  for(uint i=0u;i<fields;i++) {
   uint wrapped=mv_value_at(CA mv_aux(CA n,first_field+i)),field=mv_unwrap(CA wrapped);
   mv_move(CA mv_other(CA d[field+5u]),mv_aux(CA value,i));mv_drop_wrappers(CA wrapped,field);
  }
 }
 if(coordinates!=0u) value=mv_wrap_value(CA value,origins,branches,coordinates);
 mv_finish(CA n,value);
 if(removed!=MV_NONE) {
  uint port=mv_aux(CA first,removed);d[mv_p(CA port)+2u]=0u;
  for(uint i=removed+1u;i<d[first+7u];i++) {uint moved=mv_aux(CA first,i);mv_link(CA first,i-1u,moved);mv_set64(CA mv_p(CA moved)+8u,uint64_t(i-1u));}
  d[first+7u]--;
 }
 d[H_PRACTICAL]++;return 1u;
}
