"use strict";
const $=i=>document.getElementById(i),mk=(t,p={},...c)=>{const e=Object.assign(document.createElement(t),p);e.append(...c);return e};
const b64=s=>{const b=atob(s.trim()),u=new Uint8Array(b.length);for(let i=0;i<b.length;i++)u[i]=b.charCodeAt(i);return u};
const gunzip=u=>new Response(new Blob([u]).stream().pipeThrough(new DecompressionStream("gzip"))).arrayBuffer();

// ───────── Engine: the same Swift code as the Mac app, compiled for the browser, in its own thread
function engineHost(post){
  let e,mem;
  const wasi=new Proxy({},{get:(_,k)=>(...a)=>{const d=new DataView(mem.buffer);
    if(k==="random_get"){crypto.getRandomValues(new Uint8Array(mem.buffer,a[0],a[1]));return 0}
    if(k==="fd_write"){let n=0;for(let i=0;i<a[2];i++)n+=d.getUint32(a[1]+8*i+4,true);d.setUint32(a[3],n,true);return 0}
    if(k==="proc_exit")throw Error("engine stopped");
    if(k.endsWith("sizes_get")){d.setUint32(a[0],0,true);d.setUint32(a[1],0,true);return 0}
    return k.startsWith("fd_")?8:0}});
  const floats=n=>new Float32Array(mem.buffer,e.tt_floats(),n).slice();
  const load=(d,w,h)=>{const n=w*h*4,p=e.tt_alloc(n);new Uint8Array(mem.buffer,p,n).set(new Uint8Array(d));e.tt_load(p,w,h);e.tt_free(p)};
  return async m=>{let inside=false,size=null;try{
    if(m.file){let b;try{b=await createImageBitmap(m.file)}catch{return post({id:m.id,error:"Damaged, or not a picture."})}
      const w=b.width,h=b.height;if(w*h>14e7)return post({id:m.id,error:"The picture is too large for the browser. Use the Mac app for this one."});
      const c=self.OffscreenCanvas?new OffscreenCanvas(w,h):Object.assign(document.createElement("canvas"),{width:w,height:h}),x=c.getContext("2d",{willReadFrequently:true});x.fillStyle="#fff";x.fillRect(0,0,w,h);x.drawImage(b,0,0);b.close();
      const d=x.getImageData(0,0,w,h).data.buffer;inside=true;size=[w,h];load(d,w,h)}
    inside=true;
    if(m.wasm){const r=await WebAssembly.instantiate(m.wasm,{wasi_snapshot_preview1:wasi});e=r.instance.exports;mem=e.memory;e._initialize();return post({ready:1})}
    if(m.rgba)return load(m.rgba,m.w,m.h);
    if(m.scan){const s=m.scan,r=s.region||[0,0,0,0];if(e.tt_analyse(s.polarity,s.even?1:0,s.denoise,s.threshold,s.noise,...r))return post({id:m.id,none:1});
      if(!m.file){const ed=floats(e.tt_edges()),sp=floats(e.tt_specks());post({id:m.id,edges:ed,specks:sp})}}
    if(m.args){const p=e.tt_alloc(m.args.length*8);new Float64Array(mem.buffer,p,m.args.length).set(m.args);const n=e.tt_refine(p,m.nb,m.nk,m.no??-1);e.tt_free(p);
      post({id:m.id,size,out:new Float64Array(mem.buffer,e.tt_result(),n).slice()})}
  }catch(x){post({id:m.id,error:/memory|allocat/i.test(x.message)?"There was not enough memory for this picture.":"The engine stopped on this picture.",fatal:inside})}};
}
const NOENGINE="The engine cannot run in this window. Download the file and open it in Chrome.";
let wasm=null,threads=true;
/** Starts an engine in its own thread, or inside the page where a preview or browser forbids threads. */
function engine(get){
  const E={send:null,kill(){dead=true;w?.terminate()}};let w=null,settled=false,dead=false;const early=[];
  E.send=(m,x)=>early.push([m,x]);
  const go=f=>{E.send=f;for(const a of early.splice(0))f(...a)};
  const local=()=>{if(settled||dead)return;settled=true;threads=false;let q=Promise.resolve();const host=engineHost(m=>{if(!dead)get(m)});
    const put=m=>{q=q.then(()=>new Promise(r=>setTimeout(r,25))).then(()=>dead||host(m))};put({wasm});go(put)};
  if(!threads){local();return E}
  try{
    w=new Worker(URL.createObjectURL(new Blob(["const h=("+engineHost+")(m=>self.postMessage(m));self.onmessage=e=>h(e.data)"],{type:"text/javascript"})));
    const t=setTimeout(()=>{w.terminate();local()},6000);
    w.onerror=e=>{e.preventDefault?.();clearTimeout(t);if(dead)return;if(!settled){w.terminate();local()}else get({error:"The engine stopped on this picture.",fatal:true,crash:true})};
    w.onmessage=({data:m})=>{if(dead)return;if(m.ready){clearTimeout(t);if(settled)return;settled=true;go((m,x)=>w.postMessage(m,x))}get(m)};
    w.postMessage({wasm});
  }catch{local()}
  return E;
}
let main=null;const send=(m,x)=>main.send(m,x);

// ───────── State
const PRE={subtle:{smooth:.25,anchors:.25,shape:.85,corners:.6,handles:.35,detail:.8,round:.2,straight:.1},professional:{smooth:.55,anchors:.55,shape:.65,corners:.5,handles:.6,detail:.55,round:.25,straight:.3},precision:{smooth:.8,anchors:.75,shape:.45,corners:.45,handles:.8,detail:.35,round:.3,straight:.5}};
const NOTE={subtle:"Stays closest to the scan. Clears pixel steps and small ripples, with a few more nodes.",professional:"Redraws letters in clean single sweeps with lightly rounded tips, and nodes on the extrema. Bumps go and worn ends are completed.",precision:"The fewest nodes and the smoothest curves. Small irregularities are reshaped, so protect details by hand.",custom:"Custom settings."};
let src=null,doc=null,view={mode:"split",anchors:true,handles:true,outlines:true,points:false,grid:false,shift:false,specks:false,loupe:false,ext:true,fresh:true};
let tool="select",sel=new Set,nodes=new Set,brush=30,edges=null,specks=null,scanKey="",ready=false,running=false,again=false,job=0,fmt="svg";
const undoS=[],redoS=[],cache=new Map;
const SCAN={polarity:0,even:true,denoise:0,threshold:.5,noise:.4,region:null},argsOf=s=>[s.smooth,s.anchors,s.shape,s.corners,s.handles,s.detail,s.thick||0,s.round,s.straight,s.ext?1:0];
const fresh=()=>({set:{...PRE.professional,thick:0,ext:true},extOnly:null,scan:{...SCAN},strokes:[],keep:[],hidden:[],edited:{},fills:{},fill:"#000000",bg:null,els:[],rep:null});
// Snapshots share unchanged elements; an edited element is always replaced, never altered in place.
const snap=()=>({...doc,set:{...doc.set},scan:{...doc.scan},extOnly:doc.extOnly&&doc.extOnly.slice(),strokes:doc.strokes.slice(),keep:doc.keep.slice(),hidden:doc.hidden.slice(),edited:{...doc.edited},fills:{...doc.fills},els:doc.els.slice()});
function remember(before=snap()){undoS.push(before);if(undoS.length>200)undoS.shift();redoS.length=0;ui()}
function step(from,to){if(!from.length)return;to.push(snap());doc=from.pop();job++;running=false;again=false;busy();sel.clear();nodes.clear();cache.clear();if(JSON.stringify(doc.scan)!==scanKey)run(true);syncInputs();ui();draw()}
const cloneEl=e=>({...e,paths:e.paths.map(p=>({...p,n:p.n.map(q=>q.slice())}))});

// ───────── Running the engine: newest settings win
function busy(t){$("foot").classList.toggle("busy",!!t);if(t)$("stat").textContent=t;else hint()}
function run(keepArt=false){
  if(!src||!ready)return;if(running){again=true;return}
  running=true;const id=++job,k=JSON.stringify(doc.scan),need=k!==scanKey,s=doc.set;
  busy(need?"Reading the ink edges…":"Refining curves…");
  const b=doc.strokes.flat(),args=[...argsOf(s),...b,...doc.keep,...(doc.extOnly||[])];
  pend={id,k,need,keepArt};send({id,scan:need?doc.scan:null,args:Float64Array.from(args),nb:doc.strokes.length,nk:doc.keep.length,no:doc.extOnly?doc.extOnly.length:-1});
}
let pend=null;
function receive(m){
  if(m.ready){ready=true;hint();if(src)start();return}
  if(m.error&&!ready){$("stat").textContent=NOENGINE;return}
  if(m.id!=null&&m.id!==job)return;
  if(m.edges){edges=m.edges;specks=m.specks;scanKey=pend.k;return}
  running=false;
  if(m.none||m.error){busy();$("stat").textContent=m.none?"No ink was found. Move the ink threshold, or switch between dark and light ink.":m.error;scanKey="";if(m.fatal){main.kill();ready=false;main=engine(receive)};again=false;return}
  if(m.out&&!pend.keepArt)merge(m.out,pend.need);
  busy();ui();draw();if(again){again=false;run()}
}
/** Turns an engine result into elements. */
function parseOut(o){const els=[];let i=19;for(let k=0;k<o[18];k++){const e={id:o[i],kind:o[i+1],paths:[]};let np=o[i+2];i+=3;
    while(np--){const p={hole:o[i],n:[]};let n=o[i+1];i+=2;while(n--){p.n.push(Array.from(o.subarray(i,i+9)));i+=9}e.paths.push(p)}
    e.b=bounds(e);els.push(e)}return els}
