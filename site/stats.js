// GitHub yulduzlari va yuklab olishlar soni. GitHub javob bermasa, HTML'dagi oxirgi ma'lum raqamlar qoladi.
const API = 'https://api.github.com/repos/khabibkhanov/nowbar';
const compact = new Intl.NumberFormat(document.documentElement.lang, { notation: 'compact' });

async function show(id, url, count) {
  const response = await fetch(url);
  if (!response.ok) return;
  document.getElementById(id).textContent = compact.format(count(await response.json()));
}

// Faqat DMG sanaladi: zip'larni ilovaning o'zi yangilanish uchun yuklaydi.
const dmgDownloads = (releases) => releases.flatMap((release) => release.assets)
  .filter((asset) => asset.name.endsWith('.dmg'))
  .reduce((sum, asset) => sum + asset.download_count, 0);

Promise.allSettled([
  show('stars', API, (repo) => repo.stargazers_count),
  show('downloads', `${API}/releases?per_page=100`, dmgDownloads),
]);
