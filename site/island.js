// Sayt headeridagi NowBar: tashrif buyuruvchi ilovani yuklamasdan ishlatib ko'radi.
// O'lchamlar, tartib va harakat main.swift'dagi IslandView va Settings.swift'dagi IslandSettings bilan bir xil.
// Yangi sahifa (2.0.0 faoliyatlari) `pages` ga qo'shiladi: balandlik uning mazmunidan o'lchanadi.
import { icons } from './island/icons.js';
import { createSound } from './island/sound.js';
import { lyricAt, songs } from './island/songs.js';
import { strings } from './island/strings.js';

const root = document.getElementById('nowbar');
const relaunch = document.getElementById('try');
const version = document.getElementById('version').textContent;
const pageLanguage = document.documentElement.lang;

const APP_COLOR = '#1ed760'; // Player.green
const PEEK = 3000;           // qo'shiq almashganda ochilib turish vaqti
const VOLUME_IDLE = 3000;    // ovoz qatoridan keyin progress qaytadi
const LEAVE_DELAY = 180;     // kursor chetga bir lahza chiqsa yopilmasin
const LYRICS_LEAD = 0.2;
const REPEAT = ['off', 'all', 'one'];

const sound = createSound();
const state = {
  open: false, page: 'player', peeking: false, running: true,
  song: Math.max(0, songs.findIndex((s) => s.lang === pageLanguage)),
  playing: true, elapsed: 24, startedAt: performance.now(), scrub: null,
  volume: 0.6, muted: true, device: 0, showVolume: false, menu: false, // ovoz tashrif buyuruvchi yoqmaguncha chiqmaydi
  shuffle: false, repeat: 'all',
  albumColor: true, lyrics: false, lyricsOpen: true, launchAtLogin: true, hideInFullScreen: true, autoUpdate: true,
  language: 'auto', upToDate: false,
};

const song = () => songs[state.song];
const text = () => strings[state.language === 'auto' ? pageLanguage : state.language];
const position = () => Math.min(song().duration, state.elapsed + (state.playing ? (performance.now() - state.startedAt) / 1000 : 0));
const time = (s) => `${Math.floor(s / 60)}:${String(Math.floor(s % 60)).padStart(2, '0')}`;

// ---------- Belgilash ----------

const iconButton = (action, icon) => `<button type="button" class="round" data-do="${action}" data-help="${action}">${icons[icon] ?? ''}</button>`;
const control = (action, icon, name = '') => `<button type="button" class="${name}" data-do="${action}" data-help="${action}">${icons[icon] ?? ''}</button>`;
const toggle = (key, label = key) => `<label class="row"><span data-text="${label}"></span><input type="checkbox" role="switch" class="switch" data-toggle="${key}"></label>`;
const segmented = (key, options) => `<div class="row"><span data-text="${key}"></span><div class="segmented" role="group" data-label="${key}">${
  options.map(([value, label]) => `<button type="button" data-${key}="${value}" ${strings.en[label] ? `data-text="${label}"` : ''}>${label}</button>`).join('')}</div></div>`;

const pages = {
  player: `
    <div class="song"><div class="names"><b data-el="title"></b><span data-el="artist"></span></div></div>
    <div class="track">
      <div class="line progress">
        <span data-el="position"></span>
        <input type="range" class="bar" data-el="seek" data-label="position" min="0" step="1">
        <span data-el="left"></span>
      </div>
      <div class="line volume">
        ${control('mute')}
        <input type="range" class="bar" data-el="volume" data-label="volume" min="0" max="100">
        ${control('output', 'output')}
      </div>
    </div>
    <div class="controls">
      ${iconButton('settings', 'gear')}
      <div class="main">
        ${control('shuffle', 'shuffle', 'mode')}${control('previous', 'previous')}${control('play')}${control('next', 'next')}${control('repeat', 'repeat', 'mode')}
      </div>
      <div class="extra">${iconButton('lyrics', 'lyrics')}${iconButton('volume')}</div>
    </div>
    <div class="lyrics" data-el="lyrics"><p><b data-el="lyric"></b><span data-el="lyricNext"></span></p></div>`,
  settings: `
    <div class="title">${iconButton('back', 'back')}<b data-text="settings"></b><span>NowBar ${version}</span></div>
    ${segmented('color', [['album', 'albumColor'], ['app', 'appColor']])}
    ${toggle('lyrics')}
    <p class="note" data-text="lyricsNote"></p>
    ${toggle('launchAtLogin')}${toggle('hideInFullScreen')}${toggle('autoUpdate')}
    ${segmented('language', [['auto', 'automatic'], ['uz', 'UZ'], ['ru', 'RU'], ['en', 'EN']])}
    <div class="actions">
      <a class="pill" href="https://github.com/khabibkhanov/nowbar/issues" target="_blank" rel="noopener">${icons.feedback}<span data-text="feedback"></span></a>
      <button type="button" class="pill" data-do="update">${icons.update}<span data-el="update" aria-live="polite"></span></button>
      <a class="round" href="#ornatish" data-help="guide">${icons.guide}</a>
      ${iconButton('quit', 'quit')}
    </div>`,
};