function merge(o,fresh){
  const els=parseOut(o).filter(e=>!doc.hidden.includes(e.id)).map(e=>!fresh&&doc.edited[e.id]?withExtrema(doc.els.find(x=>x.id===e.id)||e):e);
  if(fresh&&Object.keys(doc.fills).length){const f={};for(const x of doc.els)if(doc.fills[x.id]){const c=els.find(y=>Math.hypot(y.b[0]+y.b[2]-x.b[0]-x.b[2],y.b[1]+y.b[3]-x.b[1]-x.b[3])<6);if(c)f[c.id]=doc.fills[x.id]}doc.fills=f}
  doc.els=els;doc.rep=Array.from(o.subarray(0,18));cache.clear();
  const ids=new Set(els.map(e=>e.id));for(const s of sel)if(!ids.has(s))sel.delete(s);nodes.clear();
}

// ───────── Geometry. A node is [x, y, inX, inY, outX, outY, kind, shift]; kind 0 symmetrical, 1 smooth, 2 corner, 3 cusp
const near=(a,b,c,d)=>Math.abs(a-c)+Math.abs(b-d)<1e-3;
const segm=(p,i)=>{const a=p.n[i],b=p.n[(i+1)%p.n.length];return[a[0],a[1],a[4],a[5],b[2],b[3],b[0],b[1]]};
const isLine=s=>near(s[0],s[1],s[2],s[3])&&near(s[4],s[5],s[6],s[7]);
const pt=(s,t)=>{const u=1-t,a=u*u*u,b=3*u*u*t,c=3*u*t*t,d=t*t*t;return[a*s[0]+b*s[2]+c*s[4]+d*s[6],a*s[1]+b*s[3]+c*s[5]+d*s[7]]};
function bounds(e){let a=1e9,b=1e9,c=-1e9,d=-1e9;for(const p of e.paths)for(let i=0;i<p.n.length;i++){const s=segm(p,i);for(let k=0;k<=8;k++){const[x,y]=pt(s,k/8);a=Math.min(a,x);b=Math.min(b,y);c=Math.max(c,x);d=Math.max(d,y)}}return[a,b,c,d]}
function split(s,t){const m=(a,b)=>[s[a]+(s[b]-s[a])*t,s[a+1]+(s[b+1]-s[a+1])*t],L=(p,q)=>[p[0]+(q[0]-p[0])*t,p[1]+(q[1]-p[1])*t];const a=m(0,2),b=m(2,4),c=m(4,6),d=L(a,b),e=L(b,c);return{a,d,p:L(d,e),e,c}}
function nearest(s,x,y){let bt=0,bd=1e18;for(let i=0;i<=24;i++){const q=pt(s,i/24),d=(q[0]-x)**2+(q[1]-y)**2;if(d<bd){bd=d;bt=i/24}}let lo=Math.max(0,bt-1/24),hi=Math.min(1,bt+1/24);for(let i=0;i<24;i++){const a=lo+(hi-lo)/3,b=hi-(hi-lo)/3,p=pt(s,a),q=pt(s,b);if((p[0]-x)**2+(p[1]-y)**2<(q[0]-x)**2+(q[1]-y)**2)hi=b;else lo=a}const t=(lo+hi)/2,q=pt(s,t);return[t,Math.hypot(q[0]-x,q[1]-y)]}
const unit=(x,y)=>{const l=Math.hypot(x,y)||1;return[x/l,y/l]};
const tanOut=(p,i)=>{const s=segm(p,i);for(const k of[2,4,6])if(!near(s[k],s[k+1],s[0],s[1]))return unit(s[k]-s[0],s[k+1]-s[1]);return[1,0]};
const tanIn=(p,i)=>{const s=segm(p,(i+p.n.length-1)%p.n.length);for(const k of[4,2,0])if(!near(s[k],s[k+1],s[6],s[7]))return unit(s[6]-s[k],s[7]-s[k+1]);return[1,0]};
/** Least-squares cubic through ordered points with fixed end directions. */
function fitCubic(P,t0,t1){const n=P.length,A=P[0],B=P[n-1];let L=0;const u=[0];for(let i=1;i<n;i++){L+=Math.hypot(P[i][0]-P[i-1][0],P[i][1]-P[i-1][1]);u.push(L)}for(let i=0;i<n;i++)u[i]/=L;let best=null,be=1e18;
  for(let pass=0;pass<8;pass++){let a=0,b=0,c=0,x=0,y=0;for(let i=1;i<n-1;i++){const t=u[i],s=1-t,b0=s*s*s,b1=3*s*s*t,b2=3*s*t*t,b3=t*t*t,rx=P[i][0]-A[0]*(b0+b1)-B[0]*(b2+b3),ry=P[i][1]-A[1]*(b0+b1)-B[1]*(b2+b3);a+=b1*b1;b+=b1*b2*(t0[0]*t1[0]+t0[1]*t1[1]);c+=b2*b2;x+=b1*(t0[0]*rx+t0[1]*ry);y+=b2*(t1[0]*rx+t1[1]*ry)}
    const d=a*c-b*b;let p=Math.abs(d)>1e-12?(x*c-y*b)/d:L/3,q=Math.abs(d)>1e-12?(a*y-b*x)/d:L/3;p=Math.max(.05*L,Math.min(.8*L,p));q=Math.max(.05*L,Math.min(.8*L,q));
    const s=[A[0],A[1],A[0]+t0[0]*p,A[1]+t0[1]*p,B[0]+t1[0]*q,B[1]+t1[1]*q,B[0],B[1]];let e=0;for(let i=1;i<n-1;i++){const[t,dd]=nearest(s,P[i][0],P[i][1]);u[i]=t;e=Math.max(e,dd)}if(e<be){be=e;best=s}else break}return best}
const ops={
  insert(p,i,t){const s=segm(p,i),n=p.n.length,j=(i+1)%n;if(isLine(s)){const q=[s[0]+(s[6]-s[0])*t,s[1]+(s[7]-s[1])*t];p.n.splice(i+1,0,[...q,...q,...q,2,0]);return i+1}
    const r=split(s,t);p.n[i][4]=r.a[0];p.n[i][5]=r.a[1];p.n[j][2]=r.c[0];p.n[j][3]=r.c[1];for(const k of[i,j])if(p.n[k][6]===0)p.n[k][6]=1;p.n.splice(i+1,0,[...r.p,...r.d,...r.e,1,0]);return i+1},
  remove(p,i){const n=p.n.length;if(n<3)return;const a=(i+n-1)%n,b=(i+1)%n,s=segm(p,a),q=segm(p,i);if(isLine(s)&&isLine(q)){p.n[a][4]=p.n[a][0];p.n[a][5]=p.n[a][1];p.n[b][2]=p.n[b][0];p.n[b][3]=p.n[b][1]}else{const P=[],L=c=>{let l=0;for(let k=0;k<12;k++){const u=pt(c,k/12),v=pt(c,(k+1)/12);l+=Math.hypot(u[0]-v[0],u[1]-v[1])}return l},l0=L(s),m0=Math.max(1,Math.min(47,Math.round(48*l0/Math.max(l0+L(q),1e-9)))),m1=48-m0;for(let k=0;k<m0;k++)P.push(pt(s,k/m0));for(let k=0;k<=m1;k++)P.push(pt(q,k/m1));const t=tanIn(p,b);let f=fitCubic(P,tanOut(p,a),[-t[0],-t[1]]);
    // De Casteljau backwards: where the anchor merely divided one curve, this gives that curve back exactly.
    const z=p.n[i],li=Math.hypot(z[2]-z[0],z[3]-z[1]),lo=Math.hypot(z[4]-z[0],z[5]-z[1]);if(z[6]<2&&li>1e-9&&lo>1e-9){const r=li/(li+lo),w=[s[0],s[1],s[0]+(s[2]-s[0])/r,s[1]+(s[3]-s[1])/r,q[6]+(q[4]-q[6])/(1-r),q[7]+(q[5]-q[7])/(1-r),q[6],q[7]];if(drift(w,[s,q])<drift(f,[s,q])+.005)f=w}p.n[a][4]=f[2];p.n[a][5]=f[3];p.n[b][2]=f[4];p.n[b][3]=f[5]}for(const k of[a,b])if(p.n[k][6]===0)p.n[k][6]=1;p.n.splice(i,1)},
  convert(p,i,k){const q=p.n[i],n=p.n.length;q[6]=k;if(k>1)return;const a=p.n[(i+n-1)%n],b=p.n[(i+1)%n];let li=Math.hypot(q[2]-q[0],q[3]-q[1])||Math.hypot(a[0]-q[0],a[1]-q[1])/3,lo=Math.hypot(q[4]-q[0],q[5]-q[1])||Math.hypot(b[0]-q[0],b[1]-q[1])/3;const x=tanIn(p,i),y=tanOut(p,i);let d=unit(x[0]+y[0],x[1]+y[1]);if(Math.hypot(x[0]+y[0],x[1]+y[1])<1e-3)d=unit(b[0]-a[0],b[1]-a[1]);if(k===0)li=lo=(li+lo)/2;q[2]=q[0]-d[0]*li;q[3]=q[1]-d[1]*li;q[4]=q[0]+d[0]*lo;q[5]=q[1]+d[1]*lo},
  even(p,set){const o=p.n.map(q=>q.slice()),n=o.length,P={n:o};for(const i of set){const b=o[i];if(b[6]>1||n<3)continue;const a=o[(i+n-1)%n],c=o[(i+1)%n],la=Math.hypot(a[0]-b[0],a[1]-b[1])||1,lc=Math.hypot(c[0]-b[0],c[1]-b[1])||1,h=unit((b[0]-a[0])*lc/la+(c[0]-b[0])*la/lc,(b[1]-a[1])*lc/la+(c[1]-b[1])*la/lc),t=tanOut(P,i),d=unit(h[0]+t[0],h[1]+t[1]),i1=(Math.hypot(b[2]-b[0],b[3]-b[1])+la/3)/2,o1=(Math.hypot(b[4]-b[0],b[5]-b[1])+lc/3)/2;p.n[i]=[b[0],b[1],b[0]-d[0]*i1,b[1]-d[1]*i1,b[0]+d[0]*o1,b[1]+d[1]*o1,1,0]}},
  move(p,i,dx,dy){const q=p.n[i];for(let k=0;k<6;k+=2){q[k]+=dx;q[k+1]+=dy}},
  handle(p,i,out,x,y,free){const q=p.n[i],a=out?4:2,b=out?2:4;q[a]=x;q[a+1]=y;if(free){if(q[6]<2)q[6]=2;return}if(q[6]<2){const d=unit(x-q[0],y-q[1]),l=q[6]===0?Math.hypot(x-q[0],y-q[1]):Math.hypot(q[b]-q[0],q[b+1]-q[1]);q[b]=q[0]-d[0]*l;q[b+1]=q[1]-d[1]*l}}};
