import 'dart:convert';

Map<String, dynamic>? decodeMissAvSnapshot(Object? value) {
  try {
    for (var i = 0; i < 3 && value is String; i++) {
      value = jsonDecode(value);
    }
    return value is Map ? Map<String, dynamic>.from(value) : null;
  } on FormatException {
    return null;
  } on TypeError {
    return null;
  }
}

enum MissAvDocumentState { pending, ready, foreign, challenge }

/// Navigation and an automatically resolved challenge may span several polls.
class MissAvDocumentGate {
  int _challenge = 0, _foreign = 0;

  MissAvDocumentState inspect(Map<String, dynamic> snapshot) {
    if (snapshot['pending'] == true || snapshot['ready'] == 'loading') {
      _challenge = _foreign = 0;
      return MissAvDocumentState.pending;
    }
    if (snapshot['foreign'] == true) {
      _challenge = 0;
      return ++_foreign >= 3
          ? MissAvDocumentState.foreign
          : MissAvDocumentState.pending;
    }
    _foreign = 0;
    if (snapshot['challenge'] == true) {
      return ++_challenge >= 3
          ? MissAvDocumentState.challenge
          : MissAvDocumentState.pending;
    }
    _challenge = 0;
    return MissAvDocumentState.ready;
  }
}

// Execute only in a first-party MissAV document. The site's SDK retains its
// own signatures, cookies and HLS handling; none are reproduced in Dart.
const missAvBrowseSnapshot = r'''(() => {
  if (!location.href || location.href === 'about:blank' || document.readyState === 'loading')
    return JSON.stringify({pending:true});
  if (location.href.startsWith('chrome-error:')) return JSON.stringify({error:'Page load failed'});
  if (location.origin !== 'https://missav.ai') return JSON.stringify({foreign:true});
  const challenge = /^(Just a moment|\u8bf7\u7a0d[\u5019\u7b49]|\u8acb\u7a0d[\u5019\u7b49])/i.test(document.title.trim())
    || [...document.querySelectorAll('#challenge-form, #challenge-running, #cf-browser-verification, #challenge-stage')]
      .some(e=>e.textContent.trim() && e.getClientRects().length &&
        getComputedStyle(e).visibility!=='hidden' && getComputedStyle(e).display!=='none');
  if (challenge) return JSON.stringify({challenge:true,url:location.href});
  const cards = [...document.querySelectorAll('.thumbnail.group')];
  const owners = [...document.querySelectorAll('[x-data]')]
    .map(e => {try{return {element:e,data:window.Alpine?.$data(e)};}catch{return {};}}).filter(x => x.data);
  const loading = owners.some(x => Object.entries(x.data).some(([k,v]) =>
    /loading/i.test(k) && (v === true || Array.isArray(v) && v.some(v => v === true))));
  const controls = [...document.querySelectorAll('button,a')].filter(e =>
    [...e.attributes].some(a => /^(?:@|x-on:)/.test(a.name) && /loadMore/.test(a.value))
      && !e.disabled && e.getClientRects().length);
  const host = owners.find(x => typeof x.data.loadMore === 'function');
  const flags = host ? Object.entries(host.data).filter(([k]) => /end|more|reach/i.test(k)) : [];
  const exhausted = flags.some(([k,v]) => typeof v === 'boolean' &&
    (/hasMore/i.test(k) ? !v : /end|reach/i.test(k) && v)) ||
    (typeof host?.data.numberNextRecommsCalls === 'number' && host.data.numberNextRecommsCalls <= 0);
  const navigation = [...document.querySelectorAll('a[href]')].filter(a => {
    try { const u=new URL(a.href);return u.origin===location.origin &&
      /\/(?:new|release|today-hot|weekly-hot|monthly-hot|chinese-subtitle|english-subtitle|uncensored-leak)\/?$/.test(u.pathname);
    } catch {return false;}
  }).map(a=>a.outerHTML).join('');
  const current = new URL(location.href);
  const page = Number(current.searchParams.get('page') || 1);
  const next = [...document.querySelectorAll('a[href]')].map(a => {
    try {const u=new URL(a.href);return u.origin===current.origin && u.pathname===current.pathname &&
      Number(u.searchParams.get('page'))===page+1 ? u.href : null;}catch{return null;}
  }).find(Boolean) || null;
  // Keep only list markup, not account forms, inline scripts or credentials.
  const html = cards.map(e => {
    const p=e.parentElement;
    const ids = p ? new Set([...p.querySelectorAll('a[href]')].map(a=>a.pathname)) : new Set();
    const node=p && ids.size<=2 ? p : e;
    const clone=node.cloneNode(true);
    clone.querySelectorAll('script,iframe,video,form').forEach(e=>e.remove());
    return clone.outerHTML;
  }).join('');
  return JSON.stringify({url:location.href,challenge,ready:document.readyState,
    loading,cards:cards.length,html,navigation,next,
    more:!exhausted && (controls.length>0 || !!host),
    sdkReady:!!window.recombeeClient,hasListHost:!!host});
})()''';

const missAvBrowseMore = r'''(() => {
  if(location.origin!=='https://missav.ai')return false;
  const controls=[...document.querySelectorAll('button,a')].filter(e =>
    [...e.attributes].some(a=>/^(?:@|x-on:)/.test(a.name)&&/loadMore/.test(a.value))
      && !e.disabled && e.getClientRects().length);
  if(controls.length){
    const index=(window.__picaMissAvMoreIndex||0)%controls.length;
    window.__picaMissAvMoreIndex=index+1;
    controls[index].click();return true;
  }
  const host=[...document.querySelectorAll('[x-data]')]
    .map(e=>window.Alpine?.$data(e)).find(d=>typeof d?.loadMore==='function');
  if(!host)return false;
  host.loadMore(0);return true;
})()''';

