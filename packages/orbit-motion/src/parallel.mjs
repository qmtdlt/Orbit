// Orbit · three jobs, two hands. Six throws return each tile to its starting phase.
export const duration=5
const tau=Math.PI*2,round=v=>Math.round(v*100)/100
const interval=duration/6, flight=1.54, carry=3*interval-flight
function ease(t,a,b){
 const f=Math.max(0,Math.min(1,(t-a)/(b-a)))
 return f*f*(3-2*f)
}
const beat=(t,a,b,c,d)=>ease(t,a,b)-ease(t,c,d)
function arc(age,side){
 // The horizontal ease keeps the rising tile just outside the silhouette of the head.
 const u=age/flight
 const x=42+99*u+4.8*Math.sin(Math.PI*u)**2,y=12+56*(2*u-1)**2
 const angle=-.07+.2*Math.sin(tau*u)+.14*u
 return [80+side*(x-80),y,angle*side]
}
function palm(age,side){
 const u=age/carry
 return [80+side*(61-23*ease(u,.09,1)),68+7*Math.max(0,Math.sin(Math.PI*u))**.82,
          side*(.07-.14*Math.sin(Math.PI*u))]
}
export function draw(t,small=false){
 t=(t+.12)%duration
 const layers=[],w=small?4.7:4,detail=small?3.8:3.1
 const path=(d,stroke=w,fill='black',ink='white')=>layers.push({tag:'path',stroke,fill,ink,attrs:{d:d.flat().map(n=>typeof n==='number'?round(n):n).join(' ')}})
 const open=(d,width=detail)=>path(d,width,'none')
 const circle=(x,y,r,stroke)=>layers.push({tag:'circle',stroke,fill:'black',ink:'white',attrs:{cx:round(x),cy:round(y),r}})
 const hx=80+6.25*Math.sin(Math.PI*t/interval+1.24)
 const hy=66+1.7*Math.sin(tau*t/interval-.4)
 const sx=80+2*Math.sin(Math.PI*t/interval+.45),sy=hy+19
 path(['M',sx-40,119,'C',sx-43,sy+14,sx-31,sy-1,sx-12,sy-1,
       'L',sx+12,sy-1,'C',sx+31,sy-1,sx+43,sy+14,sx+40,119,'Z'])

 circle(hx,hy,25,small?5:4.35)
 for(const s of [-1,1]){
  // Catch on the outside, cushion the landing, then scoop toward the centre to throw.
  const age=(t-(s===1?0:interval)-flight+duration)%(2*interval)
  const exit=age-carry, empty=2*interval-carry
  const [x,y]=palm(Math.min(age,carry),s)
  const px=x+s*23*ease(exit,.05,empty)
  const py=y-7*beat(exit,0,.14,.15,.37)+7*beat(exit,.24,.53,.58,empty)
  const P=(u,v)=>[px+s*u,py+v]
  const e=30-4*(1-ease(age,.07,.83)+ease(exit,.08,empty)), z=105+(py-68)*.19
  const E=(u,v)=>[80+s*(80-e+u),z+v]
  // The upper arm and the cuff are separate so the palm can turn at release.
  path(['M',sx+s*21,sy+3,'C',sx+s*30,sy+7,E(-3,-13),E(3,-9),
       'Q',E(18,7),E(2,13),'Q',E(-22,15),sx+s*22,sy+20],w)
  const arm=['M',P(-8,20),'Q',P(0,24),P(10,19),
    'C',P(11,26),E(13,-4),E(11,4),'C',E(9,16),E(-10,15),E(-11,4),
    'Q',E(-12,0),P(-8,20),'Z']
  path(arm)
  if(!small)open(['M',P(-8,25),'Q',P(1,29),P(10,24)],2.8)
  const hand=['M',P(-8,20),'C',P(-9,16),P(-17,13),P(-13,8),
     'Q',P(-11,5),P(-6,9),'Q',P(0,12),P(8,8),
     'C',P(14,3),P(15,11),P(10,19),'Q',P(1,24),P(-8,20),'Z']
  path(hand)
  const snap=beat(exit,.015,.09,.16,.26)
  open(['M',P(-10,-5),'l',2*s*snap,-10*snap],snap*(small?4:3.2))
 }
 for(let i=0;i<3;i++){
  const cycle=(t-i*interval+duration)%duration,age=cycle%(3*interval)
  const side=(i%2?-1:1)*(cycle<3*interval?1:-1)
  const [cx,cy,a]=age<flight?arc(age,side):palm(age-flight,side)
  const c=Math.cos(a),s=Math.sin(a)
  const T=(u,v)=>[cx+.93*(u*c-v*s),cy+.93*(u*s+v*c)]
  const tile=['M',T(-4,-9),'L',T(4,-9),'Q',T(10,-9),T(10,-3),
   'L',T(10,3),'Q',T(10,9),T(4,9),'L',T(-4,9),'Q',T(-10,9),T(-10,3),
   'L',T(-10,-3),'Q',T(-10,-9),T(-4,-9),'Z']
  path(tile,small?7.7:6.75,'black','black')
  path(tile,small?4.2:3.45)
  if(!small)open(['M',T(-4,0),'L',T(-1.2,3),T(4,-3)],2.65)
 }
 path(['M',0,119,'H',160,'V',128,'H',0,'Z'],0,'black','black')
 open(['M',6,119,'H',155],small?4.6:3.8)
 return layers
}
