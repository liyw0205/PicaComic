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

const missAvDetailSnapshot = _missAvDocumentGuard +
    r'''(() => {
  const state=window.__picaMissAvDocumentState();
  if(state.pending || state.foreign || state.challenge || state.error || state.widget)
    return JSON.stringify({...state,url:location.href});
  document.querySelector('video.player')?.pause();
  return JSON.stringify({url:location.href,html:document.documentElement.outerHTML});
})()''';

const missAvMediaSnapshot = _missAvDocumentGuard +
    r'''(() => {
  const state=window.__picaMissAvDocumentState();
  if(state.pending || state.foreign || state.challenge || state.error || state.widget)
    return JSON.stringify(state);
  document.querySelector('video.player')?.pause();
  let url=null;
  try{if(typeof source==='string')url=source;}catch{}
  try{if(!url && typeof hls!=='undefined')url=hls?.url;}catch{}
  if(!url)url=window.hls?.url;
  try{const parsed=new URL(url);if(parsed.protocol==='https:' && !parsed.username && !parsed.password)
    return JSON.stringify({url:parsed.href});}catch{}
  return JSON.stringify({pending:true});
})()''';

const missAvPlayerSubtitleTracks = _missAvDocumentGuard + r'''(() => {
  if (location.origin !== 'https://missav.ai') return JSON.stringify({tracks: []});
  const state = window.__picaMissAvPlayer;
  const video = state?.video || document.querySelector('video.player');
  if (!video) return JSON.stringify({tracks: []});
  const native = [...(video.textTracks || [])].map((track, index) => ({
    index,
    label: track.label || '',
    language: track.language || '',
    fromEngine: false
  }));
  if (native.length) return JSON.stringify({tracks: native});
  const engine = state?.engine || window.hls;
  const tracks = (engine?.subtitleTracks || []).map((track, index) => ({
    index,
    label: track.name || track.label || '',
    language: track.lang || track.language || '',
    fromEngine: true
  }));
  return JSON.stringify({tracks});
})()''';

