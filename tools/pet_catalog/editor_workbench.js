(() => {
  'use strict';
  const $ = (id) => document.getElementById(id);
  const state = { snapshot: null, index: null, build: null, current: null, detail: null, previewLoaded: false, reviewed: new Set(), visibleIds: [], lastBatch: [], frameCache: new Map(), animationToken: 0, busy: false, approving: false, jobWatchId: null };
  const isLocalServer = location.protocol === 'http:' && ['127.0.0.1', 'localhost'].includes(location.hostname);
  const labels = {
    egg: '蛋', juvenile: '幼年', growing: '成长', adult: '成年',
    idle: '平静', resting: '休息', sleeping: '睡眠', sad: '低落',
    greet: '打招呼', affection: '摸摸', move: '移动', sit: '坐下', lieDown: '躺下',
    yawn: '哈欠', sleep: '睡眠', expression: '表情', jump: '跳跃', roll: '翻滚',
    turn: '转身', celebrate: '庆祝', soothe: '安抚', stand: '站立', wake: '醒来',
  };
  const api = async (url, options = {}) => {
    const response = await fetch(url, { cache: 'no-store', ...options });
    const contentType = response.headers.get('content-type') || '';
    const value = contentType.includes('application/json') ? await response.json() : null;
    if (!response.ok) throw new Error(value?.error || `本机工作台请求失败（${response.status}）`);
    return value;
  };
  const post = (url, value) => api(url, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(value) });

  function setStatus(message, kind = '') {
    const node = $('workbench-status');
    node.textContent = message;
    node.className = `status${kind ? ` ${kind}` : ''}`;
  }

  function approvalStatus(message, kind = '') {
    const node = $('approval-status');
    node.textContent = message;
    node.className = `status${kind ? ` ${kind}` : ''}`;
    node.hidden = !message;
  }

  function identityKey(sourceHash) { return `poemath-pet-review:${sourceHash}`; }

  function readReviewed(sourceHash, identities) {
    try {
      const saved = JSON.parse(localStorage.getItem(identityKey(sourceHash)) || '[]');
      const allowed = new Set(identities.map((item) => item.id));
      return new Set(Array.isArray(saved) ? saved.filter((id) => allowed.has(id)) : []);
    } catch (_) { return new Set(); }
  }

  function saveReviewed() {
    if (!state.index) return;
    localStorage.setItem(identityKey(state.index.sourceSha256), JSON.stringify([...state.reviewed].sort()));
  }

  function labelFor(item) {
    return `${item.speciesName} · ${labels[item.stage] || item.stage} · ${item.skinName}`;
  }

  function makeOption(value, text) {
    const option = document.createElement('option');
    option.value = value;
    option.textContent = text;
    return option;
  }

  function renderFilters() {
    const species = [...new Map(state.index.identities.map((item) => [item.species, item.speciesName])).entries()].sort((a, b) => a[1].localeCompare(b[1], 'zh-CN'));
    const skins = [...new Map(state.index.identities.map((item) => [item.skin, item.skinName])).entries()].sort((a, b) => a[1].localeCompare(b[1], 'zh-CN'));
    const speciesSelect = $('review-species');
    const skinSelect = $('review-skin');
    const speciesValue = speciesSelect.value;
    const skinValue = skinSelect.value;
    speciesSelect.replaceChildren(makeOption('', '全部伙伴'), ...species.map(([id, name]) => makeOption(id, name)));
    skinSelect.replaceChildren(makeOption('', '全部外观'), ...skins.map(([id, name]) => makeOption(id, name)));
    speciesSelect.value = speciesValue;
    skinSelect.value = skinValue;
  }

  function renderItems() {
    if (!state.index) return;
    const filterSpecies = $('review-species').value;
    const filterStage = $('review-stage').value;
    const filterSkin = $('review-skin').value;
    const query = $('review-search').value.trim().toLocaleLowerCase();
    const visible = state.index.identities.filter((item) => {
      const text = `${item.id} ${item.speciesName} ${item.skinName}`.toLocaleLowerCase();
      return (!filterSpecies || item.species === filterSpecies) && (!filterStage || item.stage === filterStage) &&
        (!filterSkin || item.skin === filterSkin) && (!query || text.includes(query));
    });
    state.visibleIds = visible.map((item) => item.id);
    const list = $('review-items');
    const groups = new Map();
    for (const item of visible) {
      if (!groups.has(item.skin)) groups.set(item.skin, { name: item.skinName, items: [] });
      groups.get(item.skin).items.push(item);
    }
    list.replaceChildren(...[...groups.entries()].map(([skinId, group]) => {
      const section = document.createElement('section');
      section.className = 'review-theme-group';
      const heading = document.createElement('div');
      heading.className = 'review-theme-heading';
      const name = document.createElement('h5');
      name.id = `review-theme-${skinId}`;
      name.textContent = skinId === 'base' ? '基础外观 · 蛋' : group.name;
      const count = document.createElement('span');
      count.textContent = `${group.items.length} 项`;
      heading.append(name, count);
      const grid = document.createElement('div');
      grid.className = 'review-theme-grid';
      grid.setAttribute('role', 'group');
      grid.setAttribute('aria-labelledby', name.id);
      grid.replaceChildren(...group.items.map((item) => {
        const button = document.createElement('button');
        button.type = 'button';
        button.className = `review-item${state.reviewed.has(item.id) ? ' is-reviewed' : ''}`;
        button.setAttribute('aria-pressed', String(state.current === item.id));
        button.setAttribute('aria-label', `${labelFor(item)}${state.reviewed.has(item.id) ? '，已审核' : ''}`);
        const image = document.createElement('img');
        image.alt = '';
        image.loading = 'eager';
        image.addEventListener('error', () => {
          image.hidden = true;
          button.classList.add('preview-missing');
        });
        image.src = `${item.previewUrl}&v=${state.index.sourceSha256.slice(0, 12)}`;
        const title = document.createElement('strong');
        title.textContent = `${item.speciesName} · ${labels[item.stage] || item.stage}`;
        button.append(image, title);
        if (state.reviewed.has(item.id)) {
          const check = document.createElement('span');
          check.className = 'review-check';
          check.textContent = '✓';
          button.append(check);
        }
        button.addEventListener('click', () => { void selectIdentity(item.id); });
        return button;
      }));
      section.append(heading, grid);
      return section;
    }));
    if (!visible.length) {
      const empty = document.createElement('p');
      empty.className = 'hint';
      empty.textContent = '没有符合筛选条件的素材';
      list.append(empty);
    }
    updateCount();
  }

  function reviewLocked() {
    return !state.index || state.busy || state.approving || Boolean(state.snapshot?.approval?.valid);
  }

  function approvalReadiness() {
    return window.PetCatalogEditorCore.reviewApprovalState({
      identityIds: state.index?.identities.map((item) => item.id) || [],
      reviewedIds: state.reviewed,
      reviewer: $('reviewer-name').value,
      confirmed: $('reviewer-confirm').checked,
      busy: state.busy || state.approving,
      approved: Boolean(state.snapshot?.approval?.valid),
    });
  }

  function updateCount() {
    const readiness = approvalReadiness();
    $('reviewed-count').textContent = `${readiness.reviewedCount} / ${readiness.total} 项`;
    $('reviewer-approve').disabled = readiness.disabled;
    $('approval-readiness').textContent = readiness.hint;
    $('workbench-build-release').disabled = state.busy || state.approving || !state.snapshot?.approval?.valid;
    const locked = reviewLocked();
    $('mark-all-reviewed').disabled = locked || readiness.reviewedCount === readiness.total;
    $('mark-filtered-reviewed').disabled = locked || !state.visibleIds.some((id) => !state.reviewed.has(id));
    $('mark-filtered-reviewed').textContent = `标记当前筛选（${state.visibleIds.length} 项）`;
    $('undo-review-batch').hidden = state.lastBatch.length === 0;
    $('undo-review-batch').disabled = locked;
    updateMarkButton();
  }

  function updateMarkButton() {
    const done = state.current && state.reviewed.has(state.current);
    $('mark-reviewed').disabled = !state.current || reviewLocked();
    $('mark-reviewed').textContent = done ? '取消审核' : '标记已审核';
  }

  function markBatch(targetIds) {
    if (reviewLocked()) return;
    const result = window.PetCatalogEditorCore.markReviewBatch(state.reviewed, targetIds, state.index.identities.map((item) => item.id));
    if (!result.addedIds.length) return;
    state.reviewed = new Set(result.reviewedIds);
    state.lastBatch = result.addedIds;
    saveReviewed();
    $('review-batch-status').textContent = `已标记 ${result.addedIds.length} 项`;
    renderItems();
  }

  function undoBatch() {
    if (reviewLocked() || !state.lastBatch.length) return;
    const count = state.lastBatch.length;
    state.lastBatch.forEach((id) => state.reviewed.delete(id));
    state.lastBatch = [];
    saveReviewed();
    $('review-batch-status').textContent = `已撤销 ${count} 项标记`;
    renderItems();
    $('mark-all-reviewed').focus();
  }

  function stopAnimation() {
    state.animationToken++;
    $('review-animation').hidden = true;
    $('review-preview').hidden = !state.previewLoaded;
    $('review-image-empty').hidden = state.previewLoaded;
    $('review-play').textContent = '播放动作';
  }

  async function selectIdentity(identity) {
    stopAnimation();
    state.current = identity;
    state.previewLoaded = false;
    state.detail = null;
    const item = state.index.identities.find((entry) => entry.id === identity);
    if (!item) return;
    $('review-current-label').textContent = labelFor(item);
    const preview = $('review-preview');
    const empty = $('review-image-empty');
    empty.textContent = '图片与动画预览';
    empty.hidden = false;
    preview.hidden = true;
    preview.onload = () => {
      if (state.current !== identity) return;
      state.previewLoaded = true;
      preview.hidden = false;
      empty.hidden = true;
    };
    preview.onerror = () => {
      if (state.current !== identity) return;
      state.previewLoaded = false;
      preview.hidden = true;
      empty.textContent = '预览暂不可用，请刷新素材状态。';
      empty.hidden = false;
    };
    preview.alt = `${labelFor(item)}静态预览`;
    preview.src = `${item.previewUrl}&v=${state.index.sourceSha256.slice(0, 12)}`;
    if (preview.complete) {
      if (preview.naturalWidth > 0) preview.onload();
      else preview.onerror();
    }
    $('review-action').disabled = true;
    $('review-state').disabled = true;
    $('review-action').replaceChildren();
    $('review-state').replaceChildren();
    $('review-play').disabled = true;
    $('mark-reviewed').disabled = true;
    $('review-action-caption').className = 'hint';
    $('review-action-caption').textContent = '载入动画…';
    renderItems();
    updateMarkButton();
    try {
      const detail = await api(`/api/review/${state.build.key}/identity?identity=${encodeURIComponent(identity)}`);
      if (state.current !== identity) return;
      state.detail = detail;
      const actions = Object.keys(detail.bindings).sort((a, b) => (labels[a] || a).localeCompare(labels[b] || b, 'zh-CN'));
      $('review-action').replaceChildren(...actions.map((id) => makeOption(id, labels[id] || id)));
      $('review-action').disabled = actions.length === 0;
      await updateStates();
      $('review-play').disabled = !actions.length;
      $('review-action-caption').className = 'hint';
      $('review-action-caption').textContent = `${actions.length} 个动作`;
      updateMarkButton();
    } catch (error) {
      $('review-action-caption').textContent = error.message;
      $('review-action-caption').className = 'status error';
    }
  }

  async function updateStates() {
    if (!state.detail) return;
    const action = $('review-action').value;
    const states = Object.keys(state.detail.bindings[action] || {});
    const preferred = ['idle', 'resting', 'sleeping', 'sad'];
    states.sort((a, b) => preferred.indexOf(a) - preferred.indexOf(b));
    $('review-state').replaceChildren(...states.map((id) => makeOption(id, labels[id] || id)));
    $('review-state').disabled = states.length === 0;
  }

  function selectedPlan() {
    const action = $('review-action').value;
    const fromState = $('review-state').value;
    return state.detail?.plans?.[action]?.[fromState];
  }

  function framesFor(plan) {
    const frames = [...plan.enter];
    if (plan.repeatable && plan.cycle.length) {
      for (let cycle = 0; cycle < plan.cycles; cycle++) frames.push(...plan.cycle);
    } else frames.push(...plan.cycle);
    frames.push(...plan.exit);
    return frames.length ? frames : [plan.endpoint];
  }

  function imageFor(frame) {
    const query = new URLSearchParams({ identity: state.current, sheet: frame.sheet, frame: String(frame.frame), v: state.index.sourceSha256.slice(0, 12) });
    const url = `/api/review/${state.build.key}/frame?${query}`;
    if (!state.frameCache.has(url)) {
      const promise = new Promise((resolve, reject) => {
        const image = new Image();
        image.onload = () => resolve(image);
        image.onerror = () => reject(new Error('动画帧加载失败'));
        image.src = url;
      });
      state.frameCache.set(url, promise);
    }
    return state.frameCache.get(url);
  }

  async function playAnimation() {
    const plan = selectedPlan();
    if (!plan) return;
    stopAnimation();
    const token = state.animationToken;
    const frames = framesFor(plan);
    const canvas = $('review-animation');
    const context = canvas.getContext('2d');
    $('review-action-caption').className = 'hint';
    canvas.hidden = false;
    $('review-preview').hidden = true;
    $('review-play').textContent = '重新播放';
    try {
      for (const frame of frames) {
        if (token !== state.animationToken) return;
        const image = await imageFor(frame);
        if (token !== state.animationToken) return;
        const column = frame.frame % 2;
        const row = Math.floor((frame.frame % 4) / 2);
        context.clearRect(0, 0, canvas.width, canvas.height);
        context.drawImage(image, column * 256, row * 256, 256, 256, 0, 0, canvas.width, canvas.height);
        await new Promise((resolve) => window.setTimeout(resolve, Math.max(60, Math.min(frame.ms || 120, 2000))));
      }
    } catch (error) {
      $('review-action-caption').textContent = error.message;
      $('review-action-caption').className = 'status error';
    }
  }

  async function loadReview(build) {
    const selected = state.build?.key === build.key ? state.current : null;
    const index = await api(`/api/review/${build.key}`);
    if (state.build?.key !== build.key || state.index?.sourceSha256 !== index.sourceSha256) {
      state.lastBatch = [];
      $('review-batch-status').textContent = '';
    }
    state.build = build;
    state.index = index;
    state.reviewed = readReviewed(state.index.sourceSha256, state.index.identities);
    renderFilters();
    renderItems();
    $('workbench-review').hidden = false;
    const current = state.index.identities.find((item) => item.id === selected);
    const first = current || state.index.identities.find((item) => !state.reviewed.has(item.id)) || state.index.identities[0];
    if (first) await selectIdentity(first.id);
  }

  async function refreshStatus() {
    if (!isLocalServer) {
      $('workbench-file-notice').hidden = false;
      $('workbench-file-notice').textContent = '请双击「启动小伙伴工作台.command」，保持终端窗口打开，再刷新素材状态。';
      $('workbench-build-draft').disabled = true;
      $('workbench-build-draft').textContent = '本机工作台未连接';
      setStatus('本机工作台未连接。', 'warning');
      return;
    }
    $('workbench-file-notice').hidden = true;
    $('workbench-refresh').disabled = true;
    try {
      const snapshot = await api('/api/status');
      state.snapshot = snapshot;
      $('workbench-source-path').textContent = snapshot.source.path;
      $('workbench-source-hash').textContent = snapshot.source.sha256;
      $('workbench-identity-count').textContent = `${snapshot.source.identityCount} 项`;
      const draftAction = window.PetCatalogEditorCore.draftActionState(snapshot, true);
      $('workbench-build-draft').disabled = draftAction.disabled;
      $('workbench-build-draft').textContent = draftAction.label;
      $('workbench-draft-path').textContent = snapshot.draft?.relativePath || '';
      if (snapshot.draft) {
        await loadReview(snapshot.draft);
        setStatus(snapshot.approval.valid ? `本人审核已确认 · ${snapshot.approval.reviewer}` : '草稿就绪，检查素材后标记审核。');
      } else {
        $('workbench-review').hidden = true;
        setStatus('源清单就绪，可以构建审阅预览。');
      }
      if (snapshot.approval.valid) {
        approvalStatus(`已确认 · ${snapshot.approval.reviewer} · ${snapshot.approval.confirmedAt}`, '');
      } else {
        approvalStatus('', '');
      }
      $('workbench-build-release').disabled = Boolean(snapshot.job) || !snapshot.approval.valid;
      if (snapshot.release) {
        $('workbench-release-path').textContent = snapshot.release.relativePath;
        const manifest = await api(`/api/assets/${snapshot.release.key}/manifest`);
        window.dispatchEvent(new CustomEvent('pet:workbench-release', { detail: { build: snapshot.release, manifest } }));
        setStatus('正式资源目录就绪。');
      } else {
        $('workbench-release-path').textContent = '';
        window.dispatchEvent(new CustomEvent('pet:workbench-release', { detail: null }));
      }
      updateCount();
      if (snapshot.job && state.jobWatchId !== snapshot.job.id) {
        state.jobWatchId = snapshot.job.id;
        state.busy = true;
        updateCount();
        void pollJob(snapshot.job.id, (job) => setStatus(job.message || '本机处理中…'))
          .catch((error) => setStatus(error.message, 'error'))
          .finally(async () => {
            state.busy = false;
            state.jobWatchId = null;
            updateCount();
            await refreshStatus();
          });
      }
    } catch (error) {
      if (error instanceof TypeError) {
        setStatus('本机工作台连接已中断。请重新打开「启动小伙伴工作台.command」，保持终端窗口打开，再点「刷新素材状态」。', 'warning');
        $('workbench-build-draft').textContent = '本机工作台未连接';
      } else {
        setStatus(error.message, 'error');
        $('workbench-build-draft').textContent = state.snapshot?.draft ? '重试打开审阅预览' : '重试生成审阅预览';
      }
      $('workbench-build-draft').disabled = true;
    } finally {
      $('workbench-refresh').disabled = false;
    }
  }

  async function pollJob(jobId, onProgress) {
    while (true) {
      const job = await api(`/api/job/${jobId}`);
      onProgress?.(job);
      if (job.status === 'succeeded') return job.result;
      if (job.status === 'failed') throw new Error(job.error || job.message);
      await new Promise((resolve) => window.setTimeout(resolve, 1200));
    }
  }

  async function runWorkbenchJob(kind, payload) {
    state.busy = true;
    updateCount();
    const endpoint = kind === 'draft' ? '/api/build/draft' : '/api/build/release';
    try {
      const response = await post(endpoint, payload);
      state.jobWatchId = response.job.id;
      return await pollJob(response.job.id, (job) => setStatus(job.message || '本机处理中…'));
    } finally {
      state.jobWatchId = null;
      state.busy = false;
      updateCount();
      await refreshStatus();
    }
  }

  async function approveReview() {
    if (!state.snapshot || !state.index || approvalReadiness().disabled) return;
    state.approving = true;
    updateCount();
    try {
      const approval = await post('/api/review/approve', {
        sourceSha256: state.snapshot.source.sha256,
        draftBuildKey: state.build.key,
        reviewer: $('reviewer-name').value.trim(),
        reviewedIdentities: [...state.reviewed].sort(),
        confirm: $('reviewer-confirm').checked,
      });
      state.snapshot.approval = approval;
      state.lastBatch = [];
      $('review-batch-status').textContent = '';
      approvalStatus(`已确认 · ${approval.reviewer} · ${approval.confirmedAt}`);
      await refreshStatus();
    } catch (error) {
      approvalStatus(error.message, 'error');
    } finally {
      state.approving = false;
      updateCount();
    }
  }

  function enhanceSelect(select) {
    if (!select.id || select.dataset.themedSelect === 'true') return;
    select.dataset.themedSelect = 'true';
    const label = document.querySelector(`label[for="${CSS.escape(select.id)}"]`);
    const wrapper = document.createElement('div');
    wrapper.className = 'themed-select';
    const trigger = document.createElement('button');
    trigger.type = 'button';
    trigger.className = 'themed-select-trigger';
    trigger.setAttribute('role', 'combobox');
    trigger.setAttribute('aria-haspopup', 'listbox');
    trigger.setAttribute('aria-expanded', 'false');
    trigger.setAttribute('aria-controls', `${select.id}-options`);
    trigger.setAttribute('aria-label', select.getAttribute('aria-label') || label?.textContent.trim() || select.id);
    const value = document.createElement('span');
    value.className = 'themed-select-value';
    const caret = document.createElement('span');
    caret.className = 'themed-select-caret';
    caret.setAttribute('aria-hidden', 'true');
    trigger.append(value, caret);
    const menu = document.createElement('div');
    menu.id = `${select.id}-options`;
    menu.className = 'themed-select-menu';
    menu.setAttribute('role', 'listbox');
    menu.setAttribute('aria-label', select.getAttribute('aria-label') || label?.textContent.trim() || select.id);
    menu.hidden = true;
    select.before(wrapper);
    wrapper.append(select, trigger, menu);
    select.classList.add('themed-select-source');
    select.tabIndex = -1;
    select.setAttribute('aria-hidden', 'true');

    const optionButtons = () => [...menu.querySelectorAll('.themed-select-option:not(:disabled)')];
    const close = ({ restoreFocus = false } = {}) => {
      if (menu.hidden) return;
      menu.hidden = true;
      wrapper.classList.remove('is-open', 'opens-up');
      trigger.setAttribute('aria-expanded', 'false');
      if (restoreFocus) trigger.focus();
    };
    const choose = (option) => {
      if (!option || option.disabled) return;
      select.value = option.value;
      select.dispatchEvent(new Event('change', { bubbles: true }));
      sync();
      close({ restoreFocus: true });
    };
    const focusOption = (index) => {
      const options = optionButtons();
      if (!options.length) return;
      options[(index + options.length) % options.length].focus();
    };
    const renderOptions = () => {
      const options = [...select.options].map((option, index) => {
        const item = document.createElement('button');
        item.type = 'button';
        item.className = 'themed-select-option';
        item.id = `${select.id}-option-${index}`;
        item.setAttribute('role', 'option');
        item.dataset.value = option.value;
        item.textContent = option.label || option.textContent;
        item.disabled = option.disabled;
        item.setAttribute('aria-selected', String(option.value === select.value));
        item.addEventListener('click', () => choose(option));
        item.addEventListener('keydown', (event) => {
          const enabled = optionButtons();
          const index = enabled.indexOf(item);
          if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
            event.preventDefault();
            focusOption(index + (event.key === 'ArrowDown' ? 1 : -1));
          } else if (event.key === 'Home' || event.key === 'End') {
            event.preventDefault();
            focusOption(event.key === 'Home' ? 0 : enabled.length - 1);
          } else if (event.key === 'Escape') {
            event.preventDefault();
            close({ restoreFocus: true });
          } else if (event.key === 'Enter' || event.key === ' ') {
            event.preventDefault();
            choose(option);
          }
        });
        return item;
      });
      menu.replaceChildren(...options);
    };
    function sync() {
      const selected = select.selectedOptions[0];
      value.textContent = selected?.label || selected?.textContent || '请选择';
      trigger.disabled = select.disabled || select.options.length === 0;
      wrapper.classList.toggle('is-disabled', trigger.disabled);
      renderOptions();
    }
    const open = (edge = 'selected') => {
      if (trigger.disabled) return;
      document.querySelectorAll('.themed-select.is-open').forEach((other) => {
        if (other !== wrapper) {
          other.classList.remove('is-open', 'opens-up');
          other.querySelector('.themed-select-menu').hidden = true;
          other.querySelector('.themed-select-trigger').setAttribute('aria-expanded', 'false');
        }
      });
      const rect = trigger.getBoundingClientRect();
      const maxMenuHeight = Math.floor(window.innerHeight * 0.45);
      const menuHeight = Math.min(Math.max(menu.scrollHeight, select.options.length * 41 + 10), maxMenuHeight);
      wrapper.classList.toggle('opens-up', window.innerHeight - rect.bottom < menuHeight + 12 && rect.top > menuHeight + 12);
      menu.hidden = false;
      wrapper.classList.add('is-open');
      trigger.setAttribute('aria-expanded', 'true');
      const options = optionButtons();
      const selectedIndex = options.findIndex((option) => option.dataset.value === select.value);
      const target = edge === 'first' ? 0 : edge === 'last' ? options.length - 1 : Math.max(0, selectedIndex);
      requestAnimationFrame(() => focusOption(target));
    };

    trigger.addEventListener('click', () => menu.hidden ? open() : close());
    trigger.addEventListener('keydown', (event) => {
      if (event.key === 'ArrowDown' || event.key === 'Enter' || event.key === ' ') {
        event.preventDefault();
        open();
      } else if (event.key === 'ArrowUp') {
        event.preventDefault();
        open('last');
      } else if (event.key === 'Home') {
        event.preventDefault();
        open('first');
      } else if (event.key === 'End') {
        event.preventDefault();
        open('last');
      } else if (event.key === 'Escape') {
        close();
      }
    });
    wrapper.addEventListener('focusout', () => window.setTimeout(() => {
      if (!wrapper.contains(document.activeElement)) close();
    }, 0));
    document.addEventListener('pointerdown', (event) => {
      if (!wrapper.contains(event.target)) close();
    });
    if (label) label.addEventListener('click', (event) => {
      event.preventDefault();
      trigger.focus();
    });
    select.form?.addEventListener('reset', () => window.setTimeout(sync, 0));
    select.addEventListener('change', sync);
    new MutationObserver(sync).observe(select, {
      subtree: true,
      childList: true,
      attributes: true,
      attributeFilter: ['disabled', 'label', 'value', 'selected'],
    });
    sync();
  }

  function enhanceSelects() {
    document.querySelectorAll('select').forEach(enhanceSelect);
  }

  function bind() {
    $('workbench-refresh').addEventListener('click', () => { void refreshStatus(); });
    $('workbench-build-draft').addEventListener('click', async () => {
      try {
        if (state.snapshot.draft) {
          await loadReview(state.snapshot.draft);
          $('workbench-review').scrollIntoView({ behavior: 'smooth', block: 'start' });
        } else {
          await runWorkbenchJob('draft', { sourceSha256: state.snapshot.source.sha256 });
        }
      } catch (error) { setStatus(error.message, 'error'); }
    });
    $('workbench-build-release').addEventListener('click', async () => {
      try {
        await runWorkbenchJob('release', { sourceSha256: state.snapshot.source.sha256 });
      } catch (error) { setStatus(error.message, 'error'); }
    });
    $('review-species').addEventListener('change', renderItems);
    $('review-stage').addEventListener('change', renderItems);
    $('review-skin').addEventListener('change', renderItems);
    $('review-search').addEventListener('input', renderItems);
    $('review-action').addEventListener('change', async () => { await updateStates(); stopAnimation(); });
    $('review-state').addEventListener('change', stopAnimation);
    $('review-play').addEventListener('click', () => { void playAnimation(); });
    $('mark-all-reviewed').addEventListener('click', () => markBatch(state.index?.identities.map((item) => item.id) || []));
    $('mark-filtered-reviewed').addEventListener('click', () => markBatch(state.visibleIds));
    $('undo-review-batch').addEventListener('click', undoBatch);
    $('mark-reviewed').addEventListener('click', () => {
      if (!state.current || reviewLocked()) return;
      if (state.reviewed.has(state.current)) state.reviewed.delete(state.current);
      else state.reviewed.add(state.current);
      state.lastBatch = state.lastBatch.filter((id) => id !== state.current);
      $('review-batch-status').textContent = '';
      saveReviewed();
      renderItems();
      updateMarkButton();
      updateCount();
      if (state.reviewed.has(state.current)) {
        const next = state.visibleIds.find((id) => !state.reviewed.has(id));
        if (next) void selectIdentity(next);
      }
    });
    $('reviewer-name').addEventListener('input', updateCount);
    $('reviewer-confirm').addEventListener('change', updateCount);
    $('reviewer-approve').addEventListener('click', () => { void approveReview(); });
    $('asset-folder').addEventListener('change', () => {
      if (isLocalServer) $('choose-assets').hidden = false;
    });
  }

  window.PetAssetWorkbench = {
    get available() { return isLocalServer; },
    draftActionState: window.PetCatalogEditorCore.draftActionState,
    packageCatalog(catalog, buildKey) {
      return (async () => {
        if (!isLocalServer) throw new Error('请从本地工作台生成候选 ZIP。');
        const response = await post('/api/package', { catalog, buildKey });
        const result = await pollJob(response.job.id, (job) => {
          $('progress').hidden = false;
          $('progress-label').textContent = job.message || '正在校验并打包…';
          $('generate-status').hidden = false;
          $('generate-status').textContent = job.message || '正在校验并打包…';
        });
        return result;
      })();
    },
  };

  enhanceSelects();
  bind();
  void refreshStatus();
})();
