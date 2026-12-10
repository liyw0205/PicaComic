# Remote Source Fixtures

These JavaScript files are normalized snapshots of `liyw0205/pica_configs` at commit
`560c9a42233d7e3fdb6c17a2620d786a5807a22a` for the existing seven snapshots.
The three added scripts (`tuku`, `biqumh`, `antbyw`) are exact snapshots of the
source commit `66ffe8e9efb0d644f628a3de724a1eedba498f21`. The tests load each script with
`ComicSourceParser` and executes it through QuickJS; HTTP calls are handled by
an in-memory Dio adapter. The `ikmmh.js` fixture normalizes CRLF to LF and
strips trailing spaces from one otherwise empty upstream line; its JavaScript
behavior is unchanged.

`kuaikan.js` is an exact snapshot of source commit
`c8e98ae970fb75a74401529ac014b39c33660b39`. `test/kuaikan_source_test.dart`
verifies the restricted Nuxt literal/reference decoder in QuickJS, complete raw
search/directory/image arrays, public access checks, legacy dated CDN paths,
invalid responses, image/thumbnail disk caches and offline decoding. The initial
two rendered images are not treated as a complete chapter. These are synthetic
host fixtures, not device, paid-account or whole-site availability tests.

`kxmanhua.js`, `drmh.js`, `rourou.js` and the unrecommended `manxiaosi.js`
candidate are exact snapshots of source commit
`a20c426e43b7848a2d4a4512235b88ed5e34eed1`. The first three are recommended;
Manxiaosi still has unresolved live cover/first-image timeouts, despite passing
synthetic host tests. `test/batch_dom_sources_test.dart` runs all four through
QuickJS with an in-memory Dio adapter: complete static directories/readers,
search pages and empty results, original repeated Rourou image references,
identity/URL/truncation failures, cached-path isolation, image/thumbnail disk
caches, downloaded metadata round trips and offline decoding. The sites do not
provide an independent total image count; tests do not claim to detect images
omitted by the upstream server from an otherwise complete HTML response.

`wmanhua.js` and `abamh.js` are exact snapshots of source commit
`1066a6fdf889eec777c7ee9508ea22b76f7b952f`. Both are recommended.
`test/batch_migrated_sources_test.dart` executes them in real QuickJS with Dio:
W's full POST directory and restricted image literals; Abamh's current R2 cover
mapping, constrained inner bridge targets and complete same-chapter pagination;
identity/count/type/truncation/permission failures, duplicate chapter names,
no execution of site scripts, image caches, downloaded metadata and offline decode.

`batch_migrated_live.json` contains 16 sanitized browser responses captured on
2026-12-11. Only the relevant DOM containers and public W directory metadata are
retained; comic titles are normalized, unrelated text and event attributes are
removed, and only W's two image literal assignments remain as inert script data.
It contains no account credentials or temporary reader tokens. The same QuickJS
suite replays the observed W 14-chapter/66-image and Abamh 21-chapter/64-image
flows, including search pages and empty results. Browser CDN image decoding is
verified separately, not simulated by these fixtures. Abamh's search is actually
single-page, and its upstream HTML has no independent total chapter/image count.
Yongyuan is not recommended: its normal image API works, but live image requests
return WAF 403. Passing a synthetic API test would not remove that limitation.

CopyManga (`copy_manga`) and the independent `kaobei` candidate have been removed
from the source repository and these fixtures. A regression test checks that
neither script is bundled again. AiKanMan (`ikmmh`) remains a legacy fixture,
not a recommended source.

The copied MIT license is retained in `LICENSE`. Refresh the script snapshots,
the versions and required request paths in `test/remote_source_fixture_test.dart`
when updating the pinned source commit.

`test/new_manga_sources_test.dart` exercises the three added scripts through
QuickJS, including raw directories, search aliases, same-chapter pagination,
identity and completeness failures, thumbnail/image disk caches, downloaded
metadata round trips and offline decoding. These are synthetic host fixtures,
not device or whole-site availability tests.

SHA-256:

- `baozi.js`: `cbbacf504068a2805fca41b06c8c49491d9eae137a86bf581b7711d28d616ae6`
- `zaimanhua.js`: `923d555bbbbd671a4f5ae066102e3f242ee08c2f751e0eae2d7537be4b074289`
- `mkzhan.js`: `675d0bfd67954166f95ab6ae9f86aaf702e8f0d3510658bbf2e2b3d25af78642`
- `dongman.js`: `734aa871a3ec637e379407dde21d398a54b77b697552ebf244ff0e599e5d48b8`
- `xinmanhua.js`: `764b4ff0b8e02467ab1d6741c1c1ca9ff2bb14e252037eab248b1ee54780a316`
- `ikmmh.js`: `6df2c642fc84e0e32aacc71437c63e8e9b2122c40f5b4c3a5d0af4aed38ab502`
- `komiic.js`: `5be1957ab5c0b6208c649467c320553b41b651ed18e02faabaf64764fddee5cb`
- `tuku.js`: `ec874dfde514c27e9b0d1e6f074891163bff74ad9468cc61d870d9e4f1beca1e`
- `biqumh.js`: `134fcbd6ff22c49d8d80c1326a3b9b34b62f5db2781996dc8c47fd414cfc1d64`
- `antbyw.js`: `874b996ce4223ea3a2d358518f951cd711012eab77da72000073bb3ca934d535`
- `kuaikan.js`: `c78e23abc99ddf6564bc6af4dac3b794689524fe74b0932c9d709382926d41c9`
- `kxmanhua.js`: `f9aa364548bd0d484a4f62ecc70a094e5d71bd21dffeb5921da4c3028fd4832f`
- `drmh.js`: `6f86d636f0a0a6fac00bf614fea4ef4bee51e302cb6ee343a45a3035c5a81494`
- `rourou.js`: `b54ab5a3b07f5130d68801027efc44bef6f05cc89fc733d0700d67b66e49b9d6`
- `manxiaosi.js`: `94a7b8bc7fb655e8d5dff03dd745326f0b0102a5274860de893a06025e950822`
- `wmanhua.js`: `053f77791ea2ed8b2f56def2446f1a36268670fdbf54042b13b23c3769feec94`
- `abamh.js`: `4b30d456bd3e4759278e2275b9972ec6a9c395d669956a90bc84c3463c214456`
- `batch_migrated_live.json`: `4bc1c75fdbb0e0e93ffd5b5e2dd0e1b34b147f89202ec25c5bdfb61c24a37bcb`
