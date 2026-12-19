/**
 * tg-relay — Cloudflare Worker-релей Telegram Bot API для Alertmanager.
 *
 * Зачем: прямой egress из кластера и LAN на https://api.telegram.org
 * заблокирован провайдером (TCP 80/443 timeout), а Cloudflare доступен.
 * Alertmanager v0.35.1 умеет telegram_configs.api_url — направляем его на
 * https://tg-relay.rupreht.ru, Worker проверяет relay-токен из пути и
 * проксирует запрос в Telegram с реальным токеном бота и chat id из секретов
 * Worker (в кластер реальный токен не попадает).
 *
 * Контракт:
 *   POST|GET /bot<RELAY_SECRET>/<method>  -> https://api.telegram.org/bot<TG_BOT_TOKEN>/<method>
 *   - неверный/пустой токен в пути -> 403;
 *   - чужой путь -> 404; не POST/GET -> 405; нет env -> 500;
 *   - для sendMessage поле chat_id подменяется на TG_CHAT_ID, остальные поля
 *     (text, parse_mode, disable_notification, ...) уходят как есть;
 *   - прочие методы (getMe и т. п.) проксируются без изменений;
 *   - токены и тела сообщений не логируются, ответ Telegram возвращается с тем
 *     же статусом и телом; сетевая ошибка до Telegram -> 502.
 *
 * Секреты Worker (wrangler secret put): RELAY_SECRET, TG_BOT_TOKEN, TG_CHAT_ID.
 * Пины: wrangler@4.176.0, compatibility_date 2026-12-18 (docs/versions.md).
 */

const encoder = new TextEncoder();

function timingSafeEqual(a, b) {
  const left = encoder.encode(String(a));
  const right = encoder.encode(String(b));
  if (left.length !== right.length) {
    return false;
  }
  let diff = 0;
  for (let i = 0; i < left.length; i += 1) {
    diff |= left[i] ^ right[i];
  }
  return diff === 0;
}

function jsonResponse(body, status) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json; charset=utf-8" },
  });
}

function chatIdValue(raw) {
  return /^-?\d+$/.test(raw) ? Number(raw) : raw;
}

export default {
  async fetch(request, env) {
    const relaySecret = env.RELAY_SECRET || "";
    const botToken = env.TG_BOT_TOKEN || "";
    const chatId = env.TG_CHAT_ID || "";
    if (!relaySecret || !botToken || !chatId) {
      return jsonResponse({ ok: false, description: "relay misconfigured" }, 500);
    }

    const url = new URL(request.url);
    const match = /^\/bot([^/]+)\/([A-Za-z0-9_]+)$/.exec(url.pathname);
    if (!match) {
      return jsonResponse({ ok: false, description: "not found" }, 404);
    }
    const [, pathToken, method] = match;
    if (!timingSafeEqual(pathToken, relaySecret)) {
      return jsonResponse({ ok: false, description: "forbidden" }, 403);
    }

    if (request.method !== "POST" && request.method !== "GET") {
      return jsonResponse({ ok: false, description: "method not allowed" }, 405);
    }

    let body = null;
    if (request.method === "POST") {
      const raw = await request.text();
      if (method === "sendMessage") {
        let payload;
        try {
          payload = JSON.parse(raw);
        } catch {
          return jsonResponse({ ok: false, description: "invalid json body" }, 400);
        }
        if (payload === null || typeof payload !== "object" || Array.isArray(payload)) {
          return jsonResponse({ ok: false, description: "invalid json body" }, 400);
        }
        payload.chat_id = chatIdValue(chatId);
        body = JSON.stringify(payload);
      } else {
        body = raw.length > 0 ? raw : null;
      }
    }

    const target = `https://api.telegram.org/bot${botToken}/${method}${url.search}`;
    let upstream;
    try {
      upstream = await fetch(target, {
        method: request.method,
        headers: {
          "content-type": request.headers.get("content-type") || "application/json",
        },
        body,
      });
    } catch {
      return jsonResponse({ ok: false, description: "telegram unreachable" }, 502);
    }

    const payload = await upstream.arrayBuffer();
    return new Response(payload, {
      status: upstream.status,
      headers: {
        "content-type": upstream.headers.get("content-type") || "application/json; charset=utf-8",
      },
    });
  },
};
