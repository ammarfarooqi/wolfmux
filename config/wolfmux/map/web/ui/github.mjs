import { ageText, githubEventHeading, timeSince } from './model.mjs';

const FEATURE_ALERTS = {
  no_gh: 'GitHub CLI (gh) is unavailable on this Mac.',
  no_login: 'No GitHub account is signed in on this Mac. Sign in with gh auth login.',
  bad_settings: 'GitHub alerts are off because the settings are invalid. Check GitHub settings on this Mac.',
};
const FEATURE_STATES = {
  ok: 'GitHub checks are on',
  no_gh: 'GitHub CLI (gh) is unavailable',
  no_login: 'GitHub login is unavailable',
  bad_settings: FEATURE_ALERTS.bad_settings,
};
const REPOSITORY_STATES = {
  ok: 'Checked',
  not_known_yet: 'Repository status not known yet',
  no_account: 'No signed-in account can see this repository',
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
const RETAINED_STATES = new Set(['unreachable', 'limited', 'no_account', 'no_access', 'expired', 'not_checked', 'not_known_yet']);
const ALERT_EVENTS = new Set(['checks_failed', 'changes_requested', 'conflict']);
const nameIndexes = new WeakMap();

function names(snapshot) {
  if (!nameIndexes.has(snapshot)) {
    const projects = new Map();
    const teams = new Map();
    const agents = new Map();
    for (const project of snapshot.projects ?? []) {
      projects.set(project.id, project.name);
      for (const team of project.teams) {
        teams.set(team.id, team.name);
        for (const agent of team.agents) agents.set(agent.id, [team.name, agent.role].filter(Boolean).join(' · '));
      }
    }
    nameIndexes.set(snapshot, { projects, teams, agents });
  }
  return nameIndexes.get(snapshot);
}

function projectName(snapshot, id, repo) {
  // The Map's project key is the folder name followed by six hash digits.
  const stem = /^([A-Za-z0-9_-]+)-[0-9a-f]{6}$/.exec(id ?? '')?.[1];
  const name = names(snapshot).projects.get(id);
  if (typeof name === 'string' && name.trim() && name !== id && !/[/\\]/.test(name)) return name;
  return stem || repo?.split('/').at(-1) || 'Project name not known yet';
}

export function mapWorkActor(snapshot, { project, team, agent, repo }, pullRequest = false) {
  const indexed = names(snapshot);
  const linked = indexed.agents.get(agent);
  if (linked) return linked;
  if (pullRequest) return projectName(snapshot, project, repo) + ' · no agent linked';
  return indexed.teams.get(team) || '';
}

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
  if (!Number.isFinite(Date.parse(checkedAt))) return node('span', 'map-github-meta', 'Check time not known yet');
  const time = node('time', 'map-github-meta', displayedAge(checkedAt));
  time.dateTime = checkedAt;
  time.dataset.githubAge = '';
  time.title = new Date(checkedAt).toLocaleString();
  return time;
}

function displayedAge(checkedAt, now) {
  return githubAgeText(checkedAt, now) || 'Checked ' + ageText(timeSince(checkedAt, now));
}

export function updateGithubAges(root, now = Date.now()) {
  for (const time of root.querySelectorAll('[data-github-age]')) {
    const text = displayedAge(time.dateTime, now);
    if (time.textContent !== text) time.textContent = text;
  }
}