const missAvPlayerBootstrap = r'''(() => {
  if(!location.href || location.href==='about:blank' || document.readyState==='loading')
    return JSON.stringify({pending:true});
  if(location.href.startsWith('chrome-error:'))return JSON.stringify({error:'Page load failed'});
  if(location.origin!=='https://missav.ai')return JSON.stringify({foreign:true});
  const challenge=/^(Just a moment|\u8bf7\u7a0d[\u5019\u7b49]|\u8acb\u7a0d[\u5019\u7b49])/i.test(document.title.trim())
    || [...document.querySelectorAll('#challenge-form, #challenge-running, #cf-browser-verification, #challenge-stage')]
      .some(e=>e.textContent.trim() && e.getClientRects().length &&
        getComputedStyle(e).visibility!=='hidden' && getComputedStyle(e).display!=='none');
  if(challenge)
    return JSON.stringify({challenge:true});
  const video=document.querySelector('video.player');
  let url=null;
  try{url=typeof source==='string'?source:null;}catch{}
  if(!video || !url)return JSON.stringify({ready:false});
  let parsed;
  try{parsed=new URL(url);}catch{return JSON.stringify({error:'Invalid media URL'});}
  if(parsed.protocol!=='https:' || parsed.username || parsed.password)
    return JSON.stringify({error:'Invalid media URL'});
  const existing=window.__picaMissAvPlayer;
  if(existing?.video===video)return JSON.stringify({ready:video.readyState>=2,
    initialized:true,error:existing.error||null});
  const state=window.__picaMissAvPlayer={video,error:null,suspended:false,uiReady:false,played:false};
  let engine=window.hls;
  try{if(typeof hls!=='undefined')engine=hls;}catch{}
  const setupUi=()=>{
    let controls=video.plyr || (window.player?.media===video?window.player:null);
    if(!controls && typeof Plyr==='function' && engine?.levels?.length){
      controls=window.player=new Plyr(video,{settings:['quality','speed'],
        quality:{forced:true,default:0,options:[0,...new Set(engine.levels.map(l=>l.height))],
          onChange:height=>{if(!engine)return;engine.currentLevel=height===0?-1:
            engine.levels.findIndex(l=>l.height===height);}}});
    }
    video.controls=!controls;
    const host=video.closest('.plyr')||video;
    if(!state.uiReady){
      state.uiReady=true;
      host.addEventListener('click',e=>e.stopPropagation());
      window.open=()=>null;
      const style=document.createElement('style');
      style.textContent='html,body{margin:0!important;padding:0!important;width:100%!important;height:100%!important;background:#000!important;overflow:hidden!important}'+
        '.plyr{width:100%!important;height:100%!important;max-width:none!important}video{width:100%!important;height:100%!important;object-fit:contain!important}';
      document.head.appendChild(style);
    }
    for(let node=host;node?.parentElement;node=node.parentElement){
      for(const sibling of node.parentElement.children){if(sibling!==node)sibling.style.setProperty('display','none','important');}
      for(const [k,v]of Object.entries({width:'100%',height:'100%',margin:'0',padding:'0',position:'relative','max-width':'none'}))
        node.style.setProperty(k,v,'important');
    }
    if(!state.played && !state.suspended && (video.readyState>=2 || engine?.levels?.length)){
      state.played=true;
      // Autoplay denial is not a media failure; native/Plyr controls remain usable.
      const pending=video.play();pending?.catch(()=>{});
    }
  };
  video.addEventListener('error',()=>{state.error='Media playback failed';});
  video.addEventListener('loadedmetadata',setupUi,{once:true});
  try{
    if(engine && typeof Hls==='function'){
      engine.on(Hls.Events.ERROR,(_,e)=>{if(e.fatal)state.error='HLS playback failed';});
      engine.on(Hls.Events.MANIFEST_PARSED,setupUi);
      if(!engine.url){engine.loadSource(url);engine.attachMedia(video);}
      else if(engine.media!==video){engine.attachMedia(video);}
      setupUi();
    }else if(video.canPlayType('application/vnd.apple.mpegurl')){
      if(video.src!==url)video.src=url;setupUi();
    }else{state.error='HLS is not available';}
  }catch{state.error='Player initialization failed';}
  return JSON.stringify({initialized:true,ready:video.readyState>=2,error:state.error});
})()''';

const missAvPausePlayback = r'''(() => {
  if(location.origin!=='https://missav.ai')return false;
  const state=window.__picaMissAvPlayer;
  if(state)state.suspended=true;
  const video=state?.video || document.querySelector('video.player');
  video?.pause();return !!video;
})()''';

const missAvOpenLogin = r'''(() => {
  if(location.origin!=='https://missav.ai' || document.readyState==='loading')return false;
  const visible=e=>e.getClientRects().length && getComputedStyle(e).visibility!=='hidden'
    && getComputedStyle(e).display!=='none';
  if([...document.querySelectorAll('input[type="password"]')].some(visible))return true;
  if(window.__picaMissAvLoginOpened)return true;
  const trigger=[...document.querySelectorAll('button,a')].find(e=>visible(e) &&
    (/^(log\s*in|sign\s*in|login|\u767b\u5f55|\u767b\u5165|\u767b\u9304)$/i.test(e.textContent.trim()) ||
      [...e.attributes].some(a=>/^(?:@|x-on:)/.test(a.name) && /login/i.test(a.value) && !/logout/i.test(a.value))));
  if(!trigger)return false;
  trigger.click();window.__picaMissAvLoginOpened=true;return true;
})()''';
