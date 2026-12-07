// App tools: helpers, the site's lists (for Exe vs site), tabs. Loaded first.
const $=id=>document.getElementById(id);
const esc=s=>String(s).replace(/[&<>"]/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;"}[c]));
async function api(path,body){
  const r=await fetch("/api"+path,body===undefined?{}:{method:"POST",body:JSON.stringify(body)});
  return r.json();
}
// the site's styles, version and game tags, taken from its index.html (its look, not its data)
fetch("index.html").then(r=>r.text()).then(t=>{
  const m=t.match(/<style>([\s\S]*?)<\/style>/);if(m)$("siteCss").textContent=m[1];
  const v=t.match(/class="ver-tag">([^<]*)</);if(v)$("verTag").textContent=v[1];
  const g=t.match(/class="game-tag"[^>]*>([^<]*)</);if(g)$("gameTag").textContent=g[1];
});
let SPEC={},ACC={},SITE={chars:{},wengs:{},base:{},winfo:{},core:{},zonChar:{},zonWeng:{},skins:{},pots:[]};
// The site's lists, for Exe vs site: only what the site lists for the app (window.ZZZ_SITE,
// built by site-src/build.py), read from index.html in a hidden frame before anything is added
// to them. SITE_MISSING names whatever the site doesn't have, instead of breaking quietly.
let SITE_MISSING=[];
function readSite(d){
  const need=["CHARS_S","CHARS_A","WENGS_S","WENGS_A","CHAR_BASE","CHAR_CORE","CHAR_SPEC","WINFO","ZON_CHAR","ZON_WENG","SKINS","POT_CHARS"];
  SITE_MISSING=need.filter(k=>d[k]===undefined);
  for(const k of ["CHARS_S","CHARS_A"])for(const [id,name] of d[k]||[])SITE.chars[id]=name;
  for(const k of ["WENGS_S","WENGS_A"])for(const [id,name] of d[k]||[])SITE.wengs[id]=name;
  for(const [id,rows] of Object.entries(d.CHAR_BASE||{})){
    SITE.base[id]=Object.fromEntries(rows.map(r=>[r[0],r[1]]));
    // characters that don't use Energy have "Automatic Sharpness / Adrenaline Accumulation" there
    for(const r of rows){const m=/^Automatic (\w+) Accumulation$/.exec(r[0]);if(m)ACC[id]={full:r[0],kind:m[1],v:r[1]}}
  }
  for(const [id,w] of Object.entries(d.WINFO||{}))if(w&&w.base)SITE.winfo[id]=w.base;
  for(const [id,rows] of Object.entries(d.CHAR_CORE||{})){const t={};for(const x of rows||[])t[x.k]=(t[x.k]||0)+ +x.per*+x.levels;SITE.core[id]=t}
  SPEC=Object.assign({},d.CHAR_SPEC||{});
  SITE.zonChar=Object.assign({},d.ZON_CHAR||{});SITE.zonWeng=Object.assign({},d.ZON_WENG||{});SITE.skins=Object.assign({},d.SKINS||{});
  SITE.pots=d.POT_CHARS?[...d.POT_CHARS]:[];
}
const siteReady=new Promise(done=>{
  const f=document.createElement("iframe");
  f.src="index.html";f.title="";f.setAttribute("aria-hidden","true");f.tabIndex=-1;
  f.style.cssText="position:absolute;width:1px;height:1px;left:-9999px;border:0";
  const end=()=>{try{f.remove()}catch(e){}done();try{dataRender()}catch(e){}};
  f.onload=()=>{try{const z=f.contentWindow.ZZZ_SITE;if(z&&z.data)readSite(z.data);else SITE_MISSING=["window.ZZZ_SITE"]}catch(e){SITE_MISSING=["window.ZZZ_SITE ("+e+")"]}end()};
  setTimeout(()=>{if(f.isConnected){SITE_MISSING=["the site didn't load"];end()}},20000);
  document.body.appendChild(f);
});
// tabs
document.querySelectorAll(".tabs .tab").forEach(b=>b.onclick=()=>{
  try{localStorage.setItem("zzz_app_tab",b.dataset.v)}catch(e){}
  document.querySelectorAll(".tabs .tab").forEach(x=>x.classList.toggle("active",x===b));
  document.querySelectorAll(".at-view").forEach(v=>v.classList.toggle("on",v.id==="v-"+b.dataset.v));
  if(b.dataset.v==="game")gameRefresh();else if(b.dataset.v==="data")dataLoad();else if(b.dataset.v==="endgame")egLoad();else if(b.dataset.v==="lookup")lkLoad();else ckRender(null);
});


