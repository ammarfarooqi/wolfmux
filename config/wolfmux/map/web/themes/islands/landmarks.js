import * as THREE from '../../vendor/three.module.min.js'

const colors = {
  pine: '#d4ac6b', timber: '#74543f', shade: '#48484b', cream: '#f4dfac',
  stone: '#98a8ac', mortar: '#cbd3c8', sienna: '#b55239', brass: '#e4ae4b',
  teal: '#286f71', jade: '#558974', violet: '#665d8c', navy: '#374e61',
  leaf: '#7b9d58', darkLeaf: '#4a7755', glass: '#96d7d2', scarlet: '#dc634b',
}

export const islandKinds = Object.freeze({
  shipyard: 'Shipyard',
  workshop: 'Workshop',
  library: 'Library',
  watchtower: 'Watchtower',
  garden: 'Garden',
  'printing-house': 'Printing house',
  observatory: 'Observatory',
  harbour: 'Harbour',
})

const classKinds = {
  code: 'workshop', mechanical: 'shipyard', review: 'observatory', security: 'watchtower',
  writing: 'printing-house', reading: 'library', design: 'garden',
}
const nameKinds = [
  [/release|deploy|ship|build/, 'shipyard'],
  [/workshop|tool|fix|engine|maint/, 'workshop'],
  [/library|research|read|docs|archive/, 'library'],
  [/secure|security|watch|wake|monitor|guard/, 'watchtower'],
  [/garden|design|art|grow/, 'garden'],
  [/press|print|editor|write|letters/, 'printing-house'],
  [/observ|map|survey|review|scout/, 'observatory'],
]

export function islandKind({ name = '', classes = [], isHub = false } = {}) {
  const normalized = String(name).trim().toLowerCase()
  if (isHub || /^(hub|harbou?r)$/.test(normalized)) return 'harbour'
  const words = normalized.split(/[^a-z0-9]+/).filter(Boolean)
  const named = nameKinds.find(([pattern]) => words.some(word => word.search(pattern) === 0))
  if (named) return named[1]
  const totals = new Map()
  for (const taskClass of classes ?? []) {
    const kind = classKinds[taskClass]
    if (kind) totals.set(kind, (totals.get(kind) ?? 0) + 1)
  }
  if (totals.size) return [...totals].sort((a, b) => b[1] - a[1])[0][0]
  let hash = 2166136261
  for (const letter of normalized) hash = Math.imul(hash ^ letter.codePointAt(0), 16777619)
  const keys = Object.keys(islandKinds).filter(key => key !== 'harbour')
  return keys[(hash >>> 0) % keys.length]
}

const material = new THREE.MeshStandardMaterial({ vertexColors: true, roughness: .86 })
material.userData.shared = true

function solid(parts, geometry, color, x, y, z, rx = 0, ry = 0, rz = 0) {
  const transform = new THREE.Matrix4().compose(
    new THREE.Vector3(x, y, z),
    new THREE.Quaternion().setFromEuler(new THREE.Euler(rx, ry, rz)),
    new THREE.Vector3(1, 1, 1),
  )
  const flat = geometry.index ? geometry.toNonIndexed() : geometry
  if (flat !== geometry) geometry.dispose()
  flat.applyMatrix4(transform)
  parts.push({geometry: flat, color: new THREE.Color(colors[color] ?? color)})
}

function box(parts, x, y, z, w, h, d, color, rx = 0, ry = 0, rz = 0) {
  solid(parts, new THREE.BoxGeometry(w, h, d), color, x, y, z, rx, ry, rz)
}

function cylinder(parts, x, y, z, top, base, height, color, segments = 8, rx = 0, ry = 0, rz = 0) {
  solid(parts, new THREE.CylinderGeometry(top, base, height, segments), color, x, y, z, rx, ry, rz)
}

function crystal(parts, x, y, z, radius, color, sx = 1, sy = 1, sz = 1) {
  const geometry = new THREE.IcosahedronGeometry(radius, 0)
  geometry.scale(sx, sy, sz)
  solid(parts, geometry, color, x, y, z)
}

function roof(parts, x, y, z, w, h, d, color) {
  const triangle = new THREE.Shape()
  triangle.moveTo(-w / 2, 0)
  triangle.lineTo(w / 2, 0)
  triangle.lineTo(0, h)
  triangle.closePath()
  solid(parts, new THREE.ExtrudeGeometry(triangle, {depth: d, bevelEnabled: false}), color, x, y, z - d / 2)
}

