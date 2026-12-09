import fs from 'node:fs';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import assert from 'node:assert/strict';
import os from 'node:os';
import { takeShard } from '../shard.mjs';
import { cps } from '../../helder/tools/cli/roots.mjs';
const helderCps = cps(process.cwd());
// The TypeScript frontend's checks (bun run test typescript): every program
// of cases/ and modules/ compiled by tsc and run on node, then compiled by
// helder's compiler natively and as wasm32-wasi, their outputs compared; standards/
// throw on a mismatch themselves; reject/ must fail with a diagnostic.
// --shard i/n selects this machine's work. --jobs sets its local worker count
// (by default the cores', at most 4).
// (UTC, as CI's machines: node, the oracle, writes local times in the
// machine's zone, a WASI program in UTC)
process.env.TZ='UTC';
const T='tests/typescript';
const args=process.argv.slice(2);
const cssOnly = args[0] === '--css-modules'
if (cssOnly) args.shift()
const [partI,partN]=takeShard(args);
const jobs=args[0]==='--jobs' ? Number(args[1]) : Math.max(1,Math.min(4,os.availableParallelism()));
if((args.length && (args[0]!=='--jobs' || args.length!==2)) || !Number.isSafeInteger(jobs) || jobs<1) {
    throw new Error('usage: run.mjs [--css-modules] [--shard i/n] [--jobs n]')
}
if(jobs>1) {
    const b=spawnSync(process.execPath,['helder/tools/compiler/build.mjs'],{stdio:['ignore','ignore','inherit']});
    if(b.status!==0)process.exit(1);
    const {spawn}=await import('node:child_process');
    const t0=Date.now();
    const shards=Array.from({length:jobs},(_,i)=>`${partI*jobs+i}/${partN*jobs}`);
    const codes=await Promise.all(shards.map(shard=>new Promise(resolve=>{
        const p=spawn(process.execPath,[process.argv[1],...(cssOnly ? ['--css-modules'] : []),'--shard',shard,'--jobs','1'],{stdio:['ignore','inherit','inherit']});
        p.on('close',code=>resolve(code));
    })));
    const failed=shards.filter((_,i)=>codes[i]!==0);
    console.log(`typescript: ${jobs} workers for shard ${partI}/${partN} in ${Math.round((Date.now()-t0)/1000)} s${failed.length?`, failed: ${failed.join(', ')}`:', all passed'}`);
    process.exit(failed.length?1:0);
}
const [shardI,shardN]=[partI,partN];
let unit=0;
const mine=()=>unit++%shardN===shardI;
const dir=`bin/typescript/run-${process.pid}`; fs.mkdirSync(dir,{recursive:true});
const built=spawnSync(process.execPath,['helder/tools/compiler/build.mjs'],{encoding:'utf8',stdio:['ignore','pipe','inherit']});
if(built.status!==0)process.exit(1);
const compiler=built.stdout.trim();
// (the IR checks: the verifier, the text form and its golden file)
const hxmc=spawnSync(process.execPath,['helder/tools/compiler/build.mjs','--sources','--quiet'],{encoding:'utf8'}).stdout.trim();
const launcher='node_modules/@hxmc/cli/hxmc/bootstrap/haxe.mjs';
if(!cssOnly && mine()) {
ok(run(process.execPath,[launcher,'-D','hxmc.markup-braces',...helderCps,'-cp',T,'-cp',`${hxmc}/haxe/src`,'-cp',`${hxmc}/hxmc/src`,'-main','IrTests','-D','hih_no_generators','-D','disable-parallelism','--custom-target',`hxmc=${dir}/ir-tests`]),'IR checks build');
const ir=run(`${dir}/ir-tests`,process.env.BLESS?['--write-golden']:[]);ok(ir,'IR checks');process.stdout.write(ir.stdout);
}
const tsc=['node_modules/typescript/bin/tsc','--ignoreConfig','--target','esnext','--strict','--skipLibCheck'];
// (maxBuffer: definitions/pbr.ts prints every variant's shader text in four languages, past spawnSync's 1 MB)
// (under a slot, its children under it too)
function run(cmd,args,env) {const r=spawnSync(cmd,args,{encoding:'utf8',timeout:120000,maxBuffer:64*1024*1024,env:{...process.env,...env}});if(r.error)throw r.error;return r;}
// (util.inspect's symbol keys: Node 24 writes Symbol(k): v, earlier ones
// [Symbol(k)]: v; helder's one way: both outputs written one way, so the
// oracle's version does not matter)
// (and Float16Array, DataView's float16s: Node 24's, behind V8's flag before)
const oracleFlags=typeof Float16Array==='undefined'?['--js-float16array']:[];
function inspected(s) {return s.replace(/\[(Symbol\((?:[^()]|\([^()]*\))*\))\]: /g,'$1: ');}
function ok(r,what) {assert.equal(r.status,0,`${what}\n${r.stdout}\n${r.stderr}`);}
// (natively this machine's own target: linux-x86_64 on CI, a Mac's on a
// Mac, its programs linked with that platform package's runtime objects)
const HOST=`${{linux:'linux',darwin:'macos',win32:'windows'}[process.platform]}-${{x64:'x86_64',arm64:'arm64'}[process.arch]}`;
const targets=[HOST,'wasm32-wasi'];
const rejected = fs.readdirSync(`${T}/reject`).filter(f => /\.tsx?$/.test(f)).sort()
function reject(file) {
    const out = `${dir}/reject-${path.parse(file).name}`
    fs.rmSync(out, { force: true })
    const r = run(compiler, [`${T}/reject/${file}`, '-o', out])
    assert.notEqual(r.status, 0, `${file} should be rejected`)
    assert.match(r.stderr, /TS(HX)?[0-9]+:/, `${file} needs a diagnostic code`)
    const expected = fs.readFileSync(`${T}/reject/${file}`, 'utf8').match(/expect: (.*?)(?: \*\/)?$/m)?.[1]
    if (expected) assert.ok(r.stderr.includes(expected), `${file} should report ${expected}, got ${r.stderr}`)
    if (file === 'css-misspelt.ts' || file === 'css-readonly.ts')
        assert.ok(r.stderr.includes(`${file}:2: characters `), `${file} needs a diagnostic at its property access`)
    assert.equal(fs.existsSync(out), false, `${file} must not emit an executable`)
    console.log(`PASS diagnostic ${file}`)
}
function cssModules(target) {
    const fixture = `${T}/helder/css-modules`, out = `${dir}/css-modules${target === HOST ? '' : '.wasm'}`
    ok(run(compiler, [`${fixture}/main.tsx`, '--cp', fixture, '--roundtrip-ir', '--target', target, '-D', 'hxmc.symbols', '-o', out]), `CSS modules compile ${target}`)
    const r = target === HOST ? run(out, []) : run(process.execPath, [`${T}/run-wasi.cjs`, out])
    ok(r, `CSS modules ${target}`)
    assert.equal(r.stdout, fs.readFileSync(`${fixture}/main.out`, 'utf8'), `CSS modules stdout ${target}`)
    if (target === HOST && process.platform !== 'win32') {
        const symbols = run('nm', [out])
        ok(symbols, 'CSS module symbols')
        assert.doesNotMatch(symbols.stdout, /helder_core_css_(?:Tokenizer|Parser|_Parser_)|helder_engine_css_(?:SelectorParser|_CssSheet_Builder)/)
    }
    console.log(`PASS CSS modules ${target}`)
}
function haxeModules(target) {
    const fixture = `${T}/helder/haxe-modules`, out = `${dir}/haxe-modules${target === HOST ? '' : '.wasm'}`
    ok(run(compiler, [`${fixture}/main.ts`, '--target', target, '-o', out]), `Haxe modules compile ${target}`)
    const r = target === HOST ? run(out, []) : run(process.execPath, [`${T}/run-wasi.cjs`, out])
    ok(r, `Haxe modules ${target}`)
    assert.equal(r.stdout, fs.readFileSync(`${fixture}/main.out`, 'utf8'), `Haxe modules stdout ${target}`)
    console.log(`PASS Haxe modules ${target}`)
}
for (const target of targets) if (mine()) cssModules(target)
for (const target of targets) if (mine()) haxeModules(target)
if (cssOnly) {
    for (const file of rejected.filter(f => f.startsWith('css-'))) if (mine()) reject(file)
    process.exit(0)
}
const files=fs.readdirSync(`${T}/cases`).filter(f=>f.endsWith('.ts')).sort();
let passed=0;
for(const file of files) {
    if(!mine())continue;
    const stem=path.basename(file,'.ts');
    // (a known failure: `// skip: <why>` in it, run by nothing until fixed)
    const skip=fs.readFileSync(`${T}/cases/${file}`,'utf8').match(/^\/\/ skip: (.*)$/m);
    if(skip) {console.log(`SKIP ${stem}: ${skip[1]}`);continue;}
    const reference=run(process.execPath,[...tsc,'--module','commonjs','--outDir',`${dir}/js`,`${T}/cases/${file}`]); ok(reference,'reference tsc');
    // (a case of what only a newer Node has, Promise.try, RegExp.escape,
    // Error.isError: its output as Node 24 writes it beside it, <stem>.out,
    // the oracle where this Node cannot run it, checked against it where it can)
    const saved=`${T}/cases/${stem}.out`;
    let oracle=run(process.execPath,[...oracleFlags,`${dir}/js/${stem}.js`]);
    if(fs.existsSync(saved)) {
        const want=fs.readFileSync(saved,'utf8');
        if(oracle.status!==0) {console.log(`(${stem}: node ${process.version} cannot run it, ${stem}.out the oracle)`);oracle={status:0,stdout:want};}
        else assert.equal(inspected(oracle.stdout),inspected(want),`${stem}.out is not what node writes`);
    }
    ok(oracle,'reference node');
    for(const target of targets) {
        const out=`${dir}/${stem}${target!==HOST?`-${target}.wasm`:''}`;
        const compiled=run(compiler,[`${T}/cases/${file}`,'--roundtrip-ir','--target',target,'-o',out,'--dump-ir',`${out}.ir`]);
        ok(compiled,`${stem} compile ${target}`);
        const launchers=target===HOST?[[out,[]]]:[[process.execPath,[`${T}/run-wasi.cjs`,out]]];
        for(const [cmd,args] of launchers) {
            const result=run(cmd,args);
            assert.equal(result.status,oracle.status,`${stem} exit ${target} ${args[0]??''}\n${result.stderr}`);
            assert.equal(inspected(result.stdout),inspected(oracle.stdout),`${stem} stdout ${target} ${args[0]??''}`);
        }
        console.log(`PASS ${stem} ${target}`); passed++;
    }
}
// Multi-file programs: tests/modules/<name>/main.ts, referenced as ES modules.
const programs=fs.existsSync(`${T}/modules`)?fs.readdirSync(`${T}/modules`).sort():[];
for(const name of programs) {
    if(!mine())continue;
    const out=`${dir}/modules/${name}`;fs.mkdirSync(out,{recursive:true});
    fs.writeFileSync(`${out}/package.json`,'{"type":"module"}');
    // (its packages, which node finds beside the JavaScript tsc writes)
    const packages=`${T}/modules/${name}/node_modules`;
    if(fs.existsSync(packages)&&!fs.existsSync(`${out}/node_modules`))fs.symlinkSync(path.resolve(packages),`${out}/node_modules`,process.platform==='win32'?'junction':'dir');
    const reference=run(process.execPath,[...tsc,'--module','esnext','--moduleResolution','bundler','--outDir',out,`${T}/modules/${name}/main.ts`]); ok(reference,'reference tsc');
    const oracle=run(process.execPath,[...oracleFlags,`${out}/main.js`]); ok(oracle,'reference node');
    for(const target of targets) {
        const binary=`${dir}/module-${name}${target!==HOST?`-${target}.wasm`:''}`;
        ok(run(compiler,[`${T}/modules/${name}/main.ts`,'--roundtrip-ir','--target',target,'-o',binary]),`${name} compile ${target}`);
        const launcher=target===HOST?[binary,[]]:[process.execPath,[`${T}/run-wasi.cjs`,binary]];
        const result=run(launcher[0],launcher[1]);
        assert.equal(result.status,oracle.status,`module ${name} exit ${target}\n${result.stderr}`);
        assert.equal(inspected(result.stdout),inspected(oracle.stdout),`module ${name} stdout ${target}`);
        console.log(`PASS module ${name} ${target}`); passed++;
    }
}