/** The furthest a curve strays from a chain of curves with the same ends. */
function drift(c,chain){const L=Array.from({length:97},(_,j)=>pt(c,j/96));let worst=0,at=0;for(const o of chain)for(let k=0;k<=16;k++){const q=pt(o,k/16);let best=1/0,spot=at;for(let j=at;j<96;j++){const a=L[j],dx=L[j+1][0]-a[0],dy=L[j+1][1]-a[1],l=dx*dx+dy*dy,t=l?Math.max(0,Math.min(1,((q[0]-a[0])*dx+(q[1]-a[1])*dy)/l)):0,r=Math.hypot(a[0]+t*dx-q[0],a[1]+t*dy-q[1]);if(r<best){best=r;spot=j}}worst=Math.max(worst,best);at=Math.max(0,spot-1)}return worst}
// Extremum nodes. Roots of the curve's derivative, divided in with De Casteljau, so the outline does not move.
let PROM=.3;
function roots(s,a){const d0=s[2+a]-s[a],d1=s[4+a]-s[2+a],d2=s[6+a]-s[4+a],A=d0-2*d1+d2,B=2*(d1-d0),z=Math.max(Math.abs(d0),Math.abs(d1),Math.abs(d2));if(z<1e-12)return[];let r=[];
  if(Math.abs(A)<1e-9*z){if(Math.abs(B)>1e-12*z)r=[-d0/B]}else{const D=B*B-4*A*d0;if(D<=1e-14*z*z)return[];const q=-.5*(B+(B<0?-1:1)*Math.sqrt(D));r=[q/A];if(Math.abs(q)>1e-15*z)r.push(d0/q)}return r.filter(t=>t>1e-6&&t<1-1e-6).sort((x,y)=>x-y)}
/** Whether the outline turns back by a visible amount on both sides before it reverses or meets a corner. */
function stands(p,i,t,a){const n=p.n.length,v0=pt(segm(p,i),t)[a],go=dir=>{let s=i,f=t,best=0,sg=0;for(let c=0;c<n;c++){const q=segm(p,s);for(let k=1;k<=24;k++){const u=dir>0?f+(1-f)*k/24:f*(1-k/24),d=pt(q,u)[a]-v0;if(!sg&&Math.abs(d)>1e-9)sg=Math.sign(d);if(d*sg<best-.5*PROM)return best>=PROM;best=Math.max(best,d*sg);if(best>=PROM)return true}
    const nx=dir>0?(s+1)%n:s;if(p.n[nx][6]>1)return false;s=(s+dir+n)%n;f=dir>0?0:1}return false};return go(1)&&go(-1)}
/** Adds an anchor at every genuine extremum that has none. Returns how many. */
function addExtrema(p){const cuts=[];for(let i=0;i<p.n.length;i++){const s=segm(p,i);if(isLine(s))continue;for(const a of[0,1])for(const t of roots(s,a))if(stands(p,i,t,a))cuts.push([i,t,a])}
  cuts.sort((x,y)=>y[0]-x[0]||x[1]-y[1]);let added=0,seg=-1,at=0,from=0;for(const[i,t0,a]of cuts){if(i!==seg){seg=i;at=i;from=0}const t=(t0-from)/(1-from);if(!(t>1e-6&&t<1-1e-6))continue;const q=pt(segm(p,at),t);
    if([at,(at+1)%p.n.length].some(k=>p.n[k][6]<2&&Math.hypot(p.n[k][0]-q[0],p.n[k][1]-q[1])<.05))continue;at=ops.insert(p,at,t);const n=p.n[at];n[2+a]=n[4+a]=n[a];const li=Math.hypot(n[2]-n[0],n[3]-n[1]),lo=Math.hypot(n[4]-n[0],n[5]-n[1]);n[6]=Math.abs(li-lo)<=.02*Math.max(li,lo)?0:1;n[8]=1;from=t0;added++}return added}
/** True if a smooth anchor marks an extremum: level or upright handles, with the outline on one side of them. */
function isExt(p,i){const n=p.n.length,q=p.n[i];if(q[6]>1||n<2||near(q[2],q[3],q[0],q[1])||near(q[4],q[5],q[0],q[1]))return false;const e=1e-4*Math.max(1,Math.hypot(q[2]-q[0],q[3]-q[1]),Math.hypot(q[4]-q[0],q[5]-q[1]));
  for(const a of[0,1])if(Math.abs(q[2+a]-q[a])<e&&Math.abs(q[4+a]-q[a])<e){const x=pt(segm(p,(i+n-1)%n),.8)[a]-q[a],y=pt(segm(p,i),.2)[a]-q[a];if(x*y>0)return true}return false}
const wantsExt=id=>doc.set.ext&&(!doc.extOnly||doc.extOnly.includes(id));
/** Hand-edited pieces are not refined again, so their extrema are divided in directly. */
function withExtrema(e){if(!wantsExt(e.id))return e;PROM=Math.max(.4,.013*(doc.rep?.[4]||30));const c=cloneEl(e);return c.paths.reduce((s,p)=>s+addExtrema(p),0)?(c.b=bounds(c),c):e}
const el=id=>doc.els.find(e=>e.id===id);
/** Replaces an element with an edited copy. */
function edit(id,f){const i=doc.els.findIndex(e=>e.id===id);if(i<0)return;const c=cloneEl(doc.els[i]);const r=f(c);c.b=bounds(c);c.hand=1;doc.els[i]=c;doc.edited[id]=1;cache.delete(id);return r}
const groups=()=>{const g={};for(const s of nodes){const[a,b,c]=s.split(":").map(Number);((g[a]??={})[b]??=[]).push(c)}return g};
function editNodes(f){if(!nodes.size)return;remember();const g=groups();for(const id in g)edit(+id,e=>{for(const p in g[id])f(e.paths[p],g[id][p])});ui();draw()}
const pathText=(e,ox=0,oy=0,r=2)=>{const f=v=>+v.toFixed(r);let s="";for(const p of e.paths){s+=`M${f(p.n[0][0]-ox)} ${f(p.n[0][1]-oy)}`;for(let i=0;i<p.n.length;i++){const q=segm(p,i);if(isLine(q)){if(i<p.n.length-1)s+=`L${f(q[6]-ox)} ${f(q[7]-oy)}`}else s+="C"+[2,3,4,5,6,7].map(k=>f(q[k]-(k%2?oy:ox))).join(" ")}s+="Z"}return s};
const p2d=e=>{let p=cache.get(e.id);if(!p){p=new Path2D(pathText(e,0,0,3));cache.set(e.id,p)}return p};
const inside=(e,x,y)=>x>=e.b[0]&&x<=e.b[2]&&y>=e.b[1]&&y<=e.b[3];

