import {Page} from './Docs'
import styles from './conformance.module.css'

interface Suite {
  name: string
  pass?: number
  total?: number
  files?: number
  filesPass?: number
  skipped: number
  reftest?: boolean
}

interface Results {
  revision: string
  suites: Array<Suite>
  areas?: Array<Area>
}

// all of WPT's test files in a folder
interface Area {
  name: string
  files: number
}

// tests/conformance.mjs writes it
export interface Report {
  date: string
  commit: string
  wpt: Results
  test262: Results
  // (not in the reports before December 2026)
  webgl?: Results
}

function sum(suites: Array<Suite>, count: (suite: Suite) => number): number {
  return suites.reduce((n, suite) => n + count(suite), 0)
}

function group(n: number): string {
  return String(n).replace(/\B(?=(\d{3})+$)/g, ',')
}

// rounded down: 100% is all of them
function percent(pass: number, total: number): string {
  return total ? Math.floor((pass / total) * 1000) / 10 + '%' : '–'
}

function Total(props: {pass: number; total: number; of: string}) {
  return (
    <div>
      <strong>{percent(props.pass, props.total)}</strong>
      <span>{props.of}</span>
      <small>
        {group(props.pass)} of {group(props.total)}
      </small>
    </div>
  )
}

function line(pass: number, total: number): string {
  return `background-size: ${total ? (pass / total) * 100 : 0}% 2px, 100% 2px`
}

function Suites(props: {suites: Array<Suite>; files: boolean; of: string}) {
  return (
    <table class={styles.suites}>
      <thead>
        <tr>
          <th>Suite</th>
          {props.files && <th>Files</th>}
          <th>{props.of}</th>
          <th>Pass</th>
        </tr>
      </thead>
      <tbody>
        {props.suites.map(suite => {
          const p = suite.reftest ? (suite.filesPass ?? 0) : (suite.pass ?? 0)
          const t = suite.reftest ? (suite.files ?? 0) : (suite.total ?? 0)
          return (
            <tr style={line(p, t)}>
              <td>{suite.name}</td>
              {props.files && (
                <td>
                  {group(suite.filesPass ?? 0)} / {group(suite.files ?? 0)}
                </td>
              )}
              <td>
                {suite.reftest
                  ? 'reftests'
                  : `${group(suite.pass ?? 0)} / ${group(suite.total ?? 0)}`}
              </td>
              <td>{percent(p, t)}</td>
            </tr>
          )
        })}
      </tbody>
    </table>
  )
}

function Areas(props: {areas: Array<Area>; suites: Array<Suite>}) {
  return (
    <table class={styles.suites}>
      <thead>
        <tr>
          <th>Folder</th>
          <th>Files run</th>
          <th>Files passed</th>
        </tr>
      </thead>
      <tbody>
        {props.areas.map(area => {
          const suites = props.suites.filter(suite =>
            (suite.name + '/').startsWith(area.name + '/')
          )
          const run = sum(suites, suite => suite.files ?? 0)
          const pass = sum(suites, suite => suite.filesPass ?? 0)
          return (
            <tr style={line(pass, area.files)}>
              <td>{area.name}</td>
              <td>
                {group(run)} / {group(area.files)}
              </td>
              <td>{run ? percent(pass, run) : 'not run'}</td>
            </tr>
          )
        })}
      </tbody>
    </table>
  )
}

function WebGl(props: {results: Results}) {
  const {revision, suites} = props.results
  return (
    <section>
      <h2 id="webgl">WebGL</h2>
      <div class={styles.totals}>
        {['webgl1', 'webgl2'].map(version => {
          const own = suites.filter(s => s.name.startsWith(version + '/'))
          return (
            <Total
              pass={sum(own, s => s.filesPass ?? 0)}
              total={sum(own, s => s.files ?? 0)}
              of={`of the WebGL ${version.slice(5)} pages pass`}
            />
          )
        })}
      </div>
      <p>
        Khronos' conformance suite at revision{' '}
        <a href={'https://github.com/KhronosGroup/WebGL/tree/' + revision}>
          {revision.slice(0, 9)}
        </a>
        , drawn by Mesa on the CPU. A page passes when all of its checks pass.
        The dEQP tests aren't part of this run.
      </p>
      <Suites suites={suites} files={true} of="Checks" />
    </section>
  )
}

export function Conformance(props: {report: Report; repo: string}) {
  const {date, commit, wpt, test262, webgl} = props.report
  const areas = wpt.areas ?? []
  const run = sum(wpt.suites, s => s.files ?? 0)
  const scripts = wpt.suites.filter(s => !s.reftest)
  const reftests = wpt.suites.filter(s => s.reftest)
  return (
    <Page
      title="Conformance"
      root="../"
      repo={props.repo}
      sections={[
        {id: 'wpt', title: 'Web Platform Tests'},
        {id: 'test262', title: 'test262'},
        ...(webgl ? [{id: 'webgl', title: 'WebGL'}] : [])
      ]}
    >
      <>
        <p>
          Run on {date.slice(0, 10)} at commit{' '}
          <a href={props.repo + '/commit/' + commit}>{commit.slice(0, 9)}</a>.
        </p>
        <section>
          <h2 id="wpt">Web Platform Tests</h2>
          <div class={styles.totals}>
            <Total
              pass={sum(wpt.suites, s => s.filesPass ?? 0)}
              total={run}
              of="of the files we run pass"
            />
            <Total
              pass={sum(scripts, s => s.pass ?? 0)}
              total={sum(scripts, s => s.total ?? 0)}
              of="of their subtests pass"
            />
            {areas.length > 0 && (
              <Total
                pass={run}
                total={areas.reduce((n, area) => n + area.files, 0)}
                of="of WPT is in this run so far"
              />
            )}
          </div>
          <p>
            We run the {scripts.length} script suites and {reftests.length}{' '}
            reftest folders below, at revision{' '}
            <a href={'https://github.com/web-platform-tests/wpt/tree/' + wpt.revision}>
              {wpt.revision.slice(0, 9)}
            </a>
            . A script file passes when all of its subtests pass. A reftest
            renders at 800×600 (or on printed pages) and passes when its pixels
            match its WPT reference, or stay within the test's own fuzzy
            tolerance. Another {group(sum(wpt.suites, s => s.skipped))} files in
            these suites are skipped, such as manual tests and scripted
            reftests.
          </p>
          {areas.length > 0 && <input type="checkbox" id="all" class={styles.all} />}
          {areas.length > 0 && <label for="all">Show all of WPT</label>}
          <Suites suites={wpt.suites} files={true} of="Subtests" />
          {areas.length > 0 && <Areas areas={areas} suites={wpt.suites} />}
        </section>
        <section>
          <h2 id="test262">test262</h2>
          <div class={styles.totals}>
            <Total
              pass={sum(test262.suites, s => s.pass ?? 0)}
              total={sum(test262.suites, s => s.total ?? 0)}
              of="of the tests we run"
            />
          </div>
          <p>
            Run at revision{' '}
            <a href={'https://github.com/tc39/test262/tree/' + test262.revision}>
              {test262.revision.slice(0, 9)}
            </a>
            . {group(sum(test262.suites, s => s.skipped))} tests are skipped, and the
            intl402 and staging folders aren't part of this run.
          </p>
          <Suites suites={test262.suites} files={false} of="Tests" />
        </section>
        {webgl && <WebGl results={webgl} />}
      </>
    </Page>
  )
}
