import assert from 'node:assert/strict';
import { beforeEach, test } from 'node:test';
import { openSheet } from './sheet.js';

class Element {
  constructor(tag, doc) {
    Object.assign(this, { tag, doc, children: [], textContent: '', className: '', disabled: false,
      open: false, attributes: {}, listeners: {}, parent: null, isConnected: false });
  }
  append(...nodes) { for (const n of nodes) { n.parent = this; n.isConnected = true; this.children.push(n); } }
  replaceChildren(...nodes) { this.children = []; this.append(...nodes); }
  set innerHTML(_value) { throw new Error('The sheet must use plain text'); }
  setAttribute(k, v) { this.attributes[k] = String(v); }
  addEventListener(type, fn) { (this.listeners[type] ||= []).push(fn); }
  emit(type, event = {}) { for (const fn of this.listeners[type] || []) fn(event); }
  focus() { this.doc.activeElement = this; }
  showModal() { this.open = true; }
  close() { if (!this.open) return; this.open = false; this.emit('close'); }
  remove() { this.parent.children = this.parent.children.filter((c) => c !== this); this.isConnected = false; }
  all() { return [this, ...this.children.flatMap((c) => c.all())]; }
}

let doc;
let opener;
beforeEach(() => {
  doc = { activeElement: null };
  doc.createElement = (tag) => new Element(tag, doc);
  doc.body = new Element('body', doc);
  opener = new Element('button', doc);
  doc.body.append(opener);
  opener.focus();
});

const buttons = () => doc.body.all().filter((n) => n.tag === 'button' && n !== opener);
const find = (cls) => doc.body.all().find((n) => n.className.split(' ').includes(cls));
const button = (label) => buttons().find((n) => n.textContent === label);
const open = (options = {}) => openSheet({ title: 'Add <agent>', body: new Element('div', doc), document: doc, ...options });

test('opens a modal dialog with plain-text title and subtitle', () => {
  open({ subtitle: 'Team <x>' });
  const dialog = find('wm-sheet');
  assert.equal(dialog.open, true);
  assert.equal(find('wm-sheet-title').textContent, 'Add <agent>');
  assert.equal(find('wm-sheet-subtitle').textContent, 'Team <x>');
  assert.equal(dialog.attributes['aria-labelledby'], find('wm-sheet-title').id);
});

test('close removes the dialog, calls onClose once and returns focus to the opener', () => {
  let closed = 0;
  const sheet = open({ onClose: () => { closed += 1; } });
  button('Close').focus();
  sheet.close();
  sheet.close();
  assert.equal(closed, 1);
  assert.equal(find('wm-sheet'), undefined);
  assert.equal(doc.activeElement, opener);
});

test('the native cancel path (Esc) closes the same way', () => {
  let closed = 0;
  open({ onClose: () => { closed += 1; } });
  find('wm-sheet').close();
  assert.equal(closed, 1);
  assert.equal(doc.activeElement, opener);
});

test('busy disables the actions but never Close, and keeps disabled actions disabled after', () => {
  const clicks = [];
  const sheet = open({ actions: [
    { label: 'Start', primary: true, onClick: () => clicks.push('start') },
    { label: 'Later', disabled: true, onClick: () => clicks.push('later') },
  ] });
  button('Start').emit('click');
  sheet.setBusy(true);
  assert.equal(button('Start').disabled, true);
  assert.equal(button('Close').disabled, false);
  assert.equal(find('wm-sheet').attributes['aria-busy'], 'true');
  sheet.setBusy(false);
  assert.equal(button('Start').disabled, false);
  assert.equal(button('Later').disabled, true);
  assert.deepEqual(clicks, ['start']);
});

test('setActions replaces the buttons and keeps the busy state', () => {
  const sheet = open({ actions: [{ label: 'Start' }] });
  sheet.setBusy(true);
  sheet.setActions([{ label: 'Again' }]);
  assert.equal(button('Start'), undefined);
  assert.equal(button('Again').disabled, true);
});

test('setError is an alert in plain text and empties again', () => {
  const sheet = open();
  const error = find('wm-sheet-error');
  assert.equal(error.attributes.role, 'alert');
  sheet.setError('no such <role>');
  assert.equal(error.textContent, 'no such <role>');
  sheet.setError('');
  assert.equal(error.textContent, '');
});

test('a second sheet closes the first', () => {
  let closed = 0;
  open({ onClose: () => { closed += 1; } });
  open();
  assert.equal(closed, 1);
  assert.equal(doc.body.all().filter((n) => n.tag === 'dialog').length, 1);
});
