const credits = Object.freeze({
  whale: 'NOAA, ristooooo1, vibe_crc',
  lion: 'Filmscore',
  dragon: 'Filmscore, D.jones',
  human: 'AKFeniks, simcotter',
  crew: 'Fwughox_Official, kyles',
  builder: 'NinjaSharkStudios, CVLTIV8R',
  checker: 'pushkin, CHallSmith',
  lead: 'Mystikuum, abhisheky948',
  reviewer: 'Patrick_Corra',
  security: 'whi1ter1ce, JohnBuhr',
  operator: 'ldezem, Aiyumi',
  reader: null,
  writer: 'nvmbky, ramsamba',
  designer: 'toddcircle, jewelconnor',
  comms: null,
  bell: null,
  coins: null,
});

const parcelCast = {
  'whale.deliver': 'whale',
  'courier.pickup': 'comms',
  'dragon.block': 'dragon',
  'bell.question': 'bell',
  'courier.return': 'comms',
  'lion.review': 'lion',
  'chest.coins': 'coins',
};
const preference = 'wolfmux-map-character-sounds';
const cooldown = 3_000;

export function createMapSounds(window, document) {
  const buffers = new Map();
  const lastPlayed = new Map();
  let enabled = false;
  let interacted = false;
  let audio;
  let resumed;
  let active;

  try {
    enabled = window.localStorage.getItem(preference) === 'on';
  } catch {
    // The control still works for this page when storage is unavailable.
  }

  function stop() {
    if (!active) return;
    const { abort, source } = active;
    active = null;
    abort.abort();
    if (source) {
      source.onended = null;
      source.stop();
      source.disconnect();
    }
  }

  function wake() {
    if (!enabled || !interacted || document.hidden) return;
    const AudioContext = window.AudioContext ?? window.webkitAudioContext;
    if (!AudioContext) return;
    try {
      audio ??= new AudioContext();
      if (audio.state !== 'running') resumed = audio.resume().catch(() => {});
    } catch {
      // Audio can be unavailable even when the API exists.
    }
  }

  function interact(event) {
    if (!event.isTrusted || document.hidden) return;
    interacted = true;
    wake();
  }

  async function play(character) {
    if (!enabled || !interacted || document.hidden || !audio || active) return;
    if (!Object.hasOwn(credits, character) || !credits[character]) return;
    if (window.performance.now() - (lastPlayed.get(character) ?? -Infinity) < cooldown) return;

    const cue = { abort: new AbortController(), source: null };
    active = cue;
    const finish = () => {
      cue.source?.disconnect();
      if (active === cue) active = null;
    };
    try {
      if (audio.state !== 'running') await resumed;
      if (active !== cue || document.hidden || audio.state !== 'running') {
        finish();
        return;
      }

      let buffer = buffers.get(character);
      if (!buffer) {
        const url = new URL('./sounds/' + character + '.mp3', import.meta.url);
        const response = await window.fetch(url, { signal: cue.abort.signal });
        if (!response.ok) throw new Error('Sound request failed');
        buffer = await audio.decodeAudioData(await response.arrayBuffer());
        buffers.set(character, buffer);
      }
      if (active !== cue || document.hidden || audio.state !== 'running') {
        finish();
        return;
      }

      const source = audio.createBufferSource();
      cue.source = source;
      source.buffer = buffer;
      source.connect(audio.destination);
      source.onended = finish;
      source.start();
      lastPlayed.set(character, window.performance.now());
    } catch {
      finish();
    }
  }

  document.addEventListener('click', interact, true);
  document.addEventListener('keydown', interact, true);
  document.addEventListener('visibilitychange', () => {
    if (document.hidden) stop();
  });
  document.addEventListener('parcel-sound', (event) => play(parcelCast[event.detail?.hook]));
  window.addEventListener('pagehide', stop);

  return {
    get enabled() { return enabled; },
    credits,
    setEnabled(value) {
      enabled = value;
      try {
        window.localStorage.setItem(preference, value ? 'on' : 'off');
      } catch {
        // Storage is optional.
      }
      if (enabled) wake();
      else stop();
    },
    character(character, event) {
      if (!event?.isTrusted) return;
      // The canvas confirms its clicks on pointerup, before the DOM click.
      if (event.type === 'pointerup') interact(event);
      return play(character);
    },
  };
}
