/* ---------- Game save ---------- */
let G=null;
// "1-2026-11-29_14-02-03.bin" (UTC) -> your local date and time
function backupWhen(name){const m=/^\d+-(\d{4})-(\d\d)-(\d\d)_(\d\d)-(\d\d)-(\d\d)(?:-(\d+))?\.bin$/.exec(name);if(!m)return name;
  const d=new Date(Date.UTC(+m[1],m[2]-1,+m[3],+m[4],+m[5],+m[6]));
  return d.toLocaleString(undefined,{dateStyle:"medium",timeStyle:"medium"})+(m[7]?` (#${m[7]})`:"")}
function gameRender(s){
  G=s;
  statusRender();
  $("gExe").textContent=s.exe||"not picked yet";
  $("gSrc").textContent=s.source?(s.source+(s.source_ok?"":" \u2014 can't be read (moved or deleted?) - the saved copy of its layout is used")):"not picked (the app uses the layout it has saved or built in)";
  const sel=$("gPlayer");
  sel.innerHTML=s.players.length?s.players.map(id=>`<option value="${id}"${id===s.player?" selected":""}>Player ${id}</option>`).join(""):'<option value="">no saves found</option>';
  sel.disabled=!s.players.length;
  $("gRead").disabled=!s.exe||!s.players.length;
  $("gEdit").disabled=!s.exe||!s.players.length;
  $("cLock").hidden=!!s.exe;$("cMain").hidden=!s.exe;
  $("gCheck").disabled=!s.exe||!s.players.length;
  $("gPack").disabled=!s.exe||!s.file_open||s.file_errors>0;
  $("gNames").textContent=s.exe&&(s.storage_name||s.config_name)?`(saves in ${s.storage_name}, config ${s.config_name})`:"";
  const on=s.server||s.server_admin;
  $("gSrv").textContent=!s.exe?"pick the server exe first":s.server?"\u25cf running (in its own window)":s.server_admin?"\u25cf running as administrator \u2014 close its window to stop it":"stopped";
  $("gSrv").style.color=on?"#5fd38a":"";
  $("gSrvStart").disabled=!s.exe||on;$("gSrvStop").disabled=!s.server;
  // the server window closed without Stop (crashed, or closed by hand)
  if(s.server_exit!=null&&s.server_exit>=0)msg($("gMsg"),`The server closed by itself (exit code ${s.server_exit}${s.server_exit===0?", a normal exit - maybe its window was closed":" - it may have crashed: start it again from its folder to read its message"}).`,s.server_exit===0);
  $("gCli").textContent=s.client||"not picked yet";
  $("gCliStart").disabled=!s.client;$("gCliRestart").disabled=!s.client;$("gBoth").disabled=!s.client||!s.exe||on;
  $("gFile").textContent=!s.file_open?"To pack: open or read a file in Check file first.":s.file_errors?`Check file shows ${s.file_errors} error${s.file_errors===1?"":"s"} — fix ${s.file_errors===1?"it":"them"} first; a file with errors is never packed.`:`Will pack: ${s.file_name}`;
  $("gFile").className="at-msg"+(s.file_open&&s.file_errors?" bad":"");
  if(s.message)msg($("gMsg"),s.message,s.ok);
  $("gBackups").innerHTML=s.backups.length?s.backups.map(b=>`<div class="row"><span title="${esc(b)}">${esc(backupWhen(b))}</span><button type="button" data-restore="${esc(b)}" data-label="Restore\u2026">Restore&hellip;</button></div>`).join(""):'<div class="at-empty">No backups for this player yet &mdash; one is made every time the save is replaced.</div>';
  $("gBackups").querySelectorAll("[data-restore]").forEach(b=>b.onclick=async()=>{
    if(b.dataset.arm!=="1"){b.dataset.arm="1";b.textContent="Click again to restore";b.classList.add("primary");setTimeout(()=>{b.dataset.arm="";b.textContent="Restore…";b.classList.remove("primary")},4000);return}
    gameRender(await api("/game/restore",{name:b.dataset.restore}));
  });
}
async function gameRefresh(){gameRender(await api("/game/state"))}
$("gSrvStart").onclick=async()=>gameRender(await api("/game/server-start",{}));
$("gCheck").onclick=async()=>{$("gCheck").disabled=true;gameRender(await api("/game/check-save",{}));$("gCheck").disabled=false};
$("cLockPick").onclick=async()=>gameRender(await api("/game/pick-exe",{}));
$("gCliPick").onclick=async()=>gameRender(await api("/game/pick-client",{}));
$("gSrcPick").onclick=async()=>{const s=await api("/game/pick-source",{});gameRender(s);if(s.message)msg($("gMsg"),s.message,s.ok);D=null};
$("gCliRestart").onclick=async()=>{$("gCliRestart").disabled=true;gameRender(await api("/game/client-restart",{}))};
$("gCliStart").onclick=async()=>gameRender(await api("/game/client-start",{}));
$("gBoth").onclick=async()=>{const s=await api("/game/server-start",{});gameRender(s);if(!s.ok)return;
  setTimeout(async()=>gameRender(await api("/game/client-start",{})),2000)}; // give the server a moment first
