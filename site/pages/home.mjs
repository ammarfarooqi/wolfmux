// The home page. Every command and claim here comes from README.md.
import { escapeHtml } from '../lib/markdown.mjs';
import { POSITIONING } from '../positioning.mjs';

const CAPABILITIES = [
  {
    title: 'Any model in any seat',
    text: 'Fable, Opus, Sonnet, Haiku, GPT-6.2 Astra and Sol, GLM-5.3 and GLM-5.3 Flash, plus Kimi, MiniMax, Qwen, DeepSeek, BytePlus, Moonshot and OpenRouter. Any of them can lead or work, mixed freely in one team.',
    href: '/wiki/models-and-providers/',
    link: 'Models and providers',
  },
  {
    title: 'One worktree per teammate',
    text: 'Each teammate gets its own branch and checkout, outside your project. A guard refuses a teammate’s tool calls that change your checkout, read another teammate’s worktree, switch branches, push to main or drive tmux. Wolfmux wires this guard for Claude Code teammates only today.',
    href: '/wiki/teams-and-worktrees/',
    link: 'Teams, workspaces and worktrees',
  },
  {
    title: 'Several teams per project',
    text: 'Name further teams in the same project. Each has its own session, lead and teammates. Teams message each other, and a lead can found a fresh team and hand work over to it.',
    href: '/wiki/teams-and-worktrees/',
    link: 'How teams work together',
  },
  {
    title: 'Subscriptions by default',
    text: 'Every launcher first removes inherited API keys and endpoint overrides from its own process, then starts its CLI. Provider keys live in the macOS Keychain. The metered providers refuse to run until you set WOLFMUX_METERED=on yourself.',
    href: '/wiki/security-and-billing/',
    link: 'Security and billing isolation',
  },
  {
    title: 'Mail, tasks and memory',
    text: 'teamctl send, task, done and checkpoint keep the work in a native sqlite store. A message reaches a Claude Code agent through its CLI’s hooks, body included, at its next tool call.',
    href: '/wiki/mail-tasks-and-memory/',
    link: 'Mail, tasks and memory',
  },
  {
    title: 'Nothing is lost by accident',
    text: 'Work that exists nowhere else is kept: stop and destroy leave commits, branches and unmerged worktrees alone, and only take build output and a finished lane whose work is already in main. remove refuses while a teammate holds uncommitted or unmerged work, and lists it. destroy --purge shows what it frees and asks before it deletes.',
    href: '/wiki/disk-cleanup/',
    link: 'Disk cleanup',
  },
  {
    title: 'Workers start lean',
    text: 'A worker’s conversation starts with every plugin switched off. Near its context window it is told to commit and write a checkpoint, then it is rotated into a fresh conversation with a hand-over Wolfmux writes.',
    href: '/wiki/saving-tokens/',
    link: 'Spend fewer tokens',
  },
  {
    title: 'You always find the manager',
    text: 'The lead is the amber pane on the left; teammates are stacked on the right. A desktop notification tells you when an agent finishes, and clicking it opens the team. One dashboard shows every team on the machine.',
    href: '/wiki/teams-and-worktrees/',
    link: 'Panes, status and the dashboard',
  },
  {
    title: 'Back after a reboot',
    text: 'teamctl restore shows the teams it will bring back and asks once. Leads return one at a time. Workers stay parked.',
    href: '/wiki/restore-after-reboot/',
    link: 'Restore teams after a reboot',
  },
];

const QUICK_START = [
  {
    title: 'Install',
    note: 'The installer is idempotent and backs up what it edits. Open a new shell afterwards: it adds ~/bin to your PATH in .zshrc.',
    code: 'git clone https://github.com/ammarfarooqi/wolfmux.git ~/Documents/wolfmux\ncd ~/Documents/wolfmux && ./install.sh',
  },
  {
    title: 'Check the setup',
    note: 'A clean run ends with "result: all checks passed". It checks locally that your logins and keys are present; a missing Codex CLI is a FAIL line, a missing GLM key is a warning and another missing provider key an info note. teamctl doctor --probe tries an auth check for the keys it recognises and skips unreadable, empty or malformed values.',
    code: 'teamctl doctor',
  },
  {
    title: 'Start a team in a git repo with one commit',
    note: 'Name the model every time you spawn: the cheapest that can do the job.',
    code: 'cd ~/code/your-project\nteamctl start                   # a new lead runs Opus\nteamctl spawn backend sonnet    # normal implementation\nteamctl spawn qa haiku          # mechanical work',
  },
  {
    title: 'Optional: add another provider',
    note: 'Not needed for a first run. Your Claude and ChatGPT plans cover the lead and the workers. Metered providers are opt-in.',
    code: 'security add-generic-password -U -s zai-coding-plan -a "$USER" \\\n  -l "Z.ai Coding Plan API key" -w',
  },
];

