import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const source = readFileSync(new URL('../lib/network/missav/browser_scripts.dart', import.meta.url), 'utf8');
const script = (name) => {
  if (name === 'missAvPlayerBootstrap') {
    const body = source.match(/String missAvPlayerBootstrap[\s\S]*?=>\s*_missAvDocumentGuard\s*\+\s*r'''([\s\S]*?)'''\s*\+\s*'\(\$muted,\$volume\)';/);
    assert.ok(body, 'missing missAvPlayerBootstrap');
    return script('_missAvDocumentGuard') + body[1] + '(false,1)';
  }
  const match = source.match(new RegExp(`const ${name} =\\s*(?:(\\w+)\\s*\\+\\s*)?r'''([\\s\\S]*?)''';`));
  assert.ok(match, `missing ${name}`);
  return (match[1] ? script(match[1]) : '') + match[2];
};
const handlers = new Map();
const gestureHandlers = new Map(), windowHandlers = new Map(), documentHandlers = new Map();
let clock = 1000, timerId = 0;
let hostRegistrations = 0, uiHost;
const timers = new Map();
const advance = (milliseconds) => {
  clock += milliseconds;
  for (const [id, timer] of [...timers]) {
    if (timer.at <= clock) { timers.delete(id); timer.callback(); }
  }
};
const video = {
  style: {},
  readyState: 1,
  controls: false,
  src: '',
  currentTime: 30,
  duration: 600,
  playbackRate: 1,
  videoWidth: 1280,
  videoHeight: 720,
  paused: false,
  closest: () => null,
  addEventListener() {},
  canPlayType: () => '',
  playCalls: 0,
  pauseCalls: 0,
  play() { this.paused = false; this.playCalls++; return Promise.reject(new Error('autoplay denied')); },
  pause() { this.paused = true; this.pauseCalls++; },
  getBoundingClientRect: () => ({left: 10, right: 910, top: 20, bottom: 520, width: 900, height: 500}),
};
video.closest = (selector) => selector === '.plyr' ? uiHost : null;
const makeElement = tag => ({
  tagName: tag.toUpperCase(), attributes: new Map(), children: [], listeners: new Map(),
  style: (() => {
    const properties = new Map();
    return {
      setProperty(name, value, priority = '') {properties.set(name, {value, priority});},
      getPropertyValue(name) {return properties.get(name)?.value || '';},
      getPropertyPriority(name) {return properties.get(name)?.priority || '';},
      removeProperty(name) {properties.delete(name);},
    };
  })(),
  setAttribute(name, value) {this.attributes.set(name, value);},
  getAttribute(name) {return this.attributes.get(name) ?? null;},
  removeAttribute(name) {this.attributes.delete(name);},
  appendChild(child) {this.insertBefore(child, null);},
  insertBefore(child, reference) {
    if (child === reference) return;
    if (child.parentElement) {
      const old = child.parentElement.children;
      old.splice(old.indexOf(child), 1);
    }
    const index = reference === null ? this.children.length : this.children.indexOf(reference);
    assert.notEqual(index, -1, 'the insertion target must be a direct child');
    this.children.splice(index, 0, child); child.parentElement = this;
  },
  get nextSibling() {
    const siblings = this.parentElement?.children || [];
    return siblings[siblings.indexOf(this) + 1] || null;
  },
  querySelector(selector) {
    const matches = node => selector.split(',').some(part => {
      const attr = part.match(/^\[([^=\]]+)(?:="([^"]*)")?\]$/);
      if (attr) return node.attributes.has(attr[1]) && (attr[2] === undefined || node.getAttribute(attr[1]) === attr[2]);
      const inputType = part.match(/^input\[type="([^"]+)"\]$/);
      if (inputType) return node.tagName === 'INPUT' && node.getAttribute('type') === inputType[1];
      return part.startsWith('.') && (node.className || '').split(' ').includes(part.slice(1));
    });
    for (const child of this.children) {
      if (matches(child)) return child;
      const nested = child.querySelector(selector);
      if (nested) return nested;
    }
    return null;
  },
  contains(child) {return child === this || this.children.some(node => node.contains(child));},
  addEventListener(name, callback) {this.listeners.set(name, callback);},
  remove() {},
});
const host = {
  ...makeElement('div'),
  getBoundingClientRect: () => video.getBoundingClientRect(),
  dataset: {},
  addEventListener(name, callback, options) {
    if (!options?.capture) return;
    hostRegistrations++;
    gestureHandlers.set(name, callback);
    if (['click', 'dblclick', 'pointerdown', 'pointerup'].includes(name))
      assert.equal(options.capture, true, `${name} must run before Plyr's handlers`);
  },
};
uiHost = host;
const engine = {
  url: null,
  media: null,
  levels: [{ height: 720 }, { height: 480 }],
  loadCalls: [],
  attachCalls: [],
  startCalls: 0,
  recoverCalls: 0,
  on(name, callback) { handlers.set(name, callback); },
  loadSource(url) { this.url = url; this.loadCalls.push(url); },
  attachMedia(media) { this.media = media; this.attachCalls.push(media); },
  startLoad() { this.startCalls++; },
  recoverMediaError() { this.recoverCalls++; },
};
class Hls {}
Hls.Events = { ERROR: 'error', MANIFEST_PARSED: 'manifest' };
Hls.ErrorTypes = { NETWORK_ERROR: 'networkError', MEDIA_ERROR: 'mediaError' };
class Plyr {
  constructor(media, config) { this.media = media; this.config = config; }
}
const context = {
  location: { origin: 'https://missav.ai', href: 'https://missav.ai/cn/ssis-001' },
  document: {
    title: 'MissAV',
    readyState: 'complete',
    head: { appendChild() {} },
    createElement: makeElement,
    querySelector: (selector) => selector === 'video.player' ? video : null,
    querySelectorAll: () => [],
    addEventListener(name, callback) { documentHandlers.set(name, callback); },
  },
  window: { hls: engine, addEventListener(name, callback) { windowHandlers.set(name, callback); } },
  Date: { now: () => clock },
  setTimeout(callback, delay) { const id = ++timerId; timers.set(id, {callback, at: clock + delay}); return id; },
  clearTimeout(id) { timers.delete(id); },
  Hls,
  Plyr,
  hls: engine,
  URL,
  Set,
};
context.window.window = context.window;
context.window.open = undefined;
context.window.player = null;
context.source = undefined;

