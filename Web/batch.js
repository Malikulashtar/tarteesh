// ───────── Workspaces: home, single artwork, batch processing, and inspecting one file of a batch
function go(m,quiet){if(document.body.dataset.mode==="inspect"&&m!=="inspect")return leave().then(()=>go(m,quiet));document.body.dataset.mode=m;document.querySelectorAll(".tabs button").forEach(b=>b.setAttribute("aria-current",b.dataset.go===m));
  if(m==="single"){if(src?.item){src=doc=null}if(!src&&!quiet)blankDesk();$("fmt").children[0].click();cv.focus({preventScroll:true})}if(m==="batch")bui()}
document.querySelectorAll("[data-go]").forEach(b=>b.onclick=()=>go(b.dataset.go));$("gohome").onclick=()=>go("home");
/** Nothing open: ask for a file. */
function blankDesk(){doc=null;edges=specks=null;$("start").hidden=false;document.body.classList.add("blank");$("info").textContent="No file open";ui();draw();hint()}

// ───────── Batch state
const B={items:[],set:{...PRE.professional,thick:0,ext:true},sel:new Set,scope:"all",state:"idle",filter:"all",queue:[],crew:[],n:0,last:null,times:[],saved:0};
const ST={waiting:"Waiting",processing:"Processing",completed:"Completed",failed:"Failed"};
const setOf=i=>i.own||B.set,keyOf=s=>argsOf(s).join();
/** A finished file whose settings have moved on since. Files edited by hand are left alone. */
const changed=i=>i.st==="completed"&&!i.hand&&i.used!==keyOf(setOf(i));
const todo=()=>B.items.filter(i=>i.st==="waiting"||i.st==="failed"||changed(i));

// ───────── Adding files
/** Size and resolution from the first bytes, without decoding the picture. */
async function peek(f){const u=new Uint8Array(await f.slice(0,65536).arrayBuffer()),d=new DataView(u.buffer);
  if(u[0]===137&&u[1]===80&&u.length>32&&d.getUint32(12)===0x49484452)return{w:d.getUint32(16),h:d.getUint32(20),dpi:dpiOf(u)};
  if(u[0]===255&&u[1]===216)for(let i=2;i+9<u.length&&u[i]===255;i+=2+d.getUint16(i+2))if([0xc0,0xc1,0xc2].includes(u[i+1]))return{w:d.getUint16(i+7),h:d.getUint16(i+5),dpi:dpiOf(u)};
  return{w:0,h:0,dpi:0}}
const isArt=f=>/\.(png|jpe?g)$/i.test(f.name)||/^image\/(png|jpeg)$/.test(f.type);
async function addFiles(list){const all=[...list],good=all.filter(f=>isArt(f)&&!f.name.startsWith("."));good.sort((a,b)=>a.name.localeCompare(b.name,undefined,{numeric:true}));
  const same=(f,i)=>i.file.name===f.name&&i.file.size===f.size&&i.file.lastModified===f.lastModified;let dup=0;
  for(const f of good){if(B.items.some(i=>same(f,i))){dup++;continue}const i={id:++B.n,file:f,name:f.name,w:0,h:0,dpi:300,st:"waiting",own:null,out:null,doc:null,used:"",hand:false};B.items.push(i);makeCard(i);if(B.state!=="idle")B.queue.push(i)}
  const bad=all.length-good.length;if(bad||dup)say([bad&&`${bad} ${bad===1?"file was":"files were"} left out because only PNG and JPEG can be processed here.`,dup&&`${dup} already in the list.`].filter(Boolean).join(" "));
  bui();pump();preview()}