// ───────── Canvas
const cv=$("cv"),g=cv.getContext("2d");let W=0,H=0,dpr=1,k=1,ox=0,oy=0,cut=.5,mouse=null,drag=null,space=false;
const pane=()=>view.mode==="side"?Math.floor(W/2):W;
const local=x=>view.mode==="side"&&x>pane()?x-pane():x;
const toImg=(x,y)=>[(local(x)-ox)/k,(y-oy)/k];
new ResizeObserver(()=>{const r=$("stage").getBoundingClientRect(),first=!W;const dx=(r.width-W)/2,dy=(r.height-H)/2;W=r.width;H=r.height;dpr=devicePixelRatio||1;cv.width=W*dpr;cv.height=H*dpr;if(first||k===fitted)fit();else{ox+=dx;oy+=dy}draw()}).observe($("stage"));
function show(b,m=28,max=16){const w=b[2]-b[0],h=b[3]-b[1],pw=pane();k=Math.max(.01,Math.min((pw-2*m)/w,(H-2*m)/h,max));ox=pw/2-(b[0]+b[2])/2*k;oy=H/2-(b[1]+b[3])/2*k;zoomed()}
let fitted=0;function fit(){if(src&&W){show([0,0,src.w,src.h]);fitted=k}}
function reveal(b){const p=Math.max(12,(b[2]-b[0])*.12,(b[3]-b[1])*.12);show([b[0]-p,b[1]-p,b[2]+p,b[3]+p],40,24)}
function zoom(z,x=pane()/2,y=H/2){z=Math.max(.01,Math.min(80,z));ox=x-(x-ox)/k*z;oy=y-(y-oy)/k*z;k=z;zoomed()}
function zoomed(){$("zv").textContent=Math.round(k*100)+" %";draw()}
let queued=false;function draw(){if(!queued){queued=true;requestAnimationFrame(()=>{queued=false;paint()})}}
function clipTo(x,w,f){g.save();g.beginPath();g.rect(x,0,w,H);g.clip();f();g.restore()}
function badge(t,x,y=12){g.font="500 12px -apple-system,system-ui,sans-serif";const w=g.measureText(t).width+18;g.fillStyle="#202124e0";g.beginPath();g.roundRect(x+12,y,w,23,12);g.fill();g.fillStyle="#ece8df";g.fillText(t,x+21,y+16)}
function scanLayer(){g.imageSmoothingEnabled=k*dpr<2.5;g.imageSmoothingQuality="high";g.drawImage(src.canvas,ox,oy,src.w*k,src.h*k)}
function paper(){g.fillStyle=doc.bg||"#fff";g.fillRect(ox,oy,src.w*k,src.h*k)}
const visible=(b,x0,x1)=>b[2]*k+ox>=x0&&b[0]*k+ox<=x1&&b[3]*k+oy>=0&&b[1]*k+oy<=H;
function art(x0,x1,tint){g.save();g.translate(ox,oy);g.scale(k,k);for(const e of doc.els)if(visible(e.b,x0,x1)){g.fillStyle=tint||doc.fills[e.id]||doc.fill;g.fill(p2d(e),"evenodd")}g.restore()}
function shiftLayer(x0,x1){if(!doc.rep)return;const top=Math.max(.8,doc.rep[0]);g.save();g.translate(ox,oy);g.scale(k,k);g.lineWidth=3/k;g.lineCap="round";for(const e of doc.els)if(!e.hand&&visible(e.b,x0,x1))for(const p of e.paths)for(let i=0;i<p.n.length;i++){const s=segm(p,i);g.strokeStyle=`hsl(${160-160*Math.min(1,p.n[i][7]/top)} 85% 45%)`;g.beginPath();g.moveTo(s[0],s[1]);g.bezierCurveTo(...s.slice(2));g.stroke()}g.restore()}
function gridLayer(){if(!view.grid)return;const st=[1,10,50,100,500,1000].find(s=>s*k>=7);if(!st)return;g.save();g.beginPath();g.rect(ox,oy,src.w*k,src.h*k);g.clip();g.strokeStyle="#80808060";g.lineWidth=.5;g.beginPath();for(let x=Math.max(0,Math.floor(-ox/k/st)*st);x*k+ox<=W&&x<=src.w;x+=st){g.moveTo(x*k+ox,0);g.lineTo(x*k+ox,H)}for(let y=Math.max(0,Math.floor(-oy/k/st)*st);y*k+oy<=H&&y<=src.h;y+=st){g.moveTo(0,y*k+oy);g.lineTo(W,y*k+oy)}g.stroke();g.restore()}
function pointLayer(x0,x1){if(!view.points||!edges)return;const r=k>3?2:k>.8?1.3:.8;g.fillStyle="#f0544a";let c=0;for(let i=0;i<edges.length;i+=2){const x=edges[i]*k+ox,y=edges[i+1]*k+oy;if(x<x0||x>x1||y<0||y>H)continue;g.fillRect(x-r,y-r,2*r,2*r);if(++c>80000)break}}
function speckLayer(){if(!view.specks||!specks)return;g.strokeStyle="#f0544a";g.lineWidth=1.4;for(let i=0;i<specks.length;i+=5){if(doc.keep.includes(specks[i]))continue;g.beginPath();g.arc((specks[i+1]+specks[i+3]/2)*k+ox,(specks[i+2]+specks[i+4]/2)*k+oy,Math.hypot(specks[i+3],specks[i+4])*k/2+5,0,7);g.stroke()}}
/** From far out every anchor would bury the artwork, so only the selection keeps them. */
const far=()=>k*Math.max(6,doc.rep?.[4]||6)<12,label=()=>view.anchors&&far()&&!sel.size?"Refined, zoom in for anchors":"Refined";
const showsHandles=e=>view.handles&&(sel.has(e.id)||k*(doc.rep?.[4]||20)>16);
const EXT="#1aa251",NEW="#f2760d";
/** Marker shapes: ringed circle symmetrical, circle smooth, square corner, diamond cusp. */
function marker(c,kind,x,y,r){if(kind<2)c.arc(x,y,r,0,7);else if(kind===2)c.rect(x-r,y-r,2*r,2*r);else{const q=r*1.45;c.moveTo(x,y-q);c.lineTo(x+q,y);c.lineTo(x,y+q);c.lineTo(x-q,y);c.closePath()}}
function anchorLayer(x0,x1,force){const on=doc.els.filter(e=>visible(e.b,x0,x1));g.save();g.translate(ox,oy);g.scale(k,k);g.strokeStyle="#2e85ff";g.lineWidth=1.1/k;if(view.outlines||force)for(const e of on)g.stroke(p2d(e));g.strokeStyle="#d5ad65";g.lineWidth=2.2/k;for(const e of on)if(sel.has(e.id))g.stroke(p2d(e));g.restore();
  const crowd=on.reduce((s,e)=>s+e.paths.reduce((t,p)=>t+p.n.length,0),0)>9000||far(),ed=["node","add","remove"].includes(tool);
  const list=on.filter(e=>sel.has(e.id)||(!crowd&&(view.anchors||ed)));if(!list.length)return;const r=k>.7?3.4:2.4,marks=[[],[],[],[]],rings=[];
  g.strokeStyle="#2e85ffbf";g.fillStyle="#2e85ff";g.lineWidth=.9;g.beginPath();const kn=[];
  for(const e of list){const h=showsHandles(e);e.paths.forEach((p,pi)=>p.n.forEach((q,ni)=>{const x=q[0]*k+ox,y=q[1]*k+oy;if(x<x0-200||x>x1+200||y<-200||y>H+200)return;if(h)for(const a of[2,4])if(!near(q[a],q[a+1],q[0],q[1])){const u=q[a]*k+ox,v=q[a+1]*k+oy;g.moveTo(x,y);g.lineTo(u,v);kn.push(u,v)}const on=isExt(p,ni);marks[nodes.has(e.id+":"+pi+":"+ni)?1:on?view.ext?2:0:q[6]<2&&q[8]!==2&&view.fresh?3:0].push(q[6],x,y);if(q[6]===0)rings.push(x,y)}))}
  g.stroke();g.beginPath();for(let i=0;i<kn.length;i+=2){g.moveTo(kn[i]+2,kn[i+1]);g.arc(kn[i],kn[i+1],2,0,7)}g.fill();
  g.beginPath();for(let i=0;i<rings.length;i+=2){g.moveTo(rings[i]+r+2.4,rings[i+1]);g.arc(rings[i],rings[i+1],r+2.4,0,7)}g.strokeStyle="#2e85ffa0";g.stroke();
  marks.forEach((m,on)=>{g.beginPath();for(let i=0;i<m.length;i+=3){if(m[i]<2)g.moveTo(m[i+1]+r,m[i+2]);marker(g,m[i],m[i+1],m[i+2],r)}g.fillStyle=["#fff","#2e85ff",EXT,NEW][on];g.strokeStyle=on?"#fff":"#2e85ff";g.lineWidth=1.3;g.fill();g.stroke()})}
function area(){const r=doc.scan.region;if(!r)return;g.strokeStyle="#d5ad65";g.setLineDash([6,4]);g.lineWidth=1;g.strokeRect(r[0]*k+ox,r[1]*k+oy,(r[2]-r[0])*k,(r[3]-r[1])*k);g.setLineDash([])}
function before(x0,x1){scanLayer();gridLayer();pointLayer(x0,x1);area()}
function after(x0,x1){paper();art(x0,x1);if(view.shift)shiftLayer(x0,x1);speckLayer();gridLayer();anchorLayer(x0,x1);area()}
function paint(){g.setTransform(dpr,0,0,dpr,0,0);g.fillStyle="#131416";g.fillRect(0,0,W,H);if(!src||!doc)return;const m=view.mode;
  if(m==="original"){before(0,W);badge("Original",0)}
  else if(m==="refined"){after(0,W);badge(label(),0)}
  else if(m==="overlay"){scanLayer();g.fillStyle="#ffffff80";g.fillRect(ox,oy,src.w*k,src.h*k);art(0,W,"#2e85ff48");if(view.shift)shiftLayer(0,W);speckLayer();gridLayer();anchorLayer(0,W,true);area();badge("Overlay",0)}
  else if(m==="split"){const x=Math.round(W*cut);clipTo(0,x,()=>before(0,x));clipTo(x,W-x,()=>after(x,W));if(x>90)badge("Original",0);if(W-x>220)badge(label(),x);g.fillStyle="#d5ad65";g.fillRect(x-.75,0,1.5,H);g.beginPath();g.arc(x,H/2,11,0,7);g.fill();g.strokeStyle="#131416";g.lineWidth=1.6;g.lineCap="round";g.beginPath();for(const d of[-1,1]){g.moveTo(x+d*2.5,H/2-4);g.lineTo(x+d*6.5,H/2);g.lineTo(x+d*2.5,H/2+4)}g.stroke()}
  else{const w=pane();clipTo(0,w,()=>before(0,w));clipTo(w,W-w,()=>{g.translate(w,0);after(0,W-w)});badge("Original",0);badge(label(),w);g.fillStyle="#3c3d42";g.fillRect(w-.5,0,1,H)}
  if(drag?.box){const[a,b,c,d]=drag.box;g.fillStyle="#d5ad651f";g.strokeStyle="#d5ad65";g.lineWidth=1;g.fillRect(Math.min(a,c),Math.min(b,d),Math.abs(a-c),Math.abs(b-d));g.strokeRect(Math.min(a,c),Math.min(b,d),Math.abs(a-c),Math.abs(b-d))}
  if(tool==="protect"||tool==="refine"){for(const s of[...doc.strokes,...(drag?.strokes||[])]){g.fillStyle=s[3]<0?"#2e85ff22":"#d5ad6526";g.beginPath();g.arc(s[0]*k+ox,s[1]*k+oy,s[2]*k,0,7);g.fill()}if(mouse){g.strokeStyle=tool==="protect"?"#2e85ff":"#d5ad65";g.lineWidth=1.5;g.beginPath();g.arc(mouse[0],mouse[1],brush*k,0,7);g.stroke()}}
  if(view.loupe&&mouse)loupe()}
