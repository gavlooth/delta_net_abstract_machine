void mv_batch(CX uint limit) {
 if(d[H_STATE]==MV_FAILED || d[H_STATE]==MV_CANCELLED || d[H_STATE]==MV_BOUNDARY) return;
 d[H_DISPATCHES]++;d[H_STATE]=MV_YIELDED;
 for(uint step=0u;step<limit;step++) {
  if(d[H_CANCEL]!=0u) {d[H_STATE]=MV_CANCELLED;return;}
  d[H_QUEUED]=0u;d[H_DEFERRED]=0u;d[H_HOST_COUNT]=0u;
  for(uint i=0u;i<d[H_PORTS];i++) d[mv_p(CA i)+13u]=0u;
  uint pending[512];uint used=0u;uint boundary=MV_NONE;
  uint root=mv_other(CA d[d[H_ROFF]+d[H_ROOT_INDEX]*MV_ROOT_WORDS]);
  pending[used++]=root;bool changed=false;
  /* Retire discarded subgraphs without evaluating their practical bodies. */
  for(uint i=0u;i<d[H_NODES];i++) {
   uint n=mv_n(CA i);if(d[n+2u]==0u || d[n+4u]!=2u) continue;
   uint p=d[n+5u],peer=mv_p(CA mv_other(CA p));
   if(d[peer+4u]==MV_NONE || d[peer+6u]!=0u) continue;
   if(used==512u) {d[H_STATE]=MV_FAILED;d[H_ERROR]=MV_ERROR_CAPACITY;d[H_FAILED]++;return;}
   pending[used++]=p;
  }
  while(used!=0u) {
   uint incoming=pending[--used],p=mv_p(CA incoming);
   if(d[p+13u]!=0u) continue;d[p+13u]=1u;
   if(d[p+4u]==MV_NONE) continue;
   uint n=mv_n(CA d[p+4u]),principal=d[n+5u],pp=mv_p(CA principal);
   uint peer=mv_p(CA mv_other(CA principal)),wire=d[pp+5u],w=mv_w(CA wire);
   if(d[H_QCAP]==0u) {d[H_STATE]=MV_FAILED;d[H_ERROR]=MV_ERROR_CAPACITY;d[H_FAILED]++;return;}
   uint q=d[H_QOFF];d[q]=wire;d[q+1u]=d[w];d[q+2u]=d[w+1u];d[q+3u]=MV_QUEUE_QUEUED;
   d[H_QUEUED]=1u;d[q+3u]=MV_QUEUE_INFLIGHT;d[H_INFLIGHT]=1u;
   uint action=mv_merge(CA n);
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
    d[H_ERROR_NODE]=(n-d[H_NOFF])/MV_NODE_WORDS;d[H_FAILED]++;return;
   }
   d[q+3u]=MV_QUEUE_DEFERRED;d[H_DEFERRED]=1u;
   if(action==4u && incoming==root) {d[H_STATE]=MV_QUIESCENT;return;}
  }
  if(!changed) {
   if(boundary!=MV_NONE) {
    if(d[H_HOST_CAP]==0u) {d[H_STATE]=MV_FAILED;d[H_ERROR]=MV_ERROR_CAPACITY;d[H_FAILED]++;return;}
    uint h=d[H_HOST_OFF];d[h]=(boundary-d[H_NOFF])/MV_NODE_WORDS;d[h+1u]=d[boundary];d[h+2u]=d[boundary+1u];d[h+3u]=MV_ERROR_UNSUPPORTED;d[H_HOST_COUNT]=1u;
   }
   d[H_STATE]=MV_BOUNDARY;d[H_ERROR]=MV_ERROR_UNSUPPORTED;return;
  }
 }
}
