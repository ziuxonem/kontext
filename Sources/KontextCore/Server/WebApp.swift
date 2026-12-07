import Foundation

/// The browser UI served to other devices. Phone-first (iPhone/iPad Safari), one column;
/// on wide screens results and viewer sit side by side. No external resources.
enum WebApp {
    static let style = #"""
    :root{--bg:#fff;--fg:#1d1d1f;--mut:#6e6e73;--line:#e5e5ea;--card:#f5f5f7;--acc:#4b4fd6;--mark:#ffd84d}
    @media (prefers-color-scheme:dark){:root{--bg:#1c1c1e;--fg:#f2f2f7;--mut:#98989f;--line:#38383a;--card:#2c2c2e;--acc:#8e91ff;--mark:#b38f00}}
    *{box-sizing:border-box}html,body{margin:0;height:100%}
    body{background:var(--bg);color:var(--fg);font:15px/1.4 -apple-system,BlinkMacSystemFont,system-ui,sans-serif;-webkit-text-size-adjust:100%}
    button,select,input{font:inherit;color:inherit}
    mark{background:var(--mark);color:inherit;border-radius:2px;padding:0 1px}
    """#

    static func login(error: String?) -> String {
        let message = error.map { "<p class=err>\($0)</p>" } ?? ""
        return #"""
        <!doctype html><html lang=en><head><meta charset=utf-8>
        <meta name=viewport content="width=device-width,initial-scale=1,viewport-fit=cover">
        <meta name=apple-mobile-web-app-capable content=yes><title>Kontext</title>
        <style>\#(style)
        main{max-width:340px;margin:18vh auto 0;padding:0 20px;text-align:center}
        h1{font-size:22px;margin:0 0 6px}p{color:var(--mut);margin:0 0 18px}
        input{width:100%;padding:12px;border:1px solid var(--line);border-radius:10px;background:var(--card);
          text-align:center;letter-spacing:.2em;text-transform:uppercase;font-size:20px}
        button{margin-top:12px;width:100%;padding:12px;border:0;border-radius:10px;background:var(--acc);color:#fff;font-weight:600}
        .err{color:#e5484d}
        </style></head><body><main>
        <h1>Kontext</h1><p>Enter the access code shown in Kontext on your Mac.</p>\#(message)
        <form action=/login method=get><input name=key autocomplete=off autocapitalize=characters
          autocorrect=off spellcheck=false autofocus required><button>Open</button></form>
        </main></body></html>
        """#
    }

    static let app = #"""
    <!doctype html><html lang=en><head><meta charset=utf-8>
    <meta name=viewport content="width=device-width,initial-scale=1,viewport-fit=cover">
    <meta name=apple-mobile-web-app-capable content=yes>
    <meta name=apple-mobile-web-app-title content=Kontext>
    <meta name=theme-color content="#4b4fd6">
    <link rel=manifest href=/manifest.webmanifest>
    <title>Kontext</title>
    <style>\#(style)
    header{position:sticky;top:0;z-index:2;background:var(--bg);border-bottom:1px solid var(--line);
      padding:calc(env(safe-area-inset-top) + 8px) 12px 8px;display:flex;gap:8px;align-items:center}
    #lib{max-width:38%;border:0;background:var(--card);border-radius:8px;padding:8px 6px;font-weight:600}
    #q{flex:1;min-width:0;border:0;background:var(--card);border-radius:8px;padding:8px 10px;font-size:16px}
    #status{color:var(--mut);font-size:12px;padding:6px 14px}
    #results .hit{padding:10px 14px;border-bottom:1px solid var(--line);cursor:pointer}
    #results .hit:active,#results .hit.sel{background:var(--card)}
    .t{font-weight:600;display:flex;gap:6px;align-items:baseline}.t span{overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
    .t small{color:var(--mut);font-weight:400;white-space:nowrap;margin-left:auto}
    .s{color:var(--mut);font-size:14px;margin-top:2px;display:-webkit-box;-webkit-line-clamp:3;-webkit-box-orient:vertical;overflow:hidden}
    .s mark{color:var(--fg)}
    #viewer{position:fixed;inset:0;z-index:5;background:var(--bg);display:none;flex-direction:column}
    #viewer.open{display:flex}
    .bar{display:flex;gap:4px;align-items:center;padding:calc(env(safe-area-inset-top) + 6px) 8px 6px;border-bottom:1px solid var(--line)}
    .bar button,.bar a{border:0;background:none;color:var(--acc);padding:8px 10px;font-size:16px;text-decoration:none;border-radius:8px;cursor:pointer}
    .bar button:disabled{color:var(--mut)}
    #title{flex:1;min-width:0;font-weight:600;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;font-size:14px}
    #pagebox{flex:1;overflow:auto;-webkit-overflow-scrolling:touch;background:var(--card);text-align:center}
    #page{width:100%;max-width:1100px;display:block;margin:0 auto;background:#fff}
    #text{white-space:pre-wrap;word-wrap:break-word;text-align:left;margin:0;padding:16px;font:14px/1.5 ui-monospace,Menlo,monospace;background:var(--bg)}
    .nav{display:flex;align-items:center;justify-content:center;gap:4px;padding:6px 8px calc(env(safe-area-inset-bottom) + 6px);border-top:1px solid var(--line)}
    .nav button{border:0;background:var(--card);color:var(--fg);border-radius:8px;min-width:44px;padding:8px 10px;font-size:16px;cursor:pointer}
    .nav button:disabled{opacity:.35}
    #pg{color:var(--mut);font-size:13px;min-width:84px;text-align:center}
    .empty{color:var(--mut);text-align:center;padding:40px 20px}
    @media (min-width:900px){
      body{display:grid;grid-template-columns:380px 1fr;grid-template-rows:auto 1fr;height:100vh}
      header{grid-column:1}#list{grid-column:1;overflow:auto;border-right:1px solid var(--line)}
      #viewer{position:static;display:flex;grid-column:2;grid-row:1/3}
      #back{display:none}
    }
    </style></head><body>
    <header><select id=lib aria-label=Library></select>
      <input id=q type=search placeholder=Search enterkeyhint=search autocomplete=off autocorrect=off autocapitalize=off></header>
    <div id=list><div id=status></div><div id=results></div></div>
    <section id=viewer>
      <div class=bar><button id=back aria-label=Back>‹ Back</button><span id=title></span>
        <a id=open target=_blank rel=noopener>Open</a><a id=dl>Save</a></div>
      <div id=pagebox><div class=empty id=hint>Search, then tap a result.</div><img id=page alt="" hidden><pre id=text hidden></pre></div>
      <div class=nav><button id=pm title="Previous match">⇡</button><button id=pp title="Previous page">‹</button>
        <span id=pg></span><button id=np title="Next page">›</button><button id=nm title="Next match">⇣</button></div>
    </section>
    <script>
    const $=s=>document.querySelector(s), E=encodeURIComponent;
    let lib='', cur=null, seq=0;
    const store={get(k){try{return localStorage.getItem(k)}catch(e){return null}},set(k,v){try{localStorage.setItem(k,v)}catch(e){}}};
    const esc=s=>s.replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
    const snip=s=>esc(s).replace(/\u0002/g,'<mark>').replace(/\u0003/g,'</mark>').replace(/\n/g,' ');
    async function api(p){const r=await fetch(p,{credentials:'same-origin'});if(r.status==401){location.href='/';throw new Error('auth')}
      const j=await r.json();if(!r.ok)throw new Error(j.error||r.status);return j}
    const wide=()=>matchMedia('(min-width:900px)').matches;

    async function init(){
      const libs=await api('/api/libraries');
      if(!libs.length){$('#status').textContent='No libraries are shared.';return}
      $('#lib').innerHTML=libs.map(l=>`<option value="${esc(l.id)}">${esc(l.name)}</option>`).join('');
      const saved=store.get('lib');lib=libs.some(l=>l.id==saved)?saved:libs[0].id;$('#lib').value=lib;
      const l=libs.find(x=>x.id==lib);$('#status').textContent=`${l.documents} documents · ${l.pages} pages`;
      const q=new URLSearchParams(location.hash.slice(1)).get('q');if(q){$('#q').value=q;search()}
    }
    $('#lib').onchange=e=>{lib=e.target.value;store.set('lib',lib);closeDoc();search()};
    let timer;$('#q').oninput=()=>{clearTimeout(timer);timer=setTimeout(search,200)};
    $('#q').onkeydown=e=>{if(e.key=='Enter'){clearTimeout(timer);search();$('#q').blur()}};

    async function search(){
      const q=$('#q').value.trim(),n=++seq;history.replaceState(null,'',q?'#q='+E(q):'#');
      if(!q){$('#results').innerHTML='';$('#status').textContent='';return}
      try{const r=await api(`/api/search?lib=${E(lib)}&q=${E(q)}`);if(n!=seq)return;
        $('#status').textContent=`${r.hits.length}${r.hits.length>=100?'+':''} results · ${r.ms.toFixed(1)} ms`;
        $('#results').innerHTML=r.hits.length?r.hits.map(h=>`<div class=hit data-doc="${h.doc}" data-page="${h.page}">
          <div class=t><span>${esc(h.title)}</span><small>${h.kind=='email'?esc((h.page?'📎 ':'')+(h.subtitle||'')):h.kind=='text'?esc(h.folder):'p. '+(h.page+1)+'/'+h.pageCount}</small></div>
          <div class=s>${snip(h.snippet)}</div></div>`).join(''):'<div class=empty>No matches</div>';
      }catch(e){if(n==seq)$('#status').textContent='Error: '+e.message}
    }
    $('#results').onclick=e=>{const h=e.target.closest('.hit');if(!h)return;
      document.querySelectorAll('.hit.sel').forEach(x=>x.classList.remove('sel'));h.classList.add('sel');
      openDoc(+h.dataset.doc,+h.dataset.page)};

    async function openDoc(doc,page){
      const q=$('#q').value.trim();
      const d=await api(`/api/doc?lib=${E(lib)}&doc=${doc}&q=${E(q)}`);
      cur={...d,page,q};$('#title').textContent=d.file;
      $('#open').href=`/api/file?lib=${E(lib)}&doc=${doc}`;$('#dl').href=`/api/file?lib=${E(lib)}&doc=${doc}&download=1`;
      $('#viewer').classList.add('open');$('#hint').hidden=true;
      if(!wide())history.pushState({v:1},'',location.hash||'#');
      if(d.kind=='text'||d.kind=='email'){$('#page').hidden=true;$('#text').hidden=false;showText(page)}
      else{$('#text').hidden=true;$('#page').hidden=false;show(page)}
    }
    const isText=()=>cur&&(cur.kind=='text'||cur.kind=='email');
    async function showText(p){cur.page=Math.max(0,Math.min(cur.pageCount-1,p));
        const t=await api(`/api/text?lib=${E(lib)}&doc=${cur.doc}&page=${cur.page}&q=${E(cur.q)}`);let out='',i=0;
        for(const [a,b] of t.ranges.sort((x,y)=>x[0]-y[0])){if(a<i)continue;out+=esc(t.text.slice(i,a))+'<mark>'+esc(t.text.slice(a,a+b))+'</mark>';i=a+b}
        $('#text').innerHTML=out+esc(t.text.slice(i))+(t.truncated?'\n\n…':'');
        $('#pagebox').scrollTop=0;const m=$('#text mark');if(m)m.scrollIntoView({block:'center'});updateNav();
    }
    function show(p){if(!cur)return;if(isText())return showText(p);cur.page=Math.max(0,Math.min(cur.pageCount-1,p));
      const w=Math.min(2400,Math.round($('#pagebox').clientWidth*(devicePixelRatio||1)));
      $('#page').src=`/api/page?lib=${E(lib)}&doc=${cur.doc}&page=${cur.page}&q=${E(cur.q)}&w=${w}`;
      $('#pagebox').scrollTop=0;updateNav()}
    function updateNav(){const t=cur&&cur.kind=='text',m=cur?cur.matchPages:[];
      $('#pg').textContent=!cur||t?'':cur.kind=='email'?(cur.page?`📎 ${cur.page}/${cur.pageCount-1}`:(cur.pageCount>1?'Message':'')):`${cur.page+1} / ${cur.pageCount}`;
      $('#pp').disabled=!cur||t||cur.page<=0;$('#np').disabled=!cur||t||cur.page>=cur.pageCount-1;
      $('#pm').disabled=$('#nm').disabled=!cur||t||m.length<2&&cur.kind=='email'||!m.length}
    const jump=d=>{const m=cur.matchPages;const t=d>0?(m.find(x=>x>cur.page)??m[0]):([...m].reverse().find(x=>x<cur.page)??m[m.length-1]);show(t)};
    $('#pp').onclick=()=>show(cur.page-1);$('#np').onclick=()=>show(cur.page+1);
    $('#pm').onclick=()=>jump(-1);$('#nm').onclick=()=>jump(1);
    function closeDoc(){$('#viewer').classList.remove('open');if(wide()){cur=null;$('#page').hidden=$('#text').hidden=true;$('#hint').hidden=false;$('#title').textContent='';updateNav()}}
    $('#back').onclick=()=>history.back();
    addEventListener('popstate',()=>{if(!wide())$('#viewer').classList.remove('open')});
    // Swipe left/right on the page to turn pages.
    let sx=0,sy=0;$('#pagebox').addEventListener('touchstart',e=>{if(e.touches.length==1){sx=e.touches[0].clientX;sy=e.touches[0].clientY}},{passive:true});
    $('#pagebox').addEventListener('touchend',e=>{if(!cur||isText()||e.changedTouches.length!=1||visualViewport&&visualViewport.scale>1.05)return;
      const dx=e.changedTouches[0].clientX-sx,dy=e.changedTouches[0].clientY-sy;
      if(Math.abs(dx)>60&&Math.abs(dx)>2*Math.abs(dy))show(cur.page+(dx<0?1:-1))});
    addEventListener('keydown',e=>{if(e.target.tagName=='INPUT'||!cur||cur.kind=='text')return;
      if(e.key=='ArrowRight')show(cur.page+1);else if(e.key=='ArrowLeft')show(cur.page-1)});
    updateNav();init().catch(e=>{$('#status').textContent='Error: '+e.message});
    </script></body></html>
    """#
}
