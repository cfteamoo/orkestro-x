// Fixture vaults written the way Orkestro writes them (Node crypto + @node-rs/argon2).
const crypto = require('crypto')
const { hashRaw, Algorithm } = require('/tmp/i18n/node_modules/@node-rs/argon2')
const fs = require('fs')
const out = process.argv[2]
function enc(text, key) {
  const iv = crypto.randomBytes(12)
  const c = crypto.createCipheriv('aes-256-gcm', key, iv)
  const ct = Buffer.concat([c.update(text, 'utf8'), c.final()])
  return { ct: ct.toString('base64'), iv: iv.toString('base64'), tag: c.getAuthTag().toString('base64') }
}
function vault(key, kdf) {
  return {
    app: 'orkestro', schema: 2, kdf,
    sentinel: enc('orkestro-vault-ok', key),
    nodes: [
      { id: 'f1', kind: 'folder', name: 'Acme', parentId: null, order: 0, vpn: 'Acme VPN', collapsed: true },
      { id: 'r1', kind: 'rdp', name: 'DC01', parentId: 'f1', order: 0, host: '10.0.0.5', port: 3389, username: 'admin', domain: 'ACME', password: enc('P@ss wörd', key), gfx: 'noh264', foreign: { Color: 'red' } },
      { id: 's1', kind: 'ssh', name: 'web', parentId: 'f1', order: 1, host: 'web.acme.test', port: 2222, username: 'root', password: null, futureField: [1, true, 'x'] },
      { id: 'p1', kind: 'ftp', name: 'files', parentId: null, order: 1, host: 'ftp.test', port: 21, username: 'u', password: enc('ftp-pass', key), encryption: 'explicit' }
    ],
    settings: { language: 'ru', theme: 'dark', rdpMods: { cmd: 'win' }, sort: 'manual', someNewSetting: 42 },
    trust: enc(JSON.stringify([{ kind: 'ssh', host: 'web.acme.test', port: 2222, fingerprint: 'SHA256:abc', keyType: 'ssh-ed25519', savedAt: '2026-12-01T00:00:00.000Z' }]), key)
  }
}
const key = crypto.randomBytes(32)
fs.writeFileSync(out + '/key-vault.orkestro', JSON.stringify(vault(key, null), null, 2))
fs.writeFileSync(out + '/key-vault.key', key.toString('base64'))
;(async () => {
  const kdf = { memoryCost: 19456, timeCost: 2, parallelism: 1, salt: crypto.randomBytes(16).toString('base64') }
  const mk = Buffer.from(await hashRaw(Buffer.from('test-master ключ', 'utf8'), { algorithm: Algorithm.Argon2id, memoryCost: kdf.memoryCost, timeCost: kdf.timeCost, parallelism: kdf.parallelism, salt: Buffer.from(kdf.salt, 'base64'), outputLen: 32 }))
  fs.writeFileSync(out + '/master-vault.orkestro', JSON.stringify(vault(mk, kdf), null, 2))
  fs.writeFileSync(out + '/master-vault.expected-key', mk.toString('base64'))
  console.log('ok')
})()
