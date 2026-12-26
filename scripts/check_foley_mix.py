"""Optional NumPy offline stress mix. Does not model hardware or iOS time stretching."""
import re
import wave
import numpy as np

from generate_mechanics import OUTPUT, RATE


def read(file):
    with wave.open(str(file)) as src:
        assert (src.getnchannels(), src.getsampwidth(), src.getframerate()) == (1, 2, RATE)
        return np.frombuffer(src.readframes(src.getnframes()), '<i2') / 32767.


def peak_db(signal):
    # Estimate between-sample peaks using 4x windowed-sinc interpolation.
    k = np.arange(-24, 25)
    peak = np.max(np.abs(signal))
    for phase in [.25, .5, .75]:
        h = np.sinc(k+phase) * np.blackman(len(k))
        peak = max(peak, np.max(np.abs(np.convolve(signal, h/h.sum(), 'same'))))
    return 20*np.log10(peak)


def check():
    swift = (OUTPUT.parents[1] / 'Feel/Soundboard.swift').read_text()
    levels = swift.split('private let levels:')[1].split('= [')[1].split(']')[0]
    gains = {k: float(v) for k, v in re.findall(r'"(\w+)": ([\d.]+)', levels)}
    rng = np.random.default_rng(739)
    previous, cache = {}, {}
    peaks, energy = [], []
    mix = np.zeros(2*RATE)

    def cue(name, start, rate, gain=1.):
        choices = sorted(OUTPUT.glob(name+'*.wav'))
        file = rng.choice([p for p in choices if p != previous.get(name) or len(choices) == 1])
        previous[name] = file
        if file not in cache:
            cache[file] = read(file)
        x = cache[file] * gains[name] * gain
        x = np.interp(np.arange(0, len(x), rate), np.arange(len(x)), x)
        pos = round(start*RATE)
        mix[pos:pos+len(x)] += x

    for _ in range(72):
        mix.fill(0)
        rate = rng.uniform(.95, 1.014)
        delay = rng.choice([.022, .030, .060, .120, .200])
        cue('release', .01, rate)
        cue('shutter', .01+delay, rate)
        gap = rng.choice([.032, .042, .055, .078, .12])
        for i in range(10):
            gain = np.clip(np.sqrt(gap/.075), .68, 1) if i else 1
            cue('tick', .42+i*gap, rng.uniform(.96, 1.16), gain)
        cue('wind', .42+9*gap+.013, rng.uniform(.92, 1.035))
        peaks.append(peak_db(mix))
        energy.append(10*np.log10(np.sum(mix[:round(.4*RATE)]**2)))
    print(f'72 shots, estimated peak {max(peaks):.2f} dBTP, shutter energy span {np.ptp(energy):.2f} dB')
    if max(peaks) > -1 or np.ptp(energy) > 2:
        raise SystemExit('Check shutter blend and take balance')

    # Sweep different starting positions of the bed under the same pour.
    water = read(OUTPUT / 'water.wav') * gains['water']
    pour = read(OUTPUT / 'pour.wav') * gains['pour']
    bath = []
    for start in np.linspace(0, len(water)-len(pour), 48, dtype=int):
        bath.append(peak_db(water[start:start+len(pour)] + pour))
    mix.fill(0)
    cue('paper', 0, .95)
    for i in range(10):
        cue('turn', .15+i*.14, 1., .66 if i else 1.)
    cue('eject', 1.54, 1.)
    pages = peak_db(mix)
    print(f'48 bath offsets, estimated peak {max(bath):.2f} dBTP, rapid review {pages:.2f} dBTP')
    if max(max(bath), pages) > -6:
        raise SystemExit('Check secondary sound levels')


if __name__ == '__main__':
    check()
