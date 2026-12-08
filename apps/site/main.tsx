import {args} from 'helder/app'
import {Static} from './engine/Static.hx'
import styles from './site.module.css'

const repo = 'https://github.com/helder/helder'
const files = repo + '/releases/download/alpha/Helder-Browser-'
const title = 'Helder'
const about = 'Helder is a modular browser engine.'

function Graphic(props: {
  name: string
  width: number
  height: number
  class?: string
}) {
  return (
    <img
      class={props.class}
      data-focus={props.name}
      src={props.name + '.webp'}
      alt=""
      width={props.width}
      height={props.height}
    />
  )
}

function Download(props: {os: string; name: string; file: string}) {
  return (
    <a class={styles.pill} data-os={props.os} href={files + props.file}>
      <span>Download for </span>
      {props.name}
    </a>
  )
}

const head = (
  <>
    <meta charset="utf-8" />
    <meta name="viewport" content="width=device-width, initial-scale=1" />
    <title>{title}</title>
    <meta name="description" content={about} />
    <meta name="theme-color" content="#f1eaff" />
    <link rel="stylesheet" href="site.css" />
  </>
)

const body = (
  <main class={styles.page}>
    <header class={styles.hero}>
      <Graphic name="sun" width={1600} height={1400} class={styles.sun} />
      <img class={styles.logo} src="logo.svg" alt="Helder" />
      <div class={styles.intro}>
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
    <section class={styles.browser}>
      <Graphic
        name="horizon"
        width={2600}
        height={1000}
        class={styles.horizon}
      />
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
    <div class={styles.art}>
      <Graphic name="e" width={1300} height={1100} />
    </div>
    <section class={styles.text}>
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
    <div class={styles.art + ' ' + styles.right}>
      <Graphic name="d" width={1300} height={1100} />
    </div>
    <section class={styles.text}>
      <h2>
        Helder Headless
        <span>Web pages to images and PDF</span>
      </h2>
      <p>A native binary for Node and Bun. Works with Puppeteer and Playwright.</p>
      <code>npm install @helder.build/headless</code>
    </section>
    <footer class={styles.footer}>
      <img class={styles.logo} src="logo.svg" alt="Helder" />
      <a href={repo}>GitHub</a>
    </footer>
    <script src="focus.js"></script>
  </main>
)

// Run from the repository: bun run helder run apps/site [-- <out>]
const site = 'apps/site'
const out = args()[0] ?? 'bin/site'
Static.copy(site + '/public', out)
Static.write(out + '/site.css', Static.css(site + '/site.module.css', site))
Static.write(out + '/index.html', Static.html(head, body))
console.log('site written to ' + out)
