"""Window = what is not backdrop green. Then: is its content there, and how thick is each edge?"""
import subprocess,sys
import numpy as np
f=sys.argv[1]; W,H,C=1480,920,1200
p=subprocess.Popen(["ffmpeg","-v","error","-threads","2","-i",f,"-fps_mode","passthrough","-vf",f"crop={C}:{H}:0:0","-f","rawvideo","-pix_fmt","rgb24","-"],stdout=subprocess.PIPE)
E=[];S=[];box=[];skip=0
def run(v):
    i=np.flatnonzero(~v); return int(i[0]) if len(i) else len(v)
while True:
    b=p.stdout.read(C*H*3)
    if len(b)<C*H*3: break
    a=np.frombuffer(b,np.uint8).reshape(H,C,3).astype(np.int16)
    r,g,bl=a[...,0],a[...,1],a[...,2]
    w=~((g>60)&(r*3<g)&(bl*3<g))
    X=np.flatnonzero(w.mean(0)>.2); Y=np.flatnonzero(w.mean(1)>.2)
    if not len(X) or not len(Y) or X[-1]>=C-3 or X[0]<3: skip+=1; continue
    x0,x1,y0,y1=X[0],X[-1],Y[0],Y[-1]; q=a[y0:y1+1,x0:x1+1]
    m=(q[...,0]-q[...,1]>60)&(q[...,2]-q[...,1]>60)
    h=m[40:-40].mean(0)>.6; v=m[:,40:-40].mean(1)>.6
    # up to 2 px at the rim can be blended with the backdrop
    far=lambda z:max(run(z[k:]) for k in (0,1,2))
    E.append((far(h),far(v),far(h[::-1]),far(v[::-1]))); box.append((x0,y0,x1,y1))
    mid=q[40:-40,40:-40]; S.append(mid.std(axis=(0,1)).mean())
E=np.array(E);S=np.array(S);box=np.array(box);n=len(E)
med=np.array([np.median(S[max(0,i-4):i+5]) for i in range(n)]); lost=np.flatnonzero(S<.5*med)
near,fr=E[:,:2],E[:,2:]
cut=(fr<4).any(1); st=(fr>8).any(1); sz=box[:,2:]-box[:,:2]
print(f"{f:19} frames {n} (skipped {skip}) content lost {len(lost)}{' at '+str(lost[:5].tolist()) if len(lost) else ''} | near edges wrong {((near<4)|(near>8)).any(1).mean()*100:.0f}% | far edges: exact {(~cut&~st).mean()*100:.0f}% stretched {st.mean()*100:.0f}% cut {cut.mean()*100:.0f}% | extra px p50 {np.median(np.maximum(fr.max(1)-6,0)):.0f} p99 {np.percentile(fr.max(1)-6,99):.0f} max {fr.max()-6} | cut/uncut changes per s {np.sum(cut[1:]!=cut[:-1])/(n/160):.0f} | size {sz.min(0)}..{sz.max(0)}")