function loupe(){const S=170,z=Math.max(8,k*4),[ix,iy]=toImg(...mouse),x=mouse[0]<240&&mouse[1]>H-S*2-60?W-S-16:16,keep=[k,ox,oy];[H-S*2-26,H-S-16].forEach((y,i)=>{g.save();g.beginPath();g.roundRect(x,y,S,S,8);g.clip();k=z;ox=x+S/2-ix*z;oy=y+S/2-iy*z;g.fillStyle="#fff";g.fillRect(x,y,S,S);if(i)art(x,x+S);else scanLayer();g.strokeStyle="#d5ad65";g.lineWidth=.8;g.beginPath();g.moveTo(x+S/2-6,y+S/2);g.lineTo(x+S/2+6,y+S/2);g.moveTo(x+S/2,y+S/2-6);g.lineTo(x+S/2,y+S/2+6);g.stroke();g.restore();[k,ox,oy]=keep;g.strokeStyle="#d5ad65";g.lineWidth=1.5;g.beginPath();g.roundRect(x,y,S,S,8);g.stroke();badge(i?"After":"Before",x-5,y+7)})}

// ───────── Pointer
function hitEl(x,y){const[ix,iy]=toImg(x,y),s=4/k,c=doc.els.filter(e=>ix>=e.b[0]-s&&ix<=e.b[2]+s&&iy>=e.b[1]-s&&iy<=e.b[3]+s).sort((a,b)=>(a.b[2]-a.b[0])*(a.b[3]-a.b[1])-(b.b[2]-b.b[0])*(b.b[3]-b.b[1]));g.save();g.setTransform(1,0,0,1,0,0);const r=c.find(e=>g.isPointInPath(p2d(e),ix,iy,"evenodd"));g.restore();return r}
function hitNode(x,y){const lx=local(x);let b=8,h=null;for(const e of doc.els){if(!inside({b:[e.b[0]-220/k,e.b[1]-220/k,e.b[2]+220/k,e.b[3]+220/k]},...toImg(x,y)))continue;const hs=showsHandles(e);e.paths.forEach((p,pi)=>p.n.forEach((q,ni)=>{const t=(a,bias,part)=>{const d=Math.hypot(q[a]*k+ox-lx,q[a+1]*k+oy-y)+bias;if(d<b){b=d;h={id:e.id,p:pi,n:ni,part}}};t(0,0,0);if(hs){if(!near(q[2],q[3],q[0],q[1]))t(2,1,2);if(!near(q[4],q[5],q[0],q[1]))t(4,1,4)}}))}return h}
function hitSeg(x,y){const[ix,iy]=toImg(x,y);let lim=8/k,h=null;for(const e of doc.els)if(ix>=e.b[0]-lim&&ix<=e.b[2]+lim&&iy>=e.b[1]-lim&&iy<=e.b[3]+lim)e.paths.forEach((p,pi)=>{for(let i=0;i<p.n.length;i++){const[t,d]=nearest(segm(p,i),ix,iy);if(d<lim){lim=d;h={id:e.id,p:pi,i,t}}}});return h}
const at=e=>{const r=cv.getBoundingClientRect();return[e.clientX-r.left,e.clientY-r.top]};
/** Adds an anchor where the pointer meets an outline. The curve keeps its shape. */
function addAt(x,y){const h=hitSeg(x,y);if(!h)return;remember();const n=edit(h.id,c=>ops.insert(c.paths[h.p],h.i,Math.max(.02,Math.min(.98,h.t))));sel=new Set([h.id]);nodes=new Set([h.id+":"+h.p+":"+n]);ui();draw()}
cv.onpointerdown=e=>{if(!src)return;cv.focus();cv.setPointerCapture(e.pointerId);const[x,y]=at(e),sh=e.shiftKey;
  if(view.mode==="split"&&Math.abs(x-W*cut)<12&&Math.abs(y-H/2)<14){drag={cut:1};return}
  if(space||tool==="hand"||e.button===1){drag={pan:[x,y]};return}
  const[ix,iy]=toImg(x,y);
  if(tool==="select"){if(view.specks&&specks)for(let i=0;i<specks.length;i+=5){const s=6/k;if(!doc.keep.includes(specks[i])&&ix>=specks[i+1]-s&&ix<=specks[i+1]+specks[i+3]+s&&iy>=specks[i+2]-s&&iy<=specks[i+2]+specks[i+4]+s){remember();doc.keep.push(specks[i]);run();return}}
    const h=hitEl(x,y);if(h){if(sh)sel.has(h.id)?sel.delete(h.id):sel.add(h.id);else{sel.clear();sel.add(h.id)}nodes.clear();ui();draw()}else drag={box:[x,y,x,y],add:sh}}
  else if(tool==="node"){const h=hitNode(x,y);if(h){const key=h.id+":"+h.p+":"+h.n;if(h.part){nodes.clear();nodes.add(key);sel=new Set([h.id]);drag={handle:h,before:snap()}}else{if(sh)nodes.has(key)?nodes.delete(key):nodes.add(key);else if(!nodes.has(key)){nodes.clear();nodes.add(key)}sel=new Set([...nodes].map(s=>+s.split(":")[0]));drag={move:[ix,iy],before:snap()}}}else{const q=hitEl(x,y);if(!sh)nodes.clear();if(q)sel=new Set(sh?[...sel,q.id]:[q.id]);drag={box:[x,y,x,y],add:sh}}ui();draw()}
  else if(tool==="add")addAt(x,y);
  else if(tool==="remove"){const h=hitNode(x,y);if(h&&!h.part){remember();edit(h.id,c=>ops.remove(c.paths[h.p],h.n));sel=new Set([h.id]);nodes.clear();ui();draw()}}
  else if(tool==="zoom")zoom(k*(e.altKey?.5:2),local(x),y);
  else if(tool==="protect"||tool==="refine"){drag={strokes:[[ix,iy,brush,tool==="protect"?-1:1]]};draw()}
  else if(tool==="area")drag={box:[x,y,x,y],area:1}};
cv.onpointermove=e=>{const[x,y]=at(e);mouse=[x,y];if(!drag){if(view.loupe||tool==="protect"||tool==="refine")draw();cursor(x,y);return}const[ix,iy]=toImg(x,y);
  if(drag.cut)cut=Math.max(.02,Math.min(.98,x/W));else if(drag.pan){ox+=x-drag.pan[0];oy+=y-drag.pan[1];drag.pan=[x,y]}else if(drag.box){drag.box[2]=x;drag.box[3]=y}
  else if(drag.move){const dx=ix-drag.move[0],dy=iy-drag.move[1],q=groups();for(const id in q)edit(+id,c=>{for(const p in q[id])for(const n of q[id][p])ops.move(c.paths[p],n,dx,dy)});drag.move=[ix,iy];drag.did=1}
  else if(drag.handle){const h=drag.handle;edit(h.id,c=>ops.handle(c.paths[h.p],h.n,h.part===4,ix,iy,e.altKey));drag.did=1}
  else if(drag.strokes){const l=drag.strokes.at(-1);if(Math.hypot(l[0]-ix,l[1]-iy)>brush*.35)drag.strokes.push([ix,iy,brush,l[3]])}draw()};
cv.onpointerup=()=>{const d=drag;drag=null;if(!d)return;if(d.did)remember(d.before);
  if(d.strokes){remember();doc.strokes.push(...d.strokes);run()}
  if(d.box){const[a,b,c,e]=d.box,off=view.mode==="side"&&a>pane()?pane():0,I=(x,y)=>[(x-off-ox)/k,(y-oy)/k],p=I(Math.min(a,c),Math.min(b,e)),q=I(Math.max(a,c),Math.max(b,e)),tiny=Math.hypot(a-c,b-e)<4;
    if(d.area){const r=[Math.max(0,Math.round(p[0])),Math.max(0,Math.round(p[1])),Math.min(src.w,Math.round(q[0])),Math.min(src.h,Math.round(q[1]))];if(r[2]-r[0]>12&&r[3]-r[1]>12)setScan(s=>s.region=r)}
    else if(tiny){if(!d.add&&!hitEl(a,b)){sel.clear();nodes.clear()}}
    else if(tool==="node"){if(!d.add)nodes.clear();for(const e of doc.els)e.paths.forEach((P,pi)=>P.n.forEach((n,ni)=>{if(n[0]>=p[0]&&n[0]<=q[0]&&n[1]>=p[1]&&n[1]<=q[1])nodes.add(e.id+":"+pi+":"+ni)}));sel=new Set([...nodes].map(s=>+s.split(":")[0]))}
    else{if(!d.add)sel.clear();for(const e of doc.els)if(e.b[0]<=q[0]&&e.b[2]>=p[0]&&e.b[1]<=q[1]&&e.b[3]>=p[1])sel.add(e.id);nodes.clear()}}
  ui();draw()};
cv.ondblclick=e=>{const[x,y]=at(e);if(tool==="select"){const h=hitEl(x,y);if(h)reveal(h.b)}else if(tool==="node"){const h=hitNode(x,y);if(h&&!h.part){nodes=new Set([h.id+":"+h.p+":"+h.n]);const kd=el(h.id).paths[h.p].n[h.n][6];editNodes((p,s)=>s.forEach(i=>ops.convert(p,i,kd<2?2:1)))}else if(!h)addAt(x,y)}};
cv.onpointerleave=()=>{mouse=null;draw()};
cv.addEventListener("wheel",e=>{if(!src)return;e.preventDefault();const[x,y]=at(e);if(e.ctrlKey||e.metaKey||e.altKey)zoom(k*Math.exp(-e.deltaY*(e.ctrlKey?.01:.003)),local(x),y);else{ox-=e.deltaX;oy-=e.deltaY;draw()}},{passive:false});
function cursor(x,y){cv.style.cursor=view.mode==="split"&&x!=null&&Math.abs(x-W*cut)<12&&Math.abs(y-H/2)<14?"ew-resize":space||tool==="hand"?"grab":["select","node"].includes(tool)?"default":"crosshair"}