$("gSrvStop").onclick=async()=>{$("gSrvStop").disabled=true;$("gSrv").textContent="stopping\u2026";gameRender(await api("/game/server-stop",{}))};
// notice when the server starts or stops outside the app (status bar + Game save)
setInterval(async()=>{if(G&&G.exe&&!document.hidden){const s=await api("/game/state");if(s.server!==G.server||s.server_admin!==G.server_admin)gameRender(s)}},3000);
$("gPick").onclick=async()=>{gameRender(await api("/game/pick-exe",{}));D=null};
$("gPlayer").onchange=async()=>gameRender(await api("/game/player",{id:+$("gPlayer").value}));
$("gRead").onclick=async()=>{const s=await api("/game/read",{});gameRender(s);if(s.ok)msg($("gMsg"),s.message+" Open the Check file tab to see it.",true)};
// Read the save into the site's .zon editor (its saved state, localStorage zzz_exp_zon), then
// open the editor. If the editor already holds a loaded or edited file, a second click is needed.
$("gEdit").onclick=async()=>{
  const b=$("gEdit");
  let cur=null;try{cur=JSON.parse(localStorage.getItem("zzz_exp_zon")||"null")}catch(e){}
  const busyFile=cur&&cur.file&&(cur.src!=="template"||(cur.changed||[]).length);
  if(busyFile&&b.dataset.arm!=="1"){b.dataset.arm="1";b.textContent=`Click again: replaces ${cur.fname||"the file"} in the .zon editor`;setTimeout(()=>{b.dataset.arm="";b.textContent="Read into .zon editor"},4000);return}
  b.dataset.arm="";b.textContent="Reading\u2026";b.disabled=true;
  const s=await api("/game/read",{});gameRender(s);
  b.textContent="Read into .zon editor";
  if(!s.ok)return;
  const raw=await (await fetch("/api/check/text")).text();
  const crlf=raw.includes("\r\n"),file=raw.replace(/\r\n/g,"\n");
  try{localStorage.setItem("zzz_exp_zon",JSON.stringify({file,base:file,fname:s.file_name||`${s.player}.zon`,src:"game",crlf,changed:[]}))}
  catch(e){msg($("gMsg"),"Couldn't hand the file to the .zon editor: "+e,false);return}
  try{sessionStorage.setItem("zzz_app_open_zon","1")}catch(e){}
  location.href="index.html";
};
$("gPack").onclick=async()=>{
  const b=$("gPack");
  if(b.dataset.arm!=="1"){b.dataset.arm="1";b.textContent=`Click again: replace player ${G.player}'s save`;b.classList.add("primary");
    // logged in while packing: logging out afterwards writes the old save back over it
    if(G.server||G.server_admin)msg($("gMsg"),"The server is running: if you're logged in to the game, log out first - logging out after packing writes your old save back over it.",false);
    setTimeout(()=>{b.dataset.arm="";b.textContent="Pack Check file into the save…";b.classList.remove("primary")},G.server||G.server_admin?8000:4000);return}
  b.dataset.arm="";b.textContent="Packing…";b.disabled=true;
  gameRender(await api("/game/pack",{}));
  b.textContent="Pack Check file into the save…";
};
