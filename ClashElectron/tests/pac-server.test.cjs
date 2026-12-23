const assert = require("node:assert/strict");
const { once } = require("node:events");
const test = require("node:test");
const createPacServer = require("../pac-server.cjs");

test("serves the current PAC configuration without using request authority", async (t) => {
  let port = 7890;
  const server = createPacServer(() => ({ port, template: "PROXY 127.0.0.1:%mixed-port%" }));
  server.listen(0, "127.0.0.1");
  await once(server, "listening");
  t.after(() => server.close());

  const origin = `http://127.0.0.1:${server.address().port}`;
  const response = await fetch(`${origin}/pac?cache=1`, {
    headers: { "X-Forwarded-Host": "unrelated.example" },
  });
  assert.equal(response.status, 200);
  assert.equal(response.headers.get("content-type"), "application/x-ns-proxy-autoconfig");
  assert.equal(await response.text(), "PROXY 127.0.0.1:7890");

  port = 7891;
  assert.equal(await (await fetch(`${origin}/pac`)).text(), "PROXY 127.0.0.1:7891");
  assert.equal((await fetch(`${origin}/other`)).status, 404);
  port = 0;
  assert.equal((await fetch(`${origin}/pac`)).status, 404);
});