const evaluate = (name) => JSON.parse(vm.runInNewContext(script(name), context));
const browseContext = {
  location: { origin: 'https://missav.ai', href: 'https://missav.ai/dm26/en/search/sample' },
  document: { title: 'MissAV', readyState: 'complete', querySelectorAll: () => [] },
  window: {},
  URL,
  getComputedStyle: () => ({ visibility: 'visible' }),
};
assert.deepEqual(JSON.parse(vm.runInNewContext(script('missAvBrowseSnapshot'), {
  ...browseContext,
  location: { origin: 'https://other.example', href: 'https://other.example/' },
})).foreign, true);
for (const name of ['missAvBrowseSnapshot', 'missAvPlayerBootstrap']) {
  const read = (overrides) => JSON.parse(vm.runInNewContext(script(name), {
    ...browseContext, ...overrides,
  }));
  assert.equal(read({location: {origin: 'null', href: 'about:blank'}}).pending, true,
    `${name}: initial blank document is not a foreign redirect`);
  assert.equal(read({document: {...browseContext.document, readyState: 'loading'}}).pending, true);
  const failed = read({location: {origin: 'null', href: 'chrome-error://chromewebdata/'}});
  assert.equal(failed.error, 'Page load failed');
  assert.notEqual(failed.foreign, true);
  const stage = {
    textContent: '', getClientRects: () => [{}],
  };
  const documentWithStage = {
    ...browseContext.document,
    querySelector: () => null,
    querySelectorAll: (selector) => selector.includes('#challenge-stage') ? [stage] : [],
  };
  assert.notEqual(read({document: documentWithStage}).challenge, true,
    `${name}: an empty leftover challenge container is not a challenge`);
  stage.textContent = 'Verifying you are human';
  assert.equal(read({document: documentWithStage}).challenge, true);
  assert.equal(read({document: {...browseContext.document, title: ' Just a moment... '}}).challenge, true);
}
const emptySnapshot = JSON.parse(vm.runInNewContext(script('missAvBrowseSnapshot'), browseContext));
assert.equal(emptySnapshot.url, browseContext.location.href);
assert.equal(emptySnapshot.cards, 0);
assert.equal(emptySnapshot.more, false);

const cardAttrs = {};
const thumbnailAttrs = {};
const clonedThumbnail = {setAttribute: (name, value) => { thumbnailAttrs[name] = value; }};
let templatePreview = false;
const previewVideo = {
  getAttribute: (name) => ({'data-src': 'https://cdn.example/preview.gif'}[name] || null),
  querySelector: () => null,
};
const clonedCard = {
  setAttribute: (name, value) => { cardAttrs[name] = value; },
  querySelectorAll: (selector) => selector === '.thumbnail.group' ? [clonedThumbnail] : [],
  get outerHTML() { return `<article data-pica-preview="${cardAttrs['data-pica-preview']}"></article>`; },
};
const cardLink = {pathname: '/en/ssis-001'};
const cardParent = {
  querySelectorAll: (selector) => selector === 'a[href]' ? [cardLink] :
    selector === 'template' && templatePreview ? [{content: {querySelector: () => previewVideo}}] : [],
  querySelector: () => templatePreview ? null : previewVideo,
  cloneNode: () => clonedCard,
};
const previewSnapshot = JSON.parse(vm.runInNewContext(script('missAvBrowseSnapshot'), {
  ...browseContext,
  document: {
    ...browseContext.document,
    querySelectorAll: (selector) => {
      if (selector === '.thumbnail.group') return [{parentElement: cardParent}];
      if (selector === 'a[href]') return [{href: 'https://missav.ai/dm26/en/search/sample?page=2'}];
      return [];
    },
  },
}));
assert.equal(cardAttrs['data-pica-preview'], 'https://cdn.example/preview.gif');
assert.match(previewSnapshot.html, /data-pica-preview=/,
  'snapshot preserves only the dynamic preview URL before removing video nodes');
assert.equal(thumbnailAttrs['data-pica-preview'], 'https://cdn.example/preview.gif',
  'the thumbnail must retain its preview when Dart selects its immediate parent');
templatePreview = true;
delete cardAttrs['data-pica-preview'];
delete thumbnailAttrs['data-pica-preview'];
vm.runInNewContext(script('missAvBrowseSnapshot'), {
  ...browseContext,
  document: {
    ...browseContext.document,
    querySelectorAll: (selector) => selector === '.thumbnail.group' ? [{parentElement: cardParent}] : [],
  },
});
assert.equal(thumbnailAttrs['data-pica-preview'], 'https://cdn.example/preview.gif',
  'hover-only videos inside Alpine templates must retain a preview before template removal');

const titleLink = {
  pathname: '/cn/first-001',
  textContent: 'First recommendation title',
  getAttribute: name => name === 'href' ? '/cn/first-001' : null,
};
const thumbnailLink = {
  pathname: '/cn/first-001',
  textContent: '',
  getAttribute: name => name === 'href' ? '/cn/first-001' : null,
};
const nestedLinks = [thumbnailLink];
const thumbnail = {parentElement: null,
  querySelectorAll: selector => selector === 'a[href]' ? nestedLinks : [],
};
const thumbWrap = {parentElement: null,
  querySelectorAll: selector => selector === 'a[href]' ? nestedLinks : [],
  querySelector: selector => selector === 'video' ? previewVideo : null,
  cloneNode: () => ({
    setAttribute() {},
    querySelectorAll: () => [],
    get outerHTML() { return '<article>First recommendation title</article>'; },
  }),
};
const recommendationCard = {
  querySelectorAll: selector => selector === '.thumbnail.group' ? [thumbnail] :
    selector === 'a[href]' ? [...nestedLinks, titleLink] : [],
  querySelector: selector => selector === 'video' ? previewVideo : null,
  cloneNode: () => ({
    setAttribute() {},
    querySelectorAll: () => [],
    get outerHTML() { return '<article>First recommendation title</article>'; },
  }),
};
thumbnail.parentElement = thumbWrap;
thumbWrap.parentElement = recommendationCard;
const titledSnapshot = JSON.parse(vm.runInNewContext(script('missAvBrowseSnapshot'), {
  ...browseContext,
  document: {
    ...browseContext.document,
    querySelectorAll: selector => selector === '.thumbnail.group' ? [thumbnail] : [],
  },
}));
assert.match(titledSnapshot.html, /First recommendation title/,
  'a detail recommendation snapshot must include the title sibling outside its thumbnail');

