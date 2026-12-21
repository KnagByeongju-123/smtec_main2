/* 생산·공정검사 대조 — 공정검사 입력(qc_process_input.html)에 끼워 넣는 탭 v1.0
   사용: 공정검사 입력 화면 </body> 바로 앞에 한 줄 추가
   <script src="https://knagbyeongju-123.github.io/smtec_main2/insp_match_embed.js"></script>
   - 서브 네비(📐 측정 / 📋 이력조회 / ⚙️ 설정) 옆에 「🧾 누락 대조」 버튼 추가
   - 이번 달 누락·전후일 건수를 빨간 배지로 표시
   - 누르면 대조표(qc_insp_match.html)를 화면 위에 띄움 */
(function(){
  if (window.__tjInspMatch) return; window.__tjInspMatch = 1;
  var BASE = 'https://knagbyeongju-123.github.io/smtec_main2/';
  var SB = 'https://omngtyewdaqpphnzeate.supabase.co', KEY = 'sb_publishable_9j2YkkL-7ul1TrhH-NjVdQ_vWDG2-1D';
  function pad(n){ return String(n).padStart(2,'0'); }
  function ymd(d){ return d.getFullYear()+'-'+pad(d.getMonth()+1)+'-'+pad(d.getDate()); }
  function css(){
    var s=document.createElement('style');
    s.textContent='.tjm-badge{display:inline-block;min-width:18px;padding:0 6px;margin-left:4px;border-radius:9px;background:#dc2626;color:#fff;font-size:12px;line-height:18px;text-align:center}'+
      '#tjm-ov{position:fixed;inset:0;z-index:99999;background:rgba(15,23,42,.55);display:none}'+
      '#tjm-ov .box{position:absolute;inset:12px;background:#fff;border-radius:12px;overflow:hidden;display:flex;flex-direction:column}'+
      '#tjm-ov .bar{display:flex;justify-content:space-between;align-items:center;padding:10px 14px;background:#0f172a;color:#fff;font-weight:700}'+
      '#tjm-ov .bar button{background:#334155;color:#fff;border:0;border-radius:8px;padding:6px 14px;font-size:15px;cursor:pointer}'+
      '#tjm-ov iframe{flex:1;border:0;width:100%}';
    document.head.appendChild(s);
  }
  function open(){
    var ov=document.getElementById('tjm-ov');
    if(!ov){
      ov=document.createElement('div'); ov.id='tjm-ov';
      ov.innerHTML='<div class="box"><div class="bar"><span>🧾 생산·공정검사 대조 (MES 생산 vs 공정검사 기록)</span><button type="button">닫기 ✕</button></div><iframe></iframe></div>';
      ov.querySelector('button').onclick=function(){ ov.style.display='none'; badge(); };
      document.body.appendChild(ov);
    }
    ov.querySelector('iframe').src=BASE+'qc_insp_match.html?embed=1&t='+Date.now();
    ov.style.display='block';
  }
  function badge(){
    var b=document.getElementById('tjm-badge'); if(!b) return;
    var n=new Date(), y=new Date(n.getTime()-864e5);
    var from=n.getFullYear()+'-'+pad(n.getMonth()+1)+'-01', to=ymd(y);
    if(to<from){ b.style.display='none'; return; }
    fetch(SB+'/rest/v1/rpc/qc_insp_match',{method:'POST',headers:{apikey:KEY,Authorization:'Bearer '+KEY,'Content-Type':'application/json'},body:JSON.stringify({p_from:from,p_to:to})})
      .then(function(r){ return r.ok?r.json():[]; })
      .then(function(rows){
        var miss=0, adj=0; (rows||[]).forEach(function(r){ if(r.status==='누락')miss++; else if(r.status==='전후일')adj++; });
        var c=miss+adj; b.textContent=c; b.style.display=c?'inline-block':'none';
        b.title='이번 달 누락 '+miss+'건 · 전후일 기록 '+adj+'건';
        b.style.background=miss?'#dc2626':'#d97706';
      }).catch(function(){ b.style.display='none'; });
  }
  function mount(){
    var nav=document.getElementById('sub-nav');
    if(!nav){ return false; }
    if(document.getElementById('snav-match')) return true;
    css();
    var btn=document.createElement('button');
    btn.className='snav-btn'; btn.id='snav-match'; btn.type='button';
    btn.innerHTML='🧾 누락 대조<span class="tjm-badge" id="tjm-badge" style="display:none"></span>';
    btn.onclick=open;
    nav.appendChild(btn);
    badge(); setInterval(badge, 30*60*1000);
    return true;
  }
  if(!mount()){
    var tries=0, t=setInterval(function(){ if(mount()||++tries>40) clearInterval(t); },500);
  }
})();