// ───────── Commands
/** A question with two answers. */
function ask(title,text,yes,no,then){$("askh").textContent=title;$("askt").textContent=text;$("asky").textContent=yes;$("askn").textContent=no;$("asky").onclick=()=>{$("ask").close();then()};$("askn").onclick=()=>$("ask").close();$("ask").showModal()}
function setScan(f){const hand=Object.keys(doc.edited).length;if(hand&&!setScan.ok){syncInputs();ask("Replace your hand edits?","Reading the scan again redraws every path, including "+hand+" you edited by hand. You can undo this.","Read again","Keep my edits",()=>{setScan.ok=1;setScan(f);syncInputs()});return}setScan.ok=1;if(!setScan.live)remember();f(doc.scan);doc.edited={};doc.hidden=[];doc.keep=[];doc.extOnly=null;sel.clear();nodes.clear();run();ui()}
function del(){if(nodes.size){editNodes((p,s)=>s.sort((a,b)=>b-a).forEach(i=>ops.remove(p,i)));nodes.clear();ui();draw()}else if(sel.size){remember();doc.hidden.push(...sel);doc.els=doc.els.filter(e=>!sel.has(e.id));sel.clear();ui();draw()}}
function hop(d){if(!doc?.els.length)return;const row=Math.max(20,(doc.rep?.[4]||4)*9),c=e=>[Math.floor((e.b[1]+e.b[3])/2/row),-(e.b[0]+e.b[2])],o=doc.els.slice().sort((a,b)=>{const p=c(a),q=c(b);return p[0]-q[0]||p[1]-q[1]}),i=o.findIndex(e=>sel.has(e.id)),n=o[i<0?0:(i+d+o.length)%o.length];sel=new Set([n.id]);nodes.clear();reveal(n.b);ui()}
const undo=()=>step(undoS,redoS),redo=()=>step(redoS,undoS);
addEventListener("keydown",e=>{if(!["single","inspect"].includes(document.body.dataset.mode)||document.querySelector("dialog[open]"))return;const t=e.target;if(t.matches?.("input[type=number],select"))return;const c=e.key.toLowerCase(),m=e.metaKey||e.ctrlKey;
  if(m&&c==="z"){e.preventDefault();e.shiftKey?redo():undo();return}if(m&&c==="o"){e.preventDefault();$("file").click();return}if(m&&c==="a"&&doc){e.preventDefault();sel=new Set(doc.els.map(x=>x.id));ui();draw();return}if(m||!doc)return;
  if(c===" "&&t===cv){e.preventDefault();space=true;cursor();return}
  if(t.matches?.("input[type=range]")&&c.startsWith("arrow"))return;
  if(c==="delete"||c==="backspace"){e.preventDefault();return del()}if(c==="escape"){sel.clear();nodes.clear();ui();return draw()}
  if(c.startsWith("arrow")&&nodes.size){e.preventDefault();const d=(e.shiftKey?10:1)/Math.max(1,k),v={arrowleft:[-d,0],arrowright:[d,0],arrowup:[0,-d],arrowdown:[0,d]}[c];return editNodes((p,s)=>s.forEach(i=>ops.move(p,i,...v)))}
  const T=TOOLS.flat().find(x=>x&&x[2].toLowerCase()===c);if(T)return pickTool(T[0]);
  if(c==="]")hop(1);else if(c==="[")hop(-1);else if(c==="l")toggle("loupe");else if(c==="0")fit();else if(c===",")brush=Math.max(3,brush*.85),draw();else if(c===".")brush=Math.min(2000,brush*1.18),draw();
  else if("12345".includes(c))setMode(MODES[c-1][0])});
addEventListener("keyup",e=>{if(e.key===" "){space=false;cursor()}});

// ───────── Panels
const MODES=[["original","Original"],["refined","Refined"],["split","Split"],["side","Side by side"],["overlay","Overlay"]];
const TOOLS=[[["select","Select letters and marks","V",'<path d="M6 3l11 9-5 .8L15 19l-2.4 1L9.700 14 6 17z"/>'],["node","Edit anchors and handles","A",'<path d="M4 18C6 8 12 6 20 6"/><rect x="2.500" y="16" width="4" height="4"/><rect x="17.500" y="4" width="4" height="4"/>'],["add","Add anchor","=",'<circle cx="12" cy="12" r="8"/><path d="M12 8.500v7M8.500 12h7"/>'],["remove","Remove anchor","-",'<circle cx="12" cy="12" r="8"/><path d="M8.500 12h7"/>']],
[["protect","Protect detail (brush)","P",'<path d="M12 3l7 3v5c0 5-3 8-7 10-4-2-7-5-7-10V6z"/>'],["refine","Refine further (brush)","R",'<path d="M14 4l6 6-8 7H7v-5zM7 17l-3 3"/>']],
[["area","Work area","C",'<path d="M7 2v15h15M2 7h15v15"/>'],["hand","Pan (or hold Space)","H",'<path d="M7 12V6.500a1.500 1.500 0 013 0V11 4.500a1.500 1.500 0 013 0V11 5.500a1.500 1.500 0 013 0V12 8.500a1.500 1.500 0 013 0V14c0 5-3 7-6.500 7S8 19 4.500 13.500a1.500 1.500 0 012.500-1.500"/>'],["zoom","Zoom","Z",'<circle cx="10.500" cy="10.500" r="6.500"/><path d="M15.500 15.500L21 21"/>']]];
const HINT={select:"Click a letter to select it, double-click to zoom in. [ and ] step through the pieces.",node:"Drag anchors and handles. Double-click a line to add an anchor, or an anchor to switch smooth and corner. Option breaks a handle free.",add:"Click a path to add an anchor. The curve keeps its shape.",remove:"Click an anchor to remove it. The curve is refitted through the gap.",protect:"Paint where the original edge should be left as it is. Comma and full stop change the brush.",refine:"Paint where the edge should be smoothed further. Comma and full stop change the brush.",area:"Drag around the calligraphy to leave out borders and ornaments.",hand:"Drag to pan.",zoom:"Click to zoom in, Option-click to zoom out."};
function hint(){$("stat").textContent=!ready?"Starting the engine…":src?HINT[tool]:"Choose a file or drop one on the page to begin."}
const press=(box,v)=>box.querySelectorAll("button").forEach(b=>b.setAttribute("aria-pressed",b.dataset.v===v));
function seg(box,items,pick){box.replaceChildren(...items.map(([v,t])=>{const b=mk("button",{textContent:t,onclick:()=>pick(v)});b.dataset.v=v;return b}))}
function setMode(m){const w=pane(),was=k===fitted;view.mode=m;if(was&&pane()!==w)fit();else ox+=(pane()-w)/2;press($("modes"),m);draw()}
function pickTool(t){tool=t;press($("tools"),t);cursor();hint();draw()}
seg($("modes"),MODES,setMode);press($("modes"),"split");
TOOLS.forEach((s,i)=>{if(i)$("tools").append(mk("hr"));for(const[v,t,key,ic]of s){const b=mk("button",{title:`${t} (${key})`,innerHTML:`<svg viewBox="0 0 24 24" aria-hidden="true">${ic}</svg>`,onclick:()=>pickTool(v)});b.dataset.v=v;b.ariaLabel=t;$("tools").append(b)}});pickTool("select");
seg($("presets"),Object.keys(PRE).map(p=>[p,p[0].toUpperCase()+p.slice(1)]),p=>{remember();doc.set={...PRE[p],thick:doc.set.thick,ext:doc.set.ext};syncInputs();run()});
const inputs=[];
/** Slider. One undo step per drag. */
function slider(box,name,tip,get,set,{min=0,max=1,step=.01,text=v=>Math.round(v*100),begin=()=>remember()}={}){const o=mk("output"),r=mk("input",{type:"range",min,max,step,title:tip}),l=mk("label",{className:"sl"},mk("div",{},name,o),r);let live=false;
  const sync=()=>{const v=get();if(v==null)return;r.value=v;o.textContent=text(+r.value);r.style.setProperty("--p",(r.value-min)/(max-min)*100+"%")};
  r.oninput=()=>{const v=+r.value;if(!live){begin();live=true}setScan.live=true;set(v);setScan.live=false;sync()};r.onchange=()=>live=false;box.append(l);inputs.push(sync)}
