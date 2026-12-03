(function (root, factory) {
  const api = factory();
  if (typeof module === 'object' && module.exports) {
    module.exports = api;
  } else {
    root.PetCatalogEditorCore = api;
  }
})(globalThis, function () {
  'use strict';

  const SAFE_ID = /^[a-z][a-z0-9-]{0,47}$/;
  const SAFE_ASSET_PATH = /^[A-Za-z0-9_./-]+$/;
  const MAX_PRICE = 1_000_000;
  const MAX_FILES = 25_000;
  const MAX_UNCOMPRESSED = 4_000_000_000;
  const MAX_RELEASE_ZIP = 1_900_000_000;
  const KNOWN_ACTIONS = new Set([
    'greet', 'affection', 'move', 'sit', 'lieDown', 'yawn', 'sleep',
    'expression', 'jump', 'roll', 'turn', 'celebrate',
  ]);
  const BASE_ACTIONS = ['greet', 'affection', 'move'];
  const MOVEMENT_STYLES = new Set(['ground', 'flight', 'shortFlight', 'slither']);
  const STAGES = new Set(['egg', 'juvenile', 'growing', 'adult']);

  function requireCondition(condition, message) {
    if (!condition) throw new Error(message);
  }

  function exactKeys(value, expected, label) {
    requireCondition(value && typeof value === 'object' && !Array.isArray(value), `${label} 格式无效`);
    const actual = Object.keys(value).sort();
    const wanted = [...expected].sort();
    requireCondition(actual.length === wanted.length && actual.every((key, index) => key === wanted[index]), `${label} 字段不完整或包含未知字段`);
  }

  function isIntegerInRange(value, minimum, maximum) {
    return Number.isSafeInteger(value) && value >= minimum && value <= maximum;
  }

  function validateName(value, label) {
    requireCondition(typeof value === 'string', `${label} 必须是文字`);
    const trimmed = value.trim();
    requireCondition(trimmed.length > 0 && trimmed.length <= 96, `${label} 不能为空且最多96字`);
    requireCondition(!/[\u0000-\u001f\u007f]/.test(trimmed), `${label} 不能包含控制字符`);
    return trimmed;
  }

  function parseJson(text, label = 'JSON') {
    requireCondition(typeof text === 'string', `${label} 必须是文字`);
    let index = 0;
    const whitespace = () => { while (/\s/.test(text[index] || '') && index < text.length) index++; };
    const stringToken = () => {
      const start = index++;
      while (index < text.length) {
        const character = text[index++];
        if (character === '"') return text.slice(start, index);
        if (character === '\\') index++;
      }
      throw new Error(`${label} 含有未结束的字符串`);
    };
    const parseValue = () => {
      whitespace();
      const character = text[index];
      if (character === '"') { stringToken(); return; }
      if (character === '{') {
        index++;
        whitespace();
        if (text[index] === '}') { index++; return; }
        const keys = new Set();
        while (index < text.length) {
          whitespace();
          if (text[index] !== '"') throw new Error(`${label} 对象的字段名无效`);
          const key = JSON.parse(stringToken());
          if (keys.has(key)) throw new Error(`${label} 存在重复字段：${key}`);
          keys.add(key);
          whitespace();
          if (text[index++] !== ':') throw new Error(`${label} 对象缺少冒号`);
          parseValue();
          whitespace();
          const separator = text[index++];
          if (separator === '}') return;
          if (separator !== ',') throw new Error(`${label} 对象分隔符无效`);
        }
        throw new Error(`${label} 对象未结束`);
      }
      if (character === '[') {
        index++;
        whitespace();
        if (text[index] === ']') { index++; return; }
        while (index < text.length) {
          parseValue();
          whitespace();
          const separator = text[index++];
          if (separator === ']') return;
          if (separator !== ',') throw new Error(`${label} 数组分隔符无效`);
        }
        throw new Error(`${label} 数组未结束`);
      }
      const primitive = /^(?:true|false|null|-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][+-]?\d+)?)/.exec(text.slice(index));
      if (!primitive) throw new Error(`${label} 格式无效`);
      index += primitive[0].length;
    };

    try {
      parseValue();
      whitespace();
      if (index !== text.length) throw new Error(`${label} 含有多余内容`);
      return JSON.parse(text);
    } catch (error) {
      if (error instanceof SyntaxError || !error.message.startsWith(label)) throw new Error(`${label} 格式无效：${error.message}`);
      throw error;
    }
  }

  function validateCatalog(catalog) {
    requireCondition(catalog && typeof catalog === 'object' && !Array.isArray(catalog), 'catalog.json 须为 JSON 对象');
    exactKeys(catalog, ['schemaVersion', 'generation', 'minimumClientCapability', 'species', 'skins'], 'catalog.json');
    requireCondition(catalog.schemaVersion === 1, 'catalog.json schemaVersion 必须为 1');
    requireCondition(isIntegerInRange(catalog.generation, 0, Number.MAX_SAFE_INTEGER), '目录 generation 无效');
    requireCondition(isIntegerInRange(catalog.minimumClientCapability, 1, 1000), 'minimumClientCapability 无效');
    requireCondition(Array.isArray(catalog.species) && catalog.species.length > 0 && catalog.species.length <= 256, '伙伴数量无效');
    requireCondition(Array.isArray(catalog.skins) && catalog.skins.length > 0 && catalog.skins.length <= 256, '皮肤数量无效');

    const speciesIds = new Set();
    for (const item of catalog.species) {
      requireCondition(item && typeof item === 'object' && !Array.isArray(item), '伙伴条目格式无效');
      exactKeys(item, ['id', 'displayName', 'priceInStars', 'isListed', 'movementStyle', 'actionLabels'], '伙伴条目');
      requireCondition(typeof item.id === 'string' && SAFE_ID.test(item.id), `伙伴 ID 无效：${item.id}`);
      requireCondition(!speciesIds.has(item.id), `伙伴 ID 重复：${item.id}`);
      speciesIds.add(item.id);
      item.displayName = validateName(item.displayName, `${item.id} 名称`);
      requireCondition(isIntegerInRange(item.priceInStars, 1, MAX_PRICE), `${item.id} 价格须为 1 到 ${MAX_PRICE} 的整数`);
      requireCondition(typeof item.isListed === 'boolean', `${item.id} 上架状态无效`);
      requireCondition(MOVEMENT_STYLES.has(item.movementStyle), `${item.id} 移动类型不受支持`);
      requireCondition(item.actionLabels && typeof item.actionLabels === 'object' && !Array.isArray(item.actionLabels), `${item.id} 动作标签无效`);
      const actions = Object.keys(item.actionLabels);
      requireCondition(BASE_ACTIONS.every((action) => actions.includes(action)), `${item.id} 必须配置 greet、affection、move`);
      requireCondition(actions.every((action) => KNOWN_ACTIONS.has(action)), `${item.id} 含有客户端不支持的动作`);
      for (const action of actions) item.actionLabels[action] = validateName(item.actionLabels[action], `${item.id} 动作标签`);
    }

    const skinIds = new Set();
    for (const item of catalog.skins) {
      requireCondition(item && typeof item === 'object' && !Array.isArray(item), '皮肤条目格式无效');
      exactKeys(item, ['id', 'displayName', 'priceInStars', 'isListed'], '皮肤条目');
      requireCondition(typeof item.id === 'string' && SAFE_ID.test(item.id), `皮肤 ID 无效：${item.id}`);
      requireCondition(!skinIds.has(item.id), `皮肤 ID 重复：${item.id}`);
      skinIds.add(item.id);
      item.displayName = validateName(item.displayName, `${item.id} 名称`);
      const minimum = item.id === 'adventure' ? 0 : 1;
      requireCondition(isIntegerInRange(item.priceInStars, minimum, MAX_PRICE), `${item.id} 价格无效`);
      requireCondition(typeof item.isListed === 'boolean', `${item.id} 上架状态无效`);
    }
    requireCondition([...speciesIds].every((id) => !skinIds.has(id)), '伙伴和皮肤不能使用相同 ID');
    const baseSkin = catalog.skins.find((item) => item.id === 'adventure');
    requireCondition(baseSkin && baseSkin.priceInStars === 0 && baseSkin.isListed, 'adventure 必须保持免费且上架');
    return catalog;
  }

  function safeRelativePath(value) {
    requireCondition(typeof value === 'string' && value.length > 0, '资源路径为空');
    requireCondition(SAFE_ASSET_PATH.test(value), `资源路径含有不支持的字符：${value}`);
    requireCondition(!value.startsWith('/') && !value.includes('\\') && !value.includes('\0'), `资源路径无效：${value}`);
    const pieces = value.split('/');
    requireCondition(pieces.every((part) => part && part !== '.' && part !== '..'), `资源路径越界：${value}`);
    return value;
  }

  function validateIdentity(value) {
    requireCondition(typeof value === 'string', '资源身份无效');
    const parts = value.split('/');
    requireCondition(parts.length === 3 && SAFE_ID.test(parts[0]) && STAGES.has(parts[1]), `资源身份无效：${value}`);
    requireCondition(parts[1] === 'egg' ? parts[2] === 'base' : SAFE_ID.test(parts[2]) && parts[2] !== 'base', `资源身份无效：${value}`);
    return parts;
  }

  function validateManifest(manifest, catalog) {
    requireCondition(manifest && typeof manifest === 'object' && !Array.isArray(manifest), 'manifest.json 须为 JSON 对象');
    const manifestKeys = Object.keys(manifest).sort();
    const keysWithSource = ['schemaVersion', 'version', 'status', 'previews', 'packs', 'sourceSha256'].sort();
    const requiredKeys = ['schemaVersion', 'version', 'status', 'previews', 'packs'].sort();
    requireCondition(manifestKeys.length === requiredKeys.length || manifestKeys.length === keysWithSource.length, 'manifest.json 字段不完整或包含未知字段');
    const expectedKeys = manifestKeys.length === requiredKeys.length ? requiredKeys : keysWithSource;
    requireCondition(manifestKeys.every((key, index) => key === expectedKeys[index]), 'manifest.json 字段不完整或包含未知字段');
    requireCondition(manifest.schemaVersion === 1, 'manifest.json schemaVersion 必须为 1');
    requireCondition(typeof manifest.version === 'string' && /^[A-Za-z0-9_-]{1,64}$/.test(manifest.version), 'manifest version 无效');
    requireCondition(manifest.status === 'release' || manifest.status === 'published', '资源清单仍是 draft；正式包需要经过美术审核并以 release 模式构建');
    if (Object.hasOwn(manifest, 'sourceSha256')) requireCondition(typeof manifest.sourceSha256 === 'string' && /^[0-9a-f]{64}$/.test(manifest.sourceSha256), 'manifest sourceSha256 无效');
    requireCondition(manifest.previews && typeof manifest.previews === 'object' && !Array.isArray(manifest.previews), 'manifest previews 无效');
    requireCondition(manifest.packs && typeof manifest.packs === 'object' && !Array.isArray(manifest.packs), 'manifest packs 无效');
    requireCondition(Object.keys(manifest.previews).length <= 10_000 && Object.keys(manifest.packs).length <= 10_000, '资源清单条目数量超过限制');
    const speciesIds = new Set(catalog.species.map((item) => item.id));
    const skinIds = new Set(catalog.skins.map((item) => item.id));
    const files = new Map();

    const add = (path, bytes, sha256, type) => {
      safeRelativePath(path);
      const maximum = type === 'preview' ? 12 * 1024 * 1024 : 32 * 1024 * 1024;
      requireCondition(Number.isSafeInteger(bytes) && bytes > 0 && bytes <= maximum, `资源大小无效：${path}`);
      requireCondition(typeof sha256 === 'string' && /^[0-9a-f]{64}$/.test(sha256), `SHA-256 无效：${path}`);
      const old = files.get(path);
      if (old) {
        requireCondition(old.bytes === bytes && old.sha256 === sha256 && old.type === type, `资源路径重复且内容不一致：${path}`);
      } else {
        files.set(path, { path, bytes, sha256, type });
      }
    };

    for (const [identity, item] of Object.entries(manifest.previews)) {
      const parts = validateIdentity(identity);
      requireCondition(speciesIds.has(parts[0]), `预览引用未知伙伴：${identity}`);
      requireCondition(parts[1] === 'egg' ? parts[2] === 'base' : skinIds.has(parts[2]), `预览引用未知皮肤：${identity}`);
      requireCondition(item && typeof item === 'object' && !Array.isArray(item), `预览描述无效：${identity}`);
      exactKeys(item, ['path', 'bytes', 'sha256', 'width', 'height'], `预览 ${identity}`);
      requireCondition(Number.isSafeInteger(item.width) && item.width > 0 && item.width <= 1024, `预览宽度无效：${identity}`);
      requireCondition(Number.isSafeInteger(item.height) && item.height > 0 && item.height <= 1024, `预览高度无效：${identity}`);
      requireCondition(item.width * item.height * 4 <= 4 * 1024 * 1024, `预览像素超限：${identity}`);
      requireCondition(typeof item.path === 'string' && item.path.startsWith('previews/') && item.path.endsWith('.webp'), `预览格式无效：${identity}`);
      add(item.path, item.bytes, item.sha256, 'preview');
    }

    for (const [packId, item] of Object.entries(manifest.packs)) {
      const parts = packId.split('/');
      requireCondition(parts.length === 2 && SAFE_ID.test(parts[0]) && SAFE_ID.test(parts[1]) && speciesIds.has(parts[0]), `动画包 ID 无效：${packId}`);
      requireCondition(parts[1] === 'base' || skinIds.has(parts[1]), `动画包引用未知皮肤：${packId}`);
      requireCondition(item && typeof item === 'object' && !Array.isArray(item), `动画包描述无效：${packId}`);
      exactKeys(item, ['path', 'bytes', 'sha256', 'expandedBytes', 'entryCount', 'identities', 'dependencies'], `动画包 ${packId}`);
      requireCondition(typeof item.path === 'string' && item.path.startsWith('packs/') && item.path.endsWith('.zip'), `动画包路径无效：${packId}`);
      requireCondition(Number.isSafeInteger(item.expandedBytes) && item.expandedBytes > 0 && item.expandedBytes <= 32 * 1024 * 1024, `动画包展开大小无效：${packId}`);
      requireCondition(Number.isSafeInteger(item.entryCount) && item.entryCount > 0 && item.entryCount <= 512, `动画包条目数量无效：${packId}`);
      requireCondition(Array.isArray(item.identities) && item.identities.length > 0 && item.identities.length <= 3 && new Set(item.identities).size === item.identities.length, `动画包身份列表无效：${packId}`);
      for (const identity of item.identities) {
        const identityParts = validateIdentity(identity);
        requireCondition(identityParts[0] === parts[0], `动画包身份不匹配：${identity}`);
        requireCondition((identityParts[1] === 'egg' ? 'base' : identityParts[2]) === parts[1], `动画包皮肤不匹配：${identity}`);
        requireCondition(Object.hasOwn(manifest.previews, identity), `动画身份缺少预览：${identity}`);
      }
      requireCondition(Array.isArray(item.dependencies) && new Set(item.dependencies).size === item.dependencies.length, `动画包依赖列表无效：${packId}`);
      requireCondition(item.dependencies.every((dependency) => typeof dependency === 'string' && dependency !== packId), `动画包依赖无效：${packId}`);
      add(item.path, item.bytes, item.sha256, 'pack');
    }

    for (const [packId, item] of Object.entries(manifest.packs)) {
      for (const dependency of item.dependencies) {
        requireCondition(Object.hasOwn(manifest.packs, dependency), `缺少动画包依赖：${dependency}`);
        requireCondition(manifest.packs[dependency].dependencies.length === 0, `动画包依赖层级无效：${packId}`);
      }
    }

    const listedSpecies = new Set(catalog.species.filter((item) => item.isListed).map((item) => item.id));
    const listedSkins = new Set(catalog.skins.filter((item) => item.isListed).map((item) => item.id));
    for (const species of listedSpecies) {
      requireCondition(Object.hasOwn(manifest.previews, `${species}/egg/base`), `缺少伙伴蛋形预览：${species}`);
      for (const stage of ['juvenile', 'growing', 'adult']) {
        for (const skin of listedSkins) {
          requireCondition(Object.hasOwn(manifest.previews, `${species}/${stage}/${skin}`), `缺少已上架商品预览：${species}/${stage}/${skin}`);
          requireCondition(Object.hasOwn(manifest.packs, `${species}/${skin}`), `缺少已上架商品动画包：${species}/${skin}`);
        }
      }
    }

    requireCondition(files.size <= MAX_FILES - 2, '资源文件数量超过限制');
    let expandedTotal = 0;
    for (const file of files.values()) expandedTotal += file.bytes;
    requireCondition(expandedTotal <= MAX_UNCOMPRESSED - 1_000_000, '资源总大小超过 ZIP 限制');
    return files;
  }

  const CRC_TABLE = (() => {
    const table = new Uint32Array(256);
    for (let i = 0; i < 256; i++) {
      let value = i;
      for (let bit = 0; bit < 8; bit++) value = (value & 1) ? (0xedb88320 ^ (value >>> 1)) : (value >>> 1);
      table[i] = value >>> 0;
    }
    return table;
  })();

  function crc32(bytes) {
    let crc = 0xffffffff;
    for (const value of bytes) crc = CRC_TABLE[(crc ^ value) & 0xff] ^ (crc >>> 8);
    return (crc ^ 0xffffffff) >>> 0;
  }

  function makeLocalEntry(name, bytes, offset) {
    const encoder = new TextEncoder();
    const nameBytes = encoder.encode(name);
    requireCondition(nameBytes.length <= 0xffff && bytes.length <= 0xffffffff, `ZIP 条目超限：${name}`);
    requireCondition(offset + 30 + nameBytes.length + bytes.length <= 0xffffffff, '候选 ZIP 超过 ZIP32 大小限制');
    const crc = crc32(bytes);
    const local = new Uint8Array(30 + nameBytes.length);
    const view = new DataView(local.buffer);
    view.setUint32(0, 0x04034b50, true);
    view.setUint16(4, 20, true);
    view.setUint16(6, 0x0800, true);
    view.setUint16(8, 0, true);
    view.setUint16(10, 0, true);
    view.setUint16(12, 0x0021, true);
    view.setUint32(14, crc, true);
    view.setUint32(18, bytes.length, true);
    view.setUint32(22, bytes.length, true);
    view.setUint16(26, nameBytes.length, true);
    view.setUint16(28, 0, true);
    local.set(nameBytes, 30);
    const record = { nameBytes, crc, size: bytes.length, offset };
    return { local, bytes, record, nextOffset: offset + local.length + bytes.length };
  }

  function makeCentralEntry(record) {
    const central = new Uint8Array(46 + record.nameBytes.length);
    const view = new DataView(central.buffer);
    view.setUint32(0, 0x02014b50, true);
    view.setUint16(4, 0x0314, true);
    view.setUint16(6, 20, true);
    view.setUint16(8, 0x0800, true);
    view.setUint16(10, 0, true);
    view.setUint16(12, 0, true);
    view.setUint16(14, 0x0021, true);
    view.setUint32(16, record.crc, true);
    view.setUint32(20, record.size, true);
    view.setUint32(24, record.size, true);
    view.setUint16(28, record.nameBytes.length, true);
    view.setUint16(30, 0, true);
    view.setUint16(32, 0, true);
    view.setUint16(34, 0, true);
    view.setUint16(36, 0, true);
    view.setUint32(38, 0o100644 << 16, true);
    view.setUint32(42, record.offset, true);
    central.set(record.nameBytes, 46);
    return central;
  }

  function makeEndRecord(count, centralSize, centralOffset) {
    requireCondition(count <= 0xffff && centralSize <= 0xffffffff && centralOffset <= 0xffffffff, '候选 ZIP 超过 ZIP32 限制');
    const end = new Uint8Array(22);
    const view = new DataView(end.buffer);
    view.setUint32(0, 0x06054b50, true);
    view.setUint16(4, 0, true);
    view.setUint16(6, 0, true);
    view.setUint16(8, count, true);
    view.setUint16(10, count, true);
    view.setUint32(12, centralSize, true);
    view.setUint32(16, centralOffset, true);
    view.setUint16(20, 0, true);
    return end;
  }

  function getLimits() {
    return { MAX_PRICE, MAX_FILES, MAX_UNCOMPRESSED, MAX_RELEASE_ZIP };
  }

  // Index only the selected directory. Importing a previous package may also
  // consume catalog.json; replacing assets never replaces the edited catalog.
  function indexAssetFolder(fileList) {
    const files = Array.from(fileList);
    requireCondition(files.length > 0, '所选文件夹为空');
    let rootName = null;
    const mapping = new Map();
    for (const file of files) {
      const parts = (file.webkitRelativePath || file.name).split('/');
      if (file.webkitRelativePath) {
        requireCondition(parts.length >= 2, '请选择解压后的文件夹本身');
        if (rootName === null) rootName = parts[0];
        requireCondition(parts[0] === rootName, '一次只能选择一个文件夹');
        parts.shift();
      }
      const relative = parts.join('/');
      if (relative !== 'catalog.json' && relative !== 'manifest.json' &&
          !relative.startsWith('previews/') && !relative.startsWith('packs/')) continue;
      safeRelativePath(relative);
      requireCondition(!mapping.has(relative), `文件夹中有重复路径：${relative}`);
      mapping.set(relative, file);
      requireCondition(mapping.size <= MAX_FILES, '资源文件数量超过限制');
    }
    return { files: mapping, name: rootName || '所选资源文件夹' };
  }

  function catalogChanges(before, after) {
    const changes = [];
    for (const type of ['species', 'skins']) {
      const previous = new Map(before[type].map((item) => [item.id, item]));
      for (const item of after[type]) {
        const old = previous.get(item.id);
        const fields = [];
        if (!old) fields.push('新增');
        else {
          if (item.displayName !== old.displayName) fields.push(`名称：${old.displayName} → ${item.displayName}`);
          if (item.priceInStars !== old.priceInStars) fields.push(`价格：${old.priceInStars} → ${item.priceInStars} 颗星星`);
        }
        if ((!old && item.isListed) || (old && item.isListed !== old.isListed)) {
          fields.push(item.isListed ? '上架' : '下架');
        }
        if (!old && !item.isListed) fields.push('暂不上架');
        if (fields.length) changes.push({ type, id: item.id, name: item.displayName, fields });
      }
    }
    return changes;
  }

  function canDiscardNewProduct(protectedCatalog, manifest, type, id) {
    requireCondition(type === 'species' || type === 'skins', '商品类型无效');
    if (id === 'adventure' || protectedCatalog[type].some((item) => item.id === id)) return false;
    const referenced = (key) => {
      const parts = key.split('/');
      return type === 'species' ? parts[0] === id : parts[parts.length - 1] === id;
    };
    return !Object.keys(manifest?.previews || {}).some(referenced) &&
      !Object.keys(manifest?.packs || {}).some(referenced);
  }

  function draftActionState(snapshot, connected = true) {
    const hasDraft = Boolean(snapshot?.draft);
    const activeJob = snapshot?.job && ['queued', 'running'].includes(snapshot.job.status);
    const label = hasDraft
      ? '打开审阅预览'
      : activeJob
        ? (snapshot.job.kind === 'draft' ? '正在生成审阅预览…' : '工作台处理中…')
        : '生成审阅预览';
    return {
      label,
      disabled: !connected || !snapshot?.source?.sha256 || (!hasDraft && Boolean(activeJob)),
    };
  }

  function markReviewBatch(reviewedIds, targetIds, identityIds) {
    const allowed = new Set(identityIds);
    const reviewed = new Set([...reviewedIds].filter((id) => allowed.has(id)));
    const addedIds = [];
    for (const id of targetIds) {
      if (!allowed.has(id) || reviewed.has(id)) continue;
      reviewed.add(id);
      addedIds.push(id);
    }
    return { reviewedIds: [...reviewed], addedIds };
  }

  function reviewApprovalState({ identityIds, reviewedIds, reviewer, confirmed, busy = false, approved = false }) {
    const identities = new Set(identityIds);
    const reviewed = new Set([...reviewedIds].filter((id) => identities.has(id)));
    const remaining = identities.size - reviewed.size;
    const missing = [];
    if (remaining) missing.push(`还有 ${remaining} 项未标记`);
    if (!reviewer.trim()) missing.push('请填写审核人');
    if (!confirmed) missing.push('请勾选审核确认');
    const hint = approved ? '审核已确认' : busy ? '处理中，请稍候' : !identities.size ? '请先打开审阅预览' : missing.join(' · ') || '可以确认审核';
    return {
      total: identities.size,
      reviewedCount: reviewed.size,
      disabled: approved || busy || !identities.size || missing.length > 0,
      hint,
    };
  }

  return {
    validateCatalog,
    validateManifest,
    parseJson,
    safeRelativePath,
    crc32,
    makeLocalEntry,
    makeCentralEntry,
    makeEndRecord,
    getLimits,
    indexAssetFolder,
    catalogChanges,
    canDiscardNewProduct,
    draftActionState,
    markReviewBatch,
    reviewApprovalState,
  };
});