function rod(parts, start, end, radius, color) {
  const a = new THREE.Vector3(...start)
  const b = new THREE.Vector3(...end)
  const direction = b.clone().sub(a)
  const geometry = new THREE.CylinderGeometry(radius, radius, direction.length(), 6)
  const quaternion = new THREE.Quaternion().setFromUnitVectors(new THREE.Vector3(0, 1, 0), direction.normalize())
  geometry.applyQuaternion(quaternion)
  solid(parts, geometry, color, ...a.lerp(b, .5))
}

function merged(parts) {
  const positions = []
  const normals = []
  const shades = []
  for (const {geometry, color} of parts) {
    const pos = geometry.getAttribute('position')
    const norm = geometry.getAttribute('normal')
    for (let index = 0; index < pos.count; index++) {
      positions.push(pos.getX(index), pos.getY(index), pos.getZ(index))
      normals.push(norm.getX(index), norm.getY(index), norm.getZ(index))
      shades.push(color.r, color.g, color.b)
    }
    geometry.dispose()
  }
  const geometry = new THREE.BufferGeometry()
  geometry.setAttribute('position', new THREE.Float32BufferAttribute(positions, 3))
  geometry.setAttribute('normal', new THREE.Float32BufferAttribute(normals, 3))
  geometry.setAttribute('color', new THREE.Float32BufferAttribute(shades, 3))
  geometry.computeBoundingSphere()
  const mesh = new THREE.Mesh(geometry, material)
  mesh.castShadow = true
  mesh.receiveShadow = true
  return mesh
}

function groupWith(parts) {
  const group = new THREE.Group()
  if (parts.length) group.add(merged(parts))
  return group
}

function windows(parts, positions, y, z, color = 'glass') {
  for (const x of positions) {
    box(parts, x, y, z, .64, .74, .10, 'timber')
    box(parts, x, y, z + .06, .46, .56, .036, color)
    box(parts, x, y, z + .088, .048, .58, .02, 'cream')
  }
}

function crate(parts, x, y, z, color = 'pine', size = .58) {
  box(parts, x, y, z, size, size * .73, size * .89, color)
  box(parts, x, y + size * .22, z + size * .46, size * .93, size * .12, size * .065, 'timber')
  box(parts, x, y - size * .22, z + size * .46, size * .93, size * .12, size * .065, 'timber')
  box(parts, x, y, z + size * .50, size * .23, size * .125, .023, 'cream')
}

function platform(parts, width, depth, color = 'stone') {
  box(parts, 0, .105, 0, width, .21, depth, color)
  box(parts, 0, .23, 0, width - .20, .065, depth - .19, 'mortar')
}

function shipyard(parts) {
  platform(parts, 4.9, 3.6, 'teal')
  for (const x of [-1.87, 1.87]) {
    box(parts, x, 1.86, 0, .28, 3.25, .35, 'timber')
    rod(parts, [x, .37, 1.40], [x, 2.02, 0], .09, 'pine')
    rod(parts, [x, .37, -1.31], [x, 2.02, 0], .09, 'pine')
  }
  box(parts, 0, 3.45, 0, 4.42, .30, .42, 'brass')
  box(parts, -.1, 3.23, 0, .68, .27, .5, 'navy')
  crystal(parts, 0, .80, .28, 1, 'teal', 1.72, .54, .81)
  crystal(parts, 0, 1.12, .28, 1, 'cream', 1.48, .22, .65)
  crate(parts, 1.65, .50, .86, 'pine')
  const pendant = []
  box(pendant, 0, -.72, 0, .055, 1.44, .055, 'shade')
  cylinder(pendant, 0, -1.43, 0, .13, .16, .23, 'brass', 6)
  const moving = groupWith(pendant)
  moving.position.set(-.1, 3.17, 0)
  return {moving, update: (time, busy) => {
    moving.rotation.z = Math.sin(time * 1.5) * .34 * busy
    moving.position.y = 3.17 + Math.sin(time * 1.5) * .25 * busy
  }}
}

