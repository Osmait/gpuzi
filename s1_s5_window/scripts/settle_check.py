"""One size jump at a time: how long until the edge frame is correct, and is it correct at rest."""
import json, subprocess, time, sys
import os
exe=os.path.join(os.path.dirname(os.path.abspath(__file__)),"../zig-out/bin/window")
def hc(*a): return subprocess.run(["hyprctl",*a],capture_output=True,text=True).stdout
def clients(): return json.loads(hc("clients","-j"))
def others(): return sorted((c["address"],c["at"],c["size"]) for c in clients() if p is None or c["pid"]!=p.pid)
p=None; before=others()
import sys
cmd=sys.argv[1:] or [exe,"20","fifo","demand","1000"]
p=subprocess.Popen(cmd,stderr=subprocess.DEVNULL); time.sleep(1.5)
def mine(): return [c for c in clients() if c["pid"]==p.pid][0]
w=mine(); a=w["address"]
def runs():
    """Capture exactly the window box; return edge thickness on the four sides."""
    c=mine(); (x,y),(sw,sh)=c["at"],c["size"]
    r=subprocess.run(["grim","-t","ppm","-g",f"{x},{y} {sw}x{sh}","-"],capture_output=True).stdout
    h=r.split(b"\n",3); W,H=map(int,h[1].split()); px=h[3]
    def m(x,y): i=(y*W+x)*3; return px[i]>150 and px[i+1]<110 and px[i+2]>150
    def t(f):
        n=0
        while n<min(W,H) and f(n): n+=1
        return n
    cy,cx=H//2,W//2
    return [t(lambda i:m(i,cy)),t(lambda i:m(W-1-i,cy)),t(lambda i:m(cx,i)),t(lambda i:m(cx,H-1-i))]
def ok(r): return all(abs(v-6)<=1 for v in r)
print("start",w["at"],w["size"],"floating",w["floating"])
if not w["floating"]: p.terminate(); raise SystemExit("tiled windows ignore the resize: nothing would be measured")
# Hyprland may animate a resize for about 600 ms, so "at rest" is judged only after it ends.
settled=[]; rest=0; n=0
sizes=[(400+(i*173)%380,300+(i*97)%280) for i in range(10)]
for x,y in sizes:
    t0=time.time(); hc("dispatch",f'hl.dsp.window.resize({{ window = "address:{a}", x = {x}, y = {y} }})')
    first=None
    while time.time()-t0<1.0:
        r=runs(); n+=1
        if ok(r) and first is None: first=(time.time()-t0)*1000
        if not ok(r): first=None
    if first is not None: settled.append(first)
    rest+=ok(runs())
settled.sort()
print("correct at rest",rest,"/",len(sizes),"; settled after ms",[round(v) for v in settled])
hc("dispatch",f'hl.dsp.window.close({{ window = "address:{a}" }})'); p.wait(3); print("others untouched",before==others())
