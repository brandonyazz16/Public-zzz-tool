/* ---------- Game data ---------- */
let D=null;
const n=v=>Number.isInteger(v)?v.toLocaleString("en-US"):String(Math.round(v*100)/100);
const pic=id=>`<img src="assets/img/${id}.webp" alt="" onerror="this.remove()">`;
// ---- Stats at any level (from the exe's own tables, when they were read exactly; checked to give
// the same level-60 numbers as shown before they're used)
const LV={level:60,promoted:false};
function lvRank(L,prom){if(L>=60)return 6;if(L%10===0)return prom?L/10+1:Math.max(1,L/10);return Math.floor(L/10)+1}
function lvAgent(c,L,prom){
  const a=D.levels&&(D.levels.agents||[]).find(x=>x.id===c.id);if(!a)return null;
  const at=(lv,rk)=>{const r=a.ranks.find(x=>x[0]===rk)||[rk,0,0,0];
    return {hp:a.hp+Math.floor(a.hp_growth*(lv-1)/10000)+r[1],atk:a.atk+Math.floor(a.atk_growth*(lv-1)/10000)+r[2],def:a.def+Math.floor(a.def_growth*(lv-1)/10000)+r[3]}};
  const ck=at(60,6);if(ck.hp!==c.hp||ck.atk!==c.atk||ck.def!==c.def)return null; // doesn't match: keep level 60
  return at(L,lvRank(L,prom));
}
function lvWeng(w,L,prom){
  const lv=D.levels;if(!lv||!lv.wengines)return null;
  const x=lv.wengines.find(y=>y.id===w.id);if(!x)return null;
  const rate=l=>{const r=lv.rates.find(y=>y.rarity===x.rarity&&y.level===l);return r?r.rate:null};
  const star=s=>lv.stars.find(y=>y.rarity===x.rarity&&y.star===s);
  const at=(l,s)=>{const r=rate(l),st=star(s);if(r==null||!st)return null;return {base:Math.floor(x.base*(10000+r+st.base_rate)/10000),k:(10000+st.rand_rate)}};
  const top=at(60,5);if(!top||top.base!==w.base)return null;
  const s=Math.min(5,Math.max(0,lvRank(L,prom)-1)),v=at(L,s);if(!v)return null;
  return {base:v.base,adv:Math.round(w.adv*v.k/top.k*100)/100};
}
function dataRender(){
  try{statusRender()}catch(e){}
  // how the exe's game tables were read
  const L=D&&D.layout;
  if(L&&L.from){const f=L.tables.filter(t=>t.found).length,all=L.tables.filter(t=>t.findable).length;
    $("dTables").innerHTML=`Game tables: <b>${f} of ${all}</b> found by their exact layout (${esc(L.from)})`+(L.exact.length?` &middot; read exactly: ${esc(L.exact.join(", "))}`:"")+
      (L.source_bad?` &middot; <b class="bad">the picked source folder couldn't be read</b>`:"")+(L.mismatch.length?` &middot; <b class="bad">the source folder doesn't match this exe</b> (${L.mismatch.length} tables differ - update one of them)`:"")}
  else $("dTables").textContent="";
  if(!D)return;
  syncRender();
  const q=$("dFind").value.toLowerCase().trim();
  const hit=(name,id)=>!q||name.toLowerCase().includes(q)||String(id).includes(q);
  const has=D.levels&&D.levels.agents&&D.levels.agents.length;
  $("dLevelRow").hidden=!has;
  if(has&&!$("dLevel").options.length){$("dLevel").innerHTML=Array.from({length:60},(_,i)=>`<option${i===59?" selected":""}>${i+1}</option>`).join("")}
  const LVL=+LV.level,P=LV.promoted;
  $("dProm").disabled=LVL%10!==0||LVL>=60;
  let off=0;
  const view=c=>{if(LVL===60||!has)return c;const v=lvAgent(c,LVL,P);if(!v){off++;return c}return Object.assign({},c,v)};
  const wview=w=>{if(LVL===60||!has)return w;const v=lvWeng(w,LVL,P);if(!v){off++;return w}return Object.assign({},w,v)};
  const cs=D.characters.filter(c=>hit(niceName(c.name),c.id)||hit(c.name,c.id)).map(view),ws=D.wengines.filter(w=>w.rank!=="B"&&hit(w.name,w.id)).map(wview); // B-rank: left out, like on the site
  $("dLevelNote").textContent=!has||LVL===60?"":`Level ${LVL}, promotion ${lvRank(LVL,P)} - HP / ATK / DEF and W-Engine stats at this level`+(off?` (${off} kept at level 60: their tables didn't match)`:"");
  $("dCount").textContent=D.characters.length?`${D.characters.length} characters \u00b7 ${D.wengines.filter(w=>w.rank!=="B").length} W-Engines`:"";
  $("dChars").innerHTML=cs.length?`<table class="at-table"><thead><tr><th></th><th>Character</th><th>Specialty</th><th class="num">HP</th><th class="num">ATK</th><th class="num">DEF</th><th class="num">Impact</th><th class="num">CRIT Rate</th><th class="num">CRIT DMG</th><th class="num">AM</th><th class="num">AP</th><th class="num" title="Energy Regen, or Automatic Sharpness / Adrenaline Accumulation for characters that don't use Energy">Energy Regen</th>${D.has_skins?'<th title="skin_id values for the .zon (0 = no skin), from the server exe">Skins (skin_id)</th>':""}</tr></thead><tbody>`+
    cs.map(c=>`<tr><td class="pic">${pic(c.id)}</td><td>${esc(niceName(c.name))} <span class="at-muted">(${c.id})</span></td><td>${esc(SPEC[c.id]||"")}</td><td class="num">${n(c.hp)}</td><td class="num">${n(c.atk)}</td><td class="num">${n(c.def)}</td><td class="num">${n(c.impact)}</td><td class="num">${n(c.crit_rate)}%</td><td class="num">${n(c.crit_dmg)}%</td><td class="num">${c.anomaly_mastery}</td><td class="num">${c.anomaly_proficiency}</td><td class="num">${c.energy_regen!=null?n(c.energy_regen):ACC[c.id]?`<span title="${esc(ACC[c.id].full)}">${esc(ACC[c.id].v)} <span class="at-muted">${esc(ACC[c.id].kind)}</span></span>`:`<span class="at-muted" title="Doesn't use Energy">\u2014</span>`}</td>${D.has_skins?`<td class="at-muted">${c.skins.length?c.skins.join(", "):"\u2014"}</td>`:""}</tr>`).join("")+`</tbody></table>`:'<div class="at-empty">No characters'+(q?" match.":" yet.")+'</div>';
  $("dWengs").innerHTML=ws.length?`<table class="at-table"><thead><tr><th></th><th>W-Engine</th><th>Rank</th><th>Base stat</th><th class="num"></th><th>Advanced stat</th><th class="num"></th></tr></thead><tbody>`+
    ws.map(w=>`<tr><td class="pic">${pic(w.id)}</td><td>${w.known?esc(w.name):`<span class="at-muted">${esc(w.name)}</span>`} <span class="at-muted">(${w.id})</span></td><td><span class="at-rk ${w.rank}">${w.rank}</span></td><td>${esc(w.base_stat)}</td><td class="num">${n(w.base)}</td><td>${esc(w.adv_stat)}</td><td class="num">${n(w.adv)}${w.adv_pct?"%":""}</td></tr>`).join("")+`</tbody></table>`:'<div class="at-empty">No W-Engines'+(q?" match.":" yet.")+'</div>';
  try{sortable($("dChars"));sortable($("dWengs"))}catch(e){}
}
// Exe vs site: missing entries and numbers that differ (the site's level-60 values)
// Numbers where the exe disagrees but the site's value was confirmed in game
const CONFIRMED={"1491/Base Energy Regen":1}; // Sunna: exe says 1.2, in game it's 1
// skins the site shows fewer of on purpose (Sunbringer's other ids are her three forms, not outfits)
const SKIN_OK={"1601":1};
const num=v=>{const x=parseFloat(String(v).replace(/[,%]/g,""));return isNaN(x)?null:x};
function syncRows(){
  const rows=[];
  // the source folder is another version than the exe
  if(D&&D.layout&&D.layout.mismatch.length)rows.push({kind:"Source folder",id:"",name:"Source folder",what:"Doesn't match the server exe",detail:D.layout.mismatch.length+" tables differ ("+D.layout.mismatch.slice(0,6).join(", ")+(D.layout.mismatch.length>6?", \u2026":"")+") - update the source folder or the exe"});
  // the site doesn't list something the app needs (window.ZZZ_SITE): say so first
  if(D&&D.characters.length&&SITE_MISSING.length)rows.push({kind:"Site",id:"",name:"Site data for the app",what:"Missing",detail:SITE_MISSING.join(", ")+" (site-src/build.py, window.ZZZ_SITE)"});
  if(!D||!D.characters.length||!Object.keys(SITE.chars).length)return rows.length?rows:null;
  const CS=[["Base HP","hp"],["Base ATK","atk"],["Base DEF","def"],["Base Impact","impact"],["CRIT Rate","crit_rate"],["CRIT DMG","crit_dmg"],["Anomaly Mastery","anomaly_mastery"],["Anomaly Proficiency","anomaly_proficiency"],["Base Energy Regen","energy_regen"]];
  for(const c of D.characters){
    const id=String(c.id),stats=CS.map(([l,k])=>`${l.replace("Base ","")} ${n(c[k]??0)}${/CRIT/.test(l)?"%":""}`).join(" \u00b7 ");
    if(!SITE.chars[id]){rows.push({kind:"Character",id,name:niceName(c.name),what:"Not on the site",detail:stats});continue}
    const b=SITE.base[id];
    if(!b){rows.push({kind:"Character",id,name:SITE.chars[id],what:"No base stats on the site",detail:stats});continue}
    for(const [l,k] of CS){
      if(!(l in b))continue;           // e.g. Sharpness / Adrenaline characters have no Energy Regen row
      const sv=num(b[l]),ev=c[k];
      if(ev==null||sv==null)continue;
      if(CONFIRMED[id+"/"+l]===sv)continue; // the site's number was confirmed in game
      if(Math.abs(sv-ev)>0.001)rows.push({kind:"Character",id,name:SITE.chars[id],what:l,detail:`exe ${n(ev)} \u00b7 site ${b[l]}`});
    }
  }
  for(const w of D.wengines){
    const id=String(w.id),stats=`${w.base_stat} ${n(w.base)} \u00b7 ${w.adv_stat} ${n(w.adv)}${w.adv_pct?"%":""}`;
    if(w.rank==="B")continue;          // the site leaves out B-rank W-Engines on purpose
    if(!SITE.wengs[id]){rows.push({kind:"W-Engine",id,name:w.name,what:"Not on the site",detail:`${w.rank}-rank \u00b7 ${stats}`});continue}
    const wi=SITE.winfo[id];if(!wi)continue;
    const sb=num(wi[0]&&wi[0][1]),sa=num(wi[1]&&wi[1][1]);
    if(sb!=null&&Math.abs(sb-w.base)>0.001)rows.push({kind:"W-Engine",id,name:SITE.wengs[id],what:wi[0][0],detail:`exe ${n(w.base)} \u00b7 site ${wi[0][1]}`});
    if(sa!=null&&Math.abs(sa-w.adv)>0.001)rows.push({kind:"W-Engine",id,name:SITE.wengs[id],what:wi[1][0],detail:`exe ${n(w.adv)}${w.adv_pct?"%":""} \u00b7 site ${wi[1][1]}`});
    // name: the exe's text vs the site's (unless the site already writes the exe's name into the .zon)
    const sn=SITE.wengs[id].replace(/\s*\([^)]*Exclusive\)\s*$/,"");
    if(w.exe_name&&sn!==w.exe_name&&SITE.zonWeng[id]!==w.exe_name)rows.push({kind:"W-Engine",id,name:SITE.wengs[id],what:"Name",detail:`exe "${w.exe_name}" \u00b7 site "${sn}"`});
  }
  // Core, skins, Potential: every playable agent the exe has
  const CORE_K={11101:["hp",1],11102:["hpPct",100],12101:["atk",1],12102:["atkPct",100],12201:["impact",1],20101:["cr",100],21101:["cdmg",100],23101:["penr",100],30501:["er",100],31201:["ap",1],31401:["am",1]};
  const sitePots=new Set(SITE.pots||[]);
  for(const a of (D.agents||[])){
    const id=String(a.id),name=SITE.chars[id]||a.name;
    if(!SITE.chars[id])continue;   // already listed as "Not on the site"
    const last=(a.core||[])[(a.core||[]).length-1],sc=SITE.core[id]||{};
    if(last)[[last[0],last[1]],[last[2],last[3]]].forEach(([st,v])=>{const k=CORE_K[st];if(!k)return;const ev=v/k[1],sv=sc[k[0]];
      if(sv==null)rows.push({kind:"Core",id,name,what:"Core "+k[0],detail:`exe +${n(ev)} \u00b7 site has none`});
      else if(Math.abs(sv-ev)>0.001)rows.push({kind:"Core",id,name,what:"Core "+k[0],detail:`exe +${n(ev)} \u00b7 site +${n(sv)}`})});
    const zn=SITE.zonChar[id]||a.zon,ss=(SITE.skins[zn]||[]).map(Number).sort(),es=(a.skins||[]).slice().sort();
    if(es.length&&ss.join()!==es.join()&&!SKIN_OK[id])rows.push({kind:"Skins",id,name,what:"Skins",detail:`exe ${es.join(", ")} \u00b7 site ${ss.join(", ")||"none"}`});
    if((a.potential>0)!==sitePots.has(zn))rows.push({kind:"Potential",id,name,what:"Potential",detail:a.potential>0?`exe: up to ${a.potential} \u00b7 site: none`:"exe: none \u00b7 site: has Potential"});
  }
  // Endgame: Remielle's built-in zones the exe doesn't have
  if(EGD&&EGD.builtin){const bad=EGD.builtin.filter(z=>!z.valid&&EG_ROWS.some(g=>g[1].some(x=>x[0]===z.entrance)));if(bad.length&&!EGD.from_file)rows.push({kind:"Endgame",id:"",name:"Deadly Assault",what:`${bad.length} built-in zones missing`,detail:"Endgame tab \u2192 \"Create the server config with the newest zones\""})}
  return rows;
}
function syncRender(){
  const rows=syncRows();
  if(!rows){$("dSync").innerHTML="";$("sCount").textContent="";return}
  const miss=rows.filter(r=>r.what==="Not on the site").length;
  $("sCount").textContent=rows.length?`${miss} not on the site \u00b7 ${rows.length-miss} to check`:"";
  $("dSync").innerHTML=rows.length?`<table class="at-table"><thead><tr><th></th><th>Name</th><th>What</th><th>Details</th></tr></thead><tbody>`+
    rows.map(r=>`<tr><td class="pic">${r.id?pic(r.id):""}</td><td>${esc(r.name)} <span class="at-muted">(${r.kind}${r.id?" "+r.id:""})</span></td><td>${r.what==="Not on the site"?'<span class="at-sev error">not on the site</span>':esc(r.what)}</td><td>${esc(r.detail)}</td></tr>`).join("")+`</tbody></table>`:'<div class="at-empty">The site has everything in your remielle.exe, with the same numbers.</div>';
}
let EGD=null;
async function dataLoad(){
  if(D&&D.characters.length){dataRender();return}
  try{EGD=await api("/endgame")}catch(e){EGD=null}
  msg($("dMsg"),"Reading the server exe\u2026",true);
  D=await api("/data");
  if(!D.exe)msg($("dMsg"),"Pick the server exe in the Game save tab first.",false);
  else if(D.error_message)msg($("dMsg"),D.error_message,false);
  else msg($("dMsg"),"");  // the status bar already shows which exe
  dataRender();
}
$("dFind").addEventListener("input",dataRender);
$("dLevel").addEventListener("change",()=>{LV.level=+$("dLevel").value;dataRender()});
$("dProm").addEventListener("change",()=>{LV.promoted=$("dProm").checked;dataRender()});
