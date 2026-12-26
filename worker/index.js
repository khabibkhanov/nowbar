// nowbar.renth.uz - Cloudflare Worker.
// Statik sayt (site/) Cloudflare tomonidan to'g'ridan-to'g'ri beriladi; Worker faqat /api/* uchun ishlaydi.
// POST /api/feedback - NowBar ilovasidagi "Fikr bildirish" formasidan keladi va private repo'da issue ochadi.
// Saytdagi forma ham shu yerga yuboradi (source: 'site').
// GitHub token faqat Worker secret'ida (GITHUB_TOKEN): fine-grained, faqat nowbar-feedback, "Issues: Read and write".

const REPO = 'khabibkhanov/nowbar-feedback';
const TYPES = {
  bug: { label: 'bug', title: 'Xato' },
  idea: { label: 'enhancement', title: 'Taklif' },
  other: { label: 'feedback', title: 'Fikr' },
};
const LIMIT = { max: 5, windowMs: 60 * 60 * 1000 }; // bir IP dan soatiga 5 ta
const hits = new Map(); // oddiy cheklov: bitta isolate ichida

function rateLimited(ip) {
  const now = Date.now();
  const recent = (hits.get(ip) || []).filter((t) => now - t < LIMIT.windowMs);
  if (recent.length >= LIMIT.max) return true;
  recent.push(now);
  hits.set(ip, recent);
  return false;
}

// Foydalanuvchi matnidagi @mention'lar GitHub'da begona odamlarga bildirishnoma yubormasin.
const defuse = (text) => text.replace(/@/g, '@​');

function validDiagnostics(d) {
  if (d == null) return {};
  if (typeof d !== 'object' || Array.isArray(d)) return null;
  const entries = Object.entries(d);
  if (entries.length > 20) return null;
  for (const [k, v] of entries) {
    if (typeof v !== 'string' || k.length > 40 || v.length > 200) return null;
  }
  return d;
}

const json = (status, body) => Response.json(body, { status });

async function feedback(request, env) {
  if (request.method !== 'POST') return json(405, { error: 'Faqat POST' });

  // Brauzer Origin'ni o'zi qo'yadi: boshqa saytlardagi formalar o'tmaydi. Ilova uni yubormaydi.
  const origin = request.headers.get('Origin');
  if (origin && origin !== new URL(request.url).origin) return json(403, { error: 'Ruxsat yo\'q' });

  const ip = request.headers.get('CF-Connecting-IP') || 'unknown';
  const { success } = await env.FEEDBACK_LIMIT.limit({ key: ip }); // barcha isolate'lar uchun umumiy, daqiqalik
  if (!success || rateLimited(ip)) return json(429, { error: "Juda ko'p xabar. Birozdan keyin urinib ko'ring." });

  let body;
  try { body = await request.json(); } catch { return json(400, { error: "Xabar noto'g'ri" }); }
  const { type, message, contact, diagnostics, source, website } = body || {};
  if (website) return json(201, { ok: true }); // odamga ko'rinmaydigan maydon: uni faqat botlar to'ldiradi
  const kind = TYPES[type];
  const diag = validDiagnostics(diagnostics);
  if (!kind || typeof message !== 'string' || message.trim().length < 3 || message.length > 5000
      || (contact != null && (typeof contact !== 'string' || contact.length > 200)) || diag === null) {
    return json(400, { error: "Xabar noto'g'ri" });
  }
  if (!env.GITHUB_TOKEN) return json(503, { error: 'Server sozlanmagan' });

  const text = defuse(message.trim());
  const firstLine = text.split('\n')[0].slice(0, 70);
  const lines = [text, ''];
  if (contact && contact.trim()) lines.push(`**Aloqa:** ${defuse(contact.trim())}`, '');
  const diagEntries = Object.entries(diag);
  if (diagEntries.length) {
    lines.push("<details><summary>Texnik ma'lumot</summary>", '', '| | |', '|---|---|');
    for (const [k, v] of diagEntries) lines.push(`| ${defuse(k)} | ${defuse(v).replace(/\|/g, '\\|')} |`);
    lines.push('', '</details>');
  }
  lines.push('', source === 'site' ? '_NowBar saytidagi forma orqali yuborildi._' : '_NowBar ilovasidagi "Fikr bildirish" orqali yuborildi._');

  const gh = await fetch(`https://api.github.com/repos/${REPO}/issues`, {
    method: 'POST',
    headers: {
      Authorization: `Bearer ${env.GITHUB_TOKEN}`,
      Accept: 'application/vnd.github+json',
      'User-Agent': 'nowbar-feedback',
      'X-GitHub-Api-Version': '2022-11-28',
    },
    body: JSON.stringify({ title: `[${kind.title}] ${firstLine}`, body: lines.join('\n'), labels: [kind.label] }),
  });
  if (!gh.ok) {
    console.error('GitHub', gh.status, await gh.text());
    return json(502, { error: "Xabarni saqlab bo'lmadi" });
  }
  return json(201, { ok: true });
}

// Vercel davrida (v1.5.0 gacha) DMG sayt orqali tarqatilgan: /yuklab sahifasi ochilishlari (Vercel Web Analytics).
const LEGACY_INSTALLS = 3;

// GET /api/badge - README'dagi "o'rnatishlar" badge'i (shields.io endpoint formati).
// Jami = eski Vercel yuklab olishlari + GitHub Releases'dagi barcha DMG yuklab olishlari. 1 soat keshlanadi.
async function badge(request, ctx) {
  const cache = caches.default;
  const cached = await cache.match(request);
  if (cached) return cached;

  let installs = LEGACY_INSTALLS;
  const gh = await fetch('https://api.github.com/repos/khabibkhanov/nowbar/releases?per_page=100', {
    headers: { Accept: 'application/vnd.github+json', 'User-Agent': 'nowbar-badge' },
  });
  if (gh.ok) {
    for (const release of await gh.json()) {
      for (const asset of release.assets) if (asset.name.endsWith('.dmg')) installs += asset.download_count;
    }
  }
  const res = Response.json(
    { schemaVersion: 1, label: 'installs', message: String(installs), color: 'brightgreen' },
    { headers: { 'Cache-Control': 'public, max-age=3600' } },
  );
  if (gh.ok) ctx.waitUntil(cache.put(request, res.clone()));
  return res;
}

export default {
  async fetch(request, env, ctx) {
    const { pathname } = new URL(request.url);
    if (pathname === '/api/feedback') return feedback(request, env);
    if (pathname === '/api/badge') return badge(request, ctx);
    return json(404, { error: 'Topilmadi' });
  },
};
