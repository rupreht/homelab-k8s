// Юнит-тесты Worker `tg-relay` без Cloudflare и сети: запуск
//   node --test k8s/monitoring/alert-delivery/tg-relay/worker.test.mjs
// Подменяет globalThis.fetch и проверяет контракт из worker.js.

import test from "node:test";
import assert from "node:assert/strict";
import worker from "./worker.js";

const ENV = {
  RELAY_SECRET: "rel-secret",
  TG_BOT_TOKEN: "123456:TEST_BOT_TOKEN",
  TG_CHAT_ID: "4242",
};

function request(path, init = {}) {
  return new Request(`https://tg-relay.rupreht.ru${path}`, init);
}

async function withMockFetch(handler, fn) {
  const original = globalThis.fetch;
  const calls = [];
  globalThis.fetch = async (url, init) => {
    calls.push({ url: String(url), init });
    return handler(String(url), init);
  };
  try {
    await fn(calls);
  } finally {
    globalThis.fetch = original;
  }
}

test("неверный relay-токен отклоняется с 403 и не ходит в Telegram", async () => {
  await withMockFetch(
    () => {
      throw new Error("upstream must not be called");
    },
    async (calls) => {
      const res = await worker.fetch(
        request("/botwrong/sendMessage", {
          method: "POST",
          headers: { "content-type": "application/json" },
          body: JSON.stringify({ chat_id: 1, text: "x" }),
        }),
        ENV,
      );
      assert.equal(res.status, 403);
      assert.equal(calls.length, 0);
    },
  );
});

test("чужой путь возвращает 404", async () => {
  await withMockFetch(
    () => {
      throw new Error("upstream must not be called");
    },
    async (calls) => {
      const res = await worker.fetch(request("/not-a-bot-path"), ENV);
      assert.equal(res.status, 404);
      assert.equal(calls.length, 0);
    },
  );
});

test("sendMessage подменяет chat_id на TG_CHAT_ID и ходит с токеном бота", async () => {
  await withMockFetch(
    () =>
      new Response(JSON.stringify({ ok: true, result: { message_id: 1 } }), {
        status: 200,
        headers: { "content-type": "application/json" },
      }),
    async (calls) => {
      const res = await worker.fetch(
        request(`/bot${ENV.RELAY_SECRET}/sendMessage`, {
          method: "POST",
          headers: { "content-type": "application/json" },
          body: JSON.stringify({ chat_id: 1, text: "alert", parse_mode: "HTML" }),
        }),
        ENV,
      );
      assert.equal(res.status, 200);
      assert.equal(calls.length, 1);
      assert.equal(
        calls[0].url,
        `https://api.telegram.org/bot${ENV.TG_BOT_TOKEN}/sendMessage`,
      );
      const sent = JSON.parse(calls[0].init.body);
      assert.equal(sent.chat_id, 4242);
      assert.equal(sent.text, "alert");
      assert.equal(sent.parse_mode, "HTML");
    },
  );
});

test("getMe проксируется без тела и без изменений", async () => {
  await withMockFetch(
    () =>
      new Response(JSON.stringify({ ok: true, result: { id: 1 } }), {
        status: 200,
        headers: { "content-type": "application/json" },
      }),
    async (calls) => {
      const res = await worker.fetch(
        request(`/bot${ENV.RELAY_SECRET}/getMe`, { method: "GET" }),
        ENV,
      );
      assert.equal(res.status, 200);
      assert.equal(calls[0].url, `https://api.telegram.org/bot${ENV.TG_BOT_TOKEN}/getMe`);
      assert.equal(calls[0].init.body, null);
    },
  );
});

test("ошибка сети до Telegram возвращает 502", async () => {
  await withMockFetch(
    () => {
      throw new Error("network down");
    },
    async () => {
      const res = await worker.fetch(
        request(`/bot${ENV.RELAY_SECRET}/sendMessage`, {
          method: "POST",
          headers: { "content-type": "application/json" },
          body: JSON.stringify({ chat_id: 1, text: "alert" }),
        }),
        ENV,
      );
      assert.equal(res.status, 502);
    },
  );
});

test("неполный env возвращает 500", async () => {
  const res = await worker.fetch(
    request(`/bot${ENV.RELAY_SECRET}/sendMessage`, { method: "POST", body: "{}" }),
    { RELAY_SECRET: ENV.RELAY_SECRET },
  );
  assert.equal(res.status, 500);
});
