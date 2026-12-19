import json, os, sys, glob, time, collections
root=os.path.expanduser('~/.claude/projects'); since=time.time()-7*86400
T=collections.defaultdict(lambda: collections.Counter())
for p in glob.glob(root+'/*/**/*.jsonl', recursive=True):
    if os.path.getmtime(p)<since: continue
    proj=p[len(root)+1:].split('/')[0].replace('-home-cbarber-src-','')
    role='subagent' if '/subagents/' in p else 'main'
    seen=set()
    for line in open(p, errors='ignore'):
        try: r=json.loads(line)
        except: continue
        m=r.get('message') or {}
        u=m.get('usage') if isinstance(m,dict) else None
        if not u or r.get('type')!='assistant': continue
        k=m.get('id') or r.get('uuid')
        if k in seen: continue
        seen.add(k)
        c=T[(proj,role)]
        c['calls']+=1; c['in']+=u.get('input_tokens',0); c['out']+=u.get('output_tokens',0)
        c['cw']+=u.get('cache_creation_input_tokens',0); c['cr']+=u.get('cache_read_input_tokens',0)
print(f"{'project':28}{'role':10}{'calls':>7}{'in':>10}{'cache_w':>13}{'cache_r':>15}{'out':>11}")
for (p,r),c in sorted(T.items(), key=lambda x:-x[1]['cr']):
    print(f"{p:28}{r:10}{c['calls']:>7}{c['in']:>10,}{c['cw']:>13,}{c['cr']:>15,}{c['out']:>11,}")
