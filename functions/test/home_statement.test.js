/**
 * What the identity servers accept as a home statement, and when they send it.
 * Uses new keys each time. Requires the ONE-OF-US.NET (5002) and karennet (5004) emulators.
 */

const { test } = require('node:test');
const assert = require('node:assert');
const crypto = require('crypto');
const { keyToken, statementCleartext, statementToken } = require('../verify_util');
const { order } = require('../jsonish_util');

const HOME = 'https://export.one-of-us.net', KARENNET = 'https://export.karennet.net';
const SERVERS = {
  [HOME]: 'http://127.0.0.1:5002/one-of-us-net/us-central1',
  [KARENNET]: 'http://127.0.0.1:5004/karennet/us-central1',
};

function makeKey() {
  const { publicKey, privateKey } = crypto.generateKeyPairSync('ed25519');
  const { crv, kty, x } = publicKey.export({ format: 'jwk' });
  return { pub: { crv, kty, x }, token: keyToken({ crv, kty, x }), privateKey };
}

let time = Date.now();
function sign(key, body) {
  const s = order({ statement: 'net.one-of-us', time: new Date(time++).toISOString(), I: key.pub, ...body });
  s.signature = crypto.sign(null, Buffer.from(statementCleartext(s)), key.privateKey).toString('hex');
  return s;
}
const home = (key, url, more = {}) => sign(key, { statement: 'net.one-of-us.home', home: { url }, ...more });
const vouch = (key, more = {}) => sign(key, { trust: makeKey().pub, with: { moniker: 'x' }, ...more });

async function write(server, statement, streamName = 'statements') {
  const res = await fetch(`${SERVERS[server]}/write2`, {
    method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ statement, streamName }),
  });
  return { status: res.status, ...await res.json() };
}

async function read(server, key, params = {}) {
  const res = await fetch(`${SERVERS[server]}/export?${new URLSearchParams({ spec: JSON.stringify([key.token]), ...params })}`);
  return JSON.parse(await res.text())[key.token];
}

for (const [server, other] of [[HOME, KARENNET], [KARENNET, HOME]]) {
  test(`${server}: stored first, and only sent if asked for`, async () => {
    const key = makeKey();
    const h = home(key, server), v = vouch(key, { previous: statementToken(h) });
    for (const s of [h, v]) assert.strictEqual((await write(server, s)).status, 200);

    assert.deepStrictEqual(await read(server, key), [v]);
    for (const distinct of [{}, { distinct: 'true' }]) {
      assert.deepStrictEqual(await read(server, key, { home: 'true', ...distinct }), [v, h]);
    }
    // What today's apps ask for: the chain is checked before the home statement is left out.
    const checked = await read(server, key, { distinct: 'true', includeId: 'true', checkPrevious: 'true' });
    assert.deepStrictEqual(checked.map(s => s.id), [statementToken(v)]);
  });

  test(`${server}: refuses a home elsewhere, and one that isn't first`, async () => {
    const key = makeKey();
    assert.match((await write(server, home(key, other))).error, /^home is /);
    assert.match((await write(server, home(key, undefined))).error, /^home is undefined/);
    assert.match((await write(server, home(key, server), 'elsewhere')).error, /statements stream/);

    const v = vouch(key);
    assert.strictEqual((await write(server, v)).status, 200);
    assert.match((await write(server, home(key, server, { previous: statementToken(v) }))).error, /must be the first/);
    assert.match((await write(server, home(key, server))).error, /chain race/);
    assert.deepStrictEqual(await read(server, key, { home: 'true' }), [v]);
  });
}
