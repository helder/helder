// Standalone testharness.js shim for helder's WPT Web APIs runner
// (tests/wpt-web/run.mjs): supports encoding/, url/, urlpattern/, fetch/,
// WebCryptoAPI/, workers/, xhr/, and import-maps/.
// Emits one protocol line per subtest / harness error / file completion:
//   R <fileIdx>\t<STATUS>\t<name>\t<message>
//   H <fileIdx>\t<message>
//   E <fileIdx>

const PASS = 0, FAIL = 1, TIMEOUT = 2, NOTRUN = 3, PRECONDITION_FAILED = 4
const STATUS = ['PASS', 'FAIL', 'TIMEOUT', 'NOTRUN', 'PRECONDITION_FAILED']
let __file = -1, __tests = [], __explicitDone = false, __allDeclared = false, __harnessError = null
let __promiseChain = Promise.resolve(), __single = null, __allowUncaught = false, __completions = []
let __resultCallbacks = [], __startCallbacks = []

globalThis.GLOBAL = {
  isWindow() { return true },
  isWorker() { return false },
  isShadowRealm() { return false },
}

function AssertionError(message) {
  this.message = message
}
AssertionError.prototype.toString = function () { return this.message }

function OptionalFeatureUnsupportedError(message) {
  this.message = message
}

function __text(e) {
  try {
    if (e instanceof AssertionError) return e.message
    if (e !== null && typeof e === 'object') return String(e.name ?? 'Error') + ': ' + String(e.message)
    return String(e)
  } catch (_) { return 'an exception' }
}

function format_value(v) {
  try {
    if (typeof v === 'string') return JSON.stringify(v)
    if (v === null) return 'null'
    if (v === undefined) return 'undefined'
    if (typeof v === 'number') return Object.is(v, -0) ? '-0' : String(v)
    if (typeof v === 'boolean') return String(v)
    if (typeof v === 'function') return 'function "' + (v.name || '') + '"'
    if (Array.isArray(v)) return '[' + v.slice(0, 32).map(format_value).join(', ') + (v.length > 32 ? ', ...' : '') + ']'
    if (ArrayBuffer.isView(v)) return '[' + Array.from(v.slice(0, 32)).join(', ') + (v.length > 32 ? ', ...' : '') + ']'
    if (typeof v === 'object' && typeof v.nodeType === 'number' && 'nodeName' in v)
      return v.nodeName.toLowerCase() === '#text' ? 'Text node ' + JSON.stringify(v.data) : 'Element node <' + v.nodeName.toLowerCase() + '>'
    return String(v)
  } catch (_) { return '[object]' }
}

