function fails() {
  throw new TypeError('app.js failed on purpose')
}
console.warn('app.js ran')
fails()