for (const name of ['missAvBrowseSnapshot', 'missAvPlayerBootstrap']) {
  const gateway = JSON.parse(vm.runInNewContext(script(name), {
    ...browseContext,
    document: {...browseContext.document, title: 'missav.ai | 502: Bad gateway',
      body: {innerText: 'Bad gateway Error code 502 Browser Working Cloudflare Working Host Error'}},
    performance: {getEntriesByType: () => [{responseStatus: 502}]},
  }));
  assert.equal(gateway.error, 'HTTP 502', `${name}: gateway errors must not become CF prompts or timeouts`);
  assert.notEqual(gateway.challenge, true);
  const unavailableStatus = JSON.parse(vm.runInNewContext(script(name), {
    ...browseContext,
    document: {...browseContext.document, title: 'missav.ai | 502: Bad gateway'},
    performance: {getEntriesByType: () => [{responseStatus: 0}]},
  }));
  assert.equal(unavailableStatus.error, 'HTTP 502', `${name}: older WebView status fallback`);
}

const unrelatedLoading = JSON.parse(vm.runInNewContext(script('missAvBrowseSnapshot'), {
  ...browseContext,
  document: {...browseContext.document,
    querySelectorAll: selector => selector === '[x-data]' ? [{}] : []},
  window: {Alpine: {$data: () => ({loadingAdvertisement: true})}},
}));
assert.equal(unrelatedLoading.loading, false, 'unrelated Alpine loaders are not video-list loading');

let loginClicks = 0;
const loginButton = {textContent: '登录', attributes: [],
  getClientRects: () => [{}], click: () => loginClicks++};
const loginContext = {...browseContext, window: {}, document: {
  ...browseContext.document,
  querySelectorAll: (selector) => selector === 'button,a' ? [loginButton] : [],
}};
const authScript = script('missAvAuthenticated');
const userContext = {...browseContext, window: {Alpine: {$data: () => ({user: {id: '123', name: null}})}},
  document: {...browseContext.document, querySelectorAll: selector => selector === '[x-data]' ? [{}] : []}};
assert.equal(vm.runInNewContext(authScript, userContext), true,
  'authenticated Alpine user is detected even when the account menu is closed');
assert.equal(vm.runInNewContext(authScript, {...userContext,
  window: {Alpine: {$data: () => ({user: {name: null}})}}}), true,
  'the observed unnamed user object is still an authenticated account');
assert.equal(vm.runInNewContext(authScript, {...userContext,
  window: {Alpine: {$data: () => ({user: null})}}}), false,
  'an anonymous null user must not complete login');
const logoutButton = {textContent: '退出登录', attributes: [{name: '@click', value: 'logout()'}],
  getClientRects: () => [{}], getAttribute: () => '', tagName: 'BUTTON'};
assert.equal(vm.runInNewContext(authScript, {...browseContext,
  document: {...browseContext.document, querySelectorAll: selector => selector.includes('button') ? [logoutButton] : []}}), true,
  'visible button-based logout is an authenticated account signal');
assert.equal(vm.runInNewContext(authScript, {...userContext,
  document: {...userContext.document, title: 'Just a moment...'}}), false,
  'challenge documents never complete an account login');
assert.equal(vm.runInNewContext(authScript, {...browseContext,
  document: {...browseContext.document, querySelectorAll: selector => selector.includes('logout')
    ? [{...logoutButton, getClientRects: () => []}] : []}}), false,
  'hidden anonymous template controls are not proof of login');
assert.equal(vm.runInNewContext(script('missAvOpenLogin'), loginContext), true);
assert.equal(vm.runInNewContext(script('missAvOpenLogin'), loginContext), true);
assert.equal(loginClicks, 1, 'must open the native modal only once');
assert.equal(vm.runInNewContext(script('missAvOpenLogin'), {
  ...loginContext, window: {}, location: {origin: 'https://other.example'},
}), false);

const probeAccount = (fetch, overrides = {}) => vm.runInNewContext(
  `(async () => {${script('missAvAccountProbe')}})()`, {
    ...browseContext,
    document: {...browseContext.document, querySelector: () => null},
    performance: {getEntriesByType: () => [{responseStatus: 200}]},
    fetch, AbortController, setTimeout, clearTimeout,
    ...overrides,
  });
for (const user of [{name: null}, null]) {
  const state = await probeAccount(async (path, options) => {
    assert.equal(path, '/api/actresses/1016525/view');
    assert.equal(options.credentials, 'same-origin');
    return {ok: true, status: 200, url: 'https://missav.ai'+path,
      json: async () => ({user})};
  });
  assert.equal(state.authenticated, user !== null);
}
for (const status of [403, 419, 502]) {
  const state = await probeAccount(async () => ({ok: false, status,
    url: 'https://missav.ai/api/actresses/1016525/view'}));
  assert.equal(state.authenticated, null, 'transient failures are not logout');
}
const expiredAccount = await probeAccount(async () => ({ok: false, status: 401,
  url: 'https://missav.ai/api/actresses/1016525/view'}));
assert.equal(expiredAccount.authenticated, false);
for (const overrides of [
  {location: {origin: 'https://other.test', href: 'https://other.test'}},
  {document: {...browseContext.document, title: 'Just a moment...'}},
]) {
  const state = await probeAccount(() => assert.fail('must not probe invalid documents'), overrides);
  assert.equal(state.authenticated, null);
}
const discoveredProbe = await probeAccount(async path => {
  assert.equal(path, '/api/items/fixture-123/view');
  return {ok: true, status: 200, url: 'https://missav.ai'+path,
    json: async () => ({user: {name: null}})};
}, {document: {...browseContext.document, querySelector: () => null,
  querySelectorAll: () => [{getAttribute: name => name === 'x-init'
    ? "axios.get('/api/items/fixture-123/view')" : ''}]}});
