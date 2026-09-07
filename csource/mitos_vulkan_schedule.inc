/* Rule outcome 5 exposes one ready, unhandled native operation. It is not a
 * rewrite: the host must authenticate and publish its request exactly once. */
void mv_native_boundary(CX uint boundary) {
 if(d[H_HOST_CAP]==0u) {d[H_STATE]=MV_FAILED;d[H_ERROR]=MV_ERROR_CAPACITY;d[H_FAILED]++;return;}
 uint h=d[H_HOST_OFF];d[h]=(boundary-MV_NOFF)/MV_NODE_WORDS;
 d[h+1u]=d[boundary];d[h+2u]=d[boundary+1u];d[h+3u]=MV_ERROR_UNSUPPORTED;d[H_HOST_COUNT]=1u;
 d[H_STATE]=MV_BOUNDARY;d[H_ERROR]=MV_ERROR_UNSUPPORTED;
}
/* Enumerate erasers without consuming the bounded dependency stack. */
uint mv_previous_eraser(CX uint before) {
 if(before==0u) return MV_NONE;
#ifdef MV_DEVICE_SCHEDULE
 if(s[S_ERASER_VALID]!=0u) {
  uint low=0u,high=s[S_ERASER_COUNT];
  while(low<high) {
   uint middle=low+(high-low)/2u;
   if(s[S_ERASER_NODES+middle]<before) low=middle+1u;else high=middle;
  }
  while(low!=0u) {
   uint id=s[S_ERASER_NODES+--low],n=mv_n(id);
   if(d[n+2u]==0u || d[n+4u]!=2u) continue;
   uint peer=mv_p(mv_other(d[n+5u]));
   if(d[peer+4u]!=MV_NONE
    && (d[peer+6u]==0u || mv_auxiliary_demand(n)!=MV_NONE)) return id;
  }
  return MV_NONE;
 }
#endif
 for(uint i=before;i!=0u;i--) {
  uint n=mv_n(CA i-1u);if(d[n+2u]==0u || d[n+4u]!=2u) continue;
  uint peer=mv_p(CA mv_other(CA d[n+5u]));
  if(d[peer+4u]!=MV_NONE
   && (d[peer+6u]==0u || mv_auxiliary_demand(CA n)!=MV_NONE)) return i-1u;
 }
 return MV_NONE;
}
#ifndef MV_DEVICE_SCHEDULE
void mv_batch(CX uint limit) {
 if(d[H_STATE]==MV_FAILED || d[H_STATE]==MV_CANCELLED || d[H_STATE]==MV_BOUNDARY) return;
 d[H_DISPATCHES]++;d[H_STATE]=MV_YIELDED;
 for(uint step=0u;step<limit;step++) {
  if(d[H_CANCEL]!=0u) {d[H_STATE]=MV_CANCELLED;return;}
  d[H_QUEUED]=0u;d[H_DEFERRED]=0u;d[H_HOST_COUNT]=0u;
  for(uint i=0u;i<d[H_PORTS];i++) d[mv_p(CA i)+13u]=0u;
  uint pending[512];uint used=0u;uint boundary=MV_NONE;
  uint root=mv_other(CA d[MV_ROFF+d[H_ROOT_INDEX]*MV_ROOT_WORDS]);
  pending[used++]=root;bool changed=false;
  uint eraser_cursor=d[H_NODES];
  while(used!=0u || eraser_cursor!=0u) {
   uint eraser=mv_previous_eraser(CA eraser_cursor),incoming;
   if(eraser!=MV_NONE) {eraser_cursor=eraser;incoming=d[mv_n(CA eraser)+5u];}
   else {eraser_cursor=0u;if(used==0u) break;incoming=pending[--used];}
   uint p=mv_p(CA incoming);
   if(d[p+13u]!=0u) continue;d[p+13u]=1u;
   if(d[p+4u]==MV_NONE) continue;
   uint n=mv_n(CA d[p+4u]),principal=d[n+5u],pp=mv_p(CA principal);
   uint peer=mv_p(CA mv_other(CA principal)),wire=d[pp+5u],w=mv_w(CA wire);
   if(d[H_QCAP]==0u) {d[H_STATE]=MV_FAILED;d[H_ERROR]=MV_ERROR_CAPACITY;d[H_FAILED]++;return;}
   uint q=MV_QOFF;d[q]=wire;d[q+1u]=d[w];d[q+2u]=d[w+1u];d[q+3u]=MV_QUEUE_QUEUED;
   d[H_QUEUED]=1u;d[q+3u]=MV_QUEUE_INFLIGHT;d[H_INFLIGHT]=1u;
   uint action=mv_merge(CA n);
   if(action==0u && mv_auxiliary_demand(CA n)!=MV_NONE)
    action=mv_erase_demand_aux(CA n);
   if(action==0u && d[peer+4u]!=MV_NONE && d[peer+6u]==0u) action=mv_rewrite(CA wire);
   if(action==0u && (d[n+4u]>2u || (d[n+4u]==0u&&d[n+11u]!=0u))) {
    action=mv_leaf(CA n);
    if(action==0u && d[H_ERROR_NODE]!=MV_NONE) {
     if(used==512u) action=2u;
     else pending[used++]=mv_other(CA d[H_ERROR_NODE]);
    }
    boundary=n;
   } else if(action==0u && d[n+4u]==1u) {
    if(incoming==principal && d[pp+7u]==0u) {
     if(incoming==root) action=4u;
    } else if(incoming==mv_aux(CA n,0u) && d[pp+7u]==1u) {
     if(used>510u) action=2u;
     else {pending[used++]=mv_other(CA mv_aux(CA n,1u));pending[used++]=mv_other(CA principal);}
    }
   } else if(action==0u && d[n+4u]==0u) {
    if(d[pp+7u]==1u) {
     if(used==512u) action=2u;else pending[used++]=mv_other(CA principal);
    } else {
     if(d[n+7u]>512u-used) action=2u;
     else for(uint i=d[n+7u];i!=0u;i--) pending[used++]=mv_other(CA mv_aux(CA n,i-1u));
    }
   }
   d[H_INFLIGHT]=0u;
   if(action==1u) {d[q+3u]=MV_QUEUE_COMPLETED;d[H_COMPLETED]++;d[H_STEPS]++;changed=true;break;}
   if(action==2u || action==3u) {
    d[q+3u]=MV_QUEUE_FAILED;d[H_STATE]=MV_FAILED;d[H_ERROR]=action==2u?MV_ERROR_CAPACITY:MV_ERROR_RULE;
    d[H_ERROR_NODE]=(n-MV_NOFF)/MV_NODE_WORDS;d[H_FAILED]++;return;
   }
   d[q+3u]=MV_QUEUE_DEFERRED;d[H_DEFERRED]=1u;
   if(action==5u) {mv_native_boundary(CA n);return;}
   if(action==4u && incoming==root) {d[H_STATE]=MV_QUIESCENT;return;}
  }
  if(!changed) {
   if(boundary!=MV_NONE) {mv_native_boundary(CA boundary);return;}
   d[H_STATE]=MV_BOUNDARY;d[H_ERROR]=MV_ERROR_UNSUPPORTED;return;
  }
 }
}
#else
/* Lane zero walks dependencies and executes serial rule phases. Parallel
 * claims, selection, rewriting and retirement use explicit workgroup publication.
 * The bounded traversal survives submissions in private descriptor storage. */
