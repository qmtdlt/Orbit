// Orbit · press the pile until it stays flat. The same spring moves both wrists.
export const duration=5
const tau=2*Math.PI, round=v=>Math.round(v*100)/100
function ease(t,a,b){
 const f=Math.max(0,Math.min(1,(t-a)/(b-a)))
 return f*f*(3-2*f)
}
const hold=(t,a,b,c,d)=>ease(t,a,b)-ease(t,c,d)
const bump=(t,a,b,c)=>hold(t,a,b,b,c)
function pose(t){
 const first=hold(t,.42,.83,1.24,1.56)
 const second=hold(t,1.89,2.19,2.68,2.93)
 const third=hold(t,3.22,3.56,4.26,4.84)
 const push=.73*first+.85*second+third
 const recoil=bump(t,1.3,1.55,1.92)+bump(t,2.66,2.91,3.24)+.48*bump(t,4.55,4.8,5)
 const hit=bump(t,.68,.87,1.02)+bump(t,2.08,2.23,2.41)+bump(t,3.44,3.61,3.82)
 const effort=hold(t,3.61,3.72,4.1,4.22)
 const shiver=effort*Math.sin(t*tau*6)
 const h=69+27*push-5*recoil+1.6*hit+.8*shiver
 const hx=80-6*first+6*second-1.8*third+1.55*shiver+1.7*Math.sin(t*tau/5)
 const hy=35+18*push-5*recoil+4*hit+1.1*shiver+.8*Math.sin(t*tau*2/5)
 return {push,recoil,hit,shiver,h,hx,hy}
}
export function draw(t,small=false){
 t%=duration
 const {push,recoil,hit,shiver,h,hx,hy}=pose(t)
 const layers=[], w=small?4.8:4, detail=small?3.75:3
 const path=(d,stroke=w,fill='black',ink='white')=>layers.push({tag:'path',stroke,fill,ink,attrs:{d:d.flat().map(n=>typeof n==='number'?round(n):n).join(' ')}})
 const open=(d,width=detail)=>path(d,width,'none')
 const circle=(x,y,r,stroke)=>layers.push({tag:'circle',stroke,fill:'black',ink:'white',attrs:{cx:round(x),cy:round(y),r}})
 const sy=hy+19
 const ex=21-3*push,ey=80+24*push-10*recoil
 const side=(s,x,y)=>[80+s*x,y]
 // One continuous shoulder line. The elbows flare as the pile gets thinner.
 path(['M',ex-10,ey,'C',ex-11,sy+11,hx-39,sy-2,hx-18,sy-1,
       'L',hx+18,sy-1,'C',hx+39,sy-2,171-ex,sy+11,170-ex,ey,
       'Q',170-ex,ey+12,154-ex,ey+11,'L',105,87,55,87,ex+6,ey+11,
       'Q',ex-10,ey+12,ex-10,ey,'Z'])

 circle(hx,hy,25,small?5:4.35)
 // Offset sheets splay out at the edges. Keep a clean top surface under the palms.
 const width=40+3.5*push
 const at=(p)=>h+(118-h)*p
 path(['M',80-width+6,h+4,'L',80+width-6,h+4,80+width-6,117,80-width+6,117,'Z'],0,'black','black')
 const count=small?3:4
 for(let i=count-1;i>=0;i--){
  const q=i/count,y=at(q),z=at((i+1)/count)
  const dx=(i%2?1:-1)*(1.4+.6*push)+.7*shiver
  const x=80+dx, bulge=push*(i+1)*.46
  path(['M',x-width,y,'Q',x,y+bulge,x+width,y,
        'Q',x+width-3,(y+z)/2,x+width,z,
        'Q',x,z+bulge,x-width,z,'Q',x-width+3,(y+z)/2,x-width,y,'Z'],small?3.8:3.15)
 }
 for(const s of [-1,1]){
  const pos=31-6*push+s*shiver
  const G=(u,v)=>side(s,pos+u,h+v)
  const E=(u,v)=>side(s,80-ex+u,ey+v)
  // A soft sleeve rotates around the elbow. The flat part of the mitten sits on y=h.
  const sleeve=['M',G(9,-17),'C',G(17,-16),E(-6,-18),E(6,-10),
   'C',E(19,-1),E(6,17),E(-7,10),'Q',G(14,10),G(4,-1),'Q',G(10,-7),G(9,-17),'Z']
  path(sleeve,small?9:8,'black','black')
  path(sleeve)
  if(!small)open(['M',G(15,-15),'Q',G(16,-7),G(10,4)],2.9)
  const palm=['M',G(10,-16),'C',G(2,-20),G(-9,-21),G(-14,-12),
     'C',G(-19,-10),G(-18,0),G(-12,0),'L',G(5,0),'Q',G(11,-6),G(10,-16),'Z']
  path(palm)
  if(!small)open(['M',G(-14,-12),'Q',G(-10,-13),G(-7,-11)],2.75)
  const kick=hold(t,.72,.84,.91,1.09)+hold(t,2.08,2.18,2.3,2.44)+hold(t,3.45,3.56,3.74,3.88)
  for(const [x,y,dx,dy] of [[28,-15,7,-9],[34,-5,9,-2]]){
   open(['M',hx+s*x,hy+y,'l',s*dx*kick,dy*kick],kick*(small?4.7:3.65))
  }
 }
 path(['M',0,119,'H',160,'V',128,'H',0,'Z'],0,'black','black')
 open(['M',6,119,'H',155],small?4.6:3.8)
 return layers
}