const LOOP_STEPS = [
  {
    title: 'A task says what done means',
    text: 'Lines in words, and commands that must exit 0. A worker cannot write the contract of its own task.',
    code: 'teamctl task api "Add paging" -d "Page the user list" \\\n  --done-when "the list is paged" --check "bash tests/api.sh"',
  },
  {
    title: 'done runs the checks',
    text: 'A failed check keeps the task in progress and prints what failed. All green: the task goes to review, not closed.',
    code: 'teamctl done "paging added" --tests "bash tests/api.sh: 12 passed"',
  },
  {
    title: 'verify runs them again, clean',
    text: 'On a clean copy of the reported commit, so a file that only exists on the worker’s disk cannot make them pass. Never run by the worker itself.',
    code: 'teamctl verify t5',
  },
  {
    title: 'A manager accepts, or reopens',
    text: 'Each reopen counts as one round. At the cap the tool refuses, so you decide: take it over, split it, or raise the cap.',
    code: 'teamctl accept t5\nteamctl reopen t5 "page 2 is empty"',
  },
];

const MODELS = [
  ['fable, opus, sonnet, haiku', 'Claude Code with that Claude model', 'Claude subscription'],
  ['astra, sol', 'Codex CLI with GPT-6.2 Astra or Sol', 'ChatGPT subscription'],
  ['glm53, flash', 'Claude Code with GLM-5.3 or GLM-5.3 Flash', 'Z.ai GLM Coding Plan'],
  ['kimi', 'Claude Code with Kimi for Coding', 'Kimi for Coding subscription'],
  ['minimax', 'Claude Code with MiniMax M3', 'MiniMax Coding Plan'],
  ['qwen', 'Claude Code with Qwen 3.7 Plus', 'Alibaba Model Studio coding plan'],
  ['moonshot, deepseek, byteplus, openrouter', 'Claude Code with Kimi K3 or DeepSeek V4', 'Metered API, off until you set WOLFMUX_METERED=on'],
];

const TOKEN_SAVERS = [
  ['A fresh lead conversation', 'With lead-rotation auto, a Claude lead over its context budget gets a new conversation at its turn end and reads the team’s state from the store.'],
  ['A cheaper model for reading', 'reader-model haiku runs an agent’s reading helpers on that model.'],
  ['A fresh worker conversation per task', 'With task-context fresh, a Claude worker that claims a new task starts over with a hand-over.'],
  ['A token budget per task', 'Over the budget, the worker and its lead are told once. Nothing is stopped.'],
];

const code = (text) => `<pre><code>${escapeHtml(text)}</code></pre>`;

function paneLines(lines) {
  return lines.map((line) => `<span class="pane__line">${escapeHtml(line)}</span>`).join('\n');
}

function hero(site) {
  const { base } = site;
  return `<section class="hero" aria-labelledby="hero-title">
  <div class="stage">
    <div class="pane pane--lead">
      <p class="pane__title"><span aria-hidden="true">🐺</span> lead <span class="pane__model">opus</span></p>
      <h1 id="hero-title">${escapeHtml(POSITIONING.headline)}</h1>
      <p class="hero__lede">${escapeHtml(POSITIONING.subline)}</p>
      <p class="hero__actions">
        <a class="button button--primary" href="${base}/wiki/quick-start/">Start your first team</a>
        <a class="button" href="${site.repoUrl}" rel="noopener">View the source on GitHub</a>
      </p>
    </div>
    <div class="stage__workers" role="img" aria-label="Three worker panes: a backend worker on Sonnet reports a finished task with its test result, a QA worker on Haiku reports that it is blocked, and a reviewer on GPT-6.2 Sol sends its review to the lead.">
      <div class="pane pane--worker" aria-hidden="true">
        <p class="pane__title">🐶 backend <span class="pane__model">sonnet</span></p>
        <pre class="pane__body">${paneLines(['$ teamctl claim', '$ git commit -m "feat: page the user list"', '$ teamctl done "paging added" \\', '    --tests "bash tests/api.sh: 12 passed"'])}<span class="pane__cursor"></span></pre>
      </div>
      <div class="pane pane--worker" aria-hidden="true">
        <p class="pane__title">🐶 qa <span class="pane__model">haiku</span></p>
        <pre class="pane__body">${paneLines(['$ teamctl mail', '$ teamctl blocked "waiting on the', '    frontend\'s contract for expires_at"'])}</pre>
      </div>
      <div class="pane pane--worker" aria-hidden="true">
        <p class="pane__title">🐶 review <span class="pane__model">sol</span></p>
        <pre class="pane__body">${paneLines(['$ teamctl run -- bash tests/api.sh', '$ teamctl send lead "Review of t5" \\', '    "page 2 is empty"'])}</pre>
      </div>
    </div>
    <p class="stage__status" aria-hidden="true"><span>[your-project] default</span><span>1 lead, 3 teammates</span></p>
  </div>
</section>`;
}

