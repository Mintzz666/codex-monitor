'use strict';

const assert = require('node:assert/strict');
const test = require('node:test');
const vm = require('node:vm');
const agent = require('../Resources/CodexUsageBadge/agent.cjs');

function createBadgeDocument(height = 270) {
  let document;

  class FakeElement {
    constructor(tagName) {
      this.tagName = tagName.toUpperCase();
      this.parentElement = null;
      this.childNodes = [];
      this.attributes = new Map();
      this.dataset = Object.create(null);
      this.style = Object.create(null);
      this.className = '';
      this.id = '';
      this.hidden = false;
      this._textContent = '';
      this.listeners = new Map();
    }

    get children() { return this.childNodes; }
    get parentNode() { return this.parentElement; }
    get firstChild() { return this.childNodes[0] ?? null; }
    get isConnected() {
      let element = this;
      while (element) {
        if (element === document.documentElement) return true;
        element = element.parentElement;
      }
      return false;
    }
    get nextElementSibling() {
      if (!this.parentElement) return null;
      const siblings = this.parentElement.children;
      return siblings[siblings.indexOf(this) + 1] ?? null;
    }
    get offsetWidth() { return this.id === 'codex-usage-tooltip' ? 120 : 0; }
    get offsetHeight() { return this.id === 'codex-usage-tooltip' ? 60 : 0; }
    get textContent() {
      return this.childNodes.length ? this.childNodes.map(child => child.textContent).join('') : this._textContent;
    }
    set textContent(value) {
      this.childNodes = [];
      this._textContent = String(value);
    }
    set innerHTML(markup) {
      this._innerHTML = markup;
      this.childNodes = [];
      const add = (tag, className = '', text = '') => {
        const element = document.createElement(tag);
        element.className = className;
        if (text) element.textContent = text;
        this.append(element);
        return element;
      };
      if (this.className === 'usage-primary' || this.className === 'usage-secondary') {
        const ring = add('svg', 'usage-ring');
        const value = document.createElement('circle');
        value.className = 'usage-ring-value';
        ring.append(value);
        add('span', 'usage-number', '—');
        add('span', 'usage-window');
      } else if (this.className === 'usage-combined') {
        const rings = add('div', 'gemini-rings');
        for (const [ringName, valueName] of [
          ['gemini-ring-five-hour', 'gemini-five-hour-value'],
          ['gemini-ring-weekly', 'gemini-weekly-value']
        ]) {
          const ring = document.createElement('svg');
          ring.className = `gemini-ring ${ringName}`;
          const value = document.createElement('circle');
          value.className = `gemini-value ${valueName}`;
          ring.append(value);
          rings.append(ring);
        }
        add('span', 'gemini-name', 'Gemini');
        const codex = add('div', 'codex-summary');
        addTo(codex, 'span', 'codex-label', 'Codex');
        addTo(codex, 'span', 'codex-number', '—');
      }
      function addTo(parent, tag, className, text = '') {
        const element = document.createElement(tag);
        element.className = className;
        if (text) element.textContent = text;
        parent.append(element);
        return element;
      }
    }
    get innerHTML() { return this._innerHTML ?? ''; }
    append(...elements) {
      for (const element of elements) {
        element.remove();
        element.parentElement = this;
        this.childNodes.push(element);
      }
    }
    appendChild(element) { this.append(element); return element; }
    insertBefore(element, before) {
      element.remove();
      const index = before ? this.childNodes.indexOf(before) : -1;
      element.parentElement = this;
      this.childNodes.splice(index < 0 ? this.childNodes.length : index, 0, element);
    }
    remove() {
      if (!this.parentElement) return;
      if (this.contains(document.activeElement)) {
        const focused = document.activeElement;
        document.activeElement = document.body;
        focused.dispatch('blur');
      }
      const siblings = this.parentElement.childNodes;
      const index = siblings.indexOf(this);
      if (index >= 0) siblings.splice(index, 1);
      this.parentElement = null;
    }
    contains(target) { return this === target || this.childNodes.some(child => child.contains(target)); }
    setAttribute(name, value) {
      this.attributes.set(name, String(value));
      if (name === 'id') this.id = String(value);
    }
    getAttribute(name) { return this.attributes.get(name) ?? null; }
    hasAttribute(name) { return this.attributes.has(name) || this.dataKey(name) in this.dataset; }
    dataKey(name) { return name.startsWith('data-') ? name.slice(5).replace(/-([a-z])/g, (_, c) => c.toUpperCase()) : ''; }
    removeAttribute(name) { this.attributes.delete(name); delete this.dataset[this.dataKey(name)]; }
    closest(selector) {
      for (let node = this; node; node = node.parentElement) {
        if (node.parentElement?.querySelectorAll(selector).includes(node)) return node;
      }
      return null;
    }
    addEventListener(name, callback) {
      const callbacks = this.listeners.get(name) ?? [];
      callbacks.push(callback);
      this.listeners.set(name, callbacks);
    }
    removeEventListener(name) {
      this.listeners.delete(name);
    }
    dispatch(name, event = {}) {
      for (const callback of this.listeners.get(name) ?? []) callback({ target: this, key: '', ...event });
    }
    focus() {
      if (document.activeElement === this) return;
      const previous = document.activeElement;
      document.activeElement = this;
      previous?.dispatch('blur');
      this.dispatch('focus');
    }
    matches(selector) {
      if (selector === '.h-toolbar.px-row-x') {
        const classes = this.className.split(/\s+/);
        return classes.includes('h-toolbar') && classes.includes('px-row-x');
      }
      return selector === 'nav[data-app-navigation-rail]' && this.tagName === 'NAV' &&
        this.hasAttribute('data-app-navigation-rail');
    }
    querySelector(selector) { return this.querySelectorAll(selector)[0] ?? null; }
    querySelectorAll(selector) {
      const matches = element => {
        if (selector === '.h-toolbar.px-row-x > .items-center.gap-1:is(.pe-row-x, :last-child:has(button))') {
          return element.parentElement?.className === 'h-toolbar px-row-x' &&
            (element.className === 'items-center gap-1 pe-row-x' ||
              (element.className === 'items-center gap-1' && !element.nextElementSibling &&
                element.children.some(child => child.tagName === 'BUTTON')));
        }
        if (selector.startsWith('.')) return element.className.split(/\s+/).includes(selector.slice(1));
        if (selector.startsWith('#')) return element.id === selector.slice(1);
        if (selector.startsWith('nav[')) return element.tagName === 'NAV' && element.getAttribute('data-app-navigation-rail') !== null;
        if (selector === '[role="meter"]') return element.getAttribute('role') === 'meter';
        if (/^\[[-\w]+\]$/.test(selector)) return element.hasAttribute(selector.slice(1, -1));
        return false;
      };
      const found = [];
      const visit = element => {
        for (const child of element.childNodes) {
          if (matches(child)) found.push(child);
          visit(child);
        }
      };
      visit(this);
      return found;
    }
    getBoundingClientRect() {
      if (this.tagName === 'NAV') return { x: 0, y: 0, width: 52, height };
      const footerY = height - 70;
      if (this.className === 'footer') return { x: 8, y: footerY, width: 36, height: 60 };
      if (this.className === 'help') return { x: 10, y: footerY, width: 32, height: 32 };
      if (this.id === 'codex-usage-badge') {
        const mode = this.dataset.mode;
        const badgeHeight = mode === 'dual' ? 144 : 84;
        const width = 34;
        return { x: (52 - width) / 2, y: footerY - badgeHeight - 8, width, height: badgeHeight, right: (52 + width) / 2, top: footerY - badgeHeight - 8 };
      }
      return { x: 0, y: 0, width: this.isConnected ? 1 : 0, height: this.isConnected ? 1 : 0, right: 1, top: 0 };
    }
  }

  document = {
    hidden: false,
    createElement: tag => new FakeElement(tag),
    createTreeWalker: () => ({ nextNode: () => null }),
    addEventListener() {},
    removeEventListener() {},
    querySelectorAll(selector) { return this.documentElement.querySelectorAll(selector); }
  };
  const html = document.createElement('html');
  const head = document.createElement('head');
  const body = document.createElement('body');
  html.append(head, body);
  document.documentElement = html;
  document.head = head;
  document.body = body;
  document.activeElement = body;
  const rail = document.createElement('nav');
  rail.setAttribute('data-app-navigation-rail', 'true');
  const list = document.createElement('div');
  const footer = document.createElement('div');
  footer.className = 'footer';
  const help = document.createElement('button');
  help.className = 'help';
  footer.append(help);
  rail.append(list, footer);
  body.append(rail);
  return { document, rail, footer, help };
}

