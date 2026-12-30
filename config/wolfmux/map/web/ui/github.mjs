import { ageText, describeEvent, timeSince } from './model.mjs';

const FEATURE_STATES = {
  ok: 'GitHub checks are on',
  no_gh: 'GitHub CLI (gh) is unavailable',
  no_login: 'GitHub login is unavailable',
};
const REPOSITORY_STATES = {
  ok: 'Checked',
  not_known_yet: 'Repository status not known yet',
  no_access: 'No access to this repository',
  unreachable: 'Could not reach GitHub',
  limited: 'GitHub rate limit reached',
  not_checked: 'Not checked',
  no_github: 'No GitHub remote',
};
const CHECK_STATES = {
  failed: 'Checks failed', running: 'Checks running', waiting: 'Checks waiting',
  cancelled: 'Checks cancelled', passed: 'Checks passed', none: 'No checks',
};
const ALERT_REASONS = { checks: 'Checks failed', changes: 'Changes requested', conflict: 'Merge conflict' };

export function pullRequestFacts(pr) {
  if (pr.state === 'merged') return ['Merged'];
  const facts = [pr.draft ? 'Draft' : 'Open'];
  if (pr.checks) {
    const counts = ['failed', 'running', 'passed'].filter((key) => pr.checks[key] > 0)
      .map((key) => `${pr.checks[key]} ${key}`);
    const checks = CHECK_STATES[pr.checks.state] ?? 'Check status not known yet';
    facts.push(counts.length ? `${checks} (${counts.join(', ')})` : checks);
  }
  if (pr.review_requests > 0) {
    facts.push(`Review asked (${pr.review_requests})`);
  } else if (pr.review === 'requested') facts.push('Review asked');
  if (pr.review === 'approved') facts.push('Approved');
  if (pr.review === 'changes') facts.push('Changes requested');
  if (pr.conflict === 'yes') facts.push('Merge conflict');
  if (pr.conflict === 'unknown') facts.push('Merge conflict not known yet');
  return facts;
}

export function githubAgeText(checkedAt, now) {
  const age = timeSince(checkedAt, now);
  return age > 180 ? 'Last checked ' + ageText(age) : '';
}

function node(tag, className, text) {
  const element = document.createElement(tag);
  if (className) element.className = className;
  if (text != null) element.textContent = text;
  return element;
}

function ageLine(checkedAt) {
  const text = githubAgeText(checkedAt);
  const time = node('time', 'map-github-meta', text);
  time.dateTime = checkedAt;
  time.dataset.githubAge = '';
  time.hidden = !text;
  return time;
}

export function updateGithubAges(root, now = Date.now()) {
  for (const time of root.querySelectorAll('[data-github-age]')) {
    const text = githubAgeText(time.dateTime, now);
    if (time.textContent !== text) time.textContent = text;
    time.hidden = !text;
  }
}

function appendPullRequestLink(parent, pr) {
  const repo = typeof pr.repo === 'string' && pr.repo.match(/^[A-Za-z0-9-]+\/[A-Za-z0-9_.-]+/)?.[0];
  if (!repo || repo !== pr.repo || /\/\.{1,2}$/.test(repo) || !Number.isSafeInteger(pr.number) || pr.number < 1 ||
      pr.url !== `https://github.com/${repo}/pull/${pr.number}`) return;
  const link = node('a', 'map-github-link', 'Open pull request');
  link.href = pr.url;
  link.target = '_blank';
  link.rel = 'noopener';
  link.setAttribute('aria-label', `Open pull request ${pr.repo} #${pr.number}`);
  link.dataset.githubLink = JSON.stringify([pr.project, pr.repo, pr.number]);
  parent.append(link);
}

function pullRequestRow(pr, title) {
  const row = node('div', 'map-github-row');
  const reference = `${pr.repo} #${pr.number}`;
  const titleLine = node('p', 'map-github-title');
  titleLine.append(node('bdi', '', reference), ' · ', node('bdi', '', title));
  row.append(titleLine);
  return row;
}

export function githubReadStatus(github, pr) {
  const repo = github.repos.find((entry) => entry.repo === pr.repo && entry.project === pr.project);
  let problem = '';
  if (github.state !== 'ok' || (repo && repo.state !== 'ok')) {
    const state = github.state !== 'ok' ? FEATURE_STATES[github.state] : REPOSITORY_STATES[repo.state];
    problem = state ?? 'GitHub status not known yet';
  }
  return { problem, checkedAt: pr.checked_at ?? repo?.checked_at };
}

