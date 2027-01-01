// SPDX-License-Identifier: GPL-3.0-or-later
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { test } from "node:test";

import worker from "./worker.js";

const TOKEN = "0123456789abcdef0123456789abcdef";
const GOOD = {
  bundle: "com.example.app",
  version: "1.2.3",
  name: "Example",
  url: `http://127.0.0.1:8080/${TOKEN}/app.ipa`,
};

function address(changes = {}, path = "/manifest") {
  const query = new URLSearchParams();
  for (const [key, value] of Object.entries({ ...GOOD, ...changes })) {
    if (value !== undefined) query.append(key, value);
  }
  return `https://install.getpreen.app${path}?${query}`;
}

function send(url, method = "GET") {
  return worker.fetch(new Request(url, { method }));
}

function lint(xml) {
  const result = spawnSync("plutil", ["-lint", "-"], { input: xml, encoding: "utf8" });
  assert.equal(result.status, 0, result.stdout + result.stderr);
}

const noPlutil = spawnSync("plutil", ["-help"]).error ? "plutil is only on macOS" : false;

test("a valid request returns the manifest", async () => {
  const response = await send(address());
  assert.equal(response.status, 200);
  assert.equal(response.headers.get("Content-Type"), "text/xml; charset=utf-8");
  assert.equal(response.headers.get("Cache-Control"), "no-store");
  const body = await response.text();
  for (const [key, value] of [
    ["kind", "software-package"],
    ["url", GOOD.url],
    ["bundle-identifier", GOOD.bundle],
    ["bundle-version", GOOD.version],
    ["kind", "software"],
    ["title", GOOD.name],
  ]) {
    assert.match(body, new RegExp(`<key>${key}</key>\\s*<string>${value}</string>`));
  }
});

test("the manifest is a valid property list", { skip: noPlutil }, async () => {
  const response = await send(address({ name: `Şarkı "<&>' 🦢`, version: "1.0+b_2-rc" }));
  lint(await response.text());
});

test("text is escaped for XML", async () => {
  const body = await (await send(address({ name: `</string><key>&"'` }))).text();
  assert.ok(body.includes("<string>&lt;/string&gt;&lt;key&gt;&amp;&quot;&apos;</string>"));
});

test("Turkish and emoji names pass through", async () => {
  for (const name of ["Çalışkan Öğrenci IİıŞğü", "Kuğu 🦢👨‍👩‍👧", "a", "🦢".repeat(100)]) {
    const response = await send(address({ name }));
    assert.equal(response.status, 200, name);
    assert.ok((await response.text()).includes(`<string>${name}</string>`), name);
  }
});

test("the limits of each value are accepted", async () => {
  for (const changes of [
    { bundle: "a".repeat(155) },
    { version: "1".repeat(64) },
    { url: `http://127.0.0.1:1/${TOKEN}/app.ipa` },
    { url: `http://127.0.0.1:65535/${TOKEN}/app.ipa` },
  ]) {
    assert.equal((await send(address(changes))).status, 200, JSON.stringify(changes));
  }
});

const url = (text) => text.replace("TOKEN", TOKEN);
const REJECTED = {
  bundle: ["", "a".repeat(156), "com.example_app", "com.exämple", "com.a b", "com.app\n"],
  version: ["", "1".repeat(65), "1 2", "1/2", "1.0\n"],
  name: ["", "a".repeat(101), "a\nb", "a\u0000", "a\tb", "a\u007f", "a\u0085", "a\uFFFF"],
  url: [
    "",
    url("https://127.0.0.1:8080/TOKEN/app.ipa"),
    url("http://localhost:8080/TOKEN/app.ipa"),
    url("http://192.168.1.2:8080/TOKEN/app.ipa"),
    url("http://127.0.0.1.example.com:8080/TOKEN/app.ipa"),
    url("http://127.0.0.1:8080@example.com/TOKEN/app.ipa"),
    url("http://127.0.0.1/TOKEN/app.ipa"),
    url("http://127.0.0.1:0/TOKEN/app.ipa"),
    url("http://127.0.0.1:080/TOKEN/app.ipa"),
    url("http://127.0.0.1:65536/TOKEN/app.ipa"),
    url("http://127.0.0.1:8080/TOKEN/other.ipa"),
    url("http://127.0.0.1:8080/TOKEN/app.ipa?x=1"),
    url("http://127.0.0.1:8080/TOKEN/app.ipa#x"),
    url("http://127.0.0.1:8080/TOKEN/app.ipa\n"),
    url(" http://127.0.0.1:8080/TOKEN/app.ipa"),
    url("http://127.0.0.1:8080/x/TOKEN/app.ipa"),
    `http://127.0.0.1:8080/${TOKEN.toUpperCase()}/app.ipa`,
    `http://127.0.0.1:8080/${TOKEN.slice(1)}/app.ipa`,
    `http://127.0.0.1:8080/${TOKEN}0/app.ipa`,
  ],
};

for (const [key, values] of Object.entries(REJECTED)) {
  test(`bad ${key} is rejected`, async () => {
    for (const value of values) {
      const response = await send(address({ [key]: value }));
      assert.equal(response.status, 400, JSON.stringify(value));
      assert.equal(await response.text(), `Invalid parameter: ${key}\n`);
      assert.equal(response.headers.get("Content-Type"), "text/plain; charset=utf-8");
    }
  });
}

test("every parameter is required", async () => {
  for (const key of Object.keys(GOOD)) {
    const response = await send(address({ [key]: undefined }));
    assert.equal(response.status, 400);
    assert.equal(await response.text(), `Missing parameter: ${key}\n`);
  }
});

test("a repeated parameter is rejected", async () => {
  for (const [key, value] of Object.entries(GOOD)) {
    const response = await send(`${address()}&${key}=${encodeURIComponent(value)}`);
    assert.equal(response.status, 400);
    assert.equal(await response.text(), `Repeated parameter: ${key}\n`);
  }
});

test("HEAD answers like GET without a body", async () => {
  for (const target of [address(), address({ bundle: "" }), address({}, "/other")]) {
    const get = await send(target);
    const head = await send(target, "HEAD");
    assert.equal(head.status, get.status);
    assert.deepEqual([...head.headers], [...get.headers]);
    assert.equal(await head.text(), "");
  }
});

test("other methods are not allowed", async () => {
  for (const method of ["POST", "PUT", "PATCH", "DELETE", "OPTIONS"]) {
    const response = await send(address(), method);
    assert.equal(response.status, 405, method);
    assert.equal(response.headers.get("Allow"), "GET, HEAD");
  }
});

test("other paths are not found", async () => {
  for (const path of ["/", "/manifest/", "/Manifest", "/manifest.plist", "/x/manifest"]) {
    assert.equal((await send(address({}, path))).status, 404, path);
    assert.equal((await send(address({}, path), "POST")).status, 404, path);
  }
});