root.innerHTML = `
  <div class="clip">
    <div class="art-glow" data-el="glow"></div>
    ${Object.entries(pages).map(([name, html]) => `<div class="page ${name}" data-page="${name}">${html}</div>`).join('')}
    <div class="cover" data-el="cover"></div>
    <div class="eq" aria-hidden="true"><i></i><i></i><i></i><i></i></div>
  </div>
  <button type="button" class="opener" data-do="open" data-help="open" aria-expanded="false"></button>
  <div class="devices" role="group" data-label="output" data-el="devices"></div>`;

const all = (selector) => [...root.querySelectorAll(selector)];
const el = Object.fromEntries(all('[data-el]').map((node) => [node.dataset.el, node]));
const button = Object.fromEntries(all('[data-do]').map((node) => [node.dataset.do, node]));
const pageNodes = Object.fromEntries(all('[data-page]').map((node) => [node.dataset.page, node]));
el.devices.innerHTML = strings.en.devices.map((_, i) => `<button type="button" data-device="${i}">${icons.check}<span></span></button>`).join('');

// ---------- Chizish ----------

function setIcon(node, name) {
  if (node.dataset.icon === name) return;
  node.dataset.icon = name;
  node.innerHTML = icons[name];
}

function setFill(input, value) {
  input.value = value;
  input.style.setProperty('--f', `${(input.value / input.max) * 100}%`);
}

/** Vaqtga bog'liq qismlar: sekundiga to'rt marta, ilovadagi kabi. */
function renderTime() {
  const now = state.scrub ?? position();
  if (state.scrub === null) setFill(el.seek, now);
  el.position.textContent = time(now);
  el.left.textContent = `-${time(song().duration - now)}`;
  el.seek.setAttribute('aria-valuetext', `${time(now)} / ${time(song().duration)}`);

  const line = lyricAt(song(), position() + LYRICS_LEAD);
  if (el.lyrics.dataset.line === `${state.song}:${line.index}`) return;
  el.lyrics.dataset.line = `${state.song}:${line.index}`;
  el.lyric.textContent = line.current;
  el.lyricNext.textContent = line.next;
  appear(el.lyrics.firstElementChild, 8, 250);
}

function appear(node, offset, duration) {
  if (matchMedia('(prefers-reduced-motion: reduce)').matches) return;
  node.animate([{ opacity: 0, transform: `translateY(${offset}px)` }, { opacity: 1, transform: 'none' }], { duration, easing: 'ease-out' });
}

