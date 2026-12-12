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

const _missAvDocumentGuard = r'''
window.__picaMissAvDocumentState = () => {
  if (!location.href || location.href === 'about:blank' || document.readyState === 'loading')
    return {pending:true};
  if (location.href.startsWith('chrome-error:')) return {error:'Page load failed'};
  if (location.origin !== 'https://missav.ai') return {foreign:true};
  const status = typeof performance !== 'undefined'
    ? performance.getEntriesByType('navigation')[0]?.responseStatus || 0 : 0;
  const errorPage = document.querySelector?.('#cf-error-details');
  const gateway = Number(document.title.match(/\b(5\d\d)\s*:/)?.[1] ||
    errorPage?.textContent.match(/Error code\s*(5\d\d)/i)?.[1] || 0);
  if (status >= 500 || gateway >= 500) return {error:'HTTP '+(status >= 500 ? status : gateway)};
  const visible = e => e.getClientRects?.().length &&
    getComputedStyle(e).visibility !== 'hidden' && getComputedStyle(e).display !== 'none';
  const stages = [...document.querySelectorAll('#challenge-form,#challenge-running,#challenge-stage,#cf-browser-verification')]
    .filter(e => e.textContent?.trim() && visible(e));
  const content = document.querySelector?.('video.player,.thumbnail.group,main a[href*="/genres/"],main a[href*="/makers/"],main a[href*="/actresses/"]');
  if (/^(Just a moment|\u8bf7\u7a0d[\u5019\u7b49]|\u8acb\u7a0d[\u5019\u7b49])/i.test(document.title.trim()) ||
      stages.length && !content) return {challenge:true};
  if (status >= 400) return {error:'HTTP '+status};
  const widget = stages.length > 0 || [...document.querySelectorAll(
    '.cf-turnstile,[data-sitekey],iframe[src*="challenges.cloudflare.com"],iframe[src*="/cdn-cgi/challenge-platform/"]')].some(visible);
  return {widget};
};
''';

const missAvAuthenticated = _missAvDocumentGuard +
    r'''(() => {
  const state = window.__picaMissAvDocumentState();
  if (state.pending || state.foreign || state.challenge || state.error) return false;
  const visible = e => e.getClientRects().length &&
    getComputedStyle(e).visibility !== 'hidden' && getComputedStyle(e).display !== 'none';
  for (const element of document.querySelectorAll('[x-data]')) {
    try {
      const data = window.Alpine?.$data(element);
      if (data && 'user' in data) {
        const user = data.user;
        if (user && typeof user === 'object' && !Array.isArray(user) &&
            Object.keys(user).length) return true;
      }
    } catch {}
  }
  return [...document.querySelectorAll('a[href],form[action],button')].some(e => {
    if (!visible(e)) return false;
    const action = e.getAttribute('href') || e.getAttribute('action') || '';
    try {
      const url = new URL(action, location.href);
      if (url.origin === location.origin && /\/logout\/?$/.test(url.pathname)) return true;
    } catch {}
    return [...e.attributes].some(a => /^(?:@|x-on:)/.test(a.name) &&
      /\blogout\s*\(/i.test(a.value));
  });
})()''';

const missAvAccountProbe = _missAvDocumentGuard +
    r'''
const state=window.__picaMissAvDocumentState();
if(state.pending || state.foreign || state.challenge || state.error || state.widget)
  return {authenticated:null};
const inline=[...document.querySelectorAll('[x-data],[x-init]')]
  .map(e=>(e.getAttribute('x-data') || '')+' '+(e.getAttribute('x-init') || '')).join('\n');
const path=inline.match(/\/api\/(?:items|actresses)\/[A-Za-z0-9_-]{1,100}\/view\b/)?.[0]
  || '/api/actresses/1016525/view';
const abort=new AbortController();
const timer=setTimeout(()=>abort.abort(),4000);
try {
  const response=await fetch(path,{credentials:'same-origin',cache:'no-store',
    headers:{Accept:'application/json'},signal:abort.signal});
  if(new URL(response.url,location.href).origin!==location.origin)
    return {authenticated:null};
  if(response.status===401)return {authenticated:false};
  if(!response.ok)return {authenticated:null};
  const data=await response.json();
  if(!data || typeof data!=='object' || !Object.prototype.hasOwnProperty.call(data,'user'))
    return {authenticated:null};
  return {authenticated:data.user===null ? false :
    typeof data.user==='object' && !Array.isArray(data.user) ? true : null};
} catch {return {authenticated:null};}
finally {clearTimeout(timer);}
''';

