import {Code, Shell} from './Code'
import {file} from './file'
import styles from './docs.module.css'

export interface Doc {
  name: string
  title: string
  about: string
  sections: Array<{id: string; title: string}>
  body: () => JSX.Element
}

const counter = `import {UiWindow} from 'helder/app'
import {signal} from 'helder/view'

const count = signal(0)

UiWindow.run(
  <main>
    <output>{count}</output>
    <button onClick={() => count(n => n + 1)}>
      +1
    </button>
  </main>,
  {title: 'Counter', width: 320, height: 300}
)`

const images = `import {png, pdf} from '@helder.build/headless'
import {writeFile} from 'node:fs/promises'

const card = await png('<h1>Hello</h1>', {
  width: 1200,
  height: 630
})
await writeFile('card.png', card)

const page = await pdf('https://example.com', {format: 'A4'})
await writeFile('page.pdf', page)`

const puppet = `import {launchCdp} from '@helder.build/headless'
import puppeteer from 'puppeteer-core'

const server = await launchCdp()
const browser = await puppeteer.connect({
  browserWSEndpoint: server.wsUrl
})
const page = await browser.newPage()
await page.goto('https://example.com')
await page.screenshot({path: 'example.png'})
await browser.disconnect()
await server.close()`

export const docs: Array<Doc> = [
  {
    name: 'build',
    title: 'Helder Build',
    about: 'Write native apps in TypeScript, JSX and CSS.',
    sections: [
      {id: 'install', title: 'Install'},
      {id: 'start', title: 'Get started'},
      {id: 'features', title: 'What it can do'}
    ],
    body: () => (
      <>
        <p>
          Helder Build compiles TypeScript, JSX and CSS to native programs for
          macOS, Windows, Linux, iOS and Android, and to WebAssembly. Helder's
          engine draws the app, so no browser ships with it.
        </p>
        <h2 id="install">Install</h2>
        <Shell text={'npx helder@next new hello\ncd hello\nnpm install'} />
        <p class={styles.note}>
          This is a preview and its API still changes. The package on npm is
          older than this page: <code>helder new</code> there makes a project
          with the previous UI elements.
        </p>
        <h2 id="start">Get started</h2>
        <p>
          A new project has one file, <code>src/main.tsx</code>:
        </p>
        <Code text={counter} />
        <p>Run it. The window reloads when you save, and keeps its state.</p>
        <Shell text="npx helder dev" />
        <p>Make a release, for this computer or another platform:</p>
        <Shell text={'npx helder build\nnpx helder build --target web\nnpx helder build --target android'} />
        <h2 id="features">What it can do</h2>
        <p>
          You build the interface from HTML elements, CSS modules and signals.
          TypeScript checks them, the class names of a CSS module included.
        </p>
        <p>
          A build links only the parts of the engine that the app uses. The
          counter above is one file of 6 MB.
        </p>
        <p>
          One computer builds for every platform. Android and iOS apps need
          neither the Android SDK nor Xcode.
        </p>
        <p>
          <code>helder publish</code> signs a release and uploads it to TestFlight
          or Google Play.
        </p>
        <p>
          There are examples and an online editor at{' '}
          <a href="https://helder.build">helder.build</a>.
        </p>
      </>
    )
  },
  {
    name: 'headless',
    title: 'Helder Headless',
    about: 'Render HTML to PNG and PDF from Node and Bun, without Chromium.',
    sections: [
      {id: 'install', title: 'Install'},
      {id: 'start', title: 'Get started'},
      {id: 'puppeteer', title: 'Puppeteer and Playwright'},
      {id: 'features', title: 'What it can do'}
    ],
    body: () => (
      <>
        <p>
          Helder Headless renders HTML or a URL to PNG and PDF, from Node or Bun.
          It runs the page's scripts as a browser does. The package holds one
          native program of about 20 MB and does not need Chromium.
        </p>
        <h2 id="install">Install</h2>
        <Shell text="npm install @helder.build/headless" />
        <p>
          It runs on macOS, Windows and Linux. On Linux it needs glibc, as in{' '}
          <code>node:24-slim</code>. It does not run on Alpine.
        </p>
        <p class={styles.note}>This is an alpha and its API can change.</p>
        <h2 id="start">Get started</h2>
        <Code text={images} />
        <h2 id="puppeteer">Puppeteer and Playwright</h2>
        <p>
          <code>launchCdp()</code> starts a Chrome DevTools Protocol server.
          Puppeteer and Playwright connect to it as they do to Chrome:
        </p>
        <Code text={puppet} />
        <h2 id="features">What it can do</h2>
        <p>
          <code>png()</code> returns a PNG of a URL or of an HTML string.{' '}
          <code>ImageResponse</code> takes the same arguments as the one in{' '}
          <code>@vercel/og</code>.
        </p>
        <p>
          <code>pdf()</code> returns a PDF with the page size and margins you set,
          and applies CSS for print. Text stays text in the PDF.
        </p>
        <p>
          <code>frames()</code> returns each frame of a CSS animation as a PNG. The
          frames are the same on every run.
        </p>
        <p>
          <code>tree()</code> returns the accessibility tree of a page, with the
          role, name and position of each element. It reads the tree after the
          page's scripts run.
        </p>
        <p>
          A <code>Renderer</code> keeps several workers running and divides the work
          between them. Use it on a server that renders many pages.
        </p>
      </>
    )
  }
]

export function Sheet(props: {children: JSX.Element}) {
  return (
    <div class={styles.sheet}>
      {props.children}
      <footer>
        <i />
        <i />
      </footer>
    </div>
  )
}

export function Docs(props: {doc: Doc; repo: string}) {
  const {doc, repo} = props
  return (
    <div class={styles.page}>
      <nav>
        <a href="../../">
          <img src={'../../' + file('logo.svg')} alt="Helder" width="132" />
        </a>
        <ul>
          {docs.map(other => (
            <li>
              <a href={`../${other.name}/`} class={other === doc ? styles.open : ''}>
                {other.title}
              </a>
              {other === doc && (
                <ul>
                  {doc.sections.map(section => (
                    <li>
                      <a href={'#' + section.id}>{section.title}</a>
                    </li>
                  ))}
                </ul>
              )}
            </li>
          ))}
          <li>
            <a href="../../conformance/">Conformance</a>
          </li>
          <li>
            <a href={repo}>GitHub</a>
          </li>
        </ul>
      </nav>
      <main>
        <h1>{doc.title}</h1>
        {doc.body()}
      </main>
    </div>
  )
}
