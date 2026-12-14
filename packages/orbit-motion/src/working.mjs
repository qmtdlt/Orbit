// The two wrists play staggered bursts with a short pause before the last key.
export const duration=5
const pi=Math.PI,round=n=>Math.round(n*100)/100
const ease=v=>v<=0?0:v>=1?1:v*v*(3-2*v)
const beat=(t,a,b,c,d)=>ease((t-a)/(b-a))-ease((t-c)/(d-c))
export function draw(t,small=false){
 t=(t%duration+duration)%duration
 const layers=[],w=small?4.8:4.05,detail=small?3.85:3.1
 const path=(d,stroke=w,fill='black',ink='white')=>layers.push({tag:'path',stroke,fill,ink,attrs:{d:d.flat().map(v=>typeof v==='number'?round(v):v).join(' ')}})
 const open=(d,width=detail)=>path(d,width,'none')
 const circle=(x,y,r,stroke)=>layers.push({tag:'circle',stroke,fill:'black',ink:'white',attrs:{cx:round(x),cy:round(y),r}})
 const burst=(strokes)=>strokes.reduce((v,k)=>v+beat(t,k-.11,k-.008,k+.025,k+.14),0)
 const near=burst([.2,.52,.84,1.16,1.72,2.05,2.36,2.72,3.04,3.4,4.32])
 const far=burst([.35,.68,1,1.31,1.55,1.88,2.2,2.54,2.88,3.22,3.55,4.58])
 const lean=.6*beat(t,.08,.76,1.22,1.54)+beat(t,1.68,3.12,3.57,3.97)
 const accent=beat(t,3.78,4.09,4.14,4.33)
 const push=beat(t,4.15,4.34,4.42,4.95)
 const bounce=Math.sin(4*pi*t/5)
 const x=49+12*lean-4*accent+12*push+.85*bounce
 const y=35+8*lean-4*accent+8.6*push+1.35*bounce+1.25*near
 const S=(u,v)=>[33+10*lean+6*push-3*accent+u,63+.45*(y-36)+v]
 const bx=103+2*Math.sin(t*2.4*pi),by=83+11.5*far+5*accent
 const ax=73+3*Math.sin(t*1.6*pi)+6*push,ay=83+11.5*near-12*accent
 // Body and far sleeve, projected behind the nearer hand.
 path(['M',9,119,'C',9,87,S(-17,-2),S(14,-8),'L',S(23,-6),
   'Q',S(33,6),S(37,23),'L',56,117,'Z'])
 path(['M',S(27,3),'Q',S(40,1),77,by+1,'L',bx-9,by-7,
  'L',bx-7,by+10,'Q',72,112,S(28,32),'Z'])
 if(!small)open(['M',S(1,-5),'Q',S(11,6),S(26,2)])
 circle(x,y,25,small?5:4.35)
 // The keyboard and screen turn towards the typist, with a slim rear lid showing.
 path(['M',54,106,'H',134,'L',131,114,'Q',130,118,124,118,'H',63,
    'Q',55,118,54,106,'Z'],small?4.5:3.8)
 path(['M',114,106,'L',136,46,'Q',137,42,142,43,'L',151,45,
   'Q',154,46,152,51,'L',133,106,'Z'],small?4.75:4)
 if(!small)open(['M',143,44,'L',121,106],2.7)
 const hand=(x,y,f)=>{
  const G=(u,v)=>[x+u,y+v]
  path(['M',G(-10,-7),'C',G(-7,-12),G(6,-11),G(10,-5),
    'Q',G(17,6+3*f),G(9,8+3*f),'Q',G(3,11),G(1,6),
    'Q',G(-4,11),G(-10,7),'Z'],small?4.65:3.8)
  if(!small)open(['M',G(1,6),'l',-1,-4],2.7)
 }
 hand(bx,by,far)
 const ex=31+7*lean+6*push,ey=106-3*lean-7*accent
 const a=Math.atan2(ay-ey,ax-ex),c=Math.cos(a),s=Math.sin(a)
 const A=(u,v)=>[ax+u*c-v*s,ay+u*s+v*c]
 const E=(u,v)=>[ex+u*c-v*s,ey+u*s+v*c]
 path(['M',ex-11,ey,'C',ex-12,ey-12,S(-14,2),S(2,3),
   'Q',S(17,2),S(15,17),'L',ex+11,ey,'Q',ex,ey+15,ex-11,ey,'Z'])
 path(['M',A(-7,-10),'Q',A(-4,0),A(-7,10),
   'C',A(-11,12),E(4,12),E(0,12),
   'C',E(-15,12),E(-14,-11),E(-1,-11),'Q',A(-11,-11),A(-7,-10),'Z'])
 if(!small)open(['M',A(-13,-10),'Q',A(-10,1),A(-13,10)],2.8)
 hand(ax,ay,near)
 // Brief key clicks and the last emphatic press.
 for(const [px,py,f] of [[103,67,far],[83,65,near*(1-lean)]]){
   open(['M',px+1,py,'l',5*f,-7*f],f*(small?4.2:3.4))
   if(!small)open(['M',px-5,py,'l',0,-5*f],2.6*f)
 }
 const pop=beat(t,4.26,4.35,4.46,4.66)
 for(const [u,v,m,n] of [[-29,-5,-9,-2],[-24,-16,-6,-8]])
   open(['M',x+u,y+v,'l',m*pop,n*pop],pop*(small?4.4:3.5))
 open(['M',6,119,'H',155],small?4.6:3.8)
 return layers
}
