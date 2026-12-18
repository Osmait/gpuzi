"""record.py PROGRAM OUTPUT.mkv direct|animated: resize a window over a plain backdrop and record it."""
import os,json,subprocess,time,sys,math,signal
exe,out,kind=sys.argv[1:4]
def hc(*a): return subprocess.run(["hyprctl",*a],capture_output=True,text=True).stdout
def clients(): return json.loads(hc("clients","-j"))
def others(*pids): return sorted((c["address"],c["at"],c["size"]) for c in clients() if c["pid"] not in pids)
before=others()
b=subprocess.Popen([os.path.join(os.path.dirname(os.path.abspath(__file__)),"backdrop")],stderr=subprocess.DEVNULL); p=r=None
try:
    time.sleep(0.9); bw=[c for c in clients() if c["pid"]==b.pid][0]
    hc("dispatch",f'hl.dsp.window.set_prop({{ window = "address:{bw["address"]}", prop = "opaque", value = "1" }})')
    p=subprocess.Popen([exe,"9","fifo","follow","1000"],stderr=subprocess.PIPE,text=True); time.sleep(1.1)
    w=[c for c in clients() if c["pid"]==p.pid][0]; a=w["address"]; assert w["floating"] and bw["floating"]
    if kind=="direct": hc("dispatch",f'hl.dsp.window.set_prop({{ window = "address:{a}", prop = "no_anim", value = "1" }})')
    x,y=bw["at"]; W,H=bw["size"]; g=f"{x+10},{y+10} {W-20}x{H-20}"
    r=subprocess.Popen(["wf-recorder","-y","-g",g,"-f",out,"-c","libx264","-p","preset=ultrafast","-p","crf=14","-x","yuv444p"],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
    time.sleep(0.6); t0=time.time(); n=0
    while time.time()-t0<5.5:
        t=(time.time()-t0)*(5 if kind=="direct" else 3)
        hc("dispatch",f'hl.dsp.window.resize({{ window = "address:{a}", x = {int(640+170*math.sin(t))}, y = {int(440+110*math.cos(1.7*t))} }})'); n+=1; time.sleep(0.004)
    r.send_signal(signal.SIGINT); r.wait(10); p.wait(8)
    print(out,"resizes",n,"area",g,*[l for l in p.stderr.read().splitlines() if l.startswith(("frames","vulkan"))],sep=" | ")
finally:
    for q in (r,p,b):
        if q and q.poll() is None: q.terminate(); q.wait(5)
time.sleep(0.5); print("others untouched",before==others())