let previewing=false;
async function preview(){if(previewing)return;previewing=true;let i;while(i=B.items.find(x=>!x.seen)){i.seen=true;try{const p=await peek(i.file);if(p.w){i.w=p.w;i.h=p.h}if(p.dpi>30)i.dpi=p.dpi;tell(i);
    const s=p.w?Math.min(1,320/Math.max(p.w,p.h*1.35)):1;const b=await createImageBitmap(i.file,p.w?{resizeWidth:Math.max(1,Math.round(p.w*s)),resizeQuality:"medium"}:{});if(i.st!=="completed"){const c=i.card.querySelector("canvas");c.width=b.width;c.height=b.height;const x=c.getContext("2d");x.fillStyle="#fff";x.fillRect(0,0,c.width,c.height);x.drawImage(b,0,0)}b.close()}catch{if(i.st==="waiting"&&!i.w){i.st="failed";i.err="Damaged, or not a picture.";B.queue=B.queue.filter(q=>q!==i);tell(i);bui()}}}previewing=false}
/** Files and folders dropped on the window. */
async function dropBatch(t){const roots=[...t.items].map(i=>i.webkitGetAsEntry?.()).filter(Boolean),out=[];if(!roots.length)return addFiles(t.files);
  const walk=async e=>{if(e.isFile)return out.push(await new Promise((r,j)=>e.file(r,j)));const rd=e.createReader();for(;;){const part=await new Promise((r,j)=>rd.readEntries(r,j));if(!part.length)break;for(const c of part)await walk(c)}};
  for(const e of roots)try{await walk(e)}catch{}addFiles(out)}
function removeItems(set){for(const i of B.items)if(set.has(i.id)){i.card.remove();for(const w of B.crew)if(w.item===i)w.item=null}B.items=B.items.filter(i=>!set.has(i.id));B.queue=B.queue.filter(i=>!set.has(i.id));B.sel.clear();bui();pump()}

/** Empties the list for a new batch. The settings stay, and so do the files on disk. */
function clearBatch(){const wipe=()=>{cancelBatch();for(const i of B.items)i.card.remove();Object.assign(B,{items:[],scope:"all",filter:"all",last:null,times:[],saved:0});B.sel.clear();note="";$("grid").scrollTop=0;bui()};
  const lost=B.items.filter(i=>i.st==="completed"&&!i.saved).length;if(!lost&&B.state==="idle")return wipe();
  ask("Clear this batch?",(lost?`${lost} finished ${lost===1?"file has":"files have"} not been exported yet and will be lost. `:"Files are still being processed. ")+"Your original pictures and the SVGs already exported are not touched.","Clear batch","Keep it",wipe)}

// ───────── The queue. Several engines work side by side; each file goes through the full refinement.
const crewSize=()=>{const c=navigator.hardwareConcurrency||4,big=Math.max(0,...B.queue.map(i=>i.w*i.h));return!threads?1:Math.max(1,Math.min(6,Math.ceil(c/2),Math.floor(1.3e8/Math.max(1,big))))};
function hire(){const w={item:null,seq:0,t:0};w.eng=engine(m=>{if(m.ready)return;const i=w.item;if(m.id!=null&&m.id!==w.seq)return;w.item=null;
    if(i){if(m.size)[i.w,i.h]=m.size;if(m.out)finish(i,m.out,performance.now()-w.t);else fail(i,m.none?"No ink was found in this picture.":m.error||"The engine stopped on this picture.")}
    if(m.fatal){w.eng.kill();B.crew=B.crew.filter(x=>x!==w)}bui();pump()});B.crew.push(w);return w}
function pump(){if(B.state!=="running")return bui();
  while(B.queue.length){const w=B.crew.find(x=>!x.item)||(B.crew.length<crewSize()?hire():null);if(!w)break;const i=B.queue.shift();if(!B.items.includes(i))continue;
    w.item=i;w.t=performance.now();i.st="processing";i.err="";i.run=keyOf(setOf(i));w.eng.send({id:++w.seq,file:i.file,scan:SCAN,args:Float64Array.from(argsOf(setOf(i))),nb:0,nk:0});tell(i)}
  if(!B.queue.length&&!B.crew.some(w=>w.item)){B.state="idle";for(const w of B.crew.splice(1))w.eng.kill()}
  bui()}
