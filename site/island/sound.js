// Demo qo'shiqlarini brauzerning o'zida chaladi (Web Audio): fayl yuklanmaydi.
// Ohang pozitsiyadan hisoblanadi, shuning uchun istalgan joyga o'tish mumkin.
const LOOKAHEAD = 1.5; // orqa fondagi tab taymerlari sekundiga bir marta ishlaydi: shundan ko'proq oldinga yoziladi
const FADE = 0.06;

const frequency = (midi) => 440 * 2 ** ((midi - 69) / 12);

export function createSound(Context = window.AudioContext) {
  let context, master, bus, timer;

  function start() {
    if (context) return;
    context = new Context();
    master = context.createGain();
    const limiter = context.createDynamicsCompressor();
    master.connect(limiter).connect(context.destination);
  }

  function note(midi, at, length, { type, peak, attack, cutoff }) {
    const oscillator = context.createOscillator();
    const filter = context.createBiquadFilter();
    const envelope = context.createGain();
    oscillator.type = type;
    oscillator.frequency.value = frequency(midi);
    filter.frequency.value = cutoff;
    envelope.gain.setValueAtTime(0, at);
    envelope.gain.linearRampToValueAtTime(peak, at + attack);
    envelope.gain.setTargetAtTime(0, at + attack, length / 3);
    oscillator.connect(filter).connect(envelope).connect(bus);
    oscillator.start(at);
    oscillator.stop(at + attack + length * 1.6);
  }

  function step(song, index, at) {
    const eighth = 30 / song.bpm;
    const chord = song.chords[Math.floor(index / 8) % song.chords.length];
    const beat = index % 8;
    if (beat === 0) for (const midi of chord) note(midi, at, eighth * 8, { type: 'triangle', peak: 0.05, attack: 0.5, cutoff: 900 });
    if (beat === 0 || beat === 5) note(chord[0] - 24, at, eighth * 3, { type: 'sine', peak: 0.22, attack: 0.02, cutoff: 400 });
    const tone = song.arpeggio[beat];
    if (tone !== null) note(chord[tone] + 12, at, eighth * 2.5, { type: 'triangle', peak: 0.11, attack: 0.008, cutoff: 2400 });
  }

  function stop() {
    clearInterval(timer);
    if (!bus) return;
    const old = bus;
    bus = null;
    old.gain.setTargetAtTime(0, context.currentTime, FADE / 3);
    setTimeout(() => old.disconnect(), FADE * 3000);
  }

  function play(song, position) {
    start();
    stop();
    context.resume();
    bus = context.createGain();
    bus.connect(master);
    const eighth = 30 / song.bpm;
    const zero = context.currentTime + 0.05 - position; // qo'shiqning 0-soniyasi audio soatida
    let index = Math.ceil(position / eighth);
    const schedule = () => {
      for (; zero + index * eighth < context.currentTime + LOOKAHEAD && index * eighth < song.duration; index++) {
        step(song, index, zero + index * eighth);
      }
    };
    schedule();
    timer = setInterval(schedule, 250);
  }

  /** Quloq balandlikni kvadratik sezadi. */
  function setVolume(volume) {
    if (context) master.gain.setTargetAtTime(volume ** 2, context.currentTime, 0.02);
  }

  return { play, stop, setVolume, start };
}
