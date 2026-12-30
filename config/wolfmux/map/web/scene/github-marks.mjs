import { attention } from './activity.js';
import { githubAgeText, githubReadStatus } from '../ui/github.mjs';

const urgentKinds = new Set(['approval', 'blocked', 'lead_down']);

function alertReason(reason, failed) {
  if (reason === 'checks') {
    if (failed === 1) return '1 check failed';
    return failed > 1 ? `${failed} checks failed` : 'Checks failed';
  }
  if (reason === 'changes') return 'Changes requested';
  if (reason === 'conflict') return 'Merge conflict';
  return '';
}

export function sceneGithubMarks(snapshot, now = Date.now()) {
  const github = snapshot?.github;
  if (!github?.on) return [];

  const trouble = snapshot.trouble ?? [];
  const urgentAgents = new Set(trouble.filter(({ kind }) => urgentKinds.has(kind)).map(({ agent }) => agent));
  const stoppedLeads = new Set(trouble.filter(({ kind }) => kind === 'lead_down').map(({ team }) => team));
  const agents = new Map();
  for (const project of snapshot.projects) {
    for (const team of project.teams) {
      for (const agent of team.agents) {
        const status = attention(agent);
        if (urgentAgents.has(agent.id) || urgentKinds.has(status) ||
            (agent.kind === 'lead' && stoppedLeads.has(team.id))) continue;
        agents.set(agent.id, agent.role);
      }
    }
  }

  const prs = snapshot.prs ?? [];
  const prKey = ({ project, repo, number }) => JSON.stringify([project, repo, number]);
  const byPullRequest = new Map(prs.map((pr) => [prKey(pr), pr]));
  const marks = new Map();
  for (const alert of trouble) {
    const { agent: id, number } = alert;
    if (alert.kind !== 'github_pr' || !agents.has(id) || marks.has(id)) continue;
    const pr = byPullRequest.get(prKey(alert));
    const reasons = alert.reasons.map((reason) => alertReason(reason, pr?.checks?.failed)).filter(Boolean);
    if (!reasons.length) continue;
    const { problem, checkedAt } = githubReadStatus(github, pr ?? alert);
    const age = githubAgeText(checkedAt, now);
    marks.set(id, { id, role: agents.get(id), kind: 'alert', number, reasons,
      problem: problem || (!Number.isFinite(Date.parse(checkedAt)) ? 'Last check not known yet' : ''), age });
  }

  const openChecks = new Map();
  for (const pr of prs) {
    const id = pr.agent;
    if (!agents.has(id) || marks.has(id) || pr.state !== 'open' || openChecks.get(id) === false) continue;
    const { problem, checkedAt } = githubReadStatus(github, pr);
    openChecks.set(id, pr.checks?.state === 'passed' && !problem && Number.isFinite(Date.parse(checkedAt)) && !githubAgeText(checkedAt, now));
  }
  for (const [id, passed] of openChecks) if (passed) marks.set(id, { id, role: agents.get(id), kind: 'passed' });
  return [...marks.values()];
}

const svgNamespace = 'http://www.w3.org/2000/svg';

function icon(passed) {
  const svg = document.createElementNS(svgNamespace, 'svg');
  svg.setAttribute('viewBox', '0 0 24 24');
  svg.setAttribute('aria-hidden', 'true');
  const path = document.createElementNS(svgNamespace, 'path');
  path.setAttribute('d', passed ? 'm4 12 5 5L20 6' :
    'M6 7v10m12 0v-5a5 5 0 0 0-5-5h-2m3-3-3 3 3 3M6 7a2 2 0 1 0 0-4 2 2 0 0 0 0 4Zm0 14a2 2 0 1 0 0-4 2 2 0 0 0 0 4Zm12 0a2 2 0 1 0 0-4 2 2 0 0 0 0 4Z');
  svg.append(path);
  return svg;
}

function markNode({ role, kind, number, reasons = [], problem, age }) {
  const passed = kind === 'passed';
  const node = document.createElement('div');
  node.className = 'wm-map-github-mark';
  node.dataset.kind = kind;
  if (problem || age) node.dataset.stale = '';
  const heading = document.createElement('strong');
  const name = document.createElement('bdi');
  name.textContent = role;
  heading.append(icon(passed), name);
  node.append(heading);
  const details = [];
  if (passed) details.push('Checks passed');
  else {
    const reference = document.createElement('small');
    reference.textContent = '#' + number;
    heading.append(reference);
    details.push(reference.textContent);
    for (const text of [...reasons, problem, age].filter(Boolean)) {
      const line = document.createElement('span');
      line.textContent = text;
      node.append(line);
      details.push(text);
    }
  }
  node.title = [role, ...details].join(' · ');
  node.setAttribute('role', 'img');
  node.setAttribute('aria-label', node.title);
  return node;
}

export function createGithubMarkNodes(append) {
  const nodes = new Map();
  let previous;
  function remove(mark) {
    mark?.node.remove();
    mark?.line?.remove();
  }
  return function position(marks, locate) {
    if (previous !== marks) {
      previous = marks;
      const retained = new Set();
      for (const mark of marks) {
        retained.add(mark.id);
        const key = JSON.stringify(mark);
        const previous = nodes.get(mark.id);
        if (previous?.key === key) continue;
        remove(previous);
        const node = markNode(mark);
        append(node);
        const item = previous ?? {};
        Object.assign(item, { node, key, kind: mark.kind, arrow: undefined, line: undefined, linePosition: undefined });
        nodes.set(mark.id, item);
      }
      for (const [id, mark] of nodes) {
        if (retained.has(id)) continue;
        remove(mark);
        nodes.delete(id);
      }
    }
    return [...nodes].map(([id, mark]) => Object.assign(mark, locate(id) ?? { anchor: null, island: null }));
  };
}
