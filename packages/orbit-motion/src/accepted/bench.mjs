// 160 × 128. The work surface is at y=119, the top of the workpiece is at y=104.
export const duration=6
const tau=2*Math.PI
const rad=deg=>deg*Math.PI/180
const round=n=>Math.round(n*100)/100
const ease=v=>v<=0?0:v>=1?1:v*v*(3-2*v)
const pulse=(t,a,b,c,d)=>ease((t-a)/(b-a))-ease((t-c)/(d-c))
const blows=[[.66,.75],[1.38,1],[3.64,.78],[4.48,1]]
const arc=(cx,cy,angle)=>{
  const sn=Math.sin(rad(angle)),cs=Math.cos(rad(angle))
  return (x,y)=>[cx+x*cs-y*sn,cy+x*sn+y*cs]
}
function pose(t){
  const breath=Math.sin(t*tau/3+.08)
  const turn=pulse(t,1.77,2.21,2.27,2.53)+.75*pulse(t,4.93,5.20,5.26,5.55)
  const crank=pulse(t,2.28,2.56,2.63,3.13)+.9*pulse(t,5.28,5.55,5.64,5.96)
  let cock=0,down=0,rebound=0,nod=0,ring=0,hit=0,streak=0
  for(const [at,power] of blows){
    const d=t-at
    cock+=power*pulse(d,-.58,-.29,-.245,-.09)
    const v=(d+.245)/.245
    const attack=v<=0?0:v>=1?1:v**1.68
    down+=attack-ease((d-.055)/.34)
    rebound+=power*pulse(d,.02,.14,.14,.30)
    nod+=power*pulse(d,-.17,.055,.055,.34)
    ring+=power*(pulse(d,-.03,.06,.06,.17)-.48*pulse(d,.16,.225,.225,.33))
    hit+=power*pulse(d,-.045,.012,.11,.26)
    streak+=power*pulse(d,-.19,-.109,-.062,-.005)
  }
  const wx=101,wy=106
  const wrench=arc(wx,wy,30+1.2*breath-5.5*turn+7.4*crank+1.3*ring)
  const [rx,ry]=wrench(0,-34)
  const rest=-1+2.4*breath-10*cock+2*turn
  const hammerAngle=rest*(1-down)+90*down-10*rebound
  const swing=Math.max(0,Math.sin(2*rad(hammerAngle)))
  const fraction=Math.max(0,hammerAngle/90)
  const hx=(30+1.05*breath+1.5*cock)*(1-fraction)+39*fraction-14.5*swing
  const hy=(69.5+1.3*breath-8*cock+2.5*turn)*(1-fraction)+89*fraction+6.8*swing
  const hammer=arc(hx,hy,hammerAngle)
  const x=82+1*breath-1.2*cock+2.1*nod-2.7*turn+1.85*crank+.8*swing
  const y=35+1.1*breath-2.8*cock+4.6*nod+2.6*turn+1.5*crank
  return {x,y,hx,hy,rx,ry,hammer,wrench,hit,streak,swing,cock,fraction,crank,turn}
}
export function draw(t,small=false){
  const {x,y,hx,hy,rx,ry,hammer:H,wrench:W,hit,streak,swing,cock,fraction,crank,turn}=pose(t)
  const layers=[]
  const line=small?4.65:3.85, detail=small?4.0:3
  const path=(d,stroke=line,fill='black',ink='white')=>layers.push({tag:'path',stroke,fill,ink,attrs:{d:d.flat().map(v=>typeof v==='number'?round(v):v).join(' ')}})
  const open=(d,w=detail)=>path(d,w,'none')
  const circle=(cx,cy,r,stroke=line,fill='black')=>layers.push({tag:'circle',stroke,fill,ink:stroke?'white':'none',attrs:{cx:round(cx),cy:round(cy),r:round(r)}})
  const s=(a,b)=>[a+.56*(x-82),b+.6*(y-35)]
  const f=(u,v)=>[rx+u,ry+v]
  // The shoulder line and neckline follow the round head, as in the thinking pose.
  path(['M',s(35,86),'C',s(37,70),s(42,63),s(55,59),'Q',s(81,51),s(106,59),
    'C',s(126,65),137,84,139,101,'Q',139,117,128,118,'H',43,
    'Q',22,118,s(35,86),'Z'])
  if(!small)open(['M',s(52,88),'Q',s(53,99),51,117],line)
  if(!small) open(['M',s(62,57),'C',s(67,71),s(93,72),s(99,57)])
  circle(x,y,25,small?5:4.3)
  // The far arm bends into the wrench grip.
  const elbowX=134+crank*2-turn*2
  path(['M',f(-4,12),'Q',f(4,1),f(11,2),
    'C',elbowX+11,91,elbowX+12,112,elbowX+2,116,
    'C',elbowX-13,123,elbowX-21,100,f(-4,12),'Z'])
  if(!small)open(['M',f(0,19),'Q',f(5,9),f(17,8)])
  // The elbow comes forward before the blow and follows through after impact.
  const ey=103-9*cock+3*fraction
  const a=29*fraction**3-24*swing-3*cock
  const g=arc(hx,hy,a)
  const d=(ey-hy)/Math.cos(rad(a))
  const forearm=['M',g(-12,8),'Q',g(0,5),g(12,8),
    'C',g(12,14),g(14,d-7),g(13,d),
    'C',g(11,d+16),g(-12,d+16),g(-13,d),'Q',g(-14,d-4),g(-12,8),'Z']
  path(forearm,small?9.5:8,'black','black')
  path(forearm)
  if(!small)open(['M',g(-12,15),'Q',g(0,12),g(12,15)],2.8)
  // A compact block keeps the striking face and the pivot visibly separate.
  path(['M',59,118,'V',110,'Q',59,104,65,104,'H',104,'Q',112,104,112,110,'V',118])
  // Open-end spanner. Its lower ring is anchored to the fastener.
  const spanner=['M',W(-5,-6),'L',W(-5,-53),
    'C',W(-16,-59),W(-19,-71),W(-8,-79),
    'Q',W(-6,-80),W(-6,-77),'L',W(-6,-67),W(0,-63),W(6,-67),W(6,-77),
    'Q',W(6,-80),W(8,-79),'C',W(19,-71),W(16,-59),W(5,-53),
    'L',W(5,-6),'Z']
  path(spanner,small?11:9.9,'black','black')
  path(spanner,small?4.3:3.7)
  circle(101,106,8.2,small?4.5:3.75)
  if(!small)circle(101,106,2.65,0,'white')
  const rightFist=['M',f(-5,11),'C',f(-15,7),f(-15,-9),f(-6,-12),
     'Q',f(9,-16),f(12,-5),'Q',f(15,2),f(9,5),
     'Q',f(0,6),f(-5,11),'Z']
  path(rightFist)
  if(!small)open(['M',f(-12,0),'Q',f(-7,-4),f(-2,-1)])
  // The handle and striking head share a rigid transform.
  path(['M',H(-4.7,-29),'L',H(-4.7,4),'Q',H(-4.7,7),H(0,7),
    'Q',H(4.7,7),H(4.7,4),'L',H(4.7,-29),'Z'],small?4.3:3.6)
  const head=['M',H(-16,-26),'Q',H(-16,-41),H(-4,-41),
    'L',H(2,-41),'Q',H(6,-35),H(10,-40),
    'L',H(13,-40),'Q',H(15,-40),H(15,-38),'L',H(15,-26),
    'Q',H(15,-24),H(13,-24),'L',H(10,-24),
    'Q',H(6,-29),H(2,-23),'L',H(-6,-23),
    'Q',H(-7,-33),H(-16,-26),'Z']
  path(head,small?10:8.7,'black','black')
  path(head,small?4.3:3.8)
  // The fingers sit on top of the handle.
  path(['M',g(-10,10),'C',g(-17,3),g(-13,-11),g(-4,-12),
    'C',g(6,-15),g(14,-7),g(13,0),'Q',g(12,5),g(9,9),
    'Q',g(1,8),g(-10,10),'Z'])
  if(!small)open(['M',g(12,-2),'Q',g(8,-5),g(3,-2)])
  // Two short impact lines and a trailing arc. They disappear on the lift.
  for(const [a,b,u,v] of [[85,100,91,96],[82,95,85,88]]){
    open(['M',a,b,'L',a+(u-a)*hit,b+(v-b)*hit],(small?4.4:3.3)*hit)
  }
  open(['M',20,26,'Q',32,27,32+10*streak,29+12*streak],(small?3.9:3)*streak)
  if(!small)open(['M',37,20,'L',37+8*streak,20+8*streak],2.6*streak)
  open(['M',7,119,'H',152],small?4.5:3.7)
  return layers
}