function fakeClock() {
  let now = Date.UTC(2026, 0, 1, 3, 0);
  let nextId = 0;
  const timers = new Map();
  return {
    Date: class extends Date { static now() { return now; } },
    setTimeout(fn, delay) { timers.set(++nextId, { fn, at: now + delay }); return nextId; },
    clearTimeout(id) { timers.delete(id); },
    pendingCount() { return timers.size; },
    advance(delay) {
      const target = now + delay;
      while (true) {
        const pending = [...timers].filter(([, timer]) => timer.at <= target).sort((a, b) => a[1].at - b[1].at);
        if (!pending.length) break;
        const [id, timer] = pending[0];
        timers.delete(id);
        now = timer.at;
        timer.fn();
      }
      now = target;
    }
  };
}

function createBadgeRuntime(height = 270, clock) {
  const { document, rail, footer, help } = createBadgeDocument(height);
  const window = { addEventListener() {}, removeEventListener() {} };
  const observers = {};
  function observerFor(name) {
    return class {
      constructor(callback) {
        this.callback = callback;
        this.targets = new Map();
        observers[name] = this;
      }
      observe(target, options) { this.targets.set(target, options); }
      unobserve(target) { this.targets.delete(target); }
      disconnect() { this.targets.clear(); }
      emit(records) {
        const filtered = records.filter(record => {
          if (name === 'resize') return this.targets.has(record.target);
          return [...this.targets].some(([root, options]) => {
            if (root !== record.target && !(options.subtree && root.contains(record.target))) return false;
            return options[record.type] && (record.type !== 'attributes' ||
              options.attributeFilter.includes(record.attributeName));
          });
        });
        if (filtered.length) this.callback(filtered);
      }
    };
  }
  const sandbox = {
    window, document, innerWidth: 320, innerHeight: height,
    getComputedStyle: element => ({ visibility: 'visible', position: element.style.position ?? 'static', display: 'inline' }),
    MutationObserver: observerFor('mutation'), ResizeObserver: observerFor('resize'),
    NodeFilter: { SHOW_TEXT: 4 },
    setTimeout: (fn, delay) => setTimeout(fn, delay).unref(), clearTimeout, ...clock
  };
  vm.runInNewContext(`(${agent.installUsageBadge.toString()})(${agent.presentQuota.toString()}, ${agent.UI_VERSIONS.badge})`, sandbox);
  return { ...sandbox, rail, footer, help, observers, badge: document.querySelectorAll('#codex-usage-badge')[0] };
}

