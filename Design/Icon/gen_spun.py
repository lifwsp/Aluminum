# Spun-metal (concentric brushed) texture for each of the 13 crystal facets.
# Writes spun/layer-N.png (1024x1024 RGBA, transparent outside the facet).
import math, os, numpy as np
from PIL import Image, ImageDraw
exec(open('gen_glyph.py').read().split("light=(")[0])  # reuse facet geometry
W=1024; SS=4
rng=np.random.default_rng(13)
os.makedirs('spun',exist_ok=True)
L=np.array([-0.45,-0.75,0.55]); L/=np.linalg.norm(L)
def normal(f):
    a,b,c=[np.array(p,float) for p in f[:3]]
    n=np.cross(b-a,c-a); n=n if n[2]>0 else -n; return n/np.linalg.norm(n)
yy,xx=np.mgrid[0:W,0:W].astype(np.float32)+0.5
# groove profile: random per-radius noise (fine rings), shared look
ring_noise=rng.normal(0,1,4000).astype(np.float32)
ring_noise=np.convolve(ring_noise,np.ones(3)/3,'same')
light_ang=math.atan2(L[1],L[0])
for i,f in enumerate(facets):
    n=normal(f); d=max(0.0,float(n@L)); base=0.52+0.18*d**1.2
    cx,cy=512.0,512.0  # one shared spin centre for the whole crystal
    dx,dy=xx-cx,yy-cy; r=np.hypot(dx,dy); th=np.arctan2(dy,dx)
    # anisotropic highlight: bright bands perpendicular to the light direction (bow-tie)
    off=0.0
    aniso=0.5+0.5*np.cos(2*(th-light_ang-math.pi/2+off*0.2))
    aniso=aniso**3
    grooves=ring_noise[np.clip((r*3.0).astype(int),0,3999)]*0.045
    fine=np.sin(r*1.9+ring_noise[np.clip((r*0.5).astype(int),0,3999)]*2)*0.02
    v=base*0.85+aniso*0.30+grooves+fine
    v+=0.04*(1-np.clip(r/420,0,1))  # soft hub glow
    v=np.clip(v,0,1)
    tint=np.stack([v*0.965,v*0.985,v*1.0],-1)  # cool aluminium tint
    rgb=(np.clip(tint,0,1)*255).astype(np.uint8)
    m=Image.new('L',(W*SS,W*SS),0)
    ImageDraw.Draw(m).polygon([(p[0]*SS,p[1]*SS) for p in f],fill=255)
    m=m.resize((W,W),Image.LANCZOS)
    img=Image.fromarray(rgb,'RGB').convert('RGBA'); img.putalpha(m)
    img.save(f'spun/layer-{i}.png')
# flat composite for quick look
comp=Image.new('RGBA',(W,W),(255,255,255,255))
for i in range(len(facets)): comp.alpha_composite(Image.open(f'spun/layer-{i}.png'))
comp.save('spun/composite.png'); print('ok',len(facets))
