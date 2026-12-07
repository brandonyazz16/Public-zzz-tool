/* ---------- Check file ---------- */
let CK=null;
// Messages: all tabs write to the one line under the status bar (the first argument is kept so
// callers don't change). A "done" message fades after a while; a problem stays until the next one.
let MSG_T=0;
const MSG_LOG=[]; // the last messages, for Save a report
function msg(_el,t,ok){if(t){MSG_LOG.push(`${new Date().toLocaleTimeString()} ${ok?"ok ":"ERR"} ${t}`);if(MSG_LOG.length>40)MSG_LOG.shift()}
  const el=$("appMsg");if(!el)return;clearTimeout(MSG_T);
  el.textContent=t||"";el.className="at-msg at-msg-main"+(t?(ok?" ok":" bad"):"");
  if(t&&ok)MSG_T=setTimeout(()=>{if(el.textContent===t){el.textContent="";el.className="at-msg at-msg-main"}},12000)}
async function ckRender(r){
  if(!r)r=await api("/check/report");
  CK=r;
  $("ckFixAll").disabled=!r.open||!r.problems.some(p=>p.fix&&!p.manual);
  $("ckSave").disabled=!r.open;
  if(!r.open){$("ckSum").textContent="";$("ckList").innerHTML='<div class="at-empty">Open a .zon file, or read one from the game in Game save.</div>';return}
  const checks=r.problems.length-r.errors;
  $("ckSum").innerHTML=`<b>${esc(r.name||"player.zon")}</b> &middot; `+(r.errors?`<b class="bad">${r.errors} error${r.errors===1?"":"s"}</b>`:`<b class="ok">no errors</b>`)+(checks?` &middot; ${checks} to check`:"")+(r.fixes_applied?` &middot; ${r.fixes_applied} fix${r.fixes_applied===1?"":"es"} applied`:"");
  if(r.message)msg($("ckMsg"),r.message,true);
  if(!r.problems.length){$("ckList").innerHTML='<div class="at-empty">Nothing to fix &mdash; the server will accept this file.</div>';return}
  $("ckList").innerHTML=`<table class="at-table"><thead><tr><th>Line</th><th></th><th>Problem</th><th></th></tr></thead><tbody>`+
    r.problems.map(p=>`<tr><td class="ln">${p.line}:${p.col}</td><td><span class="at-sev ${p.sev}">${p.sev}</span></td><td>${esc(p.msg)}`+
      (p.ask?`<div class="ck-ask">This file has a field the app doesn't know: <b>.${esc(p.ask.split(".").slice(1).join("."))}</b> in <b>.${esc(p.ask.split(".")[0])}</b>. Is it supposed to be there (a new server field)? <button type="button" class="primary" data-accept="${esc(p.ask)}">Yes, it belongs</button> <button type="button" data-noask>No</button></div>`:"")+`</td><td class="fx">`+
      (p.fix?`<button type="button" data-fix="${p.i}"${p.manual?' class=""':' class="primary"'}>${esc(p.fix)}</button> `:"")+
      (p.choices.length?`<select data-pick="${p.i}"><option value="">Pick&hellip;</option>${p.choices.map((c,ci)=>`<option value="${ci}">${esc(niceName(c))}${niceName(c)!==c?` (written ${esc(c)})`:""}</option>`).join("")}</select>`:"")+
    `</td></tr>`).join("")+`</tbody></table>`;
  $("ckList").querySelectorAll("[data-accept]").forEach(b=>b.onclick=async()=>ckRender(await api("/check/accept",{key:b.dataset.accept})));
  $("ckList").querySelectorAll("[data-noask]").forEach(b=>b.onclick=()=>{const d=b.closest(".ck-ask");d.textContent="Okay - it stays an error. Fix it, or remove that line.";});
  $("ckList").querySelectorAll("[data-fix]").forEach(b=>b.onclick=async()=>ckRender(await api("/check/fix",{i:+b.dataset.fix})));
  $("ckList").querySelectorAll("[data-pick]").forEach(s=>s.onchange=async()=>{if(s.value!=="")ckRender(await api("/check/fix",{i:+s.dataset.pick,choice:+s.value}))});
}
$("ckOpen").onclick=()=>$("ckFile").click();
$("ckFile").onchange=async e=>{
  const f=e.target.files&&e.target.files[0];if(!f)return;
  const text=await f.text();e.target.value="";
  msg($("ckMsg"),"");
  ckRender(await api("/check/open",{name:f.name,text}));
};
$("ckFixAll").onclick=async()=>ckRender(await api("/check/fixall",{}));
$("ckSave").onclick=async()=>{
  const t=await (await fetch("/api/check/text")).text();
  const name=(CK&&CK.name?CK.name.replace(/\.zon$/i,""):"player")+"-fixed.zon";
  const a=document.createElement("a");a.href=URL.createObjectURL(new Blob([t],{type:"text/plain"}));a.download=name;
  document.body.appendChild(a);a.click();a.remove();
};