function overview(site) {
  const { base } = site;
  return `<section class="section overview" aria-labelledby="overview-title">
  <div class="overview__text">
    <h2 id="overview-title">A team you can watch work</h2>
    <p>Every agent is a real CLI process in its own pane you can read, scroll and type into. The lead is the wolf: the amber pane on the left. Every teammate is a dog of the pack, stacked on the right, so you can always tell the manager from the rest.</p>
    <p>One command, <code>teamctl</code>, starts teams, spawns teammates, shows their diffs and cleans up after them. Tasks, messages and shared notes travel through a store, so the lead delegates and reviews without you copying text between windows.</p>
    <p>You talk to the lead. It creates tasks, spawns workers, reviews their diffs with <code>teamctl diff &lt;role&gt;</code> and integrates what it approves.</p>
    <p><a href="${base}/wiki/architecture/">How Wolfmux works</a></p>
  </div>
  <figure class="overview__figure">
    <img src="${base}/assets/diagrams/architecture.svg" width="1280" height="800" loading="lazy" decoding="async" alt="Architecture diagram: teamctl is the control plane that runs agent sessions, models and git worktrees; the store is the data plane that carries tasks and messages; one hook connects them.">
    <figcaption>teamctl runs the processes, the store carries the work, and one hook connects them.</figcaption>
  </figure>
</section>`;
}

function capabilities(site) {
  const items = CAPABILITIES.map(
    (item) => `<div class="capability">
      <dt>${escapeHtml(item.title)}</dt>
      <dd>
        <p>${escapeHtml(item.text)}</p>
        <a href="${site.base}${item.href}">${escapeHtml(item.link)}</a>
      </dd>
    </div>`,
  ).join('\n');
  return `<section class="section" id="capabilities" aria-labelledby="capabilities-title">
  <h2 id="capabilities-title">What you get</h2>
  <dl class="capabilities">
${items}
  </dl>
</section>`;
}

function quickStart(site) {
  const steps = QUICK_START.map(
    (step) => `<li class="step">
      <h3>${escapeHtml(step.title)}</h3>
      <p>${escapeHtml(step.note)}</p>
      ${code(step.code)}
    </li>`,
  ).join('\n');
  return `<section class="section" id="quick-start" aria-labelledby="quick-start-title">
  <div class="section__intro">
    <h2 id="quick-start-title">From clone to a working team</h2>
    <p>Time to first team: not measured. Wolfmux needs macOS, tmux, git, jq and Claude Code signed in; teamctl doctor also expects the Codex CLI. A Z.ai key is only for GLM workers. Beads is optional (tasks use a native store by default). It needs no Node, Docker, database server or daemon.</p>
  </div>
  <ol class="steps">
${steps}
  </ol>
  <p class="section__more"><a href="${site.base}/wiki/installation/">Full installation guide</a> <a href="${site.base}/wiki/quick-start/">A first session, step by step</a></p>
</section>`;
}

function deliveryLoop(site) {
  const steps = LOOP_STEPS.map(
    (step) => `<li class="loop__step">
      <h3>${escapeHtml(step.title)}</h3>
      <p>${escapeHtml(step.text)}</p>
      ${code(step.code)}
    </li>`,
  ).join('\n');
  return `<section class="section loop" id="delivery-loop" aria-labelledby="loop-title">
  <div class="section__intro">
    <h2 id="loop-title">Work gets finished, not talked about</h2>
    <p>The delivery loop is off until you turn it on. Then a task says what done means, the tool runs the tests, somebody else accepts the result, and a wait does not go unnoticed.</p>
    ${code('teamctl policy preset delivery    # turn it on, for this team\nteamctl policy preset classic     # turn it off again')}
  </div>
  <ol class="loop__steps">
${steps}
  </ol>
  <p class="section__more">Clocks send reminders when a review or a blocked task waits too long, and a stop gate keeps a worker from ending its turn with a task still in progress. <a href="${site.base}/wiki/delivery-loop/">The delivery loop in full</a></p>
</section>`;
}

