// Common outline and elbow-to-wrist geometry for the three connection scenes.
export const phase=(t,a,b)=>{const u=Math.min(1,Math.max(0,(t-a)/(b-a)));return u*u*(3-2*u)}
export const hold=(t,a,b,c,d)=>phase(t,a,b)-phase(t,c,d)
export const pulse=(t,a,b,c)=>hold(t,a,b,b,c)
export const point=(x,y,r=0,scale=1)=>{
  const c=Math.cos(r)*scale,s=Math.sin(r)*scale
  return (u,v)=>[x+u*c-v*s,y+u*s+v*c]
}
const round=x=>Math.round(x*100)/100
export function drawing(small) {
  const layers=[],w=small?4.8:4.05,detail=small?4:3.15
  const path=(d,stroke=w,fill='black',ink='white')=>layers.push({tag:'path',stroke,fill,ink,attrs:{d:d.flat().map(x=>typeof x==='number'?round(x):x).join(' ')}})
  const open=(d,stroke=detail)=>path(d,stroke,'none')
  const head=(x,y)=>layers.push({tag:'circle',stroke:small?5:4.35,fill:'black',ink:'white',attrs:{cx:round(x),cy:round(y),r:25}})
  function profile(x,y,sx,sy,ex,ey){
    const S=point(sx,sy)
    path(['M',9,119,'C',9,84,S(-21,-2),S(11,-8),'L',S(22,-5),
      'C',S(34,10),S(38,26),71,117,'L',69,119,'Z'])
    if(!small)open(['M',S(-1,-5),'Q',S(10,6),S(26,2)])
    head(x,y)
    const a=Math.atan2(ey-sy,ex-sx)
    const A=point(sx,sy,a), E=point(ex,ey,a)
    path(['M',A(0,11),'C',A(-14,9),A(-13,-11),A(1,-11),
      'Q',E(-14,-12),E(0,-11),'Q',E(14,0),E(0,11),'Q',E(-11,12),A(0,11),'Z'])
  }
  function sleeve(ex,ey,gx,gy){
    const a=Math.atan2(gy-ey,gx-ex)
    const A=point(gx,gy,a),E=point(ex,ey,a)
    path(['M',A(-9,-9),'Q',A(-6,0),A(-9,10),
      'C',A(-13,12),E(5,12),E(0,12),'C',E(-15,12),E(-15,-11),E(0,-11),'Q',A(-14,-11),A(-9,-9),'Z'])
    if(!small)open(['M',A(-14,-10),'Q',A(-11,0),A(-15,10)],2.8)
    return A
  }
  function grip(A,spread=0){
    path(['M',A(-8,-8),'C',A(-2,-13),A(11+spread*7,-12),A(11+spread*7,-2),
      'C',A(12+spread,6),A(5,11),A(-8,9),'Q',A(-5,0),A(-8,-8),'Z'])
    if(!small)open(['M',A(10+spread*4,-4),'Q',A(5,-6),A(1,-2)],2.85)
  }
  const finish=()=>{open(['M',6,119,'H',155],small?4.6:3.8);return layers}
  return {layers,w,detail,path,open,head,profile,sleeve,grip,finish}
}
