import json,glob,os,time,collections,re,sys,statistics as st
sys.path.insert(0,os.path.dirname(__file__)); from cmdkey import bash_key
root=os.path.expanduser('~/.claude/projects'); since=time.time()-7*86400
def role(d):
    d=d.lower()
    if 'review' in d: return 're-review' if re.search(r're-review|round [2-9]|\br[2-9]\b|final',d) else 'review'
    if re.search(r'implement|fix|correction',d): return 'implement'
    if 'research' in d: return 'research'
    return 'other'
runs=[]
for meta in glob.glob(root+'/*/*/subagents/*.meta.json'):
    p=meta[:-10]+'.jsonl'
    if not os.path.exists(p) or os.path.getmtime(p)<since: continue
    d=json.load(open(meta)); desc=d.get('description','')
    proj=meta[len(root)+1:].split('/')[0].replace('-home-cbarber-src-','')
    seen=set(); calls=[]; names={}; tools=collections.Counter(); first=None
    for line in open(p,errors='ignore'):
        try: r=json.loads(line)
        except: continue
        m=r.get('message') or {}
        if not isinstance(m,dict): continue
        c=m.get('content')
        if isinstance(c,list):
            for b in c:
                if not isinstance(b,dict): continue
                if b.get('type')=='tool_use':
                    i=b.get('input') or {}
                    names[b['id']]=('Bash: '+bash_key(i.get('command',''))) if b['name']=='Bash' else b['name']
                if b.get('type')=='tool_result': tools[names.get(b.get('tool_use_id'),'?')]+=1
        u=m.get('usage')
        if r.get('type')=='assistant' and u and m.get('id') not in seen:
            seen.add(m.get('id'))
            cw=u.get('cache_creation_input_tokens',0); cr=u.get('cache_read_input_tokens',0); i=u.get('input_tokens',0); o=u.get('output_tokens',0)
            calls.append((cw+cr+i, i+1.25*cw+0.1*cr+5*o, o))
    if not calls: continue
    runs.append(dict(proj=proj,desc=desc,role=role(desc),n=len(calls),cost=sum(c[1] for c in calls),
        start=calls[0][0],peak=max(c[0] for c in calls),out=sum(c[2] for c in calls),tools=tools))
json.dump(runs,open(os.path.join(os.path.dirname(__file__),'runs.json'),'w'))
tot=sum(r['cost'] for r in runs)
print(f"subagent runs: {len(runs)}, weighted {tot/1e6:.0f}M\n")
print(f"{'role':10}{'runs':>5}{'share':>7}{'median':>9}{'p90':>8}{'max':>8}{'turns med':>10}{'start ctx':>10}{'peak ctx':>9}")
by=collections.defaultdict(list)
for r in runs: by[r['role']].append(r)
for k,v in sorted(by.items(),key=lambda x:-sum(r['cost'] for r in x[1])):
    cs=sorted(r['cost'] for r in v); q=lambda a,f:a[min(len(a)-1,int(f*len(a)))]
    print(f"{k:10}{len(v):>5}{100*sum(cs)/tot:>6.0f}%{st.median(cs)/1e6:>8.2f}M{q(cs,.9)/1e6:>7.2f}M{cs[-1]/1e6:>7.2f}M"
          f"{st.median(r['n'] for r in v):>10.0f}{st.median(r['start'] for r in v)/1e3:>9.0f}k{st.median(r['peak'] for r in v)/1e3:>8.0f}k")
print("\ntop 12 runs:")
for r in sorted(runs,key=lambda r:-r['cost'])[:12]:
    print(f"  {r['cost']/1e6:5.1f}M {r['n']:4} turns peak {r['peak']/1e3:4.0f}k  {r['proj'][:10]:10} {r['role']:9} {r['desc'][:45]}")