function workshop(parts) {
  platform(parts, 4.45, 3.35)
  box(parts, -.48, 1.20, 0, 3.05, 1.96, 2.51, 'cream')
  roof(parts, -.48, 2.15, 0, 3.44, .95, 2.80, 'sienna')
  box(parts, -1.43, 2.72, -.42, .45, 2.05, .51, 'sienna')
  box(parts, -1.43, 3.76, -.42, .62, .16, .67, 'timber')
  box(parts, -.79, 1.02, 1.28, 1.05, 1.51, .12, 'shade')
  box(parts, -.79, .74, 1.37, .69, .92, .06, 'brass')
  windows(parts, [.46], 1.42, 1.27)
  cylinder(parts, 1.45, 1.30, 1.50, .21, .21, .54, 'timber', 8, Math.PI / 2)
  const wheel = []
  cylinder(wheel, 0, 0, 0, .64, .64, .17, 'navy', 12, Math.PI / 2)
  for (let index = 0; index < 10; index++) {
    const angle = index * Math.PI / 5
    box(wheel, Math.cos(angle) * .62, Math.sin(angle) * .62, 0, .26, .18, .22, 'brass', 0, 0, angle)
  }
  cylinder(wheel, 0, 0, .12, .29, .29, .11, 'brass', 8, Math.PI / 2)
  const moving = groupWith(wheel)
  moving.position.set(1.45, 1.30, 1.79)
  const animated = new THREE.Group()
  animated.add(moving)
  const smoke = Array.from({length: 3}, (_, index) => {
    const parts = []
    crystal(parts, 0, 0, 0, .19 + index * .018, index === 2 ? 'mortar' : 'stone', 1.09, .77, 1)
    const puff = merged(parts)
    puff.castShadow = false
    animated.add(puff)
    return puff
  })
  return {moving: animated, update: (time, busy) => {
    moving.rotation.z = time * .85 * busy
    smoke.forEach((puff, index) => {
      const progress = (time * .83 + index / smoke.length) % 1
      puff.visible = busy > .02
      puff.position.set(-1.43 - progress * .59, 3.83 + progress * .86, -.42 + progress * .18)
      puff.scale.setScalar(Math.sqrt(busy) * (.59 + progress * .69))
    })
  }}
}

function library(parts) {
  platform(parts, 4.6, 3.65)
  box(parts, 0, 1.50, -.22, 3.8, 2.48, 2.52, 'navy')
  roof(parts, 0, 2.72, -.23, 4.35, 1.05, 2.93, 'teal')
  box(parts, 0, .35, .95, 4.2, .21, 1.35, 'mortar')
  box(parts, 0, 2.36, 1.18, 4.32, .24, .47, 'cream')
  windows(parts, [-1.17, 1.17], 1.57, 1.04)
  box(parts, 0, 1.1, 1.08, .94, 1.58, .15, 'timber')
  for (const x of [-1.82, -.60, .60, 1.82]) cylinder(parts, x, 1.42, 1.46, .10, .13, 1.85, 'cream')
  for (let index = 0; index < 3; index++) {
    box(parts, 0, .15 + index * .085, 1.75 - index * .17, 1.95, .11, .38, 'stone')
  }
  return pageTurn(.01, 2.61, 1.30)
}

function pageTurn(x, y, z) {
  const pages = []
  box(pages, 0, -.028, -.025, .95, .063, .56, 'sienna')
  box(pages, -.237, .06, 0, .45, .055, .53, 'cream', 0, 0, -.22)
  box(pages, .237, .06, 0, .45, .055, .53, 'cream', 0, 0, .22)
  for (const dx of [-.25, .25]) for (const dz of [-.10, 0, .10]) {
    box(pages, dx, .099, dz, .22, .013, .017, 'timber')
  }
  const moving = groupWith(pages)
  moving.position.set(x, y, z)
  return {moving, update: (time, busy) => {
    moving.position.y = y + busy * Math.sin(time * 1.4) * .24
    moving.rotation.x = busy * Math.sin(time * 1.4) * -.44
    moving.rotation.y = Math.sin(time * 1.4) * .26 * busy
  }}
}

