#!/usr/bin/env node
// Installs, updates and removes Jay.app. No dependencies, no sudo, nothing runs at npm install time.
import { createHash } from 'node:crypto'
import { execFileSync } from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'

const REPO = 'midhunprahash-ui/jay-browser'
const ID = 'io.github.midhunprahash-ui.jay'
const MIN_MACOS = 15
const HELP = `Jay, the browser that remembers what you read.

  npx github:${REPO}                 install or update Jay, then open it
  npx github:${REPO} uninstall       remove Jay and keep what it remembers
  npx github:${REPO} uninstall --delete-data
                                     remove Jay and everything it remembers

  --dir <folder>   install into this folder instead of Applications
  --no-open        do not open Jay afterwards
  --help           show this

Jay is signed on the build machine but not checked by Apple. This installer
compares the download with the checksum published beside it and stops if they differ.`

class Stop extends Error {}
const stop = m => { throw new Stop(m) }
const run = (cmd, args) => execFileSync(cmd, args, { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] }).trim()
const works = f => { try { f(); return true } catch { return false } }
const sleep = ms => new Promise(r => setTimeout(r, ms))

function options(argv) {
  const o = { command: 'install', open: true, deleteData: false, dir: null }
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i]
    if (a === '--help' || a === '-h' || a === 'help') o.command = 'help'
    else if (a === 'install' || a === 'uninstall') o.command = a
    else if (a === '--delete-data') o.deleteData = true
    else if (a === '--no-open') o.open = false
    else if (a === '--dir') { o.dir = argv[++i]; if (!o.dir) stop('--dir needs a folder.') }
    else stop(`Jay's installer does not know "${a}". Try --help.`)
  }
  if (o.deleteData && o.command !== 'uninstall') stop('--delete-data only goes with uninstall.')
  return o
}

function checkMac() {
  if (process.platform !== 'darwin') stop('Jay is a Mac app. It does not run on this system yet.')
  const v = run('/usr/bin/sw_vers', ['-productVersion'])
  if (parseInt(v, 10) < MIN_MACOS) stop(`Jay needs macOS ${MIN_MACOS} or later. This Mac has ${v}.`)
}

const bundleID = app => { try { return run('/usr/bin/plutil', ['-extract', 'CFBundleIdentifier', 'raw', '-o', '-', path.join(app, 'Contents/Info.plist')]) } catch { return null } }
const present = p => { try { fs.lstatSync(p); return true } catch { return false } }

/** Applications if this person can write there, otherwise their own Applications folder. */
function target(dir) {
  if (dir) { fs.mkdirSync(dir, { recursive: true }); return path.join(fs.realpathSync(dir), 'Jay.app') }
  const own = path.join(os.homedir(), 'Applications')
  const shared = '/Applications/Jay.app'
  const canWrite = works(() => fs.accessSync('/Applications', fs.constants.W_OK)) && (!present(shared) || works(() => fs.accessSync(shared, fs.constants.W_OK)))
  if (canWrite) return shared
  fs.mkdirSync(own, { recursive: true })
  return path.join(own, 'Jay.app')
}

/** Only ever replaces or removes a Jay.app that really is Jay. */
function mustBeJay(app) {
  if (fs.lstatSync(app).isSymbolicLink() || bundleID(app) !== ID) stop(`${app} is a different app. It was left alone.`)
}

function running(app) {
  const exe = path.join(app, 'Contents/MacOS/Jay')
  return run('/bin/ps', ['-axo', 'pid=,comm=']).split('\n').map(l => l.trim().match(/^(\d+)\s+(.*)$/)).filter(m => m && m[2] === exe).map(m => Number(m[1]))
}

/** Jay treats this signal like Cmd-Q: it saves its tabs first, and may ask about downloads. */
async function quit(app) {
  const pids = running(app)
  if (!pids.length) return
  console.log('Asking Jay to quit...')
  for (const p of pids) works(() => process.kill(p, 'SIGTERM'))
  for (let i = 0; i < 80 && running(app).length; i++) await sleep(250)
  if (running(app).length) stop('Jay is still open. Quit it, then run this again. Nothing was changed.')
}