function Test(name, props) {
  this.name = name
  this.status = NOTRUN
  this.message = null
  this.phase = 0
  this.cleanups = []
  this.properties = props ?? {}
  this.index = __tests.length
  __tests.push(this)
}
Test.prototype.step = function (fn, self, ...args) {
  if (this.phase >= 2) return undefined
  this.phase = 1
  try {
    return fn.apply(self === undefined ? this : self, args)
  } catch (e) {
    if (this.phase >= 2) return undefined
    this.status = e instanceof OptionalFeatureUnsupportedError ? PRECONDITION_FAILED : FAIL
    this.message = __text(e)
    this.done()
    return undefined
  }
}
Test.prototype.step_func = function (fn, self) {
  const t = this
  if (arguments.length === 1) self = t
  return function (...args) { return t.step(fn, self, ...args) }
}
Test.prototype.step_func_done = function (fn, self) {
  const t = this
  if (arguments.length === 1) self = t
  return function (...args) {
    if (fn) t.step(fn, self, ...args)
    t.done()
  }
}
Test.prototype.unreached_func = function (description) {
  return this.step_func(function () { assert_unreached(description) })
}
Test.prototype.step_timeout = function (fn, ms, ...args) {
  const t = this
  return setTimeout(function () { t.step(fn, t, ...args) }, ms)
}
Test.prototype.step_wait_func = function (cond, fn, description, timeout = 3000, interval = 50) {
  const t = this, start = Date.now()
  const poll = () => {
    if (t.step(cond)) t.step(fn)
    else if (Date.now() - start > timeout) t.step(() => assert_unreached(description ?? 'Timed out waiting on condition'))
    else setTimeout(poll, interval)
  }
  poll()
}
Test.prototype.step_wait_func_done = function (cond, fn, description, timeout, interval) {
  const t = this
  t.step_wait_func(cond, () => { if (fn) t.step(fn); t.done() }, description, timeout, interval)
}
Test.prototype.step_wait = function (cond, description, timeout = 3000, interval = 50) {
  return new Promise((resolve, reject) => {
    const start = Date.now()
    const poll = () => {
      let ok = false
      try { ok = cond() } catch (e) { reject(e); return }
      if (ok) resolve()
      else if (Date.now() - start > timeout) reject(new AssertionError(description ?? 'Timed out waiting on condition'))
      else setTimeout(poll, interval)
    }
    poll()
  })
}
Test.prototype.add_cleanup = function (fn) { this.cleanups.push(fn) }
Test.prototype.force_timeout = function () {
  this.status = TIMEOUT
  this.message = 'forced'
  this.done()
}
Test.prototype.done = function () {
  if (this.phase >= 2) return
  if (this.status === NOTRUN) this.status = PASS
  this.phase = 2
  for (const c of this.cleanups) try { c() } catch (e) { __harnessError ??= 'cleanup: ' + __text(e) }
  for (const cb of __resultCallbacks) try { cb(this) } catch (_) {}
  __check()
}
Test.prototype.get_signal = function () {
  const c = new AbortController()
  this.add_cleanup(() => c.abort())
  return c.signal
}

function test(fn, name, props) {
  const t = new Test(name ?? __title(), props)
  t.step(fn, t, t)
  if (t.phase < 2) t.done()
  return t
}

function async_test(fn, name, props) {
  if (typeof fn !== 'function') {
    props = name
    name = fn
    fn = null
  }
  const t = new Test(name ?? __title(), props)
  if (fn) t.step(fn, t, t)
  return t
}

function promise_test(fn, name, props) {
  const t = new Test(name ?? __title(), props)
  t.pending = true
  __promiseChain = __promiseChain.then(() => new Promise(resolve => {
    t.pending = false
    let p
    try { p = fn.call(t, t) } catch (e) {
      t.status = e instanceof OptionalFeatureUnsupportedError ? PRECONDITION_FAILED : FAIL
      t.message = __text(e)
      t.done()
      resolve()
      return
    }
    if (!p || typeof p.then !== 'function') {
      t.status = FAIL
      t.message = 'promise_test: test body must return a "thenable" object'
      t.done()
      resolve()
      return
    }
    p.then(() => { t.done(); resolve() }, e => {
      if (t.phase < 2) {
        t.status = e instanceof OptionalFeatureUnsupportedError ? PRECONDITION_FAILED : FAIL
        t.message = __text(e)
        t.done()
      }
      resolve()
    })
  }))
  return t
}

function promise_setup(fn) {
  __promiseChain = __promiseChain.then(() => fn())
}

function generate_tests(fn, cases, props) {
  for (const c of cases) test(function () { fn.apply(this, c.slice(1)) }, c[0], props)
}

function shouldRunSubTest() {
  return true
}
function subsetTest(testFunc, ...args) {
  return testFunc(...args)
}
function subsetTestByKey(_key, testFunc, ...args) {
  return testFunc(...args)
}

function setup(fn, props) {
  if (typeof fn === 'object' && fn !== null) props = fn
  else if (typeof fn === 'function') try { fn() } catch (e) { __harnessError = 'setup: ' + __text(e) }
  if (!props) return
  if (props.explicit_done) __explicitDone = true
  if (props.allow_uncaught_exception) __allowUncaught = true
  if (props.single_test) __single = new Test(__title())
}

