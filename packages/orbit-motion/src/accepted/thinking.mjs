// 160 × 128, six seconds. The shoulders follow the lean while both elbows stay on the desk.
export const duration = 6
const tau = Math.PI * 2
const rad = n => n * Math.PI / 180
const round = n => Math.round(n * 100) / 100
const ease = v => v < 0 ? 0 : v > 1 ? 1 : v*v*(3-2*v)
function motion(t) {
  const ramp = (a,b) => ease((t-a)/(b-a))
  const hold = (a,b,c,d) => ramp(a,b)-ramp(c,d)
  const pulse = (a,b,c) => hold(a,b,b,c)
  const breath = Math.sin(t*tau/3-.6)
  const tap = hold(.15,.31,.355,.55) + hold(.57,.735,.78,1.08)
  const hover = hold(.84,1.54,2.42,3.14)
  const settle = hold(1.04,2.65,3.2,3.96)
  const sink = hold(2.54,2.91,3.19,3.55)
  const bounce = pulse(3.32,3.76,4.07) - .46*pulse(4.02,4.23,4.55)
  const sway = pulse(4.21,4.92,5.9)
  const weight = .72*settle + .28*sink
  const x = 83 + 7*settle + 1.5*sink - 3*bounce - 2*sway + .85*breath
  const y = 36 + 9.5*weight - 3.8*bounce + 1.4*sway + 1.15*breath
  const roll = rad(-5 - 13*weight + 3*bounce + 1.3*breath)
  const hand = (u,v) => [x+Math.cos(roll)*u-Math.sin(roll)*v,y+Math.sin(roll)*u+Math.cos(roll)*v]
  const flick = pulse(3.31,3.74,4.05) - .54*pulse(4,4.21,4.49) + .21*pulse(4.41,4.61,4.9)
  const angle = rad(-33 + tap*3.5 + 6*hover - 1*weight + 5*flick - 2*breath)
  const gx = 65 + 1.6*hover + 1.2*weight + .8*breath
  const gy = 118 - 22*Math.cos(angle) - (1-tap)*(5.4+2*hover+1.8*flick+.65*breath-.4*weight)
  const pen = (u,v) => [gx+Math.cos(angle)*u-Math.sin(angle)*v, gy+Math.sin(angle)*u+Math.cos(angle)*v]
  return {x,y,hand,pen,gx,gy}
}
export function draw(t,small=false){
  const {x,y,hand:h,pen:p,gx,gy}=motion(t)
  const layers=[]
  const line=small?4.85:4.05, detail=small?4:3.1
  const path=(d,stroke=line,fill='black',ink='white')=>layers.push({tag:'path',stroke,fill,ink,attrs:{d:d.flat().map(v=>typeof v==='number'?round(v):v).join(' ')}})
  const dot=(cx,cy,r,stroke=0,fill='white')=>layers.push({tag:'circle',stroke,fill,ink:stroke?'white':'none',attrs:{cx:round(cx),cy:round(cy),r:round(r)}})
  const open=(d,w=detail)=>path(d,w,'none')
  const g=(a,b)=>[gx+a,gy+b]
  const dx=(x-83)*.44,dy=(y-36)*.53
  const s=(a,b)=>[a+dx,b+dy]
  // Continuous silhouette of shoulders, sweater and upper arms.
  path(['M',15,104,'C',15,91,22,78,s(33,67),
    'C',s(41,58),s(51,56),s(65,55),
    'Q',s(84,51),s(98,60),'C',s(109,66),127,94,128,108,
    'Q',134,120,115,118,'L',39,118,'Q',15,118,15,104,'Z'])
  if(!small)open(['M',s(41,77),'Q',s(39,87),33,98],line)
  open(['M',s(90,85),'Q',s(94,97),94,118],line)
  if(!small)open(['M',s(60,56),'C',s(64,69),s(81,74),s(92,60)],detail)
  dot(x,y,25,small?5:4.3,'black')
  // A cupped hand follows the chin. Only its end points determine the moving cuff.
  path(['M',h(16,36),'C',h(15,31),h(3,29),h(4,22),
    'C',h(5,17),h(11,19),h(14,19),
    'C',h(19,17),h(18,9),h(23,7),
    'C',h(29,4),h(34,10),h(33,17),
    'Q',h(32,24),h(31,32),'Z'])
  if(!small)open(['M',h(27,7),'Q',h(28,10),h(26,14)],2.75)
  const [lx,ly]=h(11,34),[rx,ry]=h(35,29)
  path(['M',lx,ly,'C',lx-1,ly-4,rx-2,ry-4,rx,ry,
    'C',rx+1,ry+6,142,96,139,109,
    'C',136,122,114,122,110,109,
    'C',107,99,lx+2,ly+13,lx,ly,'Z'])
  if(!small)open(['M',lx+2,ly+6,'Q',lx+9,ly+1,rx+2,ry+6],detail)
  // A long, folded left sleeve lies along the desk.
  const barrel=['M',p(-4.1,-24),'C',p(-4.1,-29),p(4.1,-29),p(4.1,-24),
     'L',p(4.1,12),p(0,22),p(-4.1,12),'Z']
  path(barrel,small?4.1:3.5)
  if(!small){
    open(['M',p(-4,-18),'L',p(4,-18)],2.9)
    open(['M',p(-4,12),'L',p(4,12)],2.5)
  }
  path(['M',g(-15,-3),'C',g(-9,-12),g(0,-13),g(7,-9),
    'C',g(13,-6),g(13,2),g(8,7),'Q',g(4,12),g(-13,9),'Z'])
  if(!small)open(['M',g(11,-4),'Q',g(7,-6),g(2,-2)],detail)
  path(['M',23,98,'C',29,94,g(-15,-10),g(-11,-7),
    'Q',g(-7,-2),g(-6,10),
    'C',g(-6,14),31,122,22,116,'Q',15,113,15,104],line)
  if(!small)open(['M',g(-18,-7),'Q',g(-14,2),g(-14,13)],detail)
  open(['M',7,119,'H',152],small?4.4:3.7)
  for(let i=0;i<3;i++){
    const u=t-i*.205
    const a=ease((u-.66)/.32)-ease((t-3.02-.13*i)/.23)
    const pop=Math.sin(Math.PI*ease((u-.77)/.39))
    const drift=Math.sin((u-.86)*tau/1.89)
    dot(119+12*i+dx,27-6.5*i-2*pop+1.3*drift+dy*.45,(2.9+i*.53+(small?.35:0))*(a+.13*pop))
  }
  for(const [x1,y1,x2,y2,delay] of [[43,30,31,27,0],[48,21,41,11,.065]]){
    const s=ease((t-3.53-delay)/.18),e=ease((t-3.80-delay)/.27)
    const a=x2-x1,b=y2-y1
    open(['M',x1+a*e,y1+b*e,'L',x1+a*s,y1+b*s],round((small?4.7:3.8)*(s-e)))
  }
  return layers
}
