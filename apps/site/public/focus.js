// The graphics drawn live, their images kept for browsers without WebGL. A
// shape's edge is blurred by how far it is from the point in focus, which
// drifts, and follows the pointer.
const shapes = {
  sun: {
    blur: 120,
    at: [2300, 700],
    range: [1180, 1820],
    edge: 'length(p - vec2(1050., 700.)) - 550.',
    color: 'sky((p - vec2(1050., 700.)) / 1100.)'
  },
  horizon: {
    blur: 90,
    at: [1300, 2400],
    range: [1780, 2360],
    edge: 'length(p - vec2(1300., 1530.)) - 1400.',
    color: 'sky((p - vec2(1300., 774.)) / 1288.)'
  },
  e: {
    blur: 80,
    at: [2200, 550],
    range: [1264, 2148],
    edge: 'max(length(p - vec2(400., 1025.)) - 820., join(-oval(p - vec2(400., 1025.), vec2(382., 428.)), 892. - p.y))',
    color: 'vec3(.09, .07, .114)'
  },
  d: {
    blur: 80,
    at: [650, 2000],
    range: [1318, 1978],
    edge: 'max(join(length(p - vec2(630., 741.)) - 659., 925. - p.x), 313. - length(p - vec2(620., 741.)))',
    color: 'vec3(1., .31, .078)'
  }
}

const vertex = 'attribute vec2 a; void main() { gl_Position = vec4(a, 0., 1.); }'

const fragment = shape => `
precision highp float;
uniform vec2 size, offset, focus, range;
uniform vec3 ground;
uniform float unit, blur, time;

vec3 sky(vec2 q) {
  float angle = .26 + .35 * sin(time * .23);
  float t = dot(q, vec2(sin(angle), cos(angle))) + .5;
  vec3 low = mix(vec3(1., .184, .42), vec3(1., .31, .078), smoothstep(0., .45, t));
  return mix(low, vec3(1., .69, .18), smoothstep(.45, 1., t));
}

float oval(vec2 p, vec2 r) {
  float k = length(p / r);
  return k * (k - 1.) / max(length(p / (r * r)), 1e-5);
}

// two shapes as one, their corner as soft as the blur
float haze;
float join(float a, float b) {
  float k = haze * 2. + 1.;
  float h = max(k - abs(a - b), 0.) / k;
  return min(a, b) - h * h * k * .25;
}

void main() {
  vec2 p = (vec2(gl_FragCoord.x, size.y - gl_FragCoord.y) - offset) * unit;
  float far = clamp((length(p - focus) - range.x) / (range.y - range.x), 0., 1.);
  haze = blur * pow(far, 1.8);
  float x = (${shape.edge}) / (haze + unit * .5) * .707;
  float cover = .5 - .5 * sign(x) * sqrt(1. - exp(-1.273 * x * x));
  float grain = fract(sin(dot(gl_FragCoord.xy, vec2(12.9898, 78.233))) * 43758.5453) - .5;
  gl_FragColor = vec4(mix(ground, ${shape.color}, cover) + grain / 160., 1.);
}`

const still = matchMedia('(prefers-reduced-motion: reduce)')

