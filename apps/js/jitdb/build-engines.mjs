#!/usr/bin/env node
// Builds the other engines jitdb measures beside V8 and helder-js, from their own sources at pinned commits, into
// bin/jitdb/<engine>/ (their sources and builds under ENGINES_SRC, default ~/engines; nothing of theirs is kept in
// this repository):
//
//   ant: github.com/theMackabu/ant, a C runtime with its own bytecode compiler and interpreter (Silver) and a JIT on a
//     fork of MIR. Built as its BUILDING.md says (meson, LLVM clang >= 22 for -fdefer-ts), release with symbols, not
//     stripped, without LTO (callgrind names its functions), and without the parts no kernel uses that need Rust
//     (Temporal, Intl, legacy TextDecoder encodings, the sandbox) or a database (node:sqlite).
//   libjs: Ladybird's LibJS (github.com/LadybirdBrowser/ladybird, Libraries/LibJS), its `js` tool.
//
//   node apps/js/jitdb/build-engines.mjs [ant] [libjs]
//
// Where a dependency's own host can't be reached (a release tarball on github.com), its sources are taken from its
// git repository at the same tag, and meson's overlay (the wrap's patch_directory, or the wrapdb port the wrap names)
// and the wrap's diff_files are applied as meson would; the wrap's source_hash then can't be checked, which is said
// as it happens.
import {spawnSync} from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import {OUT} from './corpus.mjs'

export const PINS = {
  ant: {url: 'https://github.com/theMackabu/ant', commit: 'd3bc8ef54738eabb85477b69af4cbe43ab002546'},
  ladybird: {url: 'https://github.com/LadybirdBrowser/ladybird', commit: 'c6ceede0ef1738e0395205be27b1136943a14e93'},
  // (meson's wrapdb: the ports some of ant's wraps name, for their overlay files)
  wrapdb: {url: 'https://github.com/mesonbuild/wrapdb', commit: '10f983d9d32407ebde023848f1fa156008b0273d'}
}
const SRC = process.env.ENGINES_SRC ?? path.join(os.homedir(), 'engines')
const CLANG = process.env.CLANG ?? 'clang-22'
// (meson >= 1.4 for c_std=gnu23: pip's, in a venv beside the sources, where the system's is older)
const MESON = process.env.MESON ?? (fs.existsSync(path.join(SRC, 'venv/bin/meson')) ? path.join(SRC, 'venv/bin/meson') : 'meson')

function run(cmd, args, opts = {}) {
  console.error(`$ ${[cmd, ...args].join(' ')}${opts.cwd ? `   (in ${opts.cwd})` : ''}`)
  const r = spawnSync(cmd, args, {stdio: ['ignore', 'inherit', 'inherit'], ...opts})
  if (r.status !== 0) throw new Error(`${cmd} ${args.join(' ')}: exit ${r.status}`)
}

function git(args, cwd) {
  return spawnSync('git', args, {cwd, encoding: 'utf8'}).stdout?.trim() ?? ''
}

