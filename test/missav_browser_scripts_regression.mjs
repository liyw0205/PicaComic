import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const source = readFileSync(new URL('../lib/network/missav/browser_scripts.dart', import.meta.url), 'utf8');
const script = (name) => {
  const match = source.match(new RegExp(`const ${name} = r'''([\\s\\S]*?)''';`));
  assert.ok(match, `missing ${name}`);
  return match[1];
};

const handlers = new Map();
const video = {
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
};
video.closest = () => host;
const host = {
  style: { setProperty() {} },
  parentElement: null,
  addEventListener() {},
};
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
  constructor(media) { this.media = media; }
}
const context = {
  location: { origin: 'https://missav.ai', href: 'https://missav.ai/cn/ssis-001' },
  document: {
    title: 'MissAV',
    readyState: 'complete',
    head: { appendChild() {} },
    createElement: () => ({ style: { setProperty() {} }, textContent: '' }),
    querySelector: (selector) => selector === 'video.player' ? video : null,
    querySelectorAll: () => [],
  },
  window: { hls: engine },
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
const previewVideo = {
  getAttribute: (name) => ({'data-src': 'https://cdn.example/preview.gif'}[name] || null),
  querySelector: () => null,
};
const clonedCard = {
  setAttribute: (name, value) => { cardAttrs[name] = value; },
  querySelectorAll: () => [],
  get outerHTML() { return `<article data-pica-preview="${cardAttrs['data-pica-preview']}"></article>`; },
};
const cardLink = {pathname: '/en/ssis-001'};
const cardParent = {
  querySelectorAll: () => [cardLink],
  querySelector: () => previewVideo,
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

const calls = [];
const requestContext = {
  location: {origin: 'https://missav.ai'},
  document: {readyState: 'interactive', cookie: 'XSRF-TOKEN=fresh%20token'},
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
process.stdout.write('MissAV player bootstrap regression passed.\n');
