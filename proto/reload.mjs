// How long from saving a clip until the running program draws the new version?
//   node proto/reload.mjs <path to blood 0.0.23> [edits of each kind]
// BLOOD_DAEMON=0 measures without the compiler's daemon.
// Works in a temporary folder. TMPDIR=/dev/shm keeps the compiler's cache in memory on Linux.
import { execFile, execFileSync, spawn } from 'node:child_process'
import { cpSync, mkdtempSync, readFileSync, rmSync, watch, writeFileSync } from 'node:fs'
import { loadavg, tmpdir } from 'node:os'
import { join } from 'node:path'
import { createInterface } from 'node:readline'

const blood = process.argv[2] ?? 'blood', times = Number(process.argv[3] ?? 10)
const home = mkdtempSync(join(tmpdir(), 'bloodline-')), dir = join(home, 'project'), clip = join(dir, 'title/title.blood')
// The daemon is the compiler staying in memory between builds.
const env = { ...process.env, BLOOD_DAEMON: process.env.BLOOD_DAEMON ?? '1', BLOOD_CACHE_DIR: join(home, 'cache') }
process.on('exit', () => {
  if (env.BLOOD_DAEMON === '1') try { execFileSync(blood, ['daemon', 'stop'], { cwd: dir, env, stdio: 'ignore' }) } catch { /* it never started */ }
  rmSync(home, { recursive: true, force: true })
})
cpSync(join(import.meta.dirname, 'clip'), dir, { recursive: true })
execFileSync('cc', ['-O1', '-o', join(home, 'host'), join(import.meta.dirname, 'host.c'), ...(process.platform === 'linux' ? ['-ldl'] : [])])
const host = spawn(join(home, 'host'), { stdio: ['pipe', 'pipe', 'inherit'] })
const lines = createInterface({ input: host.stdout })[Symbol.asyncIterator]()
const ask = async line => { host.stdin.write(line + '\n'); return (await lines.next()).value }

let version = 0
const build = () => new Promise(done => {
  const out = join(home, `v${++version}.so`)
  execFile(blood, ['build', 'run', '--dev', '--emit', 'cdylib', '-o', out], { cwd: dir, env },
    (error, stdout, stderr) => done(error ? { error: (stderr + stdout).trim() } : { out }))
})

// As in the editor: whoever saves the file knows nothing about us.
let saved = () => {}
const watcher = watch(join(dir, 'title'), (_, name) => { if (name === 'title.blood') saved() })
const save = text => new Promise(done => {
  const from = performance.now()
  saved = async () => {
    saved = () => {}
    if (readFileSync(clip, 'utf8') !== text) throw new Error('the file was read half written')
    const built = await build(), compiled = performance.now() - from
    const picture = built.error ? await ask('draw 1.5') : await ask('load ' + built.out)
    done({ ms: performance.now() - from, compiled, error: built.error, shapes: picture.split(' ')[0], sum: picture.split(' ')[1] })
  }
  writeFileSync(clip, text)
})

const code = readFileSync(clip, 'utf8'), end = '    n.to_u32()\n'
const dot = i => `    bl.put(mut out, mut n, bl.Shape { kind: 1, x: ${i}.0, y: 40.0, w: 9.0, h: 9.0 })\n`
const long = code + Array.from({ length: 60 }, (_, i) => `\npriv fn part${i}(t: f32, mut out: [bl.Shape], mut n: u64) {\n    let u = bl.ease(bl.ramp(t, ${i}.0 * 0.02, 0.4))\n    for i in 0..4 {\n        bl.put(mut out, mut n, bl.Shape { x: bl.mix(0.0, ${i}.0, u) + i.to_f32(), y: ${i}.0, w: 5.0, h: 5.0, a: u })\n    }\n}\n`).join('')
const calls = Array.from({ length: 60 }, (_, i) => `    part${i}(t, mut out, mut n)\n`).join('')
const kinds = {
  'a number': i => code.replace('h: 96.0', `h: ${97 + i}.0`),
  'a new line of code': i => code.replace(end, dot(i + 1) + end),
  'a new function': i => code.replace(end, `    extra${i}(mut out, mut n)\n` + end) + `\npriv fn extra${i}(mut out: [bl.Shape], mut n: u64) {\n${dot(i + 5)}}\n`,
  'a number in a long clip': i => long.replace(end, calls + end).replace('h: 96.0', `h: ${97 + i}.0`),
}
const first = await build()
if (first.error) throw new Error(first.error)
let last = (await ask('load ' + first.out)).split(' ')[1]
console.log(`load ${loadavg()[0].toFixed(0)}, from saving the file to the new picture:`)
for (const [name, make] of Object.entries(kinds)) {
  await save(make(900)) // the first of its kind warms up
  last = undefined
  const all = []
  for (let i = 0; i < times; i++) {
    const got = await save(make(i))
    if (got.error) throw new Error(got.error)
    if (got.sum === last) throw new Error(`${name}: the picture didn't change`)
    last = got.sum; all.push(got)
  }
  all.sort((a, b) => a.ms - b.ms)
  const mid = all[times >> 1]
  console.log(`  ${name.padEnd(25)} best ${all[0].ms.toFixed(0)} ms, middle ${mid.ms.toFixed(0)} ms (${(mid.ms - mid.compiled).toFixed(1)} of it to swap and draw), worst ${all.at(-1).ms.toFixed(0)} ms`)
}
const good = await save(code), bad = await save(code.replace('bl.ease(', 'bl.eaze('))
if (!bad.error || bad.sum !== good.sum) throw new Error('a mistake must leave the old picture alone')
console.log(`  a mistake                 ${bad.ms.toFixed(0)} ms, the old version still plays: ${bad.error.split('\n')[0].slice(0, 90)}`)
watcher.close(); host.stdin.end()