function done() {
  if (__single) __single.done()
  __allDeclared = true
  __check()
}

function add_completion_callback(fn) { __completions.push(fn) }
function add_result_callback(fn) { __resultCallbacks.push(fn) }
function add_start_callback(fn) { __startCallbacks.push(fn) }
function timeout() {}
function step_timeout(fn, ms, ...args) { return setTimeout(fn, ms, ...args) }

function __title() {
  try { return (typeof document === 'object' && document && document.title) || 'untitled' } catch (_) { return 'untitled' }
}

function __check() {
  if (!__allDeclared) return
  if (__tests.some(t => t.phase < 2)) return
  __finish()
}

let __finished = null
function __finish() {
  if (__finished === null || __finished.done) return
  __finished.done = true
  __finished.resolve()
}

function __makeLocation(urlStr) {
  const u = new URL(urlStr)
  return {
    get href() { return u.href },
    set href(_) {},
    get origin() { return u.origin },
    get protocol() { return u.protocol },
    get host() { return u.host },
    get hostname() { return u.hostname },
    get port() { return u.port },
    get pathname() { return u.pathname },
    get search() { return u.search },
    get hash() { return u.hash },
    toString() { return u.href },
    assign() {},
    replace() {},
    reload() {},
  }
}

function __resolveRelative(url, baseUrl) {
  if (typeof url !== 'string' || !baseUrl) return url
  if (/^[a-zA-Z][a-zA-Z0-9+.-]*:/.test(url)) return url
  try { return new URL(url, baseUrl).href } catch (_) { return url }
}

function __wrapFetch(baseUrl, nativeFetch) {
  return function fetch(input, init) {
    if (typeof input === 'string') input = __resolveRelative(input, baseUrl)
    return nativeFetch(input, init)
  }
}

function __wrapRequest(baseUrl, NativeRequest) {
  return class Request extends NativeRequest {
    constructor(input, init) {
      if (typeof input === 'string') input = __resolveRelative(input, baseUrl)
      super(input, init)
    }
  }
}

async function __run(n, html, url, body, limit) {
  __file = n
  __tests = []
  __explicitDone = false
  __allDeclared = false
  __harnessError = null
  __promiseChain = Promise.resolve()
  __single = null
  __allowUncaught = false
  __completions = []
  __resultCallbacks = []
  __startCallbacks = []
  globalThis.__baseURI = url
  try {
    const loc = __makeLocation(url)
    const desc = Object.getOwnPropertyDescriptor(globalThis, 'location')
    if (!desc || desc.configurable) {
      Object.defineProperty(globalThis, 'location', {value: loc, writable: true, configurable: true})
    }
  } catch (_) {}
  if (typeof performance === 'object' && performance && typeof performance.clearMarks === 'function') {
    performance.clearMarks()
    performance.clearMeasures()
  }
  if (typeof getSelection === 'function') try { getSelection().removeAllRanges() } catch (_) {}
  const wait = {done: false, resolve: null}
  const finished = new Promise(r => wait.resolve = r)
  __finished = wait
  try { __load(html) } catch (e) { __harnessError = 'load: ' + __text(e) }
  for (const cb of __startCallbacks) try { cb() } catch (_) {}
  try { body.call(globalThis) } catch (e) { __harnessError = 'script: ' + __text(e) }
  if (typeof document === 'object' && document && typeof document.dispatchEvent === 'function') {
    try { document.dispatchEvent(new Event('DOMContentLoaded', {bubbles: true})) } catch (_) {}
  }
  if (typeof window === 'object' && window && typeof window.dispatchEvent === 'function') {
    try { window.dispatchEvent(new Event('load')) } catch (_) {}
  }
  if (!__explicitDone) {
    __allDeclared = true
    __promiseChain.then(() => __check(), () => __check())
  }
  __check()
  let timer
  await Promise.race([finished, new Promise(r => timer = setTimeout(r, limit))])
  clearTimeout(timer)
  for (const t of __tests) if (t.phase < 2) {
    t.status = t.pending ? NOTRUN : TIMEOUT
    t.message = 'timed out'
    t.phase = 2
  }
  for (const c of __completions) try { c(__tests, {status: 0}) } catch (_) {}
  const line = s => String(s ?? '').split('\n').join(' ').split('\r').join(' ').slice(0, 300)
  if (__harnessError !== null) console.log('H ' + n + '\t' + line(__harnessError))
  for (const t of __tests) console.log('R ' + n + '\t' + STATUS[t.status] + '\t' + line(t.name) + '\t' + line(t.message))
  console.log('E ' + n)
}