function render() {
  const t = text();
  const current = song();
  for (const node of all('[data-text]')) node.textContent = t[node.dataset.text];
  for (const node of all('[data-label]')) node.setAttribute('aria-label', t[node.dataset.label]);
  for (const node of all('[data-help]')) {
    node.title = t[node.dataset.help];
    node.setAttribute('aria-label', node.title);
  }

  root.lang = state.language === 'auto' ? pageLanguage : state.language;
  root.classList.toggle('open', state.open);
  root.classList.toggle('quit', !state.running);
  root.classList.toggle('playing', state.playing);
  root.classList.toggle('album', state.albumColor);
  root.classList.toggle('on-player', state.page === 'player');
  root.style.setProperty('--accent', state.albumColor ? current.accent : APP_COLOR);

  if (el.title.textContent !== current.title) {
    el.title.textContent = current.title;
    el.artist.textContent = current.artist;
    el.title.parentElement.lang = el.lyrics.lang = current.lang;
    el.cover.style.backgroundImage = el.glow.style.backgroundImage = `url(${current.cover})`;
    el.seek.max = current.duration;
    appear(el.title.parentElement, 4, 300);
  }

  setIcon(button.play, state.playing ? 'pause' : 'play');
  button.play.title = state.playing ? t.pause : t.play;
  button.play.setAttribute('aria-label', button.play.title);
  setIcon(button.repeat, state.repeat === 'one' ? 'repeatOne' : 'repeat');
  press(button.repeat, state.repeat !== 'off');
  press(button.shuffle, state.shuffle);

  const level = state.muted ? 0 : state.volume;
  const speaker = level === 0 ? 'volume0' : level < 0.5 ? 'volume1' : 'volume2';
  setIcon(button.volume, speaker);
  setIcon(button.mute, speaker);
  press(button.mute, state.muted);
  press(button.volume, state.showVolume);
  setFill(el.volume, level * 100);
  pageNodes.player.classList.toggle('show-volume', state.showVolume);
  root.querySelector('.progress').inert = state.showVolume;
  root.querySelector('.volume').inert = !state.showVolume;

  button.lyrics.hidden = !state.lyrics;
  press(button.lyrics, state.lyricsOpen);
  const showsLyrics = state.lyrics && state.lyricsOpen && !state.peeking;
  el.lyrics.classList.toggle('on', showsLyrics);
  el.lyrics.setAttribute('aria-hidden', !showsLyrics);
  pageNodes.player.classList.toggle('with-lyrics', state.lyrics);

  el.devices.hidden = !state.menu;
  button.output.setAttribute('aria-expanded', state.menu);
  [...el.devices.children].forEach((node, i) => {
    node.lastElementChild.textContent = t.devices[i];
    press(node, i === state.device);
  });

  for (const node of all('[data-toggle]')) node.checked = state[node.dataset.toggle];
  for (const node of all('[data-color]')) press(node, (node.dataset.color === 'album') === state.albumColor);
  for (const node of all('[data-language]')) press(node, node.dataset.language === state.language);
  el.update.textContent = state.upToDate ? t.latest : t.update;

  button.open.setAttribute('aria-expanded', state.open);
  button.open.inert = state.open;
  relaunch.setAttribute('aria-expanded', state.open);
  for (const [name, node] of Object.entries(pageNodes)) node.inert = !state.open || state.page !== name;

  renderTime();
  root.style.setProperty('--body', `${pageNodes[state.page].offsetHeight}px`);
}

const press = (node, on) => node.setAttribute('aria-pressed', on);

function update(changes) {
  Object.assign(state, changes);
  render();
}

// ---------- Pleyer ----------

function syncSound() {
  if (state.playing && !state.muted) {
    sound.play(song(), position());
    sound.setVolume(state.volume);
  } else {
    sound.stop();
  }
}

/** Pozitsiya, qo'shiq yoki ijro holati o'zgarganda: soat va tovush yangi joydan boshlanadi. */
function playFrom(elapsed, changes = {}) {
  update({ elapsed, startedAt: performance.now(), scrub: null, ...changes });
  syncSound();
}

function change(index) {
  playFrom(0, { song: index });
  if (!state.open) peek();
}

function next() {
  const others = songs.map((_, i) => i).filter((i) => i !== state.song);
  change(state.shuffle ? others[Math.floor(Math.random() * others.length)] : (state.song + 1) % songs.length);
}

function previous() {
  if (position() > 3) playFrom(0);
  else change((state.song + songs.length - 1) % songs.length);
}

function ended() {
  if (state.repeat === 'one') return playFrom(0);
  next();
  if (state.repeat === 'off' && !state.shuffle && state.song === 0) playFrom(0, { playing: false });
}

function setVolume(volume) {
  const wasMuted = state.muted;
  update({ volume, muted: false });
  if (wasMuted) syncSound();
  else sound.setVolume(volume);
}

setInterval(() => {
  if (state.playing && position() >= song().duration) ended();
  else if (state.open) renderTime();
}, 250);

// ---------- Ochilish va yopilish ----------

let peekTimer, leaveTimer, volumeTimer;
let hovering = false;

function open(changes = {}) {
  clearTimeout(peekTimer);
  clearTimeout(leaveTimer);
  update({ open: true, running: true, peeking: false, ...changes });
}

function close() {
  clearTimeout(peekTimer);
  clearTimeout(leaveTimer);
  if (!state.open) return;
  if (root.contains(document.activeElement)) document.activeElement.blur();
  update({ open: false, page: 'player', showVolume: false, menu: false, scrub: null });
}

function peek() {
  if (!state.running) return;
  open({ peeking: true });
  peekTimer = setTimeout(close, PEEK);
}

