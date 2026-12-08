import {args} from 'helder/app'
import {Conformance} from './Conformance'
import type {Report} from './Conformance'
import {Static} from './engine/Static.hx'
import styles from './site.module.css'

const repo = 'https://github.com/helder/helder'
const files = repo + '/releases/download/alpha/Helder-Browser-'

function Download(props: {os: string; name: string; file: string}) {
  return (
    <a class={styles.pill} data-os={props.os} href={files + props.file}>
      <span>Download for </span>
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
      <meta name="theme-color" content="#f1eaff" />
      <link rel="icon" href={props.root + 'icon.png'} />
      <link rel="stylesheet" href={props.root + 'site.css'} />
    </>
  )
}

// the counts CI keeps on the conformance branch (none: no page)
const counts = Static.read('bin/conformance/latest.json')

const body = (
  <main class={styles.page}>
    <header class={styles.hero}>
      <img class={styles.logo} src="logo.svg" alt="Helder" />
      <div>
        <h1>A modular browser engine</h1>
        <div class={styles.download}>
          <Download os="mac" name="macOS" file="macos-universal.zip" />
          <details>
            <summary class={styles.pill}>Other platforms</summary>
            <div>
              <Download os="windows" name="Windows" file="win32-x64.exe" />
              <Download os="linux" name="Linux" file="linux-x64.tar.gz" />
            </div>
          </details>
        </div>
        <script src="download.js"></script>
        <p class={styles.note}>
          An alpha, not signed yet. To open it on macOS: System Settings,
          Privacy &amp; Security, Open Anyway. On Windows: More info, Run
          anyway.
        </p>
      </div>
    </header>
    <section class={styles.browser} data-scene="browser">
      <div class={styles.window}>
        <img
          src="wikipedia.webp"
          alt="Helder showing a Wikipedia article"
          width="2560"
          height="1600"
        />
        <i />
        <i />
        <i />
      </div>
    </section>
    <section class={styles.build} data-scene="build">
      <h2>
        Helder Build
        <span>Native apps in TypeScript</span>
      </h2>
      <p>
        HTML and CSS, compiled to native code for desktop and mobile, or to
        WebAssembly. <a href="https://helder.build">helder.build</a>
      </p>
      <code>npm install helder@next</code>
    </section>
    <section class={styles.headless} data-scene="headless">
      <h2>
        Helder Headless
        <span>Web pages to images and PDF</span>
      </h2>
      <p>A native binary for Node and Bun. Works with Puppeteer and Playwright.</p>
      <code>npm install @helder.build/headless</code>
    </section>
    <footer class={styles.footer} data-scene="end">
      <nav>
        {counts && <a href="conformance/">Conformance</a>}
        <a href={repo}>GitHub</a>
      </nav>
      <img class={styles.logo} src="logo.svg" alt="Helder" />
    </footer>
    <script src="focus.js"></script>
  </main>
)

// Run from the repository: bun run helder run apps/site [-- <out>]
const site = 'apps/site'
const out = args()[0] ?? 'bin/site'
Static.copy(site + '/public', out)
Static.write(
  out + '/site.css',
  Static.css(site + '/site.module.css', site) +
    Static.css(site + '/conformance.module.css', site)
)
Static.write(
  out + '/index.html',
  Static.html(
    <Head title="Helder" about="Helder is a modular browser engine." root="" />,
    body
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
      <Conformance report={JSON.parse(counts) as Report} repo={repo} />
    )
  )
console.log('site written to ' + out)
