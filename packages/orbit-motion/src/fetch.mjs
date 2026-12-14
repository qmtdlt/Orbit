// A swipe spins a tabletop globe. A web page lifts out of it into the waiting hand.
export const duration=5
const pi=Math.PI,round=n=>Math.round(n*100)/100
const ease=v=>v<=0?0:v>=1?1:v*v*(3-2*v)
const beat=(t,a,b,c,d)=>ease((t-a)/(b-a))-ease((t-c)/(d-c))
const mix=(a,b,p)=>a+(b-a)*p
export function draw(t,small=false){
 t=(t%duration+duration)%duration
 const layers=[],w=small?4.8:4.05,detail=small?3.85:3.1
 const path=(d,stroke=w,fill='black',ink='white')=>layers.push({tag:'path',stroke,fill,ink,attrs:{d:d.flat().map(v=>typeof v==='number'?round(v):v).join(' ')}})
 const open=(d,width=detail)=>path(d,width,'none')
 const circle=(x,y,r,stroke)=>layers.push({tag:'circle',stroke,fill:'black',ink:'white',attrs:{cx:round(x),cy:round(y),r}})
 const breath=Math.sin(t*4*pi/duration)
 const reach=beat(t,.07,.64,.94,1.53)
 const swipe=beat(t,.55,.98,1.01,1.47)
 const grab=beat(t,1.49,2.05,2.19,2.95)
 const look=beat(t,2.68,3.3,3.63,4.07)
 const paper=beat(t,1.77,2.34,3.94,4.53)
 const lift=beat(t,1.93,2.77,3.78,4.57),fall=beat(t,3.78,4.46,4.46,4.64)
 const recoil=beat(t,1,1.35,1.35,1.56)+beat(t,2.32,2.61,2.61,2.92)
 const lean=reach+.74*grab-.31*recoil+.34*look
 const x=46+10*lean+breath, y=35+4*lean+3*look+.8*breath
 const S=(u,v)=>[32+11*lean+u,62+.54*(y-36)+v]
 path(['M',8,119,'C',8,84,S(-17,-2),S(13,-8),'L',S(23,-6),
   'C',S(30,10),S(27,33),S(37,46),'L',S(34,49),54,118,'Z'])
 if(!small)open(['M',S(1,-5),'Q',S(11,6),S(26,2)])
 circle(x,y,25,small?5:4.35)
 const cx=122,cy=58,R=29
 const a=(12+4*swipe-2*recoil)*pi/180,c=Math.cos(a),s=Math.sin(a)
 const G=(u,v)=>[cx+u*c-v*s,cy+u*s+v*c]
 // The stand and rotating grid stay in the globe's plane.
 path(['M',110,86,'L',108,109,'L',97,114,'Q',94,118,100,118,'H',138,
  'Q',141,114,136,113,'L',121,109,'L',121,85,'Z'],small?4.45:3.65)
 circle(cx,cy,R,w)
 open(['M',G(-R,0),'Q',G(0,6),G(R,0)],detail)
 const spin=(small ? .25 : 1/6)*pi+2*pi*ease((t-.57)/1.53)+2*pi*ease((t-3.78)/1.20)
 for(let i=0;i<(small?4:6);i++){
    const meridian=spin+i*2*pi/(small?4:6),off=R*Math.sin(meridian)
    open(['M',G(0,-R),'C',G(off*.552,-R),G(off,-.552*R),G(off,0),
      'C',G(off,.552*R),G(off*.552,R),G(0,R)],(small?3.55:2.85)*ease(Math.cos(meridian)*3))
 }
 const whoosh=beat(t,.78,1.04,1.24,1.55)
 for(const [u,v] of [[-21,-29],[-28,-33]]) open(['M',cx+u,cy+v,'q',8*whoosh,-7*whoosh,19*whoosh,-7*whoosh],whoosh*detail)
 const px=119-26*lift-10*fall,py=62+14*lift+41*fall-6*recoil
 const ang=(-5*lift+13*fall+2*breath)*pi/180
 const P=(u,v)=>[px+paper*(u*Math.cos(ang)-v*Math.sin(ang)),py+paper*(v*Math.cos(ang)+u*Math.sin(ang))]
 // Folded corner and a short drop into the download tray.
 const page=['M',P(-17,-24),'L',P(6,-24),P(18,-12),P(18,24),P(-17,24),'Z']
 path(page,paper*9,'black','black')
 path(page,paper*w)
 if(!small)open(['M',P(6,-24),'L',P(6,-12),P(18,-12)],paper*detail)
 const dy=6*beat(t,2.26,2.63,2.71,3.04)+5*beat(t,3.1,3.4,3.46,3.72)
 open(['M',P(3,-11+dy),'L',P(3,5+dy),'M',P(-4,-2+dy),'L',P(3,6+dy),P(10,-2+dy)],paper*(small?4.15:3.55))
 if(!small)open(['M',P(-8,16),'L',P(10,16)],paper*2.9)
 // Thumb reaches out to spin, then reverses to bring the sheet closer.
 const [tx,ty]=P(-21,11)
 const carry=beat(t,1.98,2.25,4.03,4.39)
 const gx=mix(65+31*reach+18*swipe+28*grab,tx,carry)
 const gy=mix(92-32*reach+17*swipe-14*grab,ty,carry)
 const ex=30+20*reach+11*swipe+16*grab+5*look,ey=106-13*reach-6*swipe-10*grab
 const angle=Math.atan2(gy-ey,gx-ex),ux=Math.cos(angle),uy=Math.sin(angle)
 const A=(u,v)=>[gx+u*ux-v*uy,gy+u*uy+v*ux], E=(u,v)=>[ex+u*ux-v*uy,ey+u*uy+v*ux]
 path(['M',ex-11,ey,'C',ex-13,ey-13,S(-14,2),S(2,3),
   'Q',S(17,2),S(15,17),'L',ex+11,ey,'Q',ex,ey+15,ex-11,ey,'Z'])
 path(['M',A(-9,-9),'Q',A(-6,0),A(-9,10),
   'C',A(-13,12),E(4,12),E(0,12),
   'C',E(-15,12),E(-14,-11),E(-1,-11),'Q',A(-14,-11),A(-9,-9),'Z'])
 if(!small)open(['M',A(-14,-10),'Q',A(-12,1),A(-15,10)],2.8)
 path(['M',A(-8,-8),'C',A(-3,-13),A(8,-12),A(10,-7),
   'Q',A(12,-2),A(8,0),'C',A(15,5),A(5,12),A(-8,9),'Q',A(-5,0),A(-8,-8),'Z'])
 if(!small)open(['M',A(8,0),'L',A(3,0)],2.8)
 const pop=beat(t,2.24,2.49,2.68,2.88)
 for(const [u,v,m,n] of [[-29,-4,-9,-1],[-25,-15,-5,-7]])open(['M',x+u,y+v,'l',m*pop,n*pop],pop*(small?4.6:3.65))
 open(['M',6,119,'H',155],small?4.6:3.8)
 return layers
}