assert.equal(discoveredProbe.authenticated, true);

let recommendationScrolls = 0, hiddenVideoPauses = 0;
const recommendationOwner = {scrollIntoView: options => {
  assert.equal(options.block, 'start');
  recommendationScrolls++;
}};
const recommendationContext = {
  ...browseContext,
  window: {Alpine: {$data: () => ({numberNextRecommsCalls: 2, loadMore() {}})}},
  document: {...browseContext.document,
    querySelectorAll: selector => selector === '[x-data]' ? [recommendationOwner] : [],
    querySelector: selector => selector === 'video.player'
      ? {pause: () => hiddenVideoPauses++} : null,
  },
};
const recommendationScript = script('missAvPrepareRecommendations');
assert.equal(vm.runInNewContext(recommendationScript, recommendationContext), true);
assert.equal(vm.runInNewContext(recommendationScript, recommendationContext), true);
assert.equal(recommendationScrolls, 1, 'polling must not repeatedly reset lazy-list scroll');
assert.equal(hiddenVideoPauses, 1, 'the hidden detail must not start its feature video');
assert.equal(vm.runInNewContext(recommendationScript, {
  ...recommendationContext, window: {},
  location: {origin: 'https://other.test'},
}), false);
assert.equal(vm.runInNewContext(recommendationScript, {
  ...recommendationContext, window: {},
  document: {...recommendationContext.document, readyState: 'loading'},
}), false);
assert.equal(vm.runInNewContext(recommendationScript, {
  ...browseContext, document: {...browseContext.document, querySelector: () => null},
}), false, 'missing recommendations remain retryable while the SDK initializes');

let sameDetailLoads = 0;
const detailData = {numberNextRecommsCalls: 2, loading: false,
  loadMore(index) {assert.equal(index, 0); sameDetailLoads++;}};
const unrelatedOwner = {getAttribute: () => 'otherList', querySelector: () => null};
const detailOwner = {getAttribute: () => 'recommendations',
  querySelector: () => null, querySelectorAll: () => [], scrollIntoView() {}};
const sameDetailContext = {...browseContext, Date: {now: () => clock},
  window: {Alpine: {$data: owner => owner === detailOwner ? detailData :
    {loadMore() {assert.fail('must not trigger an unrelated list');}}}},
  document: {...browseContext.document, querySelector: () => null,
    querySelectorAll: selector => selector === '[x-data]' ? [unrelatedOwner, detailOwner] : []},
};
assert.equal(vm.runInNewContext(recommendationScript, sameDetailContext), true);
assert.equal(sameDetailContext.window.__picaMissAvRecommendationHost, detailOwner);
advance(3000);
assert.equal(vm.runInNewContext(recommendationScript, sameDetailContext), true);
assert.equal(sameDetailLoads, 1, 'a stalled intersection triggers the current detail owner once');
vm.runInNewContext(recommendationScript, sameDetailContext);
assert.equal(sameDetailLoads, 1);
assert.equal(vm.runInNewContext(script('missAvBrowseMore'), sameDetailContext), true);
assert.equal(sameDetailLoads, 2, 'load-more must use the same detail recommendation owner');
detailData.numberNextRecommsCalls = 0;
const exhaustedDetail = JSON.parse(vm.runInNewContext(script('missAvBrowseSnapshot'), sameDetailContext));
assert.equal(exhaustedDetail.hasListHost, true);
assert.equal(exhaustedDetail.more, false, 'the detail owner controls exhaustion, not unrelated loaders');
detailData.numberNextRecommsCalls = [0, 0];
assert.equal(JSON.parse(vm.runInNewContext(script('missAvBrowseSnapshot'), sameDetailContext)).more, false);
detailData.numberNextRecommsCalls = [0, 1];
assert.equal(JSON.parse(vm.runInNewContext(script('missAvBrowseSnapshot'), sameDetailContext)).more, true);
const unrelatedContext = {...sameDetailContext, window: {Alpine: sameDetailContext.window.Alpine},
  document: {...sameDetailContext.document,
    querySelectorAll: selector => selector === '[x-data]' ? [unrelatedOwner] : []}};
assert.equal(vm.runInNewContext(recommendationScript, unrelatedContext), false);
assert.equal(JSON.parse(vm.runInNewContext(script('missAvBrowseSnapshot'), unrelatedContext)).hasListHost, false);
assert.equal(vm.runInNewContext(script('missAvBrowseMore'), unrelatedContext), false,
  'a missing recommendation host must not fall back to unrelated loaders');
const moreButton = {attributes: [{name: '@click', value: 'loadMore(0)'}], getClientRects: () => [{}]};
assert.equal(JSON.parse(vm.runInNewContext(script('missAvBrowseSnapshot'), {...browseContext,
  window: {}, document: {...browseContext.document,
    querySelectorAll: selector => selector === 'button,a' ? [moreButton] : []}})).more, true,
  'ordinary list pages retain button-based pagination without an Alpine owner');

assert.deepEqual(evaluate('missAvPlayerBootstrap'), { ready: false });
assert.equal(engine.loadCalls.length, 0, 'must wait for source to exist');

context.source = 'https://c.surrit.com/asset/playlist.m3u8';
const lateLibraryContext = {...context, window: {}, hls: undefined, Hls: undefined};
const waiting = JSON.parse(vm.runInNewContext(script('missAvPlayerBootstrap'), lateLibraryContext));
assert.equal(waiting.waiting, 'hls');
assert.equal(lateLibraryContext.window.__picaMissAvPlayer, undefined,
  'must not permanently mark an asynchronously loaded HLS library as unavailable');
