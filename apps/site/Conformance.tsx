import {Page} from './Docs'
import styles from './conformance.module.css'

interface Suite {
  name: string
  pass: number
  total: number
  files?: number
  filesPass?: number
  skipped: number
}

interface Results {
  revision: string
  suites: Array<Suite>
}

// tests/conformance.mjs writes it
export interface Report {
  date: string
  commit: string
  wpt: Results
  test262: Results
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
      <span>
        {group(props.pass)} of {group(props.total)} {props.of}
      </span>
    </div>
  )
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
        {props.suites.map(suite => (
          <tr
            style={`background-size: ${suite.total ? (suite.pass / suite.total) * 100 : 0}% 2px, 100% 2px`}
          >
            <td>{suite.name}</td>
            {props.files && (
              <td>
                {group(suite.filesPass ?? 0)} / {group(suite.files ?? 0)}
              </td>
            )}
            <td>
              {group(suite.pass)} / {group(suite.total)}
            </td>
            <td>{percent(suite.pass, suite.total)}</td>
          </tr>
        ))}
      </tbody>
    </table>
  )
}

export function Conformance(props: {report: Report; repo: string}) {
  const {date, commit, wpt, test262} = props.report
  return (
    <Page
      title="Conformance"
      root="../"
      repo={props.repo}
      sections={[
        {id: 'wpt', title: 'Web Platform Tests'},
        {id: 'test262', title: 'test262'}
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
              total={sum(wpt.suites, s => s.files ?? 0)}
              of="test files"
            />
            <Total
              pass={sum(wpt.suites, s => s.pass)}
              total={sum(wpt.suites, s => s.total)}
              of="subtests"
            />
          </div>
          <p>
            This counts the suites listed below, not all of WPT, at revision{' '}
            <a href={'https://github.com/web-platform-tests/wpt/tree/' + wpt.revision}>
              {wpt.revision.slice(0, 9)}
            </a>
            . A file passes when all of its subtests pass.{' '}
            {group(sum(wpt.suites, s => s.skipped))} files are skipped and not
            counted.
          </p>
          <Suites suites={wpt.suites} files={true} of="Subtests" />
        </section>
        <section>
          <h2 id="test262">test262</h2>
          <div class={styles.totals}>
            <Total
              pass={sum(test262.suites, s => s.pass)}
              total={sum(test262.suites, s => s.total)}
              of="tests"
            />
          </div>
          <p>
            Run at revision{' '}
            <a href={'https://github.com/tc39/test262/tree/' + test262.revision}>
              {test262.revision.slice(0, 9)}
            </a>
            . {group(sum(test262.suites, s => s.skipped))} tests are skipped and
            not counted.
          </p>
          <Suites suites={test262.suites} files={false} of="Tests" />
        </section>
      </>
    </Page>
  )
}