function finish(i,o,ms){Object.assign(i,{st:"completed",out:o,used:i.run,doc:null,hand:false,err:"",els:null,saved:false});B.times.push(ms/Math.max(1,i.w*i.h));B.saved=0;drawResult(i);tell(i)}
function fail(i,why){i.st="failed";i.err=why;i.out=null;tell(i)}
function runItems(list){if(!list.length)return;for(const i of list){if(i.st==="processing"||B.queue.includes(i))continue;i.st="waiting";i.err="";tell(i);B.queue.push(i)}B.state="running";pump()}
function cancelBatch(){for(const w of B.crew){if(w.item){w.item.st=w.item.out?"completed":"waiting";tell(w.item)}w.eng.kill()}B.crew=[];for(const i of B.queue)if(i.out){i.st="completed";tell(i)}B.queue=[];B.state="idle";bui()}
$("bGo").onclick=()=>runItems(todo());$("bPause").onclick=()=>{B.state=B.state==="paused"?"running":"paused";pump()};$("bStop").onclick=cancelBatch;$("bRetry").onclick=()=>runItems(B.items.filter(i=>i.st==="failed"));

// ───────── Cards
const docOf=i=>i.doc||{els:i.els??=parseOut(i.out),fills:{},fill:"#000000",bg:null,rep:Array.from(i.out.subarray(0,18))};
const anchorsOf=d=>d.els.reduce((s,e)=>s+e.paths.reduce((t,p)=>t+p.n.length,0),0);
function drawResult(i){const c=i.card.querySelector("canvas"),s=Math.min(1,320/Math.max(i.w||1,(i.h||1)*1.35)),d=docOf(i),x=c.getContext("2d");c.width=Math.max(1,i.w*s);c.height=Math.max(1,i.h*s);x.fillStyle=d.bg||"#fff";x.fillRect(0,0,c.width,c.height);x.scale(s,s);for(const e of d.els){x.fillStyle=d.fills[e.id]||d.fill;x.fill(new Path2D(pathText(e,0,0,1)),"evenodd")}if(!i.doc)i.els=null}
function makeCard(i){const st=mk("div",{className:"st"},mk("i"),mk("span"),mk("button",{hidden:true}));
  i.card=mk("article",{className:"card",tabIndex:0},mk("div",{className:"pic"},mk("canvas",{width:2,height:2})),mk("div",{className:"cap"},mk("b",{textContent:i.name,title:i.name}),mk("small",{textContent:" "}),st),mk("button",{className:"x",textContent:"×",title:"Remove from the list",onclick:e=>{e.stopPropagation();removeItems(new Set([i.id]))}}));
  i.card.querySelector(".x").ariaLabel="Remove "+i.name;i.card.setAttribute("role","option");
  i.card.onclick=e=>{if(e.target.closest("button"))return;if(e.shiftKey&&B.last){const v=shown(),a=v.indexOf(B.last),b=v.indexOf(i);for(let k=Math.min(a,b);k<=Math.max(a,b);k++)B.sel.add(v[k].id)}else if(e.metaKey||e.ctrlKey)B.sel.has(i.id)?B.sel.delete(i.id):B.sel.add(i.id);else{const only=B.sel.size===1&&B.sel.has(i.id);B.sel.clear();if(!only)B.sel.add(i.id)}B.last=i;B.scope=B.sel.size?B.scope:"all";bui()};
  i.card.ondblclick=e=>{if(!e.target.closest("button"))inspect(i)};
  i.card.onkeydown=e=>{if(e.target!==i.card)return;if(e.key==="Enter")inspect(i);else if(e.key===" "){e.preventDefault();i.card.click()}else if(e.key==="Delete"||e.key==="Backspace")removeItems(B.sel.size?new Set(B.sel):new Set([i.id]))};
  $("grid").append(i.card);tell(i)}
