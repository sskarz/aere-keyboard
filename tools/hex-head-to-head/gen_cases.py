import re,json,sys
src=open(sys.argv[1]).read()  # Hex's ios/HEXMobileTests/AutocorrectBenchmarkTests.swift
rows=["qwertyuiop","asdfghjkl","zxcvbnm"]; off=[0,0.5,1.5]
PX,PY=39.5*10,54*3  # points per unit
def centre(ch):
    for r,row in enumerate(rows):
        if ch in row: return ((off[r]+row.index(ch)+0.5)/10, (2*r+1)/6)
    return None
def taps_for(word,jx=lambda i:0,jy=lambda i:0):
    out=[]
    for i,ch in enumerate(word):
        c=centre(ch)
        if c is None: continue  # apostrophes etc: not typed on the letter page
        out.append((c[0]+jx(i)/PX, c[1]+jy(i)/PY))
    return out
def pairs(block):
    return re.findall(r'\("([^"]*)",\s*"([^"]*)",\s*"([^"]*)"\)',block)
b1=src[src.index("let typoPairs"):src.index("for pass in 0..<3")]
typo=pairs(b1)
def arr(name):
    i=src.index("let "+name+" = ["); j=src.index("]\n",i)
    return re.findall(r'"([^"]+)"',src[i:j])
clean=arr("commonCleanWords"); tail=arr("tailAndInflectedValidWords")
cases=[]
def add(kind,prefix,typed,expected_words,taps):
    t=[]; clock=0
    def tap(x,y):
        nonlocal clock; clock+=180; t.append({"x":[x],"y":[y],"t":[clock]})
    for w in prefix:
        for x,y in taps_for(w): tap(x,y)
        tap(0.5,1.25)
    for x,y in taps: tap(x,y)
    tap(0.5,1.25)
    cases.append({"source":kind,"session":str(len(cases)),"words":prefix+expected_words,"taps":t})
for pas in range(3):
    jit=[0,2.5,-2.5][pas]
    for prev,typed,exp in typo:
        add("typo",[prev] if prev else [],typed,exp.split(),taps_for(typed,lambda i,j=jit:j))
for pas in range(2):
    for w in clean:
        jx=(lambda i:0) if pas==0 else (lambda i:7.5 if i%2==0 else -7.5)
        jy=(lambda i:0) if pas==0 else (lambda i:5.5 if i%3==0 else -5.5)
        add("clean",["they","saw"],w,[w],taps_for(w,jx,jy))
for dx,dy in [(0,0),(13.2,4.0),(-13.2,-4.0),(12.5,-6.5)]:
    for k,w in enumerate(tail):
        add("clean-tail",["the"] if k%2==0 else ["with"],w,[w],taps_for(w,lambda i,dx=dx:dx if i==0 else 0,lambda i,dy=dy:dy if i==0 else 0))
json.dump({"sentences":cases},open(sys.argv[2] if len(sys.argv)>2 else "hex-cases.json","w"))
from collections import Counter
print(Counter(c["source"] for c in cases), len(typo), len(clean), len(tail))