async function get(url) {
  const local = u => u.protocol === 'http:' && ['127.0.0.1', 'localhost'].includes(u.hostname)
  const from = new URL(url)
  if (from.protocol !== 'https:' && !local(from)) stop('Jay is only downloaded over HTTPS.')
  let r
  try { r = await fetch(url) } catch (e) { stop(`The download did not start. Check the connection. (${e.cause?.code ?? e.message})`) }
  const end = new URL(r.url || url)
  if (end.protocol !== 'https:' && !(local(from) && local(end))) stop('The download was sent to an address without HTTPS, so it was stopped.')
  if (r.status === 404) stop('There is no Jay release to download yet.')
  if (!r.ok) stop(`The download failed with status ${r.status}.`)
  return Buffer.from(await r.arrayBuffer())
}

async function install(o) {
  const base = process.env.JAY_RELEASE_URL ?? `https://github.com/${REPO}/releases/latest/download`
  const app = target(o.dir)
  if (present(app)) mustBeJay(app)
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'jay-install-'))
  let staged, old
  try {
    console.log('Downloading Jay...')
    const wanted = (await get(`${base}/Jay.zip.sha256`)).toString('utf8').trim().split(/\s+/)[0].toLowerCase()
    if (!/^[0-9a-f]{64}$/.test(wanted)) stop('The published checksum could not be read. Nothing was installed.')
    const zip = await get(`${base}/Jay.zip`)
    if (createHash('sha256').update(zip).digest('hex') !== wanted) stop('The download does not match its published checksum. Nothing was installed.')
    fs.writeFileSync(path.join(tmp, 'Jay.zip'), zip)
    const out = path.join(tmp, 'out')
    run('/usr/bin/ditto', ['-x', '-k', path.join(tmp, 'Jay.zip'), out])
    const fresh = path.join(out, 'Jay.app')
    if (bundleID(fresh) !== ID || !works(() => run('/usr/bin/codesign', ['--verify', '--deep', '--strict', fresh]))) stop('The download is not a complete copy of Jay. Nothing was installed.')
    const chip = works(() => run('/usr/sbin/sysctl', ['-n', 'hw.optional.arm64'])) && run('/usr/sbin/sysctl', ['-n', 'hw.optional.arm64']) === '1' ? 'arm64' : 'x86_64'
    if (!run('/usr/bin/file', ['-b', path.join(fresh, 'Contents/MacOS/Jay')]).includes(chip)) stop('This release of Jay does not run on this Mac\'s processor.')

    // Copy beside the old app first, so that the swap is two renames.
    staged = path.join(path.dirname(app), `.Jay-new-${process.pid}.app`)
    run('/usr/bin/ditto', [fresh, staged])
    if (present(app)) {
      await quit(app)
      old = path.join(path.dirname(app), `.Jay-old-${process.pid}.app`)
      fs.renameSync(app, old)
    }
    try { fs.renameSync(staged, app) } catch (e) { if (old) { fs.renameSync(old, app); old = null } throw e }
    const updated = Boolean(old)
    if (old) fs.rmSync(old, { recursive: true, force: true })
    old = null
    console.log(`${updated ? 'Updated' : 'Installed'} Jay in ${path.dirname(app)}.`)
    if (o.open) run('/usr/bin/open', [app])
  } finally {
    if (staged) fs.rmSync(staged, { recursive: true, force: true })
    fs.rmSync(tmp, { recursive: true, force: true })
  }
}

async function uninstall(o) {
  const apps = (o.dir ? [path.join(path.resolve(o.dir), 'Jay.app')] : ['/Applications/Jay.app', path.join(os.homedir(), 'Applications/Jay.app')]).filter(present)
  for (const app of apps) mustBeJay(app)
  for (const app of apps) { await quit(fs.realpathSync(app)); fs.rmSync(app, { recursive: true }); console.log(`Removed ${app}.`) }
  if (!apps.length) console.log('Jay is not installed.')
  const lib = path.join(os.homedir(), 'Library')
  const data = path.join(lib, 'Application Support/Jay')
  if (o.deleteData) {
    for (const p of [data, `${lib}/WebKit/${ID}`, `${lib}/Caches/${ID}`, `${lib}/HTTPStorages/${ID}`, `${lib}/HTTPStorages/${ID}.binarycookies`, `${lib}/Preferences/${ID}.plist`]) fs.rmSync(p, { recursive: true, force: true })
    console.log('Deleted everything Jay remembered.')
  } else if (present(data)) console.log(`What Jay remembers is still in ${data}.`)
}

try {
  const o = options(process.argv.slice(2))
  if (o.command === 'help') console.log(HELP)
  else { checkMac(); await (o.command === 'install' ? install(o) : uninstall(o)) }
} catch (e) {
  console.error(e instanceof Stop ? e.message : `Something went wrong: ${e.message}`)
  process.exitCode = 1
}
