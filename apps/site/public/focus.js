// One circle behind the whole page, drawn as it scrolls: a sun that comes up
// under the intro, at night the horizon, then all there is, until a hole lets
// the sky back in. With WebGL, or WebGPU where there is none (Helder); without
// either the sections keep their own colours.
const vertex = 'attribute vec2 a; void main() { gl_Position = vec4(a, 0., 1.); }'

const fragment = `
precision highp float;
uniform vec4 u[4];
#define size u[0].xy
#define ratio u[0].z
#define haze u[0].w
#define sun u[1].xyz
#define night u[1].w
#define letter u[2].xyz
#define full u[2].w
#define hole u[3].xyz
#define time u[3].w

const vec3 lilac = vec3(.945, .918, 1.);
const vec3 dusk = vec3(.42, .16, .40);
const vec3 ink = vec3(.09, .07, .114);
const vec3 pink = vec3(1., .184, .42);
const vec3 orange = vec3(1., .31, .078);
const vec3 amber = vec3(1., .69, .18);

// how much of a point an edge at that distance covers, blurred so far
float cover(float edge, float blur) {
  float x = edge / (blur + .5 / ratio) * .707;
  return .5 - .5 * sign(x) * sqrt(1. - exp(-1.273 * x * x));
}

float oval(vec2 p, vec2 r) {
  float k = length(p / r);
  return k * (k - 1.) / max(length(p / (r * r)), 1e-5);
}

// two shapes as one, their corner as soft as k
float join(float a, float b, float k) {
  float h = max(k - abs(a - b), 0.) / k;
  return min(a, b) - h * h * k * .25;
}

float meet(float a, float b, float k) {
  return -join(-a, -b, k);
}

// the logo's e, its radius 1
float e(vec2 p, float blur) {
  float inner = oval(p, vec2(.478, .522));
  float eye = meet(inner, p.y + .174, blur * 2.5 + .002);
  float mouth = max(.174 - p.y, min(inner, (p.y - .348 - .976 * (p.x - .357)) / 1.397));
  return max(max(length(p) - 1., -eye), -mouth);
}

void main() {
  vec2 p = vec2(gl_FragCoord.x, size.y - gl_FragCoord.y) / ratio;
  vec3 color = mix(mix(vec3(1.), dusk, smoothstep(0., .5, night)), ink, smoothstep(.4, 1., night));

  // sharp to the right, and as the horizon to its sides
  vec2 q = (p - sun.xy) / sun.z;
  float far = mix(smoothstep(.45, -1., q.x), .55 + .25 * sin(time * .4), night);
  float angle = mix(.26 + .3 * sin(time * .23), .12 * sin(time * .2), night);
  float t = mix(
    dot(q, vec2(sin(angle), cos(angle))) * .5 + .5,
    (p.y - sun.y + sun.z) / (size.y / ratio) * .85 + q.x * sin(angle),
    night
  );
  vec3 sky = mix(mix(pink, orange, smoothstep(0., .45, t)), amber, smoothstep(.45, 1., t));
  sky = mix(sky, orange, full);
  color = mix(color, sky, cover(length(p - sun.xy) - sun.z, haze * far + haze * .02));

  q = (p - letter.xy) / letter.z;
  far = smoothstep(.5 + .25 * sin(time * .4), -1.1, q.x);
  float blur = haze * .6 * far;
  color = mix(color, ink, cover(e(q, blur / letter.z) * letter.z, blur));

  q = (p - hole.xy) / hole.z;
  far = smoothstep(.5 + .25 * sin(time * .4), -1.1, q.y);
  color = mix(color, lilac, cover(length(p - hole.xy) - hole.z, haze * .7 * far));

  float grain = fract(sin(dot(gl_FragCoord.xy, vec2(12.9898, 78.233))) * 43758.5453) - .5;
  gl_FragColor = vec4(color + grain / 160., 1.);
}`

