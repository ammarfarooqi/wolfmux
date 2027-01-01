import { currentTask } from '../scene/activity.js';
import { agentWorkSignal } from '../ui/motion.mjs';

const TEAM_STATES = { running: 'Running', stopped: 'Stopped', orphaned: 'No running lead' };

const ORDER = { working: 1, asleep: 3 };
const rank = (row) => (row.person ? 0 : ORDER[row.signal] ?? 2);
const projectName = ({ id, name }) => (name && name !== id ? name : String(id).replace(/-[0-9a-f]{6}$/, ''));

function agentRow(agent, { at, trouble = [] }, tasksRead) {
  const task = currentTask(agent);
  const { signal, label } = agentWorkSignal(agent, at);
  const context = Number.isFinite(agent.context_percent)
    ? Math.min(100, Math.max(0, Math.round(agent.context_percent))) : null;
  const asks = trouble.some((item) => item.agent === agent.id && item.kind === 'human_ask');
  const person = Boolean(agent.approval) || asks;
  return {
    person, brief: !person && signal === 'asleep',
    id: agent.id, role: agent.role, lead: agent.kind === 'lead', signal, label, context,
    task: task ? task.title || 'Task title not known' : tasksRead ? 'No open task' : 'Task not known',
    waits: agent.approval ? 'Approval pending' : asks ? 'Waits for your answer'
      : task?.status === 'blocked' ? 'Blocked' : '',
  };
}

export function minimalModel(snapshot) {
  const teams = [];
  for (const project of snapshot.projects ?? []) {
    for (const team of project.teams ?? []) {
      const counts = team.counts ?? {};
      const running = team.agents.filter((agent) => agent.state !== 'stopped');
      teams.push({
        id: team.id, name: team.name, project: projectName(project),
        stoppedTeam: team.state === 'stopped',
        state: TEAM_STATES[team.state] ?? 'Live state not known',
        notes: [
          counts.blocked > 0 && `${counts.blocked} blocked`,
          counts.review > 0 && `${counts.review} in review`,
          counts.in_progress > 0 && `${counts.in_progress} in progress`,
        ].filter(Boolean),
        agents: running.map((agent) => agentRow(agent, snapshot, Number.isFinite(counts.in_progress)))
          .sort((a, b) => rank(a) - rank(b)),
        stopped: team.agents.length - running.length,
      });
    }
  }
  return teams.sort((a, b) => a.stoppedTeam - b.stoppedTeam);
}
