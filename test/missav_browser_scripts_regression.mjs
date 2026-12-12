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
  closest: () => null,
  addEventListener() {},
  canPlayType: () => '',
  playCalls: 0,
  pauseCalls: 0,
  play() { this.playCalls++; return Promise.reject(new Error('autoplay denied')); },
  pause() { this.pauseCalls++; },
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
  on(name, callback) { handlers.set(name, callback); },
  loadSource(url) { this.url = url; this.loadCalls.push(url); },
  attachMedia(media) { this.media = media; this.attachCalls.push(media); },
};
class Hls {}
Hls.Events = { ERROR: 'error', MANIFEST_PARSED: 'manifest' };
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

let loginClicks = 0;
const loginButton = {textContent: '登录', attributes: [],
  getClientRects: () => [{}], click: () => loginClicks++};
const loginContext = {...browseContext, window: {}, document: {
  ...browseContext.document,
  querySelectorAll: (selector) => selector === 'button,a' ? [loginButton] : [],
}};
assert.equal(vm.runInNewContext(script('missAvOpenLogin'), loginContext), true);
assert.equal(vm.runInNewContext(script('missAvOpenLogin'), loginContext), true);
assert.equal(loginClicks, 1, 'must open the native modal only once');
assert.equal(vm.runInNewContext(script('missAvOpenLogin'), {
  ...loginContext, window: {}, location: {origin: 'https://other.example'},
}), false);

assert.deepEqual(evaluate('missAvPlayerBootstrap'), { ready: false });
assert.equal(engine.loadCalls.length, 0, 'must wait for source to exist');

context.source = 'https://c.surrit.com/asset/playlist.m3u8';
const initialized = evaluate('missAvPlayerBootstrap');
assert.equal(initialized.initialized, true);
assert.deepEqual(engine.loadCalls, [context.source]);
assert.deepEqual(engine.attachCalls, [video]);
assert.equal(evaluate('missAvPlayerBootstrap').initialized, true);
assert.equal(engine.loadCalls.length, 1, 'initialization must be idempotent');

handlers.get('manifest')();
await new Promise((resolve) => setImmediate(resolve));
assert.equal(video.playCalls, 1);
assert.equal(evaluate('missAvPlayerBootstrap').error, null, 'autoplay denial is recoverable');

handlers.get('error')(null, { fatal: true });
assert.equal(evaluate('missAvPlayerBootstrap').error, 'HLS playback failed');
assert.equal(vm.runInNewContext(script('missAvPausePlayback'), context), true);
assert.equal(video.pauseCalls, 1);
assert.equal(context.window.__picaMissAvPlayer.suspended, true);
process.stdout.write('MissAV player bootstrap regression passed.\n');
