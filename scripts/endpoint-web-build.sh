#!/bin/bash
# The endpoint's own page (the two-node design's "Readers: trusted page, relayed data, revocation that holds"; contract
# C of REPORT-seamless-remaining.md): the web app as a reader's, in Resources/endpoint-web/, which the endpoint's
# updater copies from the commit's tree into /usr/local/share/vibeswitcher-endpoint/web/ and the endpoint serves by
# exact path. An admitted browser on one of the user's other devices runs these files and no others.
#
# What it makes of WebApp/:
# - Only what app.js imports, followed import by import: nothing else of WebApp/ is in the folder. The mock is left out
#   (app.js imports it only for `?mock`), and so is everything only the left-out modules import (xterm.js in vendor/,
#   js/terminal.js, the settings' and This node's parts, the folder picker's node view).
# - Six modules are the reader's stand-ins (WebApp/reader/, each with why): js/readerbuild.js (READER, the constant
#   true), js/views/composer.js (no message box), js/views/terminal.js (no terminal), js/views/settings.js (no
#   settings), js/views/node.js (no This node screen) and js/images.js (no image).
# - index.html with the reader's policy in its meta tag (the header's, WebSecurityHeaders.servePolicy, less
#   frame-ancestors, which a meta can't carry, plus form-action and Trusted Types, which only tighten it), marked
#   `data-build="reader"`, its preload list the modules of this build.
# - manifest.json: every file's path, SHA-256, size and content type, sorted in bytes (ServePage reads it: the paths
#   admission classifies a reader's request by; nothing outside it is ever served). The manifest isn't served.
# No file is changed on the way but index.html: each is WebApp/'s byte for byte, comments and all, so what is audited
# in WebApp/ is what runs. Refused, naming the file: a link, a name outside [A-Za-z0-9._/-], a type but .js, .css and
# .png, an import that leaves WebApp/ or names no file, and any file that names a worker (the page registers none, and
# its policy says worker-src 'none').
# Reproducible: no date and no machine's name in it. ServeAssetsTests.theCommittedPageIsTodaysBuild fails while the
# checked-in folder isn't what this makes of WebApp/ today: run it at each merge of WebApp/, as webapp-embed.sh.
#
# scripts/endpoint-web-build.sh [--root DIR] [--out DIR] [--with-mock]
#   --with-mock   for screenshots and tests only, never the checked-in folder (it needs --out): the mock's files too,
#                 so the build runs on invented data with `?still` (scripts/e2e/mock-shots.cjs).
set -euo pipefail
export LC_ALL=C
cd "$(dirname "$0")/.."

root=WebApp
out=""
mock=""
while (($#)); do
    case $1 in
        --root) root=${2:?--root takes a folder}; shift 2 ;;
        --out) out=${2:?--out takes a folder}; shift 2 ;;
        --with-mock) mock=1; shift ;;
        *) echo "endpoint-web-build.sh: unknown argument $1 (--root DIR, --out DIR, --with-mock)" >&2; exit 64 ;;
    esac
done
[[ -d $root ]] || { echo "endpoint-web-build.sh: $root isn't a folder" >&2; exit 66; }
[[ -z $mock || -n $out ]] || { echo "endpoint-web-build.sh: --with-mock needs --out (the checked-in folder never holds the mock)" >&2; exit 64; }
out=${out:-Resources/endpoint-web}
command -v node > /dev/null || { echo "endpoint-web-build.sh: node isn't on the PATH (it reads the page's imports; its tests need it too)" >&2; exit 69; }

IFS= read -r -d '' build <<'JS' || true
const fs = require('fs'); const path = require('path'); const crypto = require('crypto');
const [root, out, mock] = process.argv.slice(1);
const refuse = (file, why) => { console.error(`endpoint-web-build.sh: refused ${file}: ${why}`); process.exit(65); };
// A module of the page → the reader's file that takes its place.
const STAND_INS = {
  'js/readerbuild.js': 'reader/readerbuild.js',
  'js/views/composer.js': 'reader/views/composer.js',
  'js/views/terminal.js': 'reader/views/terminal.js',
  'js/views/settings.js': 'reader/views/settings.js',
  'js/views/node.js': 'reader/views/node.js',
  'js/images.js': 'reader/images.js',
};
const TYPES = { '.js': 'text/javascript; charset=utf-8', '.css': 'text/css; charset=utf-8', '.png': 'image/png', '.html': 'text/html; charset=utf-8' };
const WORKERS = ['serviceWorker', 'ServiceWorker', 'SharedWorker', 'new Worker', 'importScripts', 'Worklet', 'registerProtocolHandler'];
const POLICY = "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' data:; connect-src 'self'; worker-src 'none'; base-uri 'none'; "
  + "form-action 'none'; require-trusted-types-for 'script'; trusted-types 'none'";