lateLibraryContext.window.hls = engine;
lateLibraryContext.hls = engine;
lateLibraryContext.Hls = Hls;
assert.equal(JSON.parse(vm.runInNewContext(script('missAvPlayerBootstrap'), lateLibraryContext)).initialized, true);
engine.url = null;
engine.media = null;
engine.loadCalls.length = 0;
engine.attachCalls.length = 0;
video.playCalls = 0;
const initialized = evaluate('missAvPlayerBootstrap');
assert.equal(initialized.initialized, true);
assert.deepEqual(initialized.qualities, [480, 720]);
assert.equal(context.window.player.config.hideControls, false,
  'Plyr must leave auto-hide timing to the shared 15-second control timer');
assert.deepEqual(engine.loadCalls, [context.source]);
assert.deepEqual(engine.attachCalls, [video]);
assert.equal(evaluate('missAvPlayerBootstrap').initialized, true);
assert.equal(engine.loadCalls.length, 1, 'initialization must be idempotent');
assert.equal(initialized.ready, false, 'metadata alone is not playable media');

const control = (command, value) => vm.runInNewContext(
  `(${script('missAvPlayerControl')})(${JSON.stringify(command)},${JSON.stringify(value)})`,
  context,
);
assert.equal(control('speed', 1.5), true);
assert.equal(video.playbackRate, 1.5);
assert.equal(control('seek', -100), true);
assert.equal(video.currentTime, 0);
assert.equal(control('seek', 1000), true);
assert.equal(video.currentTime, video.duration);
assert.equal(control('seekTo', 120), true);
assert.equal(video.currentTime, 120, 'resume uses an absolute position, not an old probe offset');
assert.equal(control('seekTo', 0), true);
assert.equal(video.currentTime, 0, 'start over must actually seek to the beginning');
assert.equal(control('speed', 10), false);
assert.equal(control('quality', 480), true);
assert.equal(engine.currentLevel, 1);
assert.equal(control('quality', 0), true);
assert.equal(engine.currentLevel, -1);
assert.ok(video.controls || context.window.player?.media === video,
  'playback controls are reachable before the file downloads');
video.readyState = 2;
assert.equal(evaluate('missAvPlayerBootstrap').ready, true,
  'one playable frame is sufficient, not a complete HLS download');
video.readyState = 1;

handlers.get('manifest')();
await new Promise((resolve) => setImmediate(resolve));
assert.equal(video.playCalls, 1);
assert.equal(evaluate('missAvPlayerBootstrap').error, null, 'autoplay denial is recoverable');

handlers.get('error')(null, { fatal: true, type: Hls.ErrorTypes.NETWORK_ERROR });
assert.equal(engine.startCalls, 1, 'HLS network recovery is bounded');
assert.equal(evaluate('missAvPlayerBootstrap').error, null);
handlers.get('error')(null, { fatal: true, type: Hls.ErrorTypes.MEDIA_ERROR });
assert.equal(engine.recoverCalls, 1);

handlers.get('error')(null, { fatal: true });
assert.equal(evaluate('missAvPlayerBootstrap').error, 'HLS playback failed');
assert.equal(vm.runInNewContext(script('missAvPausePlayback'), context), true);
assert.equal(video.pauseCalls, 1);
assert.equal(context.window.__picaMissAvPlayer.suspended, true);

const event = (x, overrides = {}) => ({
  target: video, pointerId: 1, isPrimary: true, clientX: x, clientY: 270,
  prevented: false, stopped: false,
  preventDefault() { this.prevented = true; },
  stopImmediatePropagation() { this.stopped = true; },
  stopPropagation() { this.stopped = true; }, ...overrides,
});
const press = (x, overrides = {}) => gestureHandlers.get('pointerdown')(event(x, overrides));
const release = (x, overrides = {}) => gestureHandlers.get('pointerup')(event(x, overrides));
const tap = (x) => { press(x); advance(25); release(x); advance(100); };
const resetGestures = () => context.window.__picaMissAvPlayer.restoreSpeed();
assert.equal(host.querySelector('[data-pica-playback-toggle]'), null,
  'the page must not add a playback icon beside Plyr controls');
video.currentTime = 30;
resetGestures();
tap(810);
assert.equal(video.currentTime, 30, 'one tap does not seek');
const seeksBeforeTapSequence = evaluate('missAvPlayerBootstrap').seekRevision;
for (let i = 1; i < 10; i++) tap(810);
assert.equal(video.currentTime, 120, 'ten consecutive right taps seek forward 90 seconds');
assert.equal(evaluate('missAvPlayerBootstrap').seekRevision, seeksBeforeTapSequence + 9);
resetGestures();
tap(110); tap(110);
assert.equal(video.currentTime, 110);
resetGestures(); video.currentTime = 5;
tap(110); tap(110); tap(110);
assert.equal(video.currentTime, 0, 'left seek clamps to zero');
resetGestures(); video.currentTime = 595;
tap(810); tap(810); tap(810);
assert.equal(video.currentTime, 600, 'right seek clamps to duration');
resetGestures(); video.currentTime = 30;
tap(810); advance(400); tap(810);
assert.equal(video.currentTime, 30, 'a slow separate tap starts a new sequence');
for (const fullscreen of [null, host]) {
  context.document.fullscreenElement = fullscreen;
  resetGestures(); video.paused = false;
  tap(460); tap(460);
  assert.equal(video.paused, true, 'middle double tap pauses');
  assert.equal(context.document.fullscreenElement, fullscreen, 'double tap does not change fullscreen');
  tap(460); tap(460);
  assert.equal(video.paused, false, 'middle double tap resumes');
  for (const x of [110, 810]) {
    resetGestures(); video.playbackRate = 1.5;
    press(x); advance(449);
    assert.equal(video.playbackRate, 1.5);
    advance(1);
    assert.equal(video.playbackRate, 2, 'left and right holds enable temporary 2x in both modes');
    release(x);
    assert.equal(video.playbackRate, 1.5, 'release restores the actual original speed');
  }
}

resetGestures();
context.document.fullscreenElement = null;
video.currentTime = 100;
const progressTrack = {
  getBoundingClientRect: () => ({left: 100, right: 500, top: 400, bottom: 420, width: 400, height: 20}),
};
const seekInput = {
  tagName: 'INPUT',
  getAttribute: name => name === 'data-plyr' ? 'seek' : null,
  closest: selector => selector.includes('.plyr__progress') ? progressTrack : null,
};
const progressDown = x => gestureHandlers.get('pointerdown')(
  event(x, {target: seekInput, clientY: 480}));
