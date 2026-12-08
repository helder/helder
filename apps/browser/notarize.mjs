// Apple's notarization without a Mac (release-browser.yml):
//   node apps/browser/notarize.mjs <the signed app's zip>
// The zip sent to the notary service by its web API (HELDER_ASC_API_KEY:
// key_id, issuer_id, private_key), waited for, its ticket put in the app as
// `stapler` does (Contents/CodeResources) and the zip written again.
import {execFileSync} from 'node:child_process'
import crypto from 'node:crypto'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import process from 'node:process'

const file = path.resolve(process.argv[2])
const body = fs.readFileSync(file)
const key = JSON.parse(process.env.HELDER_ASC_API_KEY)
const api = 'https://appstoreconnect.apple.com/notary/v2/submissions'
const tickets =
  'https://api.apple-cloudkit.com/database/1/com.apple.gk.ticket-delivery' +
  '/production/public/records/lookup'
const sleep = ms => new Promise(done => setTimeout(done, ms))
const sha256 = data => crypto.createHash('sha256').update(data).digest('hex')
const hmac = (secret, text) =>
  crypto.createHmac('sha256', secret).update(text).digest()

function token() {
  const iat = Math.floor(Date.now() / 1000)
  const head = {alg: 'ES256', kid: key.key_id, typ: 'JWT'}
  const aud = 'appstoreconnect-v1'
  const claims = {iss: key.issuer_id, iat, exp: iat + 900, aud}
  const text = [head, claims]
    .map(part => Buffer.from(JSON.stringify(part)).toString('base64url'))
    .join('.')
  const signer = {key: key.private_key, dsaEncoding: 'ieee-p1363'}
  const signature = crypto.sign('sha256', Buffer.from(text), signer)
  return text + '.' + signature.toString('base64url')
}

// A request, tried again where the network or the server fails
async function request(url, init = {}) {
  for (let left = 5; ; left--) {
    const res = await fetch(url, init).catch(error => ({error}))
    if (res.ok) return res
    const why = res.error ?? `${res.status} ${await res.text()}`
    const final = res.status >= 400 && res.status < 500 && res.status !== 429
    if (final || left === 0) throw new Error(`${new URL(url).host}: ${why}`)
    await sleep(5000)
  }
}

async function notary(url, data) {
  const headers = {authorization: 'Bearer ' + token()}
  if (!data) return (await request(url, {headers})).json()
  headers['content-type'] = 'application/json'
  const init = {method: 'POST', headers, body: JSON.stringify(data)}
  return (await request(url, init)).json()
}

// S3's PUT, signed (AWS Signature Version 4) with what the service lent us
async function upload(to) {
  const host = `${to.bucket}.s3.us-west-2.amazonaws.com`
  const now = new Date().toISOString().replace(/[-:]|\.\d+/g, '')
  const scope = `${now.slice(0, 8)}/us-west-2/s3/aws4_request`
  const headers = {
    host,
    'x-amz-content-sha256': sha256(body),
    'x-amz-date': now,
    'x-amz-security-token': to.awsSessionToken
  }
  const names = Object.keys(headers).join(';')
  const lines = Object.entries(headers).map(([k, v]) => `${k}:${v}\n`)
  const where = '/' + to.object.split('/').map(encodeURIComponent).join('/')
  const canonical = ['PUT', where, '', lines.join(''), names, sha256(body)]
  const text = ['AWS4-HMAC-SHA256', now, scope, sha256(canonical.join('\n'))]
  const secret = scope.split('/').reduce(hmac, 'AWS4' + to.awsSecretAccessKey)
  const signature = hmac(secret, text.join('\n')).toString('hex')
  headers.authorization =
    `AWS4-HMAC-SHA256 Credential=${to.awsAccessKeyId}/${scope}, ` +
    `SignedHeaders=${names}, Signature=${signature}`
  await request(`https://${host}${where}`, {method: 'PUT', headers, body})
}

const {data} = await notary(api, {
  submissionName: path.basename(file),
  sha256: sha256(body)
})
await upload(data.attributes)
console.log('submitted', data.id)

let status = 'In Progress'
for (let i = 0; i < 240 && status === 'In Progress'; i++) {
  await sleep(5000)
  status = (await notary(`${api}/${data.id}`)).data.attributes.status
}
console.log(status)
if (status === 'In Progress') throw new Error('not notarized in 20 minutes')
const logs = await notary(`${api}/${data.id}/logs`)
const log = await (await request(logs.data.attributes.developerLogUrl)).json()
if (status !== 'Accepted') throw new Error(JSON.stringify(log, null, 2))

const {cdhash} = log.ticketContents.find(t => t.cdhash && t.path.endsWith('.app'))
const records = [{recordName: `2/2/${cdhash}`}]
let ticket
for (let i = 0; i < 24 && !ticket; i++) {
  if (i > 0) await sleep(5000)
  const init = {method: 'POST', body: JSON.stringify({records})}
  const found = await (await request(tickets, init)).json()
  ticket = found.records[0].fields?.signedTicket.value
}
if (!ticket) throw new Error(`no ticket for ${cdhash}`)

const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'notarize-'))
execFileSync('unzip', ['-q', file, '-d', dir])
const app = fs.readdirSync(dir).find(name => name.endsWith('.app'))
const bytes = Buffer.from(ticket, 'base64')
fs.writeFileSync(path.join(dir, app, 'Contents/CodeResources'), bytes)
const stapled = path.join(dir, 'stapled.zip')
execFileSync('zip', ['-q', '-r', '-X', stapled, app], {cwd: dir})
fs.copyFileSync(stapled, file)
console.log('stapled', app)
