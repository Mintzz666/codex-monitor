function installThreadTokens() {
  const VERSION = 16;
  const KEY = '__codexThreadTokens';
  const ROW = '[data-app-action-sidebar-thread-row]';
  const TITLE = '[data-thread-title]';
  const PROJECT_ROW = '[data-app-action-sidebar-project-row][data-app-action-sidebar-project-id]';
  const PROJECT_CONTAINER = '[data-sidebar-project-container-id^="project:"]';
  const MARK = 'data-codex-thread-tokens';
  const SIDEBAR_NODES = `${ROW}, ${PROJECT_ROW}, ${PROJECT_CONTAINER}`;
  const TEXT_CONTAINERS = ['block', 'flow-root', 'inline', 'inline-block', 'list-item', 'table-cell'];
  if (window[KEY]?.version === VERSION) { window[KEY].refresh(); return; }
  window[KEY]?.destroy?.();
  let snapshot = { ok: false, totals: {}, projectNames: {}, checkedAt: null };
  let received = false;
  let stale = false;
  let disposed = false;
  let refreshTimer = null;
  let freshnessTimer = null;
  let tooltipTimer = null;
  let hovered = null;
  let pointer = null;
  let requestedIds = [];
  const badges = new Map();
  // Session-only marks never leave this renderer. Do not infer task state
  // from token activity or persist private thread identifiers.
  const following = new Set();
  let increments = new Map();
  const projectPalette = [
    ['red', '#cf4b43', '#ff5f57'], ['orange', '#b76c10', '#ff9f0a'], ['yellow', '#92700b', '#ffd60a'],
    ['green', '#268347', '#30d158'], ['blue', '#2674bf', '#0a84ff'], ['purple', '#9950c0', '#bf5af2'], ['gray', '#717980', '#98989d']
  ];
  const shadeMix = [18, 34, 54, 78, 100];
  const style = document.createElement('style');
  style.id = 'codex-thread-tokens-style';
  style.textContent = `
    [${MARK}] { --token-0: #d6dce2; --token-1: #c4d5ec; --token-2: #90b2e1; --token-3: #5e90d0; --token-4: #2f6ebf;
      position: relative; display: inline-block; align-self: center; flex: 0 0 12px; width: 12px; height: 12px;
      margin-inline-end: 8px; vertical-align: middle;
      box-sizing: border-box; border-radius: 3px; border: 0; background: var(--token-0);
      cursor: inherit; user-select: none; -webkit-app-region: no-drag; }
    [${MARK}]::before { content: ''; position: absolute; inset: -6px; }
    [${MARK}][data-following]::after {
      content: ''; position: absolute; top: -3px; right: -3px; width: 5px; height: 5px;
      border: 1px solid Canvas; border-radius: 50%; background: #f09614;
    }
    html.dark [${MARK}], html[data-theme="dark"] [${MARK}] {
      --token-0: #282828; --token-1: #1d293e; --token-2: #223b60; --token-3: #27528c; --token-4: #2d70ca; }
    @media (prefers-color-scheme: dark) {
      html:not(.light):not([data-theme="light"]) [${MARK}] {
        --token-0: #282828; --token-1: #1d293e; --token-2: #223b60; --token-3: #27528c; --token-4: #2d70ca;
      }
      html:not(.light):not([data-theme="light"]) #codex-thread-tokens-tooltip {
        background: var(--color-surface-elevated-secondary, #2c2e2c); color: var(--color-text-primary, #edf0ed);
      }
    }
    [${MARK}][data-level="1"] { background: var(--token-1); }
    [${MARK}][data-level="2"] { background: var(--token-2); }
    [${MARK}][data-level="3"] { background: var(--token-3); }
    [${MARK}][data-level="4"] { background: var(--token-4); }
    [${MARK}][data-state="unlinked"], [${MARK}][data-state="unknown"], [${MARK}][data-state="stale"] {
      background: transparent; border: 1px dashed var(--token-outline, #8b959f); }
    ${projectPalette.map(([id, light, dark]) => `
      [${MARK}][data-project-color="${id}"] { --token-outline: ${light}; }
      html.dark [${MARK}][data-project-color="${id}"], html[data-theme="dark"] [${MARK}][data-project-color="${id}"] { --token-outline: ${dark}; }
      @media (prefers-color-scheme: dark) {
        html:not(.light):not([data-theme="light"]) [${MARK}][data-project-color="${id}"] { --token-outline: ${dark}; }
      }`).join('\n')}
    ${projectPalette.flatMap(([id, light]) => shadeMix.map((mix, level) =>
      `[${MARK}][data-project-color="${id}"][data-level="${level}"] { background: color-mix(in srgb, ${light} ${mix}%, #ffffff); }`)).join('\n')}
    ${projectPalette.flatMap(([id, , dark]) => shadeMix.map((mix, level) =>
      `html.dark [${MARK}][data-project-color="${id}"][data-level="${level}"], html[data-theme="dark"] [${MARK}][data-project-color="${id}"][data-level="${level}"] { background: color-mix(in srgb, ${dark} ${mix}%, #282828) !important; }`)).join('\n')}
    @media (prefers-color-scheme: dark) {
      ${projectPalette.flatMap(([id, , dark]) => shadeMix.map((mix, level) =>
        `html:not(.light):not([data-theme="light"]) [${MARK}][data-project-color="${id}"][data-level="${level}"] { background: color-mix(in srgb, ${dark} ${mix}%, #282828) !important; }`)).join('\n')}
    }
    #codex-thread-tokens-tooltip { position: fixed; z-index: 2147483000; pointer-events: none; box-sizing: border-box;
      max-width: min(300px, calc(100vw - 16px)); padding: 9px 12px; border-radius: 9px; border: 1px solid #8883;
      box-shadow: 0 4px 18px #0002; background: var(--color-surface-elevated-secondary, #f8f8f7);
      color: var(--color-text-primary, #303630); white-space: pre-line; font: 12px/1.65 -apple-system, BlinkMacSystemFont, sans-serif; }
    html.dark #codex-thread-tokens-tooltip, html[data-theme="dark"] #codex-thread-tokens-tooltip {
      background: var(--color-surface-elevated-secondary, #2c2e2c); color: var(--color-text-primary, #edf0ed); }
    #codex-thread-tokens-tooltip[hidden] { display: none !important; }
  `;
  const tooltip = document.createElement('div'); tooltip.id = 'codex-thread-tokens-tooltip'; tooltip.setAttribute('role', 'tooltip'); tooltip.hidden = true;
  let projectAssignments = new Map();
  function identity(row) {
    const key = row.getAttribute('data-app-action-sidebar-thread-id') ?? '';
    const host = row.getAttribute('data-app-action-sidebar-thread-host-id');
    const kind = row.getAttribute('data-app-action-sidebar-thread-kind');
    if (host !== 'local' || kind !== 'local') return { key, id: null };
    const uuid = /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i;
    const parts = key.split(':');
    if (parts[0] !== 'local') return { key, id: null };
    if (parts.length === 2 && uuid.test(parts[1])) return { key, id: parts[1] };
    // New chats can retain a temporary UI key after the real thread is persisted.
    // Use only this row's canonical ID, never the draft UUID or a title match.
    if (parts.length === 3 && parts[1] === 'client-new-thread' && uuid.test(parts[2])) {
      const canonical = row.getAttribute('data-sidebar-archive-thread-id');
      if (canonical && uuid.test(canonical)) return { key, id: canonical };
    }
    return { key, id: null };
  }
  function projectContext(row) {
    const container = row.closest(PROJECT_CONTAINER);
    if (!container) return null;
    const containerId = container.getAttribute('data-sidebar-project-container-id') ?? '';
    if (!containerId.startsWith('project:')) return null;
    const projectId = containerId.slice('project:'.length);
    if (!projectId) return null;
    const matches = [...container.querySelectorAll(PROJECT_ROW)].filter(projectRow =>
      projectRow.closest(PROJECT_CONTAINER) === container &&
      projectRow.getAttribute('data-app-action-sidebar-project-id') === projectId);
    if (matches.length !== 1) return null;
    const projectRow = matches[0];
    const api = window.__codexProjectColors;
    if (typeof api?.colorForProjectRow !== 'function') return null;
    const kind = projectRow.querySelector('[data-sidebar-project-kind]')?.getAttribute('data-sidebar-project-kind')
      ?? projectRow.closest('[data-sidebar-project-kind]')?.getAttribute('data-sidebar-project-kind') ?? 'project';
    return { key: `${kind}:${projectId}`, color: api.colorForProjectRow(projectRow) };
  }
  function buildProjectAssignments(rows) {
    const assignments = new Map();
    for (const row of rows) {
      const id = identity(row).id;
      if (!id) continue;
      const context = projectContext(row);
      if (!context) continue;
      const current = assignments.get(id);
      if (!current) assignments.set(id, context);
      else if (current.key !== context.key) assignments.set(id, { ambiguous: true });
    }
    return assignments;
  }
  function markerSlot(title) {
    // ChatGPT Work wraps thread titles in several block-level spans. Inserting
    // beside the outer title creates a new flex/line item and distorts the list.
    // Anchor beside its inline text run instead, without moving or wrapping text.
    const walker = document.createTreeWalker(title, NodeFilter.SHOW_TEXT);
    for (let textNode = walker.nextNode(); textNode; textNode = walker.nextNode()) {
      if (!textNode.data.trim()) continue;
      const leaf = textNode.parentElement;
      const decoration = leaf.closest(`[${MARK}], [hidden], [aria-hidden="true"], script, style`);
      if (decoration && title.contains(decoration)) continue;
      const display = getComputedStyle(leaf).display;
      if (leaf !== title && display.startsWith('inline') &&
          getComputedStyle(leaf.parentElement).display.startsWith('inline')) {
        return { parent: leaf.parentElement, before: leaf };
      }
      if (TEXT_CONTAINERS.includes(display)) return { parent: leaf, before: textNode };
    }
    return TEXT_CONTAINERS.includes(getComputedStyle(title).display)
      ? { parent: title, before: title.firstChild }
      : null;
  }
  function level(total) {
    // Fixed thresholds keep the same color when the sidebar list changes.
    if (total === 0) return 0;
    if (total < 1e6) return 1;
    if (total < 1e7) return 2;
    if (total < 1e8) return 3;
    return 4;
  }
  function formatTokens(total) {
    const units = [[1e8, '亿'], [1e7, '千万'], [1e4, '万']];
    for (let i = 0; i < units.length; i++) {
      const [divisor, suffix] = units[i];
      if (total < divisor) continue;
      const rounded = Number((total / divisor).toFixed(2));
      if (i > 0 && rounded * divisor >= units[i - 1][0]) return `1${units[i - 1][1]}`;
      return `${rounded}${suffix}`;
    }
    return total.toLocaleString('zh-CN');
  }
  function reading(row) {
    const { id } = identity(row);
    if (!id) return { state: 'unlinked', detail: '未关联本机会话，不提供本地 Token 计数' };
    if (stale) return { state: 'stale', detail: 'Token 用量数据已过期，正在等待重新连接' };
    const total = snapshot.totals[id];
    if (!received) return { state: 'unknown', detail: '正在读取会话累计 Token' };
    if (!snapshot.ok) return { state: 'unknown', detail: '暂时无法读取本地 Token 记录，正在自动重试' };
    if (!Number.isSafeInteger(total) || total < 0) return { state: 'unknown', detail: '此会话暂无可读取的本地 Token 记录' };
    const increment = increments.get(id);
    const delta = increment ? ' · 最近一次增加 ' + formatTokens(increment) : '';
    return { level: level(total), state: 'ready', detail: '累计使用 ' + formatTokens(total) + ' Token' + delta };
  }
  function hideTooltip() { clearTimeout(tooltipTimer); tooltipTimer = null; hovered = null; tooltip.hidden = true; }
  function positionTooltip() {
    if (!hovered?.isConnected) { hideTooltip(); return; }
    const r = hovered.getBoundingClientRect();
    tooltip.style.left = `${Math.max(8, Math.min(r.left, innerWidth - tooltip.offsetWidth - 8))}px`;
    const top = r.bottom + 8 + tooltip.offsetHeight <= innerHeight - 8 ? r.bottom + 8 : r.top - tooltip.offsetHeight - 8;
    tooltip.style.top = `${Math.max(8, top)}px`;
  }
  function render(row, badge) {
    const value = reading(row);
    const id = identity(row).id;
    const assignment = id ? projectAssignments.get(id) : null;
    const projectName = id ? snapshot.projectNames?.[id] : null;
    const projectColor = assignment
      ? (assignment.ambiguous ? null : assignment.color)
      : (projectName ? window.__codexProjectColors?.colorForProjectName?.(projectName) : null);
    if (badge.textContent) badge.textContent = '';
    if (value.level === undefined) {
      if (badge.hasAttribute('data-level')) badge.removeAttribute('data-level');
    } else if (badge.dataset.level !== String(value.level)) {
      badge.dataset.level = String(value.level);
    }
    if (projectColor) {
      if (badge.dataset.projectColor !== projectColor) badge.dataset.projectColor = projectColor;
    } else if (badge.hasAttribute('data-project-color')) badge.removeAttribute('data-project-color');
    if (badge.dataset.state !== value.state) badge.dataset.state = value.state;
    if (id && following.has(id)) {
      if (!badge.hasAttribute('data-following')) badge.setAttribute('data-following', '');
    } else if (badge.hasAttribute('data-following')) badge.removeAttribute('data-following');
    const label = value.detail.replaceAll('\n', '，');
    if (badge.getAttribute('aria-label') !== label) badge.setAttribute('aria-label', label);
    const hint = !id ? '' : following.has(id)
      ? '\n本窗口已关注 · ⌥ 点击取消' : '\n⌥ 点击在本窗口关注';
    const detail = value.detail + hint;
    if (badge.dataset.tooltip !== detail) badge.dataset.tooltip = detail;
    if (hovered === badge && !tooltip.hidden) {
      if (tooltip.textContent !== detail) tooltip.textContent = detail;
      positionTooltip();
    }
  }
  function refresh() {
    if (disposed || !document.body) return;
    if (!style.isConnected) (document.head ?? document.documentElement).append(style);
    if (!tooltip.isConnected) document.body.append(tooltip);
    const rows = [...document.querySelectorAll(ROW)];
    requestedIds = [...new Set(rows.map(row => identity(row).id).filter(Boolean))].slice(0, 2000);
    projectAssignments = buildProjectAssignments(rows);
    const owned = new Set(badges.values());
    for (const badge of document.querySelectorAll(`[${MARK}]`)) if (!owned.has(badge)) badge.remove();
    const currentRows = new Set(rows);
    for (const [row, badge] of badges) {
      if (currentRows.has(row)) continue;
      if (hovered === badge) hideTooltip();
      badge.remove();
      badges.delete(row);
    }
    for (const row of rows) {
      const title = row.querySelector(TITLE);
      const slot = title && markerSlot(title);
      let badge = badges.get(row);
      if (!slot) {
        if (badge && !title?.contains(badge)) badge.remove();
        continue;
      }
      if (!badge) {
        // Insert into the title's inline text flow; never wrap or move React content.
        badge = document.createElement('span'); badge.setAttribute(MARK, ''); badge.setAttribute('role', 'img');
        badge.setAttribute('aria-describedby', tooltip.id);
        badge.addEventListener('click', event => {
          if (disposed || !event.altKey || event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey) return;
          const id = identity(row).id;
          if (!id) return;
          event.preventDefault();
          event.stopPropagation();
          if (following.has(id)) following.delete(id);
          else following.add(id);
          repaint();
        });
        badges.set(row, badge);
      }
      if (badge !== slot.before && (badge.parentNode !== slot.parent || badge.nextSibling !== slot.before)) {
        slot.parent.insertBefore(badge, slot.before);
      }
      render(row, badge);
    }
    syncHover();
  }
  function scheduleRefresh() {
    if (disposed || refreshTimer !== null) return;
    refreshTimer = setTimeout(() => { refreshTimer = null; refresh(); }, 80);
  }
  function badgeAtPointer() {
    if (!pointer || document.hidden) return null;
    const el = document.elementFromPoint(pointer.x, pointer.y);
    const badge = el?.closest(`[${MARK}]`);
    return badge && badges.get(badge.closest(ROW)) === badge ? badge : null;
  }
  function syncHover() {
    const badge = badgeAtPointer();
    if (badge === hovered) return;
    hideTooltip();
    if (!badge) return;
    hovered = badge;
    tooltipTimer = setTimeout(() => {
      tooltipTimer = null;
      if (badgeAtPointer() !== hovered || !hovered?.isConnected) { hideTooltip(); return; }
      tooltip.textContent = hovered.dataset.tooltip; tooltip.hidden = false; positionTooltip();
    }, 150);
  }
  function onPointer(event) {
    if (event.pointerType === 'touch') return;
    if (event.buttons) { clearHover(); return; }
    pointer = { x: event.clientX, y: event.clientY };
    syncHover();
  }
  function onOut(event) { if (!event.relatedTarget) clearHover(); }
  function clearHover() { pointer = null; hideTooltip(); }
  function onKey(event) { if (event.key === 'Escape') clearHover(); }
  function onLayout(event) {
    // Streaming replies scroll the conversation pane, not the sidebar hover target.
    if (event.type === 'scroll' && event.target instanceof Element) {
      const badge = hovered ?? badgeAtPointer();
      if (!badge || !event.target.contains(badge)) return;
    }
    hideTooltip(); scheduleRefresh();
  }
  const observer = new MutationObserver(records => {
    const sidebarChanged = records.some(record => {
      const target = record.target.nodeType === Node.ELEMENT_NODE ? record.target : record.target.parentElement;
      if (!target || target === style || tooltip.contains(target) || target.closest(`[${MARK}]`)) return false;
      if (record.type === 'attributes') return true;
      if (record.type === 'characterData') return !!target.closest(TITLE)?.closest(ROW);

      const row = target.closest(ROW);
      const badge = badges.get(row);
      const changedNodes = [...record.addedNodes, ...record.removedNodes];
      if (badge && !badge.isConnected && changedNodes.includes(badge)) return true;
      const nativeNodes = changedNodes.filter(node => !node.matches?.(`[${MARK}]`));
      if (row || target.closest(PROJECT_ROW)) return nativeNodes.length > 0;
      return nativeNodes.some(node => node.matches?.(SIDEBAR_NODES) || node.querySelector?.(SIDEBAR_NODES));
    });
    // Restore a detached marker in the mutation batch, before the next paint.
    if (sidebarChanged) refresh();
  });
  observer.observe(document.documentElement, { childList: true, subtree: true, attributes: true,
    characterData: true,
    attributeFilter: ['data-sidebar-archive-thread-id', 'data-app-action-sidebar-thread-row', 'data-app-action-sidebar-thread-id', 'data-app-action-sidebar-thread-host-id', 'data-app-action-sidebar-thread-kind',
      'data-app-action-sidebar-project-id', 'data-sidebar-project-kind', 'data-sidebar-project-container-id'] });
  function repaint() { for (const [row, badge] of badges) render(row, badge); }
  function scheduleFreshness(repaintValue = false) {
    clearTimeout(freshnessTimer);
    const expiresAt = Number.isFinite(snapshot.checkedAt) ? snapshot.checkedAt + 30000 : null;
    const nextStale = expiresAt !== null && Date.now() >= expiresAt;
    if (repaintValue || stale !== nextStale) {
      stale = nextStale;
      repaint();
    }
    if (expiresAt !== null && !nextStale) {
      freshnessTimer = setTimeout(scheduleFreshness, Math.max(0, expiresAt - Date.now()));
    }
  }
  function onVisibilityChange() { clearHover(); scheduleFreshness(); }
  // Capture before the native sidebar can stop bubbling; movement also repairs missed enters.
  document.addEventListener('pointerover', onPointer, true);
  document.addEventListener('pointermove', onPointer, true);
  document.addEventListener('pointerout', onOut, true);
  document.addEventListener('pointerdown', clearHover, true);
  document.addEventListener('keydown', onKey);
  document.addEventListener('visibilitychange', onVisibilityChange);
  document.addEventListener('scroll', onLayout, true);
  window.addEventListener('resize', onLayout);
  window.addEventListener('blur', clearHover);
  window[KEY] = {
    version: VERSION, refresh,
    requestedIds() { return requestedIds; },
    update(next) {
      const previous = snapshot;
      snapshot = { ok: next?.ok === true, checkedAt: Number.isFinite(next?.checkedAt) ? next.checkedAt : null,
        totals: next?.totals && typeof next.totals === 'object' ? next.totals : {},
        projectNames: next?.projectNames && typeof next.projectNames === 'object' ? next.projectNames : {} };
      const changes = new Map();
      if (previous.ok && snapshot.ok && !stale && previous.checkedAt != null && snapshot.checkedAt != null &&
          snapshot.checkedAt >= previous.checkedAt && snapshot.checkedAt - previous.checkedAt < 30000) {
        for (const [id, total] of Object.entries(snapshot.totals)) {
          const before = previous.totals[id];
          if (!Number.isSafeInteger(before) || before < 0 || !Number.isSafeInteger(total)) continue;
          if (total > before) changes.set(id, total - before);
          else if (total === before && increments.has(id)) changes.set(id, increments.get(id));
        }
      }
      increments = changes;
      received = true; scheduleFreshness(true);
    },
    renew(checkedAt) {
      if (stale || checkedAt < snapshot.checkedAt || checkedAt - snapshot.checkedAt >= 30000) increments.clear();
      snapshot.checkedAt = Number.isFinite(checkedAt) ? checkedAt : null;
      scheduleFreshness();
    },
    status() { return { version: VERSION, badges: [...badges.values()].filter(el => el.isConnected).length,
      available: [...badges.values()].filter(el => el.isConnected && el.dataset.state === 'ready').length,
      projectMapped: [...badges].filter(([row, badge]) => {
        const id = identity(row).id;
        return badge.isConnected && (!!snapshot.projectNames?.[id] || !!projectAssignments.get(id));
      }).length,
      projectResolved: [...badges].filter(([row, badge]) => {
        if (!badge.isConnected) return false;
        const id = identity(row).id;
        const assignment = projectAssignments.get(id);
        if (assignment) return !assignment.ambiguous;
        const name = snapshot.projectNames?.[id];
        return badge.isConnected && !!name && !!window.__codexProjectColors?.hasUniqueProjectName?.(name);
      }).length,
      projectColored: [...badges.values()].filter(el => el.isConnected && !!el.dataset.projectColor).length,
      source: 'local-session-total', checkedAt: snapshot.checkedAt, ok: snapshot.ok }; },
    destroy() {
      disposed = true; observer.disconnect(); clearTimeout(refreshTimer); clearTimeout(freshnessTimer); hideTooltip();
      document.removeEventListener('pointerover', onPointer, true); document.removeEventListener('pointermove', onPointer, true);
      document.removeEventListener('pointerout', onOut, true); document.removeEventListener('pointerdown', clearHover, true);
      document.removeEventListener('keydown', onKey); document.removeEventListener('visibilitychange', onVisibilityChange);
      document.removeEventListener('scroll', onLayout, true); window.removeEventListener('resize', onLayout);
      window.removeEventListener('blur', clearHover);
      for (const badge of badges.values()) badge.remove(); badges.clear(); style.remove(); tooltip.remove(); delete window[KEY];
    }
  };
  refresh();
}