const codexPlus = {
  rateLimits: {
    limitId: 'codex', planType: 'plus',
    primary: { usedPercent: 64, windowDurationMins: 300, resetsAt: Math.floor(Date.now() / 1000) + 86_400 },
    secondary: { usedPercent: 27, windowDurationMins: 10080, resetsAt: Math.floor(Date.now() / 1000) + 86_400 }
  }
};

test('merge and display routing preserve fresh Gemini quota beside the Codex quota', () => {
  const response = {
    ...codexPlus,
    geminiQuota: {
      weekly: { remainingPercent: 62, resetsAt: Date.now() + 3_600_000 },
      fiveHour: { remainingPercent: 91, resetsAt: Date.now() + 1_800_000 },
      fetchedAt: Date.now()
    }
  };
  const merged = agent.mergeRateLimitsResponse(null, response);
  assert.deepEqual(merged.geminiQuota, response.geminiQuota);
  const display = agent.formatRateLimits(merged);
  assert.equal(display.mode, 'combined');
  assert.equal(display.percent, 36);
  assert.equal(display.codexLabel, 'Codex 5h');
  assert.equal(display.rings, null);
  assert.deepEqual([display.geminiQuota.fiveHour.percent, display.geminiQuota.weekly.percent], [91, 62]);
  assert.match(display.title, /Gemini 周额度：剩余 62%.*重置/);
  assert.match(display.title, /Gemini 5h额度：剩余 91%.*重置/);

  const codexOnly = agent.formatRateLimits(codexPlus);
  assert.equal(codexOnly.mode, 'dual');
  assert.equal(codexOnly.geminiQuota, null);
  assert.deepEqual(codexOnly.rings.map(ring => ring.percent), [36, 73]);

  const expired = agent.formatRateLimits({ ...response, geminiQuota: { ...response.geminiQuota, fetchedAt: Date.now() - 150_001 } });
  assert.equal(expired.mode, 'dual');
  assert.equal(expired.geminiQuota, null);
});

