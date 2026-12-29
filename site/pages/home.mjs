import { stamp, ribbons, down, route } from '../lib/art.mjs';
import { renderInlineText } from '../lib/markdown.mjs';
import { frame } from '../lib/screenshots.mjs';
import { homeCopy } from '../home-copy.mjs';
import { renderHomeCapabilities } from './capabilities.mjs';

// The Map and the Mac app are not in the published release yet.
const COMING = 'Coming with the next release';

function steps(items) {
  return `<ol class="steps">${items.map(([id, [title, copy]]) => `
    <li data-step="${id}"><div><h3>${renderInlineText(title)}</h3><p>${renderInlineText(copy)}</p></div></li>`).join('')}
  </ol>`;
}

function product(base, flags, pictures) {
  if (!flags.map) return '';
  const items = [['map-teams', homeCopy.mapTeams]];
  if (flags.liveScreen) {
    const [title, claim] = homeCopy.mapLiveScreen;
    const typing = flags.typeToAgent ? ` ${homeCopy.mapTyping}` : '';
    items.push(['map-live-screen', [title, claim + typing]]);
  }
  if (flags.answerQuestions) {
    items.push(['map-decision', homeCopy.mapDecision]);
  }
  // When the overview leads the page, keep the walkthrough without repeating the picture.
  return `<section class="map" id="product">
    <p class="label">The Map &nbsp; / &nbsp; ${COMING}</p>
    <div class="line"><h2>${renderInlineText(homeCopy.mapHeading)}</h2>${down}</div>
    <div class="split">
      ${flags.liveScreen ? frame(base, 'overview', pictures) : ''}
      ${steps(items)}
    </div>
  </section>`;
}

function mac(base, flags, pictures) {
  if (!flags.macApp) return '';
  const [title, claim] = homeCopy.mac;
  const [settingsTitle, settingsClaim] = homeCopy.macSettings;
  return `<section class="mac split" id="mac">
    <div>
      <p class="label">Wolfmux for Mac &nbsp; / &nbsp; ${COMING}</p>
      <h2>${renderInlineText(title)}</h2>
      <p>${renderInlineText(claim)}</p>
      ${flags.settings ? `<h3 data-feature="settings">${renderInlineText(settingsTitle)}</h3>
      <p>${renderInlineText(settingsClaim)}</p>` : ''}
    </div>
    ${frame(base, flags.settings ? 'settings' : 'mac-app', pictures)}
  </section>`;
}

export function renderHome({ site: { base }, flags, pictures, releaseUrl }) {
  const [teamworkLabel, teamworkTitle] = homeCopy.teamwork;
  const [quickStartTitle, quickStartClaim] = homeCopy.quickStart;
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
    <div><p class="label">${renderInlineText(teamworkLabel)}</p>
      <h2>${renderInlineText(teamworkTitle)}</h2>${route}</div>
    ${steps([
      ['teamwork-delegation', homeCopy.teamworkDelegation],
      ['teamwork-coordination', homeCopy.teamworkCoordination],
      ['teamwork-review', homeCopy.teamworkReview],
    ])}
  </section>
  <section class="launch split" id="quick-start">
    <div><h2>${renderInlineText(quickStartTitle)}</h2>
      <p>${renderInlineText(quickStartClaim)}</p></div>
    <div class="actions">${start}<a href="${releaseUrl}">Release notes <span aria-hidden="true">↗</span></a></div>
  </section>
</main>`;
}
