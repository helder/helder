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
          Helder Build turns TypeScript, JSX and CSS into native apps for macOS,
          Windows, Linux, iOS and Android. It builds for the web too, as
          WebAssembly. Helder draws the app itself, so there's no browser inside.
        </p>
        <h2 id="install">Install</h2>
        <Shell text={'npx helder@next new hello\ncd hello\nnpm install'} />
        <p class={styles.note}>
          This is a preview. The API will change. The package on npm is still
          an older version, with different UI elements.
        </p>
        <h2 id="start">Get started</h2>
        <p>
          A new project starts with <code>src/main.tsx</code>:
        </p>
        <Code text={counter} />
        <p>Start it. Save a file and the window updates, with its state kept.</p>
        <Shell text="npx helder dev" />
        <p>Build a release for your own computer, the web or Android:</p>
        <Shell text={'npx helder build\nnpx helder build --target web\nnpx helder build --target android'} />
        <h2 id="features">What it can do</h2>
        <p>
          Use HTML elements and CSS modules, with signals for state. TypeScript
          checks all of it, down to the class names in your CSS.
        </p>
        <p>
          Your app only includes the parts of the engine it uses. The counter
          above is a single 6 MB file.
        </p>
        <p>
          You can build for every platform from one computer. Android and iOS
          builds don't need the Android SDK or Xcode.
        </p>
        <p>
          <code>helder publish</code> signs a release and uploads it to TestFlight
          or Google Play.
        </p>
        <p>
          There are more examples and an online editor at{' '}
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
          Helder Headless turns HTML or a URL into a PNG or PDF, from Node or
          Bun. It runs the page's JavaScript like a browser would. It's one
          native binary of about 20 MB, and you don't need Chromium.
        </p>
        <h2 id="install">Install</h2>
        <Shell text="npm install @helder.build/headless" />
        <p>
          Works on macOS, Windows and Linux. On Linux you need glibc, so use an
          image like <code>node:24-slim</code>. Alpine won't work.
        </p>
        <p class={styles.note}>This is an alpha. The API can change.</p>
        <h2 id="start">Get started</h2>
        <Code text={images} />
        <h2 id="puppeteer">Puppeteer and Playwright</h2>
        <p>
          <code>launchCdp()</code> starts a DevTools server that Puppeteer and
          Playwright can connect to:
        </p>
        <Code text={puppet} />
        <h2 id="features">What it can do</h2>
        <p>
          <code>png()</code> takes a URL or an HTML string.{' '}
          <code>ImageResponse</code> works like the one in{' '}
          <code>@vercel/og</code>.
        </p>
        <p>
          <code>pdf()</code> supports page sizes, margins and print CSS. You can
          select and search the text.
        </p>
        <p>
          <code>frames()</code> gives you every frame of a CSS animation as a PNG.
          You get the same frames every time.
        </p>
        <p>
          <code>tree()</code> returns the accessibility tree, with the role, name
          and position of each element. It's handy for tests and agents.
        </p>
        <p>
          On a server, use a <code>Renderer</code>. It keeps a few workers running
          and spreads the work over them.
        </p>
      </>
    )
  }
]

interface PageProps {
  title: string
  root: string
  repo: string
  sections: Array<{id: string; title: string}>
  children: JSX.Element
}

export function Page(props: PageProps) {
  const {title, root, repo, sections} = props
  const pages = [
    ...docs.map(doc => ({title: doc.title, path: `docs/${doc.name}/`})),
    {title: 'Conformance', path: 'conformance/'}
  ]
  return (
    <div class={styles.sheet}>
      <div class={styles.page}>
        <nav>
          <a href={root}>
            <img src={root + file('logo.svg')} alt="Helder" width="132" />
          </a>
          <ul>
            {pages.map(page => (
              <li>
                <a
                  href={root + page.path}
                  class={page.title === title ? styles.open : ''}
                >
                  {page.title}
                </a>
                {page.title === title && (
                  <ul>
                    {sections.map(section => (
                      <li>
                        <a href={'#' + section.id}>{section.title}</a>
                      </li>
                    ))}
                  </ul>
                )}
              </li>
            ))}
            <li>
              <a href={repo}>GitHub</a>
            </li>
          </ul>
        </nav>
        <main>
          <h1>{title}</h1>
          {props.children}
        </main>
      </div>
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
    <Page title={doc.title} root="../../" repo={repo} sections={doc.sections}>
      {doc.body()}
    </Page>
  )
}
