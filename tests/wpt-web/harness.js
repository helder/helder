// Standalone testharness.js shim for helder's WPT Web APIs runner
// (tests/wpt-web/WptWeb.hx + tests/wpt-web/run.mjs).
// Supports encoding/, url/, urlpattern/, fetch/, WebCryptoAPI/, workers/, xhr/,
// import-maps/, streams/, compression/, FileAPI/, console/, and mimesniff/.
//
// Compact streaming protocol (O(1) stdout & memory even for 65,000+ subtests/file):
//   H <fileIdx>\t<message>                             (harness error, if any)
//   F <fileIdx>\t<STATUS>\t<name>\t<message>           (non-PASS subtest, capped unless verbose)
//   S <fileIdx>\t<pass>\t<fail>\t<timeout>\t<notrun>\t<precond>
//   E <fileIdx>
//
// Uses `var` and `function` at top level (no top-level `let`/`const`) so
// Run.resetLexicals() between files in WptWeb.hx never clears harness bindings.

var PASS = 0, FAIL = 1, TIMEOUT = 2, NOTRUN = 3, PRECONDITION_FAILED = 4
var STATUS = ['PASS', 'FAIL', 'TIMEOUT', 'NOTRUN', 'PRECONDITION_FAILED']
var __file = -1, __explicitDone = false, __allDeclared = false, __harnessError = null
var __promiseChain = Promise.resolve(), __single = null, __allowUncaught = false
var __completions = [], __resultCallbacks = [], __startCallbacks = []
var __activeTests = new Set(), __completedTests = null
var __counts = [0, 0, 0, 0, 0], __failures = [], __pendingCount = 0
var __verbose = false, __maxFails = 25, __isDone = false
var __finished = null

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

function __recordDone(t) {
  __counts[t.status]++
  if (t.status !== PASS && (__verbose || __failures.length < __maxFails)) {
    __failures.push({status: STATUS[t.status], name: t.name, message: t.message})
  }
  if (__completedTests !== null) __completedTests.push(t)
}

function Test(name, props, sync) {
  this.name = name
  this.status = NOTRUN
  this.message = null
  this.phase = 0
  this.cleanups = null
  this.properties = props || null
  this._tracked = !sync
  if (!sync) {
    __activeTests.add(this)
    __pendingCount++
  }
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
  var t = this
  if (arguments.length === 1) self = t
  return function (...args) { return t.step(fn, self, ...args) }
}
Test.prototype.step_func_done = function (fn, self) {
  var t = this
  if (arguments.length === 1) self = t
  return function (...args) {
    if (fn) t.step(fn, self, ...args)
    t.done()
  }
}
Test.prototype.unreached_func = function (description) {
  return this.step_func(function () { assert_unreached(description) })
}
Test.prototype.assert_unreached = function (description) { assert_unreached(description) }
Test.prototype.step_timeout = function (fn, ms, ...args) {
  var t = this
  return setTimeout(function () { t.step(fn, t, ...args) }, ms)
}
Test.prototype.step_wait_func = function (cond, fn, description, timeout, interval) {
  if (timeout === undefined) timeout = 3000
  if (interval === undefined) interval = 50
  var t = this, start = Date.now()
  var poll = () => {
    if (t.step(cond)) t.step(fn)
    else if (Date.now() - start > timeout) t.step(() => assert_unreached(description ?? 'Timed out waiting on condition'))
    else setTimeout(poll, interval)
  }
  poll()
}
Test.prototype.step_wait_func_done = function (cond, fn, description, timeout, interval) {
  var t = this
  t.step_wait_func(cond, () => { if (fn) t.step(fn); t.done() }, description, timeout, interval)
}
Test.prototype.step_wait = function (cond, description, timeout, interval) {
  if (timeout === undefined) timeout = 3000
  if (interval === undefined) interval = 50
  return new Promise((resolve, reject) => {
    var start = Date.now()
    var poll = () => {
      var ok = false
      try { ok = cond() } catch (e) { reject(e); return }
      if (ok) resolve()
      else if (Date.now() - start > timeout) reject(new AssertionError(description ?? 'Timed out waiting on condition'))
      else setTimeout(poll, interval)
    }
    poll()
  })
}
Test.prototype.add_cleanup = function (fn) {
  if (this.cleanups === null) this.cleanups = [fn]
  else this.cleanups.push(fn)
}
Test.prototype.force_timeout = function () {
  this.status = TIMEOUT
  this.message = 'forced'
  this.done()
}
Test.prototype.done = function () {
  if (this.phase >= 2) return
  if (this.status === NOTRUN) this.status = PASS
  this.phase = 2
  if (this._tracked) {
    this._tracked = false
    __activeTests.delete(this)
    __pendingCount--
  }
  if (this.cleanups !== null) {
    for (var i = 0; i < this.cleanups.length; i++) {
      try { this.cleanups[i]() } catch (e) { if (__harnessError === null) __harnessError = 'cleanup: ' + __text(e) }
    }
    this.cleanups = null
  }
  __recordDone(this)
  if (__resultCallbacks.length > 0) {
    for (var j = 0; j < __resultCallbacks.length; j++) try { __resultCallbacks[j](this) } catch (_) {}
  }
  if (__allDeclared && __pendingCount === 0) __finish()
}
Test.prototype.get_signal = function () {
  var c = new AbortController()
  this.add_cleanup(() => c.abort())
  return c.signal
}

