const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');

const core = require('./editor_core.js');
const bootstrap = JSON.parse(fs.readFileSync(path.join(__dirname, 'bootstrap.json'), 'utf8'));
const editorHtml = fs.readFileSync(path.join(__dirname, 'editor.html'), 'utf8');

function fixtureCatalog() {
  return {
    schemaVersion: 1,
    generation: 0,
    minimumClientCapability: 1,
    species: [{
      id: 'otter', displayName: '小水獭', priceInStars: 100, isListed: false,
      movementStyle: 'ground', actionLabels: { greet: '打招呼', affection: '摸摸它', move: '走一走' },
    }],
    skins: [
      { id: 'adventure', displayName: '冒险伙伴', priceInStars: 0, isListed: true },
      { id: 'aurora', displayName: '极光', priceInStars: 100, isListed: false },
    ],
  };
}

function fixtureManifest() {
  return { schemaVersion: 1, version: 'editor-test-v1', status: 'release', previews: {}, packs: {} };
}

test('accepts bootstrap catalog and retains the free base skin rule', () => {
  assert.equal(core.validateCatalog(bootstrap), bootstrap);
  const invalid = fixtureCatalog();
  invalid.skins[0].priceInStars = 1;
  assert.throws(() => core.validateCatalog(invalid), /adventure/);
});

test('editor embeds the current bootstrap catalog for automatic first-use loading', () => {
  const embedded = /<script type="application\/json" id="bootstrap-catalog">([\s\S]*?)<\/script>/.exec(editorHtml);
  assert.ok(embedded, 'editor must contain its offline bootstrap catalog');
  assert.deepEqual(JSON.parse(embedded[1]), bootstrap);
});

test('editor provides the integrated build, review, operator approval and release flow', () => {
  assert.match(editorHtml, /id="workbench-build-draft"/);
  assert.match(editorHtml, /id="review-items"/);
  assert.match(editorHtml, /id="reviewer-confirm"/);
  assert.match(editorHtml, /id="workbench-build-release"/);
  assert.match(editorHtml, /id="generate"/);
  assert.doesNotMatch(editorHtml, /folder-guide/);
});

test('a ready draft stays openable while another workbench job is running', () => {
  const snapshot = {
    source: { sha256: 'a'.repeat(64) },
    draft: { key: 'ready-draft' },
    job: { kind: 'release', status: 'running' },
  };
  assert.deepEqual(core.draftActionState(snapshot), { label: '打开审阅预览', disabled: false });
  assert.deepEqual(core.draftActionState({ ...snapshot, draft: null, job: { kind: 'draft', status: 'running' } }), {
    label: '正在生成审阅预览…', disabled: true,
  });
  assert.deepEqual(core.draftActionState({ source: snapshot.source }), { label: '生成审阅预览', disabled: false });
  assert.deepEqual(core.draftActionState(snapshot, false), { label: '打开审阅预览', disabled: true });
});

test('indexes a previous package once, retaining its catalog and referenced files only', () => {
  const file = (relative) => ({ name: relative.split('/').at(-1), webkitRelativePath: `previous/${relative}` });
  const catalog = file('catalog.json');
  const manifest = file('manifest.json');
  const preview = file('previews/otter.webp');
  const pack = file('packs/otter.zip');
  const result = core.indexAssetFolder([catalog, manifest, preview, pack, file('notes.txt'), file('.DS_Store')]);
  assert.equal(result.name, 'previous');
  assert.deepEqual([...result.files], [['catalog.json', catalog], ['manifest.json', manifest], ['previews/otter.webp', preview], ['packs/otter.zip', pack]]);
  assert.throws(() => core.indexAssetFolder([manifest, manifest]), /重复路径/);
  assert.throws(() => core.indexAssetFolder([manifest, { name: 'manifest.json', webkitRelativePath: 'other/manifest.json' }]), /一次只能/);
  assert.throws(() => core.indexAssetFolder([file('previews/../secret')]), /越界/);
});

test('batch review adds only the requested identities and preserves earlier marks for undo', () => {
  const identities = ['cat/egg/base', 'cat/juvenile/adventure', 'cat/growing/adventure', 'dog/egg/base'];
  const previouslyReviewed = new Set([identities[0]]);
  const filtered = core.markReviewBatch(previouslyReviewed, [identities[1], identities[2]], identities);
  assert.deepEqual(filtered.reviewedIds, identities.slice(0, 3));
  assert.deepEqual(filtered.addedIds, identities.slice(1, 3));
  assert.deepEqual([...previouslyReviewed], [identities[0]]);
  const all = core.markReviewBatch(filtered.reviewedIds, identities, identities);
  assert.deepEqual(all.reviewedIds, identities);
  assert.deepEqual(all.addedIds, [identities[3]]);
  assert.deepEqual(core.markReviewBatch(all.reviewedIds, identities, identities).addedIds, []);
});

test('batch review ignores unknown or repeated identities and an empty filter adds nothing', () => {
  const identities = ['cat/egg/base', 'dog/egg/base'];
  assert.deepEqual(core.markReviewBatch(['obsolete/egg/base'], [identities[0], identities[0], 'unknown'], identities), {
    reviewedIds: [identities[0]], addedIds: [identities[0]],
  });
  assert.deepEqual(core.markReviewBatch([identities[0]], [], identities), {
    reviewedIds: [identities[0]], addedIds: [],
  });
});

