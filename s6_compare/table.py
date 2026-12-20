# table.py ROWS DIR:FRAMEWORK...: the median over the rounds of each step, one column per framework.
import json,sys,glob,statistics as st,os
rows=sys.argv[1]; cols=[a.split(":") for a in sys.argv[2:]]
steps=[("hover-row","latency","input_to_commit_p50"),("hover-nav","latency","input_to_commit_p50"),("click-sort","latency","input_to_commit_p50"),
("click-filter","latency","input_to_commit_p50"),("click-compare","latency","input_to_commit_p50"),("click-menu","latency","input_to_commit_p50"),
("key-type","latency","input_to_commit_p50"),("key-search","latency","input_to_commit_p50"),("page-messages","latency","input_to_commit_p50"),
("page-overview","latency","input_to_commit_p50"),("scroll","frame_cost","cpu_ms_per_frame"),("scroll-wheel","frame_cost","cpu_ms_per_frame"),
("scroll-fling","frame_cost","cpu_ms_per_frame"),("live","frame_cost","cpu_ms_per_frame"),("resize","resize","configure_to_commit_p50"),
("idle","resources","cpu_ms_per_s"),("idle","resources","pss_max"),("startup","startup","STARTUP")]
def val(f,an,m):
    try: d=json.load(open(f))
    except: return None
    if m=="STARTUP":
        v=[l["content_ms"] for l in d.get("launches",[]) if l.get("content_ms")]
        return st.median(v) if v else None
    for s in d.get("sections",[]):
        for x in s.get("metrics",[]):
            if x["name"]==m: return x["median"]
    return None
print("step".ljust(28)+"".join(c[1][:14].rjust(15) for c in cols))
for step,an,m in steps:
    line=(step+" "+m[:12]).ljust(28)
    for d,f in cols:
        v=[val(p,an,m) for p in glob.glob(f"{d}/**/{f}/app/{f}/144hz/{rows}/{step}.json",recursive=True)]
        v=[x for x in v if x is not None]
        if not v: line+="-".rjust(15); continue
        x=st.median(v); line+=(f"{x/2**20:.0f}M" if "pss" in m else f"{x:.2f}").rjust(15)+""
    print(line)
