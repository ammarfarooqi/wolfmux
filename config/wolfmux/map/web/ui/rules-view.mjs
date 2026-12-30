function changeTime(value) {
  if (!value) return '';
  const date = new Date(value);
  return Number.isNaN(date.getTime()) ? value : date.toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' });
}

const nonemptyText = (value) => typeof value === 'string' && value.trim().length > 0;
const optionalText = (value) => value == null || typeof value === 'string';

function validItem(item) {
  if (!nonemptyText(item?.id)) return false;
  const { title, summary, body, source, changed_by, changed_at } = item;
  return [title, summary, body, source, changed_by, changed_at].every(optionalText);
}

function validSection(section) {
  return nonemptyText(section?.id) && nonemptyText(section.title) &&
    Array.isArray(section.items) && section.items.every(validItem);
}

function ruleTitle(item) {
  const firstLine = item.summary?.trim().split(/\r?\n/, 1)[0];
  return item.title?.trim() || firstLine?.trim() || item.id;
}

export function createRulesView(requestRules, doc = document) {
  function element(tag, className, text) {
    const node = doc.createElement(tag);
    if (className) node.className = className;
    if (text != null) node.textContent = text;
    return node;
  }

  function action(text, activate, className = '') {
    const node = element('button', className, text);
    node.type = 'button';
    node.addEventListener('click', activate);
    return node;
  }

  const button = action('Rules', open, 'bay-rules-trigger bay-card');
  button.setAttribute('aria-haspopup', 'dialog');
  const dialog = element('dialog', 'bay-rules bay-card');
  dialog.setAttribute('aria-labelledby', 'bay-rules-heading');
  const header = element('header', 'bay-rules-header');
  const heading = element('h2', '', 'Rules');
  heading.id = 'bay-rules-heading';
  header.append(heading, action('Close', close));

  const search = element('input', 'bay-rules-search');
  search.type = 'search';
  search.placeholder = 'Search all rules';
  search.setAttribute('aria-label', 'Search all rules');
  search.autofocus = true;

  const status = element('p', 'bay-rules-status');
  status.setAttribute('role', 'status');
  const retry = action('Try again', load, 'bay-rules-retry');
  const content = element('div', 'bay-rules-content');
  const sectionNav = element('nav', 'bay-rules-sections');
  sectionNav.setAttribute('aria-label', 'Sections');
  const titleNav = element('nav', 'bay-rules-titles');
  titleNav.setAttribute('aria-label', 'Rule titles');
  const rule = element('article', 'bay-rules-rule');
  rule.tabIndex = -1;
  rule.setAttribute('aria-labelledby', 'bay-rule-title');
  content.append(sectionNav, titleNav, rule);
  dialog.append(header, search, status, retry, content);

  let sections = [];
  let sectionButtons = [];
  let sectionId = null;
  let results = [];
  let titleButtons = [];
  let selected = -1;
  let pending;

  function renderSections() {
    sectionButtons = [{ id: null, title: 'All rules' }, ...sections].map(({ id, title }) => {
      const control = action(title, () => {
        sectionId = id;
        renderTitles();
      });
      return { id, control };
    });
    sectionNav.replaceChildren(...sectionButtons.map(({ control }) => control));
    sectionNav.hidden = !sections.length;
  }

  function renderTitles() {
    const terms = search.value.toLowerCase().trim().split(/\s+/).filter(Boolean);
    results = sections.flatMap((section) => {
      if (sectionId !== null && section.id !== sectionId) return [];
      return section.items.filter((item) => {
        const text = [section.title, ruleTitle(item), item.summary, item.body, item.source,
          item.changed_by, item.changed_at, changeTime(item.changed_at)].join(' ').toLowerCase();
        return terms.every((term) => text.includes(term));
      });
    });
    for (const { id, control } of sectionButtons) {
      control.setAttribute('aria-pressed', String(id === sectionId));
    }
    titleButtons = results.map((item, index) => action(ruleTitle(item), () => showRule(index, rule)));
    titleNav.replaceChildren(...titleButtons);
    titleNav.hidden = !results.length;
    status.textContent = results.length ? '' : 'No rules found.';
    showRule(results.length ? 0 : -1);
  }

  function showRule(index, focusTarget) {
    selected = index;
    rule.replaceChildren();
    rule.hidden = index < 0;
    if (index < 0) return;

    for (const [position, control] of titleButtons.entries()) {
      control.tabIndex = position === selected ? 0 : -1;
      control.setAttribute('aria-current', String(position === selected));
    }

    const item = results[index];
    const title = element('h3', '', ruleTitle(item));
    title.id = 'bay-rule-title';
    rule.append(title);
    if (item.summary) rule.append(element('p', 'bay-rules-summary', item.summary));
    if (item.body) rule.append(element('p', 'bay-rules-body', item.body));

    const changed = [item.changed_by, changeTime(item.changed_at)].filter(Boolean).join(' · ');
    if (item.source || changed) {
      const details = element('footer', 'bay-rules-details');
      if (item.source) details.append(element('p', '', 'Source: ' + item.source));
      if (changed) details.append(element('p', '', (item.changed_by ? 'Changed by ' : 'Changed ') + changed));
      rule.append(details);
    }

    const navigation = element('div', 'bay-rules-navigation');
    const previous = action('Previous', () => showRule(selected - 1, rule));
    const next = action('Next', () => showRule(selected + 1, rule));
    previous.disabled = index === 0;
    next.disabled = index === results.length - 1;
    navigation.append(previous, next);
    rule.append(navigation);
    rule.scrollTop = 0;
    focusTarget?.focus();
  }

  async function load() {
    const controller = new AbortController();
    pending = controller;
    search.focus();
    retry.hidden = true;
    status.textContent = 'Loading rules…';
    try {
      const response = await requestRules(controller.signal);
      if (controller.signal.aborted) return;
      if (!Array.isArray(response?.sections) || !response.sections.every(validSection)) {
        throw new Error('Invalid rules response');
      }
      sections = response.sections.filter((section) => section.items.length);
      renderSections();
      renderTitles();
    } catch (error) {
      if (controller.signal.aborted) return;
      const denied = error?.status === 403;
      status.textContent = denied ? 'This page has no valid key. Run teamctl map again.' : 'Could not load rules.';
      retry.hidden = denied;
    } finally {
      if (pending === controller) pending = null;
    }
  }

  function open() {
    if (dialog.open) return;
    sectionNav.hidden = titleNav.hidden = rule.hidden = retry.hidden = true;
    dialog.showModal();
    load();
  }

  function close() {
    pending?.abort();
    dialog.close();
    button.focus();
    search.value = '';
    sections = sectionButtons = results = titleButtons = [];
    sectionId = null;
    sectionNav.replaceChildren();
    titleNav.replaceChildren();
    showRule(-1);
  }

  search.addEventListener('input', () => {
    sectionId = null;
    if (sections.length) renderTitles();
  });
  dialog.addEventListener('cancel', (event) => {
    event.preventDefault();
    close();
  });
  dialog.addEventListener('keydown', (event) => {
    const { key, target } = event;
    if (key === 'Escape') {
      event.preventDefault();
      event.stopPropagation();
      close();
      return;
    }
    if (selected < 0 || event.altKey || event.ctrlKey || event.metaKey || event.isComposing) return;

    if (target === search && key === 'Enter') {
      event.preventDefault();
      rule.focus();
      return;
    }
    if (target === search && key === 'ArrowDown') {
      event.preventDefault();
      titleButtons[selected].focus();
      return;
    }

    const inTitles = titleButtons.includes(target);
    const inRule = rule.contains(target);
    const backward = inTitles ? 'ArrowUp' : 'ArrowLeft';
    const forward = inTitles ? 'ArrowDown' : 'ArrowRight';
    if ((!inTitles && !inRule) || (key !== backward && key !== forward)) return;

    event.preventDefault();
    const index = selected + (key === backward ? -1 : 1);
    if (index >= 0 && index < results.length) showRule(index, inTitles ? titleButtons[index] : rule);
  });

  return { button, dialog };
}