function watchtower(parts) {
  platform(parts, 3.8, 3.5)
  cylinder(parts, 0, 1.89, 0, .96, 1.19, 3.32, 'stone', 8, 0, Math.PI / 8)
  cylinder(parts, 0, 3.58, 0, 1.25, 1.03, .35, 'mortar', 8, 0, Math.PI / 8)
  cylinder(parts, 0, 3.78, 0, 1.18, 1.18, .22, 'navy', 8, 0, Math.PI / 8)
  for (let index = 0; index < 8; index++) {
    const angle = index * Math.PI / 4
    box(parts, Math.cos(angle) * 1.04, 4.04, Math.sin(angle) * 1.04, .44, .46, .39, 'stone', 0, -angle)
  }
  for (const y of [1.2, 2.35, 3.05]) box(parts, .21, y, 1.015, .17, .42, .10, 'shade')
  box(parts, -.35, .63, 1.08, .55, .82, .18, 'timber')
  return pennant(.42, 4.03, -.29, 'scarlet', .71)
}

function pennant(x, y, z, color, height) {
  const flag = []
  box(flag, 0, height / 2, 0, .065, height, .065, 'timber')
  const cloth = new THREE.BufferGeometry()
  cloth.setAttribute('position', new THREE.Float32BufferAttribute([
    0, height * .48, .04, 0, height * .96, .04, .68, height * .80, .04,
    0, height * .96, .02, 0, height * .48, .02, .68, height * .80, .02,
  ], 3))
  cloth.computeVertexNormals()
  solid(flag, cloth, color, 0, 0, 0)
  const moving = groupWith(flag)
  moving.position.set(x, y, z)
  return {moving, update: (time, busy) => { moving.rotation.y = .46 + Math.sin(time * 2.7) * busy * .92 }}
}

function garden(parts) {
  platform(parts, 4.8, 3.55, 'darkLeaf')
  for (const x of [-1.65, 1.65]) {
    box(parts, x, 1.32, -.49, .21, 2.23, .21, 'timber')
    box(parts, x, 2.29, -.49, .22, .12, 2.58, 'pine')
    crystal(parts, x, 1.78, -.55, .72, 'leaf', .72, 1.18, 1)
  }
  for (let index = 0; index < 8; index++) {
    const angle = index / 8 * Math.PI
    const start = [(Math.cos(angle) * 1.42), 2.19 + Math.sin(angle) * 1.38, -.51]
    const endAngle = (index + 1) / 8 * Math.PI
    const end = [(Math.cos(endAngle) * 1.42), 2.19 + Math.sin(endAngle) * 1.38, -.51]
    rod(parts, start, end, .13, 'pine')
    crystal(parts, ...start, .28, index % 2 ? 'darkLeaf' : 'leaf')
  }
  for (const [x, z, color] of [[-1.8, 1.02, 'sienna'], [.9, .87, 'brass'], [1.78, 1.07, 'violet']]) {
    cylinder(parts, x, .46, z, .35, .26, .32, 'timber', 7)
    crystal(parts, x, .83, z, .44, 'leaf', .68, 1, .65)
    crystal(parts, x, 1.13, z, .21, color, 1.09, .67, 1.05)
  }
  const blooms = []
  crystal(blooms, 0, .88, 0, .35, 'sienna', 1, .6, 1)
  crystal(blooms, 0, .97, 0, .18, 'brass', 1, .66, 1)
  const butterfly = []
  for (const side of [-1, 1]) {
    crystal(butterfly, .17 * side, .06, 0, .24, 'brass', 1, .19, .92)
    crystal(butterfly, .13 * side, .05, -.20, .14, 'sienna', 1, .20, .84)
  }
  crystal(butterfly, 0, 0, -.05, .11, 'navy', .36, .43, 1.44)
  const moving = new THREE.Group()
  const flower = merged(blooms)
  flower.position.set(-.52, .28, .9)
  const visitor = merged(butterfly)
  visitor.castShadow = false
  moving.add(flower, visitor)
  return {moving, update: (time, busy) => {
    flower.rotation.z = Math.sin(time * 2.15) * busy * .13
    visitor.visible = busy > .02
    visitor.position.set(Math.cos(time * 2.1) * .75, 2.17 + Math.sin(time * 4) * .23, .25 + Math.sin(time * 2.1) * .60)
    visitor.rotation.set(.23, time * 2.1, Math.sin(time * 10) * .37)
    visitor.scale.setScalar(.45 + busy * .55)
  }}
}

