from cmdkey import bash_key
# Attribute each API call's context growth (exact, from usage) to the tool results that arrived
# since the previous call, then charge it for every later call that re-reads it (carry).
import json, os, glob, time, collections, sys
root=os.path.expanduser('~/.claude/projects'); since=time.time()-7*86400
G=collections.Counter(); C=collections.Counter(); N=collections.Counter()
def key(name, inp, fp=''):
    if name=='Bash': return 'Bash: '+bash_key(inp.get('command',''))
    if name=='Read': return 'Read'+(os.path.splitext(inp.get('file_path',''))[1] or '')
    if name=='Skill': return 'Skill:'+str(inp.get('skill'))
    return name
for p in glob.glob(root+'/*/**/*.jsonl', recursive=True):
    if os.path.getmtime(p)<since: continue
    calls=[]; pending=[]; names={}; seen=set()
    for line in open(p, errors='ignore'):
        try: r=json.loads(line)
        except: continue
        m=r.get('message') or {}
        if not isinstance(m,dict): continue
        c=m.get('content')
        if isinstance(c,list):
            for b in c:
                if not isinstance(b,dict): continue
                if b.get('type')=='tool_use': names[b.get('id')]=key(b.get('name','?'), b.get('input') or {})
                if b.get('type')=='tool_result':
                    cc=b.get('content'); s=len(cc) if isinstance(cc,str) else len(json.dumps(cc))
                    pending.append((names.get(b.get('tool_use_id'),'?'), s))
        u=m.get('usage')
        if r.get('type')=='assistant' and u and m.get('id') not in seen:
            seen.add(m.get('id'))
            ctx=u.get('input_tokens',0)+u.get('cache_creation_input_tokens',0)+u.get('cache_read_input_tokens',0)
            calls.append((ctx, u.get('output_tokens',0), pending)); pending=[]
    # walk calls; carry = growth * later calls in same context (stop at compaction = ctx drop)
    for i in range(1,len(calls)):
        ctx,_,res=calls[i]; prev,pout,_=calls[i-1]
        grow=ctx-prev-pout
        if grow<=0 or not res: continue
        later=0
        for j in range(i+1,len(calls)):
            if calls[j][0] < ctx*0.7: break
            later+=1
        tot=sum(s for _,s in res) or 1
        for n,s in res:
            g=grow*s/tot; G[n]+=g; C[n]+=1.25*g+0.1*g*later; N[n]+=1
T=sum(C.values())
print(f"{'tool':26}{'n':>7}{'tokens added':>14}{'avg':>8}{'weighted carry':>16}{'share':>7}")
for k,v in C.most_common(30):
    print(f"{k:26}{N[k]:>7}{G[k]/1e6:>12.1f}M{G[k]/N[k]:>8.0f}{v/1e6:>14.1f}M{100*v/T:>6.1f}%")
print(f"total weighted carry {T/1e6:.0f}M")