function models(site) {
  const rows = MODELS.map(
    ([key, runs, pays]) => `<tr><th scope="row"><code>${escapeHtml(key)}</code></th><td>${escapeHtml(runs)}</td><td>${escapeHtml(pays)}</td></tr>`,
  ).join('\n');
  return `<section class="section" id="models" aria-labelledby="models-title">
  <div class="section__intro">
    <h2 id="models-title">Pick a model per seat</h2>
    <p>Name a model when you start a team or spawn a teammate. Use the cheapest that can do the job: <code>haiku</code> for mechanical work, <code>sonnet</code> for normal implementation and ordinary reviews, <code>opus</code> for hard code, security and adversarial review.</p>
  </div>
  <div class="table-scroll" tabindex="0" role="region" aria-label="Model keys">
    <table class="models">
      <thead><tr><th scope="col">Key</th><th scope="col">Runs</th><th scope="col">Pays with</th></tr></thead>
      <tbody>
${rows}
      </tbody>
    </table>
  </div>
  <p class="section__more"><a href="${site.base}/wiki/models-and-providers/">Every model key, the provider keys and how billing is kept apart</a></p>
</section>`;
}

function ctoAndTokens(site) {
  const savers = TOKEN_SAVERS.map(([title, text]) => `<li><strong>${escapeHtml(title)}.</strong> ${escapeHtml(text)}</li>`).join('\n');
  return `<section class="section split" aria-label="The CTO team and token use">
  <div class="split__main">
    <h2 id="cto-title">One CTO team for the whole machine</h2>
    <p>The CTO team looks after your projects. It is created once and then only brought back. It has three agents: a lead that plans across projects, comms (the only one that writes to you) and a checker that runs <code>teamctl verify</code>. You grant it projects one at a time, from your own terminal.</p>
    ${code('teamctl cto start                          # you, once\nteamctl cto grant ~/code/shop-fe           # let the CTO act on a project\nteamctl cto digest --send                  # what happened, as one message to you')}
    <p><a href="${site.base}/wiki/cto-team/">The CTO team</a></p>
  </div>
  <div class="split__side">
    <h2 id="tokens-title">Spend fewer tokens</h2>
    <ul class="plain-list">
${savers}
    </ul>
    <p><code>teamctl metrics</code> shows tokens per closed task, per call and per model. <a href="${site.base}/wiki/saving-tokens/">All the ways to spend less</a></p>
  </div>
</section>`;
}

function limits(site) {
  return `<section class="section limits" aria-labelledby="limits-title">
  <h2 id="limits-title">Guards against mistakes, not walls</h2>
  <div class="limits__body">
    <p>Agents run as the same macOS user as you. So the checks in Wolfmux are guards, and the documentation says where they end.</p>
    <p>The commands that only you may run ask for proof that you are at your own terminal, and some ask you to type back a random word shown on screen. Check commands run under the macOS sandbox. Permission modes are a policy, not a sandbox.</p>
    <p>An agent that sets out to tamper on purpose is not stopped. A real wall needs a separate macOS user for the agents, and Wolfmux does not do that.</p>
    <p><a href="${site.base}/wiki/security-and-billing/">Security and billing isolation</a> <a href="${site.base}/docs/roadmap/">Known limits</a></p>
  </div>
</section>`;
}

function wikiIndex(site, wiki) {
  const items = wiki
    .map((page) => `<li><a href="${site.base}${page.url}">${escapeHtml(page.title)}</a><p>${escapeHtml(page.description)}</p></li>`)
    .join('\n');
  return `<section class="section" aria-labelledby="wiki-title">
  <div class="section__intro">
    <h2 id="wiki-title">Read the wiki</h2>
    <p>Each guide stands alone. The <a href="${site.base}/docs/">reference</a> holds the repository’s full documentation and every architecture decision record.</p>
  </div>
  <ul class="page-list page-list--columns">
${items}
  </ul>
</section>`;
}

export function renderHome({ site, wiki }) {
  return `<main id="main">
${hero(site)}
${overview(site)}
${capabilities(site)}
${quickStart(site)}
${deliveryLoop(site)}
${models(site)}
${ctoAndTokens(site)}
${limits(site)}
${wikiIndex(site, wiki)}
</main>`;
}