test('combined pill keeps footer placement and accessibility through an independent Codex expiry and fallback', () => {
  const runtime = createBadgeRuntime();
  const api = runtime.window.__codexUsageBadge;
  const helpBefore = runtime.help.getBoundingClientRect();
  const response = agent.mergeRateLimitsResponse(null, {
    rateLimits: {
      limitId: 'codex', planType: 'pro',
      primary: { usedPercent: 6, windowDurationMins: 300 },
      secondary: { usedPercent: 27, windowDurationMins: 10080 }
    },
    geminiQuota: {
      weekly: { remainingPercent: 62, resetsAt: Date.now() + 3_600_000 },
      fiveHour: { remainingPercent: 91, resetsAt: Date.now() + 1_800_000 },
      fetchedAt: Date.now()
    }
  });
  const combined = agent.formatRateLimits(response);
  api.update(combined.model);

  assert.equal(runtime.badge.dataset.mode, 'combined');
  assert.equal(runtime.badge.parentElement, runtime.rail);
  assert.equal(runtime.badge.nextElementSibling, runtime.footer);
  assert.equal(runtime.badge.getBoundingClientRect().width, 34);
  assert.ok(runtime.badge.getBoundingClientRect().x >= 0);
  assert.ok(runtime.badge.getBoundingClientRect().x + runtime.badge.getBoundingClientRect().width <= 52);
  assert.ok(runtime.badge.getBoundingClientRect().y + runtime.badge.getBoundingClientRect().height <= helpBefore.y);
  assert.equal(runtime.help.getBoundingClientRect().y, helpBefore.y);
  assert.equal(runtime.badge.getAttribute('role'), 'group');
  assert.equal(runtime.badge.getAttribute('aria-label'), 'Gemini 与 Codex 剩余用量');
  assert.doesNotMatch(runtime.badge.querySelector('.usage-combined').innerHTML, /gemini-stats|gemini-percent/);
  assert.deepEqual(runtime.badge.querySelectorAll('[role="meter"]').map(element => element.getAttribute('aria-valuenow')), ['91', '62', '73']);
  assert.deepEqual(runtime.badge.querySelectorAll('.gemini-value').map(element => element.style.strokeDashoffset), ['9', '38']);
  assert.equal(runtime.badge.querySelector('.codex-number').textContent, '73%');
  assert.equal(runtime.badge.querySelector('.codex-label').textContent, 'Codex 周');
  assert.match(runtime.badge.querySelector('.usage-combined').innerHTML, /codex-label[\s\S]*codex-number/);

  runtime.badge.dispatch('focus');
  const tooltip = runtime.document.querySelectorAll('#codex-usage-tooltip')[0];
  assert.equal(tooltip.hidden, false);
  assert.match(tooltip.textContent, /Gemini 周额度[\s\S]*Codex/);
  runtime.badge.dispatch('keydown', { key: 'Escape' });
  assert.equal(tooltip.hidden, true);

  api.update({ ...combined.model, codex: { ...combined.model.codex, updatedAt: Date.now() - 150_001 } });
  assert.equal(api.status().codexAvailable, false);
  assert.equal(api.status().geminiAvailable, true);
  assert.equal(api.status().stale, false);
  assert.equal(runtime.badge.dataset.mode, 'combined');
  assert.deepEqual(runtime.badge.querySelectorAll('.gemini-value').map(element => element.style.opacity), ['1', '1']);
  assert.equal(runtime.badge.querySelector('.codex-number').textContent, '—');
  assert.equal(runtime.badge.querySelector('.codex-summary').getAttribute('aria-valuenow'), null);

  api.update(agent.formatRateLimits(codexPlus).model);
  assert.equal(runtime.badge.dataset.mode, 'dual');
  assert.equal(runtime.badge.querySelector('.usage-primary').querySelector('.usage-number').textContent, '36%');
  assert.equal(runtime.badge.querySelector('.usage-secondary').querySelector('.usage-number').textContent, '73%');
  assert.equal(runtime.badge.getAttribute('aria-label'), 'Codex 剩余用量');
  api.destroy();
});

test('Skydive footer preserves both native buttons and only mounts once', () => {
  const { document, window, badge } = createBadgeRuntime();
  const api = window.__codexUsageBadge;
  const toolbar = document.createElement('div');
  toolbar.className = 'h-toolbar px-row-x';
  toolbar.getBoundingClientRect = () => ({ width: 284, height: 46 });
  const account = document.createElement('button');
  const slot = document.createElement('div');
  slot.className = 'items-center gap-1';
  toolbar.append(account, slot);
  document.body.append(toolbar);
  api.place();
  assert.equal(slot.children.length, 0);
  const ring = document.createElement('button');
  const skydive = document.createElement('button');
  slot.append(ring, skydive);
  api.place();
  api.place();
  assert.deepEqual(toolbar.children, [account, slot]);
  assert.deepEqual(slot.children, [badge, ring, skydive]);
  assert.equal(api.status().placed, true);
  api.destroy();
  assert.deepEqual(slot.children, [ring, skydive]);
});

