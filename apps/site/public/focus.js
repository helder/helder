// One circle behind the whole page, drawn as it scrolls: the sun, at night the
// horizon, then all there is, until the hole of the d lets the sky back in.
// Without WebGL the sections keep their own images and colours.
const vertex = 'attribute vec2 a; void main() { gl_Position = vec4(a, 0., 1.); }'

const fragment = `
precision highp float;
uniform vec2 size;
uniform vec3 sun, letter, hole;
uniform float ratio, night, full, haze, time;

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
  float k = blur * 2.5 + .02;
  float inner = oval(p, vec2(.466, .522));
  float eye = meet(inner, p.y + .162, k);
  float mouth = meet(.202 - p.y, min(inner, (p.y - .202 - .857 * (p.x - .294)) / 1.317), .02);
  return meet(meet(length(p) - 1., -eye, .02), -mouth, .09);
}

void main() {
  vec2 p = vec2(gl_FragCoord.x, size.y - gl_FragCoord.y) / ratio;
  vec3 color = mix(mix(lilac, dusk, smoothstep(0., .5, night)), ink, smoothstep(.4, 1., night));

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

const mix = (a, b, t) => a + (b - a) * t
const ease = (from, to, x) => {
  const t = Math.min(Math.max((x - from) / (to - from), 0), 1)
  return t * t * (3 - 2 * t)
}

function start(page) {
  const canvas = document.createElement('canvas')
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
  const at = {}
  for (const name of 'size sun letter hole ratio night full haze time'.split(' '))
    at[name] = gl.getUniformLocation(program, name)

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
      gl.viewport(0, 0, canvas.width, canvas.height)
    }
    const phone = w <= 720
    const time = still.matches ? 0 : (now - began) / 1000
    const opening = still.matches ? 0 : Math.exp(-time * 1.8)
    const small = Math.min(w, h)

    const set = ease(0.4, 1.25, 1 - top('browser') / h)
    const full = ease(0, 0.75, 1 - top('build') / h)
    const wide = Math.max(w, h) * 0.95
    // (its radius and its highest point)
    let radius = phone ? w * 0.4 : h * 0.41
    let high = (phone ? h * 0.3 : h * 0.5) - radius
    // (on a phone it leaves with the text, which it would be behind)
    if (phone) high -= Math.min(h - top('browser'), h)
    let x = phone ? w * 0.8 : w - h * 0.36
    radius = Math.exp(mix(Math.log(radius), Math.log(wide), set))
    high = mix(high, h * 0.2, set)
    x = mix(x, w / 2, set)
    radius = mix(radius, wide * 3, full)
    high = mix(high, -wide * 0.35, full)

    const art = name => {
      const rect = scenes[name].getBoundingClientRect()
      return phone
        ? [w * 0.66, rect.top + w * 0.5, w * 0.38]
        : [w * 0.74, rect.top + rect.height / 2, Math.min(h * 0.36, w * 0.22)]
    }
    const hole = art('headless')
    const open = ease(0.1, 0.9, (h - top('end')) / scenes.end.offsetHeight)
    hole[0] += phone ? 0 : w * 0.03
    hole[2] *= phone ? 0.85 : 0.75
    hole[0] = mix(hole[0], w / 2, open)
    hole[1] = mix(hole[1], h / 2, open)
    hole[2] = mix(hole[2], Math.hypot(w, h) * 0.9, open ** 1.5)

    gl.uniform2f(at.size, canvas.width, canvas.height)
    gl.uniform3f(at.sun, x, high + radius, radius)
    gl.uniform3f(at.letter, ...art('build'))
    gl.uniform3f(at.hole, ...hole)
    gl.uniform1f(at.ratio, ratio)
    gl.uniform1f(at.night, ease(0.8, 1.3, 1 - top('browser') / h))
    gl.uniform1f(at.full, full)
    gl.uniform1f(at.haze, small * 0.13 * (1 + opening * 1.5))
    gl.uniform1f(at.time, time)
    gl.drawArrays(gl.TRIANGLES, 0, 3)
    if (!still.matches) wake()
  }

  function wake() {
    frame ||= requestAnimationFrame(draw)
  }

  addEventListener('scroll', wake, {passive: true})
  addEventListener('resize', wake)
  canvas.addEventListener('webglcontextlost', () => {
    canvas.remove()
    delete page.dataset.live
  })
  page.dataset.live = ''
  page.prepend(canvas)
  wake()
}

start(document.querySelector('main'))
