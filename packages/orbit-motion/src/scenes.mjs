import {tau,sin,cos,at,ramp,beat,bump,art} from './cast.mjs'
const waitHost=(t,s)=>{
  const {side,arm,flash,dot,box,line,path,w,finish}=art(s)
  const sink=beat(t,.42,2.88,3.1,3.5),awake=bump(t,3.13,3.5,3.92)
  const x=47+6*sink-4*awake,y=36+16*sink-6*awake+sin(t*tau/5)
  side(x,y,33)
  // Waiting at the monitor, chin slowly sinking into one palm.
  path(box(85,51,67,49,6))
  line(['M',118.5,100,'v',17,'M',101,117,'h',35],w)
  for(let i=0;i<3;i++){
    const k=(t*3/5+1-i*.13)%1
    const pop=bump(k,0,.22,.5)
    dot(101+17*i,77-7*pop,3.3+1.65*pop)
  }
  arm(33,106,x+7,y+24,{palm:true,turn:.16})
  flash(x,y,beat(t,3.19,3.44,3.64,3.95))
  return finish()
}
const pending=(t,s)=>{
  const {side,arm,path,line,flash,dot,finish,w,d}=art(s)
  const turn=ramp(t,3.92,4.7),u=ramp(t,.12,3.72)
  const lift=beat(t,3.5,3.91,4.68,4.98)
  const x=50+8*u-8*turn+2*sin(t*tau/5),y=35+7*u-7*turn-5*lift
  side(x,y,30)
  const A=at(122-7*lift,86-20*lift,-Math.PI*turn-.13*bump(t,4.65,4.76,4.96))
  // Turn a real hourglass upside down. Sand stops before the hand picks it up.
  for(const j of [-1,1]){
    const P=(a,b)=>A(a,j*b)
    path(['M',P(-21,30),'C',P(-21,10),P(-8,8),P(-2,0),'L',P(2,0),
      'C',P(8,8),P(21,10),P(21,30),'Z'],w)
    line(['M',P(-25,30),'L',P(25,30)],s?5.4:4.6)
    const f=j>0?u:1-u
    const amt=Math.sqrt(f)
    path(['M',P(-13*amt,24),'Q',P(0,24-19*amt),P(13*amt,24),'Z'],0,'white')
  }
  for(let i=0;i<2;i++){
    const v=(t*2.6+i*.5)%1
    dot(...A(0,-11+v*27),2.4*beat(t,.1,.26,3.48,3.79)*sin(Math.PI*v))
  }
  const reach=beat(t,3.18,3.66,4.7,5)
  arm(30+12*reach,106,65+33*reach,95-8*reach-20*lift,{cut:true})
  flash(x,y,beat(t,3.4,3.62,3.79,3.94),-1)
  return finish()
}
const reply=(t,s)=>{
 const {side,arm,cut,dot,finish,w}=art(s)
 const spring=bump(t,.1,.51,.97)+.7*bump(t,3.68,4.12,4.67)
 const lift=beat(t,.14,.72,3.78,4.66)
 const x=49+3*sin(t*tau/5)+4*spring,y=37+2*sin(t*tau*2/5)-5*spring
 side(x,y,30)
 const yHand=98-15*lift-6*spring
 arm(30,106,78+7*lift,yHand,{palm:true,turn:.18})
 const float=beat(t,.24,.83,4.04,4.68)
 const scale=.33+.67*float+.06*bump(t,.56,.88,1.23)
 const B=at(113+5*float,yHand-13-35*float+float*2*sin(t*tau*2/5),-.05+.07*sin(t*tau/5),scale)
 const speech=['M',B(-19,20),'Q',B(-39,16),B(-35,-5),'Q',B(-34,-25),B(-2,-25),
     'Q',B(35,-26),B(35,-2),'Q',B(36,23),B(-2,21),'Q',B(-11,30),B(-25,30),'Q',B(-20,25),B(-19,20),'Z']
 cut(speech,w,.75)
 for(let i=0;i<3;i++){
   const b=(t*3/5+1-i*.14)%1
   const pop=bump(b,.01,.21,.49)
   dot(...B((i-1)*16,-1-5*pop),float*(4+pop))
 }
 return finish()
}
const approval=(t,s)=>{
 const {front,arm,line,path,box,finish,dot,w}=art(s)
 const ask=beat(t,.26,.82,3.88,4.65)
 const wave=sin((t-.76)*tau*1.68)*beat(t,.8,1.2,2.67,3.03)
 const hx=75-6*ask+2*wave,hy=39-5*ask+1.6*sin(t*tau/5)
 front(hx,hy)
 path(box(55,96,66,19,3))
 line(['M',80,105,'H',108],s?3.8:2.8)
 arm(28,106,66,96)
 arm(132-3*ask,103-16*ask,108+22*ask+10*wave,95-56*ask-2*wave,{palm:true,turn:.17*wave,cut:true})
 const Q=at(23,33-4*ask,0,ask)
 line(['M',Q(-10,-4),'C',Q(-10,-19),Q(11,-18),Q(10,-6),
   'C',Q(10,1),Q(0,0),Q(0,8)],(w+.5)*ask)
 dot(...Q(0,17),3*ask)
 return finish()
}
const key=(kind,t,s)=>{
 const {side,arm,box,path,line,circle,w,cut,flash,finish}=art(s)
 if(kind==='paused'){
   const slow=ramp(t,0,.71),nod=bump(t,.45,.72,1)
   side(48+7*slow,36+10*slow+3*nod,30)
   arm(30,106,64-3*slow,91+13*slow)
   circle(120,77-8*slow,30,w)
   for(const j of [-1,1])line(['M',120+j*8,64-8*slow,'v',26],s?6.8:6.2)
   return finish()
 }
 const busy=kind==='stopping'
 const press=busy?beat(t,.24,.7,1.6,2.3)+beat(t,2.58,2.98,4.16,4.81):ramp(t,0,.18)
 const hit=busy?bump(t,.49,.72,.99)+bump(t,2.8,3,3.37):bump(t,.05,.2,.55)
 const release=busy?0:ramp(t,.23,.88)
 const hx=43+9*press+3*hit-7*release,hy=33+8*press+3*hit-4*release
 const elbow=46+6*press-23*release
 side(hx,hy,elbow)
 const h=74+9*press
 path(box(94,h,48,115-h,5))
 path(box(111,h+6,14,14,1.5),0,'white')
 cut(box(84,107,67,11,4),w,1)
 // Roll the wrist over the key. Only the stopping motion repeats.
 arm(elbow,106,101+5*press-40*release,h-10-11*(1-press)+31*release-10*bump(t,.22,.36,.61)*(busy?0:1),{palm:true,turn:.32,cut:true})
 flash(110,h-12,hit)
 return finish()
}
const done=(t,s)=>{
 const {front,arm,star,line,w,finish,path}=art(s)
 const go=ramp(t,.14,.58),hop=bump(t,.21,.59,.91),squat=bump(t,0,.18,.38),settle=bump(t,.64,.83,1.12)
 const y=44-6*go+5*squat-7*hop+2*settle
 front(76+4*go,y,27,133)
 for(const j of [-1,1]){
   const ex=80+j*(48+1*go)
   const ey=105-21*go-5*hop
   const U=(u,v)=>[80+j*u,v]
   path(['M',U(22,y+21),'Q',U(40,y+22),ex+j*10,ey-3,'Q',ex+j*15,ey+10,ex,ey+11,'Q',U(36,ey+12),U(26,y+41)])
   arm(ex,ey,80+j*(29+29*go),97-50*go-8*hop+5*settle,{palm:true,turn:.14*j,cut:true})
   star(80+j*39,20,beat(t,.34,.59,.78,1.19))
 }
 const a=ramp(t,.42,.64),b=ramp(t,.62,.93)
 line(['M',63,92,'l',11*a,11*a,23*b,-25*b],a*(w+1.4))
 return finish()
}
const failed=(t,s)=>{
 const {side,arm,flash,finish,line,dot,w}=art(s)
 const drop=ramp(t,.31,.88),back=bump(t,.02,.24,.42),bounce=bump(t,.85,1,1.29)
 const hx=56+16*drop-6*back,hy=38+27*drop-7*back-4*bounce
 side(hx,hy,36)
 arm(36,106,hx+19,hy+12,{palm:true,turn:.02,cut:true})
 const mark=ramp(t,.15,.33),y=44-7*back+6*drop
 line(['M',124,y-14*mark,'L',122,y+8*mark],(w+1.8)*mark)
 dot(121,y+19,3.5*mark)
 flash(hx,hy,back,-1)
 return finish()
}
const ended=(t,s)=>{
 const {side,arm,circle,line,dot,finish,w}=art(s)
 const p=ramp(t,.09,.83),settle=bump(t,.74,.86,1.12)
 side(54+4*p,35+7*p+4*settle,27)
 arm(27,106,63,104)
 circle(120,82,30,w)
 const a=tau*p-.65
 line(['M',120+16*sin(a),82-16*cos(a),'L',120,82,133,82],w)
 dot(120,82,3.1)
 return finish()
}
// Read back three completed lines. Leave the checks on the paper throughout;
// both ends of the loop match the last pose of the disclosure animation.
function reviewRecord(t){
 const lift=beat(t,.06,.58,2.29,2.91)
 const first=beat(t,0,.52,.82,1.12)
 const second=beat(t,.82,1.12,1.43,1.73)
 const nod=bump(t,1.91,2.14,2.47)
 return {
   hx:50+5*lift-8*first-2*second+nod,
   hy:35+5*lift-9*first-4*second+8*nod,
   top:44-7*lift+2*nod,
   hand:49-28*first-14*second,
   accent:bump(t,2.12,2.32,2.62)
 }
}
const files=(kind,t,s)=>{
 const {side,arm,dot,line,box,cut,flash,finish,w}=art(s)
 const review=kind==='recordActive',record=kind==='record'||review,cancel=kind==='cancelled'
 const rise=ramp(t,.02,.63),bob=bump(t,.35,.64,.91)
 const {hx,hy,top,hand,accent}=review?reviewRecord(t):{
   hx:53-3*rise,hy:41-6*rise-3*bob,top:60-16*rise-3*bob,hand:49
 }
 side(hx,hy,29)
 if(accent)flash(hx,hy,accent,-1)
 cut(box(85,top,61,64,5),w)
 if(record){
   cut(box(103,top-4,25,10,4),s?3.7:3.25,1)
   for(let i=0;i<3;i++){
    const y=top+18+14*i
    const k=review?1:ramp(t,.15+i*.25,.47+i*.25)
    line(['M',99,y,'l',3.6*k,3.8*k,6*k,-7*k],(s?3.9:3.15)*k)
    line(['M',115,y,'h',20-i*2],s?3.8:3.1)
   }
 }else if(cancel){
   const a=ramp(t,.32,.65),b=ramp(t,.61,.96)
   line(['M',104,top+17,'l',23*a,24*a],a*(w+.8))
   line(['M',127,top+17,'l',-23*b,24*b],b*(w+.8))
 }else{
   for(let i=0;i<3;i++)dot(97+14*i,27-i*5,(2.9+i*.95)*ramp(t,.19+i*.16,.53+i*.16))
   for(let i=0;i<(s?2:3);i++)line(['M',100,top+16+i*12,'h',31-i*4],s?4:3.05)
 }
 arm(30,106,83,top+hand,{cut:true})
 return finish()
}
export const scenes={waitHost,pending,reply,approval,done,failed,ended}
for(const id of ['stopping','stopped','paused'])scenes[id]=(t,s)=>key(id,t,s)
for(const id of ['record','recordActive','thoughts','cancelled'])scenes[id]=(t,s)=>files(id,t,s)