// the same in WGSL (its smoothsteps from low to high, its types written out:
// Helder's translator infers few)
const wgsl = `
struct Scene {
  size: vec2f,
  ratio: f32,
  haze: f32,
  sun: vec3f,
  night: f32,
  letter: vec3f,
  full: f32,
  hole: vec3f,
  time: f32,
}
@group(0) @binding(0) var<uniform> u: Scene;

const lilac: vec3f = vec3f(.945, .918, 1.);
const dusk: vec3f = vec3f(.42, .16, .40);
const ink: vec3f = vec3f(.09, .07, .114);
const pink: vec3f = vec3f(1., .184, .42);
const orange: vec3f = vec3f(1., .31, .078);
const amber: vec3f = vec3f(1., .69, .18);

fn cover(edge: f32, blur: f32, ratio: f32) -> f32 {
  let x: f32 = edge / (blur + .5 / ratio) * .707;
  return .5 - .5 * sign(x) * sqrt(1. - exp(-1.273 * x * x));
}

fn oval(p: vec2f, r: vec2f) -> f32 {
  let k: f32 = length(p / r);
  return k * (k - 1.) / max(length(p / (r * r)), 1e-5);
}

fn join(a: f32, b: f32, k: f32) -> f32 {
  let h: f32 = max(k - abs(a - b), 0.) / k;
  return min(a, b) - h * h * k * .25;
}

fn meet(a: f32, b: f32, k: f32) -> f32 {
  return -join(-a, -b, k);
}

fn e(p: vec2f, blur: f32) -> f32 {
  let k: f32 = blur * 2.5 + .02;
  let inner: f32 = oval(p, vec2f(.466, .522));
  let eye: f32 = meet(inner, p.y + .162, k);
  let mouth: f32 = meet(.202 - p.y, min(inner, (p.y - .202 - .857 * (p.x - .294)) / 1.317), .02);
  return meet(meet(length(p) - 1., -eye, .02), -mouth, .09);
}

@vertex fn corner(@builtin(vertex_index) i: u32) -> @builtin(position) vec4f {
  return vec4f(f32(i & 1u) * 4. - 1., f32(i >> 1u) * 4. - 1., 0., 1.);
}

@fragment fn draw(@builtin(position) at: vec4f) -> @location(0) vec4f {
  let p: vec2f = at.xy / u.ratio;
  var color: vec3f = mix(mix(lilac, dusk, smoothstep(0., .5, u.night)), ink, smoothstep(.4, 1., u.night));

  var q: vec2f = (p - u.sun.xy) / u.sun.z;
  var far: f32 = mix(1. - smoothstep(-1., .45, q.x), .55 + .25 * sin(u.time * .4), u.night);
  let angle: f32 = mix(.26 + .3 * sin(u.time * .23), .12 * sin(u.time * .2), u.night);
  let t: f32 = mix(
    dot(q, vec2f(sin(angle), cos(angle))) * .5 + .5,
    (p.y - u.sun.y + u.sun.z) / (u.size.y / u.ratio) * .85 + q.x * sin(angle),
    u.night
  );
  var sky: vec3f = mix(mix(pink, orange, smoothstep(0., .45, t)), amber, smoothstep(.45, 1., t));
  sky = mix(sky, orange, u.full);
  color = mix(color, sky, cover(length(p - u.sun.xy) - u.sun.z, u.haze * far + u.haze * .02, u.ratio));

  q = (p - u.letter.xy) / u.letter.z;
  far = 1. - smoothstep(-1.1, .5 + .25 * sin(u.time * .4), q.x);
  let blur: f32 = u.haze * .6 * far;
  color = mix(color, ink, cover(e(q, blur / u.letter.z) * u.letter.z, blur, u.ratio));

  q = (p - u.hole.xy) / u.hole.z;
  far = 1. - smoothstep(-1.1, .5 + .25 * sin(u.time * .4), q.y);
  color = mix(color, lilac, cover(length(p - u.hole.xy) - u.hole.z, u.haze * .7 * far, u.ratio));

  let grain: f32 = fract(sin(dot(at.xy, vec2f(12.9898, 78.233))) * 43758.5453) - .5;
  return vec4f(color + grain / 160., 1.);
}`

const mix = (a, b, t) => a + (b - a) * t
const ease = (from, to, x) => {
  const t = Math.min(Math.max((x - from) / (to - from), 0), 1)
  return t * t * (3 - 2 * t)
}