const sc=(n,t,key,o)=>slider($("ink"),n,t,()=>doc?.scan[key],v=>setScan(s=>s[key]=v),o),cs=(b,n,t,key,o)=>slider($(b),n,t,()=>doc?.set[key],v=>{doc.set[key]=v;run();ui()},o);
sc("Ink threshold","Where paper ends and ink begins. Lower picks up faint ink.","threshold",{min:.15,max:.85});sc("Noise removal","Drops specks and pinholes up to this size. Dots and tashkeel are far larger.","noise");sc("Paper grain","Calms grainy paper without moving the ink edge.","denoise");
function sw(box,name,get,set){box=typeof box==="string"?$(box):box;const c=mk("input",{type:"checkbox",onchange:()=>{set(c.checked);ui();draw()}});box.append(mk("label",{className:"sw"},name,c));inputs.push(()=>c.checked=!!get())}
sw("ink","Even out lighting",()=>doc?.scan.even,v=>setScan(s=>s.even=v));
const pol=mk("div",{className:"seg"});seg(pol,[["0","Auto"],["1","Dark ink"],["2","Light ink"]],v=>setScan(s=>s.polarity=+v));$("ink").append(pol);inputs.push(()=>doc&&press(pol,String(doc.scan.polarity)));
cs("curves","Curve smoothness","Longer ripples count as roughness as this goes up.","smooth");cs("curves","Shape preservation","Limits how far any part of the edge may move.","shape");cs("curves","Detail preservation","Keeps small features that stand out from the edge around them.","detail");cs("curves","Stroke straightness","Draws strokes in one sweep and irons out wobbles, flat spots and elbows. Higher goes further. A lean or a bow is kept.","straight");cs("curves","Corner rounding","Rounds the tips of strokes and dots. 25 is the light rounding of a cut nib, 0 leaves them pointed. Joins stay sharp.","round");cs("curves","Corner sensitivity","Higher keeps gentler turns as sharp corners.","corners");
const clr=mk("button",{textContent:"Clear brushwork",hidden:true,onclick:()=>{remember();doc.strokes=[];run();ui()}});$("curves").append(clr);
cs("anch","Anchor point reduction","Fewer anchors as this goes up, while the curve still follows the edge.","anchors");cs("anch","Handle optimization","Balances handles so the curve flows evenly through smooth anchors.","handles");cs("anch","Stroke thickness","Thickens or thins every stroke.","thick",{min:-8,max:8,step:.5,text:v=>v?(v>0?"+":"")+v+" px":"As written"});
const extBox=mk("div",{style:"display:grid;gap:9px;padding:11px 12px;margin:2px -4px;border-radius:8px;background:#ffffff0a"});$("anch").append(extBox);
sw(extBox,"Nodes on extrema",()=>doc?.set.ext,v=>{remember();doc.set.ext=v;run();ui()});
const extScope=mk("div",{className:"seg"}),extNote=mk("p"),extUse=mk("button",{textContent:"Use the current selection",hidden:true,onclick:()=>{remember();doc.extOnly=[...sel];run();ui()}});
seg(extScope,[["all","All contours"],["sel","Selected paths"]],v=>{if(v==="all"){if(doc.extOnly){remember();doc.extOnly=null;run();ui()}}else if(!sel.size){extNote.textContent="Select one or more pieces on the artwork first, then choose this again."}else{remember();doc.extOnly=[...sel];run();ui()}});extBox.append(extScope,extUse,extNote);
sw(extBox,"Show extrema nodes",()=>view.ext,v=>view.ext=v);sw(extBox,"Show in-between nodes",()=>view.fresh,v=>view.fresh=v);
const legend=mk("div",{style:"display:grid;gap:6px"});$("anch").append(legend);
const toggle=k=>{view[k]=!view[k];inputs.forEach(f=>f());draw()};
sw("anch","Show anchors",()=>view.anchors,v=>view.anchors=v);sw("anch","Show handles",()=>view.handles,v=>view.handles=v);sw("anch","Show path outlines",()=>view.outlines,v=>view.outlines=v);sw("anch","Show points in the original",()=>view.points,v=>view.points=v);
const facts=mk("div",{style:"display:grid;gap:7px"});$("fid").append(facts);
sw("fid","Show edge shift on artwork",()=>view.shift,v=>view.shift=v);sw("fid","Circle specks left out",()=>view.specks,v=>view.specks=v);sw("fid","Edge inspector (L)",()=>view.loupe,v=>view.loupe=v);sw("fid","Pixel grid",()=>view.grid,v=>view.grid=v);
const num=n=>Math.round(n).toLocaleString("en"),kv=(a,b,ic,fill)=>{const s=mk("span");if(ic!=null){const c=mk("canvas",{width:30,height:30,className:"mk"}),x=c.getContext("2d");x.scale(2,2);x.beginPath();marker(x,ic,7.5,7.5,3.6);x.fillStyle=fill||"#fff";x.strokeStyle=fill?"#fff":"#2e85ff";x.lineWidth=1.4;x.fill();x.stroke();if(ic===0){x.beginPath();x.arc(7.5,7.5,6.4,0,7);x.lineWidth=1;x.stroke()}s.append(c)}s.append(a);return mk("div",{className:"kv"},s,mk("b",{textContent:b}))};
const syncInputs=()=>inputs.forEach(f=>f());
function ui(){$("undo").disabled=!undoS.length;$("redo").disabled=!redoS.length;for(const s of["left","right"])$(s).querySelectorAll("section").forEach((x,i)=>x.classList.toggle("off",!doc&&!(s==="left"&&!i)));if(!doc)return;
  const r=doc.rep,p=Object.keys(PRE).find(n=>Object.keys(PRE[n]).every(q=>PRE[n][q]===doc.set[q]))||"custom";press($("presets"),p);$("pnote").textContent=NOTE[p];
  let kinds=[0,0,0,0],total=0,ext=0,tips=0;for(const e of doc.els)for(const q of e.paths)q.n.forEach((n,i)=>{kinds[n[6]]++;total++;if(isExt(q,i))ext++;else if(n[8]===2&&n[6]<2)tips++});const turns=kinds[2]+kinds[3],mid=total-turns-ext-tips;
  extScope.classList.toggle("off",!doc.set.ext);press(extScope,doc.extOnly?"sel":"all");extUse.hidden=!(doc.set.ext&&doc.extOnly&&sel.size&&[...sel].sort().join()!==[...doc.extOnly].sort().join());extNote.textContent=!doc.set.ext?"Off. The scan is followed more closely, bumps included, with nodes wherever they fit.":(doc.extOnly?`On ${doc.extOnly.length} chosen ${doc.extOnly.length===1?"piece":"pieces"}. `:"")+`${num(ext)} nodes on extrema, ${num(turns+tips)} on corners and tips, ${num(mid)} in between.`;
  if(r){facts.replaceChildren(kv("Edge points",num(r[5])+" → "+num(total)),kv("Typical edge shift",r[1].toFixed(2)+" px"),kv("Largest edge shift",r[0].toFixed(2)+" px"),kv("Pen width",r[4].toFixed(1)+" px"),kv("Inked area",(r[3]>=0?"+":"")+(r[3]*100).toFixed(2)+" %"),kv("Pieces / counters",num(doc.els.length)+" / "+num(r[8])),kv("Specks left out",num(r[9])));
    legend.replaceChildren(kv("Symmetrical",num(kinds[0]),0),kv("Smooth",num(kinds[1]),1),kv("Corner",num(kinds[2]),2),kv("Cusp or terminal",num(kinds[3]),3),...(view.ext?[kv("On an extremum",num(ext),1,EXT)]:[]),...(view.fresh?[kv("In between",num(mid),1,NEW)]:[]))}
  clr.hidden=!doc.strokes.length;$("noarea").hidden=!doc.scan.region;
  $("sel").hidden=!sel.size&&!nodes.size;const btn=(t,f)=>mk("button",{textContent:t,onclick:f});
  if(nodes.size){$("selt").textContent=nodes.size===1?"1 anchor":nodes.size+" anchors";const c=q=>()=>editNodes((p,s)=>s.forEach(i=>ops.convert(p,i,q)));$("selb").replaceChildren(btn("Smooth",c(1)),btn("Symmetrical",c(0)),btn("Corner",c(2)),btn("Even out",()=>editNodes((p,s)=>{ops.even(p,s);ops.even(p,s)})),btn("Remove",del))}
  else{$("selt").textContent=sel.size===1?"1 element":sel.size+" elements";$("selb").replaceChildren(btn("Edit anchors",()=>pickTool("node")),btn("Delete",del));if([...sel].some(i=>doc.edited[i]))$("selb").append(btn("Discard hand edits",()=>{remember();for(const i of sel)delete doc.edited[i];run()}))}
  $("fillt").textContent=sel.size?"Ink, selected":"Ink, all elements";$("fill").value=sel.size?doc.fills[[...sel][0]]||doc.fill:doc.fill;$("nobg").disabled=!doc.bg;if(doc.bg)$("bg").value=doc.bg;
  const h=Object.keys(doc.edited).length;$("hand").textContent=h?h+(h===1?" element":" elements")+" edited by hand":"";
  const mm=v=>(v/src.dpi*25.4).toFixed(1);$("pngw").hidden=fmt!=="png";if(fmt==="png"&&!$("pw").value)$("pw").value=src.w;const pw=+$("pw").value||src.w;$("esize").textContent=fmt==="png"?`${num(pw)} × ${num(pw*src.h/src.w)} px, ${doc.bg?"with background":"transparent"}`:`Vector, ${mm(src.w)} × ${mm(src.h)} mm`;$("save").textContent="Export "+fmt.toUpperCase();$("save").disabled=!doc.els.length}
let colouring=false;$("fill").oninput=e=>{if(!colouring){remember();colouring=true}if(sel.size)for(const i of sel)doc.fills[i]=e.target.value;else{doc.fill=e.target.value;doc.fills={}}draw()};$("fill").onchange=()=>colouring=false;
let bging=false;$("bg").oninput=e=>{if(!bging){remember();bging=true}doc.bg=e.target.value;draw()};$("bg").onchange=()=>{bging=false;ui()};$("nobg").onclick=()=>{remember();doc.bg=null;ui();draw()};
seg($("fmt"),[["svg","SVG"],["pdf","PDF"],["png","PNG"]],v=>{fmt=v;press($("fmt"),v);ui()});press($("fmt"),"svg");$("pw").oninput=ui;
$("undo").onclick=undo;$("redo").onclick=redo;$("zi").onclick=()=>zoom(k*1.25);$("zo").onclick=()=>zoom(k*.8);$("fit").onclick=fit;$("noarea").onclick=()=>setScan(s=>s.region=null);

// ───────── Export
const self_doc=()=>doc,self_src=()=>src;
async function saveBlob(blob,name,type){let file=null;try{if(self.showSaveFilePicker)file=await showSaveFilePicker({suggestedName:name,types:[{accept:{[type]:[name.slice(name.lastIndexOf("."))]}}]})}catch(e){if(e.name==="AbortError")return null}
  if(file){const w=await file.createWritable();await w.write(blob);await w.close();return file.name}const a=mk("a",{href:URL.createObjectURL(blob),download:name});a.click();setTimeout(()=>URL.revokeObjectURL(a.href),9e3);return self!==top?"":name}