function touchVolume() {
  clearTimeout(volumeTimer);
  volumeTimer = setTimeout(() => {
    // Slayder bosib turilgan, menyu ochiq yoki klaviatura fokusi shu qatorda bo'lsa yopilmaydi.
    const busy = state.menu || root.querySelector('.volume :active, .volume :focus-visible');
    if (busy) touchVolume();
    else update({ showVolume: false });
  }, VOLUME_IDLE);
}

const actions = {
  open() { open(); button.play.focus({ preventScroll: true }); },
  previous, next,
  play() { playFrom(position(), { playing: !state.playing }); },
  shuffle() { update({ shuffle: !state.shuffle }); },
  repeat() { update({ repeat: REPEAT[(REPEAT.indexOf(state.repeat) + 1) % REPEAT.length] }); },
  volume() { update({ showVolume: !state.showVolume, menu: false }); touchVolume(); },
  mute() { update({ muted: !state.muted }); syncSound(); touchVolume(); },
  output() { update({ menu: !state.menu }); touchVolume(); },
  lyrics() { update({ lyricsOpen: !state.lyricsOpen }); },
  settings() { update({ page: 'settings', showVolume: false, menu: false }); button.back.focus({ preventScroll: true }); },
  back() { update({ page: 'player' }); button.settings.focus({ preventScroll: true }); },
  update() { update({ upToDate: true }); setTimeout(() => update({ upToDate: false }), 2000); },
  quit() { close(); playFrom(position(), { playing: false, running: false }); relaunch.focus({ preventScroll: true }); },
};

root.addEventListener('click', (event) => {
  const node = event.target.closest('button');
  if (!node) return;
  const { do: action, color, language, device } = node.dataset;
  if (action) actions[action]();
  if (color) update({ albumColor: color === 'album' });
  if (language) update({ language });
  if (device) { update({ device: Number(device), menu: false }); button.output.focus({ preventScroll: true }); touchVolume(); }
});
root.addEventListener('change', (event) => {
  const key = event.target.dataset.toggle;
  if (key) update({ [key]: event.target.checked });
});

// Surilayotganda faqat vaqt yuradi, qo'shiq qo'yib yuborilganda o'tadi (ilovadagi kabi).
el.seek.addEventListener('input', () => { state.scrub = Number(el.seek.value); setFill(el.seek, state.scrub); renderTime(); });
el.seek.addEventListener('change', () => playFrom(Number(el.seek.value)));
el.volume.addEventListener('input', () => { setVolume(el.volume.value / 100); touchVolume(); });

root.addEventListener('pointerenter', (event) => {
  if (event.pointerType !== 'mouse' || !state.running) return;
  hovering = true;
  open();
});
root.addEventListener('pointerleave', (event) => {
  if (event.pointerType !== 'mouse') return;
  hovering = false;
  // Slayder surilayotganda kursor chetga chiqsa ham yopilmaydi: qo'yib yuborilganda pointerup yopadi.
  if (!event.buttons) leaveTimer = setTimeout(close, LEAVE_DELAY);
});
document.addEventListener('pointerup', (event) => {
  if (event.pointerType === 'mouse' && state.open && !root.contains(event.target) && !relaunch.contains(event.target)) close();
});
document.addEventListener('pointerdown', (event) => {
  if (!root.contains(event.target) && !relaunch.contains(event.target)) close();
});
root.addEventListener('focusout', (event) => {
  if (event.relatedTarget && !root.contains(event.relatedTarget) && !hovering) close();
});
document.addEventListener('keydown', (event) => {
  if (event.key !== 'Escape' || !state.open) return;
  if (state.menu) { update({ menu: false }); button.output.focus({ preventScroll: true }); return; }
  const inside = root.contains(document.activeElement);
  close();
  if (inside) button.open.focus({ preventScroll: true });
});
// Sahifa pastga surilsa, birinchi ochilishdan qolgan island matnni to'sib turmasin.
addEventListener('scroll', () => { if (scrollY > 60 && !hovering && !root.contains(document.activeElement)) close(); }, { passive: true });
addEventListener('resize', render);

relaunch.addEventListener('click', () => {
  if (!state.running) playFrom(position(), { playing: true, running: true });
  actions.open();
});

// ---------- Boshlanish: yopiq turadi, so'ng ochiladi va birinchi harakatgacha ochiq qoladi ----------

render();
root.classList.add('ready');
setTimeout(() => { if (scrollY <= 60 && !state.open && state.running) open(); }, 700);
