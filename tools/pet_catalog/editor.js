(() => {
  'use strict';
  const core = window.PetCatalogEditorCore;
  const byId = (id) => document.getElementById(id);
  const utf8 = new TextEncoder();
  const clone = (value) => JSON.parse(JSON.stringify(value));
  const state = {
    catalog: null, baseline: null, protectedCatalog: null, started: false,
    isInitial: true, sourceName: '', savedFingerprint: '', step: 'start', category: 'species',
    manifest: null, manifestBytes: null, assetFiles: new Map(), assetName: '', assetReadError: '',
    workbenchBuildKey: null,
    ready: false, busy: false, loading: false, artifact: null, editingId: null,
    formFingerprint: '', replacement: null,
  };
  const productForm = byId('product-form');
  let bootstrap;
  let workbenchRelease = null;

  function canonicalJson(value) {
    if (Array.isArray(value)) return `[${value.map(canonicalJson).join(',')}]`;
    if (value && typeof value === 'object') {
      return `{${Object.keys(value).sort().map((key) => `${JSON.stringify(key)}:${canonicalJson(value[key])}`).join(',')}}`;
    }
    return JSON.stringify(value);
  }

  function status(id, message, kind = '') {
    const node = byId(id);
    node.textContent = message;
    node.className = `status${kind ? ` ${kind}` : ''}`;
    node.hidden = !message;
  }

  function element(tag, className, text) {
    const node = document.createElement(tag);
    if (className) node.className = className;
    if (text !== undefined) node.textContent = text;
    return node;
  }

  function action(label, callback, className = 'quiet') {
    const button = element('button', `button ${className}`, label);
    button.type = 'button';
    button.addEventListener('click', callback);
    return button;
  }

  function lockWorkspace() {
    byId('workspace').inert = state.busy || state.loading;
    byId('workspace').setAttribute('aria-busy', String(state.busy || state.loading));
  }

  function formValue() {
    return JSON.stringify([...new FormData(productForm)]);
  }

  function hasFormChanges() {
    // Inputs have stable IDs as well as names for FormData.
    return !productForm.hidden && formValue() !== state.formFingerprint;
  }

  function hasUnsavedChanges() {
    return state.started && (hasFormChanges() || canonicalJson(state.catalog) !== state.savedFingerprint);
  }

  function finishFormFirst() {
    if (hasFormChanges()) {
      status('form-error', '请先保存这条修改，或点击“取消”后再继续。', 'warning');
      productForm.scrollIntoView({ block: 'center' });
      byId('save-product').focus();
      return false;
    }
    closeForm();
    return true;
  }

  function goTo(step, focus = true) {
    if (state.loading || state.busy || (step !== 'start' && !state.started)) return;
    if (!finishFormFirst()) return;
    state.step = step;
    for (const name of ['start', 'edit', 'publish']) byId(`stage-${name}`).hidden = name !== step;
    document.querySelectorAll('[data-step]').forEach((button) => {
      if (button.dataset.step === step) button.setAttribute('aria-current', 'step');
      else button.removeAttribute('aria-current');
    });
    if (step === 'publish') updateReadiness();
    if (focus) byId(`${step}-title`).focus({ preventScroll: true });
    window.scrollTo({ top: 0, behavior: 'instant' });
  }

  function invalidatePackage() {
    if (state.artifact) status('generate-status', '内容或素材已改变，请重新生成 ZIP，使用新文件发布。', 'warning');
    state.artifact = null;
    byId('release-step').open = false;
    byId('action-step').open = false;
    byId('release-filename').value = 'pet-assets-candidate.zip';
    byId('release-reminder').textContent = '请先生成本次 ZIP，再上传附件。';
    updatePublishFields();
  }

  function updateChanges() {
    if (!state.catalog) return;
    const changes = core.catalogChanges(state.baseline, state.catalog);
    const title = changes.length ? `本次有 ${changes.length} 项商品变更` : (state.isInitial ? '首次发布初始目录' : '本次尚未修改商品信息');
    byId('change-count').textContent = title;
    byId('review-title').textContent = title;
    byId('change-list').replaceChildren(...changes.map((change) => element('li', '', `${change.name}（${change.id}）：${change.fields.join('；')}`)));
    if (!changes.length) byId('change-list').append(element('li', '', `${state.catalog.species.length} 个伙伴，${state.catalog.skins.length} 款皮肤。${state.isInitial ? '将使用当前目录进行首次发布。' : '如仅更换素材，可以继续生成资源包。'}`));
    byId('session-label').textContent = state.started ? `${state.isInitial ? '首次发布' : '更新已有目录'} · 所有修改待发布` : '尚未开始 · 不会自动发布';
  }

  function changed() {
    invalidatePackage();
    updateChanges();
    updateReadiness();
  }

  function renderProducts() {
    closeForm();
    const list = byId('product-list');
    const query = byId('product-search').value.trim().toLocaleLowerCase();
    const products = state.catalog[state.category].filter((item) => `${item.displayName} ${item.id}`.toLocaleLowerCase().includes(query));
    const baseline = new Map(state.baseline[state.category].map((item) => [item.id, item]));
    list.replaceChildren(...products.map((item) => {
      const article = element('article', 'product');
      article.dataset.id = item.id;
      const row = element('div', 'product-row');
      const identity = element('div', 'product-identity');
      identity.append(element('div', 'product-name', item.displayName), element('div', 'product-id', item.id));
      const price = element('div', 'price', item.priceInStars === 0 ? '免费' : String(item.priceInStars));
      if (item.priceInStars !== 0) price.append(element('small', '', '星星'));
      const old = baseline.get(item.id);
      const pending = !old || old.isListed !== item.isListed;
      const label = !old ? (item.isListed ? '新增 · 待上架' : '新增 · 未上架') : (pending ? (item.isListed ? '待上架' : '待下架') : (item.isListed ? '目录中上架' : '目录中下架'));
      const badge = element('span', `badge ${pending ? 'pending' : item.isListed ? 'listed' : ''}`, label);
      const actions = element('div', 'row-actions');
      const edit = action('修改', () => openForm(item, article));
      edit.setAttribute('aria-label', `修改${item.displayName}`);
      const toggle = action(item.isListed ? '下架' : '上架', () => {
        if (!finishFormFirst()) return;
        item.isListed = !item.isListed;
        changed();
        renderProducts();
        status('edit-status', item.isListed ? `“${item.displayName}”已设为上架。完成发布后才会生效，发布前会检查素材是否齐全。` : `“${item.displayName}”已设为下架。完成发布后停止新的领取和购买，已拥有者仍可使用。`);
      });
      toggle.setAttribute('aria-label', `${item.isListed ? '下架' : '上架'}${item.displayName}`);
      if (state.category === 'skins' && item.id === 'adventure') {
        toggle.textContent = '常驻免费';
        toggle.disabled = true;
      }
      actions.append(edit, toggle);
      row.append(identity, price, badge, actions);
      article.append(row);
      return article;
    }));
    if (!products.length) list.append(element('div', 'empty', '没有找到匹配的内容。试试其他名称或清空搜索。'));
    byId('list-count').textContent = `显示 ${products.length} / ${state.catalog[state.category].length} 项 · 状态来自本次目录，发布后才会生效`;
    document.querySelectorAll('[data-category]').forEach((button) => {
      button.setAttribute('aria-pressed', String(button.dataset.category === state.category));
      button.textContent = `${button.dataset.category === 'species' ? '伙伴' : '皮肤'}（${state.catalog[button.dataset.category].length}）`;
    });
    byId('show-add').textContent = state.category === 'species' ? '添加伙伴' : '添加皮肤';
  }

  function closeForm() {
    productForm.hidden = true;
    byId('stage-edit').insertBefore(productForm, byId('edit-status'));
    state.editingId = null;
    byId('discard-new')?.remove();
  }

  function openForm(item = null, article = null) {
    if (!finishFormFirst()) return;
    state.editingId = item?.id || null;
    productForm.reset();
    const noun = state.category === 'species' ? '伙伴' : '皮肤';
    byId('form-title').textContent = `${item ? '修改' : '添加'}${noun}${item ? `：${item.displayName}` : ''}`;
    byId('form-description').textContent = item ? '保存后会加入本次修改，发布后才会在 App 中生效。' : '先填写商品信息，新增内容默认不上架。图片与动画准备好后，再在列表中上架。';
    byId('product-name').value = item?.displayName || '';
    byId('product-name').placeholder = state.category === 'species' ? '例如：小水獭' : '例如：极光';
    byId('product-price').value = item?.priceInStars ?? 100;
    byId('product-price').disabled = item?.id === 'adventure';
    byId('product-price').min = item?.id === 'adventure' ? '0' : '1';
    byId('product-id').value = item?.id || '';
    byId('product-id').placeholder = state.category === 'species' ? '例如：otter' : '例如：aurora';
    byId('product-id').disabled = Boolean(item);
    byId('id-field').hidden = Boolean(item);
    byId('movement-field').hidden = Boolean(item) || state.category !== 'species';
    byId('product-movement').disabled = Boolean(item) || state.category !== 'species';
    byId('price-help').textContent = item?.id === 'adventure' ? '基础外观永久免费，不能改价或下架。' : state.category === 'skins' ? '同一款付费皮肤，每只伙伴分别购买。' : '其他伙伴用星星购买；每位用户仍可任选一个伙伴免费领取。';
    byId('save-product').textContent = item ? '保存修改' : '添加到目录';
    status('form-error', '');
    if (article) article.append(productForm);
    if (item && core.canDiscardNewProduct(state.protectedCatalog, state.manifest, state.category, item.id)) {
      const discard = action('撤销本次新增', () => {
        state.catalog[state.category] = state.catalog[state.category].filter((value) => value.id !== item.id);
        changed();
        renderProducts();
        status('edit-status', `已撤销本次新增的“${item.displayName}”。`);
      }, 'quiet danger');
      discard.id = 'discard-new';
      productForm.querySelector('.form-actions').append(discard);
    }
    productForm.hidden = false;
    state.formFingerprint = formValue();
    byId('product-name').focus();
  }

  function saveProduct(event) {
    event.preventDefault();
    const next = clone(state.catalog);
    const items = next[state.category];
    try {
      const displayName = byId('product-name').value.trim();
      const priceInStars = Number(byId('product-price').value);
      if (state.editingId) {
        const item = items.find((value) => value.id === state.editingId);
        item.displayName = displayName;
        item.priceInStars = priceInStars;
      } else {
        const id = byId('product-id').value.trim();
        if ([...next.species, ...next.skins].some((item) => item.id === id)) throw new Error('这个编号已被使用。请换一个新编号，已有编号不可复用。');
        const item = { id, displayName, priceInStars, isListed: false };
        if (state.category === 'species') {
          item.movementStyle = byId('product-movement').value;
          item.actionLabels = { greet: '打招呼', affection: '摸摸它', move: { ground: '走一走', flight: '飞一圈', shortFlight: '短飞一段', slither: '游一游' }[item.movementStyle] };
        }
        items.push(item);
      }
      core.validateCatalog(next);
      const wasNew = !state.editingId;
      state.catalog = next;
      changed();
      renderProducts();
      status('edit-status', wasNew ? `已添加“${displayName}”，暂不上架。可以先保存编辑稿，准备好对应素材后再上架并发布。` : `已保存“${displayName}”的修改。完成“打包与发布”后才会在 App 生效。`);
    } catch (error) { status('form-error', error.message, 'error'); }
  }

  function readErrorMessage(error) {
    if (/draft/.test(error)) return '这份素材还在草稿阶段，暂时不能发布。请先完成素材审核并生成正式资源，再重新选择文件夹。';
    if (/缺少|找不到|missing/.test(error)) return '资源不完整，暂时不能发布。请补齐对应的预览图和动画包，再选择完整资源文件夹。新增内容也可先保持下架。';
    return '资源未通过检查。请查看具体原因，修正后重新选择资源文件夹；编辑内容仍然保留。';
  }

  function updateReadiness() {
    state.ready = false;
    byId('asset-details').hidden = true;
    byId('asset-folder-name').textContent = state.assetName || '还没有选择图片与动画';
    byId('asset-help').textContent = state.workbenchBuildKey ? '由本地工作台生成并校验。' : '导入上一版资源文件夹。';
    try {
      core.validateCatalog(state.catalog);
      if (state.assetReadError) throw new Error(state.assetReadError);
      if (!state.manifest) {
        status('asset-status', '下一步：选择完整资源文件夹。素材还没准备好时，可先保存编辑稿。', 'warning');
      } else {
        const references = core.validateManifest(state.manifest, state.catalog);
        if (state.workbenchBuildKey && window.PetAssetWorkbench?.available) {
          state.ready = true;
          status('asset-status', `正式资源就绪：${references.size} 个文件。打包时由本机逐项校验。`);
        } else {
          let total = 0;
          for (const asset of references.values()) {
            const file = state.assetFiles.get(asset.path);
            if (!file) throw new Error(`缺少文件：${asset.path}`);
            if (file.size !== asset.bytes) throw new Error(`文件大小不符：${asset.path}`);
            total += file.size;
          }
          state.ready = true;
          status('asset-status', `资源就绪：${references.size} 个文件 · ${(total / 1024 / 1024).toFixed(1)} MiB`);
        }
      }
    } catch (error) {
      status('asset-status', readErrorMessage(error.message), 'error');
      byId('asset-details').hidden = false;
      byId('asset-error-detail').textContent = error.message;
    }
    byId('generate').disabled = !state.ready || state.busy || state.loading;
  }

  async function readJson(file, label, maxBytes) {
    if (file.size > maxBytes) throw new Error(`${label} 超过大小限制`);
    const raw = await file.arrayBuffer();
    const bytes = new Uint8Array(raw);
    if (bytes.length >= 3 && bytes[0] === 0xef && bytes[1] === 0xbb && bytes[2] === 0xbf) throw new Error(`${label} 不能带 UTF-8 BOM`);
    return { value: core.parseJson(new TextDecoder('utf-8', { fatal: true }).decode(bytes), label), raw };
  }

  function applyCatalog(catalog, sourceName, isInitial = false) {
    core.validateCatalog(catalog);
    state.catalog = catalog;
    state.baseline = clone(catalog);
    state.protectedCatalog = clone(catalog);
    state.savedFingerprint = canonicalJson(catalog);
    state.sourceName = sourceName;
    state.isInitial = isInitial;
    state.started = true;
    state.category = 'species';
    state.manifest = null;
    state.manifestBytes = null;
    state.assetFiles = new Map();
    state.workbenchBuildKey = null;
    state.assetName = '';
    state.assetReadError = '';
    byId('product-search').value = '';
    byId('catalog-source-name').textContent = `当前目录：${sourceName} · ${catalog.species.length} 个伙伴，${catalog.skins.length} 款皮肤`;
    byId('resume-edit').hidden = false;
    document.querySelectorAll('[data-step]').forEach((button) => { button.disabled = false; });
    status('edit-status', '');
    status('load-status', '');
    status('generate-status', '');
    invalidatePackage();
    renderProducts();
    updateChanges();
    if (workbenchRelease) applyWorkbenchRelease(workbenchRelease);
  }

  async function applyAssets(indexed) {
    state.workbenchBuildKey = null;
    state.assetName = indexed.name;
    state.assetFiles = indexed.files;
    state.manifest = null;
    state.manifestBytes = null;
    state.assetReadError = '';
    try {
      const file = indexed.files.get('manifest.json');
      if (!file) throw new Error('文件夹根目录缺少 manifest.json。请选择直接包含 manifest.json、previews、packs 的文件夹。');
      const { value, raw } = await readJson(file, 'manifest.json', 4_000_000);
      state.manifest = value;
      state.manifestBytes = raw;
    } catch (error) { state.assetReadError = error.message; }
    invalidatePackage();
    updateReadiness();
  }

  async function importFiles(input, operation) {
    if (state.busy || state.loading || !input.files?.length) return;
    state.loading = true;
    lockWorkspace();
    try {
      if (operation === 'catalog') {
        const file = input.files[0];
        const { value } = await readJson(file, 'catalog.json', 1_000_000);
        applyCatalog(value, file.name);
      } else {
        const indexed = core.indexAssetFolder(input.files);
        if (operation === 'previous') {
          const file = indexed.files.get('catalog.json');
          if (!file) throw new Error('这里需要上一版 ZIP 解压后的文件夹，根目录应有 catalog.json。首次发布请使用初始目录；单独的编辑稿请用“导入之前保存的编辑稿”。');
          const { value } = await readJson(file, 'catalog.json', 1_000_000);
          applyCatalog(value, `${indexed.name}/catalog.json`);
        }
        await applyAssets(indexed);
      }
    } catch (error) {
      status(operation === 'assets' ? 'asset-status' : 'load-status', error.message, 'error');
      if (operation === 'assets') {
        state.assetReadError = error.message;
        invalidatePackage();
        updateReadiness();
      }
      return;
    } finally {
      input.value = '';
      state.loading = false;
      lockWorkspace();
    }
    updateReadiness();
    if (operation !== 'assets') {
      goTo('edit');
      if (operation === 'previous') status('edit-status', state.ready ? '已一起读取上一版的目录和素材。修改完成后可以直接进入“打包与发布”。' : '目录已读取，可以开始修改。素材还需处理，具体原因见“打包与发布”。', state.ready ? '' : 'warning');
    }
  }

  function replaceSession(callback) {
    if (state.loading || state.busy) return;
    if (hasUnsavedChanges()) {
      state.replacement = callback;
      byId('replace-dialog').showModal();
    } else callback();
  }

  function rememberExport() {
    state.savedFingerprint = canonicalJson(state.catalog);
    // Once exported, a new ID may have been handed off or published elsewhere.
    state.protectedCatalog = clone(state.catalog);
  }

  function writeBlobDownload(chunks, filename, mime = 'application/zip') {
    const url = URL.createObjectURL(new Blob(chunks, { type: mime }));
    const link = element('a');
    link.href = url;
    link.download = filename;
    link.click();
    window.setTimeout(() => URL.revokeObjectURL(url), 60_000);
  }

  function downloadEditedCatalog() {
    if (!finishFormFirst()) return;
    try {
      core.validateCatalog(state.catalog);
      writeBlobDownload([utf8.encode(`${canonicalJson(state.catalog)}\n`)], 'catalog-edited.json', 'application/json');
      rememberExport();
      status(state.step === 'publish' ? 'generate-status' : 'edit-status', '编辑稿已下载为 catalog-edited.json。下次从“准备内容”导入它即可继续；它还不是发布 ZIP。');
    } catch (error) { status(state.step === 'publish' ? 'generate-status' : 'edit-status', error.message, 'error'); }
  }

  function updatePublishFields() {
    const tag = byId('release-tag');
    const valid = /^pet-assets-[A-Za-z0-9._-]+$/.test(tag.value);
    tag.setCustomValidity(valid ? '' : '标签须以 pet-assets- 开头，只使用字母、数字、点、下划线或连字符。');
    byId('action-tag').textContent = valid ? tag.value : '请先填写有效的资源标签';
    byId('action-filename').textContent = byId('release-filename').value;
  }

  async function generateCandidate() {
    if (state.busy || state.loading) return;
    if (state.workbenchBuildKey && window.PetAssetWorkbench?.available) {
      await generateWorkbenchCandidate();
      return;
    }
    let writable = null;
    let outputName = 'pet-assets-candidate.zip';
    try {
      updateReadiness();
      if (!state.ready) throw new Error('请先按上方说明补齐资源，再生成 ZIP。');
      if (!window.crypto?.subtle) throw new Error('当前浏览器不能校验资源，请使用新版 Chrome 或 Edge 打开本页面。');
      const references = core.validateManifest(state.manifest, state.catalog);
      const ordered = [...references.values()].sort((a, b) => a.path.localeCompare(b.path));
      const catalogBytes = utf8.encode(`${canonicalJson(state.catalog)}\n`);
      const manifestBytes = new Uint8Array(state.manifestBytes);
      const names = ['catalog.json', 'manifest.json', ...ordered.map((item) => item.path)];
      const sizes = [catalogBytes.length, manifestBytes.length, ...ordered.map((item) => item.bytes)];
      const zipSize = names.reduce((sum, name, i) => sum + 76 + utf8.encode(name).length * 2 + sizes[i], 22);
      if (zipSize > core.getLimits().MAX_RELEASE_ZIP) throw new Error('资源包超过 1.9 GB 限制，请联系维护者拆分资源方案。');
      invalidatePackage();
      state.busy = true;
      lockWorkspace();
      let handle = null;
      if (typeof window.showSaveFilePicker === 'function') {
        handle = await window.showSaveFilePicker({ suggestedName: outputName, types: [{ description: '小伙伴资源 ZIP', accept: { 'application/zip': ['.zip'] } }] });
        outputName = handle.name;
        if (!/^[A-Za-z0-9._-]+\.zip$/.test(outputName)) throw new Error('文件名请使用英文字母、数字、点、下划线或连字符，并以 .zip 结尾，例如 pet-assets-candidate.zip。');
      } else if (zipSize > 400 * 1024 * 1024) throw new Error('这个资源包较大，请使用新版 Chrome 或 Edge 直接保存 ZIP。');
      byId('progress').hidden = false;
      byId('progress').value = 0;
      status('generate-status', '正在核对素材并生成 ZIP，请保持页面打开。');
      const chunks = [];
      const centralEntries = [];
      let offset = 0;
      if (handle) writable = await handle.createWritable();
      const write = async (bytes) => { if (writable) await writable.write(bytes); else chunks.push(bytes); };
      const addEntry = async (name, bytes) => {
        const entry = core.makeLocalEntry(name, bytes, offset);
        await write(entry.local);
        await write(entry.bytes);
        centralEntries.push(core.makeCentralEntry(entry.record));
        offset = entry.nextOffset;
      };
      await addEntry('catalog.json', catalogBytes);
      await addEntry('manifest.json', manifestBytes);
      for (let i = 0; i < ordered.length; i++) {
        const expected = ordered[i];
        byId('progress-label').textContent = `正在校验并打包：${i + 1} / ${ordered.length} 个文件`;
        await new Promise((resolve) => window.setTimeout(resolve, 0));
        const file = state.assetFiles.get(expected.path);
        if (!file || file.size !== expected.bytes) throw new Error(`文件缺失或大小不符：${expected.path}`);
        const bytes = new Uint8Array(await file.arrayBuffer());
        const hash = await crypto.subtle.digest('SHA-256', bytes);
        const actual = Array.from(new Uint8Array(hash), (part) => part.toString(16).padStart(2, '0')).join('');
        if (actual !== expected.sha256) throw new Error(`文件内容与清单不一致：${expected.path}。请重新导入正确的完整资源。`);
        await addEntry(expected.path, bytes);
        byId('progress').value = Math.floor((i + 1) / ordered.length * 100);
      }
      const centralOffset = offset;
      let centralSize = 0;
      for (const entry of centralEntries) { centralSize += entry.length; await write(entry); }
      await write(core.makeEndRecord(centralEntries.length, centralSize, centralOffset));
      if (writable) { await writable.close(); writable = null; }
      else writeBlobDownload(chunks, outputName);
      state.artifact = { name: outputName };
      rememberExport();
      byId('release-filename').value = outputName;
      updatePublishFields();
      byId('progress').value = 100;
      byId('progress-label').textContent = 'ZIP 已生成';
      status('generate-status', `已生成 ${outputName}（${(zipSize / 1024 / 1024).toFixed(1)} MiB）。接下来上传到 GitHub Release。`);
      byId('release-reminder').textContent = `请上传刚生成的 ${outputName}，上传后继续第 3 步。`;
      byId('release-step').open = true;
    } catch (error) {
      if (writable) { try { await writable.abort(); } catch (_) { /* Preserve the original failure. */ } }
      status('generate-status', error.name === 'AbortError' ? '已取消保存。准备好后可重新生成 ZIP。' : error.message, error.name === 'AbortError' ? '' : 'error');
      byId('progress-label').textContent = '';
    } finally {
      state.busy = false;
      lockWorkspace();
      updateReadiness();
    }
  }

  async function generateWorkbenchCandidate() {
    if (!finishFormFirst()) return;
    try {
      updateReadiness();
      if (!state.ready) throw new Error('请先完成素材审核并生成正式目录。');
      invalidatePackage();
      state.busy = true;
      lockWorkspace();
      byId('progress').hidden = false;
      byId('progress').value = 8;
      byId('progress-label').textContent = '正在本机校验并打包…';
      status('generate-status', '正在生成候选 ZIP…');
      const result = await window.PetAssetWorkbench.packageCatalog(state.catalog, state.workbenchBuildKey);
      const link = element('a');
      link.href = result.downloadUrl;
      link.click();
      state.artifact = { name: result.fileName };
      rememberExport();
      byId('release-filename').value = result.fileName;
      updatePublishFields();
      byId('progress').value = 100;
      byId('progress-label').textContent = `已保存至 ${result.relativePath}`;
      status('generate-status', `候选 ZIP 已生成并通过校验（${(result.bytes / 1024 / 1024).toFixed(1)} MiB）。`);
      byId('release-reminder').textContent = `上传刚下载的 ${result.fileName}。`;
      byId('release-step').open = true;
    } catch (error) {
      status('generate-status', error.message, 'error');
      byId('progress-label').textContent = '';
    } finally {
      state.busy = false;
      lockWorkspace();
      updateReadiness();
    }
  }

  function applyWorkbenchRelease(detail) {
    if (!state.started) return;
    if (!detail) {
      if (!state.workbenchBuildKey) return;
      state.workbenchBuildKey = null;
      state.manifest = null;
      state.manifestBytes = null;
      state.assetFiles = new Map();
      state.assetName = '';
      state.assetReadError = '源素材已变化，正式构建需要重新审核。';
      invalidatePackage();
      updateReadiness();
      return;
    }
    state.workbenchBuildKey = detail.build.key;
    state.assetName = detail.build.relativePath;
    state.assetFiles = new Map();
    state.manifest = detail.manifest;
    state.manifestBytes = utf8.encode(`${canonicalJson(detail.manifest)}\n`);
    state.assetReadError = '';
    invalidatePackage();
    updateReadiness();
  }

  // File selections are always explicit; the bootstrap is the only embedded data.
  byId('start-first').addEventListener('click', () => replaceSession(() => {
    if (!bootstrap) return;
    applyCatalog(clone(bootstrap), '首次发布模板（bootstrap.json）', true);
    goTo('edit');
  }));
  byId('import-previous').addEventListener('click', () => replaceSession(() => byId('previous-folder').click()));
  byId('choose-catalog').addEventListener('click', () => replaceSession(() => byId('catalog-file').click()));
  byId('choose-assets').addEventListener('click', () => byId('asset-folder').click());
  for (const [id, operation] of [['catalog-file', 'catalog'], ['previous-folder', 'previous'], ['asset-folder', 'assets']]) {
    byId(id).addEventListener('change', (event) => { void importFiles(event.target, operation); });
  }
  byId('keep-edits').addEventListener('click', () => { byId('replace-dialog').close(); state.replacement = null; });
  byId('replace-edits').addEventListener('click', () => {
    const next = state.replacement;
    state.replacement = null;
    byId('replace-dialog').close();
    next?.();
  });
  byId('replace-dialog').addEventListener('cancel', () => { state.replacement = null; });
  document.querySelectorAll('[data-step]').forEach((button) => button.addEventListener('click', () => goTo(button.dataset.step)));
  document.querySelectorAll('[data-go]').forEach((button) => button.addEventListener('click', () => goTo(button.dataset.go)));
  byId('resume-edit').addEventListener('click', () => goTo('edit'));
  document.querySelectorAll('[data-category]').forEach((button) => button.addEventListener('click', () => {
    if (!finishFormFirst()) return;
    state.category = button.dataset.category;
    byId('product-search').value = '';
    renderProducts();
  }));
  byId('product-search').addEventListener('input', () => { if (productForm.hidden) renderProducts(); });
  byId('show-add').addEventListener('click', () => openForm());
  byId('cancel-product').addEventListener('click', () => { closeForm(); renderProducts(); });
  productForm.addEventListener('submit', saveProduct);
  document.querySelectorAll('[data-download-catalog]').forEach((button) => button.addEventListener('click', downloadEditedCatalog));
  byId('generate').addEventListener('click', generateCandidate);
  window.addEventListener('pet:workbench-release', (event) => {
    workbenchRelease = event.detail;
    applyWorkbenchRelease(event.detail);
  });
  byId('release-tag').addEventListener('input', updatePublishFields);
  window.addEventListener('beforeunload', (event) => {
    if (state.busy || hasUnsavedChanges()) { event.preventDefault(); event.returnValue = ''; }
  });
  const date = new Date();
  const pad = (value) => String(value).padStart(2, '0');
  byId('release-tag').value = `pet-assets-${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}-${pad(date.getHours())}${pad(date.getMinutes())}${pad(date.getSeconds())}`;
  updatePublishFields();
  try {
    bootstrap = core.parseJson(byId('bootstrap-catalog').textContent, 'bootstrap.json');
    core.validateCatalog(bootstrap);
    byId('bootstrap-summary').textContent = `已自动载入模板：${bootstrap.species.length} 个伙伴，${bootstrap.skins.length} 款皮肤`;
  } catch (error) {
    byId('start-first').disabled = true;
    byId('bootstrap-summary').textContent = '初始目录载入失败，请导入已有目录。';
    status('load-status', error.message, 'error');
  }
})();