/* Port/wire marks belong to one traversal, not the imported graph. Scratch is
 * zeroed on every new lease; clear imported marks before issuing epoch two.
 * Reserve bit zero for JOIN_WAIT and clear again before the even epoch wraps.
 * Only the idle coordinator advances epochs, never a suspended serial scan. */
void mv_traversal_begin() {
 uint epoch=s[S_EPOCH];
 if(epoch==0u || epoch==MV_NONE-1u) {
  for(uint i=0u;i<d[H_PORTS];i++) d[mv_p(i)+13u]=0u;
  for(uint i=0u;i<d[H_WIRES];i++) d[mv_w(i)+6u]=0u;
  s[S_EPOCH]=2u;
 } else s[S_EPOCH]=epoch+2u;
}
uint mv_host_pending(uint owner) {
 if(owner==MV_NONE) return 0u;
 for(uint i=0u;i<s[S_HOST_COUNT];i++) {
  uint h=S_HOST_RECORDS+i*MV_QUEUE_WORDS;
  if(s[h]==owner) return s[h+3u];
 }
 return 0u;
}
bool mv_host_touches(uint n) {
 if(s[S_HOST_COUNT]==0u) return false;
 if(mv_host_pending((n-MV_NOFF)/MV_NODE_WORDS)!=0u) return true;
 for(uint i=0u;i<=d[n+7u];i++) {
  uint port=i==0u?d[n+5u]:mv_aux(n,i-1u);
  if(mv_host_pending(d[mv_p(mv_other(port))+4u])!=0u) return true;
 }
 return false;
}
bool mv_host_ordered() {
 for(uint i=0u;i<s[S_HOST_COUNT];i++)
  if(s[S_HOST_RECORDS+i*MV_QUEUE_WORDS+3u]==MV_HOST_PENDING_ORDERED) return true;
 return false;
}
void mv_host_boundary() {
 s[S_MODE]=S_IDLE;d[H_HOST_COUNT]=0u;
 if(s[S_HOST_COUNT]>d[H_HOST_CAP]) {
  d[H_STATE]=MV_FAILED;d[H_ERROR]=MV_ERROR_CAPACITY;d[H_FAILED]++;return;
 }
 for(uint i=0u;i<s[S_HOST_COUNT];i++) {
  uint h=S_HOST_RECORDS+i*MV_QUEUE_WORDS,id=s[h],n=mv_n(id);
  if(id>=d[H_NODES] || d[n+2u]==0u || d[n]!=s[h+1u] || d[n+1u]!=s[h+2u]) {
   d[H_STATE]=MV_FAILED;d[H_ERROR]=MV_ERROR_RULE;d[H_FAILED]++;return;
  }
  for(uint j=0u;j<MV_QUEUE_WORDS;j++) d[d[H_HOST_OFF]+i*MV_QUEUE_WORDS+j]=s[h+j];
 }
 d[H_HOST_COUNT]=s[S_HOST_COUNT];d[H_STATE]=MV_BOUNDARY;d[H_ERROR]=MV_ERROR_UNSUPPORTED;
}
void mv_serial_begin() {
 d[H_DISPATCHES]++;d[H_STATE]=MV_YIELDED;
 d[H_QUEUED]=0u;d[H_DEFERRED]=0u;d[H_HOST_COUNT]=0u;
 mv_traversal_begin();
 s[S_ROOT]=mv_other(d[MV_ROFF+d[H_ROOT_INDEX]*MV_ROOT_WORDS]);
 s[S_USED]=1u;s[S_PENDING]=s[S_ROOT];s[S_BOUNDARY]=MV_NONE;s[S_MODE]=S_SCAN;
}
void mv_serial_boundary() {
 if(s[S_HOST_COUNT]!=0u) {mv_host_boundary();return;}
 uint boundary=s[S_BOUNDARY];s[S_MODE]=S_IDLE;
 if(boundary!=MV_NONE) {mv_native_boundary(boundary);return;}
 d[H_STATE]=MV_BOUNDARY;d[H_ERROR]=MV_ERROR_UNSUPPORTED;
}
bool mv_serial_independent() {
 if(s[S_HOST_COUNT]==0u) return false;
 /* JOIN_WAIT alone sets the current epoch's validated rooted-collector bit.
  * Enumerate one unresolved result at a time: no wider dependency stack and
  * no speculation into the collector function or an unused lambda body. */
 for(uint i=0u;i<d[H_NODES];i++) {
  uint n=mv_n(i);
  if(d[n+2u]==0u || d[n+4u]!=MV_OPERATION || d[mv_p(d[n+5u])+13u]!=(s[S_EPOCH]|1u)) continue;
  uint op=mv_op(d[n+17u]),count=d[op+1u]-1u;
  for(uint j=0u;j<count;j++) {
   uint port=mv_aux(n,j),incoming=mv_other(port);
   if((d[mv_p(incoming)+13u]&~1u)!=s[S_EPOCH] && !mv_ready(mv_value_at(port))) {
    s[S_PENDING]=incoming;s[S_USED]=1u;return true;
   }
  }
 }
 return false;
}
void mv_serial_scan() {
 if(s[S_MODE]!=S_SCAN) return;
 while(s[S_USED]!=0u || s[S_ERASER_CURSOR]!=0u || mv_serial_independent()) {
  uint eraser=mv_previous_eraser(s[S_ERASER_CURSOR]),incoming;
  if(eraser!=MV_NONE) {s[S_ERASER_CURSOR]=eraser;incoming=d[mv_n(eraser)+5u];}
  else {s[S_ERASER_CURSOR]=0u;if(s[S_USED]==0u) continue;incoming=s[S_PENDING+--s[S_USED]];}
  uint p=mv_p(incoming);
  if((d[p+13u]&~1u)==s[S_EPOCH]) continue;d[p+13u]=s[S_EPOCH];
  if(d[p+4u]==MV_NONE) continue;
  uint n=mv_n(d[p+4u]),wire=d[mv_p(d[n+5u])+5u],w=mv_w(wire);
  if(mv_host_pending(d[p+4u])!=0u) {s[S_BOUNDARY]=n;d[H_DEFERRED]=1u;continue;}
  /* Skip only a proved blocked leaf with no principal pair or auxiliary
   * sharing commutation. This executes no rule and publishes no result;
   * the coordinator executes mutations in the ordered serial rule phases. */
  uint peer=mv_p(mv_other(d[n+5u]));
  if(d[n+4u]>2u && (d[peer+4u]==MV_NONE || d[peer+6u]!=0u) && s[S_USED]<512u) {
   uint demand=mv_leaf_dependency(n);
   if(demand!=MV_NONE) {
    uint child=mv_p(mv_other(demand));
    bool sharing=d[child+4u]!=MV_NONE && d[child+6u]==0u
     && d[mv_n(d[child+4u])+4u]==0u && d[mv_n(d[child+4u])+11u]==0u;
    if(!sharing) {
     s[S_BOUNDARY]=n;s[S_PENDING+s[S_USED]++]=mv_other(demand);continue;
    }
   }
  }
  if(d[H_QCAP]==0u) {
   d[H_STATE]=MV_FAILED;d[H_ERROR]=MV_ERROR_CAPACITY;d[H_FAILED]++;s[S_MODE]=S_IDLE;return;
  }
  uint q=MV_QOFF;d[q]=wire;d[q+1u]=d[w];d[q+2u]=d[w+1u];d[q+3u]=MV_QUEUE_INFLIGHT;
  d[H_QUEUED]=1u;d[H_INFLIGHT]=1u;s[S_INCOMING]=incoming;s[S_NODE]=n;s[S_MODE]=S_MERGE;
  return;
 }
 mv_serial_boundary();
}
bool mv_serial_valid() {
 uint q=MV_QOFF,wire=d[q],n=s[S_NODE];
 if(wire<d[H_WIRES]) {
  uint w=mv_w(wire);
  if(d[w+2u]!=0u && d[w]==d[q+1u] && d[w+1u]==d[q+2u] && d[n+2u]!=0u
    && d[mv_p(d[n+5u])+5u]==wire) return true;
 }
 s[S_ACTION]=3u;s[S_MODE]=S_RESULT;return false;
}
void mv_serial_finish() {
 if(s[S_MODE]!=S_RESULT) return;
 uint n=s[S_NODE],incoming=s[S_INCOMING],principal=d[n+5u],pp=mv_p(principal);
 uint action=s[S_ACTION],q=MV_QOFF,used=s[S_USED];
 if(action==0u && (d[n+4u]>2u || (d[n+4u]==0u&&d[n+11u]!=0u))) {
  if(d[H_ERROR_NODE]!=MV_NONE) {
   if(used==512u) action=2u;else s[S_PENDING+used++]=mv_other(d[H_ERROR_NODE]);
  }
  s[S_BOUNDARY]=n;
 } else if(action==0u && d[n+4u]==1u) {
  if(incoming==principal && d[pp+7u]==0u) {if(incoming==s[S_ROOT]) action=4u;}
  else if(incoming==mv_aux(n,0u) && d[pp+7u]==1u) {
   if(used>510u) action=2u;
   else {s[S_PENDING+used++]=mv_other(mv_aux(n,1u));s[S_PENDING+used++]=mv_other(principal);}
  }
 } else if(action==0u && d[n+4u]==0u) {
  if(d[pp+7u]==1u) {
   if(used==512u) action=2u;else s[S_PENDING+used++]=mv_other(principal);
  } else {
   if(d[n+7u]>512u-used) action=2u;
   else for(uint i=d[n+7u];i!=0u;i--) s[S_PENDING+used++]=mv_other(mv_aux(n,i-1u));
  }
 }
 d[H_INFLIGHT]=0u;s[S_USED]=used;
 if(action==1u) {
  d[q+3u]=MV_QUEUE_COMPLETED;d[H_COMPLETED]++;d[H_STEPS]++;s[S_MODE]=S_IDLE;return;
 }
 if(action==2u || action==3u) {
  d[q+3u]=MV_QUEUE_FAILED;d[H_STATE]=MV_FAILED;d[H_ERROR]=action==2u?MV_ERROR_CAPACITY:MV_ERROR_RULE;
  d[H_ERROR_NODE]=(n-MV_NOFF)/MV_NODE_WORDS;d[H_FAILED]++;s[S_MODE]=S_IDLE;return;
 }
 d[q+3u]=MV_QUEUE_DEFERRED;d[H_DEFERRED]=1u;
 if(action==5u) {s[S_MODE]=S_IDLE;mv_native_boundary(n);return;}
 if(action==4u && incoming==s[S_ROOT]) {
  if(s[S_HOST_COUNT]!=0u) mv_host_boundary();
  else {d[H_STATE]=MV_QUIESCENT;s[S_MODE]=S_IDLE;}
  return;
 }
 s[S_MODE]=S_SCAN;
}
#endif