const progressMove = x => gestureHandlers.get('pointermove')(
  event(x, {target: seekInput, clientY: 480}));
const progressUp = x => gestureHandlers.get('pointerup')(
  event(x, {target: seekInput, clientY: 480}));
progressDown(200); progressUp(200);
assert.equal(video.currentTime, 150, 'tapping the progress bar seeks to the tapped position');
progressDown(200); progressMove(300); progressUp(300);
assert.equal(video.currentTime, 300, 'dragging without pausing seeks absolutely');
video.currentTime = 100;
progressDown(200); advance(500); progressMove(300);
assert.equal(video.currentTime, 100, 'long pressing the progress bar does not jump');
progressUp(300);
assert.equal(video.currentTime, 250, 'long press drag is relative to the held position');

resetGestures();
video.currentTime = 400; video.playbackRate = 1.5;
press(810); advance(450);
assert.equal(video.playbackRate, 2);
gestureHandlers.get('pointermove')(event(510));
assert.equal(video.currentTime, 400, 'scrubbing during speed hold previews without jumping');
release(510);
assert.equal(video.currentTime, 200, 'scrubbing during speed hold seeks from the held position');
assert.equal(video.playbackRate, 1.5, 'release restores the speed after scrubbing');

assert.equal(control('fullscreen', true), true, 'Flutter fullscreen also enables zoom');
video.currentTime = 100;
tap(90); tap(90);
assert.equal(video.currentTime, 90, 'the left fullscreen fifth seeks back ten seconds');
tap(810); tap(810);
assert.equal(video.currentTime, 100, 'the right fullscreen fifth seeks forward ten seconds');
video.paused = false;
tap(460); tap(460);
assert.equal(video.paused, true, 'the center fullscreen zone still toggles playback');
press(250, {clientY: 200}); release(250, {clientY: 200}); advance(100);
press(250, {clientY: 200}); release(250, {clientY: 200});
assert.equal(context.window.__picaMissAvPlayer.zoom, 1.5);
assert.match(video.style.transform, /scale\(1.5\)/);
press(250); release(250); advance(100);
press(250); release(250);
assert.equal(context.window.__picaMissAvPlayer.zoom, 1, 'double tapping a zoom band restores normal scale');
context.window.__picaMissAvPlayer.zoom = 1;
context.window.__picaMissAvPlayer.panX = context.window.__picaMissAvPlayer.panY = 0;
context.window.__picaMissAvPlayer.applyZoom();
const pinchDown = (x, pointerId) => press(x, {pointerId, isPrimary: pointerId === 1});
const pinchMove = (x, pointerId) => gestureHandlers.get('pointermove')(event(x, {pointerId}));
const pinchUp = (x, pointerId) => release(x, {pointerId});
pinchDown(400, 1); pinchDown(500, 2);
pinchMove(480, 1); pinchMove(520, 2);
assert.equal(context.window.__picaMissAvPlayer.zoom, 1.5,
  'pinch zoom cannot shrink below 150 percent');
pinchMove(300, 1); pinchMove(600, 2);
assert.equal(context.window.__picaMissAvPlayer.zoom, 2.5,
  'pinch zoom clamps at 250 percent');
pinchMove(360, 1); pinchMove(510, 2);
assert.ok(context.window.__picaMissAvPlayer.zoom < 2.5,
  'pinch can reverse after reaching the upper limit');
pinchMove(385, 1); pinchMove(515, 2);
assert.ok(context.window.__picaMissAvPlayer.zoom >= 1.5 && context.window.__picaMissAvPlayer.zoom < 2,
  'pinch continuously follows both fingers while shrinking');
pinchUp(385, 1);
pinchMove(555, 2);
pinchUp(555, 2);
assert.ok(context.window.__picaMissAvPlayer.zoom >= 1.5);
assert.equal(context.window.__picaMissAvPlayer.panX, 40,
  'one finger can continue dragging after a pinch ends');
const oldPanX = context.window.__picaMissAvPlayer.panX;
press(460, {clientY: 200});
gestureHandlers.get('pointermove')(event(500, {clientY: 230}));
release(500, {clientY: 230});
assert.equal(context.window.__picaMissAvPlayer.panX, oldPanX + 40,
  'one finger drags a zoomed fullscreen video');
context.window.__picaMissAvPlayer.zoom = 1.5;
context.window.__picaMissAvPlayer.panX = context.window.__picaMissAvPlayer.panY = 0;
context.window.__picaMissAvPlayer.applyZoom();
press(460, {clientY: 200});
gestureHandlers.get('pointermove')(event(810, {clientY: 600}));
release(810, {clientY: 600});
assert.equal(context.window.__picaMissAvPlayer.panX, 225, 'pan is bounded by scaled frame');
assert.equal(context.window.__picaMissAvPlayer.panY, 125);
assert.equal(control('fullscreen', false), true);
assert.equal(context.window.__picaMissAvPlayer.zoom, 1, 'exit restores framing without pausing');
assert.equal(context.window.__picaMissAvPlayer.panX, 0);
for (const cancel of ['pointercancel', 'blur', 'visibilitychange']) {
  resetGestures(); video.playbackRate = 0.75;
  press(810); advance(450);
  assert.equal(video.playbackRate, 2);
  if (cancel === 'blur') windowHandlers.get(cancel)();
  else if (cancel === 'visibilitychange') {
    context.document.hidden = true; documentHandlers.get(cancel)(); context.document.hidden = false;
  } else gestureHandlers.get(cancel)(event(810));
  assert.equal(video.playbackRate, 0.75, `${cancel} restores speed`);
}
resetGestures(); press(810); advance(450);
vm.runInNewContext(script('missAvPausePlayback'), context);
assert.equal(video.playbackRate, 0.75, 'app suspension also restores speed');
press(810); advance(450);
assert.equal(control('speed', 1.25), true);
assert.equal(video.playbackRate, 2, 'preference application cannot interrupt temporary 2x');
release(810);
assert.equal(video.playbackRate, 1.25, 'release respects an explicitly updated base speed');
video.playbackRate = 0.75;
press(810); gestureHandlers.get('pointermove')(event(790)); advance(500);
assert.equal(video.playbackRate, 0.75, 'a drag does not activate long press');
release(790);
press(810); press(810, {pointerId: 2, isPrimary: false}); advance(500);
assert.equal(video.playbackRate, 0.75, 'multi-touch cancels the hold');
for (const name of ['click', 'dblclick']) {
  const input = event(460);
  gestureHandlers.get(name)(input);
  assert.equal(input.prevented, true, `${name} cannot invoke Plyr fullscreen or an extra pause`);
  const controlInput = event(460, {target: {closest: selector =>
    selector.includes('overlaid') || selector.includes('data-pica-playback-toggle')
      ? null
      : ({})}});
  gestureHandlers.get(name)(controlInput);
  assert.equal(controlInput.prevented, false, 'player controls keep their default behavior');
  assert.equal(controlInput.stopped, false, 'capture handlers must let events reach player control buttons');
}
assert.equal([...timers.values()].filter(timer => timer.at - clock <= 450).length, 0,
  'gestures leave no hold timer behind');