function __load(html) {
  if (typeof DOMParser !== 'function' || typeof document !== 'object' || !document) return
  const page = new DOMParser().parseFromString(html, 'text/html')
  document.replaceChildren()
  for (const c of [...page.childNodes]) document.appendChild(document.adoptNode(c))
}

if (typeof window === 'object' && window && typeof window.addEventListener === 'function') {
  window.addEventListener('error', e => {
    if (__allowUncaught) return
    const running = __tests.find(t => t.phase === 1)
    if (running) {
      running.status = FAIL
      running.message = 'uncaught: ' + __text(e.error ?? e.message)
      running.done()
    } else __harnessError ??= 'uncaught: ' + __text(e.error ?? e.message)
  })
}

// ---- assertions

function __assert(ok, fn, description, message) {
  if (!ok) throw new AssertionError(fn + ': ' + (description ? description + ' ' : '') + message)
}
function __same(a, b) {
  if (typeof a !== typeof b) return false
  if (typeof a === 'number') return a === b ? a !== 0 || 1 / a === 1 / b : a !== a && b !== b
  return a === b
}
function assert_true(v, d) { __assert(v === true, 'assert_true', d, 'expected true got ' + format_value(v)) }
function assert_false(v, d) { __assert(v === false, 'assert_false', d, 'expected false got ' + format_value(v)) }
function assert_equals(a, b, d) { __assert(__same(a, b), 'assert_equals', d, 'expected ' + format_value(b) + ' but got ' + format_value(a)) }
function assert_not_equals(a, b, d) { __assert(!__same(a, b), 'assert_not_equals', d, 'got disallowed value ' + format_value(a)) }
function assert_in_array(a, list, d) { __assert(list.indexOf(a) !== -1, 'assert_in_array', d, format_value(a) + ' not in array ' + format_value(list)) }
function assert_array_equals(a, b, d) {
  __assert(typeof a === 'object' && a !== null && 'length' in a, 'assert_array_equals', d, 'value is ' + format_value(a) + ', expected array')
  __assert(typeof b === 'object' && b !== null && 'length' in b, 'assert_array_equals', d, 'expected value is ' + format_value(b) + ', expected array')
  __assert(a.length === b.length, 'assert_array_equals', d, 'lengths differ, expected length ' + b.length + ', got length ' + a.length)
  const checkOwn = Array.isArray(a) && Array.isArray(b)
  for (let i = 0; i < a.length; i++) {
    if (checkOwn) __assert(a.hasOwnProperty(i) === b.hasOwnProperty(i), 'assert_array_equals', d, 'expected property ' + i + ' presence to match')
    __assert(__same(a[i], b[i]), 'assert_array_equals', d, 'property ' + i + ': expected ' + format_value(b[i]) + ' but got ' + format_value(a[i]))
  }
}
function assert_array_approx_equals(a, b, eps, d) {
  __assert(a.length === b.length, 'assert_array_approx_equals', d, 'lengths differ')
  for (let i = 0; i < a.length; i++) __assert(Math.abs(a[i] - b[i]) <= eps, 'assert_array_approx_equals', d, 'property ' + i + ' expected ' + b[i] + ' +/- ' + eps + ' but got ' + a[i])
}
function assert_approx_equals(a, b, eps, d) {
  __assert(typeof a === 'number', 'assert_approx_equals', d, 'expected a number but got ' + format_value(a))
  __assert(a === b || Math.abs(a - b) <= eps, 'assert_approx_equals', d, 'expected ' + format_value(b) + ' +/- ' + eps + ' but got ' + format_value(a))
}
function assert_less_than(a, b, d) { __assert(typeof a === 'number' && a < b, 'assert_less_than', d, 'expected a number less than ' + b + ' but got ' + format_value(a)) }
function assert_greater_than(a, b, d) { __assert(typeof a === 'number' && a > b, 'assert_greater_than', d, 'expected a number greater than ' + b + ' but got ' + format_value(a)) }
function assert_less_than_equal(a, b, d) { __assert(typeof a === 'number' && a <= b, 'assert_less_than_equal', d, 'expected a number less than or equal to ' + b + ' but got ' + format_value(a)) }
function assert_greater_than_equal(a, b, d) { __assert(typeof a === 'number' && a >= b, 'assert_greater_than_equal', d, 'expected a number greater than or equal to ' + b + ' but got ' + format_value(a)) }
function assert_between_exclusive(a, lo, hi, d) { __assert(typeof a === 'number' && a > lo && a < hi, 'assert_between_exclusive', d, 'got ' + format_value(a)) }
function assert_between_inclusive(a, lo, hi, d) { __assert(typeof a === 'number' && a >= lo && a <= hi, 'assert_between_inclusive', d, 'got ' + format_value(a)) }
function assert_regexp_match(a, re, d) { __assert(re.test(a), 'assert_regexp_match', d, 'expected ' + format_value(a) + ' to match ' + re) }
function assert_class_string(o, cls, d) {
  const got = Object.prototype.toString.call(o)
  __assert(got === '[object ' + cls + ']', 'assert_class_string', d, 'expected "[object ' + cls + ']" but got ' + format_value(got))
}
function assert_own_property(o, p, d) { __assert(typeof o === 'object' && o !== null && Object.prototype.hasOwnProperty.call(o, p), 'assert_own_property', d, 'expected property ' + format_value(p) + ' missing') }
function assert_not_own_property(o, p, d) { __assert(!Object.prototype.hasOwnProperty.call(o, p), 'assert_not_own_property', d, 'unexpected property ' + format_value(p) + ' is found on object') }
function assert_inherits(o, p, d) {
  __assert(typeof o === 'object' || typeof o === 'function', 'assert_inherits', d, 'provided value is not an object')
  __assert(!Object.prototype.hasOwnProperty.call(o, p), 'assert_inherits', d, 'property ' + format_value(p) + ' found on object, expected in prototype chain')
  __assert(p in o, 'assert_inherits', d, 'property ' + format_value(p) + ' not found in prototype chain')
}
const assert_idl_attribute = assert_inherits
function assert_readonly(o, p, d) {
  const was = o[p]
  try { o[p] = was + 'a' } catch (_) {}
  try { __assert(__same(o[p], was), 'assert_readonly', d, 'changing property ' + format_value(p) + ' succeeded') } finally { try { o[p] = was } catch (_) {} }
}
function assert_unreached(d) { throw new AssertionError('assert_unreached: ' + (d ? 'Reached unreachable code: ' + d : 'Reached unreachable code')) }
function assert_implements(c, d) { __assert(!!c, 'assert_implements', d, '') }
function assert_implements_optional(c, d) { if (!c) throw new OptionalFeatureUnsupportedError(d) }
function assert_any(fn, a, list, ...rest) {
  const errors = []
  for (const x of list) try { fn(a, x, ...rest); return } catch (e) { errors.push(__text(e)) }
  throw new AssertionError('assert_any: ' + errors.join(', '))
}
function assert_object_equals(a, b, d) {
  const walk = (x, y, path) => {
    __assert(typeof x === 'object' && x !== null, 'assert_object_equals', d, 'at ' + path + ' expected object got ' + format_value(x))
    for (const k in y) {
      __assert(k in x, 'assert_object_equals', d, 'property ' + path + '.' + k + ' missing')
      if (typeof y[k] === 'object' && y[k] !== null) walk(x[k], y[k], path + '.' + k)
      else __assert(__same(x[k], y[k]), 'assert_object_equals', d, 'property ' + path + '.' + k + ' expected ' + format_value(y[k]) + ' got ' + format_value(x[k]))
    }
    for (const k in x) __assert(k in y, 'assert_object_equals', d, 'unexpected property ' + path + '.' + k)
  }
  walk(a, b, '')
}
function assert_throws_js(ctor, fn, d) {
  try { fn() } catch (e) {
    __assert(typeof e === 'object' && e !== null, 'assert_throws_js', d, format_value(fn) + ' threw ' + format_value(e) + ' (not an object)')
    __assert(e instanceof ctor || e.constructor === ctor || (e.name && e.name === ctor.name), 'assert_throws_js', d, format_value(fn) + ' threw ' + __text(e) + ' expected instance of ' + ctor.name)
    return
  }
  __assert(false, 'assert_throws_js', d, format_value(fn) + ' did not throw')
}
const __codes = {IndexSizeError: 1, HierarchyRequestError: 3, WrongDocumentError: 4, InvalidCharacterError: 5, NoModificationAllowedError: 7,
  NotFoundError: 8, NotSupportedError: 9, InUseAttributeError: 10, InvalidStateError: 11, SyntaxError: 12, InvalidModificationError: 13,
  NamespaceError: 14, InvalidAccessError: 15, TypeMismatchError: 17, SecurityError: 18, NetworkError: 19, AbortError: 20,
  URLMismatchError: 21, QuotaExceededError: 22, TimeoutError: 23, InvalidNodeTypeError: 24, DataCloneError: 25}