function test(fn, name, props) {
  var t = new Test(name ?? __title(), props, true)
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
  var t = new Test(name ?? __title(), props, false)
  if (fn) t.step(fn, t, t)
  return t
}

function promise_test(fn, name, props) {
  var t = new Test(name ?? __title(), props, false)
  t.pending = true
  __promiseChain = __promiseChain.then(() => new Promise(resolve => {
    t.pending = false
    var p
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
  for (var i = 0; i < cases.length; i++) {
    var c = cases[i]
    test(function () { fn.apply(this, c.slice(1)) }, c[0], props)
  }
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
  if (props.single_test) __single = new Test(__title(), null, false)
}

function done() {
  if (__single) __single.done()
  __allDeclared = true
  __check()
}

function add_completion_callback(fn) {
  __completions.push(fn)
  if (__completedTests === null) __completedTests = []
}
function add_result_callback(fn) { __resultCallbacks.push(fn) }
function add_start_callback(fn) { __startCallbacks.push(fn) }
function timeout() {}
function on_event(target, type, fn) { target.addEventListener(type, fn, false) }
function step_timeout(fn, ms, ...args) { return setTimeout(fn, ms, ...args) }

function fetch_tests_from_worker(worker) {
  __pendingCount++
  var finished = false
  function finish() {
    if (finished) return
    finished = true
    try { if (typeof worker.terminate === 'function') worker.terminate() } catch (_) {}
    __pendingCount--
    __check()
  }
  worker.addEventListener('message', function (e) {
    var data = e && e.data
    if (!data || typeof data !== 'object') return
    if (data.type === 'result' && data.test) {
      __recordDone({
        name: String(data.test.name ?? ''),
        status: typeof data.test.status === 'number' ? data.test.status : FAIL,
        message: data.test.message == null ? null : String(data.test.message),
        phase: 2,
        _tracked: false,
      })
    } else if (data.type === 'complete') {
      if (data.status && data.status.status !== 0 && __harnessError === null) {
        __harnessError = String(data.status.message ?? 'worker harness error')
      }
      finish()
    }
  })
  worker.addEventListener('error', function (e) {
    if (__harnessError === null) __harnessError = 'worker: ' + String((e && e.message) || 'error')
    finish()
  })
}

function __title() {
  try { return (typeof document === 'object' && document && document.title) || 'untitled' } catch (_) { return 'untitled' }
}

function __check() {
  if (!__allDeclared) return
  if (__pendingCount > 0) return
  __finish()
}

function __finish() {
  __isDone = true
  if (__finished !== null && !__finished.done) {
    __finished.done = true
    __finished.resolve()
  }
}

function __makeLocation(urlStr) {
  var u = new URL(urlStr)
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
    return arguments.length > 1 ? nativeFetch(input, init) : nativeFetch(input)
  }
}

function __wrapRequest(baseUrl, NativeRequest) {
  return class Request extends NativeRequest {
    constructor(input, init) {
      if (typeof input === 'string') input = __resolveRelative(input, baseUrl)
      if (arguments.length > 1) super(input, init)
      else super(input)
    }
  }
}

// Install dynamic base-URI wrappers for fetch and Request once at startup (interpreter mode).
if (typeof globalThis.fetch === 'function' && !globalThis.fetch.__wptWrapped) {
  var __nativeFetch = globalThis.fetch
  var __wrappedFetch = function fetch(input, init) {
    if (typeof input === 'string' && globalThis.__baseURI) {
      input = __resolveRelative(input, globalThis.__baseURI)
    }
    return arguments.length > 1 ? __nativeFetch(input, init) : __nativeFetch(input)
  }
  __wrappedFetch.__wptWrapped = true
  globalThis.fetch = __wrappedFetch
}
if (typeof globalThis.Request === 'function' && !globalThis.Request.__wptWrapped) {
  var __NativeRequest = globalThis.Request
  var __WrappedRequest = class Request extends __NativeRequest {
    constructor(input, init) {
      if (typeof input === 'string' && globalThis.__baseURI) {
        input = __resolveRelative(input, globalThis.__baseURI)
      }
      if (arguments.length > 1) super(input, init)
      else super(input)
    }
  }
  __WrappedRequest.__wptWrapped = true
  globalThis.Request = __WrappedRequest
}

function __onWindowError(e) {
  if (e && typeof e.preventDefault === 'function') e.preventDefault()
  if (__allowUncaught) return
  var running = null
  for (var t of __activeTests) {
    if (t.phase === 1) { running = t; break }
  }
  if (running) {
    running.status = FAIL
    running.message = 'uncaught: ' + __text(e.error ?? e.message)
    running.done()
  } else if (__harnessError === null) {
    __harnessError = 'uncaught: ' + __text(e.error ?? e.message)
  }
}

function __wptBegin(n, url, limit, verbose, maxFails) {
  __file = n
  __pointers = {}
  __held = __touches = 0
  __explicitDone = false
  __allDeclared = false
  __harnessError = null
  __promiseChain = Promise.resolve()
  __single = null
  __allowUncaught = false
  __completions = []
  __resultCallbacks = []
  __startCallbacks = []
  __activeTests.clear()
  __completedTests = null
  __counts = [0, 0, 0, 0, 0]
  __failures = []
  __pendingCount = 0
  __verbose = !!verbose
  __maxFails = maxFails > 0 ? maxFails : 25
  __isDone = false
  __finished = null
  globalThis.__baseURI = url
  if (typeof performance === 'object' && performance && typeof performance.clearMarks === 'function') {
    performance.clearMarks()
    performance.clearMeasures()
  }
  if (typeof getSelection === 'function') try { getSelection().removeAllRanges() } catch (_) {}
  if (typeof window === 'object' && window && typeof window.addEventListener === 'function') {
    try { window.addEventListener('error', __onWindowError) } catch (_) {}
  }
  for (var i = 0; i < __startCallbacks.length; i++) try { __startCallbacks[i]() } catch (_) {}
}

function __wptScriptError(e) {
  if (__allowUncaught) return
  if (__harnessError === null) __harnessError = 'script: ' + __text(e)
}

function __wptAfterScripts() {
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
}

function __wptIsDone() {
  return __isDone
}

function __wptFinish(n) {
  if (__activeTests.size > 0) {
    var leftovers = Array.from(__activeTests)
    __activeTests.clear()
    for (var i = 0; i < leftovers.length; i++) {
      var t = leftovers[i]
      if (t.phase < 2) {
        t.status = t.pending ? NOTRUN : TIMEOUT
        t.message = 'timed out'
        t.phase = 2
        t._tracked = false
        __recordDone(t)
      }
    }
    __pendingCount = 0
  }
  if (__completions.length > 0) {
    var all = __completedTests || []
    for (var j = 0; j < __completions.length; j++) try { __completions[j](all, {status: 0}) } catch (_) {}
  }
  var line = s => String(s ?? '').split('\n').join(' ').split('\r').join(' ').slice(0, 300)
  if (__harnessError !== null) console.log('H ' + n + '\t' + line(__harnessError))
  for (var k = 0; k < __failures.length; k++) {
    var f = __failures[k]
    console.log('F ' + n + '\t' + f.status + '\t' + line(f.name) + '\t' + line(f.message))
  }
  console.log('S ' + n + '\t' + __counts[0] + '\t' + __counts[1] + '\t' + __counts[2] + '\t' + __counts[3] + '\t' + __counts[4])
  console.log('E ' + n)
  __activeTests.clear()
  __completedTests = null
  __failures = []
  __completions = []
  __resultCallbacks = []
  __startCallbacks = []
  __promiseChain = Promise.resolve()
  __single = null
  __finished = null
}

// Entry point for legacy --compiled AOT mode
async function __run(n, html, url, body, limit) {
  __wptBegin(n, url, limit, false, 25)
  try {
    var loc = __makeLocation(url)
    var desc = Object.getOwnPropertyDescriptor(globalThis, 'location')
    if (!desc || desc.configurable) {
      Object.defineProperty(globalThis, 'location', {value: loc, writable: true, configurable: true})
    }
  } catch (_) {}
  var wait = {done: false, resolve: null}
  var finished = new Promise(r => wait.resolve = r)
  __finished = wait
  try { __load(html) } catch (e) { __harnessError = 'load: ' + __text(e) }
  try { body.call(globalThis) } catch (e) { __wptScriptError(e) }
  __wptAfterScripts()
  if (!__isDone) {
    var timer
    await Promise.race([finished, new Promise(r => timer = setTimeout(r, limit))])
    clearTimeout(timer)
  }
  __wptFinish(n)
}

function __load(html) {
  if (typeof DOMParser !== 'function' || typeof document !== 'object' || !document) return
  var page = new DOMParser().parseFromString(html, 'text/html')
  document.replaceChildren()
  for (var c of [...page.childNodes]) document.appendChild(document.adoptNode(c))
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
  var checkOwn = Array.isArray(a) && Array.isArray(b)
  for (var i = 0; i < a.length; i++) {
    if (checkOwn) __assert(a.hasOwnProperty(i) === b.hasOwnProperty(i), 'assert_array_equals', d, 'expected property ' + i + ' presence to match')
    __assert(__same(a[i], b[i]), 'assert_array_equals', d, 'property ' + i + ': expected ' + format_value(b[i]) + ' but got ' + format_value(a[i]))
  }
}
function assert_array_approx_equals(a, b, eps, d) {
  __assert(a.length === b.length, 'assert_array_approx_equals', d, 'lengths differ')
  for (var i = 0; i < a.length; i++) __assert(Math.abs(a[i] - b[i]) <= eps, 'assert_array_approx_equals', d, 'property ' + i + ' expected ' + b[i] + ' +/- ' + eps + ' but got ' + a[i])
}
function assert_approx_equals(a, b, eps, d) {
  __assert(typeof a === 'number', 'assert_approx_equals', d, 'expected a number but got ' + format_value(a))
  __assert(Object.is(a, b) || Math.abs(a - b) <= eps, 'assert_approx_equals', d, 'expected ' + format_value(b) + ' +/- ' + eps + ' but got ' + format_value(a))
}
function assert_less_than(a, b, d) { __assert(typeof a === 'number' && a < b, 'assert_less_than', d, 'expected a number less than ' + b + ' but got ' + format_value(a)) }
function assert_greater_than(a, b, d) { __assert(typeof a === 'number' && a > b, 'assert_greater_than', d, 'expected a number greater than ' + b + ' but got ' + format_value(a)) }
function assert_less_than_equal(a, b, d) { __assert(typeof a === 'number' && a <= b, 'assert_less_than_equal', d, 'expected a number less than or equal to ' + b + ' but got ' + format_value(a)) }
function assert_greater_than_equal(a, b, d) { __assert(typeof a === 'number' && a >= b, 'assert_greater_than_equal', d, 'expected a number greater than or equal to ' + b + ' but got ' + format_value(a)) }
function assert_between_exclusive(a, lo, hi, d) { __assert(typeof a === 'number' && a > lo && a < hi, 'assert_between_exclusive', d, 'got ' + format_value(a)) }
function assert_between_inclusive(a, lo, hi, d) { __assert(typeof a === 'number' && a >= lo && a <= hi, 'assert_between_inclusive', d, 'got ' + format_value(a)) }
function assert_regexp_match(a, re, d) { __assert(re.test(a), 'assert_regexp_match', d, 'expected ' + format_value(a) + ' to match ' + re) }
function assert_class_string(o, cls, d) {
  var got = Object.prototype.toString.call(o)
  __assert(got === '[object ' + cls + ']', 'assert_class_string', d, 'expected "[object ' + cls + ']" but got ' + format_value(got))
}
function assert_own_property(o, p, d) { __assert(typeof o === 'object' && o !== null && Object.prototype.hasOwnProperty.call(o, p), 'assert_own_property', d, 'expected property ' + format_value(p) + ' missing') }
function assert_not_own_property(o, p, d) { __assert(!Object.prototype.hasOwnProperty.call(o, p), 'assert_not_own_property', d, 'unexpected property ' + format_value(p) + ' is found on object') }
function assert_inherits(o, p, d) {
  __assert(typeof o === 'object' || typeof o === 'function', 'assert_inherits', d, 'provided value is not an object')
  __assert(!Object.prototype.hasOwnProperty.call(o, p), 'assert_inherits', d, 'property ' + format_value(p) + ' found on object, expected in prototype chain')
  __assert(p in o, 'assert_inherits', d, 'property ' + format_value(p) + ' not found in prototype chain')
}
var assert_idl_attribute = assert_inherits
function assert_readonly(o, p, d) {
  var was = o[p]
  try { o[p] = was + 'a' } catch (_) {}
  try { __assert(__same(o[p], was), 'assert_readonly', d, 'changing property ' + format_value(p) + ' succeeded') } finally { try { o[p] = was } catch (_) {} }
}
function assert_unreached(d) { throw new AssertionError('assert_unreached: ' + (d ? 'Reached unreachable code: ' + d : 'Reached unreachable code')) }
function assert_implements(c, d) { __assert(!!c, 'assert_implements', d, '') }
function assert_implements_optional(c, d) { if (!c) throw new OptionalFeatureUnsupportedError(d) }
function assert_any(fn, a, list, ...rest) {
  var errors = []
  for (var i = 0; i < list.length; i++) try { fn(a, list[i], ...rest); return } catch (e) { errors.push(__text(e)) }
  throw new AssertionError('assert_any: ' + errors.join(', '))
}
function assert_object_equals(a, b, d) {
  var walk = (x, y, path) => {
    __assert(typeof x === 'object' && x !== null, 'assert_object_equals', d, 'at ' + path + ' expected object got ' + format_value(x))
    for (var k in y) {
      __assert(k in x, 'assert_object_equals', d, 'property ' + path + '.' + k + ' missing')
      if (typeof y[k] === 'object' && y[k] !== null) walk(x[k], y[k], path + '.' + k)
      else __assert(__same(x[k], y[k]), 'assert_object_equals', d, 'property ' + path + '.' + k + ' expected ' + format_value(y[k]) + ' got ' + format_value(x[k]))
    }
    for (var k in x) __assert(k in y, 'assert_object_equals', d, 'unexpected property ' + path + '.' + k)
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
var __codes = {IndexSizeError: 1, HierarchyRequestError: 3, WrongDocumentError: 4, InvalidCharacterError: 5, NoModificationAllowedError: 7,
  NotFoundError: 8, NotSupportedError: 9, InUseAttributeError: 10, InvalidStateError: 11, SyntaxError: 12, InvalidModificationError: 13,
  NamespaceError: 14, InvalidAccessError: 15, TypeMismatchError: 17, SecurityError: 18, NetworkError: 19, AbortError: 20,
  URLMismatchError: 21, QuotaExceededError: 22, TimeoutError: 23, InvalidNodeTypeError: 24, DataCloneError: 25}
var __legacy = {INDEX_SIZE_ERR: 'IndexSizeError', HIERARCHY_REQUEST_ERR: 'HierarchyRequestError', WRONG_DOCUMENT_ERR: 'WrongDocumentError',
  INVALID_CHARACTER_ERR: 'InvalidCharacterError', NO_MODIFICATION_ALLOWED_ERR: 'NoModificationAllowedError', NOT_FOUND_ERR: 'NotFoundError',
  NOT_SUPPORTED_ERR: 'NotSupportedError', INUSE_ATTRIBUTE_ERR: 'InUseAttributeError', INVALID_STATE_ERR: 'InvalidStateError',
  SYNTAX_ERR: 'SyntaxError', INVALID_MODIFICATION_ERR: 'InvalidModificationError', NAMESPACE_ERR: 'NamespaceError',
  INVALID_ACCESS_ERR: 'InvalidAccessError', TYPE_MISMATCH_ERR: 'TypeMismatchError', SECURITY_ERR: 'SecurityError',
  NETWORK_ERR: 'NetworkError', ABORT_ERR: 'AbortError', URL_MISMATCH_ERR: 'URLMismatchError', QUOTA_EXCEEDED_ERR: 'QuotaExceededError',
  TIMEOUT_ERR: 'TimeoutError', INVALID_NODE_TYPE_ERR: 'InvalidNodeTypeError', DATA_CLONE_ERR: 'DataCloneError'}
function assert_throws_dom(type, ctorOrFn, fnOrD, d) {
  var fn = ctorOrFn
  if (typeof fnOrD === 'function') fn = fnOrD
  else d = fnOrD
  var name = typeof type === 'number' ? Object.keys(__codes).find(k => __codes[k] === type) : __legacy[type] ?? type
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
  var p = ctorOrP
  if (pOrD && typeof pOrD.then === 'function') p = pOrD
  else d = pOrD
  return p.then(() => assert_unreached('Should have rejected: ' + (d ?? '')), e => assert_throws_dom(type, () => { throw e }, d))
}
function promise_rejects_exactly(t, v, p, d) {
  return p.then(() => assert_unreached('Should have rejected: ' + (d ?? '')), e => assert_throws_exactly(v, () => { throw e }, d))
}

function EventWatcher(test, target, types, timeoutPromise) {
  if (typeof types === 'string') types = [types]
  var waiting = null, record = null
  var handler = test.step_func(e => {
    if (!waiting) assert_unreached('Not expecting event, but got ' + e.type + ' event')
    if (waiting.types.length > 1) assert_equals(e.type, waiting.types[0], 'Received event is in the wrong order')
    else assert_equals(e.type, waiting.types[0])
    if (record === 'all') waiting.events.push(e)
    waiting.types.shift()
    if (waiting.types.length === 0) {
      var w = waiting
      waiting = null
      w.resolve(record === 'all' ? w.events : e)
    }
  })
  for (var i = 0; i < types.length; i++) target.addEventListener(types[i], handler)
  this.wait_for = (want, options) => {
    if (typeof want === 'string') want = [want]
    record = options?.record ?? 'last'
    return new Promise((resolve, reject) => { waiting = {types: [...want], resolve, reject, events: []} })
  }
  this.stop_watching = () => { for (var i = 0; i < types.length; i++) target.removeEventListener(types[i], handler) }
  test.add_cleanup(() => this.stop_watching())
}

// test_driver's input, the browser's own: a Page over the document (WptWeb.hx's
// __wpt_input), its hit testing, focus, typing and events
var __keys = {'\uE003': 0xFF08, '\uE004': 0xFF09, '\uE005': 0xFF0D, '\uE006': 0xFF0D, '\uE007': 0xFF0D, '\uE008': 0xFFE1, '\uE009': 0xFFE3, '\uE00A': 0xFFE9,
  '\uE00C': 0xFF1B, '\uE00D': 0x20, '\uE00E': 0xFF55, '\uE00F': 0xFF56, '\uE010': 0xFF57, '\uE011': 0xFF50, '\uE012': 0xFF51, '\uE013': 0xFF52,
  '\uE014': 0xFF53, '\uE015': 0xFF54, '\uE016': 0xFF63, '\uE017': 0xFFFF, '\uE03D': 0xFFE7, '\uE050': 0xFFE1, '\uE051': 0xFFE3, '\uE052': 0xFFE9,
  '\n': 0xFF0D, '\t': 0xFF09}
var __mods = {0xFFE1: 1, 0xFFE3: 2, 0xFFE9: 4, 0xFFE7: 8}, __held = 0
function __key(c, down) {
  var k = __keys[c] ?? c.codePointAt(0), mod = __mods[k]
  if (mod) __held = down ? __held | mod : __held & ~mod
  __wpt_input(down ? 'keydown' : 'keyup', k, __held, down && !mod && !(__held & 14) && (k >= 0x20 && k < 0xFF00) ? (k === 0x20 ? ' ' : c) : '')
}
function __center(e) {
  var r = e.getClientRects()[0] ?? e.getBoundingClientRect()
  var left = Math.max(0, r.left), top = Math.max(0, r.top), right = Math.min(innerWidth, r.right), bottom = Math.min(innerHeight, r.bottom)
  return [Math.floor((left + right) / 2), Math.floor((top + bottom) / 2)]
}
function __turn(ms) {
  return new Promise(r => setTimeout(r, ms ?? 0))
}

async function __click(e) {
  __wpt_input('mount')
  var r = e.getBoundingClientRect()
  if (r.top < 0 || r.left < 0 || r.bottom > innerHeight || r.right > innerWidth) e.scrollIntoView({behavior: 'instant', block: 'end', inline: 'nearest'})
  var [x, y] = __center(e)
  if (!e.getClientRects().length || !e.getRootNode().elementsFromPoint?.(x, y).includes(e)) throw new Error('element click intercepted error')
  await test_driver.action_sequence([{type: 'pointer', id: 'click', parameters: {pointerType: 'mouse'}, actions: [
    {type: 'pointerMove', x, y, origin: 'viewport'}, {type: 'pointerDown', button: 0}, {type: 'pointerUp', button: 0}]}])
}

var test_driver = {
  // (a function: a test calls it with new)
  click: function (e) { return __click(e) },
  send_keys: async (e, keys) => {
    __wpt_input('mount')
    if (e.ownerDocument.activeElement !== e && e.getRootNode().activeElement !== e) e.focus()
    for (var c of keys) {
      __key(c, true)
      if (!__mods[__keys[c]]) __key(c, false)
    }
    for (var c of keys) if (__mods[__keys[c]] && __held & __mods[__keys[c]]) __key(c, false)
    await __turn()
  },
  action_sequence: async sources => {
    __wpt_input('mount')
    var ticks = Math.max(...sources.map(s => s.actions.length))
    for (var i = 0; i < ticks; i++) {
      var wait = 0
      for (var s = 0; s < sources.length; s++) {
        var {type, id, parameters, actions} = sources[s], a = actions[i]
        if (!a) continue
        wait = Math.max(wait, a.duration ?? 0)
        var at = __pointers[id] ??= {x: 0, y: 0, id: parameters?.pointerType === 'touch' ? ++__touches : 0}
        var from = a.origin === 'pointer' ? [at.x, at.y] : a.origin && typeof a.origin === 'object' ? __center(a.origin) : [0, 0]
        if (type === 'key' && a.value) __key(a.value, a.type === 'keyDown')
        else if (a.type === 'pointerMove') {
          at.x = from[0] + a.x
          at.y = from[1] + a.y
          if (parameters?.pointerType !== 'touch' || at.down) __wpt_input('move', at.x, at.y, at.id)
        } else if (a.type === 'pointerDown' || a.type === 'pointerUp') {
          at.down = a.type === 'pointerDown'
          __wpt_input(at.down ? 'down' : 'up', at.x, at.y, at.id, a.button + 1, __held, parameters?.pointerType ?? 'mouse')
        } else if (a.type === 'scroll') __wpt_input('wheel', from[0] + a.x, from[1] + a.y, a.deltaX, a.deltaY, __held)
      }
      await __turn(Math.min(wait, 200))
    }
    await __turn()
  },
  action: () => Promise.resolve(),
  get_computed_role: async e => __wpt_role(e),
  get_computed_label: async e => __wpt_name(e),
  bless: (_, fn) => {
    if (typeof globalThis.__wptBless === 'function') globalThis.__wptBless()
    return Promise.resolve(fn ? fn() : undefined)
  },
  set_test_context: () => {},
}
var __pointers = {}, __touches = 0
