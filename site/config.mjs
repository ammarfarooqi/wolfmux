// What the site is, where it is served, and which repository files become pages.

export const SITE = Object.freeze({
  name: 'Wolfmux',
  origin: process.env.SITE_ORIGIN ?? 'https://ammarfarooqi.github.io',
  base: process.env.SITE_BASE ?? '/wolfmux',
  repoUrl: 'https://github.com/ammarfarooqi/wolfmux',
  branch: 'main',
  author: 'Ammar Farooqi',
  license: 'Apache-2.0',
  homeTitle: 'Wolfmux: the operating system for AI engineering teams',
  description:
    'Wolfmux: the operating system for AI engineering teams. A lead plans, delegates and reviews every delivery; workers build in isolated git worktrees. Any mix of models, on the plans you already pay for.',
  socialImage: '/assets/img/og.png',
  socialImageAlt: 'The Wolfmux wolf beside a terminal with one lead pane and three worker panes',
});

/** Repository files rendered under /docs/. Title and description are written for search results. */
export const REFERENCE_DOCS = Object.freeze([
  {
    source: 'docs/USAGE.md',
    url: '/docs/usage/',
    title: 'Usage guide: a full session and every command',
    description:
      'Walk through a complete Wolfmux session, then look up every teamctl command, policy key, model key and setting in one reference.',
  },
  {
    source: 'docs/SETUP.md',
    url: '/docs/setup/',
    title: 'Setup: install, keys, update, uninstall',
    description:
      'Install Wolfmux on a Mac in about ten minutes: prerequisites, the installer, Keychain keys, verification with teamctl doctor, updating and uninstalling.',
  },
  {
    source: 'config/wolfmux/README.md',
    url: '/docs/manual/',
    title: 'User manual',
    description:
      'The manual installed with Wolfmux: the usual cast of lead and workers, choosing models, policies, notifications and day-to-day operation.',
  },
  {
    source: 'config/wolfmux/TEAM_PROTOCOL.md',
    url: '/docs/team-protocol/',
    title: 'Team protocol: the rules every agent receives',
    description:
      'The protocol Wolfmux gives each agent at launch: what a lead does, what a worker does, how tasks are claimed, reported, reviewed and integrated.',
  },
  {
    source: 'docs/ARCHITECTURE.md',
    url: '/docs/architecture/',
    title: 'Architecture: components, flows and file layout',
    description:
      'How Wolfmux is built: teamctl as the control plane, the store as the data plane, launchers, hooks, data flows, the context number and where state lives.',
  },
  {
    source: 'docs/SECURITY.md',
    url: '/docs/security/',
    title: 'Billing isolation and security model',
    description:
      'What keeps every model call on the plan you chose: launcher rules, Keychain keys, the metered gate, what teamctl doctor checks and what cannot be proven.',
  },
  {
    source: 'docs/TROUBLESHOOTING.md',
    url: '/docs/troubleshooting/',
    title: 'Troubleshooting reference: symptoms and fixes',
    description:
      'Every known Wolfmux symptom with its cause and fix: stuck agents, 401 errors, missing notifications, a full disk, tab completion and the dashboard.',
  },
  {
    source: 'docs/diagrams/README.md',
    url: '/docs/diagrams/',
    title: 'Diagrams: architecture, teams, billing and flows',
    description:
      'Every Wolfmux diagram on one page: the architecture, several teams in one project, billing isolation, how work travels, approvals and notifications.',
  },
  {
    source: 'docs/GOALS.md',
    url: '/docs/goals/',
    title: 'Goals, constraints and non-goals',
    description:
      'What Wolfmux is for, the hard constraints it is built under (subscriptions only, local, visible agents) and what it deliberately does not try to do.',
  },
  {
    source: 'docs/ROADMAP.md',
    url: '/docs/roadmap/',
    title: 'Known limits and roadmap',
    description:
      'The known limits of Wolfmux today, stated plainly: notifications for Codex agents, single-writer Beads and more, and what a second version could change.',
  },
  {
    source: 'docs/VERIFICATION.md',
    url: '/docs/verification/',
    title: 'Verification: what was tested and how',
    description:
      'How Wolfmux is tested without a single model call: the test suites, what each one proves, the check counts and how to review a branch.',
  },
  {
    source: 'docs/adr/README.md',
    url: '/docs/adr/',
    title: 'Architecture decision records',
    description:
      'The index of Wolfmux architecture decisions: each record gives the context, the decision, the alternatives that were turned down and the consequences.',
  },
]);

export const ADR_DIR = 'docs/adr';
export const ADR_SKIP = Object.freeze(['README.md', 'template.md']);

/** Directories whose images are copied into the site, keyed by repository path. */
export const ASSET_DIRS = Object.freeze({ 'docs/diagrams': '/assets/diagrams' });
