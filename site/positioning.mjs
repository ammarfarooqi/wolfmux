// The positioning wording, in ONE place. Change a line here and the title, meta tags,
// JSON-LD, home page and footer all follow. the owner's pick (13 Dec): the operating system wording.
// Keep these free of "tmux", "multiplexer", "terminal" and "pane".

export const POSITIONING = Object.freeze({
  tagline: 'The operating system for AI engineering teams.',
  // Meta description, og:description, JSON-LD description (about 160 characters).
  description:
    'Wolfmux: the operating system for AI engineering teams. A lead plans and reviews, workers build in isolated git worktrees, nothing merges unreviewed. Any mix of models, on the plans you already pay for.',
  // The three-sentence opening, shown under the home page headline.
  opening:
    'Wolfmux is the operating system for AI engineering teams: one lead plans and reviews, and workers build in their own git branches. Tasks, mail, review and accept gates, authority tiers and team memory keep the work organised and honest. You see every team across every project on one dashboard, using any mix of models.',
  // Home page headline (h1).
  headline: 'Wolfmux is the operating system for AI engineering teams.',
  // Sub-line under the headline (home page lede, README second line).
  subline:
    'A lead plans and reviews, workers build in isolated branches, and nothing merges unreviewed. Any mix of models, on the plans you already pay for.',
  // One short sentence for the footer.
  footer:
    'The operating system for AI engineering teams, on one Mac. One lead, any number of workers, tasks, review gates, and any mix of models.',
});

// Who built it. One place; the footer and the JSON-LD author both read this.
export const CREATOR = Object.freeze({
  name: 'Ammar Farooqi',
  url: 'https://github.com/ammarfarooqi',
  line: 'Built by',
});
