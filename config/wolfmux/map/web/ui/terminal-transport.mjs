const INPUT_BYTES = 48 * 1024 - 128; // Base64 and JSON also have to fit in the request.
const QUEUE_BYTES = 1024 * 1024;
const FRAME_HEADER = 5;
const CONTROL_FRAME_BYTES = 16 * 1024;

export function createTerminalGrant(request, stateChanged = () => {}) {
  let challenge = null;
  let ticket = null;
  let secret = null;
  let standing = false;
  let touch = null;  // What one touch opened: { agent, access }.
  let generation = 0;

  function forget() {
    challenge = null;
    ticket = null;
    secret = null;
    standing = false;
    touch = null;
    generation += 1;
  }

  return {
    get open() { return secret !== null; },
    get standing() { return standing; },
    get touch() { return touch; },
    get generation() { return generation; },
    get challenge() { return challenge; },
    /** After a touch in the app. The server gives the right once, to the ticket that this page made. */
    async collect(held, agent, access) {
      const previous = generation;
      const data = await request('/collect', { body: {}, ticket: held });
      if (previous !== generation) return;
      if (data.state !== 'open' || typeof data.secret !== 'string' || !data.secret ||
          data.touch?.agent !== agent || data.touch.access !== access) {
        throw new Error('The terminal stays closed: the map gave another right than the one you asked for.');
      }
      forget();
      secret = data.secret;
      touch = data.touch;
      stateChanged(data);
    },
    /** Calls with the right of now, also after the page has forgotten it: to close what opened too late. */
    bound() {
      const held = secret;
      return (path, options = {}) => request(path, { ...options, secret: held });
    },
    async session() {
      const previous = generation;
      const data = await request('/session', { body: {} });
      if (previous !== generation) return;
      if (data.state !== 'open' || data.standing !== true || typeof data.secret !== 'string' || !data.secret) {
        throw new Error('The app could not open terminal access.');
      }
      forget();
      secret = data.secret;
      standing = true;
      stateChanged(data);
    },
    async ask(signal) {
      const data = await request('/ask', { body: {}, signal });
      signal.throwIfAborted();
      if (data.state !== 'asked' || !data.ticket || typeof data.command !== 'string' || !data.code ||
          /[\p{Cc}\p{Cf}]/u.test(data.command)) {
        throw new Error('The map could not ask for terminal access.');
      }
      ticket = data.ticket;
      challenge = { command: data.command, code: data.code };
    },
    async check(signal) {
      const held = ticket;
      const data = await request('/state', { ticket: held, signal });
      signal.throwIfAborted();
      if (held !== ticket) return;
      if (data.state === 'open' && typeof data.secret === 'string' && data.secret) {
        forget();
        secret = data.secret;
      } else if (data.state === 'none') forget();
      stateChanged(data);
    },
    async call(path, options = {}) {
      const held = secret;
      if (!held) throw Object.assign(new Error('Terminal access ended.'), { code: 'grant' });
      try {
        return await request(path, { ...options, secret: held });
      } catch (error) {
        if (held === secret && error.status === 403 && error.code === 'grant') forget();
        throw error;
      }
    },
    forget,
  };
}

export function terminalSize(dimensions) {
  const { cols = 80, rows = 16 } = dimensions ?? {};
  const columns = Number.isFinite(cols) ? Math.floor(cols) : 80;
  const lines = Number.isFinite(rows) ? Math.floor(rows) : 16;
  return { cols: Math.max(20, Math.min(400, columns)), rows: Math.max(5, Math.min(200, lines)) };
}

