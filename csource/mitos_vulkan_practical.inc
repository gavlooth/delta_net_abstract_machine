bool mv_kind(uint k) {
 return k<=2u || k==MV_I64 || k==MV_CONSTRUCTOR || k==MV_TYPE || k==MV_ARRAY
  || k==MV_OPERATION || k==MV_DEMAND || k==MV_FUNCTION || k==MV_HANDLER;
}
uint mv_op(CX uint descriptor) { return d[H_META_OFF]+descriptor*MV_OP_WORDS; }
uint mv_sig(CX uint descriptor) { return d[H_META_OFF]+d[H_OP_COUNT]*MV_OP_WORDS+descriptor*MV_SIG_WORDS; }
void mv_move(CX uint from, uint to) {
 uint a=mv_p(CA from),b=mv_p(CA to),w=mv_w(CA d[a+5u]);
 if(d[w+4u]==from) d[w+4u]=to;else d[w+5u]=to;
 d[b+5u]=d[a+5u];d[a+5u]=MV_NONE;
}
void mv_drop(CX uint n) {
 uint principal=d[n+5u],p=mv_p(CA principal);
 for(uint i=0u;i<=d[n+7u];i++) {
  uint id=i==0u?principal:mv_aux(CA n,i-1u);p=mv_p(CA id);
  if(d[p+5u]!=MV_NONE) {
   uint other=mv_other(CA id);d[mv_p(CA other)+5u]=MV_NONE;d[mv_w(CA d[p+5u])+2u]=0u;
  }
  d[p+2u]=0u;
 }
 d[n+2u]=0u;
}
uint mv_fresh(CX uint kind,uint arity,uint polarity) {
 uint principal=mv_port(CA MV_NONE,0u,polarity,MV_NONE);
 uint id=mv_node(CA kind,principal,arity),n=mv_n(CA id);
 for(uint i=0u;i<arity;i++) {
  uint p=mv_port(CA id,kind==1u?i+1u:3u,kind==1u?(i==0u?1u-polarity:polarity):1u-polarity,MV_NONE);
  if(kind!=1u) { d[mv_p(CA p)+12u]=1u;mv_set64(CA mv_p(CA p)+8u,uint64_t(i)); }
  mv_link(CA n,i,p);
 }
 return id;
}
bool mv_value_kind(CX uint n) {
 uint k=d[n+4u];return k==MV_I64 || k==MV_TYPE || k==MV_CONSTRUCTOR || k==MV_ARRAY || k==MV_FUNCTION || k==MV_HANDLER || (k==0u&&d[n+11u]!=0u);
}
uint mv_value_at(CX uint port) {
 uint p=mv_p(CA mv_other(CA port));if(d[p+4u]==MV_NONE || d[p+6u]!=0u || d[p+7u]!=0u) return MV_NONE;
 uint n=mv_n(CA d[p+4u]);return mv_value_kind(CA n)?n:MV_NONE;
}
/* Bounded structural readiness, not evaluation. Function bodies are never
 * traversed; only their explicit capture connections are demanded. */
