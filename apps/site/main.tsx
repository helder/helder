import {args} from 'helder/app'
import {Conformance} from './Conformance'
import type {Report} from './Conformance'
import {Docs, Sheet, docs} from './Docs'
import {Static} from './engine/Static.hx'
import {file} from './file'
import {Window} from './Window'
import styles from './site.module.css'

const repo = 'https://github.com/helder/helder'
const files = repo + '/releases/download/alpha/Helder-Browser-'

// Run from the repository: bun run helder run apps/site [-- <out>]
const site = 'apps/site'
const out = args()[0] ?? 'bin/site'
Static.copy(site + '/public', out)
Static.write(
  out + '/site.css',
  Static.css(site + '/site.module.css', site) +
    Static.css(site + '/window.module.css', site) +
    Static.css(site + '/docs.module.css', site) +
    Static.css(site + '/conformance.module.css', site)
)

function Download(props: {os: string; name: string; file: string}) {
  return (
    <a class={styles.pill} data-os={props.os} href={files + props.file}>
      <span>Download alpha for </span>
      {props.name}
    </a>
  )
}

function Head(props: {title: string; about: string; root: string}) {
  return (
    <>
      <meta charset="utf-8" />
      <meta name="viewport" content="width=device-width, initial-scale=1" />
      <title>{props.title}</title>
      <meta name="description" content={props.about} />
      <meta name="theme-color" content="#ffffff" />
      <link rel="icon" href={props.root + file('icon.png')} />
      <link
        rel="preload"
        href={props.root + 'hanken.woff2'}
        as="font"
        type="font/woff2"
        crossorigin="anonymous"
      />
      <link
        rel="preload"
        href={props.root + 'jetbrains.woff2'}
        as="font"
        type="font/woff2"
        crossorigin="anonymous"
      />
      <link rel="stylesheet" href={props.root + 'site.css?' + Static.hash(out + '/site.css')} />
    </>
  )
}

// the counts CI keeps on the conformance branch (none: no page)
const counts = Static.read('bin/conformance/latest.json')

const body = (
  <main class={styles.page}>
    <header class={styles.hero}>
      <nav>
        <img class={styles.logo} src={file('logo.svg')} alt="Helder" />
        <a href="docs/build/">Docs</a>
        {counts && <a href="conformance/">Conformance</a>}
        <a href={repo}>GitHub</a>
      </nav>
      <h1>
        Helder is a modular browser engine.{' '}
        <span>
          It has its own layout, graphics and JavaScript. Use all of it as a
          browser, or the parts you need in an app or on a server.
        </span>
      </h1>
      <div class={styles.parts}>
        <section>
          <h3>
            Browser <mark>Alpha</mark>
          </h3>
          <p>
            For macOS, Windows and Linux. Some sites don't work yet and it can
            crash, so keep another browser at hand.
          </p>
          <div class={styles.download}>
            <Download os="mac" name="macOS" file="macos-universal.zip" />
            <details>
              <summary class={styles.pill}>Other</summary>
              <div>
                <Download os="windows" name="Windows" file="win32-x64.exe" />
                <Download os="linux" name="Linux" file="linux-x64.tar.gz" />
                <p>
                  Windows warns that it is not signed: choose More info, then
                  Run anyway.
                </p>
              </div>
            </details>
          </div>
          <script src={file('download.js')}></script>
        </section>
        <section>
          <h3>Build</h3>
          <p>Desktop and mobile apps in TypeScript, HTML and CSS.</p>
          <a href="docs/build/">Get started</a>
        </section>
        <section>
          <h3>Headless</h3>
          <p>Images and PDFs of web pages, from Node and Bun.</p>
          <a href="docs/headless/">Get started</a>
        </section>
      </div>
    </header>
    <section class={styles.browser} data-scene="browser">
      <Window />
      <script src={file('tabs.js')}></script>
    </section>
    <section class={styles.build} data-scene="build">
      <h2>
        Helder Build
        <span>Native apps in TypeScript</span>
      </h2>
      <p>
        HTML and CSS, compiled to native code for desktop and mobile, or to
        WebAssembly. <a href="docs/build/">Read the docs</a>
      </p>
      <code>npx helder@next new hello</code>
    </section>
    <section class={styles.headless} data-scene="headless">
      <h2>
        Helder Headless
        <span>Web pages to images and PDF</span>
      </h2>
      <p>
        A native binary for Node and Bun. Works with Puppeteer and Playwright.{' '}
        <a href="docs/headless/">Read the docs</a>
      </p>
      <code>npm install @helder.build/headless</code>
    </section>
    <footer class={styles.footer} data-scene="end">
      <nav>
        <a href="docs/build/">Docs</a>
        {counts && <a href="conformance/">Conformance</a>}
        <a href={repo}>GitHub</a>
      </nav>
      <img class={styles.logo} src={file('logo.svg')} alt="Helder" />
    </footer>
    <script src={file('focus.js')}></script>
  </main>
)

Static.write(
  out + '/index.html',
  Static.html(
    <Head title="Helder" about="Helder is a modular browser engine." root="" />,
    body
  )
)
for (const doc of docs)
  Static.write(
    `${out}/docs/${doc.name}/index.html`,
    Static.html(
      <Head title={doc.title + ' docs'} about={doc.about} root="../../" />,
      <Sheet>
        <Docs doc={doc} repo={repo} />
      </Sheet>
    )
  )
if (counts)
  Static.write(
    out + '/conformance/index.html',
    Static.html(
      <Head
        title="Conformance - Helder"
        about="Web Platform Tests and test262 results of Helder."
        root="../"
      />,
      <Sheet>
        <Conformance report={JSON.parse(counts) as Report} repo={repo} />
      </Sheet>
    )
  )
console.log('site written to ' + out)