/** Brings one card up to date. */
function tell(i){const c=i.card;c.dataset.st=i.st;c.querySelector("small").textContent=i.w?`${num(i.w)} × ${num(i.h)} px`:i.st==="failed"?"Cannot be opened":"Reading…";const s=c.querySelector(".st span"),b=c.querySelector(".st button");
  s.className=i.st==="failed"?"why":"";s.textContent=i.st==="failed"?"Failed. "+i.err:i.st==="completed"?changed(i)?"Settings changed":"Completed"+(i.hand?", edited":""):ST[i.st];s.title=s.textContent;
  b.hidden=i.st!=="completed"&&i.st!=="failed";b.textContent=i.st==="failed"?"Retry":"Inspect";b.onclick=()=>i.st==="failed"?runItems([i]):inspect(i);
  let o=c.querySelector(".own");if(i.own&&!o)c.append(o=mk("span",{className:"own",textContent:"Own settings"}));else if(!i.own&&o)o.remove();
  if(i.st==="completed"){const n=i.doc?anchorsOf(i.doc):kindsum(i.out);c.querySelector("small").textContent=`${num(i.w)} × ${num(i.h)} px, ${num(n)} anchors`}}
const kindsum=o=>o[11]+o[12]+o[13]+o[14];
const shown=()=>B.items.filter(i=>B.filter==="all"||i.st===B.filter);

// ───────── Batch panel
seg($("scope"),[["all","All files"],["sel","Selected"]],v=>{if(v==="sel"&&!B.sel.size)return say("Click a file first, then give it its own settings.");B.scope=v;bui()});
seg($("bpre"),Object.keys(PRE).map(p=>[p,p[0].toUpperCase()+p.slice(1)]),p=>setBatch(s=>({...PRE[p],thick:0,ext:s.ext})));
const picked=()=>B.items.filter(i=>B.sel.has(i.id)),scopeSet=()=>B.scope==="sel"&&B.sel.size?setOf(picked()[0]):B.set;
function setBatch(f){if(B.scope==="sel"&&B.sel.size)for(const i of picked()){i.own=f({...setOf(i)})}else B.set=f({...B.set});for(const i of B.items)tell(i);bui()}
for(const[n,k,t]of[["Corner rounding","round","Rounds the tips of strokes and dots. 25 is the light rounding of a cut nib, 0 leaves them pointed. Joins stay sharp."],["Curve smoothness","smooth","Longer ripples along the edge count as roughness as this goes up."],["Stroke straightness","straight","Draws strokes in one sweep and irons out wobbles, flat spots and elbows. Higher goes further. A lean or a bow is kept."],["Shape preservation","shape","Limits how far any part of the edge may move."],["Anchor point optimization","anchors","Fewer anchors as this goes up, while the curve still follows the edge."],["Detail preservation","detail","Keeps small features that stand out from the edge around them."]])
  slider($("bsl"),n,t,()=>scopeSet()[k],v=>setBatch(s=>({...s,[k]:v})),{begin(){}});