bool mv_ready(CX uint value) {
 if(value==MV_NONE) return false;
 uint pending[512];uint used=1u,visited=0u;pending[0]=value;
 while(used!=0u) {
  uint n=pending[--used];if(!mv_value_kind(CA n) || ++visited>65536u) return false;
  uint first=d[n+4u]==MV_FUNCTION?1u:0u;
  for(uint i=first;i<d[n+7u];i++) {
   uint child=mv_value_at(CA mv_aux(CA n,i));if(child==MV_NONE || used==512u) return false;
   pending[used++]=child;
  }
 }
 return true;
}
uint mv_practical_pair(CX uint a,uint b,uint wire) {
 uint ak=d[a+4u],bk=d[b+4u];
 uint source=ak>2u?a:b,other=ak>2u?b:a;
 if(d[source+4u]<=2u || d[other+4u]>2u || d[other+4u]==1u) return 0u;
 uint count=d[other+4u]==2u?0u:d[other+7u],arity=d[source+7u];
 if(d[other+4u]==0u && d[other+11u]!=0u) return 0u;
 if(count!=0u && arity>0x3fffffffu/count) return 2u;
 uint cells=count*arity;
 if(count>0xffffffffu-arity || !mv_space(CA count+arity,2u*cells,cells,2u*cells)) return 2u;
 uint first=d[H_NODES];
 for(uint i=0u;i<count;i++) {
  uint copy=mv_node(CA d[source+4u],mv_aux(CA other,i),arity),n=mv_n(CA copy);
  for(uint k=16u;k<MV_NODE_WORDS;k++) d[n+k]=d[source+k];
  for(uint j=0u;j<arity;j++) {
   uint model=mv_aux(CA source,j),p=mv_port(CA copy,3u,d[mv_p(CA model)+7u],model);mv_link(CA n,j,p);
  }
 }
 for(uint j=0u;j<arity;j++) {
  uint child=mv_node(CA count==0u?2u:0u,mv_aux(CA source,j),count),n=mv_n(CA child);
  if(count!=0u) mv_rep_metadata(CA n,other,mv_u64(CA other+8u),false);
  for(uint i=0u;i<count;i++) {
   uint model=mv_aux(CA other,i),p=mv_port(CA child,3u,1u-d[mv_p(CA d[n+5u])+7u],model);
   mv_link(CA n,i,p);mv_connect(CA p,mv_aux(CA mv_n(CA first+i),j));
  }
 }
 mv_retire_pair(CA a,b,wire);d[H_PRACTICAL]++;return 1u;
}
/* Unpaired unary/merge rules run before principal pairs, as in the serial
 * scheduler. They retain signed level deltas, not just the branch indices. */
