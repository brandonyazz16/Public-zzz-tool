// App tools: what runs when the page opens. Loaded last.
ckRender(null);
// at start: the game state (Check file is locked until remielle.exe is picked)
gameRefresh().catch(()=>{});
// check everything at start: the Game data tab shows how many things differ from your remielle.exe
(async()=>{try{const st=await api("/game/state");if(!st.exe)return;await siteReady;await dataLoad();const r=syncRows()||[];
  const t=document.querySelector('.tabs .tab[data-v="data"]');if(t&&r.length){t.innerHTML=`Game data <span class="at-sev error" style="margin-left:4px">${r.length}</span>`;t.title=`${r.length} thing${r.length===1?"":"s"} in your server exe that the site doesn't have or shows differently - see "Exe vs site"`}}catch(e){}})();
// Graphics: is the window drawn by the graphics card (smooth pictures, like your browser)
// or in software (harsher)? Read from WebGL, which only works on the graphics card here.
(()=>{let t="software drawing (no graphics card) \u2014 pictures look harsher than in your browser";
  try{const g=document.createElement("canvas").getContext("webgl");
    if(g){const x=g.getExtension("WEBGL_debug_renderer_info");t="graphics card \u2014 "+(x?g.getParameter(x.UNMASKED_RENDERER_WEBGL):g.getParameter(g.RENDERER))}}catch(e){}
  $("gfx").textContent="Drawing: "+t;})();

// the tab used last time (every tab's script is loaded by now)
try{const t=localStorage.getItem("zzz_app_tab");const b=t&&document.querySelector(`.tabs .tab[data-v="${t}"]`);if(b&&t!=="check")b.click()}catch(e){}
