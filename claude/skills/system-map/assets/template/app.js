(() => {
  "use strict";
  const M = window.MAP;
  const NS = "http://www.w3.org/2000/svg";
  const W = 152, H = 46, VGAP = 16, HEAD = 30, PAD = 12;
  const flowMs = () => window.FLOW_MS || 3800;
  const reduced = window.matchMedia("(prefers-reduced-motion: reduce)");
  const $ = (id) => document.getElementById(id);
  const stage = $("stage"), world = $("world"), wires = $("wires");

  const ICONS = {
    actor: "M10 10a3.5 3.5 0 1 0 0-7 3.5 3.5 0 0 0 0 7zM3.5 17c1-6 12-6 13 0",
    surface: "M3 4h14v10H3zM7 17h6M10 14v3",
    screen: "M3 4h14v12H3zM3 8h14M6 11h5M6 13.5h8",
    edge: "M10 2l7 3v5c0 4-3 7-7 8-4-1-7-4-7-8V5z",
    api: "M3 4h14v5H3zM3 11h14v5H3zM6 6.5h.1M6 13.5h.1",
    access: "M5 9h10v8H5zM7 9V6a3 3 0 0 1 6 0v3",
    db: "M3 5c0-4 14-4 14 0s-14 4-14 0v10c0 4 14 4 14 0V5M3 10c0 4 14 4 14 0",
    table: "M3 4h14v12H3zM3 8h14M8 8v8",
    worker: "M10 7a3 3 0 1 0 0 6 3 3 0 0 0 0-6zM10 2v3M10 15v3M2 10h3M15 10h3M4.5 4.5l2 2M13.5 13.5l2 2M15.5 4.5l-2 2M6.5 13.5l-2 2",
    llm: "M10 2l2 6 6 2-6 2-2 6-2-6-6-2 6-2z",
    ext: "M10 3a7 7 0 1 0 0 14 7 7 0 0 0 0-14zM3 10h14M10 3c-5 4-5 10 0 14 5-4 5-10 0-14",
    ci: "M4 10l4 4 8-9",
    ops: "M10 14V3M6 7l4-4 4 4M4 17h12",
    group: "M3 6h5l2 2h7v8H3z",
  };

  const groups = {}, parent = {}, tone = {};
  M.bands.forEach((b) => b.cols.forEach((c) => c.forEach((item) => {
    if (typeof item === "string") { tone[item] = b.tone; return; }
    groups[item.id] = item;
    tone[item.id] = b.tone;
    item.members.forEach((m) => { parent[m] = item.id; tone[m] = b.tone; });
  })));

  const open = new Set();
  let only = {}; // during a flow an opened group shows just the members on the path
  const els = {};
  let boxes = {}, size = { w: 0, h: 0 }, channel = 0, outsideX = 0;
  const view = { x: 0, y: 0, k: 1 };
  let hover = null, selected = null, flow = null, step = 0, timer = null, returnTo = null, openBefore = null;

  const nameOf = (id) => (groups[id] || M.nodes[id]).name;
  const membersOf = (g) => only[g] || groups[g].members;
  const shown = (id) => (parent[id] && !(open.has(parent[id]) && membersOf(parent[id]).includes(id)) ? parent[id] : id);

  function el(tag, attrs, text) {
    const e = document.createElement(tag);
    Object.entries(attrs || {}).forEach(([k, v]) => e.setAttribute(k, v));
    if (text != null) e.textContent = text;
    return e;
  }
  function svg(tag, attrs, into) {
    const e = document.createElementNS(NS, tag);
    Object.entries(attrs).forEach(([k, v]) => e.setAttribute(k, v));
    if (into) into.appendChild(e);
    return e;
  }

  /* layout: columns of boxes inside bands on a fixed grid; opening a group grows its column */
  const columnRows = (col) => col.flatMap((item) => {
    if (typeof item === "string") return [item];
    return open.has(item.id) ? [item.id, ...membersOf(item.id)] : [item.id];
  });
  function measure(band, gap) {
    const cols = band.cols.map(columnRows);
    const rows = Math.max(...cols.map((c) => c.length));
    return { band, cols, gap, w: cols.length * W + (cols.length - 1) * gap + PAD * 2, h: HEAD + rows * (H + VGAP) - VGAP + PAD };
  }
  function layout() {
    const by = Object.fromEntries(M.bands.map((b) => [b.id, b]));
    const top = [measure(by.people, 34), measure(by.edge, 0), measure(by.api, 34), measure(by.data, 0)];
    const GX = 92, GY = 30;
    const topW = top.reduce((s, m) => s + m.w, 0) + GX * (top.length - 1);
    const topH = Math.max(...top.map((m) => m.h));
    const bg = measure(by.bg, 0), ship = measure(by.ship, 0), out = measure(by.outside, 0);
    const spread = (m, w) => ({ ...m, gap: (w - PAD * 2 - m.cols.length * W) / (m.cols.length - 1), w });
    let x = 0;
    const placed = top.map((m) => { const p = { ...m, x, y: 0, h: topH }; x += m.w + GX; return p; });
    placed.push({ ...spread(bg, topW), x: 0, y: topH + GY });
    placed.push({ ...out, x: topW + GX, y: 0, h: topH + GY + bg.h });
    size = { w: topW + GX + out.w, h: topH + GY + bg.h + GY + ship.h };
    placed.push({ ...spread(ship, size.w), x: 0, y: topH + GY + bg.h + GY });
    channel = topH + GY / 2;
    outsideX = topW + GX;

    boxes = {};
    placed.forEach((m) => m.cols.forEach((col, i) => col.forEach((id, j) => {
      boxes[id] = { x: m.x + PAD + i * (W + m.gap), y: m.y + HEAD + j * (H + VGAP), w: W, h: H };
    })));
    const frames = [...open].map((g) => {
      const first = boxes[g], last = boxes[membersOf(g)[membersOf(g).length - 1]];
      return { x: first.x - 6, y: first.y - 6, w: W + 12, h: last.y + H - first.y + 12 };
    });
    return { placed, frames };
  }

  function nodeButton(id) {
    const g = groups[id];
    const b = el("button", { type: "button", class: `node ${tone[id]}${g ? " group" : ""}`, "data-node": id });
    const icon = svg("svg", { viewBox: "0 0 20 20", "aria-hidden": "true" });
    svg("path", { d: ICONS[g ? "group" : id.split(".")[0]] || ICONS.surface }, icon);
    const label = el("span", {}, nameOf(id));
    if (g) {
      b.setAttribute("aria-expanded", String(open.has(id)));
      label.appendChild(el("small", {}, !open.has(id) ? `+ ${g.members.length} inside` : only[id] ? `${only[id].length} of ${g.members.length} shown` : "close group"));
    }
    b.append(icon, label);
    b.addEventListener("click", () => (g ? toggle(id) : select(id, true)));
    b.addEventListener("pointerenter", (e) => { if (e.pointerType === "mouse") { hover = id; paint(); } });
    b.addEventListener("pointerleave", () => { if (hover === id) { hover = null; paint(); } });
    b.addEventListener("focus", () => { if (b.matches(":focus-visible")) { hover = id; reveal(id); paint(); } });
    b.addEventListener("blur", () => { if (hover === id) { hover = null; paint(); } });
    return b;
  }

  const place = (e, r) => Object.assign(e.style, { left: `${r.x}px`, top: `${r.y}px`, width: `${r.w}px`, height: `${r.h}px` });
  function render() {
    const { placed, frames } = layout();
    [...world.children].forEach((c) => { if (c !== wires) c.remove(); });
    Object.keys(els).forEach((k) => delete els[k]);
    world.style.width = `${size.w}px`;
    world.style.height = `${size.h}px`;
    placed.forEach((m) => {
      const s = el("div", { class: "band" });
      s.appendChild(el("h2", {}, m.band.name));
      place(s, m);
      world.insertBefore(s, wires);
    });
    frames.forEach((f) => { const d = el("div", { class: "frame" }); place(d, f); world.insertBefore(d, wires); });
    // DOM order is tab order: band by band, left to right, top to bottom inside a column
    placed.forEach((m) => m.cols.forEach((col) => col.forEach((id) => {
      els[id] = nodeButton(id);
      place(els[id], boxes[id]);
      world.appendChild(els[id]);
    })));
    const labels = svg("svg", { class: "labels", width: size.w, height: size.h, "aria-hidden": "true" });
    labels.id = "labels";
    world.appendChild(labels);
    wires.setAttribute("width", size.w);
    wires.setAttribute("height", size.h);
    paint();
  }

  function curve(a, b) {
    const ay = a.y + a.h / 2, by = b.y + b.h / 2;
    if (Math.abs(a.x - b.x) < W) {
      const down = b.y > a.y;
      if (Math.abs(a.y - b.y) <= H + VGAP && Math.abs(a.y - b.y) > 1) {
        const p = [a.x + a.w / 2, down ? a.y + H : a.y], q = [b.x + b.w / 2, down ? b.y : b.y + H];
        return [p, [p[0], (p[1] + q[1]) / 2], [q[0], (p[1] + q[1]) / 2], q];
      }
      return [[a.x, ay], [a.x - 28, ay], [b.x - 28, by], [b.x, by]];
    }
    const right = b.x > a.x;
    const p = [right ? a.x + a.w : a.x, ay], q = [right ? b.x : b.x + b.w, by];
    const mx = (p[0] + q[0]) / 2;
    return [p, [mx, p[1]], [mx, q[1]], q];
  }
  /* long edges between the top row and the lower bands run through the gutters, not across boxes */
  function gutters(a, b) {
    const side = (box, other) => (other.x > box.x ? [box.x + W, box.x + W + 16] : [box.x, box.x - 16]);
    const ay = a.y + H / 2, by = b.y + H / 2;
    const [ax, agx] = side(a, b), [bx, bgx] = side(b, a);
    const pts = [[ax, ay], [agx, ay], [agx, channel], [bgx, channel], [bgx, by], [bx, by]];
    let d = `M${pts[0]}`;
    for (let i = 1; i < pts.length - 1; i++) {
      const toward = (p) => {
        const len = Math.hypot(p[0] - pts[i][0], p[1] - pts[i][1]);
        const r = Math.min(10, len / 2) / (len || 1);
        return [pts[i][0] + (p[0] - pts[i][0]) * r, pts[i][1] + (p[1] - pts[i][1]) * r];
      };
      d += ` L${toward(pts[i - 1])} Q${pts[i]} ${toward(pts[i + 1])}`;
    }
    return { d: `${d} L${pts[5]}`, mid: [(agx + bgx) / 2, channel], from: pts[4], end: pts[5] };
  }
  function route(a, b) {
    const long = (a.y < channel) !== (b.y < channel) && a.y < channel + 400 && b.y < channel + 400;
    const intoOutside = a.y > channel && b.x > outsideX;
    if ((long && Math.abs(a.x - b.x) >= W) || intoOutside) return gutters(a, b);
    const [p, c, d, q] = curve(a, b);
    return {
      d: `M${p} C${c} ${d} ${q}`,
      mid: [0, 1].map((i) => (p[i] + 3 * c[i] + 3 * d[i] + q[i]) / 8),
      from: d[0] === q[0] && d[1] === q[1] ? p : d,
      end: q,
    };
  }

  const pills = [];
  function pill(text, [x, y]) {
    const w = text.length * 6.4 + 14;
    let py = y;
    while (pills.some((p) => Math.abs(p.x - x) < (p.w + w) / 2 && Math.abs(p.y - py) < 19)) py += 20;
    pills.push({ x, y: py, w });
    const g = svg("g", { class: "pill" }, $("labels"));
    svg("rect", { x: x - w / 2, y: py - 9, width: w, height: 18, rx: 9 }, g);
    svg("text", { x, y: py }, g).textContent = text;
  }

  function wire(e, cls, { label = "", dot = false, current = false } = {}) {
    const r = route(boxes[e.a], boxes[e.b]);
    const g = svg("g", { class: e.kind }, wires);
    svg("path", { d: r.d, class: `wire ${e.kind} ${cls}`, "data-from": e.a, "data-to": e.b }, g);
    if (cls !== "faded") {
      const angle = (Math.atan2(r.end[1] - r.from[1], r.end[0] - r.from[0]) * 180) / Math.PI;
      svg("path", { d: "M0 0L-8 -4.5L-8 4.5Z", class: "arrow", transform: `translate(${r.end}) rotate(${angle})` }, g);
    }
    if (dot && !reduced.matches) {
      const c = svg("circle", { r: current ? 6 : 3.5, class: "dot" }, g);
      svg("animateMotion", { dur: current ? "1.4s" : "3s", repeatCount: "indefinite", path: r.d }, c);
    }
    if (label) pill(label, r.mid);
  }

  /* every data edge, mapped to whatever box currently stands for each end */
  function visibleEdges() {
    const seen = new Map();
    M.edges.forEach((e) => {
      const a = shown(e.a), b = shown(e.b);
      if (a !== b && !seen.has(`${a}>${b}`)) seen.set(`${a}>${b}`, { a, b, kind: e.kind, label: e.label });
    });
    return seen;
  }

  function paint() {
    wires.textContent = "";
    $("labels").textContent = "";
    pills.length = 0;
    const edges = visibleEdges();
    const cls = {};
    const focus = hover || (selected && shown(selected));
    const backbone = M.backbone.map(([a, b, labelled]) => {
      const e = edges.get(`${shown(a)}>${shown(b)}`);
      return e && { ...e, labelled };
    }).filter(Boolean);

    if (flow) {
      const ids = flow.steps.map((s) => shown(s.node));
      const now = ids[step];
      Object.keys(els).forEach((id) => { cls[id] = ids.includes(id) ? "lit" : "dim"; });
      cls[now] = "now";
      backbone.forEach((e) => wire(e, "faded"));
      const hops = ids.map((b, i) => ({ a: ids[i - 1], b, i, kind: "request" })).filter((h) => h.i && h.a !== h.b);
      const current = hops.filter((h) => h.i <= step && h.b === now).pop();
      hops.forEach((h) => { if (h !== current) wire(h, "path"); });
      if (current) {
        const e = edges.get(`${current.a}>${current.b}`);
        wire(current, "path current", { label: e ? e.label : "", dot: true, current: true });
      }
    } else if (focus && els[focus]) {
      const mine = [...edges.values()].filter((e) => e.a === focus || e.b === focus);
      const near = new Set(mine.flatMap((e) => [e.a, e.b]));
      Object.keys(els).forEach((id) => { cls[id] = near.has(id) ? "" : "dim"; });
      cls[focus] = "lit";
      backbone.forEach((e) => wire(e, "faded"));
      mine.forEach((e) => wire(e, "hot", { label: mine.length <= 9 ? e.label : "", dot: true }));
    } else {
      backbone.forEach((e) => wire(e, "rest", { label: e.labelled ? e.label : "", dot: true }));
    }
    Object.entries(els).forEach(([id, b]) => {
      b.classList.remove("dim", "lit", "now");
      if (cls[id]) b.classList.add(cls[id]);
    });
  }

  function toggle(id) {
    const before = boxes[id];
    if (only[id]) delete only[id];
    else if (open.has(id)) open.delete(id);
    else open.add(id);
    hover = null;
    render();
    // keep the clicked group where it was on screen
    view.x += (before.x - boxes[id].x) * view.k;
    view.y += (before.y - boxes[id].y) * view.k;
    apply();
    els[id].focus({ preventScroll: true });
  }

  /* view: pan and zoom */
  const clampK = (k) => Math.min(2.5, Math.max(0.2, k));
  function apply() { world.style.transform = `translate(${view.x}px, ${view.y}px) scale(${view.k})`; }
  function fit(bottom = 0) {
    const w = stage.clientWidth, h = stage.clientHeight - bottom;
    view.k = clampK(Math.min((w - 20) / size.w, (h - 16) / size.h));
    view.x = (w - size.w * view.k) / 2;
    view.y = (h - size.h * view.k) / 2;
    apply();
  }
  /* on a phone the whole map is unreadable, so start at the left edge; Fit shows everything */
  function home() {
    if (stage.clientWidth > 700) return fit();
    Object.assign(view, { k: 0.62, x: 6, y: 52 });
    apply();
  }
  function zoom(factor, cx = stage.clientWidth / 2, cy = stage.clientHeight / 2) {
    const k = clampK(view.k * factor);
    view.x = cx - ((cx - view.x) * k) / view.k;
    view.y = cy - ((cy - view.y) * k) / view.k;
    view.k = k;
    apply();
  }
  /* pan (and enlarge if asked) so a box is clear of the panel and the player */
  function reveal(id, enlarge) {
    const b = boxes[shown(id)];
    if (!b) return;
    const narrow = stage.clientWidth <= 700;
    let w = stage.clientWidth, h = stage.clientHeight;
    if (!$("detail").hidden) { if (narrow) h -= $("detail").offsetHeight; else w -= 370; }
    if (!$("player").hidden) h -= $("player").offsetHeight + 16;
    const l = view.x + b.x * view.k, t = view.y + b.y * view.k;
    const inside = l >= 0 && t >= 0 && l + b.w * view.k <= w && t + b.h * view.k <= h;
    const small = enlarge && view.k < 0.7;
    if (inside && !small) return;
    if (small) view.k = narrow ? 0.75 : 0.9;
    view.x = w / 2 - (b.x + b.w / 2) * view.k;
    view.y = h / 2 - (b.y + b.h / 2) * view.k;
    apply();
  }

  const pointers = new Map();
  let moved = 0;
  stage.addEventListener("pointerdown", (e) => {
    if (e.target.closest(".panel, #player")) return;
    if (!pointers.size) moved = 0;
    pointers.set(e.pointerId, [e.clientX, e.clientY]);
  });
  window.addEventListener("pointermove", (e) => {
    const old = pointers.get(e.pointerId);
    if (!old) return;
    const other = [...pointers].find(([id]) => id !== e.pointerId);
    const now = [e.clientX, e.clientY];
    moved += Math.hypot(now[0] - old[0], now[1] - old[1]);
    if (other) {
      const o = other[1], r = stage.getBoundingClientRect();
      const d0 = Math.hypot(old[0] - o[0], old[1] - o[1]), d1 = Math.hypot(now[0] - o[0], now[1] - o[1]);
      view.x += (now[0] - old[0]) / 2;
      view.y += (now[1] - old[1]) / 2;
      if (d0) zoom(d1 / d0, (now[0] + o[0]) / 2 - r.left, (now[1] + o[1]) / 2 - r.top);
    } else if (moved > 4) {
      stage.classList.add("dragging");
      view.x += now[0] - old[0];
      view.y += now[1] - old[1];
      apply();
    }
    pointers.set(e.pointerId, now);
  });
  const release = (e) => { pointers.delete(e.pointerId); stage.classList.remove("dragging"); };
  window.addEventListener("pointerup", release);
  window.addEventListener("pointercancel", release);
  // a drag that ends on a box must not count as a click
  stage.addEventListener("click", (e) => { if (moved > 6 && e.detail) { e.stopPropagation(); e.preventDefault(); } moved = 0; }, true);
  stage.addEventListener("wheel", (e) => {
    if (e.target.closest(".panel, #player")) return;
    e.preventDefault();
    const r = stage.getBoundingClientRect();
    zoom(Math.exp(-e.deltaY * (e.ctrlKey ? 0.01 : 0.0015)), e.clientX - r.left, e.clientY - r.top);
  }, { passive: false });
  // browsers scroll a clipped container to a focused child; the transform is the only camera
  stage.addEventListener("scroll", () => { stage.scrollLeft = 0; stage.scrollTop = 0; });
  $("zin").onclick = () => zoom(1.25);
  $("zout").onclick = () => zoom(0.8);
  $("fit").onclick = () => fit();

  /* detail and notes panels */
  function closeButton(fn) {
    const b = el("button", { type: "button", class: "close" }, "Close");
    b.onclick = fn;
    return b;
  }
  function select(id, remember) {
    if (remember) returnTo = id;
    closeNotes();
    selected = id;
    hover = null;
    if (shown(id) !== id) { open.add(parent[id]); delete only[parent[id]]; render(); }
    const n = M.nodes[id], p = $("detail");
    p.textContent = "";
    const title = el("h2", { id: "d-name", tabindex: "-1" }, n.name);
    p.append(closeButton(closeDetail), title, el("p", {}, n.oneLiner), el("h3", {}, "Tech"), el("p", {}, n.tech),
      el("h3", {}, "Source"), el("code", {}, n.source));
    [["Connects to", "a", "b"], ["Used by", "b", "a"]].forEach(([head, mine, other]) => {
      const list = M.edges.filter((e) => e[mine] === id);
      if (!list.length) return;
      const ul = el("ul", { class: "links" });
      list.forEach((e) => {
        const b = el("button", { type: "button", "data-link": e[other] }, M.nodes[e[other]].name);
        b.appendChild(el("small", {}, e.label));
        b.onclick = () => { select(e[other]); reveal(e[other], true); };
        const li = el("li");
        li.appendChild(b);
        ul.appendChild(li);
      });
      p.append(el("h3", {}, head), ul);
    });
    p.hidden = false;
    p.scrollTop = 0;
    paint();
    reveal(id);
    title.focus({ preventScroll: true });
  }
  function closeDetail() {
    if ($("detail").hidden) return;
    $("detail").hidden = true;
    selected = null;
    const back = returnTo && els[shown(returnTo)];
    if (back) back.focus({ preventScroll: true });
    hover = null;
    paint();
  }
  function closeNotes() {
    $("notes").hidden = true;
    $("notes-btn").setAttribute("aria-expanded", "false");
  }
  $("notes").append(closeButton(() => { closeNotes(); $("notes-btn").focus(); }), el("h2", {}, "Known gaps and doc drift"));
  Object.entries(M.notes).forEach(([head, items]) => {
    const ul = el("ul");
    items.forEach((t) => ul.appendChild(el("li", {}, t)));
    $("notes").append(el("h3", {}, head), ul);
  });
  $("notes-btn").onclick = () => {
    const show = $("notes").hidden;
    closeDetail();
    $("notes").hidden = !show;
    $("notes-btn").setAttribute("aria-expanded", String(show));
  };

  /* search */
  const q = $("q"), results = $("results");
  function matches() {
    const t = q.value.trim().toLowerCase();
    if (!t) return [];
    const all = Object.values(M.nodes);
    const byName = all.filter((n) => n.name.toLowerCase().includes(t));
    const other = all.filter((n) => !byName.includes(n) && `${n.id} ${n.tech} ${n.source}`.toLowerCase().includes(t));
    return byName.concat(other).slice(0, 8);
  }
  function go(id) {
    results.hidden = true;
    q.value = "";
    select(id, true);
    reveal(id, true);
    els[id].focus({ preventScroll: true });
    hover = null;
    paint();
  }
  q.addEventListener("input", () => {
    results.textContent = "";
    matches().forEach((n) => {
      const b = el("button", { type: "button", "data-result": n.id }, n.name);
      b.onclick = (e) => { e.stopPropagation(); go(n.id); };
      const li = el("li");
      li.appendChild(b);
      results.appendChild(li);
    });
    results.hidden = !results.children.length;
  });
  q.addEventListener("keydown", (e) => { if (e.key === "Enter" && matches()[0]) { e.preventDefault(); go(matches()[0].id); } });
  document.addEventListener("click", (e) => { if (!e.target.closest(".search")) results.hidden = true; });

  /* flows */
  M.flows.forEach((f) => $("flow").appendChild(el("option", { value: f.id }, f.title)));
  function stop() {
    clearTimeout(timer);
    timer = null;
    $("play").textContent = "Play";
  }
  function play() {
    if (step >= flow.steps.length - 1) show(0);
    $("play").textContent = "Pause";
    clearTimeout(timer);
    const tick = () => {
      show(step + 1);
      if (step < flow.steps.length - 1) timer = setTimeout(tick, flowMs()); else stop();
    };
    timer = setTimeout(tick, flowMs());
  }
  function show(i) {
    step = Math.min(flow.steps.length - 1, Math.max(0, i));
    const s = flow.steps[step];
    $("count").textContent = `Hop ${step + 1} of ${flow.steps.length}: ${M.nodes[s.node].name}`;
    $("caption").textContent = s.text;
    $("src").textContent = s.source;
    $("back").disabled = step === 0;
    $("next").disabled = step === flow.steps.length - 1;
    paint();
    reveal(s.node);
  }
  const restore = (set) => { open.clear(); set.forEach((g) => open.add(g)); };
  function startFlow(id) {
    closeDetail();
    closeNotes();
    stop();
    if (!openBefore) openBefore = new Set(open);
    flow = M.flows.find((f) => f.id === id);
    restore(openBefore);
    only = {};
    flow.steps.forEach((s) => {
      const g = parent[s.node];
      if (!g || openBefore.has(g)) return;
      open.add(g);
      only[g] = [...new Set([...(only[g] || []), s.node])];
    });
    hover = null;
    step = 0;
    $("player").hidden = false;
    render();
    show(0);
    // keep the whole map above the player where there is room, else follow the hops
    if (stage.clientWidth > 700) fit($("player").offsetHeight + 16); else reveal(flow.steps[0].node, true);
    play();
  }
  function clearFlow() {
    if (!flow) return;
    stop();
    flow = null;
    restore(openBefore);
    only = {};
    openBefore = null;
    $("player").hidden = true;
    $("flow").value = "";
    render();
    home();
  }
  $("flow").onchange = (e) => (e.target.value ? startFlow(e.target.value) : clearFlow());
  $("back").onclick = () => { stop(); show(step - 1); };
  $("next").onclick = () => { stop(); show(step + 1); };
  $("play").onclick = () => (timer ? stop() : play());
  $("clear").onclick = () => { clearFlow(); $("flow").focus(); };

  document.addEventListener("keydown", (e) => {
    if (e.key === "Escape") {
      if (!results.hidden) results.hidden = true;
      else if (!$("detail").hidden) closeDetail();
      else if (!$("notes").hidden) { closeNotes(); $("notes-btn").focus(); }
      else clearFlow();
    } else if (flow && !e.target.closest("input, select") && (e.key === "ArrowLeft" || e.key === "ArrowRight")) {
      e.preventDefault();
      stop();
      show(step + (e.key === "ArrowRight" ? 1 : -1));
    }
  });

  reduced.addEventListener("change", paint);
  window.addEventListener("resize", home);
  render();
  home();
})();