test('moves one connected badge at the toolbar size threshold and after a class change', () => {
  const clock = fakeClock();
  const { document, window, badge, rail, footer, observers } = createBadgeRuntime(270, clock);
  const api = window.__codexUsageBadge;
  const toolbar = document.createElement('div');
  toolbar.className = 'h-toolbar px-row-x';
  let width = 284;
  toolbar.getBoundingClientRect = () => ({ width, height: 46 });
  const slot = document.createElement('div');
  slot.className = 'items-center gap-1';
  const ring = document.createElement('button');
  const skydive = document.createElement('button');
  let clicks = 0;
  skydive.addEventListener('click', () => { clicks++; });
  slot.append(ring, skydive);
  toolbar.append(slot);
  document.body.append(toolbar);

  observers.mutation.emit([{ type: 'childList', target: document.body, addedNodes: [toolbar], removedNodes: [] }]);
  clock.advance(100);
  assert.deepEqual(slot.children, [badge, ring, skydive]);
  assert.equal(observers.resize.targets.has(toolbar), true);
  skydive.focus();

  width = 184;
  observers.resize.emit([{ target: toolbar }]);
  observers.resize.emit([{ target: toolbar }]);
  assert.equal(clock.pendingCount(), 1);
  clock.advance(100);
  assert.equal(badge.parentElement, rail);
  assert.equal(badge.nextElementSibling, footer);
  assert.deepEqual(slot.children, [ring, skydive]);
  assert.equal(document.activeElement, skydive);
  assert.equal(document.querySelectorAll('#codex-usage-badge').length, 1);
  skydive.dispatch('click');
  assert.equal(clicks, 1);

  observers.mutation.emit([
    { type: 'childList', target: slot, addedNodes: [], removedNodes: [badge] },
    { type: 'childList', target: rail, addedNodes: [badge], removedNodes: [] },
    { type: 'attributes', target: badge, attributeName: 'style' }
  ]);
  observers.resize.emit([{ target: toolbar }, { target: rail }]);
  assert.equal(clock.pendingCount(), 0);

  badge.focus();
  badge.dispatch('keydown', { key: 'Escape' });
  width = 185;
  observers.resize.emit([{ target: toolbar }]);
  clock.advance(100);
  assert.deepEqual(slot.children, [badge, ring, skydive]);
  assert.equal(document.activeElement, badge);
  assert.equal(document.querySelectorAll('#codex-usage-tooltip')[0].hidden, true);
  assert.equal(document.querySelectorAll('#codex-usage-badge').length, 1);

  toolbar.className = 'h-toolbar';
  observers.mutation.emit([{ type: 'attributes', target: toolbar, attributeName: 'class' }]);
  clock.advance(100);
  assert.equal(badge.parentElement, rail);
  assert.equal(observers.resize.targets.has(toolbar), false);
  toolbar.className = 'h-toolbar px-row-x';
  observers.mutation.emit([{ type: 'attributes', target: toolbar, attributeName: 'class' }]);
  clock.advance(100);
  assert.deepEqual(slot.children, [badge, ring, skydive]);

  width = 180;
  observers.resize.emit([{ target: toolbar }]);
  assert.equal(clock.pendingCount(), 1);
  api.destroy();
  assert.equal(clock.pendingCount(), 0);
  assert.equal(observers.mutation.targets.size, 0);
  assert.equal(observers.resize.targets.size, 0);
  assert.equal(document.querySelectorAll('#codex-usage-badge').length, 0);
  assert.deepEqual(slot.children, [ring, skydive]);
});

test('expanded footer shows reset cards on hover, drops stale details and survives remounts', async () => {
  const { document, window, badge } = createBadgeRuntime();
  const api = window.__codexUsageBadge;
  function mountFooter() {
    const footer = document.createElement('div');
    footer.className = 'h-toolbar px-row-x';
    footer.getBoundingClientRect = () => ({ width: 300, height: 44 });
    const slot = document.createElement('div');
    slot.className = 'items-center gap-1 pe-row-x';
    const ring = document.createElement('button');
    slot.append(ring);
    footer.append(slot);
    document.body.append(footer);
    return { footer, slot, ring };
  }
  let { footer, slot, ring } = mountFooter();
  const data = agent.formatRateLimits({ ...codexPlus,
    rateLimitResetCredits: { availableCount: 2, nextExpiresAt: Date.UTC(2038, 1, 1, 17, 35) / 1000, detailsComplete: true },
    geminiQuota: {
    fiveHour: { remainingPercent: 0 }, weekly: { remainingPercent: 100 }, fetchedAt: Date.now()
  } });
  api.update(data.model);
  assert.deepEqual(slot.children, [badge, ring]);
  const rows = badge.querySelectorAll('.gemini-footer-row');
  const readings = () => rows.map(row => row.querySelector('.gemini-percent').textContent);
  assert.deepEqual(rows.map(row => row.dataset.window), ['fiveHour', 'weekly']);
  assert.deepEqual(readings(), ['0%', '100%']);
  const small = agent.formatRateLimits({ ...codexPlus, geminiQuota: {
    fiveHour: { remainingPercent: 0.03 }, weekly: { remainingPercent: 9.86 }, fetchedAt: Date.now()
  } });
  api.update(small.model);
  assert.deepEqual(readings(), ['<0.1%', '9.9%']);
  assert.deepEqual(rows.map(row => row.getAttribute('aria-valuenow')), ['0.03', '9.86']);
  assert.deepEqual(rows.map(row => row.dataset.tone), ['danger', 'danger']);
  api.update(data.model);
  assert.deepEqual(rows.map(row => row.querySelector('.gemini-fill').style.width), ['0%', '100%']);
  assert.equal(badge.getAttribute('aria-label'), 'Gemini 剩余额度');
  assert.equal(badge.querySelector('.usage-primary').hidden, true);
  assert.equal(api.status().placed, true);
  badge.dispatch('mouseenter');
  await new Promise(resolve => setTimeout(resolve, 380));
  const tip = document.querySelectorAll('#codex-usage-tooltip')[0];
  assert.equal(tip.hidden, false);
  assert.match(tip.textContent, /Gemini 5h额度.*\nGemini 周额度.*\nGemini 更新：.*SGT/);
  assert.match(tip.textContent, /Codex 重置卡：2 张可用\n最近到期：2038\/02\/02 01:35（新加坡时间）/);
  badge.dispatch('mouseleave');
  assert.equal(tip.hidden, true);
  footer.remove();
  ({ footer, slot, ring } = mountFooter());
  api.place();
  assert.deepEqual(slot.children, [badge, ring]);
  assert.equal(document.querySelectorAll('#codex-usage-badge').length, 1);
  api.update({ ...data.model, codex: { ...data.model.codex, updatedAt: Date.now() - 151000 } });
  assert.match(tip.textContent, /Codex 重置卡：暂不可用/);
  assert.doesNotMatch(tip.textContent, /2038|2 张/);
  assert.deepEqual(readings(), ['0%', '100%']);
  api.update(agent.formatRateLimits(codexPlus).model);
  assert.deepEqual(readings(), ['—', '—']);
  assert.deepEqual(rows.map(row => row.getAttribute('aria-valuenow')), [null, null]);
  api.destroy();
  assert.deepEqual(slot.children, [ring]);
});

