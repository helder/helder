import {args} from 'helder/app'
import {Conformance} from './Conformance'
import type {Report} from './Conformance'
import {Docs, docs} from './Docs'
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
    Static.css(site + '/code.module.css', site) +
    Static.css(site + '/conformance.module.css', site)
)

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
        A modular DOM and a browser built on it.{' '}
        <span>Create fast, small native binaries with JSX and CSS.</span>
      </h1>
      <div class={styles.parts}>
        <section>
          <h3>Browser</h3>
          <p>Test drive an alpha build. Not ready for daily use.</p>
          <div class={styles.download}>
            <Download os="mac" name="macOS" file="macos-universal.zip" />
            <details>
              <summary class={styles.pill}>Other</summary>
              <div>
                <Download os="windows" name="Windows" file="win32-x64.exe" />
                <Download os="linux" name="Linux" file="linux-x64.tar.gz" />
                <p>
                  Windows will warn you that the app isn't signed. Click More
                  info, then Run anyway.
                </p>
              </div>
            </details>
          </div>
          <script src={file('download.js')}></script>
        </section>
        <section>
          <h3>Build</h3>
          <p>Compile JSX and CSS ahead of time to tiny, fast binaries.</p>
          <a href="docs/build/">Get started</a>
        </section>
        <section>
          <h3>Headless</h3>
          <p>Render HTML to PDF or PNG. Drive webpages via CDP.</p>
          <a href="docs/headless/">Get started</a>
        </section>
      </div>
    </header>
    <section class={styles.browser} data-scene="browser">
      <Window />
      <script src={file('tabs.js')}></script>
      <script src={file('rise.js')}></script>
    </section>
    <section class={styles.build} data-scene="build">
      <h2>
        <b>helder</b> build
        <span>Native apps in TypeScript</span>
      </h2>
      <p>
        Build your interface with HTML, CSS and signals. It runs on macOS,
        Windows, Linux, iOS, Android and the web.{' '}
        <a href="docs/build/">Read the docs</a>
      </p>
      <code>npx helder@next new hello</code>
    </section>
    <section class={styles.headless} data-scene="headless">
      <h2>
        <b>helder</b> headless
        <span>Web pages to images and PDF</span>
      </h2>
      <p>
        Give it HTML or a URL, from Node or Bun. Works with Playwright.{' '}
        <a href="docs/headless/">Read the docs</a>
      </p>
      <code>npm install @helder.build/headless</code>
    </section>
    <footer class={styles.footer}>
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
    <Head
      title="Helder"
      about="A modular DOM and a browser built on it. Create fast, small native binaries with JSX and CSS."
      root=""
    />,
    body
  )
)
for (const doc of docs)
  Static.write(
    `${out}/docs/${doc.name}/index.html`,
    Static.html(
      <Head title={doc.title + ' docs'} about={doc.about} root="../../" />,
      <Docs doc={doc} repo={repo} />
    )
  )
if (counts)
  Static.write(
    out + '/conformance/index.html',
    Static.html(
      <Head
        title="Conformance - Helder"
        about="Helder's results on Web Platform Tests and test262."
        root="../"
      />,
      <Conformance report={JSON.parse(counts) as Report} repo={repo} />
    )
  )
console.log('site written to ' + out)