const previousRegistrations = hostRegistrations;
evaluate('missAvPlayerBootstrap');
assert.equal(hostRegistrations, previousRegistrations, 'polling does not duplicate gesture listeners');
uiHost = {...host};
evaluate('missAvPlayerBootstrap');
assert.equal(context.window.__picaMissAvPlayer.uiHost, uiHost);
assert.ok(hostRegistrations > previousRegistrations,
  'late native-to-Plyr initialization installs gestures on the new wrapper');
video.currentTime = 30;
resetGestures(); tap(810); tap(810);
assert.equal(video.currentTime, 40, 'gestures survive a late player wrapper');

const bar = makeElement('div'), nativeRewind = makeElement('button');
nativeRewind.setAttribute('data-plyr', 'rewind');
const progress = makeElement('div'), mute = makeElement('button'), volume = makeElement('div');
progress.className = 'plyr__progress__container';
volume.className = 'plyr__volume';
const settings = makeElement('div'), fullscreen = makeElement('button');
settings.className = 'plyr__menu';
fullscreen.setAttribute('data-plyr', 'fullscreen');
const volumeRange = makeElement('input');
volumeRange.setAttribute('type', 'range');
volumeRange.setAttribute('orient', 'vertical');
volumeRange.style.setProperty('writing-mode', 'vertical-lr');
volumeRange.style.setProperty('transform', 'rotate(-90deg)');
const currentTime = makeElement('div'), durationTime = makeElement('div'), play = makeElement('button');
currentTime.className = 'plyr__time plyr__time--current';
durationTime.className = 'plyr__time plyr__time--duration';
play.setAttribute('data-plyr', 'play');
mute.setAttribute('data-plyr', 'mute');
volume.appendChild(mute);
volume.appendChild(volumeRange);
for (const child of [play, progress, currentTime, durationTime, nativeRewind, volume, settings, fullscreen]) bar.appendChild(child);
const queryControl = bar.querySelector.bind(bar);
bar.querySelector = selector => {
  if (selector === 'svg use') return {getAttribute: name => name === 'xlink:href' ? '/sprite.svg#plyr-play' : null};
  return queryControl(selector);
};
context.document.head.appendChild = () => {};
context.document.createElement = makeElement;
context.document.createElementNS = (_, tag) => makeElement(tag);
uiHost = {...host, querySelector: selector =>
  selector === '.plyr__controls' ? bar : host.querySelector(selector)};
evaluate('missAvPlayerBootstrap');
evaluate('missAvPlayerBootstrap');
const transportRow = bar.querySelector('[data-pica-transport-row]');
const seekButtons = transportRow.children.filter(node => node.getAttribute('data-pica-seek'));
assert.equal(seekButtons.length, 1, 'the existing rewind is retained; repeated setup adds no duplicates');
assert.equal(transportRow.children.includes(nativeRewind), true);
const progressRow = bar.querySelector('[data-pica-progress-row]');
assert.equal(progressRow?.children.includes(volume) ?? false, false,
  'volume no longer compresses the playback timeline');
assert.deepEqual(progressRow.children, [currentTime, progress, durationTime]);
assert.equal(bar.children.filter(node => node.attributes.has('data-pica-progress-row')).length, 1);
assert.deepEqual(transportRow.children.slice(0, 3), [nativeRewind, play, seekButtons[0]],
  'transport controls are adjacent in rewind/play/forward order');
assert.equal(transportRow.children[3], volume,
  'volume is immediately to the right of the forward control');
assert.equal(bar.children.indexOf(progressRow) < bar.children.indexOf(transportRow), true,
  'the timeline and volume row is above transport controls');
assert.equal(volumeRange.getAttribute('orient'), null,
  'vertical orientation attributes from the site player are removed');
assert.equal(volumeRange.style.getPropertyValue('writing-mode'), 'horizontal-tb');
assert.equal(volumeRange.style.getPropertyValue('transform'), 'none');
assert.equal(volumeRange.style.getPropertyValue('height'), '24px');
assert.equal(volume.style.getPropertyValue('flex-direction'), 'row');
assert.equal(volume.style.getPropertyValue('position'), 'static');
assert.equal(settings.style.getPropertyValue('margin-left'), 'auto',
  'settings and fullscreen controls stay at the right edge');
assert.equal(fullscreen.style.getPropertyValue('flex-shrink'), '0');
assert.equal(seekButtons[0].children[0].children[0].getAttribute('href'), '/sprite.svg#plyr-fast-forward',
  'new seek icons reuse the current Plyr sprite URL');
assert.deepEqual(bar.children, [progressRow, transportRow],
  'repeated setup keeps exactly two control rows');
assert.deepEqual(transportRow.children, [nativeRewind, play, seekButtons[0], volume, settings, fullscreen],
  'all original bottom controls remain usable after grouping');