function appendPullRequestLink(parent, pr) {
  const repo = typeof pr.repo === 'string' && pr.repo.match(/^[A-Za-z0-9_-]+\/[A-Za-z0-9_.-]+/)?.[0];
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

function pullRequestIcon() {
  const namespace = 'http://www.w3.org/2000/svg';
  const svg = document.createElementNS(namespace, 'svg');
  svg.setAttribute('viewBox', '0 0 24 24');
  svg.setAttribute('class', 'map-github-pr-icon');
  svg.setAttribute('aria-hidden', 'true');
  const path = document.createElementNS(namespace, 'path');
  path.setAttribute('d', 'M6 7v10m12 0v-5a5 5 0 0 0-5-5h-2m3-3-3 3 3 3M6 7a2 2 0 1 0 0-4 2 2 0 0 0 0 4Zm0 14a2 2 0 1 0 0-4 2 2 0 0 0 0 4Zm12 0a2 2 0 1 0 0-4 2 2 0 0 0 0 4Z');
  svg.append(path);
  return svg;
}

function pullRequestRow(pr, title, alert = false) {
  const row = node('div', 'map-github-row');
  const titleLine = node('p', 'map-github-title');
  if (alert) titleLine.append(pullRequestIcon());
  titleLine.append(node('bdi', '', `#${pr.number}`), ' · ', node('bdi', '', title));
  row.append(titleLine);
  return row;
}

function expiredSignIn({ refused_login: login }) {
  const whose = typeof login === 'string' && login ? `The GitHub sign-in of ${login}` : 'A GitHub sign-in';
  return `${whose} has expired. Run gh auth login on this Mac.`;
}

function fallbackSignInWarning(repo) {
  const login = repo.refused_login;
  if (repo.state !== 'ok' || typeof login !== 'string' || !login) return null;
  return `The GitHub sign-in of ${login} has expired. Sign in again on this Mac.`;
}

function repositoryState(repo) {
  return repo.state === 'expired' ? expiredSignIn(repo) : REPOSITORY_STATES[repo.state];
}

function repositoryAlert(repo) {
  if (repo?.state === 'expired') return expiredSignIn(repo);
  if (typeof repo?.repo !== 'string' || !repo.repo) return null;
  if (repo.state === 'no_account') return `No GitHub account signed in on this Mac can see ${repo.repo}.`;
  if (repo.state === 'no_access') return `The GitHub account you chose cannot see ${repo.repo}.`;
  return null;
}

export function githubSetupAlerts(github) {
  if (Object.hasOwn(FEATURE_ALERTS, github?.state)) {
    return [{ kind: 'github_status', key: github.state, text: FEATURE_ALERTS[github.state] }];
  }
  if (!github?.on || github.state !== 'ok') return [];
  const notices = new Map();
  for (const repo of github.repos ?? []) {
    const warning = fallbackSignInWarning(repo);
    const text = warning ?? repositoryAlert(repo);
    if (!text) continue;
    // One sign-in reads many repositories, and one new sign-in helps them all.
    const key = warning || repo.state === 'expired' ? `sign-in ${repo.refused_login ?? ''}`.toLowerCase() : repo.repo.toLowerCase();
    if (!notices.has(key)) notices.set(key, { kind: 'github_status', key, text });
  }
  return [...notices.values()];
}

export function githubReadStatus(github, pr, { inAlerts = false } = {}) {
  const repo = github.repos?.find((entry) => entry.repo === pr.repo && entry.project === pr.project);
  let problem = '';
  const featureProblem = github.state !== 'ok';
  if (featureProblem || (repo && repo.state !== 'ok')) {
    const inSeparateRow = featureProblem ? Object.hasOwn(FEATURE_ALERTS, github.state) : repositoryAlert(repo);
    if (!inAlerts || !inSeparateRow) {
      const text = featureProblem ? FEATURE_STATES[github.state] : repositoryState(repo);
      problem = text ?? 'GitHub status not known yet';
    }
  }
  return { problem, checkedAt: pr.checked_at ?? repo?.checked_at };
}

function checkCount(count, state) {
  return `${count} ${count === 1 ? 'check' : 'checks'} ${state}`;
}

export function githubAlertReasons(reasons, failed) {
  return reasons.map((reason) => reason === 'checks' && failed > 0 ? checkCount(failed, 'failed') : ALERT_REASONS[reason])
    .filter(Boolean);
}

function pullRequestState(pr) {
  return pr.state === 'merged' ? 'Merged' : pr.draft ? 'Draft' : 'Open';
}

function pullRequestStatuses(pr) {
  const list = node('dl', 'map-github-statuses');
  const state = pr.checks?.state;
  const count = pr.checks?.[state];
  const checks = count > 0 ? checkCount(count, state) : CHECK_STATES[state] ?? 'Not reported';
  const otherChecks = ['running', 'passed'].filter((other) => other !== state && pr.checks?.[other] > 0)
    .map((other) => `${pr.checks[other]} ${other}`);
  const review = [];
  if (pr.review === 'changes') review.push('Changes requested');
  if (pr.review === 'approved') review.push('Approved');
  if (pr.review_requests > 0) review.push(`Review asked (${pr.review_requests})`);
  else if (pr.review === 'requested') review.push('Review asked');
  const merge = pr.state === 'merged' ? 'Merged' :
    pr.conflict === 'yes' ? 'Merge conflict' : pr.conflict === 'no' ? 'No merge conflict' : 'Not known yet';
  for (const [label, text, tone] of [
    ['Checks', [checks, ...otherChecks].join(' · '), state === 'passed' ? 'good' : state === 'failed' ? 'alert' : ''],
    ['Review', review.join(' · ') || (pr.review === 'none' ? 'No review decision' : 'Not reported'),
      pr.review === 'changes' ? 'alert' : pr.review === 'approved' ? 'good' : ''],
    ['Merge', merge, pr.conflict === 'yes' ? 'alert' : ''],
  ]) {
    const value = node('dd', '', text);
    if (tone) {
      value.dataset.tone = tone;
      const icon = node('span', 'map-github-status-icon', tone === 'alert' ? '!' : '✓');
      icon.setAttribute('aria-hidden', 'true');
      value.prepend(icon);
    }
    list.append(node('dt', '', label), value);
  }
  return list;
}

function agentPullRequestRows(rows, github) {
  const list = node('ul', 'map-github-list');
  for (const pr of rows) {
    const item = node('li');
    const row = pullRequestRow(pr, pr.title);
    const { problem, checkedAt } = githubReadStatus(github, pr);
    const meta = node('div', 'map-github-card-meta');
    meta.append(node('p', 'map-github-meta', `${pr.repo} · ${pullRequestState(pr)}`), ageLine(checkedAt));
    row.append(meta);
    if (problem) row.append(node('p', 'map-github-meta', problem));
    row.append(pullRequestStatuses(pr));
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
  section.append(node('h4', '', prs.length === 1 ? 'Pull request' : 'Pull requests'), agentPullRequestRows(prs, github));
  return section;
}

export function githubDirectory(snapshot, search = '') {
  const github = snapshot?.github;
  if (!github?.on && github?.state !== 'bad_settings') return null;
  const section = node('section', 'map-github-section map-github-directory');
  const featureProblem = github.state !== 'ok';
  const repositories = github.repos ?? [];
  section.append(node('h3', '', 'GitHub'));
  if (featureProblem || !repositories.length) {
    section.append(node('p', 'map-github-meta', FEATURE_STATES[github.state] ?? 'GitHub status not known yet'));
  }
  const agents = names(snapshot).agents;
  const prs = github.on ? snapshot.prs ?? [] : [];
  const checked = repositories.some(({ state }) => state === 'ok') &&
    repositories.every(({ state }) => state === 'ok' || state === 'no_github');
  if (!featureProblem && checked && !prs.some((pr) => pr.state !== 'merged' && agents.has(pr.agent))) {
    section.append(node('p', 'map-github-meta', 'No agent branch has an open pull request.'));
  }
  const projects = new Set([...repositories, ...prs].map(({ project }) => project));
  const query = search.trim().toLowerCase();
  for (const project of projects) {
    const localPRs = prs.filter((pr) => pr.project === project);
    const repos = repositories.filter((entry) => entry.project === project &&
      (!featureProblem || localPRs.some((pr) => pr.repo === entry.repo)));
    if (!repos.length && !localPRs.length) continue;
    const name = projectName(snapshot, project, repos[0]?.repo ?? localPRs[0]?.repo);
    const searchValues = [name, project, ...repos.map(({ repo }) => repo), ...localPRs.map(({ title }) => title)];
    if (!searchValues.some((value) => value?.toLowerCase().includes(query))) continue;
    const group = node('div', 'map-github-project');
    group.append(node('h4', '', name));
    const statuses = node('ul', 'map-github-list');
    const retained = new Set();
    for (const repo of repos) {
      const status = node('li', 'map-github-row');
      if (repo.repo) status.append(node('bdi', 'map-github-title', repo.repo));
      if (!featureProblem) {
        const note = node('p', 'map-github-meta map-github-inline-age',
          repositoryState(repo) ?? 'Repository status not known yet');
        if (repo.checked_at) note.append(' · ', ageLine(repo.checked_at));
        status.append(note);
        const warning = fallbackSignInWarning(repo);
        if (warning) status.append(node('p', 'map-github-meta', warning));
      }
      if (repo.capped) status.append(node('p', 'map-github-meta', '50 most recently updated open pull requests checked'));
      if (featureProblem || RETAINED_STATES.has(repo.state)) {
        for (const pr of localPRs.filter((entry) => entry.repo === repo.repo)) {
          status.append(directoryPullRequest(pr, github, true, !agents.has(pr.agent), featureProblem ? undefined : repo.checked_at));
          retained.add(pr);
        }
      }
      statuses.append(status);
    }
    if (repos.length) group.append(statuses);
    if (featureProblem) {
      for (const pr of localPRs.filter((pr) => !retained.has(pr))) {
        group.append(directoryPullRequest(pr, github, true, !agents.has(pr.agent)));
        retained.add(pr);
      }
    }
    const unlinked = localPRs.filter((pr) => !agents.has(pr.agent) && !retained.has(pr));
    if (unlinked.length) {
      const list = node('ul', 'map-github-list');
      for (const pr of unlinked) {
        const item = node('li');
        item.append(directoryPullRequest(pr, github));
        list.append(item);
      }
      group.append(node('h5', '', 'Pull requests · no agent linked'), list);
    }
    section.append(group);
  }
  return section;
}

function directoryPullRequest(pr, github, retained = false, unlinked = false, displayedAt) {
  const row = pullRequestRow(pr, pr.title);
  const facts = pullRequestFacts(pr);
  if (retained) facts.unshift('Last known');
  if (unlinked) facts.push('no agent linked');
  row.append(node('p', 'map-github-meta', facts.join(' · ')));
  const { checkedAt } = githubReadStatus(github, pr);
  if (!displayedAt || checkedAt !== displayedAt) row.append(ageLine(checkedAt));
  appendPullRequestLink(row, pr);
  return row;
}

export function githubAlertRow(item, snapshot) {
  if (item.kind === 'github_status') return node('p', 'map-github-row', item.text);
  const { github, prs = [] } = snapshot;
  const row = pullRequestRow(item, item.text, true);
  const pr = prs.find((pr) => pr.repo === item.repo && pr.project === item.project && pr.number === item.number);
  const { problem, checkedAt } = githubReadStatus(github, pr ?? item, { inAlerts: true });
  const status = node('p', 'map-github-meta map-github-inline-age',
    [pullRequestState(pr ?? item), problem].filter(Boolean).join(' · ') + ' · ');
  status.append(ageLine(checkedAt));
  row.append(node('p', 'map-github-reasons', githubAlertReasons(item.reasons, pr?.checks?.failed).join(' · ')),
    node('p', 'map-github-meta', mapWorkActor(snapshot, item, true)), status);
  appendPullRequestLink(row, item);
  return row;
}

export function githubEventLines(event, snapshot) {
  const actor = mapWorkActor(snapshot, { ...event, agent: event.from }, true);
  return {
    heading: githubEventHeading(event),
    detail: [actor, event.subject || event.title || 'Pull request title not known yet', event.seen && 'seen'].filter(Boolean).join(' · '),
    tone: ALERT_EVENTS.has(event.what) ? 'alert' : event.what === 'checks_passed' ? 'good' : '',
  };
}

export function githubEventCopy(event, snapshot) {
  const { heading, detail, tone } = githubEventLines(event, snapshot);
  const copy = node('span', 'map-github-event-copy');
  const title = node('strong', 'map-github-event-heading', heading);
  if (tone) title.dataset.tone = tone;
  copy.append(title, node('span', 'map-github-event-detail', detail));
  return copy;
}

export function githubEventDetails(event, snapshot) {
  const details = node('section', 'map-github-section');
  details.append(githubEventCopy(event, snapshot));
  const at = Date.parse(event.at);
  if (Number.isFinite(at)) {
    const time = node('time', 'map-github-meta', new Date(at).toLocaleString());
    time.dateTime = event.at;
    details.append(time);
  }
  appendPullRequestLink(details, event);
  return details;
}

export function filterGithubEventBatch(events, enabled, activeId, responseId) {
  if (enabled && (activeId === undefined || responseId === undefined || activeId === responseId)) return events;
  return events.filter(({ kind }) => kind !== 'github_pr');
}
