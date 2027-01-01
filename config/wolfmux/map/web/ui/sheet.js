// The one sheet of the Map: a modal <dialog> for "New team", "Add agent" and the like.
// The browser gives the focus trap and Esc; closing always stays possible, also while busy,
// because the act itself goes on in the app. Every text is set as text, never as HTML.
let current = null;
let serial = 0;

export function openSheet({ title, subtitle = '', body, actions = [], onClose, document: doc = globalThis.document }) {
  current?.close();
  const opener = doc.activeElement;
  const element = (tag, className, text) => {
    const node = doc.createElement(tag);
    if (className) node.className = className;
    if (text !== undefined) node.textContent = text;
    return node;
  };

  const dialog = element('dialog', 'wm-sheet');
  const heading = element('h2', 'wm-sheet-title', title);
  heading.id = `wm-sheet-title-${++serial}`;
  dialog.setAttribute('aria-labelledby', heading.id);

  const head = element('header', 'wm-sheet-head');
  const names = element('div', 'wm-sheet-names');
  names.append(heading);
  if (subtitle) names.append(element('p', 'wm-sheet-subtitle', subtitle));
  const closer = element('button', 'wm-sheet-close', 'Close');
  closer.type = 'button';
  head.append(names, closer);

  const scroller = element('div', 'wm-sheet-body');
  if (body) scroller.append(body);
  const error = element('p', 'wm-sheet-error');
  error.setAttribute('role', 'alert');
  const bar = element('footer', 'wm-sheet-actions');
  dialog.append(head, scroller, error, bar);

  let busy = false;
  let closed = false;
  let buttons = [];
  const paint = () => {
    for (const { node, action } of buttons) node.disabled = busy || Boolean(action.disabled);
  };
  const setActions = (next) => {
    buttons = next.map((action) => {
      const node = element('button', action.primary ? 'wm-sheet-action primary' : 'wm-sheet-action', action.label);
      node.type = 'button';
      node.addEventListener('click', () => action.onClick?.());
      return { node, action };
    });
    bar.replaceChildren(...buttons.map((b) => b.node));
    paint();
  };

  const finish = () => {
    if (closed) return;
    closed = true;
    if (current === sheet) current = null;
    dialog.remove();
    if (opener?.isConnected) opener.focus();
    onClose?.();
  };
  const sheet = {
    dialog,
    body: scroller,
    close() {
      dialog.close();
      finish();
    },
    setBusy(next) {
      busy = Boolean(next);
      dialog.setAttribute('aria-busy', String(busy));
      paint();
    },
    setError(text) { error.textContent = text || ''; },
    setActions,
  };

  closer.addEventListener('click', () => sheet.close());
  dialog.addEventListener('close', finish);
  // The Map has single-key shortcuts; typing in a sheet must not reach them.
  dialog.addEventListener('keydown', (event) => event.stopPropagation());
  setActions(actions);
  doc.body.append(dialog);
  dialog.showModal();
  current = sheet;
  return sheet;
}