sw("bsl","Nodes on extrema",()=>scopeSet().ext,v=>setBatch(s=>({...s,ext:v})));
const clearOwn=mk("button",{textContent:"Use the settings for all files",hidden:true,onclick:()=>{for(const i of picked()){i.own=null;tell(i)}B.scope="all";bui()}});$("bsl").append(clearOwn);
let note="";function say(t){note=t;bui();clearTimeout(say.t);say.t=setTimeout(()=>{note="";bui()},7000)}
function bui(){if(document.body.dataset.mode!=="batch")return;const n=B.items.length,c={waiting:0,processing:0,completed:0,failed:0};for(const i of B.items)c[i.st]++;const left0=B.items.filter(i=>i.st==="waiting"||changed(i)).length,go=left0?todo().length:0,busy=B.state!=="idle",done=c.completed+c.failed,pc=n?Math.floor(done/n*100):0;
  $("empty").hidden=!!n;$("bGo").hidden=busy;$("bGo").disabled=!go;const ch=B.items.filter(changed).length;$("bGo").textContent=!n||go===n?"Process all":go?ch===left0?`Process ${go} changed`:`Process remaining ${go}`:c.completed?"All processed":"Process all";
  $("bPause").hidden=$("bStop").hidden=!busy;$("bPause").textContent=B.state==="paused"?"Resume":"Pause";$("bRetry").hidden=!c.failed||busy;$("bRetry").textContent=`Retry failed (${c.failed})`;
  $("bOut").disabled=$("bZip").disabled=!c.completed;$("bOut").classList.toggle("gold",!busy&&c.completed>0&&!go);$("bGo").classList.toggle("gold",go>0);
  $("bClear").hidden=!n;$("bDel").hidden=!B.sel.size;$("bDel").textContent=B.sel.size===n&&n>1?"Remove all":`Remove selected (${B.sel.size})`;
  $("bsay").textContent=note;$("bm").firstElementChild.style.width=pc+"%";$("bm").setAttribute("aria-valuenow",pc);
  const left=B.queue.concat(B.crew.map(w=>w.item).filter(Boolean)),rate=B.times.slice(-12),eta=rate.length>1&&B.state==="running"?left.reduce((s,i)=>s+i.w*i.h,0)*rate.reduce((a,b)=>a+b,0)/rate.length/Math.max(1,B.crew.length)/1000:0;
  $("bpc").replaceChildren(...(!n?["No files yet"]:[mk("b",{textContent:pc+" %"}),` ${c.completed} of ${n} completed`+(c.failed?`, ${c.failed} failed`:"")+(B.state==="paused"?c.processing?`, finishing ${c.processing}, then paused`:", paused":eta>3?`, about ${eta<90?Math.ceil(eta)+" seconds":Math.ceil(eta/60)+" minutes"} left`:"")]));
  $("chips").replaceChildren(...["all",...Object.keys(ST)].map(k=>{const b=mk("button",{onclick:()=>{B.filter=k;bui()}},k==="all"?"All":ST[k],mk("b",{textContent:k==="all"?n:c[k]}));b.setAttribute("aria-pressed",B.filter===k);return b}));
  for(const i of B.items){i.card.hidden=B.filter!=="all"&&i.st!==B.filter;i.card.setAttribute("aria-selected",B.sel.has(i.id))}
  const own=B.scope==="sel"&&B.sel.size,p=picked();press($("scope"),own?"sel":"all");$("scope").lastChild.textContent=B.sel.size?`Selected (${B.sel.size})`:"Selected";const oc=B.items.filter(i=>i.own).length;
  $("scopeT").textContent=own?p.length===1?`Only for ${p[0].name}.`:`Only for the ${p.length} selected files.`:"For every file"+(oc?`, except ${oc} with ${oc===1?"its":"their"} own settings.`:".");clearOwn.hidden=!own||!p.some(i=>i.own);
  const s=scopeSet(),pr=Object.keys(PRE).find(n=>Object.keys(PRE[n]).every(q=>PRE[n][q]===s[q]))||"custom";press($("bpre"),pr);$("bnote").textContent=NOTE[pr];inputs.forEach(f=>f())}
$("bAdd").onclick=$("bAdd2").onclick=()=>$("bFile").click();$("bDir").onclick=()=>$("bFold").click();for(const k of["bFile","bFold"])$(k).onchange=e=>{const f=[...e.target.files];e.target.value="";addFiles(f)};$("bDel").onclick=()=>removeItems(new Set(B.sel));
addEventListener("keydown",e=>{if(document.body.dataset.mode!=="batch"||document.querySelector("dialog[open]")||e.target.matches?.("input"))return;if((e.metaKey||e.ctrlKey)&&e.key.toLowerCase()==="a"){e.preventDefault();B.sel=new Set(shown().map(i=>i.id));bui()}else if(e.key==="Escape"){B.sel.clear();B.scope="all";bui()}});

