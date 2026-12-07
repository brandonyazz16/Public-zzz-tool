/* ---------- Endgame (the server config's .hadal) ---------- */
/* the only zones the app keeps in the server config (owner: Deadly Assault Floor 1-3 and Adversity 1-2).
   Saving writes just these; anything else in .hadal (Adversity 3-4, Shiyu Defense,
   Free training) comes out. */
/* Two sections: each lists only its own kind of zone (normal / adversity). */
const EG_ROWS=[
  ["Deadly Assault \u2014 Normal",[["boss_challenge_trial_1","Floor 1"],["boss_challenge_trial_2","Floor 2"],["boss_challenge_trial_3","Floor 3"]],"normal"],
  ["Deadly Assault \u2014 Adversity",[["boss_challenge_adversity_1","Adversity 1"],["boss_challenge_adversity_2","Adversity 2"]],"adversity"]];
let EG=null;
/* Deadly Assault: normal or adversity. From the exe's ZoneInfo table (each zone's entrance:
   9-11 floors, 16-19 adversity); without it, the pattern that table shows: 7-digit 6905B11 /
   6905B21, 6-digit ending in 1 / 2. */
let EG_KIND={};
function daKind(id){
  if(EG_KIND[id])return EG_KIND[id];
  if(id>=6905000&&id<6906000)return id%100===11?"normal":id%100===21?"adversity":"";
  if(id>=690000&&id<700000)return id%10===1?"normal":id%10===2?"adversity":"";
  return "";
}
/* a readable name for a zone id, from the id patterns (the exe has no zone names) */
function egLabel(id){
  id=+id;const k=daKind(id),K=k==="normal"?"NORMAL":k==="adversity"?"ADVERSITY":"";
  if(K){
    if(id>=6905000&&id<6906000)return `${K} \u00b7 boss ${Math.floor(id/100)%10}`;
    if(id>=690400&&id<690600)return `${K} \u00b7 old boss ${Math.floor(id/10)%100}`;
    return `${K} \u00b7 old`;
  }
  if(id>=6905000&&id<6906000&&id%10===1){const b=Math.floor(id/100)%10,t=Math.floor(id/10)%10;if(t===1||t===2)return `Boss ${b} \u00b7 ${t===1?"normal":"adversity"}`}
  if(id>=690400&&id<690600){const bb=Math.floor(id/10)%100,v=id%10;return `Old boss ${bb} \u00b7 v${v}`}
  if(id>=690000&&id<700000)return "Special";
  if(id===61001)return "Stable";if(id===61002)return "Defensive";if(id===61003)return "Ambush";
  if(id>62000&&id<62100)return `Old floor ${id-62000}`;
  if(id>=620600&&id<620700&&id%10===1)return `Season ${Math.floor(id/10)%10}`;
  if(id>=620000&&id<630000)return "Special";
  if(id===890011)return "Free training";
  return "";
}
/* zone ids the owner has tried in game and that work (marked with a check in the dropdowns) */
const EG_OK=new Set([690061,690521,690531,690502,690432,690461,690441,6905411,6905511,6905611,6905421,6905521,6905621,620661,620671,620681,61001,61002,61003,890011]);
function egRender(r){
  EG=r;EG_KIND={};(r.da_kinds||[]).forEach(z=>EG_KIND[z.id]=z.kind);msg($("eMsg"),r.message,r.ok);
  if(!r.exe){$("eList").innerHTML='<div class="at-empty">Pick the server exe in Game save first.</div>';$("eSave").disabled=$("eReset").disabled=$("eNew").disabled=true;$("eSrc").textContent="";return}
  $("eSave").disabled=$("eNew").disabled=false;$("eReset").disabled=!r.from_file;
  // only the slots this tab manages count (the built-in list also has Shiyu / Free training)
  const shown=new Set(EG_ROWS.flatMap(g=>g[1].map(x=>x[0])));
  const bad=r.builtin.filter(z=>!z.valid&&shown.has(z.entrance)).length;
  $("eUndo").hidden=!r.backup_exists;
  document.querySelectorAll(".egCfg").forEach(b=>b.textContent=r.config_name||"the server config");
  $("eSrc").innerHTML=(r.from_file?`Using your <b>${esc(r.config_name||"server config")}</b>.`:`No .hadal in ${esc(r.config_name||"the server config")}: the server uses its <b>built-in list</b>.`)+(bad?` <b class="bad">The built-in list has ${bad} zone${bad===1?"":"s"} this exe doesn't have</b> - those won't show in game.`:"");
  const cur={};r.zones.forEach(z=>cur[z.entrance]=z.id);
  const bi={};r.builtin.forEach(z=>bi[z.entrance]=z.id);
  const lists={normal:r.da_ids.filter(id=>daKind(id)==="normal"),adversity:r.da_ids.filter(id=>daKind(id)==="adversity"),shiyu:r.shiyu_ids,all:[...r.shiyu_ids,...r.da_ids,...r.other_ids]};
  const has=new Set(lists.all);
  $("eList").innerHTML=EG_ROWS.map(([g,rows,k])=>`<h3 style="margin:14px 0 6px">${g}</h3><table class="at-table"><tbody>`+rows.map(([e,lab])=>{
      const v=cur[e]!=null?cur[e]:"",ids=[...lists[k]];if(v!==""&&!ids.includes(v))ids.unshift(v);
      const opts=`<option value="">(not set)</option>`+ids.map(id=>`<option value="${id}"${id===v?" selected":""}>${egLabel(id)?egLabel(id)+" ("+id+")":id}${EG_OK.has(id)?" \u2713 works":""}${!has.has(id)&&r.has_ids?" - not in this exe":""}${bi[e]===id?" (built-in)":""}</option>`).join("");
      const wrong=v!==""&&(k==="normal"||k==="adversity")&&daKind(v)&&daKind(v)!==k;
      // (an id this exe doesn't have already says so in the drop-down itself)
      const warn=(wrong?` <b class="bad">this is ${daKind(v)==="normal"?"a NORMAL":"an ADVERSITY"} zone</b>`:"");
      return `<tr><td style="width:140px">${lab}</td><td><select data-ent="${e}">${opts}</select>${warn}</td><td class="at-muted">.${e}</td></tr>`}).join("")+`</tbody></table>`).join("");
  egDups();
}
/* no duplicates: an id used by another slot in the same group shows "in use" and picking it swaps the two */
function egDups(){
  const tables=[...document.querySelectorAll("#eList table")];
  tables.forEach(t=>{
    const sels=[...t.querySelectorAll("select[data-ent]")];
    const mark=()=>sels.forEach(sl=>{const used=new Map();sels.forEach(o=>{if(o!==sl&&o.value)used.set(o.value,o.closest("tr").cells[0].textContent)});
      [...sl.options].forEach(op=>{if(!op.dataset.base)op.dataset.base=op.textContent;op.textContent=op.dataset.base+(used.has(op.value)?` \u2014 in ${used.get(op.value)} (pick to swap)`:"")})});
    sels.forEach(sl=>{sl.dataset.prev=sl.value;sl.addEventListener("change",()=>{
      const other=sels.find(o=>o!==sl&&o.value&&o.value===sl.value);
      if(other){const back=sl.dataset.prev;if(![...other.options].some(op=>op.value===back)){const op=document.createElement("option");op.value=back;op.textContent=back;other.appendChild(op)}other.value=back;other.dataset.prev=back}
      sl.dataset.prev=sl.value;mark()})});
    mark();
  });
}
async function egLoad(){egRender(await api("/endgame"))}
$("eSave").onclick=async()=>{const zones=[...document.querySelectorAll("#eList select[data-ent]")].filter(s=>s.value).map(s=>({entrance:s.dataset.ent,id:+s.value}));egRender(await api("/endgame/save",{zones}))};
// going back to an outdated built-in list needs a second click (with why)
$("eReset").onclick=async()=>{const b=$("eReset");
  const shownE=new Set(EG_ROWS.flatMap(g=>g[1].map(x=>x[0])));
  if(EG&&EG.builtin.some(z=>!z.valid&&shownE.has(z.entrance))&&b.dataset.arm!=="1"){b.dataset.arm="1";b.textContent="Click again: the built-in list has zones your exe doesn't have";b.classList.add("primary");
    msg($("eMsg"),"The server's built-in list has Deadly Assault zones your exe doesn't have - they won't show with it. Click again to go back to it anyway.",false);
    setTimeout(()=>disarm(b),6000);return}
  disarm(b);egRender(await api("/endgame/reset",{}))};
$("eUndo").onclick=async()=>{const b=$("eUndo");
  if(b.dataset.arm!=="1"){b.dataset.arm="1";b.textContent="Click again to restore";b.classList.add("primary");setTimeout(()=>{b.dataset.arm="";b.textContent="Restore the previous config\u2026";b.classList.remove("primary")},4000);return}
  b.dataset.arm="";b.textContent="Restore the previous config\u2026";b.classList.remove("primary");const r=await api("/endgame/restore-backup",{});if(r.exe===undefined)msg($("eMsg"),r.message,r.ok);else egRender(r)};
$("eNew").onclick=async()=>egRender(await api("/endgame/newest",{}));