function printing(parts) {
  platform(parts, 4.9, 3.6, 'violet')
  box(parts, -.58, 1.33, -.28, 2.79, 2.22, 2.56, 'cream')
  roof(parts, -.58, 2.43, -.28, 3.16, .98, 2.84, 'violet')
  windows(parts, [-1.27, .09], 1.66, 1.02, 'brass')
  box(parts, 1.44, 1.34, .03, 1.17, 2.2, 1.72, 'sienna')
  roof(parts, 1.44, 2.43, .03, 1.47, .63, 1.94, 'timber')
  box(parts, 0, .72, 1.39, 2.86, .15, 1.15, 'timber')
  box(parts, 0, 1.39, 1.39, 2.59, .22, .76, 'navy')
  for (const x of [-1.06, 1.06]) box(parts, x, 1.04, 1.43, .18, 1.55, .32, 'navy')
  box(parts, 0, .84, 1.83, 1.15, .10, .56, 'cream')
  const piston = []
  cylinder(piston, 0, .29, 0, .085, .085, .55, 'brass')
  box(piston, 0, 0, 0, .95, .185, .54, 'sienna')
  const moving = groupWith(piston)
  moving.position.set(0, 1.17, 1.47)
  return {moving, update: (time, busy) => { moving.position.y = 1.17 - (.5 - .5 * Math.cos(time * 5)) * busy * .27 }}
}

function observatory(parts) {
  platform(parts, 4.6, 3.75)
  cylinder(parts, 0, 1.14, 0, 1.46, 1.55, 1.82, 'cream', 12)
  cylinder(parts, 0, 1.94, 0, 1.58, 1.58, .19, 'brass', 12)
  solid(parts, new THREE.SphereGeometry(1.58, 12, 5, 0, Math.PI * 2, 0, Math.PI / 2), 'violet', 0, 2, 0)
  windows(parts, [-.72, .64], 1.37, 1.37)
  const telescope = []
  const rotation = -Math.PI / 2 - .59
  cylinder(telescope, 0, .22, .35, .27, .18, 1.26, 'navy', 10, rotation)
  cylinder(telescope, 0, .54, .83, .34, .34, .26, 'brass', 10, rotation)
  cylinder(telescope, 0, .64, .95, .27, .27, .07, 'glass', 10, rotation)
  const moving = groupWith(telescope)
  moving.position.set(0, 2.94, .55)
  return {moving, update: (time, busy) => { moving.rotation.y = -.40 + Math.sin(time * 1.15) * .48 * busy }}
}

function harbour(parts) {
  platform(parts, 4.7, 3.36, 'stone')
  for (let index = 0; index < 7; index++) {
    box(parts, -.85 + index * .28, .31, .29, .24, .135, 2.78, index % 2 ? 'pine' : 'timber')
  }
  for (const x of [-1.0, 1.02]) for (const z of [-1.0, 1.46]) {
    cylinder(parts, x, .52, z, .15, .15, .72, 'timber')
    cylinder(parts, x, .86, z, .17, .17, .11, 'cream')
  }
  crate(parts, 1.38, .55, -.5, 'pine', .65)
  crate(parts, 1.52, .47, .37, 'teal', .46)
  return pennant(-1.39, .34, -.82, 'sienna', 1.94)
}

const builders = {shipyard, workshop, library, watchtower, garden, 'printing-house': printing, observatory, harbour}

export function createLandmark(kind, {busy = 0} = {}) {
  const parts = []
  const activity = (builders[kind] ?? workshop)(parts)
  const group = groupWith(parts)
  group.add(activity.moving)
  group.userData.update = (seconds, share = busy) => activity.update(seconds, THREE.MathUtils.clamp(share, 0, 1))
  group.userData.update(0, busy)
  return group
}

const columns = [
  ['open', 'Open', 'stone'],
  ['inProgress', 'In progress', 'teal'],
  ['blocked', 'Blocked', 'scarlet'],
  ['review', 'Review', 'violet'],
  ['doneToday', 'Done today', 'brass'],
]
const whole = value => Number.isFinite(value) ? Math.max(0, Math.trunc(value)) : null