// ───────── Quality control: one file of the batch in the full workspace
async function inspect(i){if(i.st==="processing")return say("This file is being processed. It can be opened in a moment.");if(i.st==="failed"&&!i.w)return say("This file cannot be opened.");
  if(document.body.dataset.mode==="inspect")await leave(true);let b;try{b=await createImageBitmap(i.file)}catch{fail(i,"Damaged, or not a picture.");return bui()}
  const[c,x]=blank(b.width,b.height);x.drawImage(b,0,0);b.close();B.queue=B.queue.filter(q=>q!==i);
  document.body.dataset.mode="inspect";const d=docOf.call(null,i.out||i.doc?i:{doc:{...fresh(),set:{...setOf(i)}}});const given={...fresh(),...d,set:{...(i.doc?.set||setOf(i))}};if(!i.doc)i.els=null;
  $("fmt").children[0].click();adopt(c,i.name,i.dpi,i,given);const v=shown().includes(i)?shown():B.items;$("posI").textContent=`${v.indexOf(i)+1} of ${v.length}`;$("posI").title=i.name;$("prevI").disabled=$("nextI").disabled=v.length<2;view.mode="split";setMode("split");cv.focus({preventScroll:true})}
/** Keeps whatever was changed while inspecting. */
async function leave(stay){const i=src?.item;if(!i)return;while(running||again)await new Promise(r=>setTimeout(r,40));
  if(doc.els.length&&(undoS.length||!i.out)){const d=snap();i.doc=d;i.w=src.w;i.h=src.h;i.st="completed";i.err="";i.hand=Object.keys(d.edited).length>0||d.hidden.length>0||d.strokes.length>0||d.keep.length>0||JSON.stringify(d.scan)!==JSON.stringify(SCAN)||Object.keys(d.fills).length>0||d.fill!=="#000000"||!!d.bg||!!d.set.thick||!!d.extOnly;
    const k=keyOf(d.set);i.own=k===keyOf(B.set)?null:{...d.set};i.used=k;i.saved=false;B.saved=0;drawResult(i)}
  tell(i);src=null;doc=null;undoS.length=redoS.length=0;if(!stay){document.body.dataset.mode="batch";bui()}pump()}
const hopI=n=>{const v=shown().includes(src.item)?shown():B.items,k=v.indexOf(src.item);for(let s=1;s<=v.length;s++){const t=v[(k+n*s+v.length*s)%v.length];if(t.st!=="processing"&&t.st!=="failed")return t===src.item?0:inspect(t)}};
$("toBatch").onclick=()=>go("batch");$("prevI").onclick=()=>hopI(-1);$("nextI").onclick=()=>hopI(1);
$("redoI").onclick=()=>{remember();const f=fresh();doc={...f,set:{...B.set},els:doc.els,rep:doc.rep};cache.clear();sel.clear();nodes.clear();syncInputs();run();ui()};

// ───────── Export. New names only: an existing file in the folder is never replaced.
const svgOf=i=>{const d=docOf(i),t=svgText({...d,fills:d.fills||{},fill:d.fill||"#000000"},{w:i.w,h:i.h,dpi:i.dpi});if(!i.doc)i.els=null;return t};
function names(list){const used=new Set,m=new Map;for(const i of list){const b=i.name.replace(/\.[^.]+$/,"");let n=b+".svg",k=2;while(used.has(n.toLowerCase()))n=`${b} (${k++}).svg`;used.add(n.toLowerCase());m.set(i,n)}return m}
const forExport=()=>{const sel=picked().filter(i=>i.st==="completed");return sel.length>1?sel:B.items.filter(i=>i.st==="completed")};
function report(done,where,fails,moved){const rest=B.items.filter(i=>i.st!=="completed"),b=$("rb");$("rh").textContent=done?`${done} SVG ${done===1?"file":"files"} exported`:"Nothing was exported";b.replaceChildren(mk("p",{textContent:where}));
  const ul=(t,l)=>l.length&&b.append(mk("p",{textContent:t}),mk("ul",{},...l.map(x=>mk("li",{textContent:x}))));
  ul(`${fails.length} failed to export:`,fails);ul("Renamed, because a file with that name was already there:",moved);ul("Not exported, because they are not finished:",rest.map(i=>i.name+(i.st==="failed"?": "+i.err:"")));$("report").showModal();if(done)B.saved=1}
