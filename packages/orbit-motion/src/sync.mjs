import {drawing,hold,phase,pulse,point} from './link-shared.mjs'
export const duration=5
export function draw(t,small=false){
  const {profile,sleeve,grip,w,detail,path,open,finish}=drawing(small)
  const breath=Math.sin(4*Math.PI*t/5)
  const first=hold(t,.17,.99,1.32,2.09)
  const second=hold(t,2.29,2.83,3.05,3.56)
  const settle=hold(t,3.66,4.08,4.18,4.67)
  const lean=first+.94*second+.33*settle
  const lift=hold(t,.42,1.25,1.41,2.01)+hold(t,2.35,2.98,3.18,3.65)
  const drawBack=hold(t,.55,1.21,1.44,1.91)+hold(t,2.51,2.97,3.21,3.56)
  const ex=28-4*drawBack,ey=106-3*lean
  const hx=54-6*lean+8*settle+1.1*breath
  const hy=39-7*lean+6*settle+.8*breath
  profile(hx,hy,38-4*lean+6*settle,68-4*lean+3*settle,ex,ey)
  const stack=['M',75,103,'L',87,87,143,87,152,103,'V',112,'Q',152,115,148,115,
    'H',75,'Q',71,115,71,110,'Q',71,106,75,103,'Z']
  path(stack,small?4.3:3.7)
  open(['M',74,104,'H',151],detail)
  if(!small)open(['M',95,109,'H',138],2.5)
  // Turn a sheet out of the stack while the arrows trade places.
  const gx=78-9*drawBack,gy=94-17*lift+breath*.6
  const tilt=-.03*lift+.06*drawBack
  const P=point(gx,gy,tilt)
  const page=['M',P(0,6),'L',P(9,-9),'Q',P(32,-8),P(61,-9),'L',P(70,6),'Q',P(37,9),P(0,6),'Z']
  path(page,small?4.2:3.45)
  if(!small)open(['M',P(18,-1),'L',P(35,-1),'M',P(42,-1),'L',P(53,-1)],2.75)
  const A=sleeve(ex,ey,gx,gy)
  grip(A)
  const angle=(phase(t,.35,2.12)+phase(t,2.27,4.09))*Math.PI
  const spin=hold(t,.45,1.07,1.36,2.24)+hold(t,2.46,2.93,3.15,3.92)
  const radius=21+1.3*spin
  for(const a of [angle,angle+Math.PI]){
    const Q=point(119,44-12*lift,a,radius/25)
    open(['M',Q(-24,-6),'C',Q(-18,-31),Q(17,-33),Q(25,-2)],small?5.2:4.35)
    open(['M',Q(13,-9),'L',Q(25,-2),Q(32,-14)],small?5.2:4.35)
  }
  const click=pulse(t,3.86,4.08,4.38)
  open(['M',hx-30,hy-10,'l',-8*click,-4*click,'M',hx-32,hy+2,'l',-9*click,1*click],click*(small?4.3:3.5))
  return finish()
}
