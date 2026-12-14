import {drawing,hold,phase,pulse,point} from './link-shared.mjs'
export const duration=5
export function draw(t,small=false){
  const {path,open,w,profile,sleeve,grip,finish}=drawing(small)
  const breath=Math.sin(t*Math.PI*4/5)
  const ready=hold(t,.08,.85,1.48,1.82)
  const pull=hold(t,1.12,1.48,1.51,1.87)
  const toss=hold(t,1.52,1.99,2.19,3.38)
  const chase=hold(t,1.66,2.38,2.9,3.85)
  const reach=hold(t,3.12,3.68,3.93,5)
  const flex=pulse(t,1.85,2.06,2.43)
  const ex=32+22*toss+10*reach-5*pull,ey=106-9*ready-22*toss-4*pull
  const gx=85+2*ready-14*pull+19*toss+10*reach
  const gy=92-12*ready+8*pull-29*toss+13*reach+breath*.7
  const hx=52-12*pull+10*chase+17*reach+breath
  const hy=35+breath-3.5*chase+13*reach+4*pull
  profile(hx,hy,35+9*chase+10*reach-4*pull,67+7*reach+breath,ex,ey)
  const hand=sleeve(ex,ey,gx,gy)
  // Let the leading edge leave the hand first. A second folded sheet comes up from the desk.
  const air=phase(t,1.91,3.12)
  const newSheet=phase(t,3.12,3.61)
  const visible=1-phase(t,2.82,3.1)+phase(t,3.62,4.27)
  const fly=air-newSheet
  const bank=-.30-.12*ready+.23*pull-.09*toss-.12*Math.sin(air*Math.PI)-.14*fly+.14*reach
  const P=point(gx+52*fly,gy-4-54*fly-1.5*Math.sin(Math.PI*air),bank,.89*visible*(1-.78*fly))
  const plane=['M',P(-5,-4),'L',P(-12,-24),P(63,-14),P(8,10),P(1,2),P(-5,5),'Z']
  path(plane,(w+5)*visible,'black','black')
  path(plane,w*visible)
  open(['M',P(-5,-4),'L',P(63,-14)],visible*(small?4:3.4))
  if(!small)open(['M',P(1,2),'L',P(35,-9)],visible*2.4)
  grip(hand,hold(t,1.8,2.03,2.37,3.16))
  const trail=hold(t,2.26,2.54,2.75,3.10)
  const u=phase(t,2.05,3.1)
  for(const [x,y,len,r] of [[91,52,16,14],[98,58,14,11]]){
    open(['M',x+u*25,y-u*16,'q',len*trail*.64,-r*trail*.18,len*trail,-r*trail],trail*(small?4.3:3.5))
  }
  const pop=pulse(t,1.82,2.01,2.24)
  open(['M',hx-32,hy,'l',-10*pop,1*pop,'M',hx-27,hy-14,'l',-8*pop,-4*pop],pop*(small?4.4:3.6))
  return finish()
}