const setupsBeforePolling = context.window.__picaMissAvPlayer.setupCount;
evaluate('missAvPlayerBootstrap');
evaluate('missAvPlayerBootstrap');
assert.equal(context.window.__picaMissAvPlayer.setupCount, setupsBeforePolling,
  'polling keeps the arranged controls DOM intact instead of rebuilding rows');
assert.deepEqual(transportRow.children, [nativeRewind, play, seekButtons[0], volume, settings, fullscreen],
  'polling does not re-parent controls and flicker an open settings menu');
video.currentTime = 50;
seekButtons[0].listeners.get('click')({stopPropagation() {}});
assert.equal(video.currentTime, 60, 'the added bottom control seeks without toggling playback');

const calls = [];
const requestContext = {
  ...browseContext,
  document: {...browseContext.document, readyState: 'interactive', cookie: 'XSRF-TOKEN=fresh%20token'},
  window: {}, URL, AbortController, Map, setTimeout, clearTimeout,
  url: 'https://missav.ai/api/items/item-123/save', method: 'POST',
  headers: {Cookie: 'never-forward', 'User-Agent': 'never-forward',
    Referer: 'https://missav.ai/cn/ssis-001', 'X-XSRF-TOKEN': 'stale'},
  body: null, requestId: 1, timeoutMs: 1000,
  fetch: async (url, options) => {
    calls.push({url, options});
    return {url, status: 201, text: async () => '', headers: {get: () => null}};
  },
};
const browserFetch = (context) => vm.runInNewContext(`(async () => {${script('missAvBrowserFetch')}})()`, context);
assert.equal((await browserFetch(requestContext)).status, 201);
assert.equal(calls.length, 1);
assert.equal(calls[0].options.credentials, 'include');
assert.equal(calls[0].options.mode, 'same-origin');
assert.equal(calls[0].options.redirect, 'error', 'writes must not follow redirects');
assert.equal(calls[0].options.headers.Cookie, undefined);
assert.equal(calls[0].options.headers['User-Agent'], undefined);
assert.equal(calls[0].options.headers['X-XSRF-TOKEN'], 'fresh token');
assert.equal(requestContext.window.__picaMissAvRequests.size, 0);
await assert.rejects(browserFetch({...requestContext, url: 'https://other.test/api'}),
  /Invalid request origin/);
assert.equal(calls.length, 1, 'foreign requests are rejected before sending');
const abortContext = {...requestContext, window: {}, fetch: (_, options) =>
  new Promise((_, reject) => options.signal.addEventListener('abort', () => reject(new Error('aborted'))))};
const abortResult = browserFetch(abortContext);
abortContext.window.__picaMissAvRequests.get(1).abort();
await assert.rejects(abortResult, /aborted/);
assert.equal(abortContext.window.__picaMissAvRequests.size, 0);

const styleState = () => {
  const values = new Map();
  return {
    setProperty(key, value, priority = '') {values.set(key, {value, priority});},
    getPropertyValue(key) {return values.get(key)?.value || '';},
    getPropertyPriority(key) {return values.get(key)?.priority || '';},
    removeProperty(key) {values.delete(key);},
  };
};
const sibling = {style: styleState()};
sibling.style.setProperty('display', 'block');
const safeHost = {...host, style: styleState(), parentElement: {
  style: styleState(), parentElement: null, children: [],
}};
safeHost.parentElement.children = [safeHost, sibling];
const safeVideo = {...video, closest: () => safeHost, playCalls: 0};
const safeEngine = {...engine, media: safeVideo, on() {}};
let widgetVisible = false, observed, styleRemovals = 0;
const widget = {textContent: '', matches: () => true,
  getClientRects: () => widgetVisible && sibling.style.getPropertyValue('display') !== 'none' ? [{}] : []};
const originalOpen = () => 'original';
const safeContext = {...context,
  window: {hls: safeEngine, open: originalOpen, addEventListener() {}},
  hls: safeEngine,
  document: {...context.document, documentElement: {},
    createElement: () => ({textContent: '', remove() {styleRemovals++;}}),
    querySelector: selector => selector.includes('video.player') ? safeVideo : null,
    querySelectorAll: selector => selector.includes('iframe[src') ? [widget] : []},
  getComputedStyle: () => ({visibility: 'visible', display: 'block'}),
  MutationObserver: class {constructor(callback) {observed = callback;} observe() {}},
};
const safeRead = () => JSON.parse(vm.runInNewContext(script('missAvPlayerBootstrap'), safeContext));
assert.equal(safeRead().initialized, true);
assert.equal(sibling.style.getPropertyValue('display'), 'none');
assert.equal(safeContext.window.open, originalOpen, 'never replace window.open');
safeHost.style.setProperty('width', '42px');
widgetVisible = true;
observed([{target: widget, addedNodes: [widget]}]);
assert.equal(sibling.style.getPropertyValue('display'), 'block', 'dynamic widget restores hidden siblings');
assert.equal(safeHost.style.getPropertyValue('width'), '42px', 'preserve later page-owned styles');
assert.ok(styleRemovals > 0, 'remove only the injected layout stylesheet');
assert.equal(safeRead().widget, true);
assert.notEqual(safeRead().challenge, true, 'inline widget is not a whole-page challenge');
const widgetProbe = await probeAccount(() => assert.fail('no background account probe during verification'), {
  ...safeContext,
});
assert.equal(widgetProbe.authenticated, null);
const widgetFetch = await browserFetch({...requestContext, ...safeContext,
  fetch: () => assert.fail('no business request during inline verification')});
assert.equal(widgetFetch.status, 409);
assert.notEqual(widgetFetch.challenge, true);
widgetVisible = false;
assert.equal(safeRead().initialized, true, 'resume the existing player after the widget clears');
assert.equal(safeVideo.playCalls, 1, 'restoring layout does not repeat autoplay');

const limited = await browserFetch({...requestContext, fetch: async url => ({url, status: 429,
  text: async () => '', headers: {get: key => key === 'retry-after' ? '120' : null}})});
assert.equal(limited.retryAfter, '120');
assert.notEqual(limited.challenge, true);
process.stdout.write('MissAV player bootstrap regression passed.\n');
