# Aluminum app icon glyph: a faceted crystal made of exactly 13 facets
# (Al = element 13; homage to Ferrite's faceted octahedron). No text.
import math
W=1024
# outer ring (z=0) and raised inner rhombus (table, z=H)
T=(512,96,0); UR=(742,300,0); R=(812,512,0); LR=(742,724,0)
B=(512,928,0); LL=(282,724,0); L=(212,512,0); UL=(282,300,0)
H=170
Kt=(512,330,H); Kr=(640,512,H); Kb=(512,694,H); Kl=(384,512,H)
quads=[(T,UR,R,Kt,Kr),(R,LR,B,Kr,Kb),(B,LL,L,Kb,Kl),(L,UL,T,Kl,Kt)]
facets=[]
for a,b,c,ka,kc in quads:
    facets += [(a,b,ka),(b,kc,ka),(b,c,kc)]
facets.append((Kt,Kr,Kb,Kl))
light=(-0.45,-0.75,0.55); n=math.sqrt(sum(x*x for x in light)); light=[x/n for x in light]
def normal(p):
    a,b,c=p[0],p[1],p[2]
    u=[b[i]-a[i] for i in range(3)]; v=[c[i]-a[i] for i in range(3)]
    nn=[u[1]*v[2]-u[2]*v[1],u[2]*v[0]-u[0]*v[2],u[0]*v[1]-u[1]*v[0]]
    if nn[2]<0: nn=[-x for x in nn]
    m=math.sqrt(sum(x*x for x in nn)); return [x/m for x in nn]
def mix(c1,c2,t): return tuple(round(c1[i]+(c2[i]-c1[i])*t) for i in range(3))
dark=(58,70,88); light_c=(250,252,255)
def hexc(c): return '#%02X%02X%02X'%c
out=[f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{W}" viewBox="0 0 {W} {W}"><defs>']
polys=[]
for i,f in enumerate(facets):
    nrm=normal(f); d=max(0,sum(nrm[k]*light[k] for k in range(3)))
    t=0.15+0.85*d**1.3
    c=mix(dark,light_c,t); c2=mix(dark,light_c,max(0,t-0.16))
    xs=[p[0] for p in f]; ys=[p[1] for p in f]
    pts=' '.join(f'{p[0]},{p[1]}' for p in f)
    polys.append(f'<polygon points="{pts}" fill="{hexc(c)}"/>')
out.append('</defs>'); out+=polys; out.append('</svg>')
open('crystal.svg','w').write('\n'.join(out))
print(len(facets),'facets')
