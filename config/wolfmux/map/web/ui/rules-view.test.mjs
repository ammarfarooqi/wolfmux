import assert from 'node:assert/strict';
import { test } from 'node:test';
import { createRulesView } from './rules-view.mjs';

const protocol = {
  id: 'manager', title: 'One manager', summary: 'The lead assigns work.',
  body: 'Workers report to their own lead.', source: 'TEAM_PROTOCOL.md', changed_at: null, changed_by: null,
};
const memory = {
  id: 'fixture', title: 'Fixture check', summary: null, body: 'The marker is <b>ready</b>.',
  source: 'Shared memory: Harbor', changed_at: '2026-12-29T08:30:00Z', changed_by: 'default.lead',
};
const sections = [
  { id: 'protocol', title: 'Wolfmux protocol', items: [protocol] },
  { id: 'team', title: 'Team rules and shared memories', items: [memory] },
  { id: 'empty', title: 'CTO rules', items: [] },
];

function harness() {
  let focused = null;
  class Element {
    constructor(tag) {
      this.tag = tag;
      this.children = [];
      this.attributes = new Map();
      this.listeners = new Map();
      this.value = '';
    }
    set textContent(text) { this.text = text; }
    get textContent() { return this.text ?? this.children.map((child) => child.textContent).join(''); }
    set innerHTML(value) { throw new Error('Unexpected HTML: ' + value); }
    append(...children) { this.children.push(...children); }
    replaceChildren(...children) { this.children = children; }
    setAttribute(key, value) { this.attributes.set(key, value); }
    addEventListener(key, callback) { this.listeners.set(key, callback); }
    contains(node) { return this === node || this.children.some((child) => child.contains(node)); }
    focus() { focused = this; }
    showModal() { this.open = true; }
    close() { this.open = false; }
    fire(type, props = {}) {
      this.listeners.get(type)?.({ target: this, preventDefault() {}, stopPropagation() {}, ...props });
    }
    find(predicate) {
      if (predicate(this)) return this;
      for (const child of this.children) {
        const match = child.find(predicate);
        if (match) return match;
      }
    }
  }
  const calls = [];
  const view = createRulesView((signal) => new Promise((resolve, reject) => {
    calls.push({ signal, resolve, reject });
  }), { createElement: (tag) => new Element(tag), get activeElement() { return focused; } });
  return {
    ...view, calls, focus: () => focused,
    withClass: (name) => view.dialog.find((node) => node.className?.split(' ').includes(name)),
    buttonFor: (label) => view.dialog.find((node) => node.tag === 'button' && node.textContent === label),
  };
}

test('loads one rule, filters across sections, and writes rule data as text', async () => {
  const view = harness();
  view.button.fire('click');
  assert.equal(view.calls.length, 1);
  assert.equal(view.withClass('bay-rules-status').textContent, 'Loading rules…');
  view.calls[0].resolve({ sections });
  await new Promise(setImmediate);
  assert.equal(view.buttonFor('CTO rules'), undefined);
  const rule = view.withClass('bay-rules-rule');
  assert.ok(rule.textContent.includes(protocol.summary + protocol.body));
  assert.ok(rule.textContent.includes(protocol.source));
  assert.ok(!rule.textContent.includes(memory.body));
  assert.ok(!rule.textContent.includes('Changed'));

  view.buttonFor('Wolfmux protocol').fire('click');
  const search = view.withClass('bay-rules-search');
  search.value = 'harbor <b>ready</b>';
  search.fire('input');
  assert.equal(view.buttonFor(protocol.title), undefined);
  assert.ok(rule.textContent.includes(memory.body));
  assert.ok(rule.textContent.includes(memory.changed_by));
  assert.ok(rule.textContent.includes('2026'));

  search.value = 'no such rule';
  search.fire('input');
  assert.ok(rule.hidden);
  assert.equal(view.withClass('bay-rules-status').textContent, 'No rules found.');
});