export function createNoticeBoard() {
  const parts = []
  for (const x of [-2.06, 2.06]) box(parts, x, 1.26, 0, .17, 2.52, .26, 'timber')
  box(parts, 0, 1.54, .02, 4.27, 1.59, .18, 'cream')
  box(parts, 0, 2.43, -.04, 4.56, .21, .57, 'jade', -.14)
  box(parts, 0, .74, .12, 4.27, .13, .26, 'timber')
  const group = groupWith(parts)
  group.userData.labelAnchor = new THREE.Vector3(0, 1.9, .18)
  group.userData.columnAnchors = Object.fromEntries(columns.map(([key], index) => [
    key, new THREE.Vector3((index - 2) * .81, 1.53, .17),
  ]))
  let marks
  group.userData.set = (counts = {}) => {
    const normalized = Object.fromEntries(columns.map(([key]) => [key, whole(counts?.[key])]))
    if (marks && columns.every(([key]) => normalized[key] === group.userData.counts[key])) return
    if (marks) {
      group.remove(marks)
      marks.geometry.dispose()
    }
    const pins = []
    group.userData.counts = normalized
    columns.forEach(([key, , color], index) => {
      const count = normalized[key] ?? 0
      const x = (index - 2) * .81
      box(pins, x, 2.05, .132, .66, .16, .045, color)
      for (let pin = 0; pin < Math.min(count, 12); pin++) {
        cylinder(pins, x + (pin % 4 - 1.5) * .15, 1.30 - Math.floor(pin / 4) * .17, .155, .058, .058, .092, color, 6, Math.PI / 2)
      }
    })
    marks = merged(pins)
    group.add(marks)
  }
  group.userData.set()
  return group
}

export function createDonePile() {
  const parts = []
  for (const x of [-1.53, 0, 1.53]) box(parts, x, .075, 0, .14, .15, 2.23, 'timber')
  for (const z of [-.89, -.45, 0, .45, .89]) box(parts, 0, .185, z, 3.55, .12, .33, 'pine')
  const group = groupWith(parts)
  let stack
  let previous
  group.userData.set = value => {
    const count = Math.min(60, whole(value) ?? 0)
    if (count === previous) return
    previous = count
    if (stack) {
      group.remove(stack)
      stack.geometry.dispose()
      stack = undefined
    }
    const crates = []
    for (let index = 0; index < count; index++) {
      const slot = index % 15
      const level = Math.floor(index / 15)
      crate(crates, (slot % 5 - 2) * .65, .43 + level * .408, (.88 - Math.floor(slot / 5) * .69), index % 4 === 0 ? 'teal' : 'pine', .56)
    }
    if (crates.length) {
      stack = merged(crates)
      group.add(stack)
    }
  }
  return group
}

export function createLighthouse() {
  const parts = []
  cylinder(parts, 0, .26, 0, 1.49, 1.66, .52, 'stone', 10)
  cylinder(parts, 0, .62, 0, 1.18, 1.42, .31, 'cream', 10)
  cylinder(parts, 0, 1.45, 0, .85, 1.09, 1.44, 'cream', 10)
  cylinder(parts, 0, 2.42, 0, .77, .85, .54, 'sienna', 10)
  cylinder(parts, 0, 3.07, 0, .68, .77, .79, 'cream', 10)
  cylinder(parts, 0, 3.58, 0, .97, .71, .25, 'brass', 10)
  cylinder(parts, 0, 3.79, 0, .94, .94, .19, 'sienna', 10)
  cylinder(parts, 0, 4.69, 0, .12, .91, .66, 'sienna', 10)
  cylinder(parts, 0, 5.06, 0, .032, .10, .22, 'shade', 8)
  box(parts, 0, 1.04, 1.04, .43, .67, .13, 'teal')
  box(parts, .21, 3.01, .73, .18, .25, .08, 'teal')
  const cage = []
  for (let index = 0; index < 10; index++) {
    const angle = index * Math.PI / 5
    box(cage, Math.cos(angle) * .69, 4.18, Math.sin(angle) * .69, .052, .69, .052, 'teal')
  }
  const group = groupWith(parts)
  const lensMaterial = new THREE.MeshStandardMaterial({color: '#809a90', emissive: '#ffbf50', emissiveIntensity: 0, roughness: .35})
  const lens = new THREE.Mesh(new THREE.CylinderGeometry(.66, .66, .57, 10), lensMaterial)
  lens.position.y = 4.16
  group.add(lens, merged(cage))
  const lantern = new THREE.Group()
  lantern.position.y = 4.16
  const beamMaterial = new THREE.MeshBasicMaterial({
    color: '#ffd060', transparent: true, opacity: .30, depthWrite: false, side: THREE.DoubleSide,
  })
  for (const sign of [-1, 1]) {
    const beam = new THREE.Mesh(new THREE.ConeGeometry(.53, 3.52, 7, 1, true), beamMaterial)
    beam.position.z = sign * 1.84
    beam.rotation.x = -sign * Math.PI / 2
    lantern.add(beam)
  }
  group.add(lantern)
  group.userData.set = value => {
    const lit = whole(value) > 0
    lensMaterial.color.set(lit ? '#fff3ac' : '#809a90')
    lensMaterial.emissiveIntensity = lit ? 2 : 0
    lantern.visible = lit
  }
  group.userData.update = seconds => { lantern.rotation.y = .78 + seconds * .71 }
  group.userData.set(0)
  return group
}

