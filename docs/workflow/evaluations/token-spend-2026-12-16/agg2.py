import json, os, glob, time, collections
root=os.path.expanduser('~/.claude/projects'); since=time.time()-7*86400
W=collections.Counter(); M=collections.Counter(); TR=collections.Counter(); TRn=collections.Counter(); AT=collections.Counter()
def w(u): return u.get('input_tokens',0)+1.25*u.get('cache_creation_input_tokens',0)+0.1*u.get('cache_read_input_tokens',0)+5*u.get('output_tokens',0)
for p in glob.glob(root+'/*/**/*.jsonl', recursive=True):
    if os.path.getmtime(p)<since: continue
    proj=p[len(root)+1:].split('/')[0].replace('-home-cbarber-src-','')
    sub='/subagents/' in p
    atype='main'
    if sub:
        meta=p[:-6]+'.meta.json'
        try: atype=json.load(open(meta)).get('agentType','sub?')
        except: atype='sub?'
    seen=set(); names={}
    for line in open(p, errors='ignore'):
        try: r=json.loads(line)
        except: continue
        m=r.get('message') or {}
        if not isinstance(m,dict): continue
        cont=m.get('content')
        if isinstance(cont,list):
            for b in cont:
                if not isinstance(b,dict): continue
                if b.get('type')=='tool_use':
                    n=b.get('name','?')
                    if n=='Bash': n='Bash:'+(b.get('input',{}).get('command','').split() or ['?'])[0][:20]
                    if n=='Skill': n='Skill:'+str(b.get('input',{}).get('skill'))
                    names[b.get('id')]=n
                elif b.get('type')=='tool_result':
                    c=b.get('content'); s=len(json.dumps(c)) if not isinstance(c,str) else len(c)
                    n=names.get(b.get('tool_use_id'),'?'); TR[n]+=s; TRn[n]+=1
        u=m.get('usage')
        if not u or r.get('type')!='assistant': continue
        k=m.get('id') or r.get('uuid')
        if k in seen: continue
        seen.add(k); x=w(u)
        W[(proj,'sub' if sub else 'main')]+=x; M[m.get('model','?')]+=x; AT[atype]+=x
tot=sum(W.values())
print('weighted input-equivalent tokens (in + 1.25*cw + 0.1*cr + 5*out), last 7d, total %.0fM'%(tot/1e6))
for k,v in W.most_common(10): print(f'  {k[0][:26]:26} {k[1]:5} {v/1e6:7.1f}M {100*v/tot:5.1f}%')
print('by model:'); [print(f'  {k:30} {100*v/tot:5.1f}%') for k,v in M.most_common(5)]
print('by agent type:'); [print(f'  {k:30} {100*v/tot:5.1f}%') for k,v in AT.most_common(8)]
print('tool_result chars by tool (top 15):')
for k,v in TR.most_common(15): print(f'  {k:34} {v/1e6:6.1f}M chars  n={TRn[k]:6}  avg={v//TRn[k]:6}')