test('complete batch marks still require the operator name and explicit confirmation', () => {
  const options = { identityIds: ['cat/egg/base', 'dog/egg/base'], reviewedIds: ['cat/egg/base', 'dog/egg/base'], reviewer: '', confirmed: false };
  assert.equal(core.reviewApprovalState(options).disabled, true);
  assert.match(core.reviewApprovalState(options).hint, /审核人.*勾选/);
  assert.equal(core.reviewApprovalState({ ...options, reviewer: '审核人' }).disabled, true);
  assert.equal(core.reviewApprovalState({ ...options, confirmed: true }).disabled, true);
  const ready = { ...options, reviewer: '审核人', confirmed: true };
  assert.equal(core.reviewApprovalState(ready).disabled, false);
  assert.equal(core.reviewApprovalState({ ...ready, busy: true }).disabled, true);
  assert.equal(core.reviewApprovalState({ ...ready, approved: true }).disabled, true);
  assert.equal(core.reviewApprovalState({ ...ready, identityIds: [] }).disabled, true);
  const incomplete = core.reviewApprovalState({ ...ready, reviewedIds: ['cat/egg/base', 'unknown'] });
  assert.equal(incomplete.disabled, true);
  assert.equal(incomplete.reviewedCount, 1);
  assert.match(incomplete.hint, /还有 1 项未标记/);
});

test('change review records edited prices, listing changes and new unlisted products', () => {
  const before = fixtureCatalog();
  const after = structuredClone(before);
  after.species[0].displayName = '水獭';
  after.species[0].priceInStars = 120;
  after.species[0].isListed = true;
  after.skins.push({ id: 'summer', displayName: '夏日', priceInStars: 100, isListed: false });
  assert.deepEqual(core.catalogChanges(before, after), [
    { type: 'species', id: 'otter', name: '水獭', fields: ['名称：小水獭 → 水獭', '价格：100 → 120 颗星星', '上架'] },
    { type: 'skins', id: 'summer', name: '夏日', fields: ['新增', '暂不上架'] },
  ]);
  assert.deepEqual(core.catalogChanges(before, before), []);
});

test('only unexported new IDs without asset references can be discarded', () => {
  const protectedCatalog = fixtureCatalog();
  assert.equal(core.canDiscardNewProduct(protectedCatalog, null, 'species', 'otter'), false);
  assert.equal(core.canDiscardNewProduct(protectedCatalog, null, 'skins', 'adventure'), false);
  assert.equal(core.canDiscardNewProduct(protectedCatalog, null, 'species', 'panda'), true);
  assert.equal(core.canDiscardNewProduct(protectedCatalog, { previews: { 'panda/egg/base': {} } }, 'species', 'panda'), false);
  assert.equal(core.canDiscardNewProduct(protectedCatalog, { packs: { 'otter/summer': {} } }, 'skins', 'summer'), false);
  protectedCatalog.species.push({ id: 'panda' });
  assert.equal(core.canDiscardNewProduct(protectedCatalog, null, 'species', 'panda'), false);
});

test('rejects draft manifests and accepts a release manifest with no listed species', () => {
  const catalog = fixtureCatalog();
  const manifest = fixtureManifest();
  assert.equal(core.validateManifest(manifest, catalog).size, 0);
  manifest.status = 'draft';
  assert.throws(() => core.validateManifest(manifest, catalog), /draft/);
});

test('requires assets before listing a newly added species', () => {
  const catalog = fixtureCatalog();
  catalog.species[0].isListed = true;
  assert.throws(() => core.validateManifest(fixtureManifest(), catalog), /缺少伙伴蛋形预览/);
});

test('rejects path traversal and malformed catalog fields', () => {
  assert.throws(() => core.safeRelativePath('../secret'), /越界/);
  assert.throws(() => core.safeRelativePath('packs\\x.zip'), /不支持/);
  assert.throws(() => core.parseJson('{"name":"first","name":"second"}', 'catalog.json'), /重复字段/);
  const catalog = fixtureCatalog();
  catalog.species[0].unexpected = true;
  assert.throws(() => core.validateCatalog(catalog), /未知字段/);
});

test('writes ZIP32 stored-entry headers with the standard CRC-32', () => {
  const bytes = new TextEncoder().encode('123456789');
  assert.equal(core.crc32(bytes), 0xcbf43926);
  const entry = core.makeLocalEntry('catalog.json', bytes, 0);
  assert.equal(new DataView(entry.local.buffer).getUint32(0, true), 0x04034b50);
  assert.equal(new DataView(entry.local.buffer).getUint32(14, true), 0xcbf43926);
  const central = core.makeCentralEntry(entry.record);
  assert.equal(new DataView(central.buffer).getUint32(0, true), 0x02014b50);
  assert.equal(new DataView(core.makeEndRecord(1, central.length, entry.nextOffset).buffer).getUint32(0, true), 0x06054b50);
});