// a shallow clone at a commit or tag (only the paths of sparse, where given: of ICU's and LLVM's repositories, the
// part used)
function checkout(url, dir, ref, sparse) {
  if (fs.existsSync(path.join(dir, '.git'))) {
    if (git(['rev-parse', 'HEAD'], dir) == ref || git(['describe', '--tags', '--exact-match'], dir) == ref.replace(/^refs\/tags\//, '')) return dir
  } else {
    fs.mkdirSync(dir, {recursive: true})
    run('git', ['init', '-q'], {cwd: dir})
    run('git', ['remote', 'add', 'origin', url], {cwd: dir})
  }
  if (sparse) {
    run('git', ['config', 'core.sparseCheckout', 'true'], {cwd: dir})
    fs.writeFileSync(path.join(dir, '.git/info/sparse-checkout'), sparse.join('\n') + '\n')
  }
  run('git', ['fetch', '-q', '--depth', '1', ...(sparse ? ['--filter=blob:none'] : []), 'origin', ref], {cwd: dir, env: {...process.env, GIT_LFS_SKIP_SMUDGE: '1'}})
  run('git', ['checkout', '-q', '--force', 'FETCH_HEAD'], {cwd: dir})
  // (what a release tarball carries of its submodules, e.g. pcre2's sljit)
  if (fs.existsSync(path.join(dir, '.gitmodules'))) run('git', ['submodule', 'update', '-q', '--init', '--depth', '1', '--recursive'], {cwd: dir})
  return dir
}

function readWrap(file) {
  const out = {}
  let section = ''
  for (const line of fs.readFileSync(file, 'utf8').split('\n')) {
    const s = line.match(/^\[(.*)\]$/)
    if (s) {
      section = s[1]
      if (section.startsWith('wrap-')) out.type = section
      continue
    }
    const m = line.match(/^(\w+)\s*=\s*(.*)$/)
    if (m && section.startsWith('wrap-')) out[m[1]] = m[2].trim()
  }
  return out
}

// a wrap-file whose source is on github.com, set up as meson would from its tarball: its repository at the tag,
// the overlay, the diffs
function githubWrap(vendor, name, w, wrapdb) {
  const m = w.source_url.match(/^https:\/\/github\.com\/([^/]+\/[^/]+)\/(?:archive\/(?:refs\/tags\/)?(.+?)\.tar\.gz|releases\/download\/([^/]+)\/)/)
  if (!m) throw new Error(`${name}: no tag in ${w.source_url}`)
  const dir = path.join(vendor, w.directory)
  if (fs.existsSync(path.join(dir, '.jitdb-ready'))) return
  fs.rmSync(dir, {recursive: true, force: true})
  checkout(`https://github.com/${m[1]}`, dir, m[2] ?? m[3])
  console.error(`${name}: from its git repository at ${m[2] ?? m[3]}, not ${w.source_url} (source_hash not checked)`)
  if (w.patch_directory) fs.cpSync(path.join(vendor, 'packagefiles', w.patch_directory), dir, {recursive: true})
  else if (w.patch_url) fs.cpSync(path.join(wrapdb, 'subprojects/packagefiles', name), dir, {recursive: true})
  for (const d of (w.diff_files ?? '').split(',').map(s => s.trim()).filter(Boolean))
    run('git', ['apply', '-p1', path.join(vendor, 'packagefiles', d)], {cwd: dir})
  fs.writeFileSync(path.join(dir, '.jitdb-ready'), '')
}

export function buildAnt() {
  const src = checkout(PINS.ant.url, path.join(SRC, 'ant'), PINS.ant.commit)
  const wrapdb = checkout(PINS.wrapdb.url, path.join(SRC, 'wrapdb'), PINS.wrapdb.commit)
  const vendor = path.join(src, 'vendor')
  for (const f of fs.readdirSync(vendor).filter(f => f.endsWith('.wrap'))) {
    const w = readWrap(path.join(vendor, f))
    if (w.type == 'wrap-file' && /^https:\/\/github\.com\//.test(w.source_url)) githubWrap(vendor, f.slice(0, -5), w, wrapdb)
  }
  const build = path.join(src, 'build-jitdb')
  if (!fs.existsSync(path.join(build, 'build.ninja')))
    run(MESON, ['setup', build, '--buildtype=release', '-Doptimization=3', '-Ddebug=true', '-Dstrip=false', '-Db_lto=false',
      '--wrap-mode=default', '-Dpgo=disabled', '-Dnative_tuning=disabled', '-Dtemporal=disabled', '-Dintl=disabled', '-Dencoding_rs=disabled',
      '-Dsandbox=disabled', '-Druntime_binary=disabled', '-Dsqlite=disabled', '-Dssl=system'],
      {cwd: src, env: {...process.env, CC: CLANG, CXX: CLANG.replace('clang', 'clang++')}})
  // (c-ares's release tarball carries the include/ares_build.h its configure wrote, which ant's dependency on it reads
  // from the sources; from git it's the one meson configured here)
  const aresBuild = fs.readdirSync(path.join(build, 'vendor')).find(d => d.startsWith('c-ares-'))
  if (aresBuild && !fs.existsSync(path.join(vendor, aresBuild, 'include/ares_build.h')))
    fs.copyFileSync(path.join(build, 'vendor', aresBuild, 'ares_build.h'), path.join(vendor, aresBuild, 'include/ares_build.h'))
  run('ninja', ['-C', build, 'ant'])
  const dest = path.join(OUT, 'ant')
  fs.mkdirSync(dest, {recursive: true})
  fs.copyFileSync(path.join(build, 'ant'), path.join(dest, 'ant'))
  fs.writeFileSync(path.join(dest, 'COMMIT'), PINS.ant.commit + '\n')
  return path.join(dest, 'ant')
}

// LibJS's `js`: Ladybird's runtime is Rust (libjs_rust, its interpreter assembled from interpreter.flap by flapc, its
// optimizing JIT the libjs_jit crate) on LibGC and LibUnicode (C++, ICU). Ladybird builds it with vcpkg, whose
// downloads (release tarballs on github.com) this network refuses, and whose root CMake wants every dependency of the
// browser; so the dependencies js links are built here at the versions Ladybird's vcpkg.json pins (its overlay ports'
// patches applied), and a root CMakeLists that takes Ladybird's own CMake files for AK, the libraries the runtime
// links, the runtime's crate and js.
const RUST_ENV = {RUSTUP_HOME: path.join(SRC, 'rustup'), CARGO_HOME: path.join(SRC, 'cargo')}
function rustToolchain(channel) {
  const rustc = path.join(SRC, 'cargo/bin/rustc')
  if (!fs.existsSync(rustc)) {
    const init = path.join(SRC, 'rustup-init')
    run('curl', ['-fsS', 'https://static.rust-lang.org/rustup/dist/x86_64-unknown-linux-gnu/rustup-init', '-o', init])
    fs.chmodSync(init, 0o755)
    run(init, ['-y', '-q', '--no-modify-path', '--profile', 'minimal', '--default-toolchain', channel], {env: {...process.env, ...RUST_ENV}})
  }
  return {...RUST_ENV, PATH: `${path.join(SRC, 'cargo/bin')}:${process.env.PATH}`}
}

function cmakeInstall(src, prefix, options) {
  const cmake = path.join(SRC, 'venv/bin/cmake')
  run(cmake, ['-S', src, '-B', path.join(src, 'build'), '-G', 'Ninja', '-DCMAKE_BUILD_TYPE=RelWithDebInfo', `-DCMAKE_C_COMPILER=${CLANG}`,
    `-DCMAKE_CXX_COMPILER=${CLANG.replace('clang', 'clang++')}`, `-DCMAKE_INSTALL_PREFIX=${prefix}`, '-DCMAKE_POSITION_INDEPENDENT_CODE=ON',
    '-DBUILD_SHARED_LIBS=OFF', ...options])
  run('ninja', ['-C', path.join(src, 'build'), 'install'])
}

const LIBJS_ROOT = `# Ladybird's \`js\` tool and only what it links, configured from Ladybird's own CMake files (written by jitdb's
# build-engines.mjs): the root's prologue, check_for_dependencies.cmake's lines for what js reaches, then AK and the
# libraries the runtime links (LibGC, LibUnicode and theirs), the runtime's crate, and js as Utilities/ builds it.
cmake_minimum_required(VERSION 3.30)
set(LADYBIRD_SOURCE_DIR "$ENV{LADYBIRD_SOURCE_DIR}")
project(ladybird_js VERSION 0.1.0 LANGUAGES C CXX)
set(CMAKE_EXPORT_COMPILE_COMMANDS ON)
if (POLICY CMP0174)
    cmake_policy(SET CMP0174 NEW)
endif()
list(APPEND CMAKE_MODULE_PATH "\${LADYBIRD_SOURCE_DIR}/Meta/CMake")
set(ENABLE_GUI_TARGETS OFF CACHE BOOL "" FORCE)
include(cmake_options)
include(compile_options)

find_package(PkgConfig REQUIRED)
pkg_check_modules(LIBEDIT REQUIRED IMPORTED_TARGET libedit)
find_package(mimalloc CONFIG REQUIRED)
# (the overlay port's vcpkg-cmake-wrapper.cmake: a static build is linked as mimalloc too)
if(TARGET mimalloc-static AND NOT TARGET mimalloc)
    add_library(mimalloc INTERFACE IMPORTED)
    set_target_properties(mimalloc PROPERTIES INTERFACE_LINK_LIBRARIES mimalloc-static)
endif()
find_package(Backtrace)
find_package(FastFloat CONFIG REQUIRED)
find_path(LLVM_LIBC_INCLUDE_DIR NAMES llvm-libc/shared/math.h REQUIRED)
find_package(simdutf REQUIRED)
find_package(zmij CONFIG REQUIRED)
find_package(ICU 78.3 EXACT REQUIRED COMPONENTS data i18n uc)
find_package(Threads REQUIRED)
find_package(Python3 REQUIRED COMPONENTS Interpreter)

include(revision)
include_directories(\${LADYBIRD_SOURCE_DIR})
include_directories(\${LADYBIRD_SOURCE_DIR}/Libraries)
include_directories(\${CMAKE_BINARY_DIR})
include_directories(\${CMAKE_BINARY_DIR}/Libraries)
include(lagom_install)
include(rust_crate)
include(targets)
add_library(JSClangPlugin INTERFACE)
add_library(GenericClangPlugin INTERFACE)
add_lagom_library_install_rules(GenericClangPlugin)
add_lagom_library_install_rules(JSClangPlugin)

add_subdirectory(\${LADYBIRD_SOURCE_DIR}/AK AK)
foreach (library LibCore LibTextCodec LibThreading LibUnicode LibGC LibMain)
    add_subdirectory(\${LADYBIRD_SOURCE_DIR}/Libraries/\${library} Libraries/\${library})
endforeach()
set(LIBJS_RUST_FEATURES allocator jit)
add_subdirectory(\${LADYBIRD_SOURCE_DIR}/Libraries/LibJS/Rust Libraries/LibJS/Rust)

add_executable(js \${LADYBIRD_SOURCE_DIR}/Utilities/js.cpp \${LADYBIRD_SOURCE_DIR}/Libraries/LibJS/ToolEntryPoints.cpp)
target_link_libraries(js PRIVATE libjs_rust LibMain AK PkgConfig::LIBEDIT)
# (LibJS/Export.h, which LibJS's CMakeLists generates for LibJSObjects, that ToolEntryPoints.h includes for JS_API)
include(GenerateExportHeader)
add_library(LibJSExport OBJECT \${LADYBIRD_SOURCE_DIR}/Libraries/LibJS/ToolEntryPoints.cpp)
generate_export_header(LibJSExport BASE_NAME LibJS EXPORT_MACRO_NAME JS_API EXPORT_FILE_NAME "\${CMAKE_BINARY_DIR}/Libraries/LibJS/Export.h")
`

export function buildLibjs() {
  const lb = checkout(PINS.ladybird.url, path.join(SRC, 'ladybird'), PINS.ladybird.commit)
  const pins = Object.fromEntries(JSON.parse(fs.readFileSync(path.join(lb, 'vcpkg.json'), 'utf8')).overrides.map(o => [o.name, o.version.replace(/#\d+$/, '')]))
  const overlay = path.join(lb, 'Meta/CMake/vcpkg/overlay-ports')
  const prefix = path.join(SRC, 'lbdeps'), deps = path.join(SRC, 'lbdeps-src')
  const channel = fs.readFileSync(path.join(lb, 'rust-toolchain.toml'), 'utf8').match(/channel = "(.*)"/)[1]
  const env = {...process.env, ...rustToolchain(channel)}
  if (!fs.existsSync(path.join(prefix, '.jitdb-ready'))) {
    const libs = [
      ['fastfloat/fast_float', `v${pins['fast-float']}`, 'fast_float', [], ['-DFASTFLOAT_TEST=OFF']],
      ['simdutf/simdutf', `v${pins.simdutf}`, 'simdutf', [], ['-DSIMDUTF_TESTS=OFF', '-DSIMDUTF_BENCHMARKS=OFF', '-DSIMDUTF_TOOLS=OFF']],
      ['vitaut/zmij', `v${pins.zmij}`, 'zmij', ['zmij/001-explicit-array-sizes.patch'], ['-DZMIJ_TEST=OFF', '-DZMIJ_EXAMPLE=OFF']],
      ['microsoft/mimalloc', `v${pins.mimalloc}`, 'mimalloc', ['mimalloc/pkgconfig-cxx.diff', 'mimalloc/medium-pages.diff'],
        // (as the overlay port's release build, with the "secure" feature vcpkg.json asks for)
        ['-DMI_SECURE=ON', '-DMI_USE_CXX=ON', '-DMI_BUILD_OBJECT=OFF', '-DMI_BUILD_TESTS=OFF', '-DMI_BUILD_STATIC=ON', '-DMI_BUILD_SHARED=OFF',
          '-DMI_INSTALL_TOPLEVEL=ON', '-DMI_DEBUG_FULL=OFF', '-DMI_NO_PADDING=ON']]]
    for (const [repo, tag, dir, patches, options] of libs) {
      const src = path.join(deps, dir)
      if (!fs.existsSync(path.join(src, '.git'))) {
        checkout(`https://github.com/${repo}`, src, `refs/tags/${tag}`)
        for (const p of patches) run('git', ['apply', path.join(overlay, p)], {cwd: src})
      }
      cmakeInstall(src, prefix, options)
    }
    // (llvm-libc: the headers of its math functions, as Ladybird's overlay port installs them)
    const libc = path.join(checkout('https://github.com/llvm/llvm-project', path.join(deps, 'llvm-libc'), pins['llvm-libc'], ['libc/']), 'libc')
    for (const dir of ['hdr', 'include', 'shared', 'src/__support', 'src/string/memory_utils'])
      fs.cpSync(path.join(libc, dir), path.join(prefix, 'include/llvm-libc', dir), {recursive: true, filter: f => fs.statSync(f).isDirectory() || f.endsWith('.h')})
    // (ICU at the version Ladybird pins exactly, static, its data built from its sources)
    const icu = checkout('https://github.com/unicode-org/icu', path.join(SRC, 'icu'), `refs/tags/release-${pins.icu}`, ['icu4c/', '/LICENSE'])
    const icuBuild = path.join(SRC, 'icu-build')
    fs.mkdirSync(icuBuild, {recursive: true})
    const icuEnv = {...process.env, CC: CLANG, CXX: CLANG.replace('clang', 'clang++'), CFLAGS: '-O2 -g1', CXXFLAGS: '-O2 -g1 -std=c++17'}
    run(path.join(icu, 'icu4c/source/runConfigureICU'), ['Linux', `--prefix=${prefix}`, '--enable-static', '--disable-shared', '--disable-tests',
      '--disable-samples'], {cwd: icuBuild, env: icuEnv})
    run('make', [`-j${os.availableParallelism()}`], {cwd: icuBuild, env: icuEnv})
    run('make', ['install'], {cwd: icuBuild, env: icuEnv})
    fs.writeFileSync(path.join(prefix, '.jitdb-ready'), '')
  }
  const root = path.join(SRC, 'libjs-root'), build = path.join(SRC, 'libjs-build')
  fs.mkdirSync(root, {recursive: true})
  fs.writeFileSync(path.join(root, 'CMakeLists.txt'), LIBJS_ROOT)
  // (rust_crate.cmake reads the toolchain's file from the root's directory)
  fs.rmSync(path.join(root, 'rust-toolchain.toml'), {force: true})
  fs.symlinkSync(path.join(lb, 'rust-toolchain.toml'), path.join(root, 'rust-toolchain.toml'))
  env.LADYBIRD_SOURCE_DIR = lb
  if (!fs.existsSync(path.join(build, 'build.ninja')))
    run(path.join(SRC, 'venv/bin/cmake'), ['-S', root, '-B', build, '-G', 'Ninja', '-DCMAKE_BUILD_TYPE=Release', `-DCMAKE_C_COMPILER=${CLANG}`,
      `-DCMAKE_CXX_COMPILER=${CLANG.replace('clang', 'clang++')}`, `-DCMAKE_PREFIX_PATH=${prefix}`, '-DBUILD_SHARED_LIBS=OFF',
      '-DLAGOM_USE_LINKER=lld', '-DCMAKE_LINKER_TYPE=LLD'], {env})
  run('ninja', ['-C', build, 'js'], {env})
  const dest = path.join(OUT, 'libjs')
  fs.mkdirSync(dest, {recursive: true})
  fs.copyFileSync(path.join(build, 'js'), path.join(dest, 'js'))
  fs.writeFileSync(path.join(dest, 'COMMIT'), PINS.ladybird.commit + '\n')
  return path.join(dest, 'js')
}

if (import.meta.main ?? process.argv[1] == import.meta.filename) {
  const want = process.argv.slice(2)
  if (!want.length || want.includes('ant')) console.log(buildAnt())
  if (!want.length || want.includes('libjs')) console.log(buildLibjs())
}