test('credit summaries distinguish zero, unavailable and incomplete details', () => {
  const cards = summary => agent.formatRateLimits({ ...codexPlus, rateLimitResetCredits: summary }).resetCredits;
  assert.equal(cards(null), null);
  assert.deepEqual(cards({ availableCount: 0 }).lines, ['Codex 重置卡：0 张可用']);
  assert.deepEqual(cards({ availableCount: 3, credits: null }).lines,
    ['Codex 重置卡：3 张可用', '最近到期：暂未获取']);
  const row = { status: 'available', resetType: 'codexRateLimits', expiresAt: 2208988800 };
  const partial = cards({ availableCount: 3, credits: [
    row, { ...row, expiresAt: 1234 }, { ...row, status: 'redeemed', expiresAt: 2145916800 },
    { ...row, resetType: 'unknown', expiresAt: 2145916800 }
  ] });
  assert.equal(partial.expiresAt, row.expiresAt * 1000);
  assert.match(partial.lines[1], /已知最早到期/);
  assert.equal(cards({ availableCount: 1, detailsComplete: true }).lines[1], '有效期：长期有效');
  assert.equal(cards({ availableCount: 1, nextExpiresAt: 1234 }), null);
});

test('renderer hides each reset and expiry without receiving another bridge update', () => {
  const clock = fakeClock();
  const now = clock.Date.now();
  const { badge, window } = createBadgeRuntime(270, clock);
  const api = window.__codexUsageBadge;
  const response = {
    rateLimits: {
      ...codexPlus.rateLimits,
      primary: { ...codexPlus.rateLimits.primary, resetsAt: (now + 2000) / 1000 }
    },
    snapshotUpdatedAt: now - 140_000,
    geminiQuota: {
      fetchedAt: now - 135_000,
      weekly: { remainingPercent: 62, resetsAt: now + 5000 },
      fiveHour: { remainingPercent: 91 }
    }
  };
  api.update(agent.formatRateLimits(response, now).model);
  const codex = badge.querySelector('.codex-summary');
  const geminiShort = badge.querySelector('.gemini-ring-five-hour');
  const geminiWeek = badge.querySelector('.gemini-ring-weekly');
  assert.equal(codex.getAttribute('aria-valuenow'), '36');
  assert.equal(geminiWeek.getAttribute('aria-valuenow'), '62');

  clock.advance(2000);
  assert.equal(codex.getAttribute('aria-valuenow'), '73');
  assert.equal(codex.getAttribute('aria-label'), 'Codex 周');
  assert.equal(codex.querySelector('.codex-label').textContent, 'Codex 周');
  assert.match(codex.getAttribute('aria-valuetext'), /等待核实/);
  assert.doesNotMatch(codex.getAttribute('aria-valuetext'), /36%/);
  assert.equal(geminiWeek.getAttribute('aria-valuenow'), '62');

  clock.advance(3000);
  assert.equal(geminiWeek.getAttribute('aria-valuenow'), null);
  assert.match(geminiWeek.getAttribute('aria-valuetext'), /等待核实/);
  assert.equal(geminiShort.getAttribute('aria-valuenow'), '91');

  clock.advance(5000);
  assert.equal(api.status().codexAvailable, false);
  assert.equal(api.status().geminiAvailable, true);
  assert.equal(geminiShort.getAttribute('aria-valuenow'), '91');

  clock.advance(5000);
  assert.equal(geminiShort.getAttribute('aria-valuenow'), null);
  assert.equal(api.status().stale, true);
  api.destroy();
});

