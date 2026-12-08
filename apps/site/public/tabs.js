// The window's next tab every few seconds while it is in view, until the
// visitor picks one
const tabs = [...document.querySelectorAll('input[name=tab]')]
const frame = tabs[0].parentNode
const still = matchMedia('(prefers-reduced-motion: reduce)')
let shown = false

const watch = new IntersectionObserver(
  ([entry]) => (shown = entry.isIntersecting),
  {threshold: 0.4}
)
watch.observe(frame)

const timer = setInterval(() => {
  if (!shown || still.matches || document.hidden) return
  tabs[(tabs.findIndex(tab => tab.checked) + 1) % tabs.length].checked = true
}, 4500)

frame.addEventListener('change', () => clearInterval(timer))
