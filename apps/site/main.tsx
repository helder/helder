import {args} from 'helder/app'
import {Static} from './engine/Static.hx'
import styles from './site.module.css'

const repo = 'https://github.com/helder/helder'
const title = 'Helder'
const about = 'Helder is a modular browser engine.'

function Shot(props: {name: string; alt: string}) {
  return (
    <img
      class={styles.shot}
      src={props.name + '.webp'}
      alt={props.alt}
      width="2560"
      height="1600"
    />
  )
}

const head = (
  <>
    <meta charset="utf-8" />
    <meta name="viewport" content="width=device-width, initial-scale=1" />
    <title>{title}</title>
    <meta name="description" content={about} />
    <link rel="stylesheet" href="site.css" />
  </>
)

const body = (
  <main class={styles.page}>
    <header>
      <h1>Helder</h1>
      <p>
        A modular browser engine, written from scratch. The browser built on it
        runs on macOS, Windows and Linux.
      </p>
      <p>
        <a href={repo + '/releases/tag/alpha'}>Download the alpha</a>
      </p>
      <div class={styles.shots}>
        <Shot name="wikipedia" alt="Helder showing a Wikipedia article" />
        <Shot name="desk" alt="A new tab in Helder" />
        <Shot name="desk-dark" alt="A new tab in Helder, dark" />
      </div>
    </header>
    <section class={styles.section}>
      <h2>Helder Build</h2>
      <p>
        A toolkit for native apps in TypeScript. Write HTML and CSS, compile to
        native code for desktop and phones, or to WebAssembly for the web.
      </p>
      <p>
        <code>npm install helder@next</code>
      </p>
      <p>
        <a href="https://helder.build">helder.build</a>
      </p>
    </section>
    <section class={styles.section}>
      <h2>Helder Headless</h2>
      <p>
        Screenshots, PDFs, social images and browser automation without
        Chromium. One small native binary, which Puppeteer and Playwright can
        drive.
      </p>
      <p>
        <code>npm install @helder.build/headless</code>
      </p>
      <p>Coming to npm soon.</p>
    </section>
  </main>
)

// Run from the repository: bun run helder run apps/site [-- <out>]
const site = 'apps/site'
const out = args()[0] ?? 'bin/site'
Static.copy(site + '/public', out)
Static.write(out + '/site.css', Static.css(site + '/site.module.css', site))
Static.write(out + '/index.html', Static.html(head, body))
console.log('site written to ' + out)
