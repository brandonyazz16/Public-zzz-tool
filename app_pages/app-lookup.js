// Look up: one search over everything a .zon can name, read from your server exe - with the exact
// .zon line to copy. Nothing here changes any file.
let LK=null;
const LK_KINDS=[["all","Everything"],["char","Characters"],["weng","W-Engines"],["disc","Disc pieces"],["section","Spawn places"],["zone","Deadly Assault zones"]];
function lkRows(){
  if(!LK)return [];
  const z=s=>JSON.stringify(s);
  const rows=[],real=n=>/[A-Za-z0-9]/.test(n); // the exe has a few placeholder names ("...")
  for(const c of LK.characters)rows.push({k:"char",name:niceName(c.name),as:c.name,id:c.id||"",line:`.name = ${z(c.name)},`,note:"character block; also works as .control_guise_avatar"});
  for(const w of LK.w_engines.filter(real))rows.push({k:"weng",name:w,as:w,id:"",line:`.weapon = .{ .name = ${z(w)}, .refine = 1 },`,note:"refine 1-5"});
  for(const d of LK.discs.filter(real))rows.push({k:"disc",name:d,as:d,id:"",line:`.id = .{ .name = ${z(d)}, .rarity = .s },`,note:"[n] = the slot it goes in"});
  for(const s of LK.sections.filter(real))rows.push({k:"section",name:s,as:s,id:"",line:`.main_city = .{ .section = ${z(s)} },`,note:"where you spawn"});
  for(const x of LK.zones){const adv=x.kind==="adversity";
    rows.push({k:"zone",name:`${adv?"ADVERSITY":"NORMAL"} · ${egLabel(x.id)||x.id}`,as:String(x.id),id:x.id,line:`.{ .entrance = .${adv?"boss_challenge_adversity_1":"boss_challenge_trial_1"}, .id = ${x.id} },`,note:adv?"an Adversity slot (1-2)":"a Floor slot (1-3)"})}
  return rows;
}
function lkRender(){
  const q=$("lkQ").value.trim().toLowerCase(),kind=$("lkKind").value;
  const all=lkRows().filter(r=>(kind==="all"||r.k===kind)&&(!q||r.name.toLowerCase().includes(q)||String(r.as).toLowerCase().includes(q)||String(r.id).includes(q)));
  const shown=all.slice(0,300),lab=Object.fromEntries(LK_KINDS);
  $("lkCount").textContent=LK?`${all.length} found${all.length>shown.length?" (first 300 shown - type more to narrow it)":""}`:"";
  $("lkList").innerHTML=!LK?'<div class="at-empty">Reading your server exe&hellip;</div>':!LK.exe?'<div class="at-empty">Pick your server exe in Game save first.</div>':shown.length?
    `<table class="at-table"><thead><tr><th>What</th><th>Name</th><th class="num">ID</th><th>.zon line</th><th></th></tr></thead><tbody>`+
    shown.map((r,i)=>`<tr><td class="at-muted">${esc(lab[r.k].replace(/s$/,""))}</td><td>${esc(r.name)}${r.as!==r.name&&r.k==="char"?` <span class="at-muted">(written ${esc(r.as)})</span>`:""}</td><td class="num">${esc(r.id)}</td><td><code title="${esc(r.note)}">${esc(r.line)}</code></td><td><button type="button" data-lk="${i}">Copy</button></td></tr>`).join("")+`</tbody></table>`
    :'<div class="at-empty">Nothing matches.</div>';
  $("lkList").querySelectorAll("button[data-lk]").forEach(b=>b.onclick=()=>lkCopy(shown[+b.dataset.lk].line));
}
async function lkCopy(t){
  let ok=false;
  try{await navigator.clipboard.writeText(t);ok=true}catch(e){
    const ta=document.createElement("textarea");ta.value=t;document.body.appendChild(ta);ta.select();
    try{ok=document.execCommand("copy")}catch(e2){}ta.remove()}
  msg(null,ok?`Copied: ${t}`:"Couldn't copy - select the line and press Ctrl+C.",ok);
}
async function lkLoad(){
  if(!LK){lkRender();try{LK=await api("/lookup")}catch(e){LK={exe:false,characters:[],w_engines:[],discs:[],sections:[],zones:[]}}}
  lkRender();$("lkQ").focus();
}
$("lkKind").innerHTML=LK_KINDS.map(([v,l])=>`<option value="${v}">${l}</option>`).join("");
$("lkQ").oninput=$("lkKind").onchange=lkRender;
