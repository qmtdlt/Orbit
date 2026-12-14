import {draw as bench} from './bench.mjs'
export const duration=6
export const fps=25
const PI=Math.PI, theta=PI/180, tau=2*PI
const {sin,cos}=Math
const clamp=x=>Math.max(0,Math.min(1,x))
const ease=x=>{const u=clamp(x);return u*u*(3-2*u)}
const gate=(t,a,b,c,d)=>ease((t-a)/(b-a))-ease((t-c)/(d-c))
const round=x=>Math.round(x*100)/100
const mix=(a,b,k)=>a+(b-a)*k
// The choreographed contacts drive the cartoon noise as well as its graphic accents.
export const cues=[
 [.44,'ding',.84],[.82,'zip',.54],[.92,'clank',1],[1.12,'pop',.72],
 [1.4,'ding',.86],[1.6,'clank',.74],[1.8,'ding',.8],[1.94,'rattle',.6],
 [2.08,'clank',.85],[2.24,'zip',.5],[2.4,'ding',.85],[2.56,'clank',.9],
 [2.68,'ding',.8],[2.84,'pop',.85],[3.08,'twinkle',.6],
 [3.36,'zip',.62],[3.52,'clank',.95],[3.68,'ding',.86],[3.84,'rattle',.68],
 [4,'clank',.87],[4.12,'ding',.65],[4.24,'clank',.69],[4.36,'ding',.9],
 [4.48,'rattle',.57],[4.64,'clank',1],[4.77,'zip',.53],[4.92,'pop',.84],
 [5.28,'ding',.49],[5.48,'ding',.3],[5.64,'twinkle',.43]
]
// Timing sheet: head centre, hammer poll and angle, wrench jaws and angle.
// The two tools change hands inside the cloud and come back on the wrong sides.
const keys=[
 [1.12,82,35,34,34,-6,134,43,29],
 [1.23,75,31,25,25,-9,125,49,18],
 [1.40,89,39,67,81,74,136,36,28],
 [1.49,83,40,35,48,17,134,43,25],
 [1.60,76,41,25,28,-18,96,81,-68],
 [1.69,74,37,29,27,-14,130,50,18],
 [1.80,89,39,61,80,72,134,30,28],
 [1.93,93,45,29,48,-33,124,29,2],
 [2.08,78,73,22,63,-56,94,83,-58],
 [2.20,63,70,34,36,-28,134,61,47],
 [2.35,71,57,81,75,12,114,72,11],
 [2.44,79,43,129,39,10,30,44,-19],
 [2.56,91,42,132,42,33,69,82,74],
 [2.68,73,49,131,75,46,27,51,-42],
 [2.78,80,49,128,56,35,33,37,-9],
 [2.92,83,28,132,26,7,27,34,-23],
 [3.03,81,36,128,33,16,30,40,-26],
 [3.26,81,35,129,32,15,30,40,-26],
 [3.38,90,32,131,26,17,25,30,-18],
 [3.52,71,44,91,86,-73,24,51,-45],
 [3.61,69,39,131,43,28,36,37,-11],
 [3.68,83,40,134,30,9,57,76,67],
 [3.82,92,50,120,32,34,24,60,-39],
 [3.94,85,67,78,69,-52,45,31,-18],
 [4.08,81,90,23,54,-44,125,70,71],
 [4.20,83,61,37,27,-12,132,42,23],
 [4.32,87,43,74,72,68,139,56,56],
 [4.42,78,39,25,45,-31,123,49,18],
 [4.53,78,42,26,31,-5,132,28,16],
 [4.64,77,52,64,81,68,98,81,-69],
 [4.77,84,59,21,49,-21,136,41,24],
 [4.88,80,36,32,29,-2,135,45,30],
 [5.0,82,34,30,37,0,132,47,29]
]
function pose(t){
 const i=keys.findIndex(k=>k[0]>=t)
 if(i<0)return keys.at(-1)
 if(!i)return keys[0]
 const a=keys[i-1],b=keys[i],u=ease((t-a[0])/(b[0]-a[0]))
 return a.map((n,k)=>mix(n,b[k],u))
}
const local=(cx,cy,a=0,scale=1)=>{
 const c=cos(a*theta)*scale,s=sin(a*theta)*scale
 return (x,y)=>[cx+c*x-s*y,cy+s*x+c*y]
}
export function draw(t,small=false){
 const ly=[],w=small?4.9:3.9
 const path=(d,stroke=w,fill='black',ink='white')=>ly.push({tag:'path',stroke:round(stroke),fill,ink,attrs:{d:d.flat().map(v=>typeof v==='number'?round(v):v).join(' ')}})
 const line=(d,width=w)=>path(d,width,'none')
 const dot=(cx,cy,r,stroke=w,fill='black')=>ly.push({tag:'circle',stroke:round(stroke),fill,ink:stroke?'white':'none',attrs:{cx:round(cx),cy:round(cy),r:round(r)}})
 function star(x,y,size,angle,points=5){
  const d=[]
  for(let i=0;i<points*2;i++){
   const a=angle*theta+i*PI/points,r=size*(i%2?.45:1)
   d.push(i?'L':'M',x+r*cos(a),y+r*sin(a))
  }
  path([...d,'Z'],4.1,'black','black')
  path([...d,'Z'],.8,'white')
 }
 function nut(x,y,a,r){
  const p=local(x,y,a,r/8)
  path(['M',p(-8,0),'L',p(-4,-7),p(4,-7),p(8,0),p(4,7),p(-4,7),'Z'],0,'white')
  dot(x,y,r*.39,0,'black')
 }
 function rays(x,y,angle,strength){
  if(strength<.03)return
  const p=local(x,y,angle)
  for(const s of [-1,1])line(['M',p(0,4*s),'L',p(-11*strength,(4+6*strength)*s)],(small?4.8:3.6)*strength)
 }
 // Unequal scallops rotate around an elastic ellipse. Adjacent lobes share a cusp.
 function cloud(x,y,rx,ry,n,phase,pressure,stroke=w){
  const d=[]
  const step=tau/n,rot=phase
  const point=(a,r)=>[x+rx*cos(a)*r,y+ry*sin(a)*r]
  d.push('M',point(rot,.78))
  for(let i=0;i<n;i++){
   const a=rot+i*step, bump=1.078+.061*sin(3*a+pressure)+.036*cos(2*a-2*pressure)
   d.push('C',point(a+.095*step,bump),point(a+.905*step,bump),point(a+step,.78))
  }
  path([...d,'Z'],stroke)
 }
 function smoke(x,y,r,angle){
  if(r<2)return
  if(r<6||small)dot(x,y,r,Math.min(w*.84,r))
  else cloud(x,y,r,r*.98,5,angle,angle,3)
 }
 function tool(type,cx,cy,a,front=false){
  const scale=front?1.04:1
  const start=ly.length
  const p=local(cx,cy,a,scale)
  const sign=type==='hammer'?1:-1
  const width=small?4.6:3.75
  path(['M',p(-5,4),'L',p(-5,48),'Q',p(0,53),p(5,48),'L',p(5,4),'Z'],width)
  if(type==='hammer'){
   path(['M',p(-17,7),'Q',p(-17,-9),p(-4,-9),'L',p(2,-9),
     'Q',p(6,-4),p(10,-8),'L',p(14,-8),'Q',p(16,-8),p(16,-6),
     'L',p(16,6),'Q',p(16,9),p(14,9),'L',p(10,9),'Q',p(6,4),p(2,9),
     'L',p(-6,9),'Q',p(-7,-1),p(-17,7),'Z'],w)
  } else {
   path(['M',p(-5,14),'C',p(-16,10),p(-20,-4),p(-8,-13),
     'Q',p(-6,-14),p(-6,-11),'L',p(-6,-1),p(0,3),p(6,-1),p(6,-11),
     'Q',p(6,-14),p(8,-13),'C',p(20,-4),p(16,10),p(5,14)],width)
  }
  // Mitt and sleeve point inwards, their axes lag slightly behind the tool.
  const [hx,hy]=p(0,type==='hammer'?31:32)
  const q=local(hx,hy,Math.atan2(hx-80,79-hy)/theta)

  if(!front){ // Only the shaft pokes out above the far edge.
    if(cy>62&&Math.abs(cx-80)<39){ly.splice(start);return}
    const depth=clamp((82-cy)/52)
    const end=20+18*depth
    ly[start].attrs.d=['M',p(-5,4),'L',p(-5,end),p(5,end),p(5,4),'Z'].flat().map(n=>typeof n==='number'?round(n):n).join(' ')
    const [tx,ty]=p(0,end-5)
    const grip=local(tx,ty,Math.atan2(tx-80,83-ty)/theta)
    if(Math.abs(tx-80)>26 && ty<93){
      path(['M',grip(-8,3),'L',grip(-7,27),grip(7,27),grip(8,3),'Z'])
      dot(tx,ty,9.5,w)
    }
    return
  }

  path(['M',q(-10,6),'Q',q(-14,21),q(0,22),'Q',q(13,22),q(11,6),'Z'])

  path(['M',q(-11,8),'C',q(-17,-13),q(-2,-15),q(6,-10),
    'Q',q(16,-6),q(10,8),'Q',q(0,4),q(-11,8),'Z'])
  if(!small){
   line(['M',q(11*sign,-3),'Q',q(7*sign,-5),q(3*sign,-2)],2.9)

  }
  {
   const rim=ly.slice(start).filter(l=>l.fill==='black').map(l=>({...l,ink:'black',stroke:l.stroke+(small?6:5)}))
   ly.splice(start,0,...rim)
  }
 }
 const useBench=t<1.17||t>=4.95
 if(useBench){
   const time=t<1.17?1.5*t:5.64+.36*(t-4.95)/1.05
   ly.push(...bench(time,small))
 }
 for(const [at,side] of [[.44,1],[.92,-1]]){
   const u=(t-at)/.235
   if(u>0&&u<1){
     const size=sin(PI*ease(u))*(small?9:7)
     star(74+side*(9+19*u),93-20*u,size,u*100)
   }
 }
 if(t>=.92&&t<5.32){
  const dive=gate(t,1.92,2.08,2.24,2.47)+gate(t,3.77,3.96,4.18,4.34)
  const freeze=gate(t,2.83,3,3.26,3.46)
  const appear=gate(t,.92,1.21,4.91,5.29)
  const spin=1-freeze*.94
  const rush=sin(t*tau*2.52)*spin,bop=cos(t*tau*4.9)*spin
  const power=gate(t,4.42,4.62,4.69,4.91)
  const phase=t*4.15 - 2.1*ease((t-2.82)/.65)
  let cx=80+7*rush,cy=86-14*dive+1.1*bop
  let rx=56+5*bop-6*dive+7*power,ry=31-2*bop+13*dive+3*power
  const [,x,y,hx,hy,ha,wx,wy,wa]=pose(t)
  const hammerFront=(t>1.18&&t<1.525)||(t>1.72&&t<2.205)||(t>2.41&&t<2.546)||(t>3.33&&t<3.78)||(t>4.03&&t<4.40)
  const wrenchFront=(t>1.525&&t<1.72)||(t>2.205&&t<2.405)||(t>2.546&&t<2.814)||(t>3.78&&t<4.03)||(t>=4.40&&t<4.725)
  if(!useBench){
    // A neck behind the cloud grounds the head during the brief pause.
    if(y<51)path(['M',x-33,y+40,'Q',x-32,y+16,x,y+17,'Q',x+32,y+16,x+33,y+40,'Z'])
    if(!hammerFront)tool('hammer',hx,hy,ha)
    if(!wrenchFront)tool('wrench',wx,wy,wa)
    if(y<66){dot(x,y,25,small?10:8.5,'black'); ly.at(-1).ink='black';dot(x,y,25,small?5:4.3)}
  }
  // Dust skitters across the worktop, then gathers into a rolling cloud.
  if(appear>0){
   const r=appear
   cy=mix(105,cy,r)
   cloud(cx,cy,rx*r,ry*r,small?7:8,phase,6*phase,Math.min(w,r*10))
   const faceOn=hammerFront||wrenchFront
   const side=faceOn?((hammerFront?hx:wx)<cx?1:-1):0
   const spinX=local(cx+side*17,cy-2,14*rush,r)
   const a=6*sin(12*t)*spin
   if(r>.4){
     if(!faceOn){
       line(['M',spinX(-29,5),'C',spinX(-18,-17+a),spinX(10,-8),spinX(26,-9-a*.3)],small?4.1:3.3)
       line(['M',spinX(18,4-a),'Q',spinX(10,13),spinX(-11,10)],small?3.9:3)
     }else if(!small){
       line(['M',spinX(-9*side,11),'Q',spinX(17*side,12+a),spinX(14*side,-9)],3.1)
     }
   }
  }
  // A couple of lingering satellite puffs on the outside of the action.
  if(!useBench)line(['M',7,119,'H',152],small?4.5:3.7)
  for(let i=0;i<12;i++){
   const side=i%2?1:-1
   const at=1.02+i*.316
   const u=(t-at)/.44
   if(u<=0||u>=1||freeze>.65)continue
   smoke(80+side*(44+27*u),103-26*u+8*sin(2*PI*u),sin(PI*u)*(i%3?7.1:9.2),u*2)
  }
  for(const at of [.92,4.92]){
   const u=(t-at)/.39
   if(u>=0&&u<1)for(const sign of [-1,1])smoke(80+sign*(20+53*u),103-13*sin(PI*u),sin(PI*u)*15,sign*u)
  }
  if(!useBench){
    // Outgoing strokes chase the flailing tools. Negative space around the
    // head keeps these fast accents distinct from the permanent outline.
    if(!small){
      for(const [start,side] of [[1.32,-1],[1.51,1],[1.73,-1],[2.48,1],[3.46,1],[4.23,-1],[4.57,1]]){
        const u=(t-start)/.175
        if(u<0||u>1)continue
        const q=local(80+side*55,41+u*15,0),k=Math.sin(PI*u)
        line(['M',q(8*side,-12),'Q',q(-5*side,-9),q(-13*side,3)],k*3.1)
        line(['M',q(10*side,-6),'Q',q(3*side,-4),q(0,1)],k*2.6)
      }
    }
    if(hammerFront)tool('hammer',hx,hy,ha,true)
    if(wrenchFront)tool('wrench',wx,wy,wa,true)
    rays(x-28,y-13,39,gate(t,2.89,2.96,3.18,3.28))
    if(dive>.45){
      star(80+23*sin(t*12),13+2*cos(t*11),8*dive,t*270)
      if(!small){
        const dir=rush>0?-1:1, h=local(dir<0?11:149,75+9*bop,(dir<0?0:180))
        line(['M',h(2,-18),'Q',h(-5,-6),h(0,9)],2.8)
      }
    }
    for(const [at,fx,fy,angle] of [[1.4,86,96,-45],[1.6,74,94,41],[1.8,80,96,30],[2.56,88,94,-21],[3.52,71,96,50],[4.32,91,98,-7],[4.64,80,78,5]]){
      const u=(t-at+.02)/.22
      if(u<0||u>=1)continue
      const k=Math.sin(Math.PI*Math.pow(u,.65))
      star(fx,fy-6*u,k*(small?10:12),angle+28*u,6)
    }
  }
 }
 if(t>4.99){
   const u=t-4.99
   const y=u<.29?110-76*Math.sin(PI*u/.29):u<.49?110-27*Math.sin(PI*(u-.29)/.2):110
   if(u<.6)nut(117+u*59,y,32+u*620,7.5*(1-ease((u-.49)/.11)))
   rays(49,22,28,gate(t,5.24,5.32,5.48,5.62))
 }
 return ly
}