test('Codex chooses the nearest 7-day reading and a Pro account can display just its 5h quota', () => {
  const rateLimits = {
    limitId: 'codex', planType: 'pro',
    primary: { windowDurationMins: 8640, usedPercent: 45 },
    secondary: { windowDurationMins: 10070, usedPercent: 70 }
  };
  assert.equal(agent.formatRateLimits({ rateLimits }).percent, 30);
  rateLimits.secondary.windowDurationMins = 11520;
  assert.equal(agent.formatRateLimits({ rateLimits }).percent, 55, 'the 6-day and 8-day endpoints are accepted');
  rateLimits.primary.windowDurationMins = 300;
  rateLimits.secondary.windowDurationMins = 8640 - 1;
  const shortOnly = agent.formatRateLimits({ rateLimits });
  assert.equal(shortOnly.percent, 55);
  assert.equal(shortOnly.mode, 'single');
  assert.equal(shortOnly.codexLabel, 'Codex 5h');
});

test('SGT is the default and local reset formatting is scoped to each update', () => {
  const now = Date.UTC(2026, 0, 1, 15, 0);
  const reset = Date.UTC(2026, 0, 1, 20, 0) / 1000;
  const response = {
    rateLimits: { limitId: 'codex', primary: { windowDurationMins: 300, usedPercent: 11, resetsAt: reset } },
    rateLimitResetCredits: { availableCount: 1, nextExpiresAt: reset }
  };
  assert.match(agent.formatRateLimits(response, now).title, /1\/2 04:00 SGT/);
  const local = agent.formatRateLimits({ ...response, usesLocalTime: true }, now);
  assert.ok(local.title.includes(new Intl.DateTimeFormat().resolvedOptions().timeZone));
  assert.doesNotMatch(local.title, /SGT|新加坡时间/);
  assert.match(agent.formatRateLimits(response, now).resetCredits.lines[1], /新加坡时间/);
});

test('renewed quota freshness with identical readings does not repaint meter attributes', () => {
  const clock = fakeClock();
  const now = clock.Date.now();
  const { badge, window } = createBadgeRuntime(270, clock);
  const api = window.__codexUsageBadge;
  const data = agent.formatRateLimits({ ...codexPlus, snapshotUpdatedAt: now }, now).model;
  api.update(data);
  let writes = 0;
  const meter = badge.querySelector('.usage-primary');
  const setAttribute = meter.setAttribute.bind(meter);
  meter.setAttribute = (...args) => { writes++; setAttribute(...args); };
  clock.advance(1000);
  api.update({ ...data, codex: { ...data.codex, updatedAt: clock.Date.now() } });
  assert.equal(writes, 0);
  assert.equal(api.status().updatedAt, clock.Date.now());
  api.destroy();
});

test('thread markers give unknown and real zero distinct states and expire without polling', () => {
  const clock = fakeClock();
  const runtime = createBadgeRuntime(270, clock);
  const id = '00000000-0000-4000-8000-000000000001';
  const row = runtime.document.createElement('div');
  const title = runtime.document.createElement('span');
  row.setAttribute('data-app-action-sidebar-thread-row', '');
  row.setAttribute('data-app-action-sidebar-thread-id', 'local:' + id);
  row.setAttribute('data-app-action-sidebar-thread-host-id', 'local');
  row.setAttribute('data-app-action-sidebar-thread-kind', 'local');
  title.setAttribute('data-thread-title', '');
  row.append(title);
  runtime.rail.append(row);
  vm.runInNewContext(`(${agent.installThreadTokens.toString()})()`, runtime);
  const api = runtime.window.__codexThreadTokens;
  const marker = title.querySelector('[data-codex-thread-tokens]');
  assert.deepEqual(Array.from(api.requestedIds()), [id]);
  api.update({ ok: true, totals: {}, checkedAt: clock.Date.now() });
  assert.equal(marker.dataset.state, 'unknown');
  assert.equal(marker.dataset.level, undefined);
  assert.match(marker.getAttribute('aria-label'), /暂无/);
  api.update({ ok: true, totals: { [id]: 0 }, checkedAt: clock.Date.now() });
  assert.equal(marker.dataset.state, 'ready');
  assert.equal(marker.dataset.level, '0');
  assert.equal(marker.getAttribute('aria-label'), '累计使用 0 Token');
  api.update({ ok: true, totals: { [id]: 140 }, checkedAt: clock.Date.now() });
  assert.match(marker.getAttribute('aria-label'), /最近一次增加 140/);
  marker.dispatch('click', { button: 0 });
  assert.equal(marker.hasAttribute('data-following'), false);
  let canceled = 0;
  const focus = { button: 0, altKey: true, preventDefault() { canceled++; }, stopPropagation() {} };
  marker.dispatch('click', focus);
  assert.equal(marker.hasAttribute('data-following'), true);
  marker.dispatch('click', focus);
  assert.equal(canceled, 2);
  assert.equal(marker.hasAttribute('data-following'), false);
  api.update({ ok: true, totals: { [id]: 0 }, checkedAt: clock.Date.now() });
  assert.equal(marker.getAttribute('aria-label'), '累计使用 0 Token');
  row.setAttribute('data-app-action-sidebar-thread-host-id', 'remote');
  api.refresh();
  assert.equal(marker.dataset.state, 'unlinked');
  row.setAttribute('data-app-action-sidebar-thread-host-id', 'local');
  api.refresh();
  clock.advance(30_000);
  assert.equal(marker.dataset.state, 'stale');
  assert.equal(marker.dataset.level, undefined);
  api.renew(clock.Date.now());
  assert.equal(marker.dataset.level, '0');
  api.destroy();
  runtime.window.__codexUsageBadge.destroy();
});