$("rx").onclick=()=>$("report").close();$("rclear").onclick=()=>{$("report").close();clearBatch()};$("bClear").onclick=clearBatch;
$("bOut").onclick=async()=>{const list=forExport();if(!list.length)return;if(!self.showDirectoryPicker)return zipOut("This browser cannot save into a folder, so the files are in one ZIP. In Chrome you can choose a folder.");
  let dir;try{dir=await showDirectoryPicker({mode:"readwrite"})}catch(e){if(e.name==="AbortError")return;return zipOut("This window cannot save into a folder, so the files are in one ZIP.")}
  const nm=names(list),fails=[],moved=[];let n=0;$("bOut").disabled=true;
  for(const i of list){try{let name=nm.get(i);const base=name.slice(0,-4);for(let k=2;;k++){try{await dir.getFileHandle(name)}catch(e){if(e.name==="NotFoundError")break;if(e.name!=="TypeMismatchError")throw e}name=`${base} (${k}).svg`}
      const h=await dir.getFileHandle(name,{create:true}),w=await h.createWritable();await w.write(svgOf(i));await w.close();n++;i.saved=true;if(name!==nm.get(i))moved.push(`${nm.get(i)} saved as ${name}`)}catch(e){fails.push(`${i.name}: ${e.message}`)}
    note=`Exporting ${n} of ${list.length}…`;if(n%5===0){bui();await new Promise(r=>setTimeout(r))}}
  note="";bui();report(n,`Saved in “${dir.name}”. Your PNG files were not touched.`,fails,moved)};
$("bZip").onclick=()=>zipOut("");
async function zipOut(why){const list=forExport();if(!list.length)return;note="Packing the ZIP…";bui();const nm=names(list),fails=[],files=[];for(const i of list){try{files.push([nm.get(i),new TextEncoder().encode(svgOf(i))])}catch(e){fails.push(`${i.name}: ${e.message}`)}await new Promise(r=>setTimeout(r))}
  const blob=await zip(files);note="";bui();const saved=await saveBlob(blob,"Tarteesh_SVG_files.zip","application/zip");if(saved==null)return;if(saved!=="")for(const i of list)if(!fails.some(f=>f.startsWith(i.name+":")))i.saved=true;report(saved===""?0:files.length,saved===""?BLOCKED:`${why?why+" ":""}Saved as ${saved}. Your PNG files were not touched.`,fails,[])}
