import sys
from PIL import Image, ImageDraw, ImageFilter, ImageChops
N=1024; SS=2; W=N*SS
def catmull(pts, n=120):
    pts=[pts[0]]+pts+[pts[-1]]; out=[]
    for i in range(1,len(pts)-2):
        p0,p1,p2,p3=pts[i-1],pts[i],pts[i+1],pts[i+2]
        for k in range(n):
            t=k/n; t2=t*t; t3=t2*t
            out.append(tuple(0.5*((2*p1[j])+(-p0[j]+p2[j])*t+(2*p0[j]-5*p1[j]+4*p2[j]-p3[j])*t2+(-p0[j]+3*p1[j]-3*p2[j]+p3[j])*t3) for j in (0,1)))
    out.append(pts[-2]); return out
def stroke(draw, pts, r, fill):
    for x,y in catmull(pts):
        draw.ellipse(((x-r)*SS,(y-r)*SS,(x+r)*SS,(y+r)*SS),fill=fill)
bg=Image.new('RGB',(W,W),(0,0,0))
mask=Image.new('L',(W,W),0); ImageDraw.Draw(mask).ellipse((W*0.1,W*0.15,W*0.9,W*0.85),fill=255)
mask=mask.filter(ImageFilter.GaussianBlur(W*0.2))
bg=Image.composite(Image.new('RGB',(W,W),(12,30,16)),bg,mask)
n1,n2,n3=(300,430),(560,600),(800,490)
threads=[
 ([(-20,290),(130,330),n1,(430,350),(620,380),n3,(1044,440)],(184,255,154)),
 ([(-20,540),(140,500),n1,(430,560),n2,(690,520),n3,(1044,560)],(143,224,112)),
 ([(-20,780),(170,760),(400,700),n2,(690,560),n3,(1044,680)],(191,255,196)),
]
core=Image.new('RGB',(W,W),(0,0,0)); d=ImageDraw.Draw(core)
for pts,c in threads: stroke(d,pts,7,c)
for x,y in (n1,n2,n3):
    r=30; d.ellipse(((x-r)*SS,(y-r)*SS,(x+r)*SS,(y+r)*SS),fill=(232,255,236))
dim=lambda im,v: ImageChops.multiply(im,Image.new('RGB',(W,W),(v,v,v)))
img=ImageChops.add(bg,dim(core.filter(ImageFilter.GaussianBlur(90*SS)),200))
img=ImageChops.add(img,core.filter(ImageFilter.GaussianBlur(26*SS)))
img=ImageChops.add(img,core)
img.resize((N,N),Image.LANCZOS).save(sys.argv[1])