test('fractional quota stays distinct from empty, full, unavailable and the low threshold', () => {
  for (const [remainingPercent, text] of [[0, '0%'], [0.03, '<0.1%'], [3.25, '3.2%'], [9.86, '9.9%'],
    [9.99, '9.9%'], [10, '10%'], [99.8, '>99%'], [100, '100%']]) {
    const meter = agent.formatRateLimits({ geminiQuota: { weekly: { remainingPercent }, fetchedAt: Date.now() } }).geminiQuota.weekly;
    assert.equal(meter.percent, remainingPercent);
    assert.equal(meter.digits, text);
    assert.ok(meter.title.includes(text));
  }
  const rateLimits = { ...codexPlus.rateLimits, planType: 'pro',
    primary: { ...codexPlus.rateLimits.primary, usedPercent: 99.97 },
    secondary: { ...codexPlus.rateLimits.secondary, resetsAt: 1 } };
  const fallback = agent.formatRateLimits({ rateLimits });
  assert.equal(fallback.digits, '<0.1%');
  assert.equal(fallback.codexLabel, 'Codex 5h');
  rateLimits.primary.usedPercent = 124;
  assert.equal(agent.formatRateLimits({ rateLimits }).digits, '—');
});

test('local draft rows resolve the persisted ID only, sharing color and level with Recent', () => {
  const clock = fakeClock();
  const runtime = createBadgeRuntime(270, clock);
  const id = '00000000-0000-4000-8000-000000000001';
  const draft = '00000000-0000-4000-8000-000000000002';
  function add(key,host) {
    const row = runtime.document.createElement('div');
    row.setAttribute('data-app-action-sidebar-thread-row', '');
    row.setAttribute('data-app-action-sidebar-thread-id', key);
    row.setAttribute('data-app-action-sidebar-thread-host-id', host);
    row.setAttribute('data-app-action-sidebar-thread-kind', 'local');
    const title = runtime.document.createElement('span');
    title.setAttribute('data-thread-title','');
    row.append(title); runtime.rail.append(row);
    return row;
  }
  const key = 'local:client-new-thread:' + draft;
  const row = add(key,'local');
  const remote = add(key,'remote');
  remote.setAttribute('data-sidebar-archive-thread-id', id);
  runtime.window.__codexProjectColors = {colorForProjectName: name => name === 'Example' ? 'green' : null};
  vm.runInNewContext(`(${agent.installThreadTokens.toString()})()`, runtime);
  const api = runtime.window.__codexThreadTokens;
  assert.deepEqual(Array.from(api.requestedIds()), []);
  row.setAttribute('data-sidebar-archive-thread-id','invalid'); api.refresh();
  assert.deepEqual(Array.from(api.requestedIds()), []);
  row.setAttribute('data-sidebar-archive-thread-id', id);
  const recent = add('local:' + id,'local');
  api.refresh();
  assert.deepEqual(Array.from(api.requestedIds()), [id]);
  api.update({ok:true, totals:{[id]:140},projectNames:{[id]:'Example'},checkedAt:clock.Date.now()});
  const badge = r => r.querySelector('[data-codex-thread-tokens]');
  for (const item of [row, recent]) {
    assert.equal(badge(item).dataset.state,'ready');
    assert.equal(badge(item).dataset.projectColor,'green');
    assert.equal(badge(item).dataset.level,'1');
  }
  assert.equal(badge(remote).dataset.state,'unlinked');
  row.removeAttribute('data-sidebar-archive-thread-id'); api.refresh();
  assert.equal(badge(row).dataset.state,'unlinked');
  api.destroy(); runtime.window.__codexUsageBadge.destroy();
});