String missAvReadSubtitleTrack(int index, {required bool fromEngine}) =>
    _missAvDocumentGuard +
    r'''((index, fromEngine) => (async () => {
  if (location.origin !== 'https://missav.ai') return JSON.stringify({cues: []});
  const state = window.__picaMissAvPlayer;
  const video = state?.video || document.querySelector('video.player');
  const engine = state?.engine || window.hls;
  if (!video) return JSON.stringify({cues: []});
  let track = null;
  const wanted = fromEngine ? engine?.subtitleTracks?.[index] : null;
  if (wanted) {
    try { engine.subtitleTrack = index; } catch (_) {}
    const started = Date.now();
    while (!track && Date.now() - started < 2500) {
      const tracks = [...(video.textTracks || [])];
      track = tracks.find(candidate =>
        (candidate.language || '') === (wanted.lang || wanted.language || '') &&
        (candidate.label || '') === (wanted.name || wanted.label || '')) ||
        tracks.find(candidate =>
          (candidate.label || '') === (wanted.name || wanted.label || '')) ||
        tracks[tracks.length - 1] || null;
      if (!track) await new Promise(resolve => setTimeout(resolve, 100));
    }
  }
  if (!track) track = (video.textTracks || [])[index] || null;
  if (!track) return JSON.stringify({cues: [], label: '', language: ''});
  const label = track.label || '';
  const language = track.language || '';
  let previous = track.mode;
  try { track.mode = 'hidden'; } catch (_) {}
  const started = Date.now();
  while ((!track.cues || !track.cues.length) && Date.now() - started < 5000) {
    await new Promise(resolve => setTimeout(resolve, 100));
  }
  const cues = [...(track.cues || [])].map(cue => ({
    start: cue.startTime,
    end: cue.endTime,
    text: cue.text
  }));
  try {
    track.mode = cues.length ? 'disabled' : previous;
    if (cues.length && engine && 'subtitleDisplay' in engine) engine.subtitleDisplay = false;
  } catch (_) {}
  return JSON.stringify({label, language, cues});
})())''' +
    '($index,${fromEngine ? 'true' : 'false'})';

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
  window.__picaMissAvRecommendationsMode=true;
  const owners=[...document.querySelectorAll('[x-data]')]
    .map(e=>{try{return {element:e,data:window.Alpine?.$data(e)};}catch{return {};}})
    .filter(x=>typeof x.data?.loadMore==='function');
  const host=owners.find(x=>'numberNextRecommsCalls' in x.data) ||
    owners.find(x=>/recomm/i.test(x.element.getAttribute?.('x-data')||'')) ||
    owners.find(x=>/recomm/i.test(`${x.element.id||''} ${x.element.className||''}`)) ||
    owners.find(x=>x.element.querySelector?.('.thumbnail.group'));
  window.__picaMissAvRecommendationHost=host?.element || null;
  const target=host?.element || document.querySelector('.thumbnail.group');
  if(!target || target===document.body)return false;
  if(!window.__picaMissAvRecommendationsPositioned){
    document.querySelector('video.player')?.pause();
    target.scrollIntoView({block:'start'});
    window.__picaMissAvRecommendationsPositioned=Date.now();
  }else if(host && !host.element.querySelector?.('.thumbnail.group') &&
      Date.now()-window.__picaMissAvRecommendationsPositioned>750 &&
      !window.__picaMissAvRecommendationsTriggered &&
      !Object.entries(host.data).some(([k,v])=>/loading/i.test(k) &&
        (v===true || Array.isArray(v)&&v.some(x=>x===true)))){
    window.__picaMissAvRecommendationsTriggered=true;
    // Trigger the same detail-page owner once if its intersection hook stalls.
    Promise.resolve(host.data.loadMore(0)).catch(()=>{});
  }
  return true;
})()''';

// Execute only in a first-party MissAV document. The site's SDK retains its
// own signatures, cookies and HLS handling; none are reproduced in Dart.
const missAvBrowseSnapshot = _missAvDocumentGuard +
    r'''(() => {
  const state=window.__picaMissAvDocumentState();
  if(state.pending || state.foreign || state.challenge || state.error)
    return JSON.stringify({...state,url:location.href});
  const listRoot=window.__picaMissAvRecommendationHost || document;
  const isRealCard = el => {
    if (!window.__picaMissAvRecommendationsMode) return true;
    const hrefs = [...(el.localName==='a'?[el]:[]), ...el.querySelectorAll('a[href]')]
      .map(a => a.getAttribute('href') || '')
      .filter(h => h && !h.startsWith('javascript:') && h !== '#');
    return hrefs.length > 0;
  };
  const cards = [...listRoot.querySelectorAll('.thumbnail.group')].filter(isRealCard);
  const owners = [...document.querySelectorAll('[x-data]')]
    .map(e => {try{return {element:e,data:window.Alpine?.$data(e)};}catch{return {};}}).filter(x => x.data);
  const controls = [...document.querySelectorAll('button,a')].filter(e =>
    [...e.attributes].some(a => /^(?:@|x-on:)/.test(a.name) && /loadMore/.test(a.value))
      && !e.disabled && e.getClientRects().length);
  const host = owners.find(x => x.element===window.__picaMissAvRecommendationHost) ||
    (window.__picaMissAvRecommendationsMode
      ? owners.find(x => 'recommendItems' in (x.data || {}))
      : owners.find(x => typeof x.data.loadMore === 'function'));
  const canLoadMore=!!host && typeof host.data?.loadMore==='function';
  const loading = !!host && Object.entries(host.data).some(([k,v]) =>
    /loading/i.test(k) && (v === true || Array.isArray(v) && v.some(v => v === true)));
  const savedRoute = /\/saved\/?$/.test(location.pathname);
  const emptyRoot = host?.element || document.querySelector?.('main') || document.body;
  const visible = e => e.getClientRects?.().length &&
    getComputedStyle(e).visibility !== 'hidden' && getComputedStyle(e).display !== 'none';
  const authenticated = owners.some(({data}) => {
    const user=data?.user;
    return user && typeof user==='object' && !Array.isArray(user) && Object.keys(user).length>0;
  }) || [...document.querySelectorAll('a[href],form[action],button')].some(e => {
    if(!visible(e))return false;
    const action=e.getAttribute('href') || e.getAttribute('action') || '';
    try {const url=new URL(action,location.href);if(url.origin===location.origin && /\/logout\/?$/.test(url.pathname))return true;}catch{}
    return [...e.attributes].some(a=>/^(?:@|x-on:)/.test(a.name) && /\blogout\s*\(/i.test(a.value));
  });
  const emptyMarkers = [...emptyRoot?.querySelectorAll(
    '.no-hits,.no-results,.no-result,.empty-state,.empty-list,.no-videos,[data-empty-state]') || []];
  const emptyMessage = /^\s*(?:no (?:saved )?videos(?: found)?|no results found|(?:your )?(?:favorites|favourites)(?: list)? (?:is|are) empty|暂无(?:收藏|影片|结果)|没有(?:收藏|影片|结果))[.!。！]?\s*$/im
    .test(emptyRoot?.innerText || '');
  const empty = cards.length === 0 && !loading && (savedRoute
    ? authenticated
    : emptyMarkers.some(visible) || emptyMessage);
  const flags = host ? Object.entries(host.data).filter(([k]) => /end|more|reach/i.test(k)) : [];
  const exhausted = flags.some(([k,v]) => typeof v === 'boolean' &&
    (/hasMore/i.test(k) ? !v : /end|reach/i.test(k) && v)) ||
    (typeof host?.data.numberNextRecommsCalls === 'number' && host.data.numberNextRecommsCalls <= 0) ||
    (Array.isArray(host?.data.numberNextRecommsCalls) &&
      host.data.numberNextRecommsCalls.length>0 &&
      host.data.numberNextRecommsCalls.every(n=>typeof n==='number' && n<=0));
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
    let node=p && ids.size<=2 ? p : e;
    // The detail page keeps the title in a sibling of the thumbnail. The
    // immediate wrapper only contains the image, so include the nearest
    // single-card ancestor that has a titled video link as well.
    for(let ancestor=p?.parentElement, depth=0; ancestor && depth<3;
        ancestor=ancestor.parentElement, depth++){
      const thumbnails=ancestor.querySelectorAll('.thumbnail.group');
      const nested=new Set(e.querySelectorAll?.('a[href]') || []);
      const hasTitle=[...ancestor.querySelectorAll('a[href]')].some(a=>
        !nested.has(a) && a.getAttribute('href') && a.textContent?.trim());
      if(thumbnails.length===1 && hasTitle){node=ancestor;break;}
    }
    const clone=node.cloneNode(true);
    const video=node.querySelector('video') || [...node.querySelectorAll('template')]
      .map(t=>t.content?.querySelector('video')).find(Boolean);
    const source=video?.querySelector('source');
    const preview=video?.getAttribute('data-src') || video?.getAttribute('src') ||
      source?.getAttribute('data-src') || source?.getAttribute('src') || video?.currentSrc;
    const previewType=video?.getAttribute('type') || source?.getAttribute('type');
    const previewTargets=[clone,...clone.querySelectorAll('.thumbnail.group')];
    for(const target of previewTargets){
      if(preview)target.setAttribute('data-pica-preview',preview);
      if(previewType)target.setAttribute('data-pica-preview-type',previewType);
    }
    clone.querySelectorAll('script,iframe,video,template,form').forEach(e=>e.remove());
    return clone.outerHTML;
  }).join('');
  const bundleFailed = !window.Alpine && typeof performance !== 'undefined' &&
    performance.getEntriesByType('resource').some(r =>
      /\/app[.-][^/]+\.js(?:\?|$)/.test(r.name) && r.responseStatus >= 400);
  return JSON.stringify({url:location.href,challenge:false,widget:state.widget,ready:document.readyState,bundleFailed,
    loading,cards:cards.length,html,navigation,next,empty,
    more:!empty && !exhausted &&
      (canLoadMore || !window.__picaMissAvRecommendationsMode && controls.length>0),
    sdkReady:!!window.recombeeClient,hasListHost:!!host});
})()''';

const missAvBrowseMore = _missAvDocumentGuard +
    r'''(() => {
  const state=window.__picaMissAvDocumentState();
  if(state.pending || state.foreign || state.challenge || state.error || state.widget)return false;
  const recommendationHost=window.__picaMissAvRecommendationHost;
  if(recommendationHost){
    const data=window.Alpine?.$data(recommendationHost);
    if(typeof data?.loadMore!=='function')return false;
    Promise.resolve(data.loadMore(0)).catch(()=>{});return true;
  }
  if(window.__picaMissAvRecommendationsMode)return false;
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

// One platform-channel round trip keeps preparation and reading in one document.
String missAvReadRecommendations({bool more = false}) =>
    '$missAvPrepareRecommendations;\n'
    '${more ? '$missAvBrowseMore;\n' : ''}'
    '$missAvBrowseSnapshot';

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

String missAvPlayerBootstrap({required bool muted, required double volume}) =>
    _missAvDocumentGuard +
    r'''((initialMuted,initialVolume) => {
  const controlsTimeout=15000;
  // The visible picture inside the WebView viewport. The site letterboxes or
  // crops the video depending on its own fullscreen mode, so subtitles must be
  // anchored to this rect instead of the raw viewport bottom.
  window.__picaMissAvPicture=video=>{
    try{
      const rect=video.getBoundingClientRect();
      if(!rect||rect.width<=0||rect.height<=0)return null;
      const vw=video.videoWidth,vh=video.videoHeight;
      if(!(vw>0&&vh>0))return {left:rect.left,top:rect.top,width:rect.width,height:rect.height};
      const scale=Math.max(rect.width/vw,rect.height/vh);
      const w=vw*scale,h=vh*scale;
      return {left:rect.left+(rect.width-w)/2,top:rect.top+(rect.height-h)/2,
        width:w,height:h,viewportHeight:window.innerHeight||document.documentElement.clientHeight||0};
    }catch{return null;}
  };
  const documentState=window.__picaMissAvDocumentState();
  if(documentState.pending || documentState.foreign || documentState.challenge || documentState.error){
    window.__picaMissAvPlayer?.restoreUi?.();
    return JSON.stringify(documentState);
  }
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
    width:video.videoWidth,height:video.videoHeight,
    controlsVisible:!!(window.__picaMissAvPlayer&&window.__picaMissAvPlayer.controlsVisible),
    picture:window.__picaMissAvPicture?.(video)||null});
  const existing=window.__picaMissAvPlayer;
  if(documentState.widget){
    if(existing){existing.restoreUi?.();existing.uiBlocked=true;existing.restoreSpeed?.();}
    return JSON.stringify({widget:true,ready:false});
  }
  if(existing?.video===video){
    existing.syncUi?.() ?? existing.setupUi?.();
    const userVolume=existing.audioEdited?(video.muted?0:video.volume):undefined;
    existing.audioEdited=false;
    return JSON.stringify({...mediaState(),userVolume,error:existing.error||null});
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
    engine,uiReady:false,uiBlocked:false,played:false,networkRetries:0,mediaRetries:0,
    fullscreen:window.__picaMissAvFullscreen===true,zoom:1,panX:0,panY:0,
    controlsVisible:true};
  // Apply the saved audio state before attaching HLS or asking for autoplay.
  state.setAudio=(muted,volume)=>{
    state.audioEdited=false;
    if(muted)video.muted=true;
    video.volume=volume;
    if(!muted)video.muted=false;
  };
  state.setAudio(initialMuted,initialVolume);
  state.applyZoom=()=>{
    const rect=(video.closest('.plyr')||video).getBoundingClientRect();
    const limitX=rect.width*(state.zoom-1)/2,limitY=rect.height*(state.zoom-1)/2;
    state.panX=Math.max(-limitX,Math.min(limitX,state.panX));
    state.panY=Math.max(-limitY,Math.min(limitY,state.panY));
    video.style.transform=`translate(${state.panX}px,${state.panY}px) scale(${state.zoom})`;
  };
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
    // Ad overlays mount after the player UI and stay until manually closed.
    // Watch for them as well: fixed-positioned banners covering the player
    // corner are hidden the same moment they appear.
    const adSelector='div.fixed.right-2.bottom-2,div.fixed.bottom-2.right-2,'+
      'div[id^="ts_"],div[class*="smartpop"]';
    state.adObserver=new MutationObserver(()=>{
      for(const node of document.querySelectorAll(adSelector)){
        const style=getComputedStyle(node);
        if(style.position!=='fixed' && style.position!=='sticky')continue;
        if(!node.getClientRects().length)continue;
        node.style.setProperty('display','none','important');
      }
    });
    state.adObserver.observe(document.documentElement,{childList:true,subtree:true});
  }
  const setupUi=()=>{
    const next=window.__picaMissAvDocumentState();
    state.uiBlocked=!!(next.pending || next.foreign || next.challenge || next.error || next.widget);
    if(state.uiBlocked){state.restoreUi();state.restoreSpeed?.();return;}
    const currentHost=video.closest('.plyr')||video.parentElement||video;
    const currentBar=currentHost?.querySelector?.('.plyr__controls');
    if(state.uiReady && state.uiHost===currentHost && state.layoutStyle &&
        state.layoutStyle.isConnected!==false && currentBar &&
        currentBar.querySelector('[data-pica-progress-row]') &&
        currentBar.querySelector('[data-pica-transport-row]')){
      state.applyZoom();
      if(!state.played && !state.suspended && (video.readyState>=2 || engine?.levels?.length)){
        state.played=true;
        const pending=video.play();pending?.catch(()=>{});
      }
      return;
    }
    state.setupCount=(state.setupCount||0)+1;
    state.restoreUi();
    let controls=video.plyr || (window.player?.media===video?window.player:null);
    if(!controls && typeof Plyr==='function' && engine?.levels?.length){
      controls=window.player=new Plyr(video,{hideControls:false,settings:['quality','speed'],
        muted:video.muted,volume:video.volume,storage:{enabled:false},
        quality:{forced:true,default:0,options:[0,...new Set(engine.levels.map(l=>l.height))],
          onChange:height=>{if(!engine)return;engine.currentLevel=height===0?-1:
            engine.levels.findIndex(l=>l.height===height);}}});
    }
    video.controls=!controls;
    if(controls?.config){controls.config.hideControls=false;
      controls.config.invertTime=false;controls.config.toggleInvert=false;}
    const host=video.closest('.plyr')||video.parentElement||video;
    if(state.uiHost!==host){
      state.restoreSpeed?.();state.uiHost=host;
      for(const event of ['click','input'])host.addEventListener(event,e=>{
        if(e.isTrusted && e.target?.closest?.('.plyr__volume,[data-plyr="mute"]'))
          state.audioEdited=true;
      },true);
      state.uiReady=true;
      if(host!==video && host.appendChild){
        // Plyr already owns the play/pause control. Do not add a second
        // centered playback button over the video.
        const legacy=host.querySelector('[data-pica-playback-toggle]');
        if(legacy)legacy.remove();
        state.playbackButton=null;
        state.renderControls=()=>{
          if(host.dataset)host.dataset.picaControls=state.controlsVisible?'visible':'hidden';
        };
        state.showControls=()=>{
          state.controlsVisible=true;controls?.toggleControls?.(true);
          state.renderControls();clearTimeout(state.controlsTimer);
          state.controlsTimer=setTimeout(()=>{
            state.controlsVisible=false;controls?.toggleControls?.(false);
            state.renderControls();
          },controlsTimeout);
        };
        state.toggleControls=()=>{
          state.controlsVisible=!state.controlsVisible;
          controls?.toggleControls?.(state.controlsVisible);
          clearTimeout(state.controlsTimer);
          if(state.controlsVisible)state.controlsTimer=setTimeout(()=>{
            state.controlsVisible=false;controls?.toggleControls?.(false);
            state.renderControls();
          },controlsTimeout);
          state.renderControls();
        };
        state.renderControls();
        video.addEventListener('play',state.renderControls);
        video.addEventListener('pause',state.renderControls);
        setStyle(host,'position','relative');
        state.showControls();
      }
      let press=null,hold=null,originalSpeed=null,lastTap=null,pinch=null;
      let progressPress=null,progressHold=null;
      const pointers=new Map();
      const isSeekEvent=e=>{
        const t=e.target;
        if(!t || typeof t.tagName!=='string')return false;
        if(t.getAttribute?.('data-plyr')==='seek')return true;
        return !!t.closest?.('.plyr__progress__container,.plyr__progress');
      };
      const clampTime=value=>{
        const duration=Number.isFinite(video.duration)?video.duration:0;
        return Math.max(0,Math.min(duration,value));
      };
      const formatSeekHint=seconds=>{
        const total=Math.max(0,Math.floor(seconds));
        const parts=[Math.floor(total/60)%60,total%60].map(n=>String(n).padStart(2,'0'));
        if(total>=3600)parts.unshift(String(Math.floor(total/3600)));
        return parts.join(':');
      };
      const seekHintNode=()=>{
        if(host===video || !host.appendChild)return null;
        let node=host.querySelector('[data-pica-seek-hint]');
        if(!node){
          node=document.createElement('output');
          node.setAttribute('data-pica-seek-hint','');
          node.setAttribute('aria-hidden','true');
          host.appendChild(node);
        }
        return node;
      };
      const showSeekHint=target=>{
        const node=seekHintNode();if(!node)return;
        node.textContent=formatSeekHint(target);node.hidden=false;
      };
      const hideSeekHint=()=>{
        const node=host.querySelector?.('[data-pica-seek-hint]');
        if(node)node.hidden=true;
      };
      const clearProgress=()=>{
        clearTimeout(progressHold);progressHold=null;progressPress=null;hideSeekHint();
      };
      const restoreSpeed=()=>{
        clearTimeout(hold);hold=null;press=null;pinch=null;pointers.clear();lastTap=null;
        clearProgress();
        if(originalSpeed!==null){video.playbackRate=originalSpeed;originalSpeed=null;}
      };
      state.restoreSpeed=restoreSpeed;
      const showZoom=()=>{
        if(host===video || !host.appendChild)return;
        let indicator=host.querySelector('[data-pica-zoom]');
        if(!indicator){
          indicator=document.createElement('output');
          indicator.setAttribute('data-pica-zoom','');
          indicator.setAttribute('aria-hidden','true');
          host.appendChild(indicator);
        }
        indicator.textContent=Math.round(state.zoom*100)+'%';indicator.hidden=false;
        clearTimeout(state.zoomTimer);
        state.zoomTimer=setTimeout(()=>{indicator.hidden=true;},900);
      };
      state.setSpeed=value=>{
        if(originalSpeed!==null)originalSpeed=value;
        else video.playbackRate=value;
      };
      const controlTarget=e=>!!e.target?.closest?.('.plyr__controls,.plyr__control,button,input,a,[role="slider"]');
      const area=e=>{
        if(state.uiBlocked)return null;
        if(controlTarget(e))return null;
        const rect=host.getBoundingClientRect?.()||video.getBoundingClientRect();
        if(rect.width<=0 || rect.height<=0 || e.clientX<rect.left || e.clientX>rect.right ||
            e.clientY<rect.top || e.clientY>rect.bottom)return null;
        if(video.controls && e.clientY>rect.bottom-54)return null;
        if(state.fullscreen || document.fullscreenElement){
          const ratio=(e.clientX-rect.left)/rect.width;
          if(ratio<.2)return 'seek-back';
          if(ratio>=.8)return 'seek-forward';
          if(ratio>=.4 && ratio<.6)return 'center';
          return 'zoom';
        }
        return Math.min(2,Math.floor((e.clientX-rect.left)*3/rect.width));
      };
      const consume=e=>{e.preventDefault();e.stopImmediatePropagation();};
      const toggle=()=>{
        if(video.paused){state.suspended=false;video.play()?.catch(()=>{});}
        else video.pause();
      };
      const tap=(zone,x,y)=>{
        const now=Date.now();
        if(lastTap?.zone===zone && now-lastTap.time<=350){
          if(zone==='zoom'){
            state.toggleControls?.();
            state.zoom=state.zoom>1?1:1.5;state.panX=state.panY=0;state.applyZoom();showZoom();lastTap=null;
          }else if(zone==='center' || zone===1){
            state.toggleControls?.();
            const rect=host.getBoundingClientRect();
            const atButton=Math.abs(x-(rect.left+rect.width/2))<=44 &&
              Math.abs(y-(rect.top+rect.height/2))<=44;
            if(atButton)toggle();
            else{state.zoom=state.zoom>1?1:1.5;state.panX=state.panY=0;state.applyZoom();showZoom();}
            lastTap=null;
          }
          else if(zone==='seek-back' || zone==='seek-forward' || zone!==null){
            state.toggleControls?.();
            const duration=video.duration;
            const offset=zone==='seek-back' || zone===0?-10:10;
            if(Number.isFinite(duration) && duration>0){
              video.currentTime=Math.max(0,Math.min(duration,video.currentTime+offset));
              state.seekRevision=(state.seekRevision||0)+1;
            }
            lastTap={zone,time:now};
          }
        }else{
          lastTap={zone,time:now};
          state.toggleControls?.();
        }
      };
      const options={capture:true,passive:false};
      host.addEventListener('pointerdown',e=>{
        if(!state.uiBlocked && isSeekEvent(e)){
          consume(e);
          clearTimeout(progressHold);progressHold=null;
          const track=e.target.closest('.plyr__progress__container,.plyr__progress');
          const rect=track?.getBoundingClientRect?.() || host.getBoundingClientRect?.() || video.getBoundingClientRect?.();
          if(rect && rect.width>0){
            progressPress={id:e.pointerId,x:e.clientX,
              rect:{left:rect.left,width:rect.width},baseTime:video.currentTime||0,
              moved:false,held:false,absolute:false,target:null};
            host.setPointerCapture?.(e.pointerId);
            clearTimeout(state.controlsTimer);
            progressHold=setTimeout(()=>{
              progressHold=null;
              if(progressPress && !progressPress.moved)progressPress.held=true;
            },450);
          }
          return;
        }
        const zone=area(e);if(zone===null)return;
        consume(e);
        pointers.set(e.pointerId,{x:e.clientX,y:e.clientY});
        host.setPointerCapture?.(e.pointerId);
        if(pointers.size>1){
          clearTimeout(hold);hold=null;lastTap=null;
          if(originalSpeed!==null){video.playbackRate=originalSpeed;originalSpeed=null;}
          const points=[...pointers.values()];
          const distance=Math.hypot(points[1].x-points[0].x,points[1].y-points[0].y);
          pinch={distance:Math.max(distance,1),zoom:Math.max(state.zoom,1.5)};
          if(press){press.moved=true;press.held=false;press.holdTarget=null;press.holdMoved=false;}
          hideSeekHint();
          return;
        }
        if(press){restoreSpeed();pointers.set(e.pointerId,{x:e.clientX,y:e.clientY});return;}
        press={id:e.pointerId,zone,x:e.clientX,y:e.clientY,moved:false,held:false,
          panX:state.panX,panY:state.panY,holdBaseTime:null,holdMoved:false,holdTarget:null};
        if(zone!==1 && zone!=='center' && zone!=='zoom')hold=setTimeout(()=>{
          hold=null;if(!press || press.moved)return;
          press.held=true;lastTap=null;
          press.holdBaseTime=video.currentTime||0;
          press.holdMoved=false;press.holdTarget=null;
          originalSpeed=video.playbackRate;video.playbackRate=2;
        },450);
      },options);
      host.addEventListener('pointermove',e=>{
        if(progressPress && progressPress.id===e.pointerId){
          consume(e);
          const dx=e.clientX-progressPress.x;
          if(Math.abs(dx)>8){
            progressPress.moved=true;
            if(!progressPress.held){progressPress.absolute=true;clearTimeout(progressHold);progressHold=null;}
          }
          const duration=Number.isFinite(video.duration)?video.duration:0;
          if(duration<=0 || progressPress.rect.width<=0)return;
          let target=null;
          if(progressPress.held && progressPress.moved){
            target=clampTime(progressPress.baseTime + dx/progressPress.rect.width*duration);
          }else if(progressPress.absolute){
            target=clampTime((e.clientX-progressPress.rect.left)/progressPress.rect.width*duration);
          }
          if(target!==null){progressPress.target=target;showSeekHint(target);}
          return;
        }
        if(!pointers.has(e.pointerId))return;
        consume(e);
        pointers.set(e.pointerId,{x:e.clientX,y:e.clientY});
        if(pointers.size>1){
          const points=[...pointers.values()];
          if(!pinch){
            const distance=Math.hypot(points[1].x-points[0].x,points[1].y-points[0].y);
            pinch={distance:Math.max(distance,1),zoom:Math.max(state.zoom,1.5)};
          }
          const distance=Math.hypot(points[1].x-points[0].x,points[1].y-points[0].y);
          state.zoom=Math.max(1.5,Math.min(2.5,pinch.zoom*distance/pinch.distance));
          state.applyZoom();showZoom();
          if(press)press.moved=true;
          return;
        }
        if(!press || press.id!==e.pointerId)return;
        if(Math.hypot(e.clientX-press.x,e.clientY-press.y)>12){
          press.moved=true;lastTap=null;
          if(!press.held){
            clearTimeout(hold);hold=null;
            if(originalSpeed!==null){video.playbackRate=originalSpeed;originalSpeed=null;}
          }
        }
        if(press.held){
          const dx=e.clientX-press.x;
          if(Math.abs(dx)>8){
            const rect=host.getBoundingClientRect?.()||video.getBoundingClientRect();
            const duration=Number.isFinite(video.duration)?video.duration:0;
            if(rect && rect.width>0 && duration>0){
              const target=clampTime((press.holdBaseTime ?? video.currentTime) + dx/rect.width*duration);
              press.holdMoved=true;press.holdTarget=target;showSeekHint(target);
            }
          }
          return;
        }
        if(press.moved && state.zoom>1){
          state.panX=press.panX+e.clientX-press.x;state.panY=press.panY+e.clientY-press.y;
          state.applyZoom();
        }
      },options);
      host.addEventListener('pointerup',e=>{
        if(progressPress && progressPress.id===e.pointerId){
          consume(e);
          const completedPress=progressPress;
          clearTimeout(progressHold);progressHold=null;progressPress=null;
          const duration=Number.isFinite(video.duration)?video.duration:0;
          if(duration>0 && completedPress.rect.width>0){
            const dx=e.clientX-completedPress.x;
            let target=null;
            if(completedPress.held){
              if(Math.abs(dx)>8)target=clampTime(completedPress.baseTime + dx/completedPress.rect.width*duration);
            }else{
              target=clampTime((e.clientX-completedPress.rect.left)/completedPress.rect.width*duration);
            }
            if(target!==null && Math.abs(target-(video.currentTime||0))>0.05){
              video.currentTime=target;
              state.seekRevision=(state.seekRevision||0)+1;
            }
          }
          hideSeekHint();
          state.showControls?.();
          return;
        }
        if(!pointers.has(e.pointerId))return;
        consume(e);
        pointers.delete(e.pointerId);
        if(pinch){
          pinch=null;press=null;lastTap=null;clearTimeout(hold);hold=null;
          if(pointers.size===1){
            const [id,point]=[...pointers][0];
            press={id,x:point.x,y:point.y,moved:true,held:false,panX:state.panX,panY:state.panY};
          }
          return;
        }
        if(!press || press.id!==e.pointerId)return;
        const completed=press;
        clearTimeout(hold);hold=null;press=null;
        if(completed.held){
          const target=completed.holdTarget;
          if(target!==null && target!==undefined && Math.abs(target-(video.currentTime||0))>0.05){
            video.currentTime=target;
            state.seekRevision=(state.seekRevision||0)+1;
          }
          hideSeekHint();
        }
        if(originalSpeed!==null){video.playbackRate=originalSpeed;originalSpeed=null;}
        if(!completed.held && !completed.moved &&
            (completed.zone==='play-button' || area(e)===completed.zone))
          tap(completed.zone,e.clientX,e.clientY);
      },options);
      host.addEventListener('pointercancel',restoreSpeed,options);
      host.addEventListener('lostpointercapture',e=>{
        if(e.target===host && (pointers.has(e.pointerId) || progressPress?.id===e.pointerId))restoreSpeed();
      },options);
      for(const event of ['click','dblclick','contextmenu'])host.addEventListener(event,e=>{
        if(!state.uiBlocked && isSeekEvent(e)){consume(e);return;}
        if(!state.uiBlocked && e.target?.closest?.('.plyr__control--overlaid')){
          consume(e);
          if(event==='click' && (!state.overlayTap || Date.now()-state.overlayTap>350)){
            state.overlayTap=Date.now();toggle();
          }
          return;
        }
        if(area(e)!==null)consume(e);
      },options);
      host.addEventListener('click',e=>{if(!state.uiBlocked)e.stopPropagation();});
      window.addEventListener('blur',restoreSpeed);
      document.addEventListener('visibilitychange',()=>{if(document.hidden)restoreSpeed();});
    }
    const bar=host.querySelector?.('.plyr__controls');
    if(bar){
      const volume=bar.querySelector('.plyr__volume');
      const volumeRange=volume?.querySelector('input[type="range"]');
      if(volume){
        for(const [key,value]of Object.entries({
          display:'flex','flex-direction':'row','align-items':'center',
          'writing-mode':'horizontal-tb',position:'static',transform:'none'}))
          setStyle(volume,key,value);
      }
      if(volumeRange){
        volumeRange.removeAttribute('orient');
        for(const [key,value]of Object.entries({
          display:'block',width:'100%',height:'24px','min-height':'24px',
          'max-height':'24px','writing-mode':'horizontal-tb',
          '-webkit-appearance':'none',appearance:'none',
          position:'static',transform:'none','margin-left':'4px',flex:'1 1 0'}))
          setStyle(volumeRange,key,value);
      }
      const time=(kind,seconds)=>{
        let node=bar.querySelector('.plyr__time--'+kind);
        if(!node){
          node=document.createElement('div');
          node.className='plyr__controls__item plyr__time plyr__time--'+kind;
          node.setAttribute('data-pica-time',kind);bar.appendChild(node);
        }
        if(node.getAttribute('data-pica-time')){
          const value=Number.isFinite(seconds)?Math.max(0,Math.floor(seconds)):0;
          const parts=[Math.floor(value/60)%60,value%60].map(n=>String(n).padStart(2,'0'));
          if(value>=3600)parts.unshift(String(Math.floor(value/3600)));
          node.textContent=parts.join(':');
        }
        return node;
      };
      const current=time('current',video.currentTime);
      const duration=time('duration',video.duration);
      const progress=bar.querySelector('.plyr__progress__container')||
        bar.querySelector('.plyr__progress');
      let row=bar.querySelector('[data-pica-progress-row]');
      if(!row && current && progress){
        row=document.createElement('div');row.setAttribute('data-pica-progress-row','');
        row.className='plyr__controls__item';
        bar.insertBefore(row,bar.children?.[0]||null);
      }
      if(row)for(const node of [current,progress,duration])
        if(node && node!==row && !row.contains(node))row.appendChild(node);
    }
    const style=state.layoutStyle=document.createElement('style');
    style.textContent='html,body{margin:0!important;padding:0!important;width:100%!important;height:100%!important;background:#000!important;overflow:hidden!important}'+
      '.plyr{width:100%!important;height:100%!important;max-width:none!important;overflow:hidden!important;touch-action:none!important}video{width:100%!important;height:100%!important;object-fit:contain!important;transform-origin:center;touch-action:none!important}'+
      '.plyr__video-wrapper{width:100%!important;height:100%!important;padding:0!important;overflow:hidden!important}'+
      '.plyr__controls{box-sizing:border-box!important;width:100%!important;display:flex!important;flex-wrap:wrap!important;align-content:flex-end!important;justify-content:flex-start!important;gap:6px!important}.plyr__controls>[data-pica-progress-row],.plyr__controls>[data-pica-transport-row]{box-sizing:border-box!important;display:flex!important;width:100%!important;min-width:0!important;flex:0 0 100%!important;align-items:center!important;gap:6px!important;margin:0!important}.plyr__controls>[data-pica-progress-row]{order:0!important}.plyr__controls>[data-pica-transport-row]{order:1!important}.plyr__controls [data-pica-progress-row]>.plyr__time{display:block!important;flex:0 0 auto!important;margin:0!important;white-space:nowrap!important;font-variant-numeric:tabular-nums}.plyr__controls [data-pica-progress-row]>.plyr__time:before{content:none!important}.plyr__controls [data-pica-progress-row]>.plyr__progress__container,.plyr__controls [data-pica-progress-row]>.plyr__progress{order:0!important;flex:1 1 auto!important;width:auto!important;min-width:72px!important;margin:0!important}.plyr__controls [data-pica-transport-row]>.plyr__volume{display:flex!important;align-items:center!important;margin-left:8px!important;min-width:0!important;max-width:124px!important;flex:0 0 124px!important}.plyr__controls [data-pica-transport-row]>.plyr__control,[data-pica-transport-row]>.plyr__menu{flex-shrink:0!important}.plyr__controls>.plyr__progress__container,.plyr__controls>.plyr__progress{width:auto!important;min-width:0!important;margin:0!important}'+
      '.plyr__controls .plyr__volume input[type=range]{min-width:0!important;display:block!important;width:100%!important;flex:1 1 0!important;margin-left:4px!important}'+
      '.plyr__controls [data-pica-transport-row]>[data-pica-seek],.plyr__controls [data-pica-transport-row]>[data-plyr="play"],.plyr__controls [data-pica-transport-row]>[data-plyr="rewind"],.plyr__controls [data-pica-transport-row]>[data-plyr="fast-forward"]{box-sizing:border-box!important;width:34px!important;min-width:34px!important;flex:0 0 34px!important;margin:0!important}.plyr__controls .plyr__time{margin:0 4px!important}'+
      '.plyr[data-pica-controls="hidden"] .plyr__controls{opacity:0!important;pointer-events:none!important}'+
      '[data-pica-zoom],[data-pica-seek-hint]{position:absolute!important;top:16px!important;left:50%!important;transform:translateX(-50%)!important;z-index:4!important;pointer-events:none!important;color:#fff!important;background:rgba(0,0,0,.75)!important;border:1px solid rgba(255,255,255,.25)!important;border-radius:4px!important;padding:4px 8px!important;font-size:14px!important;line-height:20px!important;font-weight:600!important;font-variant-numeric:tabular-nums;white-space:nowrap!important}[data-pica-zoom][hidden],[data-pica-seek-hint][hidden]{display:none!important}'+
      '@media(max-width:480px){.plyr__controls{padding:10px 8px!important;gap:5px!important}.plyr__controls .plyr__control{padding:7px!important}.plyr__controls .plyr__control svg{width:18px;height:18px}.plyr__controls>[data-pica-progress-row]{gap:4px!important}.plyr__controls [data-pica-transport-row]>.plyr__volume{max-width:94px!important;flex-basis:94px!important}.plyr__controls .plyr__time{font-size:12px!important}}'+
      '@media(max-width:340px){.plyr__controls{gap:3px!important;padding-left:4px!important;padding-right:4px!important}.plyr__controls [data-pica-transport-row]>.plyr__volume{max-width:82px!important;flex-basis:82px!important;margin-left:4px!important}.plyr__controls [data-pica-progress-row]>.plyr__progress__container,.plyr__controls [data-pica-progress-row]>.plyr__progress{min-width:110px!important}.plyr__controls .plyr__time{font-size:10px!important;margin-left:2px!important;margin-right:2px!important}.plyr__controls [data-pica-transport-row]>[data-pica-seek],.plyr__controls [data-pica-transport-row]>[data-plyr="play"],.plyr__controls [data-pica-transport-row]>[data-plyr="rewind"],.plyr__controls [data-pica-transport-row]>[data-plyr="fast-forward"]{width:30px!important;min-width:30px!important;flex-basis:30px!important}}';
    document.head.appendChild(style);
    if(bar)for(const [name,offset,icon,label]of [
      ['rewind',-10,'rewind','后退 10 秒'],['fast-forward',10,'fast-forward','前进 10 秒']]){
      if(bar.querySelector(`[data-plyr="${name}"],[data-pica-seek="${offset}"]`))continue;
      const button=document.createElement('button');button.type='button';button.className='plyr__control';
      button.setAttribute('data-pica-seek',String(offset));button.setAttribute('aria-label',label);button.title=label;
      const existingUse=bar.querySelector('svg use');
      const reference=existingUse?.getAttribute('href') || existingUse?.getAttribute('xlink:href') || '#plyr-play';
      const prefix=reference.slice(0,reference.lastIndexOf('#')+1) || '#';
      const svg=document.createElementNS('http://www.w3.org/2000/svg','svg');svg.setAttribute('aria-hidden','true');
      const use=document.createElementNS('http://www.w3.org/2000/svg','use');use.setAttribute('href',prefix+'plyr-'+icon);
      svg.appendChild(use);button.appendChild(svg);
      button.addEventListener('click',e=>{e.stopPropagation();
        if(Number.isFinite(video.duration)&&video.duration>0){video.currentTime=Math.max(0,Math.min(video.duration,video.currentTime+offset));state.seekRevision=(state.seekRevision||0)+1;}});
      const mute=bar.querySelector('[data-plyr="mute"]');
      bar.insertBefore(button,[...bar.children].find(child=>child===mute || child.contains(mute)) || null);
    }
    if(bar){
      const rewind=bar.querySelector('[data-pica-seek="-10"],[data-plyr="rewind"]');
      const play=bar.querySelector('[data-plyr="play"]');
      const forward=bar.querySelector('[data-pica-seek="10"],[data-plyr="fast-forward"]');
      const rightControls=[
        bar.querySelector('.plyr__menu,[data-plyr="settings"]'),
        bar.querySelector('[data-plyr="fullscreen"]'),
      ].filter((node,index,nodes)=>node && nodes.indexOf(node)===index);
      const progressRow=bar.querySelector('[data-pica-progress-row]');
      const volumeControl=bar.querySelector('.plyr__volume');
      let transportRow=bar.querySelector('[data-pica-transport-row]');
      if(!transportRow){
        transportRow=document.createElement('div');
        transportRow.setAttribute('data-pica-transport-row','');
        transportRow.className='plyr__controls__item';
      }
      if(progressRow){
        bar.insertBefore(progressRow,bar.firstChild||null);
      }
      const ordered=[rewind,play,forward,volumeControl,...[...transportRow.children],...[...bar.children]]
        .filter((node,index,nodes)=>node && node!==progressRow && node!==transportRow &&
          nodes.indexOf(node)===index);
      for(const node of ordered)transportRow.appendChild(node);
      bar.appendChild(transportRow);
      const transportRightControls=rightControls
        .map(control=>transportRow.contains(control)?control:null)
        .filter((node,index,nodes)=>node && nodes.indexOf(node)===index);
      if(transportRightControls.length){
        setStyle(transportRightControls[0],'margin-left','auto');
        for(const control of transportRightControls)setStyle(control,'flex-shrink','0');
      }
    }
    state.applyZoom();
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
  state.syncUi=()=>{
    const next=window.__picaMissAvDocumentState();
    state.uiBlocked=!!(next.pending || next.foreign || next.challenge || next.error || next.widget);
    if(state.uiBlocked){state.restoreUi();state.restoreSpeed?.();return;}
    const currentHost=video.closest('.plyr')||video.parentElement||video;
    const currentBar=currentHost?.querySelector?.('.plyr__controls');
    if(state.uiReady && state.uiHost===currentHost && state.layoutStyle &&
        state.layoutStyle.isConnected!==false && currentBar &&
        currentBar.querySelector('[data-pica-progress-row]') &&
        currentBar.querySelector('[data-pica-transport-row]')){
      state.applyZoom();
      if(!state.played && !state.suspended && (video.readyState>=2 || engine?.levels?.length)){
        state.played=true;
        const pending=video.play();pending?.catch(()=>{});
      }
      return;
    }
    setupUi();
  };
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
})''' +
    '($muted,$volume)';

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
  if(command==='fullscreen'){
    window.__picaMissAvFullscreen=value===true;
    if(state){state.fullscreen=value===true;if(!value){state.zoom=1;state.panX=state.panY=0;state.applyZoom?.();}}
    return true;
  }
  if(command==='color' && /^#[0-9a-f]{6}$/i.test(value)){
    document.documentElement.style.setProperty('--plyr-color-main',value);return true;
  }
  const video=state?.video||document.querySelector('video.player');
  if(!video)return false;
  if(command==='seek'||command==='seekTo'){
    const duration=Number.isFinite(video.duration)?video.duration:0;
    if(!Number.isFinite(value)||duration<=0)return false;
    video.currentTime=Math.max(0,Math.min(duration,
      command==='seekTo'?value:video.currentTime+value));
    return true;
  }
  if(command==='audio' && state?.setAudio){
    state.setAudio(value.muted,value.volume);return true;
  }
  if(command==='speed'){
    if(![0.5,0.75,1,1.25,1.5,1.75,2].includes(value))return false;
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