export function createCourier({ kind = 'message' } = {}) {
  const parts = []
  let update
  switch (kind) {
    case 'task': {
      crate(parts, 0, -.12, 0, 'sienna', 1.2)
      box(parts, 0, .33, 0, .18, .08, 1.15, 'brass')
      box(parts, 0, .62, 0, 2.56, .17, .55, 'teal')
      cylinder(parts, 0, .49, .64, .18, .35, .46, 'cream', 8, Math.PI / 2)
      break
    }
    case 'report': {
      crystal(parts, 0, 0, 0, .66, 'teal', .57, .62, 1.10)
      crystal(parts, 0, .18, .51, .28, 'cream')
      cylinder(parts, 0, .16, .79, 0, .125, .27, 'brass', 6, Math.PI / 2)
      crystal(parts, 0, .07, -.67, .43, 'navy', .62, .23, 1)
      cylinder(parts, 0, -.22, .32, .16, .16, .98, 'cream', 9, 0, 0, Math.PI / 2)
      cylinder(parts, 0, -.22, .32, .18, .18, .25, 'sienna', 9, 0, 0, Math.PI / 2)
      break
    }
    default: {
      const wingGeometry = new THREE.BufferGeometry()
      wingGeometry.setAttribute('position', new THREE.Float32BufferAttribute([
        0, -.19, -1.10, 1.38, -.04, -.83, 0, .26, 1.22,
        -1.38, -.04, -.83, 0, -.19, -1.10, 0, .26, 1.22,
        0, -.19, -1.10, 0, .26, 1.22, 1.38, -.04, -.83,
        0, .26, 1.22, 0, -.19, -1.10, -1.38, -.04, -.83,
      ], 3))
      wingGeometry.computeVertexNormals()
      solid(parts, wingGeometry, 'cream', 0, 0, 0)
      rod(parts, [0, -.169, -1.04], [0, .264, 1.15], .036, 'brass')
      box(parts, .16, -.036, -.65, .23, .044, .25, 'sienna', .18, 0, -.08)
    }
  }
  const group = groupWith(parts)
  const silhouette = group.children[0]
  if (kind === 'report') {
    const wings = []
    for (const side of [-1, 1]) {
      const wing = []
      crystal(wing, .49 * side, 0, -.09, .67, 'brass', 1.22, .16, .62)
      crystal(wing, .98 * side, -.026, -.20, .35, 'sienna', 1.25, .13, .63)
      const pivot = groupWith(wing)
      pivot.position.x = side * .16
      group.add(pivot)
      wings.push(pivot)
    }
    update = seconds => wings.forEach((pivot, index) => { pivot.rotation.z = (index === 0 ? -1 : 1) * Math.sin(seconds * 15) * .54 })
  } else {
    update = seconds => { silhouette.rotation.z = Math.sin(seconds * 5) * .075 }
  }
  group.userData.update = update
  return group
}

export function createCelebration() {
  const group = new THREE.Group()
  const particles = Array.from({length: 10}, (_, index) => {
    const shape = []
    crystal(shape, 0, 0, 0, .15, ['brass', 'scarlet', 'teal'][index % 3], .78, 1, .78)
    const particle = merged(shape)
    particle.castShadow = false
    group.add(particle)
    return particle
  })
  group.visible = false
  group.userData.play = seconds => {
    const time = THREE.MathUtils.clamp(seconds, 0, 1)
    group.visible = time < 1
    particles.forEach((particle, index) => {
      const angle = index * 2.399
      const radius = (.68 + index * .062) * time
      particle.position.set(Math.cos(angle) * radius, Math.sin(time * Math.PI) * (1.5 + index * .08), Math.sin(angle) * radius)
      particle.rotation.set(time * 7, time * 4 + angle, time * 6)
      particle.scale.setScalar(1 - time * .75)
    })
    return time >= 1
  }
  return group
}