const __legacy = {INDEX_SIZE_ERR: 'IndexSizeError', HIERARCHY_REQUEST_ERR: 'HierarchyRequestError', WRONG_DOCUMENT_ERR: 'WrongDocumentError',
  INVALID_CHARACTER_ERR: 'InvalidCharacterError', NO_MODIFICATION_ALLOWED_ERR: 'NoModificationAllowedError', NOT_FOUND_ERR: 'NotFoundError',
  NOT_SUPPORTED_ERR: 'NotSupportedError', INUSE_ATTRIBUTE_ERR: 'InUseAttributeError', INVALID_STATE_ERR: 'InvalidStateError',
  SYNTAX_ERR: 'SyntaxError', INVALID_MODIFICATION_ERR: 'InvalidModificationError', NAMESPACE_ERR: 'NamespaceError',
  INVALID_ACCESS_ERR: 'InvalidAccessError', TYPE_MISMATCH_ERR: 'TypeMismatchError', SECURITY_ERR: 'SecurityError',
  NETWORK_ERR: 'NetworkError', ABORT_ERR: 'AbortError', URL_MISMATCH_ERR: 'URLMismatchError', QUOTA_EXCEEDED_ERR: 'QuotaExceededError',
  TIMEOUT_ERR: 'TimeoutError', INVALID_NODE_TYPE_ERR: 'InvalidNodeTypeError', DATA_CLONE_ERR: 'DataCloneError'}