uint mv_merge(CX uint n) {
 if(d[n+4u]!=0u || d[n+10u]!=0u || d[n+11u]!=0u) return 0u;
 uint p=d[n+5u],peer=mv_p(CA mv_other(CA p));
 if(d[peer+4u]!=MV_NONE && d[peer+6u]==3u) {
  uint a=mv_n(CA d[peer+4u]);
  if(d[a+4u]==0u && d[a+10u]==0u && d[a+11u]==0u && mv_u64(CA a+8u)==mv_u64(CA n+8u)) {
   uint old=d[a+7u],count=d[n+7u];if(old==0u || count>0xffffffffu-old+1u || !mv_space(CA 0u,0u,0u,old-1u+count)) return 2u;
   int64_t offset=int64_t(mv_u64(CA peer+10u));
   for(uint i=0u;i<count;i++) {
    int64_t delta=int64_t(mv_u64(CA mv_p(CA mv_aux(CA n,i))+10u));
    if((offset>int64_t(0)&&delta>int64_t(0x7ffffffffffffffful)-offset)||(offset<int64_t(0)&&delta<int64_t(0x8000000000000000ul)-offset)) return 3u;
   }
   uint start=d[H_LINKS],used=0u;d[H_LINKS]+=old-1u+count;
   for(uint i=0u;i<old;i++) {
    uint port=mv_aux(CA a,i);
    if(port==mv_other(CA p)) {
     for(uint j=0u;j<count;j++) {
      uint child=mv_aux(CA n,j),cp=mv_p(CA child);d[d[H_LOFF]+start+used++]=child;d[cp+4u]=d[peer+4u];
      mv_set64(CA cp+10u,mv_u64(CA cp+10u)+uint64_t(offset));
     }
    } else d[d[H_LOFF]+start+used++]=port;
   }
   uint bridge=mv_other(CA p);d[mv_w(CA d[mv_p(CA p)+5u])+2u]=0u;d[mv_p(CA p)+2u]=0u;d[mv_p(CA bridge)+2u]=0u;d[n+2u]=0u;
   d[a+6u]=start;d[a+7u]=used;
   for(uint i=0u;i<used;i++) mv_set64(CA mv_p(CA mv_aux(CA a,i))+8u,uint64_t(i));
   d[H_MERGE]++;return 1u;
  }
 }
 if(d[n+7u]==1u && mv_u64(CA mv_p(CA mv_aux(CA n,0u))+10u)==uint64_t(0)) {
  uint aux=mv_aux(CA n,0u);mv_splice(CA p,aux);d[mv_p(CA p)+2u]=0u;d[mv_p(CA aux)+2u]=0u;d[n+2u]=0u;d[H_DECAY]++;return 1u;
 }
 if(d[n+7u]==0u) {d[n+4u]=2u;d[H_DECAY]++;return 1u;}
 return 0u;
}
uint mv_continuation(CX uint operation) {
 uint value=mv_fresh(CA 1u,2u,0u),handler=mv_fresh(CA 1u,2u,0u);
 uint vb=mv_fresh(CA 0u,1u,1u),hb=mv_fresh(CA 0u,1u,1u);
 uint box=mv_fresh(CA MV_FUNCTION,1u,0u),bn=mv_n(CA box);
 d[bn+16u]=9u;d[bn+17u]=d[H_CONTINUATION];
 uint vn=mv_n(CA value),hn=mv_n(CA handler),vbn=mv_n(CA vb),hbn=mv_n(CA hb);
 mv_set64(CA vbn+8u,uint64_t(1));mv_set64(CA hbn+8u,uint64_t(1));
 mv_set64(CA mv_p(CA mv_aux(CA vbn,0u))+10u,~uint64_t(0));mv_set64(CA mv_p(CA mv_aux(CA hbn,0u))+10u,~uint64_t(0));
 mv_connect(CA mv_aux(CA bn,0u),d[vn+5u]);mv_connect(CA mv_aux(CA vn,0u),d[hn+5u]);
 mv_connect(CA mv_aux(CA hn,0u),d[operation+5u]);
 mv_connect(CA mv_aux(CA vn,1u),d[vbn+5u]);mv_connect(CA mv_aux(CA vbn,0u),mv_aux(CA operation,0u));
 mv_connect(CA mv_aux(CA hn,1u),d[hbn+5u]);mv_connect(CA mv_aux(CA hbn,0u),mv_aux(CA operation,2u));
 return box;
}
uint mv_call(CX uint n,uint op) {
 uint arity=d[n+7u],operands=d[op+2u]!=0u?d[op+1u]+1u:d[op+1u];
 if(operands==0u || arity!=operands+(d[op+2u]!=0u?0u:2u)) return 3u;
 uint function=mv_value_at(CA mv_aux(CA n,0u));if(function==MV_NONE || d[function+4u]!=MV_FUNCTION) return 3u;
 uint signature=mv_sig(CA d[function+17u]);if(d[signature+7u]==0u) return 0u;
 if(d[signature]!=d[op+2u] || d[signature+1u]!=operands-1u || d[function+7u]!=d[signature+2u]+1u) return 3u;
 for(uint i=1u;i<operands;i++) {
  uint value=mv_value_at(CA mv_aux(CA n,i));
  uint expected=d[d[H_META_OFF]+d[signature+5u]+i-1u];
  if(expected!=1u && d[value+16u]!=expected) return 3u;
 }
 uint captures=d[signature+2u],applications=captures+arity-1u;
 if(applications==0u || applications>1024u) return 3u;
 bool check=d[signature]==0u && d[signature+4u]!=1u;
 if(!mv_space(CA applications*2u+6u,applications*5u+18u,applications*3u+9u,applications*3u+12u)) return 2u;
 uint assertion=MV_NONE,return_box=MV_NONE;
 if(check) {
  assertion=mv_n(CA mv_fresh(CA MV_OPERATION,3u,0u));d[assertion+17u]=d[H_ASSERT];mv_set64(CA assertion+18u,uint64_t(d[signature+4u]));
  d[assertion+20u]=d[op+5u];return_box=mv_continuation(CA assertion);
 }
 uint previous=MV_NONE;
 for(uint i=0u;i<applications;i++) {
  uint fan=mv_n(CA mv_fresh(CA 1u,2u,1u));uint shift=mv_n(CA mv_fresh(CA 0u,1u,1u));
  mv_set64(CA mv_p(CA mv_aux(CA shift,0u))+10u,uint64_t(1));
  mv_connect(CA mv_aux(CA shift,0u),mv_aux(CA fan,1u));
  if(previous==MV_NONE) mv_move(CA mv_aux(CA function,0u),d[fan+5u]);
  else mv_connect(CA mv_aux(CA previous,0u),d[fan+5u]);
  if(i<captures) mv_move(CA mv_aux(CA function,i+1u),d[shift+5u]);
  else {
   uint index=i-captures+1u;
   if(check && index==operands) {mv_connect(CA d[mv_n(CA return_box)+5u],d[shift+5u]);mv_move(CA mv_aux(CA n,index),mv_aux(CA assertion,1u));}
   else mv_move(CA mv_aux(CA n,index),d[shift+5u]);
  }
  previous=fan;
 }
 mv_move(CA d[n+5u],mv_aux(CA previous,0u));mv_drop(CA function);mv_drop(CA n);d[H_PRACTICAL]++;return 1u;
}
void mv_finish(CX uint n,uint value) {
 uint arity=d[n+7u]-2u;
 uint call=mv_n(CA mv_fresh(CA MV_OPERATION,3u,0u));d[call+17u]=d[H_RETURN];d[call+20u]=d[n+20u];
 uint principal=d[value+5u];
 if(d[mv_p(CA principal)+5u]!=MV_NONE) mv_move(CA mv_other(CA principal),mv_aux(CA call,1u));
 else mv_connect(CA principal,mv_aux(CA call,1u));
 mv_move(CA d[n+5u],d[call+5u]);mv_move(CA mv_aux(CA n,arity),mv_aux(CA call,0u));mv_move(CA mv_aux(CA n,arity+1u),mv_aux(CA call,2u));
 for(uint i=0u;i<arity;i++) {
  uint port=mv_aux(CA n,i);if(d[mv_p(CA port)+5u]!=MV_NONE) {uint eraser=mv_node(CA 2u,port,0u);}
  else d[mv_p(CA port)+2u]=0u;
 }
 d[mv_p(CA d[n+5u])+2u]=0u;d[mv_p(CA mv_aux(CA n,arity))+2u]=0u;d[mv_p(CA mv_aux(CA n,arity+1u))+2u]=0u;d[n+2u]=0u;
}
uint mv_data(CX uint n,uint op) {
 uint kind=d[op],arity=d[op+1u];if(d[op+2u]!=0u || d[n+7u]!=arity+2u) return 3u;
 uint value=MV_NONE,result_kind=MV_I64,type=4u,fields=0u;uint64_t payload=uint64_t(0);
 uint first=arity==0u?MV_NONE:mv_value_at(CA mv_aux(CA n,0u));
 if(kind==19u || kind==7u) {
  if(arity!=1u) return 3u;
  if(kind==7u) {uint expected=mv_u64(CA n+18u)>uint64_t(0)?uint(mv_u64(CA n+18u)):d[op+4u];if(expected!=1u&&d[first+16u]!=expected) return 3u;}
  value=first;
 } else if(kind==4u) {
  if(arity!=2u) return 3u;uint second=mv_value_at(CA mv_aux(CA n,1u));
  if(d[first+4u]!=MV_I64 || d[second+4u]!=MV_I64 || d[first+16u]!=4u || d[second+16u]!=4u) return 3u;
  uint64_t lhs=mv_u64(CA first+18u),rhs=mv_u64(CA second+18u);uint primitive=d[op+3u];
  if(primitive==0u) payload=lhs+rhs;
  else if(primitive==1u) payload=lhs-rhs;
  else if(primitive==2u) payload=lhs*rhs;
  else if(primitive==3u || primitive==4u) {
   if(rhs==uint64_t(0) || (primitive==3u&&lhs==uint64_t(0x8000000000000000ul)&&rhs==~uint64_t(0))) return 3u;
   if(lhs==uint64_t(0x8000000000000000ul)&&rhs==~uint64_t(0)) payload=uint64_t(0);
   else payload=uint64_t(primitive==3u?int64_t(lhs)/int64_t(rhs):int64_t(lhs)%int64_t(rhs));
  } else {
   type=5u;bool answer=false;
   if(primitive==5u) answer=lhs==rhs;
   else if(primitive==6u) answer=int64_t(lhs)<int64_t(rhs);
   else if(primitive==7u) answer=int64_t(lhs)<=int64_t(rhs);
   else if(primitive==8u) answer=int64_t(lhs)>int64_t(rhs);
   else if(primitive==9u) answer=int64_t(lhs)>=int64_t(rhs);
   else return 0u;
   payload=answer?uint64_t(1):uint64_t(0);
  }
 } else if(kind==11u) {
  if(arity!=1u || d[first+4u]!=MV_ARRAY) return 3u;payload=uint64_t(d[first+7u]);
 } else if(kind==2u) {
  type=d[op+4u];result_kind=type==6u&&arity==0u?MV_I64:MV_CONSTRUCTOR;fields=arity;
  for(uint i=0u;i<arity;i++) {uint expected=d[d[H_META_OFF]+d[op+8u]+i];uint field=mv_value_at(CA mv_aux(CA n,i));if(expected!=1u&&d[field+16u]!=expected) return 3u;}
 } else return 0u;
 if(!mv_space(CA arity+2u,fields+5u,1u,fields+3u)) return 2u;
 if(value==MV_NONE) {
  value=mv_n(CA mv_fresh(CA result_kind,fields,0u));d[value+16u]=type;mv_set64(CA value+18u,payload);d[value+17u]=d[op+3u];
  for(uint i=0u;i<fields;i++) mv_move(CA mv_aux(CA n,i),mv_aux(CA value,i));
 }
 mv_finish(CA n,value);d[H_PRACTICAL]++;return 1u;
}
/* A leaf returns a CHILD dependency through H_ERROR_NODE only while blocked;
 * no CPU callback decides or executes this graph computation. */
