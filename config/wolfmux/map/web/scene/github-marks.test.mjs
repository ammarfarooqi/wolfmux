import assert from 'node:assert/strict';
import test from 'node:test';
import { createGithubMarkNodes } from './github-marks.mjs';

test('mark nodes render plain text and remove the old mark and connector', (t) => {
  const attached = [];
  const element = (tag) => {
    let text = '';
    return {
      tag, children: [], dataset: {}, attrs: {},
      set textContent(value) { text = value; },
      get textContent() { return text + this.children.map((child) => child.textContent).join(''); },
      set innerHTML(_) { assert.fail('GitHub marks must use text nodes'); },
      setAttribute(name, value) { this.attrs[name] = value; },
      append(...children) { this.children.push(...children); },
      remove() { attached.splice(attached.indexOf(this), 1); },
    };
  };
  const previous = globalThis.document;
  globalThis.document = { createElement: element, createElementNS: (_ns, tag) => element(tag) };
  t.after(() => {
    if (previous === undefined) delete globalThis.document;
    else globalThis.document = previous;
  });

  const place = createGithubMarkNodes((node) => attached.push(node));
  const locate = () => ({ anchor: {}, island: {} });
  const name = '<img src=x onerror="alert(1)">';
  const [passed] = place([{ id: 'agent', kind: 'passed', role: name }], locate);
  assert.equal(passed.node.textContent, name, 'the tick shows only the name on the map');
  assert.equal(passed.node.attrs['aria-label'], name + ' · Checks passed');
  assert.equal(passed.node.title, passed.node.attrs['aria-label']);
  const firstLine = element('span');
  attached.push(firstLine);
  passed.line = firstLine;

  const [alert] = place([{ id: 'agent', kind: 'alert', role: name, number: 14,
    reasons: ['Merge conflict', 'Merge conflict'], problem: 'Could not reach GitHub' }], locate);
  assert.deepEqual(attached, [alert.node]);
  assert.match(alert.full.textContent, /#14Merge conflictCould not reach GitHub/);
  assert.equal(alert.full.children[0].children[1].tag, 'bdi');
  assert.equal(alert.compact.textContent, name + '1 alert');
  assert.equal(alert.node.attrs['aria-label'], name + ' · #14 · 1 alert · Merge conflict · Could not reach GitHub');
  assert.equal(alert.node.attrs.role, 'img');

  const [two] = place([{ id: 'agent', kind: 'alert', role: name, number: 14,
    reasons: ['2 checks failed', 'Merge conflict'] }], locate);
  assert.equal(two.compact.textContent, name + '2 alerts');
  assert.match(two.node.attrs['aria-label'], /2 alerts · 2 checks failed · Merge conflict$/);

  const line = element('span');
  attached.push(line);
  two.line = line;
  assert.deepEqual(place([], locate), []);
  assert.deepEqual(attached, []);
});