export function createTerminalInput(send, { failed, refused }) {
  const encoder = new TextEncoder();
  const pending = [];
  let bytes = 0;
  let seq = 1;
  let sending = false;
  let closed = false;

  function discardPending() {
    pending.length = 0;
    bytes = 0;
  }

  async function drain() {
    sending = true;
    try {
      while (!closed && pending.length) {
        const chunk = pending.shift();
        bytes -= chunk.length;
        const payload = { seq, data: btoa(String.fromCharCode(...chunk)) };
        try {
          await send(payload);
        } catch (error) {
          // A request may reach the server even when fetch loses its reply.
          if (closed || error.status || error.name === 'AbortError') throw error;
          await send(payload);
        }
        seq += 1;
      }
    } catch (error) {
      if (closed) return;
      discardPending();
      if (error.status === 409 && Number.isSafeInteger(error.expected) && error.expected > 0) {
        seq = error.expected;
        refused(error);
      } else if (error.status === 403 && error.code === 'person') refused(error);
      else failed(error);
    } finally {
      sending = false;
    }
  }

  return {
    discardPending,
    write(text) {
      if (closed || !text) return;
      const data = encoder.encode(text);
      if (bytes + data.length > QUEUE_BYTES) {
        failed(new Error('Too much input was waiting. Reconnect to continue.'));
        return;
      }
      bytes += data.length;
      for (let offset = 0; offset < data.length; offset += INPUT_BYTES) {
        pending.push(data.subarray(offset, offset + INPUT_BYTES));
      }
      if (!sending) drain();
    },
    close() {
      closed = true;
      discardPending();
    },
  };
}

export function cleanTerminalPaste(text) {
  return text.replace(/\r\n?|\u2028|\u2029/g, '\n').replace(/(?![\n\t])\p{Cc}/gu, '');
}

export function canPasteWithoutQuestion(text, bracketed) {
  return !text.includes('\n') || bracketed === true;
}

export async function readTerminalOutput(stream, { write, draw, picture }) {
  const reader = stream.getReader();
  const header = new Uint8Array(FRAME_HEADER);
  const lengthView = new DataView(header.buffer);
  const decoder = new TextDecoder('utf-8', { fatal: true });
  let headerBytes = 0;
  let frame;
  let first = true;
  let needsPicture = false;
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) {
        if (frame || headerBytes) throw new Error('The terminal output was cut short.');
        return null;
      }
      let offset = 0;
      while (offset < value.length) {
        if (!frame) {
          const size = Math.min(FRAME_HEADER - headerBytes, value.length - offset);
          header.set(value.subarray(offset, offset + size), headerBytes);
          offset += size;
          headerBytes += size;
          if (headerBytes !== FRAME_HEADER) continue;
          headerBytes = 0;
          const type = header[0];
          const length = lengthView.getUint32(1);
          if (type < 1 || type > 3 || (type !== 1 && (!length || length > CONTROL_FRAME_BYTES)) ||
              (first && type === 1)) throw new Error('Unreadable terminal output.');
          if (length) frame = { type, left: length, data: type === 1 ? null : new Uint8Array(length) };
          else if (needsPicture) {
            needsPicture = false;
            picture();
          }
          if (!frame || offset === value.length) continue;
        }
        const size = Math.min(frame.left, value.length - offset);
        const part = value.subarray(offset, offset + size);
        if (frame.data) frame.data.set(part, frame.data.length - frame.left);
        else await write(part);
        offset += size;
        frame.left -= size;
        if (frame.left) continue;
        if (frame.data) {
          const detail = JSON.parse(decoder.decode(frame.data));
          if (frame.type === 3) return detail;
          if (!detail || !Number.isInteger(detail.cols) || !Number.isInteger(detail.rows) ||
              detail.cols < 1 || detail.cols > 400 || detail.rows < 1 || detail.rows > 200 ||
              (first && detail.reset !== true)) throw new Error('Unreadable terminal size.');
          await draw(detail);
          if (detail.reset) needsPicture = true;
          first = false;
        } else if (needsPicture) {
          needsPicture = false;
          picture();
        }
        frame = undefined;
      }
    }
  } finally {
    await reader.cancel().catch(() => {});
    reader.releaseLock();
  }
}
