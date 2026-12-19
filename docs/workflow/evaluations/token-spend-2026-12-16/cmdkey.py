import re, shlex
SUB={'git','cargo','nix','backlog','gh','npm','podman','docker','jj'}
def seg_key(seg):
    toks=seg.strip().split()
    while toks and re.match(r'^[A-Z_][A-Z0-9_]*=', toks[0]): toks=toks[1:]
    if not toks: return '?'
    c=toks[0].split('/')[-1]
    rest=toks[1:]
    if c=='git':
        while rest and rest[0].startswith('-'):
            rest=rest[2:] if rest[0] in('-C','-c') else rest[1:]
        return 'git '+(rest[0] if rest else '')
    if c=='sed': return 'sed -i' if any(t.startswith('-i') for t in rest) else 'sed (read)'
    if c in SUB:
        r=[t for t in rest if not t.startswith('-')]
        return c+' '+(r[0] if r else '')
    if c=='python3' and '-' in rest[:3] or c=='python3' and any(t.startswith('<<') for t in rest): return 'python3 heredoc'
    return c
def bash_key(cmd):
    first=cmd.strip().splitlines()[0] if cmd.strip() else ''
    segs=re.split(r'\s*(?:&&|;|\|\|)\s*', first)
    pre=[]
    while segs and re.match(r'^(cd|export|source|set|S=|[A-Z_]+=\S+$)', segs[0].strip()):
        pre.append(segs[0].strip().split()[0].split('=')[0]+('' if not segs[0].strip().startswith('cd') else '')); segs=segs[1:]
    main=seg_key(segs[0].split('|')[0]) if segs else pre[-1] if pre else '?'
    return main + (' +chain' if len(segs)>1 else '') + (' | pipe' if segs and '|' in segs[0] else '')