test('uses arrow keys and Enter to read a result and restores focus on Escape', async () => {
  const view = harness();
  view.button.fire('click');
  view.calls[0].resolve({ sections });
  await new Promise(setImmediate);
  const search = view.withClass('bay-rules-search');
  assert.equal(view.focus(), search);

  view.dialog.fire('keydown', { target: search, key: 'ArrowDown' });
  assert.equal(view.focus(), view.buttonFor(protocol.title));
  view.dialog.fire('keydown', { target: view.focus(), key: 'ArrowDown' });
  assert.equal(view.focus(), view.buttonFor(memory.title));
  view.dialog.fire('keydown', { target: search, key: 'Enter' });
  assert.equal(view.focus(), view.withClass('bay-rules-rule'));
  assert.equal(view.buttonFor('Next').disabled, true);
  view.buttonFor('Previous').fire('click');
  assert.ok(view.withClass('bay-rules-rule').textContent.includes(protocol.body));

  view.dialog.fire('keydown', { target: view.focus(), key: 'Escape' });
  assert.equal(view.dialog.open, false);
  assert.equal(view.focus(), view.button);
  assert.equal(view.withClass('bay-rules-rule').textContent, '');
});

test('recovers after retry and ignores replies from a closed view', async () => {
  const view = harness();
  view.button.fire('click');
  view.calls[0].reject(Error('private diagnostic'));
  await new Promise(setImmediate);
  assert.equal(view.withClass('bay-rules-status').textContent, 'Could not load rules.');
  view.buttonFor('Try again').fire('click');
  assert.equal(view.calls.length, 2);
  view.calls[1].resolve({ sections });
  await new Promise(setImmediate);
  assert.ok(view.withClass('bay-rules-rule').textContent.includes(protocol.body));
  assert.ok(view.buttonFor('Try again').hidden);
  view.buttonFor('Close').fire('click');

  view.button.fire('click');
  view.buttonFor('Close').fire('click');
  assert.ok(view.calls[2].signal.aborted);
  view.button.fire('click');
  view.calls[2].resolve({ sections });
  view.calls[3].resolve({ sections: [] });
  await new Promise(setImmediate);
  assert.equal(view.buttonFor(protocol.title), undefined);
  assert.equal(view.withClass('bay-rules-status').textContent, 'No rules found.');
});

test('rejects malformed data before displaying any section or rule', async () => {
  for (const answer of [null, { sections: {} }, { sections: [null] },
    { sections: [{ ...sections[0], items: {} }] },
    { sections: [sections[0], { ...sections[1], items: [null] }] },
    { sections: [{ ...sections[0], items: [{ ...protocol, body: {} }] }] }]) {
    const view = harness();
    view.button.fire('click');
    view.calls[0].resolve(answer);
    await new Promise(setImmediate);
    assert.equal(view.withClass('bay-rules-status').textContent, 'Could not load rules.');
    assert.ok(!view.buttonFor('Try again').hidden);
    assert.equal(view.buttonFor('All rules'), undefined);
    assert.equal(view.buttonFor(protocol.title), undefined);
    assert.ok(view.withClass('bay-rules-rule').hidden);
  }
});

test('uses the summary first line or the ID when a rule has no title', async () => {
  const view = harness();
  view.button.fire('click');
  view.calls[0].resolve({ sections: [{
    ...sections[0],
    items: [
      { ...protocol, title: null, summary: 'Lead assigns work\r\nDetails follow.' },
      { ...memory, title: '  ' },
    ],
  }] });
  await new Promise(setImmediate);
  assert.ok(view.buttonFor('Lead assigns work'));
  assert.ok(view.withClass('bay-rules-rule').textContent.startsWith('Lead assigns work'));
  view.buttonFor(memory.id).fire('click');
  assert.ok(view.withClass('bay-rules-rule').textContent.startsWith(memory.id));
});

test('tells the reader to get a new key in the dialog when rules access is denied', async () => {
  const view = harness();
  view.button.fire('click');
  view.calls[0].reject(Object.assign(Error('Forbidden'), { status: 403 }));
  await new Promise(setImmediate);
  assert.equal(view.withClass('bay-rules-status').textContent, 'This page has no valid key. Run teamctl map again.');
  assert.ok(view.buttonFor('Try again').hidden);
});
