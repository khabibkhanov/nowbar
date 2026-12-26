// Demo uchun o'ylab topilgan qo'shiqlar: nomi, ijrochisi, muqovasi, matni va ohangi shu sayt uchun yozilgan.
// accent - ilovadagi NSImage.accentColor qoidasi bilan muqovadan olingan rang.
// chords - har takt uchun akkord (MIDI notalar), arpeggio - akkord notalari tartibi (sakkizliklar, null - pauza).
export const songs = [
  {
    lang: 'uz', title: 'Oynadagi tong', artist: 'Yettinchi qavat', cover: '/img/demo/dawn.svg', accent: '#f27983',
    duration: 137, bpm: 84,
    chords: [[60, 64, 67, 71], [57, 60, 64, 67], [53, 57, 60, 64], [55, 59, 62, 64]],
    arpeggio: [0, 2, 3, 2, 1, 3, 2, null],
    lyrics: ['Shahar hali uyquda', 'Choynak sekin kuylaydi', 'Oynada bir parcha tong', "Kunni menga so'zlaydi", '',
      'Shoshma, quyosh, bir lahza', 'Choyim hali issiq-ku', "Bugun yo'l uzoq emas", "O'zim tomon yo'l-ku bu", ''],
  },
  {
    lang: 'ru', title: 'Тёплый трамвай', artist: 'Третий подъезд', cover: '/img/demo/tram.svg', accent: '#5a5ef2',
    duration: 120, bpm: 96,
    chords: [[57, 60, 64, 67], [53, 57, 60, 64], [60, 64, 67, 71], [55, 59, 62, 67]],
    arpeggio: [0, null, 2, 1, 3, null, 2, 1],
    lyrics: ['Последний рейс, пустой вагон', 'Фонарь качает свет', 'Кондуктор спит, и город спит', 'А мне покоя нет', '',
      'Звени, мой тёплый, мой трамвай', 'По лужам и по льду', 'Я выйду там, где пахнет май', 'И до утра дойду', ''],
  },
  {
    lang: 'en', title: 'Window Seat to Somewhere', artist: 'The Slow Elevators', cover: '/img/demo/window.svg', accent: '#24f2ea',
    duration: 160, bpm: 72,
    chords: [[62, 66, 69, 73], [59, 62, 66, 69], [55, 59, 62, 66], [57, 61, 64, 66]],
    arpeggio: [0, 1, 2, 3, null, 2, 1, null],
    lyrics: ['Clouds are folding paper boats', 'Somewhere over Spain', 'I keep trading little notes', 'With the wing and with the rain', '',
      'Window seat, window seat', 'Leave the light on low', 'All the maps are incomplete', "That's the way I like to go", ''],
  },
];

/** Har ikki taktda bitta qator, birinchi qator kirishdan (ikki takt) keyin. Bo'sh qator - cholg'u joyi. */
export function lyricAt(song, position) {
  const index = Math.floor(position / ((60 / song.bpm) * 8)) - 1;
  const line = (i) => (i >= 0 && song.lyrics[i % song.lyrics.length]) || '♪';
  return { index, current: line(index), next: line(index + 1) };
}