const CRC=Uint32Array.from({length:256},(_,n)=>{for(let k=0;k<8;k++)n=n&1?n>>>1^0xedb88320:n>>>1;return n>>>0});
async function zip(files){const parts=[],dir=[];let at=0;const now=new Date,time=now.getHours()<<11|now.getMinutes()<<5|now.getSeconds()>>1,date=now.getFullYear()-1980<<9|now.getMonth()+1<<5|now.getDate();
  for(const[name,data]of files){let c=~0;for(let i=0;i<data.length;i++)c=CRC[(c^data[i])&255]^c>>>8;c=~c>>>0;let body=data,how=0;try{body=new Uint8Array(await new Response(new Blob([data]).stream().pipeThrough(new CompressionStream("deflate-raw"))).arrayBuffer());how=8}catch{}
    const n=new TextEncoder().encode(name),head=(sig,extra)=>{const h=new DataView(new ArrayBuffer(extra?46:30));let o=0;const u4=v=>{h.setUint32(o,v,true);o+=4},u2=v=>{h.setUint16(o,v,true);o+=2};u4(sig);if(extra)u2(20);u2(20);u2(2048);u2(how);u2(time);u2(date);u4(c);u4(body.length);u4(data.length);u2(n.length);u2(0);if(extra){u2(0);u2(0);u2(0);u4(0);u4(at)}return h.buffer};
    dir.push(head(0x02014b50,true),n);parts.push(head(0x04034b50),n,body);at+=30+n.length+body.length}
  const size=dir.reduce((s,x)=>s+x.byteLength,0),end=new DataView(new ArrayBuffer(22));end.setUint32(0,0x06054b50,true);end.setUint16(8,files.length,true);end.setUint16(10,files.length,true);end.setUint32(12,size,true);end.setUint32(16,at,true);return new Blob([...parts,...dir,end.buffer],{type:"application/zip"})}

// ───────── Home pictures: plain pen shapes. A broad nib held at one angle, moved along a curve.
{const V=[15,-19],stroke=(...c)=>{const a=c.map((v,i)=>v+V[i%2]),z=c.map((v,i)=>v-V[i%2]);return`M${a[0]} ${a[1]}C${a.slice(2)}L${z[6]} ${z[7]}C${[z[4],z[5],z[2],z[3],z[0],z[1]]}Z`},dot=(x,y)=>`M${x} ${y-24}L${x+24} ${y}L${x} ${y+24}L${x-24} ${y}Z`;
const svg=(d,box="0 0 320 220")=>`<svg viewBox="${box}" aria-hidden="true"><path d="${d}" fill="#111" stroke="#111" stroke-width="5" stroke-linejoin="round"/></svg>`;
const sweep="M640 300L706 352C748 470 700 612 560 692C470 742 356 748 262 700L286 668C400 690 500 664 574 590C646 516 664 410 640 300Z",nuqta="M430 318L504 372L452 450L376 394Z",q=(x,y,round)=>round?`<circle cx="${x}" cy="${y}" r="9"/>`:`<rect x="${x-8}" y="${y-8}" width="16" height="16"/>`;
$("artOne").innerHTML=`<svg viewBox="190 280 580 480" aria-hidden="true"><path d="${sweep}${nuqta}" fill="#111" stroke="#2e85ff" stroke-width="3"/><path d="M700 612L470 742" stroke="#2e85ff" stroke-width="2.4"/><g fill="#2e85ff"><circle cx="700" cy="612" r="6"/><circle cx="470" cy="742" r="6"/></g><g fill="#fff" stroke="#2e85ff" stroke-width="3">${[[640,300],[706,352],[560,692,1],[262,700],[286,668],[574,590,1],[430,318],[504,372],[452,450],[376,394]].map(a=>q(...a)).join("")}</g></svg>`;
$("artMany").innerHTML=[svg(sweep+nuqta,"190 280 580 480"),svg(dot(160,60)+dot(120,140)+dot(200,140)),svg(stroke(150,30,158,80,160,130,166,190)+dot(230,150)),svg(stroke(275,80,262,185,75,195,50,95)+dot(165,60)),svg(stroke(295,60,200,20,130,200,30,150)),svg(stroke(60,50,120,75,180,120,265,165)+dot(215,65)+dot(110,160))].map(s=>`<div>${s}</div>`).join("")}
addEventListener("beforeunload",e=>{if((B.items.some(i=>i.st==="completed")&&!B.saved)||B.state!=="idle"||undoS.length)e.preventDefault()});
go("home");
gunzip(b64($("wasm").textContent)).then(w=>{wasm=w;main=engine(receive)}).catch(()=>$("stat").textContent=NOENGINE);
