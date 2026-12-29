import { stamp, ribbons, down, route } from '../lib/art.mjs';
import { frame } from '../lib/screenshots.mjs';
import { renderHomeCapabilities } from './capabilities.mjs';

// The Map and the Mac app are not in the published release yet.
const COMING = 'Coming with the next release';

function steps(items) {
  return `<ol class="steps">${items.map(([title, copy]) => `
    <li><div><h3>${title}</h3><p>${copy}</p></div></li>`).join('')}
  </ol>`;
}

function product(base, flags, pictures) {
  if (!flags.map) return '';
  const items = [
    ['Spot your team', 'Every island is a team. Watch tasks and messages fly between agents.'],
  ];
  if (flags.liveScreen) {
    const typing = flags.typeToAgent ? ' Unlock it to type directly into the session.' : '';
    items.push(['Click an agent', `Check its live screen.${typing}`]);
  }
  if (flags.answerQuestions) {
    items.push(['Give an answer', 'When an agent needs a decision, choose your answer on the Map and confirm it in your terminal.']);
  }
  // When the overview leads the page, keep the walkthrough without repeating the picture.
  return `<section class="map" id="product">
    <p class="label">The Map &nbsp; / &nbsp; ${COMING}</p>
    <div class="line"><h2>Your AI team. One map.</h2>${down}</div>
    <div class="split">
      ${flags.liveScreen ? frame(base, 'overview', pictures) : ''}
      ${steps(items)}
    </div>
  </section>`;
}

function mac(base, flags, pictures) {
  if (!flags.macApp) return '';
  return `<section class="mac split" id="mac">
    <div>
      <p class="label">Wolfmux for Mac &nbsp; / &nbsp; ${COMING}</p>
      <h2>A window of<br>its own.</h2>
      <p>Keep the Mac app beside your editor. Your agents run on your Mac, each in a separate workspace.</p>
      ${flags.settings ? `<h3>One Settings window</h3>
      <p>Configure Wolfmux in one place, then get back to your team.</p>` : ''}
    </div>
    ${frame(base, flags.settings ? 'settings' : 'mac-app', pictures)}
  </section>`;
}

export function renderHome({ site: { base }, flags, pictures, releaseUrl }) {
  const start = `<a class="btn" href="${base}/wiki/installation/">Get started <span aria-hidden="true">↗</span></a>`;
  const live = flags.map && flags.liveScreen;
  const first = flags.map ? 'product' : flags.macApp ? 'mac' : 'teamwork';
  const coming = flags.map && flags.macApp ? 'The Map and the Mac app: coming with the next release'
    : flags.map ? 'The Map: coming with the next release'
    : flags.macApp ? 'The Mac app: coming with the next release' : '';

  return `<main id="main" class="home">
  <div class="lead">
    <p class="label">Wolfmux for macOS</p>
    <div class="headline">
      <h1>The operating <br class="narrow">system <br class="wide">for <br class="narrow">AI engineering teams.</h1>
      ${stamp}
    </div>
    <div class="pitch">
      <div>
        <p>Orchestrate Claude, Codex and more as one engineering team. A&nbsp;lead plans, delegates and reviews. Specialists build in parallel, each in an isolated Git worktree.${flags.map ? ' You direct the work from a live map.' : ''}</p>
        ${coming ? `<p class="coming">${coming}</p>` : ''}
      </div>
      <div class="actions">${start}<a href="#${first}">See how <span aria-hidden="true">↓</span></a></div>
    </div>
  </div>
  ${flags.map ? `<figure class="stage">${ribbons}
    ${frame(base, live ? 'agent' : 'overview', pictures, true)}
    <figcaption>${live ? '<span>Studio &nbsp; / &nbsp; Pip</span>Checking the gift wrap tests'
      : '<span>Team map</span>Studio, Dispatch and Stockroom'}</figcaption>
  </figure>` : ''}
  ${product(base, flags, pictures)}
  ${renderHomeCapabilities(base)}
  ${mac(base, flags, pictures)}
  <section class="work split" id="teamwork">
    <div><p class="label">Teamwork &nbsp; / &nbsp; Example</p>
      <h2>Who does<br>what?</h2>${route}</div>
    ${steps([
      ['The lead assigns tasks', 'You ask for gift wrap at checkout. The lead puts one worker on the form and another on tests.'],
      ['Workers trade messages', 'Workers can message teammates. Pip asks its lead about box sizes. The lead asks the Stockroom lead which sizes are available.'],
      ['The lead reviews', 'Pip sends back the test results. The lead reviews both changes and can ask for revisions before combining them.'],
    ])}
  </section>
  <section class="launch split" id="quick-start">
    <div><h2>Start a team.</h2>
      <p>Install Wolfmux, run <strong>teamctl start</strong> in your project and tell your lead what to build.</p></div>
    <div class="actions">${start}<a href="${releaseUrl}">Release notes <span aria-hidden="true">↗</span></a></div>
  </section>
</main>`;
}
