// Loaded into every page of the app window (never on the website): what only the app can do.
//  - an "App tools" link in the site's top bar
//  - Ctrl + mouse wheel zoom (same steps as Ctrl + / Ctrl -, remembered)
//  - in the .zon editor: "Pack into game" - writes the editor's file into a player's save
(function () {
  "use strict";
  const post = (p, b) => fetch("/api" + p, { method: "POST", body: JSON.stringify(b || {}) }).then(r => r.json());

  // ---- What this script may use from the site: only what the site lists in window.ZZZ_SITE
  // (built by site-src/build.py). Anything missing is named on the loading screen and in the
  // console, and the part that needs it is skipped - nothing breaks quietly.
  const Z = window.ZZZ_SITE;
  const SD = (Z && Z.data) || {}, SF = (Z && Z.fn) || {}, SL = (Z && Z.live) || {}, SE = (Z && Z.el) || {};
  const siteMissing = [];
  const siteHas = (...names) => {
    const miss = names.filter(n => n[0] === "#" ? !(SE[n.slice(1)] && document.getElementById(SE[n.slice(1)])) : (n in SL ? false : (SD[n] === undefined && SF[n] === undefined)));
    miss.forEach(n => { if (!siteMissing.includes(n)) siteMissing.push(n); });
    if (miss.length) console.warn("[app] the site is missing " + miss.join(", ") + " (window.ZZZ_SITE)");
    return !miss.length;
  };
  if (!Z) siteMissing.push("window.ZZZ_SITE");

  // ---- App tools link
  const nav = document.querySelector(".pnav");
  if (nav && !nav.querySelector('a[href="app.html"]')) {
    const a = document.createElement("a");
    a.href = "app.html"; a.textContent = "App tools"; a.dataset.p = "app";
    nav.appendChild(a);
  }

  // ---- no "For Windows only" banner in the app (it only runs on Windows); the website keeps it
  const wb = document.querySelector(".warnbar");
  if (wb) wb.remove();

  // ---- Start-up scan: a loading screen while the app reads everything out of remielle.exe, one
  // step at a time (each line is a real step on the app's side, with what it found). Only when the
  // exe hasn't been read yet this run (opening the app, or a new / changed remielle.exe).
  // ---- The app only opens with a server exe and a source folder connected (owner's rule).
  // Until both are picked (and readable), a full-window screen asks for them; nothing behind it
  // can be used. Picking both reloads the page (then the start-up scan runs).
  const gateDone = (async () => {
    let st;
    try { st = await post("/game/state"); } catch (e) { return; }
    if (st.exe && st.source_ok) return;
    if (st.gate_bypass) {
      // opened anyway: a strip at the top says what's missing, with the way back
      const bar = document.createElement("div");
      bar.style.cssText = "position:sticky;top:0;z-index:9999;background:#3a2a08;color:#f5d88a;border-bottom:1px solid #6b5a1e;padding:6px 12px;font:13px system-ui,sans-serif;display:flex;gap:10px;align-items:center;flex-wrap:wrap";
      bar.setAttribute("role", "status");
      bar.innerHTML = '<span></span><a href="app.html" style="color:#f5c542">Connect in App tools</a>';
      bar.firstChild.textContent = "Opened without " + [st.exe ? "" : "the server exe", st.source_ok ? "" : "the source folder"].filter(Boolean).join(" and ") + " - anything that needs it won't work until it's connected.";
      document.body.prepend(bar);
      return;
    }
    const css = document.createElement("style");
    css.textContent = `
#zgate{position:fixed;inset:0;z-index:100000;background:#0d0f14;color:#e6e8ee;display:flex;align-items:center;justify-content:center;font:15px/1.5 system-ui,"Segoe UI",sans-serif;overflow:auto}
#zgate .box{width:min(620px,calc(100vw - 32px));padding:24px 0}
#zgate h2{margin:0 0 6px;font-size:22px}
#zgate p{margin:0 0 18px;color:#9aa2b5}
#zgate .row{display:flex;gap:12px;align-items:center;justify-content:space-between;padding:14px 0;border-top:1px solid #1f2430}
#zgate .row:last-of-type{border-bottom:1px solid #1f2430}
#zgate .k{font-weight:600}#zgate .v{color:#9aa2b5;font-size:13px;overflow-wrap:anywhere;margin-top:2px}
#zgate .v.ok{color:#6fd38a}#zgate .v.no{color:#ff8a3d}
#zgate button{flex:none;padding:9px 16px;border-radius:8px;border:1px solid #3a4153;background:#1b2030;color:#e6e8ee;font:inherit;cursor:pointer}
#zgate button.primary{background:#f5c542;border-color:#f5c542;color:#1b1400;font-weight:700}
#zgate button:focus-visible{outline:2px solid #f5c542;outline-offset:2px}
#zgate .msg{min-height:1.4em;margin-top:14px;color:#ff8a3d;white-space:pre-wrap}`;
    document.head.appendChild(css);
    const main = document.querySelector("main"); if (main) main.inert = true;
    const g = document.createElement("div");
    g.id = "zgate"; g.setAttribute("role", "dialog"); g.setAttribute("aria-modal", "true"); g.setAttribute("aria-labelledby", "zgateH");
    document.body.appendChild(g);
    await new Promise(done => {
      const render = s => {
        const exeOk = !!s.exe, srcOk = !!s.source_ok;
        g.innerHTML = `<div class="box"><h2 id="zgateH">Connect your server</h2>
          <p>The app reads everything from your server exe and its source folder, so both are needed before it opens.</p>
          <div class="row"><div><div class="k">Server exe</div><div class="v ${exeOk ? "ok" : "no"}"></div></div><button type="button" data-p="pick-exe"${exeOk ? "" : ' class="primary"'}>${exeOk ? "Change\u2026" : "Pick server exe\u2026"}</button></div>
          <div class="row"><div><div class="k">Source folder</div><div class="v ${srcOk ? "ok" : "no"}"></div></div><button type="button" data-p="pick-source"${!srcOk && exeOk ? ' class="primary"' : ""}>${srcOk ? "Change\u2026" : "Pick source folder\u2026"}</button></div>
          <div class="msg" role="alert"></div>
          <p style="margin:22px 0 0;font-size:13px">Something not working? <button type="button" data-bypass style="padding:5px 12px;font-size:13px">Open anyway</button> <span style="color:#6b7385">(until the app is closed - anything that needs them won't work)</span></p></div>`;
        const vs = g.querySelectorAll(".v");
        vs[0].textContent = exeOk ? "\u2713 " + s.exe : "not picked";
        vs[1].textContent = srcOk ? "\u2713 " + s.source : s.source ? "can't be read (moved or deleted?) \u2014 pick it again" : "not picked \u2014 the folder with build.zig, src and assets (pick its build.zig)";
        g.querySelector("[data-bypass]").onclick = async e => {
          const b = e.currentTarget;
          if (b.dataset.arm !== "1") { b.dataset.arm = "1"; b.textContent = "Click again to open anyway"; setTimeout(() => { b.dataset.arm = ""; b.textContent = "Open anyway"; }, 5000); return; }
          b.disabled = true;
          try { await post("/game/gate-bypass"); } catch (err) {}
          done();
        };
        g.querySelectorAll("button[data-p]").forEach(b => b.onclick = async () => {
          b.disabled = true;
          let r; try { r = await post("/game/" + b.dataset.p); } catch (e) { r = null; }
          if (!r) { b.disabled = false; return; }
          if (r.exe && r.source_ok) { done(); return; }
          render(r);
          if (r.message && !r.ok) g.querySelector(".msg").textContent = r.message;
        });
        const first = g.querySelector("button.primary") || g.querySelector("button"); if (first) first.focus();
      };
      render(st);
    });
    location.reload();
    await new Promise(() => {}); // the page reloads
  })();

  const scanDone = (async () => {
    await gateDone;
    let first;
    try { first = await fetch("/api/scan").then(r => r.json()); } catch (e) { return; }
    if (first.done && !first.fresh) return; // already read, or no exe picked
    const css = document.createElement("style");
    css.textContent = `
#zscan{position:fixed;inset:0;z-index:99999;background:#0d0f14;color:#e6e8ee;display:flex;align-items:center;justify-content:center;font:14px/1.45 system-ui,"Segoe UI",sans-serif;transition:opacity .35s}
#zscan .box{width:min(560px,calc(100vw - 32px))}
#zscan h2{margin:0 0 4px;font-size:20px;font-weight:600}
#zscan .sub{color:#8b93a7;margin:0 0 18px;word-break:break-all;font-size:12px}
#zscan .bar{height:10px;border-radius:5px;background:#1f2430;overflow:hidden}
#zscan .fill{height:100%;width:0;background:linear-gradient(90deg,#f5c542,#ff8a3d);transition:width .15s}
#zscan .now{margin:10px 0 14px;color:#f5c542;min-height:20px}
#zscan ol{list-style:none;margin:0;padding:0;max-height:46vh;overflow:auto}
#zscan li{display:flex;justify-content:space-between;gap:12px;padding:3px 0;border-bottom:1px solid #1a1e28}
#zscan li span:last-child{color:#8b93a7;text-align:right}
#zscan li.warn span:last-child{color:#ff8a3d}
#zscan li.ok span:last-child{color:#6fd38a}`;
    document.head.appendChild(css);
    const ov = document.createElement("div");
    ov.id = "zscan";
    ov.innerHTML = `<div class="box" role="status" aria-live="polite"><h2>Reading the server exe</h2><p class="sub"></p><div class="bar"><div class="fill"></div></div><div class="now"></div><ol></ol></div>`;
    document.body.appendChild(ov);
    const fill = ov.querySelector(".fill"), now = ov.querySelector(".now"), list = ov.querySelector("ol");
    const line = (a, b, cls) => { const li = document.createElement("li"); if (cls) li.className = cls; li.innerHTML = "<span></span><span></span>"; li.children[0].textContent = a; li.children[1].textContent = b; list.appendChild(li); list.scrollTop = list.scrollHeight; };
    const pause = ms => new Promise(r => setTimeout(r, ms));
    const steps = first.total + 1; // + comparing with the site
    let r = first;
    for (;;) {
      line(r.label, r.note, /couldn't|not found/.test(r.note) ? "warn" : "");
      fill.style.width = ((r.step + 1) / steps * 100) + "%";
      if (r.done) break;
      now.textContent = r.next + "…";
      await pause(90); // long enough to read each line
      try { r = await fetch("/api/scan").then(x => x.json()); } catch (e) { break; }
    }
    // last step: what's in your exe that the site doesn't have
    now.textContent = "Comparing with the site…";
    try {
      const d = await fetch("/api/data").then(x => x.json());
      if (d.exe) ov.querySelector(".sub").textContent = d.exe;
      const isSA = w => w.rank === "S" || w.rank === "A";
      // "new" = not on the site (the site's own lists, before the exe fills them in)
      const siteC = SD.CHARS || [], siteW = new Set((SD.WENGS || []).map(w => String(w[0])));
      const onSite = id => siteC.some(c => c[0] === String(id));
      const newA = (d.agents || []).filter(a => a.zon && !onSite(a.id) && (d.characters || []).some(c => c.id === a.id));
      const newW = (d.wengines || []).filter(w => isSA(w) && !siteW.has(String(w.id)));
      const nf = d.new_fields || [], ne = d.new_entrances || [];
      newA.forEach(a => line("New agent", a.name, "warn"));
      newW.forEach(w => line("New W-Engine", w.exe_name || w.name, "warn"));
      nf.forEach(f => line("New .zon field", "." + f.name + " (" + f.kind + ")", "warn"));
      ne.forEach(n => line("New endgame mode", n, "warn"));
      siteHas("CHARS", "CHAR_BASE", "WENGS", "WINFO", "findName");
      line("Site data for the app", siteMissing.length ? "missing: " + siteMissing.join(", ") : "ok", siteMissing.length ? "warn" : "ok");
      const n = newA.length + newW.length + nf.length + ne.length;
      line("Compared with the site", n ? n + " new (filled in from the exe where it can)" : "everything matches", n ? "warn" : "ok");
    } catch (e) { line("Compared with the site", "couldn't", "warn"); }
    fill.style.width = "100%";
    now.textContent = "Done";
    try { localStorage.setItem("zzz_last_scan", [...list.children].map(li => li.children[0].textContent + ": " + li.children[1].textContent).join("\n")); } catch (e) {}
    await pause(n0(ov) ? 1400 : 900);
    ov.style.opacity = "0";
    await pause(350);
    ov.remove(); css.remove();
    function n0(o) { return o.querySelector("li.warn"); }
  })();

  // ---- Characters from your remielle.exe that the site doesn't have yet: added with their name,
  // base stats, Core stats and skins read from the exe (no picture, specialty or skill text - those
  // aren't in the exe). Existing characters keep the site's numbers (some were checked in game).
  try {
    if (siteHas("CHARS", "CHAR_BASE")) {
      scanDone.then(() => fetch("/api/data")).then(r => r.json()).then(d => {
        // who has Potential: your remielle.exe's Potential table decides (when it has one)
        try {
          const pots = (d.agents || []).filter(a => a.potential > 0).map(a => a.zon);
          if (pots.length && siteHas("POT_CHARS")) { SD.POT_CHARS.clear(); pots.forEach(n => SD.POT_CHARS.add(n)); }
        } catch (e) {}
        // W-Engines the site doesn't have (S and A only - B-ranks are left out on purpose): name,
        // base stat and advanced stat from the exe. No passive text (that isn't in the exe).
        try {
          if (siteHas("WENGS", "WINFO")) {
            const haveW = new Set(SD.WENGS.map(w => w[0]));
            const charName = id => { try { return (SF.findName(SD.CHARS, String(id)) || "").replace(/\s*\(.*\)$/, ""); } catch (e) { return ""; } };
            const advLabel = w => w.adv_pct && ["ATK", "HP", "DEF"].includes(w.adv_stat) ? "Percent " + w.adv_stat : w.adv_stat;
            // placeholder names on the site ("...", test names) get the exe's real name
            (d.wengines || []).forEach(w => {
              const id = String(w.id), row = SD.WENGS.find(x => x[0] === id);
              if (!row || !w.exe_name) return;
              const m = row[1].match(/^(.*?)(\s*\([^)]*Exclusive\))?$/), cur = m[1];
              if (!/^\W*$|\btest\b|^\?$/i.test(cur)) return;
              const label = w.exe_name + (m[2] || "");
              [SD.WENGS, SD.WENGS_S || [], SD.WENGS_A || []].forEach(L => L.forEach(x => { if (x[0] === id) x[1] = label; }));
              try { SD.ZON_WENG[id] = w.exe_name; } catch (e) {}
              document.querySelectorAll(`#${SE.wengSelect} option[value="${id}"]`).forEach(o => { o.textContent = o.textContent.replace(cur + (m[2] || ""), label); });
            });
            const newW = (d.wengines || []).filter(w => (w.rank === "S" || w.rank === "A") && !haveW.has(String(w.id)) && w.exe_name);
            newW.forEach(w => {
              const id = String(w.id);
              const own = w.owner ? (charName(w.owner) || (d.agents || []).filter(a => a.id === w.owner).map(a => a.name)[0] || "") : "";
              const label = own ? `${w.exe_name} (${own} Exclusive)` : w.exe_name;
              SD.WENGS.push([id, label]);
              try { (w.rank === "S" ? SD.WENGS_S : SD.WENGS_A).push([id, label]); } catch (e) {}
              try { SD.EQ.add(id); } catch (e) {}
              SD.WINFO[id] = { base: [[w.base_stat, String(w.base)], [advLabel(w), w.adv_pct ? w.adv + "%" : String(w.adv)]], lvl: 60, pname: "?", w1: [], w5: [], pass: [] };
              const sel = document.getElementById(SE.wengSelect);
              if (sel) {
                const g = [...sel.querySelectorAll("optgroup")].find(x => w.rank === "S" ? /S-rank/i.test(x.label) : /A-RANK/i.test(x.label)) || sel;
                const o = document.createElement("option"); o.value = id; o.textContent = `${id} — ${w.rank === "A" ? "★ A-rank · " : ""}${label}`;
                g.insertBefore(o, g.firstChild);
              }
            });
          }
        } catch (e) {}
        const have = new Set(SD.CHARS.map(c => c[0]));
        const add = (d.agents || []).filter(a => !have.has(String(a.id)) && a.stats);
        if (!add.length) return;
        const CK = { 11101: ["hp", 1], 11102: ["hpPct", 100], 12101: ["atk", 1], 12102: ["atkPct", 100], 12201: ["impact", 1], 20101: ["cr", 100], 21101: ["cdmg", 100], 23101: ["penr", 100], 30501: ["er", 100], 31201: ["ap", 1], 31401: ["am", 1] };
        add.forEach(a => {
          const id = String(a.id), s = a.stats;
          SD.CHARS.push([id, a.name]);
          try { SD.CHARS_S.push([id, a.name]); } catch (e) {}
          SD.ZON_CHAR[id] = a.zon;
          try { if (a.skins && a.skins.length) SD.SKINS[a.zon] = a.skins; } catch (e) {}
          SD.CHAR_BASE[id] = [["Base HP", String(s.hp)], ["Base ATK", String(s.atk)], ["Base DEF", String(s.def)], ["Base Impact", String(s.impact)],
            ["CRIT Rate", s.crit_rate + "%"], ["CRIT DMG", s.crit_dmg + "%"], ["Anomaly Mastery", String(s.anomaly_mastery)], ["Anomaly Proficiency", String(s.anomaly_proficiency)],
            ...(s.energy_regen == null ? [["Sheer Force", "0"], ["Automatic Adrenaline Accumulation", "2"]] : [["PEN Ratio", "0%"], ["Base Energy Regen", String(s.energy_regen)]])];
          // Core: level 6 totals, split into the levels that raised each stat
          const rows = a.core || [];
          if (rows.length && SD.CHAR_CORE) {
            const out = [];
            [[0, 1], [2, 3]].forEach(([si, vi], n) => {
              const st = rows[rows.length - 1][si], k = CK[st]; if (!k) return;
              let prev = 0, ups = 0; rows.forEach(r => { if (r[vi] > prev) ups++; prev = r[vi]; });
              const tot = rows[rows.length - 1][vi] / k[1]; if (!ups || !tot) return;
              out.push({ k: k[0], per: Math.round(tot / ups * 1000) / 1000, levels: ups, lv: n ? "D–F" : "A–C" });
            });
            if (out.length) SD.CHAR_CORE[id] = out;
          }
        });
        // into the S-rank list, in name order (the exe doesn't store rank; new agents so far are S-rank)
        const sel = document.getElementById(SE.charSelect);
        if (sel) {
          const g = [...sel.querySelectorAll("optgroup")].find(x => /S-rank/i.test(x.label)) || sel;
          add.forEach(a => {
            const o = document.createElement("option"); o.value = String(a.id); o.textContent = `${a.id} \u2014 ${a.name}`;
            const after = [...g.children].find(x => x.value && x.textContent.replace(/^\d+\s+\u2014\s+/, "").replace(/^\W+/, "").localeCompare(a.name, undefined, { sensitivity: "base" }) > 0);
            g.insertBefore(o, after || null);
          });
        }
        try { if (SF.renderSaves) SF.renderSaves(); } catch (e) {}
      }).catch(() => {});
    }
  } catch (e) {}

  // ---- Ctrl + mouse wheel zoom
  let acc = 0, last = 0;
  window.addEventListener("wheel", e => {
    if (!e.ctrlKey) return;
    e.preventDefault();
    acc += e.deltaY;
    const now = Date.now();
    if (Math.abs(acc) < 50 || now - last < 90) return;
    last = now;
    const d = acc < 0 ? 1 : -1;
    acc = 0;
    post("/zoom", { d }).catch(() => {});
  }, { passive: false });

  // ---- .zon editor: locked until remielle.exe is picked (its names are what files are checked
  // against). The Builder stays open; the website itself has no lock.
  const dl = SE.zonDownload && document.getElementById(SE.zonDownload);
  if (!dl || document.getElementById("zonGamePack")) return;
  post("/game/state").then(st => {
    if (st.exe) return;
    const css = document.createElement("style");
    css.textContent = "html body.zzz-locked.view-zon .zon-wide,html body.zzz-locked.view-zon .card.zonchk,html body.zzz-locked.view-zon .card.zonfile,html body.zzz-locked.view-zon .card.zonfile.zfile-row{display:none!important}" +
      "#zzzLock{display:none}body.zzz-locked.view-zon #zzzLock{display:block}";
    document.head.appendChild(css);
    const card = document.createElement("div");
    card.className = "card"; card.id = "zzzLock";
    card.innerHTML = '<h2>The .zon tabs are locked</h2><p class="sub" style="margin:6px 0 12px">Pick your <b>server exe</b> first. The app checks every .zon against the names and data in your own server exe, so the file always matches your server.</p><button type="button" class="primary" id="zzzLockPick">Pick server exe&hellip;</button> <span class="qsearch-status" id="zzzLockMsg"></span>';
    const tabs = document.querySelector("main > .tabs");
    if (tabs) tabs.insertAdjacentElement("afterend", card);
    document.body.classList.add("zzz-locked");
    document.getElementById("zzzLockPick").onclick = async () => {
      const r = await post("/game/pick-exe");
      if (r.exe) { document.body.classList.remove("zzz-locked"); location.reload(); }
      else document.getElementById("zzzLockMsg").textContent = r.message || "No server exe picked.";
    };
  }).catch(() => {});
  // just read from the game (App tools > Read into .zon editor): open the .zon editor tab
  try {
    if (sessionStorage.getItem("zzz_app_open_zon")) {
      sessionStorage.removeItem("zzz_app_open_zon");
      const t = document.getElementById(SE.zonTab); if (t) t.click();
    }
  } catch (e) {}
  const st = () => document.getElementById(SE.zonStatus);
  const say = (t, ok) => { const s = st(); if (s) { s.textContent = t; s.className = "qsearch-status" + (ok ? " ok" : " bad"); } };

  const wrap = document.createElement("span");
  wrap.style.cssText = "display:inline-flex;gap:6px;align-items:center";
  const sel = document.createElement("select");
  sel.id = "zonGamePlayer"; sel.title = "Which player's save to replace";
  sel.className = "zzz-player";
  sel.style.cssText = "width:auto;padding:6px 8px";
  const btn = document.createElement("button");
  btn.id = "zonGamePack"; btn.type = "button"; btn.textContent = "Pack into game";
  btn.title = "Checks the file the way the server does, backs up the save, then packs this file into it (the server's own pack-player).";
  wrap.append(sel, btn);

  // The buttons under the block, in three labeled rows (the website keeps its one row):
  // this character / the whole file / the game. Same buttons, moved - they keep working as before.
  const acts = dl.closest(".actions");
  const byId = id => document.getElementById(id);
  const css = document.createElement("style");
  css.textContent = ".zzz-acts{display:flex;flex-direction:column;gap:8px;margin-top:10px}" +
    ".zzz-acts .zzz-row{display:flex;gap:8px;align-items:flex-start;margin:0}" +
    ".zzz-acts .zzz-btns{display:flex;flex-wrap:wrap;gap:8px;align-items:center;flex:1;min-width:0}" +
    ".zzz-acts .zzz-lbl{flex:0 0 112px;color:var(--muted);font-size:.85rem;line-height:38px}" +
    "@media (max-width:700px){.zzz-acts .zzz-row{flex-direction:column;gap:4px}.zzz-acts .zzz-lbl{flex-basis:auto;line-height:1.4}}";
  document.head.appendChild(css);
  const row = (label, els) => {
    const r = document.createElement("div");
    r.className = "zzz-row";
    const l = document.createElement("span");
    l.className = "zzz-lbl"; l.textContent = label;
    const b = document.createElement("div");
    b.className = "zzz-btns";
    b.append(...els.filter(Boolean));
    r.append(l, b);
    return r;
  };
  const editSw = byId(SE.zonEdit) ? byId(SE.zonEdit).closest("label") : null;
  const box = document.createElement("div");
  box.className = "zzz-acts";
  box.append(
    row("This character", [editSw, byId(SE.zonEditApply), byId(SE.zonApply), byId(SE.zonCopy)]),
    row("Whole file", [dl, byId(SE.zonCopyAll), byId(SE.zonReset), byId(SE.zonClean), byId(SE.zonProxy), byId(SE.zonGuise)]),
    row("Game", [wrap]),
  );
  if (acts) acts.replaceWith(box); else dl.insertAdjacentElement("afterend", box);

  let S = null, arm = 0, busy = false;
  function render(s) {
    S = s;
    if (!s.exe) {
      sel.innerHTML = '<option value="">server exe not picked</option>'; sel.disabled = true;
      btn.disabled = true; btn.title = "Pick the server exe in App tools > Game save first.";
      return;
    }
    sel.innerHTML = s.players.length ? s.players.map(id => `<option value="${id}"${id === s.player ? " selected" : ""}>Player ${id}</option>`).join("") : '<option value="">no saves found</option>';
    sel.disabled = !s.players.length;
    btn.disabled = !s.players.length;
  }
  post("/game/state").then(render).catch(() => { btn.disabled = true; });
  sel.onchange = () => post("/game/player", { id: +sel.value }).then(render);

  const reset = () => { arm = 0; btn.textContent = "Pack into game"; btn.classList.remove("primary"); };
  btn.onclick = async () => {
    if (busy || !S) return;
    let file = null, crlf = false, fname = "player.zon";
    try { file = SL.ZON_FILE; crlf = SL.ZON_CRLF; fname = SL.ZON_FNAME || fname; } catch (e) {}
    if (!file) { say("No .zon file is loaded in the editor.", false); return; }
    // typed into the block but not applied: that text isn't in the file yet
    const ed = document.getElementById(SE.zonEdit);
    if (ed && ed.checked) { say("You're editing the .zon block: click \"Apply edits to file\" first (and turn Edit block off), or what you typed won't be packed.", false); return; }
    if (!arm) {
      // the current build isn't equipped yet: it won't be in the pack
      let warn = "";
      try { const r = SF.zonBuild(); if (r && r.patched && r.patched !== file) warn = `${r.name}'s current build isn't equipped yet, so it won't be packed - click Equip first. `; } catch (e) {}
      if (S.server || S.server_admin) warn += "The server is running: if you're logged in to the game, log out first - logging out after packing writes your old save back over it. ";
      if (warn) say(warn + "Click Pack into game again to pack" + (warn.includes("Equip") ? " without it." : "."), false);
      arm = 1; btn.textContent = `Click again: replace player ${S.player}'s save`; btn.classList.add("primary");
      setTimeout(() => { if (arm) reset(); }, warn ? 8000 : 4000);
      return;
    }
    reset(); busy = true; btn.disabled = true; btn.textContent = "Packing…";
    try {
      const r = await post("/game/pack-text", { text: crlf ? file.replace(/\n/g, "\r\n") : file, name: fname });
      render(r);
      say(r.message || (r.ok ? "Packed." : "Not packed."), r.ok);
      try { if (r.ok && SF.zonLog) SF.zonLog("Packed into game", "", [`${fname} → player ${r.player}'s save`, r.message || ""]); } catch (e) {}
    } catch (e) {
      say("Couldn't reach the app: " + e, false);
    }
    busy = false; btn.disabled = false; btn.textContent = "Pack into game";
  };
})();
