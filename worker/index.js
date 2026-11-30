// batonvpn.com: отдаёт статический сайт из site/ и маленький API /api/ip
// (какой IP видят сайты, провайдер и страна). Данные берутся из Cloudflare,
// сторонние сервисы не нужны.
const VPN_ASNS = new Set([20473]); // сеть, где стоят серверы БатонVPN

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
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
