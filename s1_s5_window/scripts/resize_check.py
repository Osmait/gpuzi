"""Resize only our window through Hyprland; measure the edge frame in captures.
Usage: resize_check.py fifo|mailbox follow|demand"""
import json, subprocess, time, threading, sys, math
import os
exe=os.path.join(os.path.dirname(os.path.abspath(__file__)),"../zig-out/bin/window")
def hc(*a): return subprocess.run(["hyprctl",*a],capture_output=True,text=True).stdout
def mine(pid):
    for c in json.loads(hc("clients","-j")):
        if c["pid"]==pid and c["class"]=="dev.trazo.s1": return c
def others(): return sorted((c["address"],c["at"],c["size"]) for c in json.loads(hc("clients","-j")) if p is None or c["pid"]!=p.pid)
p=None; before=others()
p=subprocess.Popen([exe,"9",*sys.argv[1:3],"1000"],stderr=subprocess.PIPE,text=True)
time.sleep(0.8); w=mine(p.pid); a=w["address"]; print("start",w["at"],w["size"],"floating",w["floating"])
if not w["floating"]: p.terminate(); raise SystemExit("tiled windows ignore the resize: nothing would be measured")
stop=False; n=0
def mover():
    global n
    while not stop:
        t=n*0.12
        x=int(560+220*math.sin(t)); y=int(420+160*math.cos(1.7*t))
        hc("dispatch",f'hl.dsp.window.resize({{ window = "address:{a}", x = {x}, y = {y} }})'); n+=1; time.sleep(0.008)
th=threading.Thread(target=mover); th.start()
m=[m for m in json.loads(hc("monitors","-j")) if m["id"]==w["monitor"]][0]
from collections import Counter
bad=Counter(); good=0; sizes=set()
t0=time.time(); k=0; bands=[]; cut=0
while time.time()-t0<6:
    r=subprocess.run(["grim","-t","ppm","-o",m["name"],"-"],capture_output=True).stdout
    h=r.split(b"\n",3); W,H=map(int,h[1].split()); px=h[3]
    def mag(x,y):
        i=(y*W+x)*3; return px[i]>150 and px[i+1]<110 and px[i+2]>150
    # rows/columns through the window centre
    w2=mine(p.pid); ox,oy=m["x"],m["y"]
    cx=w2["at"][0]-ox+w2["size"][0]//2; cy=w2["at"][1]-oy+w2["size"][1]//2
    def runs(f,n):
        out=[];s=None
        for i in range(n):
            v=f(i)
            if v and s is None: s=i
            if not v and s is not None: out.append((s,i-s)); s=None
        if s is not None: out.append((s,n-s))
        return out
    hr=runs(lambda i:mag(i,cy),W); vr=runs(lambda i:mag(cx,i),H)
    k+=1
    ok=len(hr)==2 and len(vr)==2 and all(abs(l-6)<=1 for _,l in hr+vr)
    if ok:
        good+=1; sizes.add((hr[1][0]+hr[1][1]-hr[0][0],vr[1][0]+vr[1][1]-vr[0][0]))
    elif len(hr)==2 and len(vr)==2: bands.append(max(hr[1][1],vr[1][1])-6)
    else: cut+=1
stop=True; th.join()
print("resizes",n,"captures",k,"good",good,"distinct sizes",len(sizes),"stretched",len(bands),"median px",sorted(bands)[len(bands)//2] if bands else 0,"max px",max(bands,default=0),"cut",cut)
for x,y in ((1,1),(20,20)):
    hc("dispatch",f'hl.dsp.window.resize({{ window = "address:{a}", x = {x}, y = {y} }})'); time.sleep(0.3); print("asked",x,y,"got",mine(p.pid)["size"])
hc("dispatch",f'hl.dsp.window.close({{ window = "address:{a}" }})'); t=time.time()
try: p.wait(3); print("closed in %.0f ms, exit %d"%((time.time()-t)*1000,p.returncode))
except subprocess.TimeoutExpired: print("did not close"); p.kill()
e=p.stderr.read().splitlines(); print(*[l for l in e if l.startswith(('frames','presented','vulkan','fail','error'))],sep=chr(10)); print("others untouched",before==others())
