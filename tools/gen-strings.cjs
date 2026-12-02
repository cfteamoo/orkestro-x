// Turns Orkestro's en.ts / ru.ts into flat Swift string tables for Orkestro X.
// Functions are called with placeholder arguments "{0}", "{1}"…; plural helpers are skipped.
const ts = require('/tmp/i18n/node_modules/typescript')
const fs = require('fs')
function load(file, name) {
  const src = fs.readFileSync(file, 'utf8').replace(/^import .*$/mg, '')
  const js = ts.transpileModule(src, { compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 } }).outputText
  const m = { exports: {} }
  new Function('module', 'exports', 'require', js)(m, m.exports, () => ({}))
  return m.exports[name]
}
function flat(obj, prefix, out, funcs) {
  for (const [k, v] of Object.entries(obj)) {
    const key = prefix ? prefix + '.' + k : k
    if (typeof v === 'string') out[key] = v
    else if (Array.isArray(v)) v.forEach((s, i) => { if (typeof s === 'string') out[key + '.' + i] = s })
    else if (typeof v === 'function') {
      const args = Array.from({ length: v.length }, (_, i) => `{${i}}`)
      try { const r = v(...args); if (typeof r === 'string') { out[key] = r; funcs.push(key) } } catch (e) {}
    } else if (v && typeof v === 'object') flat(v, key, out, funcs)
  }
}
const [, , enFile, ruFile, outDir] = process.argv
for (const [file, name] of [[enFile, 'en'], [ruFile, 'ru']]) {
  const out = {}, funcs = []
  flat(load(file, name), '', out, funcs)
  const esc = (s) => JSON.stringify(s)
  const lines = Object.keys(out).sort().map((k) => `        ${esc(k)}: ${esc(out[k])},`)
  const swift = `// Generated from Orkestro's src/shared/i18n/${name}.ts by tools/gen-strings.cjs, then edited by hand.\n` +
    `// Placeholders: {0}, {1}… (filled by L.t(key, args...)).\n\n` +
    `extension L {\n    static let ${name}: [String: String] = [\n${lines.join('\n')}\n    ]\n}\n`
  fs.writeFileSync(`${outDir}/Strings+${name}.swift`, swift)
  console.log(name, Object.keys(out).length, 'strings,', funcs.length, 'templates')
}
