// Generated data and a mock map surface. Run from web/ with python3 -m http.server --bind 127.0.0.1 8040.
import { createPanel } from '../index.js';

const params = new URLSearchParams(location.search);
const dark = params.get('theme') === 'dark';
const pending = params.has('pending');
const provisional = params.has('provisional');
document.documentElement.dataset.theme = dark ? 'dark' : 'light';

const now = Date.now();
const ago = (seconds) => new Date(now - seconds * 1000).toISOString();
const projects = [
  { id: 'forest', teams: [
    ['Chart House', 'running', ['lead', 'scout', 'maker', 'cartographer', 'keeper']],
    ['Wharf', 'orphaned', ['lead', 'scribe', 'fitter']],
  ] },
  { id: 'lumen', teams: [
    ['Harbour', 'running', ['lead', 'steward']],
    ['Chart House', 'running', ['lead', 'telescope', 'signals']],
    ['Dry Dock', 'stopped', ['lead', 'rigger']],
  ] },
].map((project) => ({
  ...project,
  teams: project.teams.map(([name, state, roles], teamIndex) => {
    const slug = name.toLowerCase().replaceAll(' ', '-');
    const teamId = project.id + '/' + slug;
    return {
      id: teamId, name, state, founder: null, is_hub: name === 'Harbour',
      counts: {
        open: 2, in_progress: 1, blocked: state === 'orphaned' ? 1 : 0,
        review: 2, done_today: params.has('missing') ? null : 3,
      },
      focus: roles.includes('maker') ? { id: 't101', title: 'Mark a path across the bay', agent: teamId + '/maker' } : null,
      agents: roles.map((role, index) => {
        const running = state === 'running' || (state === 'orphaned' && index > 0);
        return {
          id: teamId + '/' + role, role, kind: index ? 'worker' : 'lead',
          state: running ? 'running' : 'stopped', model: index % 2 ? 'Claude Sonnet' : 'GPT-6.2 Sol',
          branch: running ? 'ai/' + slug + '/' + role + '-20261229' : 'main',
          context_percent: running ? 54 + 6 * index : null,
          cpu_percent: running ? 1.3 * index : null, rss_kb: running ? 237568 + 82944 * index : null,
          wrote_at: running ? ago((teamIndex + index + 2) * 45) : null,
          approval: role === 'keeper' ? { since: ago(85) } : null,
          tasks: role === 'maker' ? [
            { id: 't101', title: 'Mark a path across the bay', class: 'design', status: 'in_progress', priority: 1, since: ago(900) },
            { id: 't102', title: 'Review the quay signs', class: 'review', status: 'review', priority: 2, since: ago(900) },
          ] : [],
        };
      }),
    };
  }),
}));

const mapTeam = projects[0].teams[0];
const release = projects[0].teams[1];
const cto = projects[1].teams[0];
const [lead, feed, panel, scene, server] = mapTeam.agents;
const snapshot = {
  at: ago(12),
  stale_seconds: 12,
  projects,
  problems: params.has('issue') ? [{ project: 'lumen', what: 'Store busy' }] : [],
  trouble: [
    { kind: 'lead_down', team: release.id, agent: null, text: 'Wharf has running workers', since: ago(430), count: null },
    { kind: 'blocked', team: mapTeam.id, agent: feed.id, text: 'Scout is waiting on measurements', since: ago(120), count: null },
    { kind: 'approval', team: mapTeam.id, agent: server.id, text: 'Keeper requested permission', since: ago(85), count: null },
    { kind: 'human_mail', team: cto.id, agent: null, text: 'Messages for the operator', since: ago(50), count: 3 },
  ],
};

const recordedProjects = projects.map((project) => ({
  ...project,
  teams: project.teams.map((team) => ({
    ...team,
    state: null,
    counts: { open: null, in_progress: null, blocked: null, review: null, done_today: null },
    focus: null,
    agents: team.agents.map((agent) => ({
      ...agent, state: null, context_percent: null, cpu_percent: null, rss_kb: null, wrote_at: null,
    })),
  })),
}));