const BLOCKED="Nothing saved? Previews block downloads. Open this file in Chrome to export.";
function svgText(doc=self_doc(),src=self_src()){const mm=v=>+(v/src.dpi*25.4).toFixed(3),K=["letterform","dot","mark"],n=[0,0,0];return`<?xml version="1.0" encoding="UTF-8"?>\n<svg xmlns="http://www.w3.org/2000/svg" version="1.1" width="${mm(src.w)}mm" height="${mm(src.h)}mm" viewBox="0 0 ${src.w} ${src.h}">\n${doc.bg?`  <rect id="Background" width="${src.w}" height="${src.h}" fill="${doc.bg}"/>\n`:""}  <g id="Calligraphy" fill-rule="evenodd">\n${doc.els.map(e=>`    <path id="${K[e.kind]}-${++n[e.kind]}" fill="${doc.fills[e.id]||doc.fill}" d="${pathText(e)}"/>`).join("\n")}\n  </g>\n</svg>\n`}
function pdfText(){const q=72/src.dpi,f=v=>+(v*q).toFixed(3),y=v=>+((src.h-v)*q).toFixed(3),rgb=h=>[1,3,5].map(i=>+(parseInt(h.slice(i,i+2),16)/255).toFixed(4)).join(" ")+" rg\n";let s=doc.bg?rgb(doc.bg)+`0 0 ${f(src.w)} ${f(src.h)} re f\n`:"";for(const e of doc.els){s+=rgb(doc.fills[e.id]||doc.fill);for(const p of e.paths){s+=`${f(p.n[0][0])} ${y(p.n[0][1])} m\n`;for(let i=0;i<p.n.length;i++){const c=segm(p,i);s+=isLine(c)?`${f(c[6])} ${y(c[7])} l\n`:`${f(c[2])} ${y(c[3])} ${f(c[4])} ${y(c[5])} ${f(c[6])} ${y(c[7])} c\n`}s+="h\n"}s+="f*\n"}
  const o=["<</Type/Catalog/Pages 2 0 R>>","<</Type/Pages/Kids[3 0 R]/Count 1>>",`<</Type/Page/Parent 2 0 R/MediaBox[0 0 ${f(src.w)} ${f(src.h)}]/Contents 4 0 R/Resources<<>>>>`,`<</Length ${s.length}>>stream\n${s}\nendstream`];let t="%PDF-1.4\n",at=[];o.forEach((b,i)=>{at.push(t.length);t+=`${i+1} 0 obj\n${b}\nendobj\n`});const x=t.length;return t+`xref\n0 5\n0000000000 65535 f \n${at.map(a=>String(a).padStart(10,"0")+" 00000 n \n").join("")}trailer<</Size 5/Root 1 0 R>>\nstartxref\n${x}\n%%EOF`}
async function pngBlob(){const w=Math.max(16,Math.min(16000,+$("pw").value||src.w)),h=Math.round(w*src.h/src.w),c=mk("canvas",{width:w,height:h}),x=c.getContext("2d");if(doc.bg){x.fillStyle=doc.bg;x.fillRect(0,0,w,h)}x.scale(w/src.w,h/src.h);for(const e of doc.els){x.fillStyle=doc.fills[e.id]||doc.fill;x.fill(p2d(e),"evenodd")}return new Promise(r=>c.toBlob(r,"image/png"))}
$("save").onclick=async()=>{const type={svg:"image/svg+xml",pdf:"application/pdf",png:"image/png"}[fmt],name=src.name.replace(/\.[^.]+$/,"")+(src.item?".":"_refined.")+fmt;
  const blob=fmt==="png"?await pngBlob():new Blob([fmt==="svg"?svgText():pdfText()],{type});if(!blob){$("stat").textContent="That size is too large to draw. Choose a smaller width.";return}
  const saved=await saveBlob(blob,name,type);if(saved!=null)$("stat").textContent=saved?"Exported "+saved:BLOCKED};

// ───────── Import
$("open").onclick=$("start2").onclick=()=>$("file").click();$("file").onchange=e=>{const f=e.target.files[0];e.target.value="";if(f)take(f)};
addEventListener("dragover",e=>{e.preventDefault();document.body.classList.add("drag")});addEventListener("dragleave",e=>{if(!e.relatedTarget)document.body.classList.remove("drag")});addEventListener("drop",e=>{e.preventDefault();document.body.classList.remove("drag");if(document.body.dataset.mode==="batch")return dropBatch(e.dataTransfer);if(document.body.dataset.mode==="inspect")return;if(document.body.dataset.mode==="home"&&e.dataTransfer.files.length>1){go("batch");return dropBatch(e.dataTransfer)}const f=e.dataTransfer.files[0];if(f){go("single",true);take(f)}});
const blank=(w,h)=>{const c=mk("canvas",{width:w,height:h}),x=c.getContext("2d",{willReadFrequently:true});x.fillStyle="#fff";x.fillRect(0,0,w,h);return[c,x]};
function dpiOf(u){const d=new DataView(u.buffer,u.byteOffset);if(u[0]===137&&u[1]===80){let i=8;while(i+12<u.length){const l=d.getUint32(i),t=String.fromCharCode(...u.subarray(i+4,i+8));if(t==="pHYs"&&u[i+16]===1)return d.getUint32(i+8)*.0254;if(t==="IDAT")break;i+=l+12}}if(u[0]===255&&u[1]===216&&u[3]===0xe0&&u[13])return d.getUint16(14)*(u[13]===2?2.54:1);return 0}
async function take(f){busy("Opening "+f.name+"…");try{const u=new Uint8Array(await f.arrayBuffer()),x=f.name.split(".").pop().toLowerCase();
  if(x==="pdf"||String.fromCharCode(...u.subarray(0,5))==="%PDF-")return await openPDF(u,f.name);
  if(x==="tif"||x==="tiff"){const p=UTIF.decode(u.buffer),done=[];const one=i=>done[i]??=read(i),read=i=>{UTIF.decodeImage(u.buffer,p[i]);const w=p[i].width,h=p[i].height,t=mk("canvas",{width:w,height:h});t.getContext("2d").putImageData(new ImageData(new Uint8ClampedArray(UTIF.toRGBA8(p[i])),w,h),0,0);const[c,q]=blank(w,h);q.drawImage(t,0,0);return c};const res=i=>{const v=p[i].t282?.[0]||0;return v*(p[i].t296?.[0]===3?2.54:1)};
    if(p.length>1)return choose(p.length,async i=>one(i),i=>adopt(one(i),f.name,res(i)));return adopt(one(0),f.name,res(0))}
  let im;if(x==="svg"){im=new Image;im.src="data:image/svg+xml;charset=utf-8,"+encodeURIComponent(new TextDecoder().decode(u));await im.decode()}else im=await createImageBitmap(f);let w=im.naturalWidth||im.width||1000,h=im.naturalHeight||im.height||1000,s=1;if(x==="svg")s=4200/Math.max(w,h);w=Math.round(w*s);h=Math.round(h*s);const[c,q]=blank(w,h);q.drawImage(im,0,0,w,h);adopt(c,f.name,x==="svg"?96*s:dpiOf(u))
 }catch(e){busy();$("stat").textContent=`“${f.name}” could not be opened. Use TIFF, PNG, JPEG, PDF or SVG.`}}
async function openPDF(u,name){if(!openPDF.w){openPDF.w=1;const code=await gunzip(b64($("pdfw").textContent));if(!threads){document.head.append(mk("script",{textContent:new TextDecoder().decode(code)}));pdfjsLib.GlobalWorkerOptions.workerSrc="in-page"}else pdfjsLib.GlobalWorkerOptions.workerSrc=URL.createObjectURL(new Blob([code],{type:"text/javascript"}))}
  const d=await pdfjsLib.getDocument({data:u}).promise,render=async(i,s)=>{const p=await d.getPage(i+1),v=p.getViewport({scale:s}),[c,x]=blank(Math.round(v.width),Math.round(v.height));await p.render({canvasContext:x,viewport:v}).promise;return c};
  // Draw the page at the resolution of the scan inside it, so it is read back pixel for pixel.
  const go=async i=>{busy("Reading page "+(i+1)+"…");const p=await d.getPage(i+1),v=p.getViewport({scale:1}),o=await p.getOperatorList();let dpi=0;o.fnArray.forEach((f,j)=>{if(f===pdfjsLib.OPS.paintImageXObject){const[,w,h]=o.argsArray[j],a=w/v.width*72,b=h/v.height*72;if(Math.abs(a-b)<.03*Math.max(a,b))dpi=Math.max(dpi,a)}});dpi=dpi?Math.max(200,Math.min(1200,dpi)):600;const lim=Math.sqrt(9e7/(v.width*v.height))*72;dpi=Math.min(dpi,lim);adopt(await render(i,dpi/72),name.replace(/\.pdf$/i,"")+(d.numPages>1?" page "+(i+1):"")+".pdf",dpi)};
  if(d.numPages>1)return choose(d.numPages,async i=>{const p=await d.getPage(i+1),v=p.getViewport({scale:1});return render(i,320/Math.max(v.width,v.height))},go);return go(0)}
async function choose(n,thumb,pick){busy();$("pages").replaceChildren();$("pick").showModal();$("pickx").onclick=()=>$("pick").close();for(let i=0;i<n;i++){const b=mk("button",{onclick:()=>{$("pick").close();pick(i)}},"Page "+(i+1));$("pages").append(b);if($("pick").open)b.prepend(await thumb(i))}}
function adopt(canvas,name,dpi,item,given){$("start").hidden=true;document.body.classList.remove("blank");src={canvas,name,w:canvas.width,h:canvas.height,dpi:dpi>30?dpi:300,item};doc=given||fresh();undoS.length=redoS.length=0;sel.clear();nodes.clear();cache.clear();edges=specks=null;scanKey="";setScan.ok=0;job++;running=again=false;$("pw").value="";
  const t=$("thumb"),s=Math.min(460/src.w,240/src.h);t.width=src.w*s;t.height=src.h*s;const x=t.getContext("2d");x.imageSmoothingQuality="high";x.drawImage(canvas,0,0,t.width,t.height);$("info").textContent=name;$("info").append(mk("p",{textContent:`${num(src.w)} × ${num(src.h)} px, ${Math.round(src.dpi)} dpi`}));brush=Math.max(8,Math.round(Math.max(src.w,src.h)*.02));syncInputs();fit();ui();if(ready)start()}
function start(){const keep=!!src.item&&!!doc.rep;const d=src.canvas.getContext("2d",{willReadFrequently:true}).getImageData(0,0,src.w,src.h).data.buffer;send({rgba:d,w:src.w,h:src.h},[d]);run(keep)}
syncInputs();ui();
