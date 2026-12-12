import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {chmodSync, copyFileSync, existsSync, mkdtempSync, readFileSync, rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {fileURLToPath} from 'node:url';
import test from 'node:test';

const root = fileURLToPath(new URL('../..', import.meta.url));

function run(args, overrides, check) {
  const directory = mkdtempSync(join(tmpdir(), 'pica-test-runner-'));
  try {
    const flutter = join(directory, 'flutter');
    copyFileSync(join(root, 'test/tool/fixtures/flutter'), flutter);
    chmodSync(flutter, 0o755);
    const env = {...process.env};
    for (const key of ['FLUTTER_TEST_CONCURRENCY', 'FLUTTER_TEST_PERFORMANCE',
      'FLUTTER_TEST_FILES', 'FLUTTER_TEST_NAME', 'FLUTTER_TEST_REPORT', 'PICA_RUN_PERF_TESTS']) {
      delete env[key];
    }
    Object.assign(env, {
      PATH: `${directory}:${env.PATH}`,
      PICA_TEST_ARGS: join(directory, 'args'),
      PICA_TEST_PERFORMANCE: join(directory, 'performance'),
      ...overrides(directory),
    });
    const result = spawnSync('bash', ['tool/run_flutter_tests.sh', ...args], {
      cwd: root, env, encoding: 'utf8', timeout: 10000,
    });
    assert.ifError(result.error);
    const invoked = existsSync(env.PICA_TEST_ARGS);
    check({
      ...result, directory, invoked,
      args: invoked ? readFileSync(env.PICA_TEST_ARGS, 'utf8').split('\0').slice(0, -1) : [],
      performance: invoked ? readFileSync(env.PICA_TEST_PERFORMANCE, 'utf8') : null,
    });
  } finally {
    rmSync(directory, {recursive: true, force: true});
  }
}

test('default runs the complete regression gate serially without benchmarks', () => {
  run([], () => ({}), result => {
    assert.equal(result.status, 0);
    assert.deepEqual(result.args, ['test', '--no-pub', '--concurrency=1', '--fail-fast']);
    assert.equal(result.performance, '0');
  });
});

test('deduplicates selected suites while preserving options and name filters', () => {
  run(['test/select_test.dart', '--reporter', 'expanded', 'test/select_test.dart'], () => ({
    FLUTTER_TEST_CONCURRENCY: '4',
    FLUTTER_TEST_FILES: 'test/select_test.dart test/update_test.dart test/update_test.dart',
    FLUTTER_TEST_NAME: 'parent selection changes',
  }), result => {
    assert.equal(result.status, 0);
    assert.deepEqual(result.args, ['test', '--no-pub', '--concurrency=4', '--fail-fast',
      'test/select_test.dart', '--reporter', 'expanded', 'test/update_test.dart',
      '--name', 'parent selection changes']);
  });
});

test('rejects invalid concurrency and performance settings before launching Flutter', () => {
  for (const overrides of [
    {FLUTTER_TEST_CONCURRENCY: '0'}, {FLUTTER_TEST_CONCURRENCY: '-1'},
    {FLUTTER_TEST_CONCURRENCY: 'two'}, {FLUTTER_TEST_PERFORMANCE: 'yes'},
  ]) {
    run([], () => overrides, result => {
      assert.equal(result.status, 2);
      assert.equal(result.invoked, false);
      assert.match(result.stderr, /FLUTTER_TEST_(CONCURRENCY|PERFORMANCE)/);
    });
  }
});

test('rejects missing files and standalone regression scripts as selected suites', () => {
  for (const file of ['test/missing_test.dart', 'test/cloudflare_session_regression.dart']) {
    run([], () => ({FLUTTER_TEST_FILES: file}), result => {
      assert.equal(result.status, 2);
      assert.equal(result.invoked, false);
      assert.match(result.stderr, /missing or non-test Dart file/);
    });
  }
});

test('clears inherited benchmark opt-in unless explicitly requested', () => {
  for (const optIn of ['0', '1']) {
    run([], () => ({PICA_RUN_PERF_TESTS: '1', FLUTTER_TEST_PERFORMANCE: optIn}), result => {
      assert.equal(result.status, 0);
      assert.equal(result.performance, optIn);
    });
  }
});

test('creates the report directory and passes its path without splitting spaces', () => {
  run([], directory => ({FLUTTER_TEST_REPORT: join(directory, 'test reports', 'results.jsonl')}), result => {
    assert.equal(result.status, 0);
    assert.ok(existsSync(join(result.directory, 'test reports')));
    assert.ok(result.args.includes(`--file-reporter=json:${join(result.directory, 'test reports', 'results.jsonl')}`));
  });
});

test('preserves the Flutter failure exit status', () => {
  run([], () => ({PICA_TEST_STATUS: '23'}), result => assert.equal(result.status, 23));
});