const entries = [
  ['message', lead.id, scene.id, 'The western quay is ready'],
  ['task_status', panel.id, lead.id, 'Review the quay signs', 'review'],
  ['task_assigned', lead.id, server.id, 'Mark mooring posts', 'open'],
  ['message', 'human', lead.id, 'Harbour opening'],
  ['task_status', feed.id, lead.id, 'Measure the bridge span', 'blocked'],
  ['message', scene.id, panel.id, 'Survey examples'],
  ['message', server.id, panel.id, '<img src=x onerror=alert(1)>'],
];
const events = entries.map(([kind, from, to, subject, state], index) => ({
  key: 'event-' + (entries.length - index), at: ago(20 + index * 50), kind, from, to, subject,
  status: state ?? null,
})).reverse();
if (params.has('invalidstatus')) events.push({
  key: 'synthetic-status', at: ago(1), kind: 'task_status', from: lead.id, to: panel.id,
  subject: 'Synthetic non-string status', status: { payload: 'invalid' },
});

const canvas = document.querySelector('canvas');
const art = canvas.getContext('2d');
const colors = dark ? {
  grid: '#2a3840', room: '#263640', border: '#47626c', desk: '#3d555e', cursor: '#93d5b6',
} : {
  grid: '#cbd4cb', room: '#e2e8de', border: '#a8b9ab', desk: '#c8d6c6', cursor: '#4f8567',
};
let highlighted = null;

function polygon(points, fill, stroke) {
  art.beginPath();
  art.moveTo(...points[0]);
  for (const point of points.slice(1)) art.lineTo(...point);
  art.closePath();
  art.fillStyle = fill;
  art.fill();
  art.strokeStyle = stroke;
  art.stroke();
}

function draw() {
  const { clientWidth: width, clientHeight: height } = canvas;
  canvas.width = width * devicePixelRatio;
  canvas.height = height * devicePixelRatio;
  art.scale(devicePixelRatio, devicePixelRatio);
  const step = width < 760 ? 20 : 33;
  const center = [width / 2, height * 0.54];
  const tile = (x, y) => [center[0] + (x - y) * step, center[1] + (x + y) * step * 0.5];
  const diamond = (x, y, w, h, fill, border) =>
    polygon([tile(x, y), tile(x + w, y), tile(x + w, y + h), tile(x, y + h)], fill, border);

  art.lineWidth = 1;
  art.strokeStyle = colors.grid;
  for (let i = -48; i < 48; i++) {
    art.beginPath();
    art.moveTo(...tile(i, -48));
    art.lineTo(...tile(i, 48));
    art.moveTo(...tile(-48, i));
    art.lineTo(...tile(48, i));
    art.stroke();
  }

  for (const [x, y, team] of [
    [-6, -4, mapTeam], [-1, -4, release], [4, -4, cto],
    [-4, 1, projects[1].teams[1]], [1, 1, projects[1].teams[2]],
  ]) {
    diamond(x, y, 4, 4, colors.room, highlighted === team.id ? colors.cursor : colors.border);
    team.agents.forEach((agent, i) => {
      const active = highlighted === agent.id;
      const deskX = x + 0.45 + (i % 3) * 1.05;
      const deskY = y + 0.55 + Math.floor(i / 3) * 1.7;
      diamond(deskX, deskY, 0.8, 0.85, active ? colors.cursor : colors.desk, colors.border);
    });
  }
}

const overlay = createPanel(document.querySelector('#panel'), {
  onSelect(id) {
    highlighted = id;
    draw();
  },
  onFocusTeam(id) {
    highlighted = id;
    draw();
  },
  onFlyTo({ agent, team, human }) {
    highlighted = agent || team || (human ? cto.id : null);
    draw();
  },
});

window.addEventListener('resize', draw);
if (provisional) {
  overlay.setSnapshot({
    at: null, stale_seconds: null, projects: recordedProjects, trouble: [],
    problems: [{ project: null, what: 'Live state is still being read.' }],
  });
  window.addEventListener('map-preview-sample', ({ detail }) => {
    overlay.setSnapshot(detail === 'partial' ? {
      ...snapshot, projects: [projects[0], recordedProjects[1]], trouble: [],
    } : snapshot);
  });
} else overlay.setSnapshot(pending ? {
  at: null, stale_seconds: null, projects: [], trouble: [],
  problems: [{ project: null, what: 'Dashboard sampling' }],
} : params.has('mailonly') ? { ...snapshot, trouble: snapshot.trouble.filter(({ kind }) => kind === 'human_mail') } : snapshot);
if (!pending && !provisional) overlay.addEvents(events);
if (params.has('overflow')) overlay.setOverflow(7);
overlay.setConnection(params.has('lost') ? 'lost' : 'live', new Date(now).toISOString());
if (!pending && params.has('agent')) {
  highlighted = panel.id;
  overlay.select(panel.id);
}
draw();

// Keep relative ages and the connection label updating in the preview.
setInterval(() => overlay.setConnection(params.has('lost') ? 'lost' : 'live'), 1000);
