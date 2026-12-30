const harborRoles = ['lead', 'writer', 'designer', 'builder', 'reviewer', 'security',
  'checker', 'reader', 'comms', 'operator', 'crew'];
const standardRoles = ['lead', 'operator', 'designer', 'builder', 'reviewer', 'security', 'checker'];
const jobClasses = {
  lead: 'code', writer: 'writing', designer: 'design', builder: 'code', reviewer: 'review',
  security: 'security', checker: 'testing', reader: 'reading', operator: 'mechanical',
};

export function performanceFixture(at = new Date().toISOString()) {
  const teams = ['harbor', 'atlas', 'garden', 'works', 'books', 'forge', 'surveys'].map((name, index) => {
    const id = 'fixture/' + name;
    const roles = index === 0 ? harborRoles : index === 6 ? standardRoles.slice(0, 4) : standardRoles;
    return {
      id, name, state: 'running', is_hub: index === 0, founder: null,
      counts: { open: 3, in_progress: 4, done_today: 0 },
      agents: roles.map((role, i) => ({
        id: id + '/' + role, role, kind: i === 0 ? 'lead' : 'worker', state: 'running',
        model: ['opus', 'gpt', 'fable', 'sonnet'][i % 4],
        wrote_at: i % 2 === 0 ? at : new Date(Date.parse(at) - (i === 7 ? 720_000 : 120_000)).toISOString(),
        doing: role === 'builder' || role === 'checker' ? { kind: 'waiting' } : null,
        tasks: i % 2 ? [] : [{
          id: 't' + i, title: 'Fixture work', class: jobClasses[role] ?? 'general', status: 'in_progress', since: at,
        }],
      })),
    };
  });
  return { at, stale_seconds: 0, problems: [], recent_events: [], trouble: [], projects: [{ id: 'fixture', teams }] };
}

export function fullRosterFixture(at) {
  const snapshot = performanceFixture(at);
  const teams = snapshot.projects[0].teams;
  for (const [index, team] of teams.entries()) {
    const extra = index === 0 ? 8 : index === teams.length - 1 ? 2 : 4;
    const sample = team.agents.at(-1);
    for (let seat = 0; seat < extra; seat++) {
      team.agents.push({
        ...sample, id: team.id + '/extra-' + seat, role: 'crew', kind: 'worker', tasks: [],
      });
    }
  }
  const custom = teams[0].agents[harborRoles.length];
  custom.role = 'unfamiliar-role';
  custom.tasks = [{ id: 'fixture-code', title: 'Fixture work', class: 'code', status: 'in_progress', since: snapshot.at }];
  teams[0].agents.push({ ...custom, id: 'fixture/harbor/stopped', state: 'stopped' });
  return snapshot;
}
