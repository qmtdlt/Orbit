import {drawing,hold,phase,pulse,point} from './link-shared.mjs'
export const duration=5
export function draw(t,small=false){
  const {w,head,path,open,finish}=drawing(small)
  const breath=Math.sin(t*4*Math.PI/5)
  const first=hold(t,.12,.78,.82,1.27)
  const look=hold(t,1.05,1.56,1.79,2.17)
  const second=hold(t,1.98,2.29,2.36,2.62)
  const join=hold(t,2.66,3.03,3.78,4.32)
  const jerk=pulse(t,3.82,4.17,4.51)
  const amount=.68*first+.74*second+1.32*join-.32*jerk
  const x=80-12*look+7*second+4*first+3*breath
  const y=35+7*look+4*first-3*join+2*jerk+.9*breath
  const s=point(80-7*look,62+.46*(y-35))
  path(['M',14,106,'C',14,85,s(-44,2),s(-14,-6),'Q',s(0,-9),s(16,-6),
    'C',s(45,1),145,85,146,106,'Q',146,119,130,119,'L',30,119,'Q',14,119,14,106,'Z'])
  if(!small)open(['M',s(-17,-4),'Q',s(0,15),s(18,-4)])
  head(x,y)
  const level=85+1.3*breath-3*join
  for(const dir of [1,-1]){
    const cx=80-dir*(44-15*amount)
    const cy=level+dir*(3*(1-join)-7*first-8*look-3*second)
    const P=(u,v)=>[cx+u*dir,cy+v]
    const end=dir===1?6:154
    const ex=80-dir*(53-5*join)
    // Cable passes behind the wrist and out to the edge of the table.
    open(['M',P(0,1),'C',P(-25,0),end,92,end,111],w)
    path(['M',ex-12*dir,107,'Q',ex-13*dir,98,P(-9,2),
      'Q',P(-1,6),P(10,6),'Q',P(7,21),ex+13*dir,111,'C',ex+9*dir,122,ex-12*dir,121,ex-12*dir,107,'Z'])
    if(!small)open(['M',P(-11,10),'Q',P(-3,17),P(6,15)],2.7)
    const inner=dir===1?24:25
    const plug=['M',P(-12,-5),'L',P(8,-5),P(8,-10),'Q',P(8,-12),P(12,-12),
      'L',P(inner,-12),P(inner,12),P(12,12),'Q',P(8,12),P(8,9),'L',P(8,5),P(-12,5),'Z']
    path(plug,w+4,'black','black')
    path(plug,w)
    if(dir===1){
      for(const yy of [-5,5])open(['M',P(inner,yy),'L',P(inner+10,yy)],small?4.1:3.4)
    }else if(!small)open(['M',P(19,-11),'L',P(19,11)],2.7)
    path(['M',P(-10,2),'C',P(-14,-12),P(0,-14),P(7,-7),
          'Q',P(12,0),P(7,8),'Q',P(-6,14),P(-10,2),'Z'])
    if(!small)open(['M',P(7,-6),'Q',P(2,-5),P(1,-1)],2.7)
  }
  const pop=hold(t,3,3.15,3.5,3.81)
  for(const [u,v] of [[-29,-8],[29,-8]]){
    open(['M',x+u,y+v,'l',Math.sign(u)*10*pop,-6*pop],(small?4.7:3.9)*pop)
  }
  const spark=hold(t,3,3.22,3.4,3.73)
  for(const [dx,dy] of [[-7,6],[0,9],[7,6]])
    open(['M',80+dx,level+18,'l',dx*spark*.7,dy*spark],(small?4.1:3.3)*spark)
  return finish()
}
