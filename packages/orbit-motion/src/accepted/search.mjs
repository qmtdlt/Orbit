// 160 x 128 registration. Profile view, looking from the left down onto the paper.
export const duration=6
const ease=n=>{const f=Math.min(1,Math.max(n,0)); return f*f*(3-2*f)}
const step=(t,a,b)=>ease((t-a)/(b-a))
const beat=(t,a,b,c,d)=>step(t,a,b)-step(t,c,d)
const round=x=>Math.round(x*100)/100
const pi=Math.PI
function scan(t){
 t=(t+duration)%duration
 return 99+38*step(t,.36,2.16)+1.6*beat(t,2,2.17,2.17,2.32)
   -38*step(t,3.06,3.52)+6*step(t,3.52,3.74)
   +13*step(t,4.16,4.65)-19*step(t,4.84,5.76)
}
export function motion(t){
 const breath=Math.sin(t*2*pi/3+.4)
 const duck=beat(t,2.38,2.60,2.89,3.15)+.65*beat(t,3.77,3.96,4.10,4.30)
 const bounce=beat(t,2.60,2.73,2.73,2.87)-beat(t,3.08,3.24,3.24,3.53)
 const pause=beat(t,2.16,2.30,2.36,2.52)
 const row=beat(t,3.06,3.48,5.54,5.98)
 const lift=1-beat(t,0,.36,5.51,6)
 const tx=scan(t),ty=100+row*9
 const theta=(28+1.45*breath-.45*row+2*lift-3.4*duck)*pi/180
 const cy=73+row*2.2+2.8*duck+.72*breath-3.5*lift
 const cx=tx-(ty-cy)*Math.tan(theta)
 const c=Math.cos(theta),s=Math.sin(theta)
 // The lens normal runs from the reader through the glass and down to the current line.
 const lens=(u,v)=>[cx+u*c+v*s,cy-u*s+v*c]
 const gap=44-8.6*duck+2*bounce+1.4*pause-2.2*lift
 const [ex,ey]=lens(0,-gap)
 const x=ex+.55*(scan(t-.07)-tx),y=ey+.7*breath
 const [gx,gy]=lens(-46,0)
 const lean=scan(t-.14)-99
 const sx=34+.71*lean+5*duck
 const sy=62+.53*(y-32)
 return {cx,cy,lens,gx,gy,x,y,sx,sy,lean,duck,theta}
}
export function draw(t,small=false){
 const {lens:L,gx,gy,x,y,sx,sy,lean}=motion(t)
 const layers=[]
 const w=small?4.8:4.05, detail=small?3.8:3.1
 const path=(d,stroke=w,fill='black',ink='white')=>layers.push({tag:'path',stroke,fill,ink,attrs:{d:d.flat().map(v=>typeof v==='number'?round(v):v).join(' ')}})
 const open=(d,width=detail)=>path(d,width,'none')
 const dot=(x,y,r,stroke,fill='black',ink='white')=>layers.push({tag:'circle',stroke,fill,ink,attrs:{cx:round(x),cy:round(y),r:round(r)}})
 const S=(u,v)=>[sx+u,sy+v]
 // Back, far shoulder and collar.
 path(['M',9,118,'C',9,84,S(-18,-2),S(13,-8),'L',S(23,-5),
   'C',S(30,10),S(27,33),S(37,46),'L',S(34,49),53,118,'Z'])
 if(!small)open(['M',S(1,-5),'Q',S(11,6),S(26,2)])
 dot(x,y,25,small?5:4.35)
 // Paper in perspective. The reader sees the type from above.
 path(['M',62,115,'L',82,93,'H',136,'L',154,115,'Z'],small?3.85:3.2)
 if(!small){
  open(['M',85,100,'H',96,'M',101,100,'H',114,'M',119,100,'H',133,
   'M',79,107,'H',92,'M',97,107,'H',123,'M',128,107,'H',139],2.65)
 }else open(['M',86,104,'H',110,'M',119,104,'H',136],3.8)
 // Upper arm bends down to the elbow. Forearm follows the grip.
 const e=24+.44*lean
 // The sleeve runs from shoulder to elbow, then folds back up under the grip.
 const ax=gx-e,ay=gy-106
 const angle=Math.atan2(ay,ax)
 const ux=Math.cos(angle),uy=Math.sin(angle)
 const A=(u,v)=>[gx+u*ux-v*uy,gy+u*uy+v*ux]
 const E=(u,v)=>[e+u*ux-v*uy,106+u*uy+v*ux]
 path(['M',e-11,106,'C',e-12,94,S(-9,2),S(4,3),
   'Q',S(16,3),S(14,19),'L',e+10,108,'Q',e,120,e-11,106,'Z'])
 const cuff=['M',A(-9,-9),'Q',A(-6,0),A(-9,10),
   'C',A(-13,12),E(4,12),E(0,12),
   'C',E(-15,12),E(-14,-11),E(-1,-11),'Q',A(-14,-11),A(-9,-9),'Z']
 path(cuff)
 if(!small)open(['M',A(-14,-10),'Q',A(-12,1),A(-15,10)],2.8)
 // A foreshortened circular glass and a grip along its projected major axis.
 const handle=['M',L(-17,-4.4),'L',L(-51,-4.4),'Q',L(-57,0),L(-51,4.4),'L',L(-17,4.4),'Z']
 path(handle,small?10:8,'black','black')
 path(handle,small?4.55:3.6)
 path(['M',A(-8,-8),'C',A(-2,-13),A(11,-12),A(11,-2),
   'C',A(12,6),A(5,11),A(-8,9),'Q',A(-5,0),A(-8,-8),'Z'])
 if(!small)open(['M',A(10,-4),'Q',A(5,-6),A(1,-2)],2.85)
 function rim(u,v){
   return ['M',L(-u,0),'C',L(-u,-v*.552),L(-u*.552,-v),L(0,-v),
     'C',L(u*.552,-v),L(u,-v*.552),L(u,0),'C',L(u,v*.552),L(u*.552,v),L(0,v),
     'C',L(-u*.552,v),L(-u,v*.552),L(-u,0),'Z']
 }
 const radius=small?21:21.5,minor=small?13.6:13
 path(rim(radius,minor),small?10:8,'black','black')
 path(rim(radius,minor),small?5.1:4.4)
 open(['M',L(-11,-1),'Q',L(-7,-6),L(4,-6)],small?3.6:3)
 // Emphasis beats and a quick return.
 const accent=beat(t,2.14,2.27,2.48,2.65)+.76*beat(t,3.67,3.78,3.9,4)
 for(const [a,b,m,n] of [[30,-5,10,-3],[25,-17,6,-7]])
   open(['M',x+a,y+b,'l',m*accent,n*accent],accent*(small?4.75:3.7))
 const speed=beat(t,3.12,3.26,3.44,3.56)
 for(const [a,b,m] of [[31,-6,17],[35,4,10]])
   open(['M',x+a,y+b,'h',m*speed],speed*(small?3.8:3.1))
 open(['M',6,119,'H',155],small?4.6:3.8)
 return layers
}
