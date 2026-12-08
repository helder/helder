// The window stands up as it scrolls in, on a spring: flat once half of it
// is in view. (Helder has no 3D yet: there it zooms)
const pane = document.querySelector('input[name=tab]').parentNode
const box = pane.parentNode
const flat = matchMedia('(max-width: 720px), (prefers-reduced-motion: reduce)')
let at = goal()
let speed = 0
let last = 0

function goal() {
  if (flat.matches) return 1
  const {top, height} = box.getBoundingClientRect()
  return Math.min(1, Math.max(0, (innerHeight - top) / height / 0.5))
}

function draw() {
  const left = 1 - at
  pane.style.scale = left ? 1 - left * 0.2 : ''
  pane.style.transform = left
    ? `perspective(1400px) rotateX(${left * 45}deg)`
    : ''
}

function step(now) {
  const to = goal()
  let time = Math.min(now - last, 50) / 1000
  last = now
  for (; time > 0; time -= 0.004) {
    speed += ((to - at) * 130 - speed * 13) * Math.min(time, 0.004)
    at += speed * Math.min(time, 0.004)
  }
  const done = Math.abs(to - at) < 0.001 && Math.abs(speed) < 0.01
  if (done) at = to
  draw()
  if (done) last = speed = 0
  else requestAnimationFrame(step)
}

function wake() {
  if (last || goal() === at) return
  last = performance.now()
  requestAnimationFrame(step)
}

draw()
addEventListener('scroll', wake, {passive: true})
addEventListener('resize', wake)