function appendReadStatus(row, github, pr, checkedAt) {
  const status = githubReadStatus(github, pr);
  if (status.problem) row.append(node('p', 'map-github-meta', status.problem));
  const lastChecked = checkedAt ?? status.checkedAt;
  if (lastChecked) row.append(ageLine(lastChecked));
}

function pullRequests(rows, github) {
  const list = node('ul', 'map-github-list');
  for (const pr of rows) {
    const item = node('li');
    const row = pullRequestRow(pr, pr.title);
    appendReadStatus(row, github, pr);
    row.append(node('p', 'map-github-meta', pullRequestFacts(pr).join(' · ')));
    appendPullRequestLink(row, pr);
    item.append(row);
    list.append(item);
  }
  return list;
}

export function agentPullRequests(snapshot, agentId) {
  return snapshot?.github?.on ? (snapshot.prs ?? []).filter(({ agent }) => agent === agentId) : [];
}

export function githubAgentCard(github, prs) {
  const section = node('section', 'map-github-section');
  section.append(node('h4', '', 'Pull requests'), pullRequests(prs, github));
  return section;
}

export function githubDirectory(snapshot, search = '') {
  const github = snapshot?.github;
  if (!github?.on) return null;
  const section = node('section', 'map-github-section map-github-directory');
  section.append(node('h3', '', 'GitHub'),
    node('p', 'map-github-meta', FEATURE_STATES[github.state] ?? 'GitHub status not known yet'));
  if (github.checked_at) section.append(ageLine(github.checked_at));

  const agents = new Set(snapshot.projects.flatMap(({ teams }) => teams.flatMap(({ agents }) => agents.map(({ id }) => id))));
  const unlinked = (snapshot.prs ?? []).filter(({ agent }) => !agents.has(agent));
  const projects = new Set([...github.repos, ...unlinked].map(({ project }) => project));
  const query = search.trim().toLowerCase();
  for (const project of projects) {
    const name = snapshot.projects.find(({ id }) => id === project)?.name || project;
    const repos = github.repos.filter((entry) => entry.project === project);
    const prs = unlinked.filter((pr) => pr.project === project);
    const searchValues = [name, project, ...repos.map(({ repo }) => repo), ...prs.map(({ title }) => title)];
    if (!searchValues.some((value) => value?.toLowerCase().includes(query))) continue;
    const group = node('div', 'map-github-project');
    group.append(node('h4', '', name));
    const statuses = node('ul', 'map-github-list');
    for (const repo of repos) {
      const status = node('li', 'map-github-row');
      if (repo.repo) status.append(node('bdi', 'map-github-title', repo.repo));
      status.append(node('p', 'map-github-meta', REPOSITORY_STATES[repo.state] ?? 'Repository status not known yet'));
      if (repo.capped) status.append(node('p', 'map-github-meta', '50 most recently updated open pull requests checked'));
      if (repo.checked_at) status.append(ageLine(repo.checked_at));
      statuses.append(status);
    }
    if (repos.length) group.append(statuses);
    if (prs.length) {
      group.append(node('h5', '', 'Pull requests · no agent linked'), pullRequests(prs, github));
    }
    section.append(group);
  }
  return section;
}

export function githubAlertRow(item, { github, prs = [] }) {
  const row = pullRequestRow(item, item.text);
  const pr = prs.find((pr) => pr.repo === item.repo && pr.project === item.project && pr.number === item.number);
  appendReadStatus(row, github, item, pr?.checked_at);
  const reasons = item.reasons.map((reason) => ALERT_REASONS[reason]).filter(Boolean);
  if (item.draft) reasons.unshift('Draft');
  row.append(node('p', 'map-github-meta', reasons.join(' · ')),
    node('p', 'map-github-meta', [item.project, item.agent || item.team || 'no agent linked'].filter(Boolean).join(' · ')));
  appendPullRequestLink(row, item);
  return row;
}

export function githubEventDetails(event, label) {
  const details = node('section', 'map-github-section');
  details.append(node('p', 'map-github-title', describeEvent(event, label)));
  const actor = event.from ? label(event.from) : 'no agent linked';
  details.append(node('p', 'map-github-meta', [event.project, actor].filter(Boolean).join(' · ')));
  const at = Date.parse(event.at);
  if (Number.isFinite(at)) {
    const time = node('time', 'map-github-meta', new Date(at).toLocaleString());
    time.dateTime = event.at;
    details.append(time);
  }
  appendPullRequestLink(details, event);
  return details;
}