const missAvPrepareRecommendations = _missAvDocumentGuard +
    r'''(() => {
  const state=window.__picaMissAvDocumentState();
  if(state.pending || state.foreign || state.challenge || state.error || state.widget)return false;
  if(window.__picaMissAvRecommendationsPositioned)return true;
  const owners=[...document.querySelectorAll('[x-data]')]
    .filter(e=>{try{return typeof window.Alpine?.$data(e)?.loadMore==='function';}catch{return false;}});
  const target=document.querySelector('.thumbnail.group') || owners[0];
  if(!target || target===document.body)return false;
  document.querySelector('video.player')?.pause();
  target.scrollIntoView({block:'start'});
  window.__picaMissAvRecommendationsPositioned=true;
  return true;
})()''';

// Execute only in a first-party MissAV document. The site's SDK retains its
// own signatures, cookies and HLS handling; none are reproduced in Dart.
const missAvBrowseSnapshot = _missAvDocumentGuard +
    r'''(() => {
  const state=window.__picaMissAvDocumentState();
  if(state.pending || state.foreign || state.challenge || state.error)
    return JSON.stringify({...state,url:location.href});
  const cards = [...document.querySelectorAll('.thumbnail.group')];
  const owners = [...document.querySelectorAll('[x-data]')]
    .map(e => {try{return {element:e,data:window.Alpine?.$data(e)};}catch{return {};}}).filter(x => x.data);
  const controls = [...document.querySelectorAll('button,a')].filter(e =>
    [...e.attributes].some(a => /^(?:@|x-on:)/.test(a.name) && /loadMore/.test(a.value))
      && !e.disabled && e.getClientRects().length);
  const host = owners.find(x => typeof x.data.loadMore === 'function');
  const loading = !!host && Object.entries(host.data).some(([k,v]) =>
    /loading/i.test(k) && (v === true || Array.isArray(v) && v.some(v => v === true)));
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
    const video=node.querySelector('video');
    const source=video?.querySelector('source');
    const preview=video?.getAttribute('data-src') || video?.getAttribute('src') ||
      source?.getAttribute('data-src') || source?.getAttribute('src');
    const previewType=video?.getAttribute('type') || source?.getAttribute('type');
    if(preview)clone.setAttribute('data-pica-preview',preview);
    if(previewType)clone.setAttribute('data-pica-preview-type',previewType);
    clone.querySelectorAll('script,iframe,video,form').forEach(e=>e.remove());
    return clone.outerHTML;
  }).join('');
  return JSON.stringify({url:location.href,challenge:false,widget:state.widget,ready:document.readyState,
    loading,cards:cards.length,html,navigation,next,
    more:!exhausted && (controls.length>0 || !!host),
    sdkReady:!!window.recombeeClient,hasListHost:!!host});
})()''';

const missAvBrowseMore = _missAvDocumentGuard +
    r'''(() => {
  const state=window.__picaMissAvDocumentState();
  if(state.pending || state.foreign || state.challenge || state.error || state.widget)return false;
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

const missAvBrowserFetch = _missAvDocumentGuard +
    r'''
const state=window.__picaMissAvDocumentState();
if(state.pending || state.foreign || state.error)
  throw new Error('First-party document is not ready');
if(state.challenge)
  return {url,status:403,body:'',challenge:true,blocked:true};
if(state.widget)
  return {url,status:409,body:'',blocked:true};
const target=new URL(url);
if(target.origin!==location.origin || target.username || target.password)
  throw new Error('Invalid request origin');
