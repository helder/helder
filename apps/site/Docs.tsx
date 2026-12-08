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

const playwright = `import {launchCdp} from '@helder.build/headless'
import {chromium} from 'playwright-core'

const server = await launchCdp()
const browser = await chromium.connectOverCDP(server.wsUrl)
const page = await browser.contexts()[0].newPage()
await page.goto('https://example.com')
await page.screenshot({path: 'example.png'})
await browser.close()
await server.close()`

export const docs: Array<Doc> = [
  {
    name: 'build',
    title: 'helder build',
    about: 'Write native apps in TypeScript, JSX and CSS.',
    sections: [
      {id: 'install', title: 'Install'},
      {id: 'start', title: 'Get started'},
      {id: 'features', title: 'How it works'}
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
        <h2 id="start">Get started</h2>
        <p>
          A new project starts with <code>src/main.tsx</code>:
        </p>
        <Code text={counter} />
        <p>Start it. Save a file and the window updates, with its state kept.</p>
        <Shell text="npx helder dev" />
        <p>Build a release for your own computer, the web or Android:</p>
        <Shell text={'npx helder build\nnpx helder build --target web\nnpx helder build --target android'} />
        <h2 id="features">How it works</h2>
        <p>
          You write regular HTML elements and CSS modules, and keep your state in
          signals. TypeScript checks everything, including the class names in
          your CSS.
        </p>
        <p>
          Only the parts of the engine your app uses end up in the binary. The
          counter above comes out at 6 MB.
        </p>
        <p>
          You can build for every platform from the computer you're on, without
          Xcode or the Android SDK. When you're ready to ship,{' '}
          <code>helder publish</code> signs your app and uploads it to TestFlight
          or Google Play.
        </p>
        <p>
          For more examples and an online editor, see{' '}
          <a href="https://helder.build">helder.build</a>.
        </p>
      </>
    )
  },
  {
    name: 'headless',
    title: 'helder headless',
    about: 'Render HTML to PNG and PDF from Node and Bun.',
    sections: [
      {id: 'install', title: 'Install'},
      {id: 'start', title: 'Get started'},
      {id: 'playwright', title: 'Playwright'},
      {id: 'features', title: 'What else you can do'}
    ],
    body: () => (
      <>
        <p>
          Helder Headless turns HTML or a URL into a PNG or PDF, from Node or
          Bun. It runs the page's JavaScript like a browser would. It's one
          native binary of about 20 MB.
        </p>
        <h2 id="install">Install</h2>
        <Shell text="npm install @helder.build/headless" />
        <p>
          Works on macOS, Windows and Linux. On Linux you need glibc, so use an
          image like <code>node:24-slim</code>.
        </p>
        <h2 id="start">Get started</h2>
        <Code text={images} />
        <h2 id="playwright">Playwright</h2>
        <p>
          <code>launchCdp()</code> starts a DevTools server that Playwright can
          connect to:
        </p>
        <Code text={playwright} />
        <h2 id="features">What else you can do</h2>
        <p>
          If you make social images with <code>@vercel/og</code>, there's an{' '}
          <code>ImageResponse</code> here that works the same way.
        </p>
        <p>
          PDFs follow your print CSS, with the page size and margins you want, and
          people can still select and search the text.
        </p>
        <p>
          <code>frames()</code> renders a CSS animation frame by frame, so you can
          turn it into a video. <code>tree()</code> gives you the page's
          accessibility tree, which is useful for tests and AI agents.
        </p>
        <p>
          On a server, create one <code>Renderer</code> and reuse it. It keeps a
          few workers running, so pages render in parallel.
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
          <h1>
            {title.startsWith('helder ') ? (
              <>
                <b>helder</b>
                {title.slice(6)}
              </>
            ) : (
              <b>{title}</b>
            )}
          </h1>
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
