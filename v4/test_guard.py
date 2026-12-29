import sys; sys.path.insert(0, __file__.rsplit('/',1)[0])
from guard import Guard, Sample

def run(samples):
    g = Guard(); out=[]
    for i,s in enumerate(samples): out.append(g.step(s, now=i*5.0))
    return g,out

# healthy stays healthy, no switch
g,out = run([Sample(185,210)]*12)
assert g.state=="HEALTHY" and not g.switches, out
# peak degradation triggers rotate/fallback
g,out = run([Sample(185,210)]*3+[Sample(500,2000)]*9)
assert g.state in ("DEGRADING","CONGESTED") and g.switches, out
# blackhole: 3 timeouts -> DEAD DI=100 fast-fail
g,out = run([Sample(185,210)]*2+[Sample(None)]*3)
assert out[-1]==(100.0,"DEAD","kill-connections+switch-slot"), out
# cooldown prevents flap
g=Guard(); g.step(Sample(500,2000),now=0)
a=g.step(Sample(185,210),now=5); b=g.step(Sample(500,2000),now=10)
assert b[2]=="cooldown-hold", (a,b)
print("guard tests 4/4 PASS")