// ---- Setup + status bar (top of App tools): server exe, bootstrap, source folder, server
function statusRender(){
  const s=typeof G!=="undefined"&&G,el=$("stBar");if(!el||!s)return;
  const base=p=>p?p.split(/[\\/]/).pop():"";
  const L=typeof D!=="undefined"&&D&&D.layout;
  const it=(k,cls,v,btn,title)=>`<span class="it" title="${esc(title||"")}"><span class="k">${k}</span> <span class="v ${cls}">${esc(v)}</span>${btn||""}</span>`;
  const items=[
    s.exe?it("Server exe","ok","\u2713 "+base(s.exe),"",s.exe):it("Server exe","no","not picked",'<button type="button" data-st="pick-exe">Pick&hellip;</button>'),
    s.client?it("Bootstrap","ok","\u2713 "+base(s.client),"",s.client):it("Bootstrap","off","not picked",'<button type="button" data-st="pick-client">Pick&hellip;</button>'),
    !s.source?it("Source folder","off","not picked",'<button type="button" data-st="pick-source">Pick&hellip;</button>',"Optional: the server's source code"):
      !s.source_ok?it("Source folder","no","can't be read","",s.source):
      L&&L.mismatch&&L.mismatch.length?it("Source folder","no","doesn't match the exe","",s.source):it("Source folder","ok","\u2713 "+base(s.source),"",s.source),
    !s.exe?"":it("Server",s.server||s.server_admin?"ok":"off",s.server?"\u25cf running":s.server_admin?"\u25cf running (admin)":"stopped",
      s.server||s.server_admin?"":'<button type="button" data-st="server-start">Start</button>'),
  ];
  el.innerHTML=items.join("")+'<span class="it" style="margin-left:auto"><button type="button" id="repBtn" title="Saves one text file with what the app knows (versions, the exe and source folder checks, the last messages) - send it when something goes wrong. Your saves and .zon files are not in it.">Save a report&hellip;</button></span>';
  $("repBtn").onclick=saveReport;
  el.querySelectorAll("[data-st]").forEach(b=>b.onclick=async()=>{b.disabled=true;const r=await api("/game/"+b.dataset.st,{});gameRender(r);if(r.message)msg($("gMsg"),r.message,r.ok);if(b.dataset.st!=="server-start")D=null});
}

// ---- Feel
// A button that started something stays locked ("working") until the app answers, so a double
// click can't run it twice.
let LAST_BTN=null,LAST_AT=0;
document.addEventListener("click",e=>{
  const b=e.target.closest("button");if(!b)return;
  if(b.classList.contains("working")){e.stopImmediatePropagation();e.preventDefault();return}
  LAST_BTN=b;LAST_AT=Date.now();
},true);
const apiRaw=api;
api=async function(path,body){
  const b=body!==undefined&&LAST_BTN&&Date.now()-LAST_AT<400?LAST_BTN:null;
  if(b)b.classList.add("working");
  try{return await apiRaw(path,body)}finally{if(b)b.classList.remove("working")}
};
// Two-click buttons: their own label comes back on Esc or when they time out
function disarm(b){if(!b||b.dataset.arm!=="1")return;b.dataset.arm="";if(b.dataset.label)b.textContent=b.dataset.label;b.classList.remove("primary")}
document.querySelectorAll("button").forEach(b=>{if(!b.dataset.label)b.dataset.label=b.textContent});
document.addEventListener("keydown",e=>{if(e.key==="Escape")document.querySelectorAll('button[data-arm="1"]').forEach(disarm)});
// Game data tables: click a column to sort (again: the other way); kept while searching
let SORT={};
function sortable(box){
  const t=box&&box.querySelector("table");if(!t)return;
  const ths=[...t.querySelectorAll("thead th")];
  const apply=()=>{const st=SORT[box.id];if(!st)return;const tb=t.tBodies[0];
    const key=tr=>{const c=tr.cells[st.col];const x=(c?c.textContent:"").trim(),n=parseFloat(x.replace(/[,%]/g,""));return isNaN(n)?x.toLowerCase():n};
    [...tb.rows].sort((a,b)=>{const x=key(a),y=key(b);return (typeof x===typeof y?(x<y?-1:x>y?1:0):(typeof x==="number"?-1:1))*st.dir}).forEach(r=>tb.appendChild(r));
    ths.forEach((h,i)=>h.setAttribute("aria-sort",i===st.col?(st.dir>0?"ascending":"descending"):"none"))};
  ths.forEach((h,i)=>{if(!h.textContent.trim())return;h.style.cursor="pointer";h.title="Sort";h.tabIndex=0;
    const go=()=>{const st=SORT[box.id];SORT[box.id]={col:i,dir:st&&st.col===i?-st.dir:1};apply()};
    h.onclick=go;h.onkeydown=e=>{if(e.key==="Enter"||e.key===" "){e.preventDefault();go()}}});
  apply();
}