const abort=new AbortController();
const pending=window.__picaMissAvRequests ||= new Map();
pending.set(requestId,abort);
const timer=setTimeout(()=>abort.abort(),timeoutMs);
try {
  const outgoing={...headers};
  const referrer=outgoing.Referer;
  for(const key of Object.keys(outgoing))
    if(/^(cookie|user-agent|referer|origin|host|connection)$/i.test(key))delete outgoing[key];
  if(method!=='GET'){
    const xsrf=document.cookie?.split(';').map(v=>v.trim())
      .find(v=>v.startsWith('XSRF-TOKEN='));
    if(xsrf){
      for(const key of Object.keys(outgoing))
        if(/^x-xsrf-token$/i.test(key))delete outgoing[key];
      outgoing['X-XSRF-TOKEN']=decodeURIComponent(xsrf.slice('XSRF-TOKEN='.length));
    }
  }
  const response=await fetch(target.href,{method,headers:outgoing,body:body ?? undefined,
    mode:'same-origin',credentials:'include',redirect:method==='GET'?'follow':'error',
    signal:abort.signal,...(referrer?{referrer}:{})});
  if(new URL(response.url).origin!==location.origin)throw new Error('Foreign response');
  return {url:response.url,status:response.status,body:await response.text(),
    challenge:response.headers.get('cf-mitigated')==='challenge',
    retryAfter:response.headers.get('retry-after')};
} finally {
  clearTimeout(timer);pending.delete(requestId);
}
''';

const missAvPlayerBootstrap = _missAvDocumentGuard +
    r'''(() => {
  window.__picaMissAvPlayer?.restoreUi?.();
  const documentState=window.__picaMissAvDocumentState();
  if(documentState.pending || documentState.foreign || documentState.challenge || documentState.error)
    return JSON.stringify(documentState);
  const video=document.querySelector('video.player');
  let engine=window.hls;
  try{if(typeof hls!=='undefined')engine=hls;}catch{}
  const mediaState=()=>({ready:video.readyState>=2,initialized:true,
    readyState:video.readyState,networkState:video.networkState,
    currentTime:video.currentTime||0,paused:video.paused,
    duration:Number.isFinite(video.duration)?video.duration:0,
    seeking:video.seeking === true,
    seekRevision:window.__picaMissAvPlayer?.seekRevision||0,
    speed:video.playbackRate||1,quality:engine?.currentLevel??-1,
    qualities:[...new Set((engine?.levels||[]).map(level=>level.height)
      .filter(height=>Number.isFinite(height)&&height>0))].sort((a,b)=>a-b),
    width:video.videoWidth,height:video.videoHeight});
  const existing=window.__picaMissAvPlayer;
  if(documentState.widget){
    if(existing){existing.uiBlocked=true;existing.restoreSpeed?.();}
    return JSON.stringify({widget:true,ready:false});
  }
  if(existing?.video===video){
    existing.setupUi?.();
    return JSON.stringify({...mediaState(),error:existing.error||null});
  }
  let url=null;
  try{url=typeof source==='string'?source:null;}catch{}
  if(!url && typeof engine?.url==='string')url=engine.url;
  if(!video || !url)return JSON.stringify({ready:false});
  let parsed;
  try{parsed=new URL(url);}catch{return JSON.stringify({error:'Invalid media URL'});}
  if(parsed.protocol!=='https:' || parsed.username || parsed.password)
    return JSON.stringify({error:'Invalid media URL'});
  const nativeHls=!!video.canPlayType('application/vnd.apple.mpegurl');
  // The document can become interactive before the site's HLS library loads.
  if(!(engine && typeof Hls==='function') && !nativeHls)
    return JSON.stringify({ready:false,waiting:'hls'});
  const state=window.__picaMissAvPlayer={video,error:null,suspended:false,
    engine,uiReady:false,uiBlocked:false,played:false,networkRetries:0,mediaRetries:0};
  const layout=new Map();
  const setStyle=(node,key,value)=>{
    let properties=layout.get(node);
    if(!properties){properties=new Map();layout.set(node,properties);}
    if(!properties.has(key))properties.set(key,{value:node.style.getPropertyValue(key),
      priority:node.style.getPropertyPriority(key),applied:value});
    node.style.setProperty(key,value,'important');
  };
  state.restoreUi=()=>{
    for(const [node,properties]of layout)for(const [key,old]of properties){
      if(node.style.getPropertyValue(key)!==old.applied || node.style.getPropertyPriority(key)!=='important')continue;
      if(old.value)node.style.setProperty(key,old.value,old.priority);
      else node.style.removeProperty(key);
    }
    layout.clear();state.layoutStyle?.remove();state.layoutStyle=null;
  };
  if(typeof MutationObserver==='function'){
    const selector='#challenge-form,#challenge-running,#challenge-stage,#cf-browser-verification,'+
      '.cf-turnstile,[data-sitekey],iframe[src*="challenges.cloudflare.com"],iframe[src*="/cdn-cgi/challenge-platform/"]';
    state.observer=new MutationObserver(records=>{
      if(!records.some(record=>[record.target,record.target.parentElement,...record.addedNodes||[]]
          .some(node=>node?.matches?.(selector) || node?.closest?.(selector) ||
            node?.querySelector?.(selector))))return;
      state.restoreUi();
      const next=window.__picaMissAvDocumentState();
      if(next.widget || next.challenge){state.uiBlocked=true;state.restoreSpeed?.();}
    });
    state.observer.observe(document.documentElement,{childList:true,characterData:true,subtree:true,
      attributes:true,attributeFilter:['src','data-sitekey']});
  }
  const setupUi=()=>{
    state.restoreUi();
    const next=window.__picaMissAvDocumentState();
    state.uiBlocked=!!(next.pending || next.foreign || next.challenge || next.error || next.widget);
    if(state.uiBlocked){state.restoreSpeed?.();return;}
    let controls=video.plyr || (window.player?.media===video?window.player:null);
    if(!controls && typeof Plyr==='function' && engine?.levels?.length){
      controls=window.player=new Plyr(video,{settings:['quality','speed'],
        quality:{forced:true,default:0,options:[0,...new Set(engine.levels.map(l=>l.height))],
          onChange:height=>{if(!engine)return;engine.currentLevel=height===0?-1:
            engine.levels.findIndex(l=>l.height===height);}}});
    }
    video.controls=!controls;
    const host=video.closest('.plyr')||video;
    if(state.uiHost!==host){
      state.restoreSpeed?.();state.uiHost=host;
      state.uiReady=true;
      let press=null,hold=null,originalSpeed=null,lastTap=null;
      const restoreSpeed=()=>{
        clearTimeout(hold);hold=null;press=null;lastTap=null;
        if(originalSpeed!==null){video.playbackRate=originalSpeed;originalSpeed=null;}
      };
      state.restoreSpeed=restoreSpeed;
      state.setSpeed=value=>{
        if(originalSpeed!==null)originalSpeed=value;
        else video.playbackRate=value;
      };
      const controlTarget=e=>!!e.target?.closest?.('.plyr__controls,.plyr__control,button,input,a,[role="slider"]');
      const area=e=>{
        if(state.uiBlocked || controlTarget(e))return null;
        const rect=video.getBoundingClientRect();
        if(rect.width<=0 || rect.height<=0 || e.clientX<rect.left || e.clientX>rect.right ||
            e.clientY<rect.top || e.clientY>rect.bottom)return null;
        if(video.controls && e.clientY>rect.bottom-54)return null;
        return Math.min(2,Math.floor((e.clientX-rect.left)*3/rect.width));
      };
      const consume=e=>{e.preventDefault();e.stopImmediatePropagation();};
      const toggle=()=>{
        if(video.paused){state.suspended=false;video.play()?.catch(()=>{});}
        else video.pause();
      };
      const tap=zone=>{
        const now=Date.now();
        if(lastTap?.zone===zone && now-lastTap.time<=350){
          if(zone===1){toggle();lastTap=null;}
          else {
            const duration=video.duration,offset=zone===0?-10:10;
            if(Number.isFinite(duration) && duration>0){
              video.currentTime=Math.max(0,Math.min(duration,video.currentTime+offset));
              state.seekRevision=(state.seekRevision||0)+1;
            }
            lastTap={zone,time:now};
          }
        }else{lastTap={zone,time:now};controls?.toggleControls?.(true);}
      };
      const options={capture:true,passive:false};
      host.addEventListener('pointerdown',e=>{
        const zone=area(e);if(zone===null)return;
        consume(e);
        if(e.isPrimary===false || press){restoreSpeed();return;}
        press={id:e.pointerId,zone,x:e.clientX,y:e.clientY,moved:false,held:false};
        host.setPointerCapture?.(e.pointerId);
        if(zone!==1)hold=setTimeout(()=>{
          hold=null;if(!press || press.moved)return;
          press.held=true;lastTap=null;
          originalSpeed=video.playbackRate;video.playbackRate=2;
        },450);
      },options);
      host.addEventListener('pointermove',e=>{
        if(!press || press.id!==e.pointerId)return;
        consume(e);
        if(Math.hypot(e.clientX-press.x,e.clientY-press.y)>12){
          press.moved=true;clearTimeout(hold);hold=null;lastTap=null;
          if(originalSpeed!==null){video.playbackRate=originalSpeed;originalSpeed=null;}
        }
      },options);
      host.addEventListener('pointerup',e=>{
        if(!press || press.id!==e.pointerId)return;
        consume(e);
        const completed=press;
        clearTimeout(hold);hold=null;press=null;
        if(originalSpeed!==null){video.playbackRate=originalSpeed;originalSpeed=null;}
        if(!completed.held && !completed.moved && area(e)===completed.zone)tap(completed.zone);
      },options);
      host.addEventListener('pointercancel',restoreSpeed,options);
      host.addEventListener('lostpointercapture',()=>{if(press)restoreSpeed();},options);
      for(const event of ['click','dblclick','contextmenu'])host.addEventListener(event,e=>{
        if(area(e)!==null)consume(e);
      },options);
      host.addEventListener('click',e=>{if(!state.uiBlocked)e.stopPropagation();});
      window.addEventListener('blur',restoreSpeed);
      document.addEventListener('visibilitychange',()=>{if(document.hidden)restoreSpeed();});
    }
    const style=state.layoutStyle=document.createElement('style');
    style.textContent='html,body{margin:0!important;padding:0!important;width:100%!important;height:100%!important;background:#000!important;overflow:hidden!important}'+
      '.plyr{width:100%!important;height:100%!important;max-width:none!important}video{width:100%!important;height:100%!important;object-fit:contain!important}';
    document.head.appendChild(style);
    for(let node=host;node?.parentElement;node=node.parentElement){
      for(const sibling of node.parentElement.children){if(sibling!==node)setStyle(sibling,'display','none');}
      for(const [k,v]of Object.entries({width:'100%',height:'100%',margin:'0',padding:'0',position:'relative','max-width':'none'}))
        setStyle(node,k,v);
    }
    if(!state.played && !state.suspended && (video.readyState>=2 || engine?.levels?.length)){
      state.played=true;
      // Autoplay denial is not a media failure; native/Plyr controls remain usable.
      const pending=video.play();pending?.catch(()=>{});
    }
  };
  state.setupUi=setupUi;
  video.addEventListener('error',()=>{state.error='Media playback failed';});
  video.addEventListener('loadedmetadata',setupUi,{once:true});
  try{
    if(engine && typeof Hls==='function'){
      engine.on(Hls.Events.ERROR,(_,e)=>{
        if(!e.fatal)return;
        if(!state.suspended && e.type===Hls.ErrorTypes?.NETWORK_ERROR &&
            state.networkRetries++<1 && typeof engine.startLoad==='function'){
          engine.startLoad();return;
        }
        if(!state.suspended && e.type===Hls.ErrorTypes?.MEDIA_ERROR &&
            state.mediaRetries++<1 && typeof engine.recoverMediaError==='function'){
          engine.recoverMediaError();return;
        }
        state.error='HLS playback failed';
      });
      engine.on(Hls.Events.MANIFEST_PARSED,setupUi);
      if(!engine.url){engine.loadSource(url);engine.attachMedia(video);}
      else if(engine.media!==video){engine.attachMedia(video);}
      setupUi();
    }else if(nativeHls){
      if(video.src!==url)video.src=url;setupUi();
    }
  }catch{state.error='Player initialization failed';}
  return JSON.stringify({...mediaState(),error:state.error});
})()''';

const missAvPausePlayback = r'''(() => {
  if(location.origin!=='https://missav.ai')return false;
  const state=window.__picaMissAvPlayer;
  if(state){state.suspended=true;state.restoreSpeed?.();}
  const video=state?.video || document.querySelector('video.player');
  video?.pause();return !!video;
})()''';

const missAvReadPlaybackState = r'''(() => {
  if(location.origin!=='https://missav.ai')return null;
  const video=window.__picaMissAvPlayer?.video;
  if(!video)return null;
  return JSON.stringify({currentTime:video.currentTime||0,
    duration:Number.isFinite(video.duration)?video.duration:0});
})()''';

const missAvPlayerControl = r'''(command,value) => {
  if(location.origin!=='https://missav.ai')return false;
  const state=window.__picaMissAvPlayer;
  const video=state?.video||document.querySelector('video.player');
  if(!video)return false;
  if(command==='seek'||command==='seekTo'){
    const duration=Number.isFinite(video.duration)?video.duration:0;
    if(!Number.isFinite(value)||duration<=0)return false;
    video.currentTime=Math.max(0,Math.min(duration,
      command==='seekTo'?value:video.currentTime+value));
    return true;
  }
  if(command==='speed'){
    if(![0.75,1,1.25,1.5,1.75,2].includes(value))return false;
    if(state?.setSpeed)state.setSpeed(value);else video.playbackRate=value;
    return true;
  }
  if(command==='quality'){
    const engine=state?.engine||window.hls;
    if(!engine || !Array.isArray(engine.levels))return value===0;
    if(value===0){engine.currentLevel=-1;return true;}
    const index=engine.levels.findIndex(level=>level.height===value);
    if(index<0)return false;
    engine.currentLevel=index;return true;
  }
  if(command==='pause'){state?.restoreSpeed?.();video.pause();return true;}
  if(command==='play'){
    if(state)state.suspended=false;
    video.play()?.catch(()=>{});return true;
  }
  return false;
}''';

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
