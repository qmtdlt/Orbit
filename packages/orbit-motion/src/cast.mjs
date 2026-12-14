// Shared construction lines for the 160 × 128 desk scenes.
// Coordinate system is always local to this one icon, including motion marks.
export const tau=Math.PI*2, {sin,cos}=Math
export function ramp(t,a,b){
  const f=Math.min(1,Math.max(0,(t-a)/(b-a)))
  return f*f*(3-2*f)
}
export const beat=(t,a,b,c,d)=>ramp(t,a,b)-ramp(t,c,d)
export const bump=(t,a,b,c)=>beat(t,a,b,b,c)
export const round=v=>Math.round(v*100)/100
export function at(x,y,r=0,scale=1){
 const c=cos(r)*scale,s=sin(r)*scale
 return (u,v)=>[x+c*u-s*v,y+s*u+c*v]
}
export function art(small){
 const layers=[], w=small?4.85:4, d=small?4:3.05
 function path(a,stroke=w,fill='black',ink='white'){
   const coords=a.flat().map(v=>typeof v==='number'?round(v):v)
   layers.push({tag:'path',ink,fill,stroke,attrs:{d:coords.join(' ')}})
 }
 const line=(a,stroke=d)=>path(a,stroke,'none')
 function cut(a,stroke=w,pad=4){path(a,stroke+pad,'black','black');path(a,stroke)}
 function circle(x,y,r,s=w,fill='black',ink='white'){
   layers.push({tag:'circle',attrs:{cx:round(x),cy:round(y),r:round(r)},stroke:s,fill,ink})
 }
 const dot=(x,y,r)=>circle(x,y,r,0,'white','none')
 function box(X,Y,width,height,radius=5){
   const x=X+width,y=Y+height,r=radius
   return ['M',X+r,Y,'H',x-r,'Q',x,Y,x,Y+r,'V',y-r,'Q',x,y,x-r,y,
           'H',X+r,'Q',X,y,X,y-r,'V',Y+r,'Q',X,Y,X+r,Y,'Z']
 }
 function head(x,y){circle(x,y,25,small?5:4.35)}
 function side(x,y,elbow=30){
   const sx=34+.57*(x-55),sy=62+.47*(y-35)
   const S=at(sx,sy)
   path(['M',10,119,'C',9,87,S(-22,0),S(10,-8),'Q',S(24,-10),S(30,2),
         'C',S(38,20),71,102,69,119,'Z'])
   if(!small)line(['M',S(1,-4),'Q',S(12,6),S(28,0)])
   path(['M',elbow-11,108,'C',elbow-13,94,S(-10,4),S(2,3),'Q',S(16,2),S(14,18),
     'L',elbow+12,108,'Q',elbow,122,elbow-11,108,'Z'])
   head(x,y)
 }
 function front(x,y,l=16,r=144){
   const sy=57+(y-34)*.46,sx=80+.51*(x-80)
   path(['M',l,110,'C',l,76,sx-36,sy,sx-16,sy,'Q',sx,sy-5,sx+16,sy,
      'C',sx+36,sy,r,76,r,110,'Q',r,119,r-9,119,'H',l+9,'Q',l,119,l,110,'Z'])
   if(!small)line(['M',sx-18,sy,'Q',sx,sy+21,sx+19,sy])
   head(x,y)
 }
 // Wrist and elbow share a local axis. This keeps the sleeve tangent to the hand.
 function arm(ex,ey,gx,gy,opt={}){
   const a=Math.atan2(gy-ey,gx-ex),E=at(ex,ey,a),G=at(gx,gy,a)
   const sleeve=['M',G(-9,-9.7),'Q',G(-6,0),G(-9,10),'C',G(-13,12),E(4,12),E(0,12),
     'C',E(-15,12),E(-15,-11.5),E(0,-11.5),'Q',G(-13,-11.5),G(-9,-9.7),'Z']
   if(opt.cut)cut(sleeve,w,3)
   else path(sleeve)
   if(!small)line(['M',G(-15,-10.5),'Q',G(-12,1),G(-15,11)],2.8)
   const H=at(gx,gy,a+(opt.turn||0))
   if(opt.palm){
     path(['M',G(-8,-9),'Q',H(2,-17),H(7,-9),'C',H(11,-12),H(18,-8),H(16,-1),
       'C',H(16,8),H(6,11),G(-8,9),'Q',G(-5,0),G(-8,-9),'Z'])
     if(!small)line(['M',H(7,-9),'L',H(7,-4)],2.9)
   }else{
     path(['M',G(-8,-9),'C',H(5,-16),H(13,-7),H(12,0),
       'C',H(12,9),H(3,12),G(-8,9),'Q',G(-5,0),G(-8,-9),'Z'])
     if(!small)line(['M',H(11,-4),'Q',H(6,-5),H(2,-1)],2.8)
   }
 }
 function flash(x,y,f,side=1){
   for(const [u,v,du,dv] of [[26,-15,7,-7],[31,-4,9,-2]])
     line(['M',x+side*u,y+v,'l',f*side*du,f*dv],(small?4.6:3.55)*f)
 }
 function star(x,y,f){
   const size=8*f
   line(['M',x-size,y,'h',2*size,'M',x,y-size,'v',2*size],(small?4.5:3.2)*f)
 }
 function finish(){
   path(['M',0,119,'H',160,'V',128,'H',0,'Z'],0,'black','black')
   line(['M',6,119,'H',155],small?4.6:3.8)
   return layers
 }
 return {small,layers,w,d,line,path,cut,box,circle,dot,arm,head,side,front,flash,star,finish}
}
