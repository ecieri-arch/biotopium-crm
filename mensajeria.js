/* ================================================================
   MENSAJERÍA INTERNA + AVISOS  ·  componente compartido (Rough 4x4 y Biotopium)
   Un solo archivo para las dos apps. Cada app lo arranca con un «adaptador»:
     Mensajeria.iniciar({ app, rpc(op,args) → Promise, abrir(ref)?, demo? })
   · rpc('estado') → { yo, usuarios, canales, avisos, avisos_no_leidos }
   · rpc('mensajes',{canal,desde}) → [ {id,autor_id,autor_nombre,autor_app,texto,created_at} ]
   · rpc('enviar',{canal,texto}) · rpc('directo',{otro}) → id del canal · rpc('avisos_leer',{ids|null})
   Dibuja dos botones flotantes (campanita y mensajes) y un panel lateral. No toca la navegación de la app.
   Nada de esto sale al cliente: es comunicación interna del equipo.
   ================================================================ */
(function(){
  'use strict';
  if (window.Mensajeria) return;
  const S = { cfg:null, est:null, abierto:false, tab:'chat', canal:null, msgs:[], ultimo:0, tEst:null, tMsg:null, nuevo:false, enviando:false, error:'' };
  const COLORES = ['#C9A15B','#5b8fc9','#5fb878','#d9775a','#a78bda','#4fb7b0','#d98fb3','#9aa7b8'];
  const esc = s => String(s==null?'':s).replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
  const color = n => { let h=0; for (const c of String(n||'')) h=(h*31+c.charCodeAt(0))>>>0; return COLORES[h%COLORES.length]; };
  const cuando = at => { const d=new Date(at); if (isNaN(d)) return ''; const hoy=new Date(); const mismo=d.toDateString()===hoy.toDateString();
    const hm=d.toLocaleTimeString('es-AR',{hour:'2-digit',minute:'2-digit'}); return mismo?hm:d.toLocaleDateString('es-AR',{day:'2-digit',month:'2-digit'})+' '+hm; };
  const APP = { rough:'Rough', biotopium:'Biotopium', sistema:'' };
  const $ = id => document.getElementById(id);

  const CSS = `
  #miFab{position:fixed;right:16px;bottom:22px;z-index:240;display:flex;flex-direction:column;gap:10px}
  #miFab button{position:relative;width:50px;height:50px;border-radius:50%;border:1px solid var(--mi-linea);background:var(--mi-sup);color:var(--mi-txt);cursor:pointer;box-shadow:0 8px 24px rgba(0,0,0,.35);display:flex;align-items:center;justify-content:center;padding:0}
  #miFab button:hover{border-color:var(--mi-acento);color:var(--mi-acento)}
  #miFab svg{width:23px;height:23px}
  #miFab .n{position:absolute;top:-4px;right:-4px;min-width:20px;height:20px;border-radius:10px;background:#e5484d;color:#fff;font:700 11.5px/20px system-ui,sans-serif;text-align:center;padding:0 5px}
  #miPanel{position:fixed;top:0;right:0;bottom:0;width:min(430px,100vw);z-index:250;background:var(--mi-fondo);color:var(--mi-txt);border-left:1px solid var(--mi-linea);box-shadow:-18px 0 50px rgba(0,0,0,.4);display:none;flex-direction:column;font:14px/1.45 'DM Sans','Segoe UI',system-ui,sans-serif}
  #miPanel.on{display:flex}
  #miPanel *{box-sizing:border-box}
  .mi-top{display:flex;align-items:center;gap:6px;padding:12px 12px 0}
  .mi-tabs{display:flex;gap:4px;flex:1}
  .mi-tabs button{flex:1;border:0;border-bottom:3px solid transparent;background:none;color:var(--mi-dim);font:700 14px/1 inherit;font-family:inherit;padding:11px 6px;cursor:pointer}
  .mi-tabs button.on{color:var(--mi-acento);border-bottom-color:var(--mi-acento)}
  .mi-tabs .c{display:inline-block;min-width:19px;margin-left:6px;border-radius:10px;background:#e5484d;color:#fff;font-size:11px;line-height:19px;padding:0 5px}
  .mi-x{width:40px;height:40px;border-radius:10px;border:1px solid var(--mi-linea);background:none;color:var(--mi-txt);font-size:17px;cursor:pointer}
  .mi-cuerpo{flex:1;min-height:0;overflow-y:auto;padding:12px}
  .mi-vacio{color:var(--mi-dim);padding:26px 10px;text-align:center;font-size:13.5px}
  .mi-sec{font-size:10.5px;font-weight:800;letter-spacing:.14em;text-transform:uppercase;color:var(--mi-dim);margin:14px 4px 6px}
  .mi-sec:first-child{margin-top:2px}
  .mi-item{display:flex;gap:11px;align-items:center;width:100%;text-align:left;border:0;background:none;color:inherit;font-family:inherit;font-size:14px;padding:9px 8px;border-radius:10px;cursor:pointer}
  .mi-item:hover{background:var(--mi-sup)}
  .mi-av{flex:none;width:36px;height:36px;border-radius:50%;display:flex;align-items:center;justify-content:center;font-weight:800;font-size:14px;color:#14110a}
  .mi-item .m{flex:1;min-width:0;display:block;overflow:hidden}
  .mi-item .nm{font-weight:700;display:flex;gap:6px;align-items:baseline}
  .mi-item .nm small{font-weight:500;color:var(--mi-dim);font-size:11px}
  .mi-item .pv{display:block;color:var(--mi-dim);font-size:12.5px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
  .mi-item .b{flex:none;min-width:21px;height:21px;border-radius:11px;background:var(--mi-acento);color:#14110a;font-weight:800;font-size:11.5px;line-height:21px;text-align:center;padding:0 6px}
  .mi-btn{border:1px solid var(--mi-linea);background:var(--mi-sup);color:var(--mi-txt);border-radius:9px;padding:8px 13px;font:600 13px/1 inherit;font-family:inherit;cursor:pointer}
  .mi-btn.p{background:var(--mi-acento);border-color:var(--mi-acento);color:#14110a}
  .mi-cab{display:flex;align-items:center;gap:8px;padding:10px 12px;border-bottom:1px solid var(--mi-linea)}
  .mi-cab b{flex:1;min-width:0;font-size:15.5px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
  .mi-cab small{color:var(--mi-dim);font-weight:500}
  .mi-hilo{list-style:none;margin:0;padding:0;display:flex;flex-direction:column;gap:11px}
  .mi-hilo li{position:relative;padding-left:16px}
  .mi-hilo li::before{content:'';position:absolute;left:2px;top:8px;width:7px;height:7px;border-radius:50%;background:var(--c,var(--mi-acento))}
  .mi-hilo .h{display:flex;gap:8px;align-items:baseline;flex-wrap:wrap}
  .mi-hilo .h span{font:500 10.5px/1 'JetBrains Mono',Consolas,monospace;color:var(--mi-dim)}
  .mi-hilo .t{white-space:pre-wrap;overflow-wrap:anywhere}
  .mi-hilo li.yo .t{color:var(--mi-txt)}
  .mi-hilo li.mi-dia{align-self:center;font-size:11px;color:var(--mi-dim);padding:2px 0}
  .mi-hilo li.mi-dia::before{display:none}
  .mi-pie{display:flex;gap:8px;align-items:flex-end;padding:10px 12px;border-top:1px solid var(--mi-linea)}
  .mi-pie textarea{flex:1;min-width:0;resize:none;border:1px solid var(--mi-linea);background:var(--mi-sup);color:var(--mi-txt);border-radius:10px;padding:10px 12px;font:14px/1.4 inherit;font-family:inherit;max-height:130px}
  .mi-pie .nota{flex:1;color:var(--mi-dim);font-size:12.5px;padding:6px 2px}
  .mi-aviso{display:block;width:100%;text-align:left;border:1px solid var(--mi-linea);border-left:4px solid var(--c,var(--mi-acento));background:var(--mi-sup);color:inherit;font-family:inherit;border-radius:10px;padding:10px 12px;margin-bottom:8px;cursor:pointer}
  .mi-aviso.leido{opacity:.6;border-left-color:var(--mi-linea)}
  .mi-aviso b{display:block;font-size:14px}
  .mi-aviso span{display:block;color:var(--mi-dim);font-size:12.5px;margin-top:2px;overflow-wrap:anywhere}
  .mi-aviso em{display:block;font-style:normal;font:500 10.5px/1 'JetBrains Mono',Consolas,monospace;color:var(--mi-dim);margin-top:6px}
  .mi-err{color:#e5484d;font-size:12.5px;padding:0 12px 8px}
  @media (max-width:760px){#miFab{bottom:76px;right:12px}#miFab button{width:46px;height:46px}}
  @media print{#miFab,#miPanel{display:none!important}}`;

  const ICO = {
    campana:'<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M6 8a6 6 0 0 1 12 0c0 7 3 8 3 8H3s3-1 3-8"/><path d="M10.3 20a1.9 1.9 0 0 0 3.4 0"/></svg>',
    chat:'<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M21 12a8 8 0 0 1-11.6 7.1L4 20l1-4.6A8 8 0 1 1 21 12z"/></svg>'
  };
  const TIPO_COLOR = { entrega:'#C9A15B', entrega_vencida:'#e5484d', demora:'#e0a63c', espera:'#a78bda', listo:'#5fb878', repuesto:'#5b8fc9', cobro:'#e5484d', cotizacion:'#4fb7b0', resumen:'#C9A15B' };

  /* Colores: se toman de las variables de la app que lo aloja (Rough: --bg/--surface/--txt/--gold · Biotopium: --fondo/--card/--tinta/--agua).
     Biotopium las define en <body> (tema oscuro = body.oscuro), por eso se leen del body. */
  function tema(){
    const cs=getComputedStyle(document.body), v=(...ns)=>{ for(const n of ns){ const x=cs.getPropertyValue(n).trim(); if(x) return x; } return ''; };
    const st=document.documentElement.style;
    st.setProperty('--mi-fondo',v('--bg','--fondo')||'#191d23');
    st.setProperty('--mi-sup',v('--surface','--card','--superficie')||'#232831');
    st.setProperty('--mi-linea',v('--line','--linea')||'rgba(128,128,128,.35)');
    st.setProperty('--mi-txt',v('--txt','--tinta')||'#f2efe9');
    st.setProperty('--mi-dim',v('--txt-dim','--gris')||'#9aa0a8');
    st.setProperty('--mi-acento',v('--gold','--agua')||'#C9A15B');
  }

  function montar(){
    if ($('miFab')) return;
    const st=document.createElement('style'); st.id='miCss'; st.textContent=CSS; document.head.appendChild(st);
    const f=document.createElement('div'); f.id='miFab';
    f.innerHTML=`<button type="button" id="miBtnAv" title="Avisos" aria-label="Avisos">${ICO.campana}<span class="n" id="miNAv" hidden></span></button>
      <button type="button" id="miBtnCh" title="Mensajes del equipo" aria-label="Mensajes del equipo">${ICO.chat}<span class="n" id="miNCh" hidden></span></button>`;
    document.body.appendChild(f);
    const p=document.createElement('aside'); p.id='miPanel'; p.setAttribute('aria-label','Mensajes y avisos');
    document.body.appendChild(p);
    $('miBtnAv').onclick=()=>abrir('avisos');
    $('miBtnCh').onclick=()=>abrir('chat');
    document.addEventListener('keydown',e=>{ if(e.key==='Escape'&&S.abierto&&!document.querySelector('.overlay.open')) cerrar(); });
  }

  const sinLeerChat = () => (S.est?.canales||[]).reduce((t,c)=>t+Number(c.no_leidos||0),0);
  function badges(){
    const a=Number(S.est?.avisos_no_leidos||0), c=sinLeerChat();
    const pa=$('miNAv'), pc=$('miNCh'); if(!pa||!pc) return;
    pa.hidden=!a; pa.textContent=a>99?'99+':a; pc.hidden=!c; pc.textContent=c>99?'99+':c;
    $('miBtnAv').style.display=S.cfg.sinAvisos?'none':'';
  }

  async function refrescar(){
    try{ S.est=await S.cfg.rpc('estado',{}); S.error=''; }catch(e){ S.error=String(e.message||e); }
    badges(); if(S.abierto&&!(S.tab==='chat'&&S.canal)) pintar();
  }

  function abrir(tab){
    tema(); S.abierto=true; S.tab=tab; if(tab==='avisos'){ S.canal=null; }
    $('miPanel').classList.add('on'); pintar(); refrescar();
    if(tab==='avisos') setTimeout(()=>marcarAvisos(),1500);
  }
  function cerrar(){ S.abierto=false; S.canal=null; clearInterval(S.tMsg); $('miPanel').classList.remove('on'); }

  async function marcarAvisos(){
    if(!S.abierto||S.tab!=='avisos'||!Number(S.est?.avisos_no_leidos||0)) return;
    try{ await S.cfg.rpc('avisos_leer',{ids:null}); if(S.est){ S.est.avisos_no_leidos=0; } badges(); }catch(e){}
  }

  function cab(){
    const a=Number(S.est?.avisos_no_leidos||0), c=sinLeerChat();
    return `<div class="mi-top"><div class="mi-tabs" role="tablist">
      <button type="button" role="tab" class="${S.tab==='chat'?'on':''}" onclick="Mensajeria._tab('chat')">Mensajes${c?`<span class="c">${c}</span>`:''}</button>
      ${S.cfg.sinAvisos?'':`<button type="button" role="tab" class="${S.tab==='avisos'?'on':''}" onclick="Mensajeria._tab('avisos')">Avisos${a?`<span class="c">${a}</span>`:''}</button>`}
      </div><button type="button" class="mi-x" onclick="Mensajeria.cerrar()" aria-label="Cerrar">✕</button></div>`;
  }

  function pintar(){
    const p=$('miPanel'); if(!p||!S.abierto) return;
    if(S.tab==='chat'&&S.canal) return pintarCanal();
    let cuerpo='';
    if(!S.est) cuerpo=`<div class="mi-vacio">${S.error?esc(S.error):'Cargando…'}</div>`;
    else if(S.tab==='avisos'){
      const av=S.est.avisos||[];
      cuerpo=av.length?av.map(a=>`<button type="button" class="mi-aviso ${a.leido_at?'leido':''}" style="--c:${TIPO_COLOR[a.tipo]||'var(--mi-acento)'}" onclick="Mensajeria._aviso(${Number(a.id)})">
          <b>${esc(a.titulo)}</b>${a.texto?`<span>${esc(a.texto)}</span>`:''}<em>${esc(cuando(a.created_at))}</em></button>`).join('')
        :'<div class="mi-vacio">No tenés avisos. Cuando un proyecto se demore, llegue un repuesto o se acerque una entrega, aparece acá.</div>';
    } else if(S.nuevo){
      const us=S.est.usuarios||[];
      cuerpo=`<div class="mi-sec">Elegí a quién escribirle</div>`+(us.length?us.map(u=>`<button type="button" class="mi-item" onclick="Mensajeria._directo('${esc(u.id)}')">
          <span class="mi-av" style="background:${color(u.nombre)}">${esc((u.nombre||'?')[0].toUpperCase())}</span>
          <span class="m"><span class="nm">${esc(u.nombre)} <small>${esc(APP[u.app]||'')}</small></span></span></button>`).join(''):'<div class="mi-vacio">Todavía no hay otros usuarios.</div>')
        +`<div style="padding:10px 4px"><button type="button" class="mi-btn" onclick="Mensajeria._nuevo(false)">← Volver</button></div>`;
    } else {
      const cs=S.est.canales||[], fila=c=>{ const asis=c.tipo==='asistente', nom=c.nombre||'—';
        return `<button type="button" class="mi-item" onclick="Mensajeria._canal('${esc(c.id)}')">
          <span class="mi-av" style="background:${asis?'var(--mi-acento)':c.tipo==='canal'?'var(--mi-linea)':color(nom)};${c.tipo==='canal'?'color:var(--mi-txt)':''}">${asis?'★':c.tipo==='canal'?'#':esc(nom[0].toUpperCase())}</span>
          <span class="m"><span class="nm">${esc(nom)}${c.otro_app?` <small>${esc(APP[c.otro_app]||'')}</small>`:''}</span>
            <span class="pv">${c.ultimo?esc((c.tipo==='directo'||asis?'':c.ultimo.autor.split(' ')[0]+': ')+c.ultimo.texto):(asis?'Tu resumen de cada mañana':'Sin mensajes todavía')}</span></span>
          ${Number(c.no_leidos)?`<span class="b">${c.no_leidos}</span>`:''}</button>`; };
      const can=cs.filter(c=>c.tipo!=='directo'), dir=cs.filter(c=>c.tipo==='directo');
      cuerpo=`<div class="mi-sec">Canales</div>${can.map(fila).join('')}
        <div class="mi-sec">Mensajes directos</div>${dir.map(fila).join('')||'<div class="mi-vacio" style="padding:10px">Todavía no escribiste a nadie.</div>'}
        <div style="padding:10px 4px"><button type="button" class="mi-btn p" onclick="Mensajeria._nuevo(true)">＋ Nuevo mensaje</button></div>`;
    }
    p.innerHTML=cab()+`<div class="mi-cuerpo">${cuerpo}</div>`;
  }

  function hiloHtml(){
    if(!S.msgs.length) return '<div class="mi-vacio">Todavía no hay mensajes. Escribí el primero.</div>';
    let dia='', h='';
    for(const m of S.msgs){
      const d=new Date(m.created_at).toLocaleDateString('es-AR',{weekday:'long',day:'numeric',month:'long'});
      if(d!==dia){ dia=d; h+=`<li class="mi-dia">${esc(d)}</li>`; }
      const yo=m.autor_id===S.est?.yo?.id, col=m.autor_app==='sistema'?'var(--mi-acento)':color(m.autor_nombre);
      h+=`<li class="${yo?'yo':''}" style="--c:${col}"><div class="h"><b style="color:${col}">${esc(m.autor_nombre)}</b>${m.autor_app&&m.autor_app!=='sistema'&&m.autor_app!==S.est?.yo?.app?`<span>${esc(APP[m.autor_app]||'')}</span>`:''}<span>${esc(new Date(m.created_at).toLocaleTimeString('es-AR',{hour:'2-digit',minute:'2-digit'}))}</span></div><div class="t">${esc(m.texto)}</div></li>`;
    }
    return '<ul class="mi-hilo">'+h+'</ul>';
  }
  function pintarCanal(){
    const p=$('miPanel'), c=(S.est?.canales||[]).find(x=>x.id===S.canal)||{nombre:'Conversación'};
    const borr=$('miTxt')?.value||'', foco=document.activeElement?.id==='miTxt';
    const asis=c.tipo==='asistente';
    p.innerHTML=`<div class="mi-cab"><button type="button" class="mi-x" onclick="Mensajeria._canal(null)" aria-label="Volver">←</button>
        <b>${esc(asis?'Asistente':(c.tipo==='canal'?'# ':'')+(c.nombre||''))}${c.otro_app?` <small>· ${esc(APP[c.otro_app]||'')}</small>`:''}</b>
        <button type="button" class="mi-x" onclick="Mensajeria.cerrar()" aria-label="Cerrar">✕</button></div>
      <div class="mi-cuerpo" id="miScroll">${hiloHtml()}</div>
      ${S.error?`<div class="mi-err">${esc(S.error)}</div>`:''}
      <div class="mi-pie">${asis?'<div class="nota">El asistente te escribe cada mañana con lo que conviene mirar. Este canal es solo de lectura.</div>'
        :`<textarea id="miTxt" rows="2" maxlength="4000" placeholder="Escribí un mensaje…  (Enter envía · Shift+Enter baja de línea)" onkeydown="Mensajeria._tecla(event)">${esc(borr)}</textarea><button type="button" class="mi-btn p" onclick="Mensajeria._enviar()">Enviar</button>`}</div>`;
    const sc=$('miScroll'); if(sc) sc.scrollTop=sc.scrollHeight;
    if(foco||!asis) setTimeout(()=>$('miTxt')?.focus(),20);
  }

  async function traer(inicial){
    if(!S.canal) return;
    const canal=S.canal;
    try{
      const nuevos=await S.cfg.rpc('mensajes',{canal,desde:inicial?0:S.ultimo});
      if(canal!==S.canal) return;
      if(inicial) S.msgs=nuevos||[]; else if(nuevos&&nuevos.length) S.msgs=S.msgs.concat(nuevos.filter(n=>!S.msgs.some(m=>m.id===n.id)));
      if(S.msgs.length) S.ultimo=Number(S.msgs[S.msgs.length-1].id);
      S.error='';
      const c=(S.est?.canales||[]).find(x=>x.id===canal); if(c) c.no_leidos=0; badges();
      if(inicial||(nuevos&&nuevos.length)){ const sc=$('miScroll'), abajo=!sc||sc.scrollHeight-sc.scrollTop-sc.clientHeight<90;
        if(sc&&!inicial){ sc.innerHTML=hiloHtml(); if(abajo) sc.scrollTop=sc.scrollHeight; } else pintarCanal(); }
    }catch(e){ S.error=String(e.message||e); if(inicial) pintarCanal(); }
  }

  const API = {
    iniciar(cfg){
      if(S.cfg) return; S.cfg=cfg; montar(); tema(); refrescar();
      S.tEst=setInterval(()=>{ if(!document.hidden) refrescar(); }, cfg.cadaMs||45000);
      document.addEventListener('visibilitychange',()=>{ if(!document.hidden) refrescar(); });
    },
    detener(){ clearInterval(S.tEst); clearInterval(S.tMsg); $('miFab')?.remove(); $('miPanel')?.remove(); $('miCss')?.remove(); S.cfg=null; S.est=null; S.abierto=false; S.canal=null; },
    abrir, cerrar, refrescar,
    _tab(t){ S.tab=t; S.canal=null; S.nuevo=false; clearInterval(S.tMsg); pintar(); if(t==='avisos') setTimeout(marcarAvisos,1500); },
    _nuevo(v){ S.nuevo=!!v; pintar(); },
    _canal(id){
      clearInterval(S.tMsg); S.canal=id; S.msgs=[]; S.ultimo=0; S.nuevo=false; S.error='';
      if(!id){ pintar(); refrescar(); return; }
      S.tab='chat'; pintarCanal(); traer(true);
      S.tMsg=setInterval(()=>{ if(!document.hidden&&S.abierto&&S.canal) traer(false); }, S.cfg.chatMs||7000);
    },
    async _directo(otro){
      try{ const id=await S.cfg.rpc('directo',{otro}); await refrescar(); API._canal(id); }catch(e){ S.error=String(e.message||e); pintar(); }
    },
    _tecla(e){ if(e.key==='Enter'&&!e.shiftKey){ e.preventDefault(); API._enviar(); } },
    async _enviar(){
      const el=$('miTxt'); if(!el||S.enviando) return; const texto=(el.value||'').trim(); if(!texto) return;
      S.enviando=true; el.value='';
      try{ await S.cfg.rpc('enviar',{canal:S.canal,texto}); await traer(false); }
      catch(e){ S.error=String(e.message||e); pintarCanal(); if($('miTxt')) $('miTxt').value=texto; }
      finally{ S.enviando=false; }
    },
    async _aviso(id){
      const a=(S.est?.avisos||[]).find(x=>Number(x.id)===Number(id)); if(!a) return;
      if(!a.leido_at){ a.leido_at=new Date().toISOString(); S.est.avisos_no_leidos=Math.max(0,Number(S.est.avisos_no_leidos||0)-1); badges(); try{ await S.cfg.rpc('avisos_leer',{ids:[a.id]}); }catch(e){} }
      if(a.ref&&a.ref.canal_id){ API._canal(a.ref.canal_id); return; }
      if(a.ref&&S.cfg.abrir){ cerrar(); try{ S.cfg.abrir(a.ref); }catch(e){} } else pintar();
    }
  };
  window.Mensajeria=API;
})();
