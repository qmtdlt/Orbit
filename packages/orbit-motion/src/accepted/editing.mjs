// Orbit · 160 × 128. The viewer is opposite the writer, looking down at the sheet.
export const duration=5
const pi=Math.PI, tau=pi*2, round=n=>Math.round(n*100)/100
const mix=(a,b,u)=>a+(b-a)*u
const clamp=u=>Math.min(1, Math.max(0,u))
function ease(t,a,b){
  const p=clamp((t-a)/(b-a))
  return p*p*(3-2*p)
}
const beat=(t,a,b,c,d)=>ease(t,a,b)-ease(t,c,d)
const bump=(t,a,b,c)=>beat(t,a,b,b,c)

// Each stroke has the start and end time followed by its control points.
// The nib and its trail sample the very same polyline, including the strike-throughs.
function word(a,b,start,end,y,count=3){
  const points=[]
  for(let i=0;i<=count*2;i++){
    const k=i/(count*2)
    points.push([mix(start,end,k),y+(i%2?-.59:.27)*Math.sin(pi*k)])
  }
  return {a,b,points}
}
const strokes=[
  word(.1,.34,108,91,106), word(.405,.645,86,77,106),word(.7,.87,71,63,106,2),
  word(1.105,1.34,106,98,96), word(1.4,1.63,93,80,96),
  {a:2.57,b:3.21,marked:true,points:[[79,93],[95,97],[78,100],[93,92],[82,95],[91,100],[80,94]]},
  word(3.355,3.715,75,64,96,2),
  word(3.97,4.14,103,96,86,2),word(4.205,4.43,90,72,86)
]
const last=a=>a[a.length-1]
function cursor(stroke,t){
  const {a,b,points,marked}=stroke
  const progress=clamp((t-a)/(b-a))
  const f=(marked?progress:mix(progress,ease(t,a,b),.4))*(points.length-1)
  const i=Math.min(Math.floor(f),points.length-2)
  const u=marked?ease(f-i,0,1):f-i
  return {i,xy:points[i].map((v,j)=>mix(v,points[i+1][j],u))}
}
function nib(t){
  if(t<=.1)return [108,101+5*ease(t,0,.1)]
  let previous
  for(const stroke of strokes){
    if(t>=stroke.a&&t<=stroke.b)return cursor(stroke,t).xy
    if(t<stroke.a){
      const [x,y]=last(previous.points),[xx,yy]=stroke.points[0]
      if(stroke.marked){
        const hover=beat(t,1.63,1.855,2.41,2.57)
        return [x-18*hover-ease(t,2.37,2.56),y-8*hover-3*ease(t,2.37,2.56)]
      }
      const u=ease(t,previous.b,stroke.a)
      const lift=xx>x?5.8:3
      return [mix(x,xx,u),mix(y,yy,u)-lift*Math.sin(pi*u)]
    }
    previous=stroke
  }
  const f=ease(t,4.56,5)
  return [72+36*f-9*bump(t,4.43,4.57,4.8),86+15*f-7*bump(t,4.43,4.69,5)]
}
function pose(t){
  const [tx,ty]=nib(t)
  const breath=Math.sin(t*tau/2.5)
  const inspect=beat(t,1.67,1.91,2.33,2.53)
  const tilt=beat(t,1.94,2.215,2.38,2.61)
  const dive=beat(t,2.36,2.58,3.22,3.43)
  const rush=beat(t,2.5,2.64,3.16,3.32)
  const reset=beat(t,4.4,4.65,4.69,5)
  const flap=beat(t,4.46,4.76,4.77,5)
  const push=ease(t,4.49,4.85)
  const fast=(t-2.57)/.64*3*tau
  const track=(s)=>nib((s+duration)%duration)[0]-89
  const focus=track(t-.055)
  const row=beat(t,.86,1.11,4.45,4.89)+beat(t,3.68,3.99,4.45,4.89)
  const bob=Math.sin(t*tau*4.4)*(.8*beat(t,.05,.15,.83,.94)+.8*beat(t,1.12,1.2,1.6,1.72)+beat(t,3.32,3.51,4.38,4.52))
  // Eyes would normally lead a carriage return. With no features the whole head leads it.
  const next=bump(t,.77,.99,1.23)+bump(t,3.63,3.85,4.2)
  const settle=bump(t,4.39,4.75,5)
  const hx=82+12*next+10*settle+9*dive+.48*focus+3*row+13*inspect+13*tilt+3.8*rush*Math.sin(fast-.65)+6*reset
  const hy=40-2.8*next-1.7*dive+.8*breath+bob-3.6*row-5*inspect+8.1*tilt+4.5*dive+1.9*rush*Math.cos(fast*2)-6*reset
  const sx=77+.29*track(t-.12)+6*tilt+2*rush*Math.sin(fast-1.2)
  const sy=61+.36*(hy-38)+1.4*dive-2*next
  const flourish=beat(t,.08,.18,.83,.89)+beat(t,1.09,1.21,1.56,1.68)+beat(t,3.32,3.48,4.41,4.48)
  const wobble=4.1*flourish*Math.sin(t*4.35*tau+.34)+rush*(8*Math.sin(fast-.3))
  const limit=Math.asin(Math.min(1,(tx-11)/85))*180/pi
  const angle=Math.min(limit,32+.43*(tx-63)+.43*(106-ty)+wobble-8*inspect+4*dive-7*reset)*pi/180
  const c=Math.cos(angle),s=Math.sin(angle)
  const P=(u,v)=>[tx+u*c-v*s,ty-u*s-v*c]
  const [gx,gy]=P(-.4,25)
  return {hx,hy,sx,sy,gx,gy,P,push,flap,tilt,rush,fast,reset}
}
export function draw(t,small=false){
 // Keep the departing page below the desk on the last frame. The next sheet is identical.
 const {hx,hy,sx,sy,gx,gy,P,push,flap,tilt,rush,fast,reset}=pose(t)
 const layers=[],w=small?4.85:4.05,detail=small?3.9:3.1
 const path=(d,stroke=w,fill='black',ink='white')=>layers.push({tag:'path',stroke,fill,ink,attrs:{d:d.flat().map(n=>typeof n==='number'?round(n):n).join(' ')}})
 const open=(d,width=detail)=>path(d,width,'none')
 const circle=(x,y,r,stroke)=>layers.push({tag:'circle',stroke,fill:'black',ink:'white',attrs:{cx:round(x),cy:round(y),r}})
 const S=(u,v)=>[sx+u,sy+v]
 const ex=22+.34*(gx-50),ey=106-3*reset
 // Sweater, drop shoulder, collar and perfectly plain round head.
 path(['M',ex-12,ey,'C',ex-11,82,S(-40,1),S(-16,-4),
       'Q',S(6,-10),S(25,-3),'C',S(42,3),143,83,146,103,
       'Q',149,118,134,119,'L',ex,119,'Q',ex-12,118,ex-12,ey,'Z'])
 if(!small){
   open(['M',S(-16,-3),'Q',S(1,16),S(22,-3)])
   open(['M',S(-29,11),'Q',S(-34,20),ex+8,102],3.6)
 }
 circle(hx,hy,25,small?5:4.35)
 // Fresh paper underneath. When full, the top sheet is pushed over the near edge.
 const paper=(x,y)=>[x+(x-91)*.10*push+4*push,y+44*push]
 const sheet=['M',59,79,'L',121,79,135,113,48,113,'Z']
 path(sheet,small?3.9:3.15)
 path(['M',paper(59,79),'L',paper(121,79),paper(135,113),paper(48,113),'Z'],small?3.9:3.15)
 for(const stroke of strokes){
   const {i,xy}=cursor(stroke,t)
   const {a,points,marked}=stroke
   const trace=['M',paper(...points[0])]
   for(let k=1;k<points.length;k++)trace.push('L',paper(...(k<=i?points[k]:xy)))
   open(trace,(marked?(small?2.4:1.85):(small?3.1:2.55))*ease(t,a,a+.035))
 }
 // The far hand holds the upper corner. Its bent arm nudges the page at the end.
 const L=(u,v)=>[127+u+flap*1.5+tilt*1.1,87+v+flap*13.5]
 path(['M',L(6,-10),'C',L(15,-8),153,96,149,109,
       'C',146,120,131,123,125,111,'L',L(-5,5),'Z'])
 const palm=['M',L(5,-8),'C',L(-3,-15),L(-11,-10),L(-13,0),
     'C',L(-15,7),L(-10,10),L(-6,9),
     'Q',L(-2,13),L(5,9),'C',L(12,6),L(12,-3),L(5,-8),'Z']
 path(palm)
 if(!small){
   open(['M',L(-6,9),'L',L(-5,4)],2.7)
   open(['M',L(0,14),'Q',L(11,12),L(13,4)],2.9)
 }
 // Main forearm runs from a resting elbow to a rolling cuff.
 const a=Math.atan2(gy-ey,gx-ex),ux=Math.cos(a),uy=Math.sin(a)
 const G=(u,v)=>[gx+u*ux-v*uy,gy+u*uy+v*ux]
 const E=(u,v)=>[ex+u*ux-v*uy,ey+u*uy+v*ux]
 path(['M',G(-9,-10),'Q',G(-5,0),G(-9,10),
   'C',G(-12,12),E(7,12),E(0,12),'C',E(-16,12),E(-16,-12),E(0,-12),'Q',G(-14,-11),G(-9,-10),'Z'])
 if(!small)open(['M',G(-15,-10),'Q',G(-12,1),G(-16,10)],2.8)
 // A pencil with a tapered lead and a rounded eraser. Knock out the seam beneath it.
 const barrel=['M',P(0,0),'L',P(-5.55,13),P(-5.55,80),'C',P(-5.55,87),P(5.55,87),P(5.55,80),'L',P(5.55,13),'Z']
 path(barrel,small?11:9.55,'black','black')
 path(barrel,small?4.4:3.7)
 open(['M',P(-5.3,73),'L',P(5.3,73)],small?3.75:3.1)
 if(!small)open(['M',P(-5.3,13),'L',P(5.3,13)],2.65)
 // Mitten and thumb overlap the grip.
 const grip=['M',G(-9,-9),'C',G(-4,-14),G(6,-13),G(11,-7),
       'C',G(17,1),G(11,11),G(3,11),'Q',G(-4,12),G(-9,10),'Q',G(-5,0),G(-9,-9),'Z']
 path(grip,small?8:7,'black','black')
 path(grip)
 if(!small) open(['M',G(12,-4),'Q',G(6,-5),G(2,-1)],2.85)
 const pop=beat(t,1.74,1.9,2.17,2.38)
 for(const [i,j,m,n] of [[27,-14,7,-7],[31,-3,10,-2]])
   open(['M',hx+i,hy+j,'l',m*pop,n*pop],pop*(small?4.8:3.7))
 for(let i=0;i<2;i++){
   const f=rush*(.85+.15*Math.cos(fast+pi*i))
   const [px,py]=P(0,82)
   open(['M',px+8+i*6,py-11-i*7,'q',-6*f,-6*f,-12*f,-7*f],f*(small?4:3.1))
 }
 path(['M',0,119,'H',160,'V',128,'H',0,'Z'],0,'black','black')
 open(['M',6,119,'H',155],small?4.6:3.8)
 return layers
}