// each the function that draws a scene (the 16 numbers of u) on the canvas
function webgl(canvas, lost) {
  const gl = canvas.getContext('webgl', {antialias: false, alpha: false})
  if (!gl) return
  const program = gl.createProgram()
  for (const [type, source] of [
    [gl.VERTEX_SHADER, vertex],
    [gl.FRAGMENT_SHADER, fragment]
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
  const corners = new Float32Array([-1, -1, 3, -1, -1, 3])
  gl.bufferData(gl.ARRAY_BUFFER, corners, gl.STATIC_DRAW)
  gl.enableVertexAttribArray(0)
  gl.vertexAttribPointer(0, 2, gl.FLOAT, false, 0, 0)
  const at = gl.getUniformLocation(program, 'u')
  canvas.addEventListener('webglcontextlost', lost)
  return scene => {
    gl.viewport(0, 0, canvas.width, canvas.height)
    gl.uniform4fv(at, scene)
    gl.drawArrays(gl.TRIANGLES, 0, 3)
  }
}

async function webgpu(canvas, lost) {
  const adapter = await navigator.gpu?.requestAdapter()
  const device = await adapter?.requestDevice()
  const context = device && canvas.getContext('webgpu')
  if (!context) return
  const format = navigator.gpu.getPreferredCanvasFormat()
  context.configure({device, format})
  const module = device.createShaderModule({code: wgsl})
  const pipeline = await device.createRenderPipelineAsync({
    layout: 'auto',
    vertex: {module, entryPoint: 'corner'},
    fragment: {module, entryPoint: 'draw', targets: [{format}]}
  })
  const buffer = device.createBuffer({
    size: 64,
    usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST
  })
  const group = device.createBindGroup({
    layout: pipeline.getBindGroupLayout(0),
    entries: [{binding: 0, resource: {buffer}}]
  })
  device.lost.then(lost)
  return scene => {
    device.queue.writeBuffer(buffer, 0, scene)
    const encoder = device.createCommandEncoder()
    const view = context.getCurrentTexture().createView()
    const pass = encoder.beginRenderPass({
      colorAttachments: [{view, loadOp: 'clear', storeOp: 'store'}]
    })
    pass.setPipeline(pipeline)
    pass.setBindGroup(0, group)
    pass.draw(3)
    pass.end()
    device.queue.submit([encoder.finish()])
  }
}

async function start(page) {
  const canvas = document.createElement('canvas')
  const lost = () => {
    canvas.remove()
    delete page.dataset.live
  }
  const paint = webgl(canvas, lost) ?? (await webgpu(canvas, lost).catch(() => {}))
  if (!paint) return

  const scene = new Float32Array(16)
  const scenes = {}
  for (const el of document.querySelectorAll('[data-scene]'))
    scenes[el.dataset.scene] = el
  const still = matchMedia('(prefers-reduced-motion: reduce)')
  const top = name => scenes[name].getBoundingClientRect().top
  let began = 0
  let frame = 0

  function draw(now) {
    frame = 0
    began ||= now
    const w = canvas.clientWidth
    const h = canvas.clientHeight
    const ratio = Math.min(devicePixelRatio, 2)
    if (canvas.width !== Math.round(w * ratio) || canvas.height !== Math.round(h * ratio)) {
      canvas.width = Math.round(w * ratio)
      canvas.height = Math.round(h * ratio)
    }
    const phone = w <= 720
    const time = still.matches ? 0 : (now - began) / 1000
    const opening = still.matches ? 0 : Math.exp(-time * 1.8)
    const small = Math.min(w, h)

    const gone = 1 - top('browser') / h
    const set = ease(0.2, 1.1, gone)
    const full = ease(0, 0.75, 1 - top('build') / h)
    const wide = Math.max(w, h) * 0.95
    // (its radius and its highest point)
    let radius = wide * mix(phone ? 0.3 : 0.4, 1, set)
    let high = Math.max(top('browser') + h * 0.2, h * 0.2)
    const x = w * mix(phone ? 0.6 : 0.62, 0.5, set)
    radius = mix(radius, wide * 3, full)
    high = mix(high, -wide * 0.35, full)

    const page = scenes.build.getBoundingClientRect()
    const e = phone
      ? [w * 0.66, page.top + w * 0.5, w * 0.38]
      : [w * 0.74, page.top + page.height / 2, Math.min(h * 0.36, w * 0.22)]
    const rect = scenes.headless.getBoundingClientRect()
    const hole = [w / 2, rect.top + rect.height / 2, phone ? w * 0.62 : small * 0.44]
    const open = ease(0.1, 0.9, (h - top('end')) / scenes.end.offsetHeight)
    hole[0] = mix(hole[0], w / 2, open)
    hole[1] = mix(hole[1], h / 2, open)
    hole[2] = mix(hole[2], Math.hypot(w, h) * 0.9, open ** 1.5)

    const night = ease(0.7, 1.1, gone)
    const haze = small * 0.13 * (1 + opening * 1.5)
    scene.set([canvas.width, canvas.height, ratio, haze])
    scene.set([x, high + radius, radius, night], 4)
    scene.set([...e, full], 8)
    scene.set([...hole, time], 12)
    paint(scene)
    if (!still.matches) wake()
  }

  function wake() {
    frame ||= requestAnimationFrame(draw)
  }

  addEventListener('scroll', wake, {passive: true})
  addEventListener('resize', wake)
  page.dataset.live = ''
  page.prepend(canvas)
  wake()
}

start(document.querySelector('main'))
