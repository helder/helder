// The visitor's platform first, the others in the dropdown
const agent = navigator.userAgent
const os = /Windows/.test(agent)
  ? 'windows'
  : /Linux|CrOS/.test(agent) && !/Android/.test(agent)
    ? 'linux'
    : 'mac'
const first = document.querySelector('[data-os]')
const own = document.querySelector(`[data-os=${os}]`)
if (own !== first) {
  const others = own.parentNode
  first.before(own)
  others.prepend(first)
}