// Self-checking programs for current specified behavior where Node, the
// oracle, still differs: each throws on a mismatch.
const standards=fs.readdirSync(`${T}/standards`).filter(f=>/\.[jt]s$/.test(f)).sort();
for(const file of standards)for(const target of targets) {
    if(!mine())continue;
    const out=`${dir}/standard-${file}${target!==HOST?`-${target}.wasm`:''}`;
    ok(run(compiler,[`${T}/standards/${file}`,'--roundtrip-ir','--target',target,'-o',out]),`${file} compile ${target}`);
    ok(target===HOST?run(out,[]):run(process.execPath,[`${T}/run-wasi.cjs`,out]),`${file} ${target}`);
    console.log(`PASS standard ${file} ${target}`); passed++;
}
for (const file of rejected) if (mine()) reject(file)
// Programs calling helder's Haxe API (and TSX), rendering headless with
// tests/view's TestRenderer: their output checked against <name>.out
for(const file of fs.readdirSync(`${T}/helder`).filter(f=>/\.tsx?$/.test(f)&&!f.endsWith('.d.ts')).sort())for(const target of targets) {
    if(!mine())continue;
    const stem=file.replace(/\.tsx?$/,''),out=`${dir}/helder-${stem}${target!==HOST?`-${target}.wasm`:''}`;
    // (helder.app.os formats with the system's formatters natively on a Mac: locale.out is Linux's, ICU-less)
    // (frames.ts lays a page out: wasm32-wasi has no system fonts to measure with)
    if(['frames','transitions','toplayer','press','location'].includes(stem)&&target!==HOST) {console.log(`SKIP helder ${file} ${target}: a page's layout needs the system's fonts`);continue;}
    if(stem==='crypto'&&(target!==HOST||!HOST.startsWith('macos'))) {console.log(`SKIP helder ${file} ${target}: WebCrypto asymmetric backend is macOS first`);continue;}
    if(stem==='locale'&&target===HOST&&!HOST.startsWith('linux')) {console.log(`SKIP helder ${file} ${target}: its output is Linux's (helder.app.os's formats are the system's here)`);continue;}
    ok(run(compiler,[`${T}/helder/${file}`,'--cp','tests/view','--cp','tests/ui','--roundtrip-ir','--target',target,'-o',out]),`${file} compile ${target}`);
    const r=target===HOST?run(out,[]):run(process.execPath,[`${T}/run-wasi.cjs`,out]);ok(r,`${file} ${target}`);
    assert.equal(r.stdout,fs.readFileSync(`${T}/helder/${stem}.out`,'utf8'),`${file} stdout ${target}`);
    console.log(`PASS helder ${file} ${target}`);
}
// helder/core natively links neither back end it does not use: useWeb's
// WebCanvas (its imports, the wasm module hxmc_canvas, are no library here)
// and useGpu's GpuCanvas, which a type test of the Painter a call's missing
// argument makes (each implementation's default) once named (hxmc's Reach:
// a tested class is no value Type.createEmptyInstance could make)
if(mine()&&!HOST.startsWith('windows')) {
    const out=`${dir}/canvas-links`;
    ok(run(compiler,[`${T}/helder/bytes.ts`,'--cp','tests/view','--cp','tests/ui','-D','hxmc.symbols','-o',out]),'bytes.ts compile (symbols)');
    const nm=run('nm',[out]);ok(nm,'nm');
    assert.doesNotMatch(nm.stdout,/\bU _?canvas_run\b/,'helder/core native: hxmc_canvas\'s imports (WebCanvas) linked');
    assert.doesNotMatch(nm.stdout,/helder_engine_canvas_(web|gpu)_/,'helder/core native: a back end it does not use (WebCanvas, GpuCanvas) linked');
    const libs=HOST.startsWith('macos')?run('otool',['-L',out]):run('readelf',['-d',out]);ok(libs,'the libraries linked');
    assert.doesNotMatch(libs.stdout,/hxmc_canvas/,'helder/core native: libhxmc_canvas linked');
    console.log('PASS helder/core native: no WebCanvas, no GpuCanvas, no hxmc_canvas');
}
// helder/native/platform's constants folded as Haxe's Platform.os() is: platform/main.ts
// and Main.hx built for Linux (glibc's dynamic mode, where a C function of a
// shared library is an import) and wasm32-wasi, their Windows branch
// (kernel32's GetTickCount64) not in the binary; the same TS with a condition
// that is no constant names it (the check's control)
if(mine()) {
    const P=`${T}/platform`,has=(f,s)=>fs.readFileSync(f).includes(Buffer.from(s));
    // (its expected output Linux x86-64's and WASI's)
    for(const target of targets.filter(t=>t==='linux-x86_64'||t==='wasm32-wasi')) {
        const glibc=target===HOST?['-D','hxmc.libc=glibc']:[];
        const ts=`${dir}/platform-ts${target!==HOST?'.wasm':''}`,hx=`${dir}/platform-hx${target!==HOST?'.wasm':''}`;
        ok(run(compiler,[`${P}/main.ts`,'--cp',P,'--target',target,...glibc,'-o',ts]),`platform/main.ts compile ${target}`);
        ok(run(compiler,['-D','hxmc.markup-braces','-cp',P,'-main','Main','-D',`hxmc.target=${target}`,...glibc,'--custom-target',`hxmc=${hx}`]),`platform/Main.hx compile ${target}`);
        const os=target===HOST?'linux':'wasi';
        const exec=f=>target===HOST?run(f,[]):run(process.execPath,[`${T}/run-wasi.cjs`,f]);
        const a=exec(ts);ok(a,`platform/main.ts ${target}`);
        assert.equal(a.stdout,`not windows: ${os} ${target}\n${os==='wasi'?'no x86-64 code':'x86-64'}\na Linux or a WASI build\n`,`platform/main.ts stdout ${target}`);
        const h=exec(hx);ok(h,`platform/Main.hx ${target}`);
        assert.equal(h.stdout,`not windows: ${os}\n`,`platform/Main.hx stdout ${target}`);
        for(const f of [ts,hx]) assert.ok(!has(f,'GetTickCount64')&&!has(f,'kernel32'),`${f}: a Windows branch linked for ${target}`);
        console.log(`PASS platform ${target} (main.ts ${Math.round(fs.statSync(ts).size/1024)} KB, Main.hx ${Math.round(fs.statSync(hx).size/1024)} KB: no GetTickCount64)`);
    }
    if(process.platform==='linux') {
        const src=fs.readFileSync(`${P}/main.ts`,'utf8').replace('if (platform.os === "windows")','if (Math.random() > 2)');
        fs.writeFileSync(`${P}/control.ts`,src);
        try {
            const c=`${dir}/platform-control`;
            ok(run(compiler,[`${P}/control.ts`,'--cp',P,'-D','hxmc.libc=glibc','-o',c]),'platform/control.ts compile');
            assert.ok(has(c,'GetTickCount64'),'the control names GetTickCount64');
        } finally {fs.rmSync(`${P}/control.ts`);}
        console.log('PASS platform control (a condition that is no constant: GetTickCount64 linked)');
    }
}
// errors' stacks: stacks.mjs (their frames against node's)
if(mine()) {
// (22 builds: past run's two minutes on a loaded machine)
ok(spawnSync(process.execPath,[`${T}/stacks.mjs`],{encoding:'utf8',timeout:600000}),'errors\' stacks (stacks.mjs)');
console.log('PASS stacks (stacks.mjs)');
}
// helder/js's definitions: native.mjs (native.c, objc, com, jni where
// their systems are; refused elsewhere)
if(mine()) {
ok(run(process.execPath,[`${T}/native.mjs`]),'helder/js\'s checks (native.mjs)');
console.log('PASS native (native.mjs)');
}
// go to definition into Haxe through tsgo's language server: helder's App and a member, a program's own .hx (definition.mjs)
if(mine()) {
const r=run(process.execPath,[`${T}/definition.mjs`]);ok(r,'go to definition (definition.mjs)');process.stdout.write(r.stdout);
}
// helder's declaration files written by a build when stale (stamp.mjs)
if(mine()) {
const r=run(process.execPath,[`${T}/stamp.mjs`]);ok(r,'the declarations\' stamp (stamp.mjs)');process.stdout.write(r.stdout);
}
// the runtime's groups (helder.js.Groups): the build's report says each one's first reason, package.json's
// helder.include and helder.exclude (the CLI's -D helder.include, helder.exclude) add one or keep one out
if(mine()) {
fs.writeFileSync(`${dir}/groups.ts`,'const c = document.createElement("canvas");\nconsole.log((c as HTMLCanvasElement).getContext("2d") === null, JSON.stringify([1]));\n');
const r=run(compiler,[`${dir}/groups.ts`,'-D','helder.include=date','-D','helder.exclude=canvas','-o',`${dir}/groups`]);ok(r,'groups.ts compile');
const said=r.stdout+r.stderr;
assert.match(said,/helder: script groups: date \(included\), dom \(document, [^)]*groups\.ts:1\), dom\.open \(createElement, [^)]*\), json \(JSON, [^)]*groups\.ts:2\)/,'the groups and their reasons');
assert.match(said,/groups\.ts:2: Warning : getContext is helder's canvas, which package\.json's helder\.exclude keeps out/,'an excluded group named: a warning');
assert.match(said,/helder: linked: /,'the engine\'s features, from hxmc\'s reach');
const bad=run(compiler,[`${dir}/groups.ts`,'-D','helder.exclude=canvass','-o',`${dir}/groups-bad`]);
assert.notEqual(bad.status,0,'a group no group is called');assert.match(bad.stdout+bad.stderr,/no group is called canvass/,'its name said');
console.log('PASS groups (the report, include, exclude)');
// a TSX counter links by use: a handler taking no event no DOM, helder/web's re-exports no fetch, a literal style compiled (no cascade)
{
fs.writeFileSync(`${dir}/counter.tsx`,'import {signal} from "helder/view";\nimport {UiWindow} from "helder/app";\nimport type {Http} from "helder/web";\nconst count = signal(0);\nUiWindow.run(<div style="display: flex; gap: 12px"><span>{count}</span><button onClick={() => count(c => c + 1)}>+1</button></div>, {title: "Counter"} as {title: string, http?: Http});\n');
const symbols=HOST.startsWith('windows')?[]:['-D','hxmc.symbols'];
const r=run(compiler,[`${dir}/counter.tsx`,...symbols,'-o',`${dir}/counter`]);ok(r,'counter.tsx compile');
const said=r.stdout+r.stderr;
assert.match(said,/helder: script groups: none\n/,'no script groups');
assert.doesNotMatch(said,/helder: linked: [^\n]*the cascade/,'a literal style links no cascade');
// (the built-ins' members by the names it spells, helder.js.Named; helder/core/math run only where its values cross)
if(symbols.length){const nm=run('nm',[`${dir}/counter`]);ok(nm,'nm');
assert.doesNotMatch(nm.stdout,/helder_js_Inspect_inspect|helder_js_(Promises|Regex)_|ts_Vec4_/,'no console, promises, patterns or math linked');}
console.log('PASS counter.tsx (linked by use)');
}
// eval and fetch link only where a program names them (helder.js.Groups)
if(!HOST.startsWith('windows')) {
const none=run(compiler,[`${dir}/groups.ts`,'-D','hxmc.symbols','-o',`${dir}/groups-symbols`]);ok(none,'groups.ts compile (symbols)');
const nm=run('nm',[`${dir}/groups-symbols`]);ok(nm,'nm');
assert.doesNotMatch(nm.stdout,/helder_js_eval_/,'a program that never names eval links the interpreter');
// (Integrity is a digest, not the network: CSP's hash sources check an inline script's with it)
assert.doesNotMatch(nm.stdout,/helder_web_fetch_(?!Integrity_)|helder_js_dom_Fetches/,'a program that never names fetch links fetch');
}
fs.writeFileSync(`${dir}/eval.ts`,'console.log(eval("1 + 2"), new Function("a", "return a * 2")(4));\n');
const e=run(compiler,[`${dir}/eval.ts`,'-o',`${dir}/eval`]);ok(e,'eval.ts compile');
assert.match(e.stdout+e.stderr,/helder: script groups: [^\n]*eval \(eval, [^)]*eval\.ts:1\)/,'the eval group and its reason');
const ran=run(`${dir}/eval`,[]);ok(ran,'eval.ts run');assert.equal(ran.stdout,'3 8\n','eval and Function run');
console.log('PASS eval (linked by use)');
// fetch over loopback HTTP: GET, POST + JSON + headers, redirects, in-flight AbortSignal
{
const http=await import('node:http');
const {spawn}=await import('node:child_process');
const slowTimers=[];
const server=http.createServer((req,res)=>{
if(req.url==='/hello'){
res.writeHead(200,{'Content-Type':'text/plain','Set-Cookie':['a=1; Path=/','b=2; Expires=Wed, 21 Oct 2015 07:28:00 GMT']});
res.end('hello world');
}else if(req.url==='/echo'){
let body='';req.on('data',c=>body+=c);
req.on('end',()=>{
res.writeHead(200,{'Content-Type':'application/json'});
res.end(JSON.stringify({method:req.method,token:req.headers['x-token']||'',body:JSON.parse(body)}));
});
}else if(req.url==='/go'){
res.writeHead(302,{Location:'/hello'});res.end();
}else if(req.url==='/slow'){
const t=setTimeout(()=>{if(!res.writableEnded){res.writeHead(200);res.end('late');}},3000);
slowTimers.push(t);
req.on('close',()=>clearTimeout(t));
}else{
res.writeHead(404);res.end('missing');
}
});
await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));
const {port}=server.address();
try{
const src=`const BASE = "http://127.0.0.1:${port}";
async function runGet() {
	const r = await fetch(BASE + "/hello");
	console.log("get", r.status, r.ok, r.redirected, r.headers.getSetCookie().join("|"), await r.text());
}
async function runPost() {
	const r = await fetch(BASE + "/echo", {
		method: "POST",
		headers: { "Content-Type": "application/json", "X-Token": "secret" },
		body: JSON.stringify({ n: 42 }),
	});
	const j = await r.json() as { method: string; token: string; body: { n: number } };
	console.log("post", r.status, j.method, j.token, j.body.n);
}
async function runRedirect() {
	const f = await fetch(BASE + "/go");
	console.log("redir-follow", f.status, f.redirected, f.url.endsWith("/hello"), await f.text());
	const m = await fetch(BASE + "/go", { redirect: "manual" });
	console.log("redir-manual", m.type, m.status, m.headers.get("location"));
}
async function runAbort() {
	const ac = new AbortController();
	setTimeout(() => ac.abort(), 40);
	try {
		await fetch(BASE + "/slow", { signal: ac.signal });
		console.log("abort", "unexpected");
	} catch (e) {
		console.log("abort", (e as Error).name);
	}
}
async function main() {
	await runGet();
	await runPost();
	await runRedirect();
	await runAbort();
}
main();
`;
fs.writeFileSync(`${dir}/fetch-http.ts`,src);
const fc=run(compiler,[`${dir}/fetch-http.ts`,'-o',`${dir}/fetch-http`]);ok(fc,'fetch-http.ts compile');
assert.match(fc.stdout+fc.stderr,/helder: script groups: [^\n]*fetch \(fetch, [^)]*fetch-http\.ts:\d+\)/,'the fetch group and its reason');
const fr=await new Promise((resolve,reject)=>{
const p=spawn(`${dir}/fetch-http`,[],{stdio:['ignore','pipe','pipe']});
let stdout='',stderr='';
p.stdout.on('data',d=>stdout+=d);p.stderr.on('data',d=>stderr+=d);
const kill=setTimeout(()=>{try{p.kill('SIGKILL');}catch{}},30000);
p.on('error',e=>{clearTimeout(kill);reject(e);});
p.on('close',status=>{clearTimeout(kill);resolve({status,stdout,stderr});});
});
ok(fr,'fetch-http.ts run');
assert.equal(fr.stdout,[
'get 200 true false a=1; Path=/|b=2; Expires=Wed, 21 Oct 2015 07:28:00 GMT hello world',
'post 200 POST secret 42',
'redir-follow 200 true true hello world',
'redir-manual opaqueredirect 0 null',
'abort AbortError',
].join('\n')+'\n','fetch-http stdout');
console.log('PASS fetch (linked by use, loopback HTTP + AbortSignal)');
}finally{
for(const t of slowTimers)clearTimeout(t);
server.closeAllConnections?.();
await new Promise(resolve=>server.close(resolve));
}
}
// crypto.randomUUID / getRandomValues sit in web and link none of crypto.subtle (SubtleCrypto)
fs.writeFileSync(`${dir}/uuid-only.ts`,'console.log(crypto.randomUUID().length, crypto.getRandomValues(new Uint8Array(4)).length);\n');
const cu=run(compiler,[`${dir}/uuid-only.ts`,...(HOST.startsWith('windows')?[]:['-D','hxmc.symbols']),'-o',`${dir}/uuid-only`]);ok(cu,'uuid-only.ts compile');
const cuSaid=cu.stdout+cu.stderr;
assert.match(cuSaid,/helder: script groups: [^\n]*web \(crypto, [^)]*uuid-only\.ts:1\)/,'crypto.randomUUID links web');
assert.doesNotMatch(cuSaid,/crypto\.subtle/,'crypto.randomUUID does not link crypto.subtle');
if(!HOST.startsWith('windows')) {
const cuNm=run('nm',[`${dir}/uuid-only`]);ok(cuNm,'nm uuid-only');
assert.doesNotMatch(cuNm.stdout,/helder_web_crypto_SubtleCrypto|helder_js_dom_Cryptos/,'crypto.randomUUID links no SubtleCrypto symbols');
}
const cuRan=run(`${dir}/uuid-only`,[]);ok(cuRan,'uuid-only.ts run');assert.equal(cuRan.stdout,'36 4\n','crypto.randomUUID and getRandomValues run');
console.log('PASS crypto.subtle lazy group (uuid-only links no SubtleCrypto)');
}
// helder/app without helder/scene: helder/scene's declaration class is not typed
if(mine()) {
fs.writeFileSync(`${dir}/asset-only.ts`,'import {image} from "helder/app";\nconsole.log("ok");\n');
const r=run(compiler,[`${dir}/asset-only.ts`,'-o',`${dir}/asset-only`],{HELDER_TS_TIMES:'1'});ok(r,'asset-only.ts compile');
assert.match(r.stderr,/manifest \S*\/helder\/app\//,'helder/app typed');
assert.doesNotMatch(r.stderr,/manifest \S*\/helder\/scene\//,'helder/scene typed for a program of helder/app alone');
console.log('PASS helder/app alone: helder/scene not typed');
}
// Programs whose values their types do not describe: compiled, then stopped
// where such a value enters a typed slot (TSHX100, at the line of expect)
for(const file of fs.readdirSync(`${T}/diverge`).filter(f=>f.endsWith('.ts')).sort())for(const target of targets) {
    if(!mine())continue;
    const out=`${dir}/diverge-${path.basename(file,'.ts')}${target!==HOST?`-${target}.wasm`:''}`;
    ok(run(compiler,[`${T}/diverge/${file}`,'--target',target,'-o',out]),`${file} compile ${target}`);
    const r=target===HOST?run(out,[]):run(process.execPath,[`${T}/run-wasi.cjs`,out]);
    const expected=fs.readFileSync(`${T}/diverge/${file}`,'utf8').match(/expect: (.*)$/m)[1];
    assert.notEqual(r.status,0,`${file} should diverge ${target}`);
    assert.ok(r.stderr.includes(expected),`${file} should report ${expected} ${target}, got ${r.stderr}`);
    console.log(`PASS diverge ${file} ${target}`);
}
// Projects with a tsconfig.json: built and run, or refused at the option's line (expect)
for(const name of fs.readdirSync(`${T}/configs`).sort()) {
    if(!mine())continue;
    const d=`${T}/configs/${name}`,out=`${dir}/config-${name}`;
    const r=run(compiler,[`${d}/main.ts`,'-o',out]);
    if(fs.existsSync(`${d}/expect`)) {
        const expected=fs.readFileSync(`${d}/expect`,'utf8').trim();
        assert.notEqual(r.status,0,`${name} should be refused`);
        assert.ok(r.stderr.includes(expected),`${name} should report ${expected}, got ${r.stderr}`);
    } else {
        ok(r,`${name} compile`);
        ok(run(out,[]),`${name} run`);
    }
    console.log(`PASS config ${name}`);
}
// Definitions (helder/tools/compiler/README.md) in both languages:
// definitions/<name>.ts (or .tsx) and the Haxe program <Name>.hx, built natively and
// as wasm32-wasi, print the same (a shader's text in all four languages,
// its writers' bytes); each pair of definitions/reject is refused by both
// with the same diagnostic (expect)
const D=`${T}/definitions`;
for(const file of fs.readdirSync(D).filter(f=>/\.tsx?$/.test(f)&&f!=='print.ts').sort())for(const target of targets) {
    if(!mine())continue;
    const stem=file.replace(/\.tsx?$/,''),main=stem[0].toUpperCase()+stem.slice(1),wasm=target!==HOST;
    // (a case for some targets only: `// targets: <t>,...` in it)
    const only=fs.readFileSync(`${D}/${file}`,'utf8').match(/^\/\/ targets: (.*)$/m)?.[1].split(',');
    if(only&&!only.includes(target))continue;
    const ts=`${dir}/def-${stem}${wasm?'.wasm':''}`,hx=`${dir}/def-${main}${wasm?'.wasm':''}`;
    ok(run(compiler,[`${D}/${file}`,'-D','helder.gfx.shaders=all','--target',target,'-o',ts]),`${file} compile ${target}`);
    ok(run(compiler,['-D','hxmc.markup-braces',...helderCps,'-cp',D,'-main',main,'-D','helder.gfx.shaders=all','-D',`hxmc.target=${target}`,'--custom-target',`hxmc=${hx}`]),`${main}.hx compile ${target}`);
    const exec=f=>wasm?run(process.execPath,[`${T}/run-wasi.cjs`,f]):run(f,[]);
    const a=exec(ts),b=exec(hx);ok(a,`${file} ${target}`);ok(b,`${main}.hx ${target}`);
    assert.ok(a.stdout.length>0,`${file} printed nothing`);
    assert.equal(a.stdout,b.stdout,`${file} and ${main}.hx print alike ${target}`);
    console.log(`PASS definition ${file} = ${main}.hx ${target}`);
}
for(const file of fs.readdirSync(`${D}/reject`).filter(f=>/\.tsx?$/.test(f)).sort()) {
    if(!mine())continue;
    const main='Reject'+file.replace(/\.tsx?$/,'').split('-').map(p=>p[0].toUpperCase()+p.slice(1)).join('');
    const expect=f=>fs.readFileSync(f,'utf8').match(/expect: (.*)$/m)[1];
    const want=expect(`${D}/reject/${file}`);
    assert.equal(expect(`${D}/reject/${main}.hx`),want,`${file} and ${main}.hx expect the same diagnostic`);
    const out=`${dir}/def-reject`;fs.rmSync(out,{force:true});
    const a=run(compiler,[`${D}/reject/${file}`,'-o',out]);
    assert.notEqual(a.status,0,`${file} should be rejected`);
    assert.ok(a.stderr.includes(want),`${file} should report ${want}, got ${a.stderr}`);
    // (typed for hxmc: a job's checks are its)
    const b=run(compiler,['-D','hxmc.markup-braces',...helderCps,'-cp',`${D}/reject`,'-main',main,'--custom-target',`hxmc=${out}-hx`]);
    assert.notEqual(b.status,0,`${main}.hx should be rejected`);
    assert.ok((b.stdout+b.stderr).includes(want),`${main}.hx should report ${want}, got ${b.stdout}${b.stderr}`);
    console.log(`PASS definition rejected: ${file}, ${main}.hx`);
}
// tsgo's error through a compilation server (helder dev's, the fuzzer's):
// at its line and column after non-ASCII text (Haxe's positions count code
// points, not bytes)
if(mine()) {
    const {Server}=await import('./fuzz/Server.mjs');
    const file=`${dir}/positions.ts`;
    fs.writeFileSync(file,'const a: string = "😀é"\nconst b: string = "ﬀ"\nconst n: number = "oops"\nconsole.log(a, b, n)\n');
    const server=await Server.start(compiler,process.cwd());
    try {
        const r=await server.build(file,`${dir}/positions`);
        assert.match(r.messages,/positions\.ts:3: characters 7-8/,`a compilation server's position of tsgo's error\n${r.messages}`);
    } finally {server.stop();}
    console.log('PASS a compilation server\'s position of tsgo\'s error');
}
// The fuzzer's short run (tests/typescript/fuzz): random programs of a
// fixed seed against node, natively and a sample as wasm32-wasi, in a
// directory of this run's (its findings kept there, not shrunk)
if(mine()) {
    const r=spawnSync(process.execPath,['tests/typescript/fuzz/fuzz.mjs','--seed','0','--programs','8','--out',`${dir}/fuzz`,'--no-shrink'],{encoding:'utf8',timeout:900000,maxBuffer:64*1024*1024});
    ok(r,'the fuzzer\'s short run (fuzz.mjs)');
    process.stdout.write(r.stdout.split('\n').filter(l=>l.startsWith('typescript fuzz: 8')).join('\n')+'\n');
    console.log('PASS fuzz (seed 0, 8 programs)');
}
// helder/core/math's and helder/gfx's TypeScript, as their typescript.mjs write them
if(mine())ok(run(process.execPath,['helder/core/math/typescript.mjs','--check']),'helder/core/math/index.ts');
if(mine())ok(run(process.execPath,['helder/gfx/typescript.mjs','--check']),'helder/gfx/index.ts');
// The CLI end to end: TypeScript entries built and run by `helder run` (a file, a directory)
// (one unit with helder dev's below: the CLI built once)
if(mine()) {
for(const entry of ['tests/typescript/hello/main.ts','tests/typescript/hello']) {
    const r=run(process.execPath,['helder/tools/cli/run.mjs','run',entry]);ok(r,`helder run ${entry}`);
    assert.match(r.stdout,/1\. hello, helder\n2\. hello, TypeScript\ndone\n/,`helder run ${entry}`);
    console.log(`PASS helder run ${entry}`);
}
// `helder dev` of tests/typescript/ticker (a copy): an edit to label.ts rebuilds
// it and swaps it in, its signal's count going on (fast refresh's keys),
// its builds counted by keep (a value kept by its key)
{
    const work=`${dir}/ticker`;fs.mkdirSync(work,{recursive:true});
    for(const f of ['main.ts','label.ts'])fs.copyFileSync(`tests/typescript/ticker/${f}`,`${work}/${f}`);
    const {spawn}=await import('node:child_process');
    const p=spawn(process.execPath,['helder/tools/cli/run.mjs','dev',`${work}/main.ts`],{stdio:['ignore','pipe','pipe'],detached:true});
    let out='';p.stdout.on('data',d=>out+=d);p.stderr.on('data',d=>out+=d);
    const until=async(re,ms)=>{const end=Date.now()+ms;while(Date.now()<end){const m=out.match(re);if(m)return m;await new Promise(r=>setTimeout(r,50));}return null;};
    const before=await until(/tick 3\n/,120000);
    fs.writeFileSync(`${work}/label.ts`,fs.readFileSync(`${work}/label.ts`,'utf8').replace('tick','TOCK'));
    const after=await until(/TOCK (\d+)\n/,60000);
    // (its group: the CLI, its compilation server, the program)
    const stop=sig=>{try{process.kill(-p.pid,sig);}catch{}};
    stop('SIGINT');await new Promise(r=>setTimeout(r,1000));stop('SIGKILL');
    assert.ok(before&&after,`helder dev ticker: no reload seen\n${out}`);
    assert.ok(Number(after[1])>=3,`helder dev ticker: the count started over (TOCK ${after[1]} after tick 3)\n${out}`);
    assert.match(out,/build 1\n[^]*build 2\n/,`helder dev ticker: keep's count of builds not kept\n${out}`);
    console.log(`PASS helder dev ticker (tick 3 ... TOCK ${after[1]}, build 1 ... build 2)`);
}
// One tsconfig for the editor and the build (helder/tsconfig.json): the
// package's tsc finds no error in the fixtures and a program of
// helder's globals, the window's (lib.dom: document) and TSX; helder
// new's project checks and builds (its package.json set aside: this checkout's
// helder resolved, as its own node_modules' would be)
{
    // (helder's content mapper answers for its libraries, .module.css and .hx: tsgo runs it given --runExternalCode)
    const tsc=p=>run(process.execPath,['node_modules/typescript/bin/tsc','--noEmit','--runExternalCode','-p',p]);
    const fresh=`${dir}/new-app`;fs.rmSync(fresh,{recursive:true,force:true});
    ok(run(process.execPath,['helder/tools/cli/run.mjs','new',fresh]),'helder new');
    assert.notEqual(run(process.execPath,['helder/tools/cli/run.mjs','new',fresh]).status,0,'helder new: a directory not empty is refused');
    fs.rmSync(`${fresh}/package.json`);
    // (the checkout's own: every library's index.ts, each Haxe module's declarations through the mapper; examples/)
    const projects=['.','tests/typescript/hello','tests/typescript/ticker',`${T}/editor/ok`,`${T}/editor/dom`,`${T}/helder/css-modules`,`${T}/helder/haxe-modules`,fresh];
    for(const p of projects) {
        const r=tsc(p);assert.equal(r.status,0,`tsc -p ${p}: the editor finds errors\n${r.stdout}${r.stderr}`);
    }
    // (a window's program: on Linux the dynamic glibc mode, as helder build's; the default static musl links no X11)
    ok(run(compiler,[`${fresh}/src/main.tsx`,...(process.platform==='linux'?['-D','hxmc.libc=glibc']:[]),'-o',`${fresh}/bin/app`]),'helder new\'s main.tsx compile');
    console.log(`PASS editor: tsc -p of ${projects.length} projects (document a global), helder new's built`);
}
}
const total=(files.length+programs.length+standards.length)*targets.length;
console.log(shardN>1?`shard ${shardI}/${shardN}: ${passed} of the ${total} compared checks passed`:`${passed}/${total} checks passed (tsc + node; native, wasm32-wasi)`);