function start(img) {
  const shape = shapes[img.dataset.focus]
  const panel = img.parentNode
  const canvas = document.createElement('canvas')
  const gl = canvas.getContext('webgl', {antialias: false, alpha: false})
  if (!gl) return
  const program = gl.createProgram()
  for (const [type, source] of [
    [gl.VERTEX_SHADER, vertex],
    [gl.FRAGMENT_SHADER, fragment(shape)]
  ]) {
    const shader = gl.createShader(type)
    gl.shaderSource(shader, source)
    gl.compileShader(shader)
    gl.attachShader(program, shader)
  }
  gl.bindAttribLocation(program, 0, 'a')
  gl.linkProgram(program)
  if (!gl.getProgramParameter(program, gl.LINK_STATUS)) return
  gl.useProgram(program)
  gl.bindBuffer(gl.ARRAY_BUFFER, gl.createBuffer())
  gl.bufferData(
    gl.ARRAY_BUFFER,
    new Float32Array([-1, -1, 3, -1, -1, 3]),
    gl.STATIC_DRAW
  )
  gl.enableVertexAttribArray(0)
  gl.vertexAttribPointer(0, 2, gl.FLOAT, false, 0, 0)
  const at = name => gl.getUniformLocation(program, name)
  const ground = getComputedStyle(panel).backgroundColor.match(/[\d.]+/g)
  gl.uniform3f(at('ground'), ...ground.slice(0, 3).map(c => c / 255))
  const [size, offset, focus, range, unit, blur, time] =
    'size offset focus range unit blur time'.split(' ').map(at)

  // where the image is, so the shape lies where CSS put it
  let box
  function measure() {
    const ratio = Math.min(devicePixelRatio, 2)
    const width = +img.getAttribute('width')
    const height = +img.getAttribute('height')
    const scale = Math.max(img.offsetWidth / width, img.offsetHeight / height)
    const top = getComputedStyle(img).objectPosition.endsWith(' 0%')
    canvas.width = panel.clientWidth * ratio
    canvas.height = panel.clientHeight * ratio
    gl.viewport(0, 0, canvas.width, canvas.height)
    box = {
      ratio,
      scale,
      x: img.offsetLeft + (img.offsetWidth - width * scale) / 2,
      y: img.offsetTop + (top ? 0 : (img.offsetHeight - height * scale) / 2)
    }
  }

  let pointer = [...shape.at]
  let spot = pointer
  let pull = 0
  let over = false
  let began = 0
  let last = 0
  let frame = 0
  const mix = (a, b, t) => a + (b - a) * t

  function draw(now) {
    frame = 0
    began ||= now
    const step = 1 - Math.exp(-Math.min(now - last, 50) / 260)
    last = now
    pull = mix(pull, over ? 1 : 0, step * 0.6)
    spot = spot.map((v, i) => mix(v, pointer[i], step))
    const s = still.matches ? 0 : (now - began) / 1000
    const opening = still.matches ? 0 : Math.exp(-s * 1.7)
    const drift = Math.sin(s * 0.45) * 190
    gl.uniform2f(size, canvas.width, canvas.height)
    gl.uniform2f(offset, box.x * box.ratio, box.y * box.ratio)
    gl.uniform2f(
      focus,
      mix(shape.at[0] + Math.sin(s * 0.31) * 260, spot[0], pull),
      mix(shape.at[1] + Math.sin(s * 0.37) * 260, spot[1], pull)
    )
    gl.uniform2f(
      range,
      mix(shape.range[0] + drift, 120, pull) - opening * 1600,
      mix(shape.range[1] + drift, 1100, pull) - opening * 1600
    )
    gl.uniform1f(unit, 1 / (box.scale * box.ratio))
    gl.uniform1f(blur, shape.blur * (1 + opening))
    gl.uniform1f(time, s)
    gl.drawArrays(gl.TRIANGLES, 0, 3)
    if (seen && !still.matches) frame = requestAnimationFrame(draw)
  }

  let seen = false
  function wake() {
    if (seen && box && !frame) frame = requestAnimationFrame(draw)
  }

  panel.addEventListener('pointermove', event => {
    if (event.pointerType !== 'mouse' || still.matches) return
    const rect = panel.getBoundingClientRect()
    pointer = [
      (event.clientX - rect.left - box.x) / box.scale,
      (event.clientY - rect.top - box.y) / box.scale
    ]
    if (pull < 0.02) spot = pointer
    over = true
  })
  panel.addEventListener('pointerleave', () => (over = false))
  canvas.addEventListener('webglcontextlost', () => {
    canvas.remove()
    img.style.visibility = ''
  })
  img.style.visibility = 'hidden'
  img.after(canvas)
  new ResizeObserver(() => {
    measure()
    wake()
  }).observe(panel)
  new IntersectionObserver(([entry]) => {
    seen = entry.isIntersecting
    wake()
  }).observe(panel)
}

for (const img of document.querySelectorAll('[data-focus]')) start(img)
