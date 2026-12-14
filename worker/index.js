// batonvpn.com: отдаёт статический сайт из site/ и маленький API /api/ip
// (какой IP видят сайты, провайдер и страна). Данные берутся из Cloudflare,
// сторонние сервисы не нужны.
// сети, где стоят серверы БатонVPN: Vultr (Амстердам), HostHatch (Стокгольм)
const VPN_ASNS = new Set([20473, 63473]);

// Бэкенд аккаунтов (batond). Приложение ходит сюда по https через
// batonvpn.com, а воркер передаёт запрос на сервер. Если в стране
// заблокирован IP сервера, ключи всё равно выдаются через Cloudflare.
// Cloudflare не даёт воркеру ходить на голый IP (ошибка 1003), поэтому
// адрес задан именем: sslip.io отвечает на него IP-адресом из имени.
const BACKEND = "http://95-179-151-68.sslip.io:8080";

async function proxyBackend(request, url) {
  const target = BACKEND + url.pathname + url.search;
  const headers = new Headers();
  for (const h of ["authorization", "content-type", "user-agent"]) {
    const v = request.headers.get(h);
    if (v) headers.set(h, v);
  }
  try {
    const res = await fetch(target, {
      method: request.method,
      headers,
      body: ["GET", "HEAD"].includes(request.method) ? undefined : request.body,
    });
    const out = new Response(res.body, res);
    out.headers.set("cache-control", "no-store");
    return out;
  } catch (e) {
    return new Response(JSON.stringify({ error: "backend_unreachable" }), {
      status: 502,
      headers: { "content-type": "application/json; charset=utf-8" },
    });
  }
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    if (url.pathname.startsWith("/api/v1/") || url.pathname.startsWith("/sub/")) {
      return proxyBackend(request, url);
    }
    // Номер свежей сборки приложения: приложение сверяет его со своим.
    // Файл лежит в релизе latest на GitHub, кэшируем на 5 минут.
    if (url.pathname === "/api/version") {
      try {
        const res = await fetch(
          "https://github.com/27team-pro/batonvpn-app/releases/download/latest/version.json",
          { cf: { cacheTtl: 300, cacheEverything: true } },
        );
        if (!res.ok) throw new Error(String(res.status));
        return new Response(await res.text(), {
          headers: {
            "content-type": "application/json; charset=utf-8",
            "cache-control": "no-store",
          },
        });
      } catch (e) {
        return new Response(JSON.stringify({ error: "unavailable" }), {
          status: 502,
          headers: { "content-type": "application/json; charset=utf-8" },
        });
      }
    }
    // Скачивание для Mac: отдельные сборки под процессор. Если такой сборки
    // ещё нет в релизе (идёт сборка), отдаём общую: она работает на любом Маке.
    const dl = url.pathname.match(/^\/dl\/(BatonVPN-macOS-(?:arm64|intel)\.dmg)$/);
    if (dl) {
      const REL = "https://github.com/27team-pro/batonvpn-app/releases/download/latest/";
      let target = REL + "BatonVPN-macOS.dmg";
      try {
        const res = await fetch(REL + dl[1], {
          method: "HEAD",
          redirect: "manual",
          cf: { cacheTtl: 60 },
        });
        if (res.status >= 300 && res.status < 400) target = REL + dl[1];
      } catch (e) {}
      return Response.redirect(target, 302);
    }
    // Скачивание APK для Android: одна ссылка на нашем домене.
    if (url.pathname === "/dl/BatonVPN-Android.apk") {
      return Response.redirect(
        "https://github.com/27team-pro/batonvpn-app/releases/download/latest/BatonVPN-Android.apk",
        302,
      );
    }
    if (url.pathname === "/api/ip") {
      const cf = request.cf || {};
      const asn = Number(cf.asn) || null;
      const body = {
        ip: request.headers.get("cf-connecting-ip") || "",
        isp: cf.asOrganization || "",
        asn,
        country: cf.country || "",
        city: cf.city || "",
        protected: asn !== null && VPN_ASNS.has(asn),
      };
      return new Response(JSON.stringify(body), {
        headers: {
          "content-type": "application/json; charset=utf-8",
          "cache-control": "no-store",
        },
      });
    }
    return env.ASSETS.fetch(request);
  },
};