uint mv_leaf(CX uint n) {
 d[H_ERROR_NODE]=MV_NONE;
 uint kind=d[n+4u];
 if(kind==MV_DEMAND) {
  uint value=mv_value_at(CA d[n+5u]);
  if(!mv_ready(CA value)) {d[H_ERROR_NODE]=d[n+5u];return 0u;}
  uint aux=mv_aux(CA n,0u);mv_splice(CA d[n+5u],aux);d[mv_p(CA d[n+5u])+2u]=0u;d[mv_p(CA aux)+2u]=0u;d[n+2u]=0u;d[H_PRACTICAL]++;return 1u;
 }
 if(kind==MV_OPERATION) {
  uint op=mv_op(CA d[n+17u]);
  uint operands=(d[op]==0u||d[op]==23u)?d[n+7u]:d[op+1u];
  for(uint i=0u;i<operands;i++) if(!mv_ready(CA mv_value_at(CA mv_aux(CA n,i)))) {d[H_ERROR_NODE]=mv_aux(CA n,i);return 0u;}
  if(d[op]==0u || d[op]==23u) return mv_call(CA n,op);
  return mv_data(CA n,op);
 }
 if(mv_value_kind(CA n)) {
  uint first=kind==MV_FUNCTION?1u:0u;
  for(uint i=first;i<d[n+7u];i++) if(!mv_ready(CA mv_value_at(CA mv_aux(CA n,i)))) {d[H_ERROR_NODE]=mv_aux(CA n,i);return 0u;}
  return 4u;
 }
 return 0u;
}