function assert_throws_dom(type, ctorOrFn, fnOrD, d) {
  let fn = ctorOrFn
  if (typeof fnOrD === 'function') fn = fnOrD
  else d = fnOrD
  const name = typeof type === 'number' ? Object.keys(__codes).find(k => __codes[k] === type) : __legacy[type] ?? type
  try { fn() } catch (e) {
    __assert(typeof e === 'object' && e !== null, 'assert_throws_dom', d, format_value(fn) + ' threw ' + format_value(e) + ' (not an object)')
    __assert(e.name === name, 'assert_throws_dom', d, format_value(fn) + ' threw ' + __text(e) + ' that is not a DOMException ' + name)
    __assert(e.code === (__codes[name] ?? 0), 'assert_throws_dom', d, 'code ' + e.code + ' expected ' + (__codes[name] ?? 0))
    if (typeof DOMException === 'function') __assert(e instanceof DOMException, 'assert_throws_dom', d, 'not a DOMException')
    return
  }
  __assert(false, 'assert_throws_dom', d, format_value(fn) + ' did not throw')
}
function assert_throws_exactly(v, fn, d) {
  try { fn() } catch (e) {
    __assert(__same(e, v), 'assert_throws_exactly', d, format_value(fn) + ' threw ' + format_value(e) + ' but we expected it to throw ' + format_value(v))
    return
  }
  __assert(false, 'assert_throws_exactly', d, format_value(fn) + ' did not throw')
}
function assert_throws_quotaexceedederror(fn, _a, _b, d) {
  assert_throws_dom('QuotaExceededError', fn, d)
}
function promise_rejects_js(t, ctor, p, d) {
  return p.then(() => assert_unreached('Should have rejected: ' + (d ?? '')), e => assert_throws_js(ctor, () => { throw e }, d))
}
function promise_rejects_dom(t, type, ctorOrP, pOrD, d) {
  let p = ctorOrP
  if (pOrD && typeof pOrD.then === 'function') p = pOrD
  else d = pOrD
  return p.then(() => assert_unreached('Should have rejected: ' + (d ?? '')), e => assert_throws_dom(type, () => { throw e }, d))
}
function promise_rejects_exactly(t, v, p, d) {
  return p.then(() => assert_unreached('Should have rejected: ' + (d ?? '')), e => assert_throws_exactly(v, () => { throw e }, d))
}

