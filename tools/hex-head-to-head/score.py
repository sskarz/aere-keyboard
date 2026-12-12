import json,re,sys
def norm(w): return re.sub(r"[^a-z]","",w.lower())
def ed(a,b):
    d=list(range(len(b)+1))
    for i,x in enumerate(a,1):
        p=d[:]; d[0]=i
        for j,y in enumerate(b,1):
            d[j]=min(p[j]+1,d[j-1]+1,p[j-1]+(x!=y))
    return d[-1]
for name in ["aere-typed.json","hex-typed.json"]:
    s=json.load(open(name))["sentences"]
    words=err=pos=posr=0; sent_exact=0
    for x in s:
        ref=[norm(w) for w in x["intended"]]; out=[norm(w) for w in x["typed"]]
        words+=len(ref); err+=ed(out,ref)
        if len(out)==len(ref):
            pos+=len(ref); posr+=sum(a==b for a,b in zip(ref,out))
        sent_exact+= out==ref
    print(f"{name}: sentences={len(s)} words={words} WER={100*err/words:.2f}% sentences-exact={100*sent_exact/len(s):.1f}% positional-acc={100*posr/max(pos,1):.2f}% (aligned {pos})")
