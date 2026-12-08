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
    about: 'Native apps in TypeScript, HTML and CSS.',
    sections: [
      {id: 'install', title: 'Install'},
      {id: 'start', title: 'Get started'},
      {id: 'features', title: 'What it can do'}
    ],
    body: () => (
      <>
        <p>
          Helder Build compiles TypeScript, HTML and CSS to native programs for
          macOS, Windows, Linux, iOS and Android, and to WebAssembly. Helder's
          engine draws the app, so no browser is shipped with it.
        </p>
        <h2 id="install">Install</h2>
        <pre>{'npx helder@next new hello\ncd hello\nnpm install'}</pre>
        <p class={styles.note}>
          This is a preview and its API still changes. The package on npm is
          older than this page: <code>helder new</code> there makes a project
          with the previous UI elements.
        </p>
        <h2 id="start">Get started</h2>
        <p>
          A new project has one file, <code>src/main.tsx</code>:
        </p>
        <pre>{counter}</pre>
        <p>Run it. The window reloads when you save, and keeps its state.</p>
        <pre>npx helder dev</pre>
        <p>Make a release, for this computer or another platform:</p>
        <pre>{'npx helder build\nnpx helder build --target web\nnpx helder build --target android'}</pre>
        <h2 id="features">What it can do</h2>
        <p>
          <strong>Interfaces.</strong> HTML elements, CSS modules and signals,
          checked by TypeScript.
        </p>
        <p>
          <strong>Small programs.</strong> A build has only the parts of the
          engine the app uses. The counter is one file of 6 MB.
        </p>
        <p>
          <strong>Every platform from one computer.</strong> Android and iOS
          apps are built without the Android SDK or Xcode.
        </p>
        <p>
          <strong>Publishing.</strong> <code>helder publish</code> signs a
          release and uploads it to TestFlight or Google Play.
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
    about: 'Images and PDFs of web pages, from Node and Bun.',
    sections: [
      {id: 'install', title: 'Install'},
      {id: 'start', title: 'Get started'},
      {id: 'puppeteer', title: 'Puppeteer and Playwright'},
      {id: 'features', title: 'What it can do'}
    ],
    body: () => (
      <>
        <p>
          Helder Headless makes images and PDFs of HTML or a URL. It is a native
          program of about 20 MB, used from Node or Bun, and needs no Chrome.
        </p>
        <h2 id="install">Install</h2>
        <pre>npm install @helder.build/headless</pre>
        <p>
          For macOS, Windows and Linux with glibc, such as{' '}
          <code>node:24-slim</code>. Alpine does not work.
        </p>
        <p class={styles.note}>This is an alpha and its API can change.</p>
        <h2 id="start">Get started</h2>
        <pre>{images}</pre>
        <h2 id="puppeteer">Puppeteer and Playwright</h2>
        <p>
          It speaks the Chrome DevTools Protocol, so both can connect to it:
        </p>
        <pre>{puppet}</pre>
        <h2 id="features">What it can do</h2>
        <p>
          <strong>Images.</strong> <code>png()</code> of a page or of markup.{' '}
          <code>ImageResponse</code> takes what <code>@vercel/og</code> does.
        </p>
        <p>
          <strong>PDF.</strong> <code>pdf()</code> with page sizes, margins and
          CSS for print. Text stays text.
        </p>
        <p>
          <strong>Animations.</strong> <code>frames()</code> gives each frame of
          a CSS animation as a PNG, the same on every run.
        </p>
        <p>
          <strong>Reading pages.</strong> <code>tree()</code> gives a page's
          roles, names and positions, after its scripts have run.
        </p>
        <p>
          <strong>Servers.</strong> A <code>Renderer</code> keeps several
          workers running and divides the work.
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
          <img src={'../../' + file('logo.svg')} alt="Helder" width="104" />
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