/* a character's name as people say it: the server names one by its text key when the exe has no
   text for it (Avatar_Female_Size03_Kafka_En = Kafka) */
function niceName(n){const m=/^Avatar_(?:Female|Male)_Size\d+_(.+)_En$/.exec(String(n||""));return m?m[1].replace(/_/g," "):n}

// ---- Save a report: one text file to send when something goes wrong. Only what the app knows
// about itself and your server exe - no saves, no .zon files. Paths are included (they help).
async function saveReport(){
  const L=[];const add=(k,v)=>L.push(k+": "+(typeof v==="string"?v:JSON.stringify(v)));
  const get=async p=>{try{return await api(p)}catch(e){return {error:String(e)}}};
  add("Report made",new Date().toString());
  add("App / site version",($("verTag")&&$("verTag").textContent)||"?");
  add("Game version (site)",($("gameTag")&&$("gameTag").textContent)||"?");
  add("Window",navigator.userAgent);
  add("Drawing",($("gfx")&&$("gfx").textContent)||"?");
  const g=await get("/game/state");
  add("Server exe",g.exe||"not picked");add("Storage / config names",[g.storage_name,g.config_name]);
  add("Source folder",g.source||"not picked");add("Source folder readable",g.source_ok);
  add("Bootstrap",g.client||"not picked");add("Server",g.server?"running":g.server_admin?"running (admin)":"stopped");
  add("Players",g.players);
  const d=await get("/data");
  if(d&&d.layout)add("Table layout",{from:d.layout.from,source_bad:d.layout.source_bad,mismatch:d.layout.mismatch,exact:d.layout.exact});
  add("Read from the exe",{characters:(d.characters||[]).length,wengines:(d.wengines||[]).length,new_fields:d.new_fields,new_entrances:d.new_entrances});
  const k=await get("/lookup");
  add("Check file lists",{characters_from:k.chars_from,characters:(k.characters||[]).length,w_engines:(k.w_engines||[]).length,discs:(k.discs||[]).length,sections:(k.sections||[]).length,zones:(k.zones||[]).length});
  const e=await get("/endgame/state");
  add("Endgame",{config:e.config_name,from_file:e.from_file,zones:e.zones,builtin_missing:(e.builtin||[]).filter(z=>!z.valid).map(z=>z.entrance+" "+z.id)});
  const c=await get("/check/report");
  add("Check file",c&&c.open?{name:c.name,errors:c.errors,problems:(c.problems||[]).slice(0,30).map(p=>`${p.line}:${p.col} ${p.sev} ${p.msg}`)}:"no file open");
  let scan="";try{scan=localStorage.getItem("zzz_last_scan")||""}catch(x){}
  L.push("","Last loading screen:",scan||"(not kept)");
  L.push("","Last messages:",...(typeof MSG_LOG!=="undefined"&&MSG_LOG.length?MSG_LOG:["(none)"]));
  const t=L.join("\r\n")+"\r\n";
  const stamp=new Date().toISOString().slice(0,19).replace(/[T:]/g,"-");
  const a=document.createElement("a");a.href=URL.createObjectURL(new Blob([t],{type:"text/plain"}));a.download=`zzz-tool-report-${stamp}.txt`;
  document.body.appendChild(a);a.click();a.remove();
  msg(null,"Report made - save it, then send that file when you ask for help.",true);
}
