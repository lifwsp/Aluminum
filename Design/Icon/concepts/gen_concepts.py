# Three aluminium-native "13" concepts. Each writes <name>/layer-N.png (1024 RGBA).
import math, os, numpy as np
from PIL import Image, ImageDraw
W=1024; SS=4; C=512.0
rng=np.random.default_rng(13)
yy,xx=np.mgrid[0:W,0:W].astype(np.float32)+0.5
dx,dy=xx-C,yy-C; R=np.hypot(dx,dy); TH=np.arctan2(dy,dx)
noise=np.convolve(rng.normal(0,1,6000),np.ones(3)/3,'same').astype(np.float32)
LA=math.atan2(-0.75,-0.45)
def spun(base,strength=0.28):
    an=(0.5+0.5*np.cos(2*(TH-LA-math.pi/2)))**3
    v=base+an*strength+noise[np.clip((R*3).astype(int),0,5999)]*0.04
    return v
def brushed(base,y0=0):
    # horizontal (linear) brushing
    v=base+noise[np.clip((yy*4).astype(int),0,5999)]*0.035+rng.normal(0,0.012,(W,W)).astype(np.float32)
    return v
def mask(poly=None,ellipse=None,rr=None):
    m=Image.new('L',(W*SS,W*SS),0); d=ImageDraw.Draw(m)
    if poly: d.polygon([(x*SS,y*SS) for x,y in poly],fill=255)
    if ellipse: d.ellipse([c*SS for c in ellipse],fill=255)
    if rr: d.rounded_rectangle([c*SS for c in rr[0]],radius=rr[1]*SS,fill=255)
    return m.resize((W,W),Image.LANCZOS)
def save(v,m,path,tint=(0.965,0.985,1.0)):
    v=np.clip(v,0,1); rgb=(np.stack([v*tint[0],v*tint[1],v*tint[2]],-1)*255).astype(np.uint8)
    im=Image.fromarray(rgb,'RGB').convert('RGBA'); im.putalpha(m); im.save(path)
def ngon(n,r,rot=-math.pi/2,cx=C,cy=C):
    return [(cx+r*math.cos(rot+2*math.pi*k/n),cy+r*math.sin(rot+2*math.pi*k/n)) for k in range(n)]

# A: lathe-turned disc with 13 machined rings (13 concentric layers, stepped like a turned part)
os.makedirs('A-rings',exist_ok=True)
for k in range(13):
    r=380-k*26
    m=mask(ellipse=[C-r,C-r,C+r,C+r])
    # each step: a thin bevel ring at its edge (bright top-left / dark bottom-right)
    edge=np.clip(1-(r-R)/10,0,1)*np.cos(TH-LA)*0.18
    base=0.50+0.02*k
    save(spun(base)+edge,m,f'A-rings/layer-{k}.png')

# B: extruded heatsink / document — 13 brushed fins, ragged right like lines of text
os.makedirs('B-fins',exist_ok=True)
lens=[1.0,0.86,0.94,0.62,1.0,0.90,0.78,0.97,0.55,1.0,0.88,0.93,0.70]
top,h,gap=170,40,14
for k in range(13):
    y=top+k*(h+gap); x0=230; x1=x0+(794-230)*lens[k]
    m=mask(rr=([x0,y,x1,y+h],h/2))
    v=brushed(0.62)+0.18*np.clip(1-(yy-y)/h,0,1)**2-0.10*np.clip((yy-y)/h,0,1)**3
    save(v,m,f'B-fins/layer-{k}.png')

# C: tridecagon (13-gon) bezel — 13 diamond-cut chamfer facets around a spun face
os.makedirs('C-tridecagon',exist_ok=True)
outer=ngon(13,392); inner=ngon(13,300)
for k in range(13):
    a,b=outer[k],outer[(k+1)%13]; c,d=inner[(k+1)%13],inner[k]
    mid=-math.pi/2+2*math.pi*(k+0.5)/13
    lit=0.5+0.5*math.cos(mid-LA)   # facet facing the light is bright
    v=np.full((W,W),0.30+0.60*lit,np.float32)+noise[np.clip((R*3).astype(int),0,5999)]*0.02
    save(v,mask(poly=[a,b,c,d]),f'C-tridecagon/layer-{k}.png')
save(spun(0.56),mask(poly=inner),'C-tridecagon/layer-13.png')
print('done')