function EventWatcher(test, target, types, timeoutPromise) {
  if (typeof types === 'string') types = [types]
  let waiting = null, record = null
  const handler = test.step_func(e => {
    if (!waiting) assert_unreached('Not expecting event, but got ' + e.type + ' event')
    if (waiting.types.length > 1) assert_equals(e.type, waiting.types[0], 'Received event is in the wrong order')
    else assert_equals(e.type, waiting.types[0])
    if (record === 'all') waiting.events.push(e)
    waiting.types.shift()
    if (waiting.types.length === 0) {
      const w = waiting
      waiting = null
      w.resolve(record === 'all' ? w.events : e)
    }
  })
  for (const type of types) target.addEventListener(type, handler)
  this.wait_for = (want, options) => {
    if (typeof want === 'string') want = [want]
    record = options?.record ?? 'last'
    return new Promise((resolve, reject) => { waiting = {types: [...want], resolve, reject, events: []} })
  }
  this.stop_watching = () => { for (const type of types) target.removeEventListener(type, handler) }
  test.add_cleanup(() => this.stop_watching())
}

const test_driver = {
  click: () => Promise.reject(new Error('test_driver: no input yet')),
  send_keys: () => Promise.reject(new Error('test_driver: no input yet')),
  action_sequence: () => Promise.reject(new Error('test_driver: no input yet')),
  bless: (_, fn) => Promise.resolve(fn ? fn() : undefined),
  set_test_context: () => {},
  Actions: function () {
    const self = this
    for (const m of ['pointerMove', 'pointerDown', 'pointerUp', 'keyDown', 'keyUp', 'scroll', 'pause', 'addPointer', 'addTick', 'setPointer', 'setKeyboard', 'addKeyboard', 'addWheel', 'setWheel']) self[m] = () => self
    self.send = () => Promise.reject(new Error('test_driver: no input yet'))
  }
}