function read(file) {
  const from = path.join(root, STAND_INS[file] || file);
  let stat;
  try { stat = fs.lstatSync(from); } catch { refuse(file, `no file ${from}`); }
  if (stat.isSymbolicLink()) refuse(file, 'a link');
  if (!stat.isFile()) refuse(file, 'not a plain file');
  return fs.readFileSync(from);
}
// The modules a script names statically (`import … from`, `export … from`, bare `import '…'`) vs on demand (`import('…')`).
function staticImports(source) {
  const found = [];
  const forms = [/\bimport\s*(?:[\w*${},\s]+?\s*from\s*)?['"]([^'"\n]+)['"]/g, /\bexport\s*(?:\*(?:\s*as\s+[\w$]+)?|\{[^}]*\})\s*from\s*['"]([^'"\n]+)['"]/g];
  for (const form of forms) for (const match of source.matchAll(form)) found.push(match[1]);
  return found;
}
function dynamicImports(source) {
  return [...source.matchAll(/\bimport\(\s*['"]([^'"\n]+)['"]\s*\)/g)].map((match) => match[1]);
}
const files = new Map();
const staticFiles = new Set();
function take(file, isStatic = true) {
  const already = files.has(file);
  if (already && (!isStatic || staticFiles.has(file))) return;
  if (!already) {
    if (!/^[A-Za-z0-9._-]+(\/[A-Za-z0-9._-]+)*$/.test(file) || file.split('/').some((part) => part.startsWith('.'))) refuse(file, 'a name outside [A-Za-z0-9._/-]');
    if (!TYPES[path.extname(file)] || path.extname(file) === '.html') refuse(file, 'its type isn’t one the endpoint serves (.js, .css, .png)');
    files.set(file, read(file));
  }
  if (isStatic) staticFiles.add(file);
  if (path.extname(file) !== '.js') return;
  const text = files.get(file).toString('utf8');
  const follow = (named, childStatic) => {
    if (!/^\.\.?\//.test(named)) refuse(file, `it imports ${named}, which isn’t a file of the page`);
    const target = path.posix.normalize(path.posix.join(path.posix.dirname(file), named));
    if (target.startsWith('..') || target.startsWith('reader/')) refuse(file, `it imports ${named}, outside the page`);
    // The mock: only for `?mock` and its kin, never in the endpoint's page.
    // Only app.js's own import of it is left out: any other module that names it is refused, since the page would
    // ask the endpoint for a file it doesn't have.
    if (target === 'js/mock.js' && !mock) {
      if (file !== 'app.js') refuse(file, 'it imports the mock, which the endpoint’s page leaves out');
      return;
    }
    take(target, childStatic);
  };
  for (const named of staticImports(text)) follow(named, isStatic);
  for (const named of dynamicImports(text)) follow(named, false);
}
take('app.js');
take('style.css');
take('icon.png');
for (const standIn of Object.keys(STAND_INS)) if (!files.has(standIn)) refuse(standIn, 'the page no longer imports it: its stand-in stands in for nothing');

// index.html: the page's own, with the reader's policy, its mark and this build's preload list.
let page = fs.readFileSync(path.join(root, 'index.html'), 'utf8');
const swap = (what, pattern, to) => {
  const next = page.replace(pattern, to);
  if (next === page) refuse('index.html', `no ${what} to replace`);
  page = next;
};
swap('policy', /<meta http-equiv="Content-Security-Policy" content="[^"]*">/, `<meta http-equiv="Content-Security-Policy" content="${POLICY}">`);
swap('<html lang="en">', '<html lang="en">', '<html lang="en" data-build="reader">');
const preloads = [...staticFiles].filter((file) => file.endsWith('.js') && file !== 'app.js').sort().map((file) => `<link rel="modulepreload" href="${file}">`).join('\n');
swap('preload list', /(?:<link rel="modulepreload" href="[^"]*">\n)+/, preloads + '\n');
for (const match of page.matchAll(/(?:href|src)="([^"]*)"/g)) {
  if (!files.has(match[1])) refuse('index.html', `it names ${match[1]}, which isn’t in this build`);
}
files.set('index.html', Buffer.from(page, 'utf8'));

for (const [file, body] of files) {
  if (file.endsWith('.png') || (mock && file === 'js/mock.js')) continue;
  const text = body.toString('utf8');
  for (const word of WORKERS) if (text.includes(word)) refuse(file, `it names a worker (${word}): the endpoint’s page registers none`);
  if (/worker/i.test(file)) refuse(file, 'a worker by its name');
}

const sorted = [...files.keys()].sort((a, b) => Buffer.compare(Buffer.from(a), Buffer.from(b)));
const entries = sorted.map((file) => {
  const body = files.get(file);
  return { path: file, sha256: crypto.createHash('sha256').update(body).digest('hex'), bytes: body.length, type: TYPES[path.extname(file)] };
});
files.set('manifest.json', Buffer.from('{"v":1,"files":[\n' + entries.map((entry) => JSON.stringify(entry)).join(',\n') + '\n]}\n', 'utf8'));

// The folder becomes exactly these files: what it held and this build doesn't is removed, what didn't change is left.
function held(folder, under = '') {
  let found = [];
  for (const entry of fs.readdirSync(folder, { withFileTypes: true })) {
    const name = under ? under + '/' + entry.name : entry.name;
    if (entry.isDirectory()) found = found.concat(held(path.join(folder, entry.name), name)); else found.push(name);
  }
  return found;
}
fs.mkdirSync(out, { recursive: true });
for (const old of held(out)) if (!files.has(old)) fs.unlinkSync(path.join(out, old));
for (const [file, body] of files) {
  const to = path.join(out, file);
  fs.mkdirSync(path.dirname(to), { recursive: true });
  let same = false;
  try { same = !fs.lstatSync(to).isSymbolicLink() && fs.readFileSync(to).equals(body); } catch { /* not there yet */ }
  if (same) continue;
  try { fs.unlinkSync(to); } catch { /* not there yet */ }
  fs.writeFileSync(to, body, { mode: 0o644 });
}
const emptied = (folder) => {
  for (const entry of fs.readdirSync(folder, { withFileTypes: true })) if (entry.isDirectory()) emptied(path.join(folder, entry.name));
  if (folder !== out && fs.readdirSync(folder).length === 0) fs.rmdirSync(folder);
};
emptied(out);
console.log(`endpoint-web-build.sh: ${entries.length} files, ${entries.reduce((sum, entry) => sum + entry.bytes, 0)} bytes in ${out}${mock ? ' (with the mock: not the endpoint’s)' : ''}`);
JS

node -e "$build" "$root" "$out" "$mock"
