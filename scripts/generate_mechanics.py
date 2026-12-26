"""Deterministic compact-camera foley. All synthesis is offline, no licensed samples."""
import math
import random
import struct
import wave
from pathlib import Path

RATE = 44100
OUTPUT = Path(__file__).resolve().parents[1] / 'HalfCam' / 'Resources' / 'Sounds'

# Duration, number of takes, and impacts (time in ms, force, material).
# Shared modes keep the same body audible behind different moving parts.
PARTS = {
    'blade': (0.68, 3, [663, 1351, 2284, 3171, 4965]),
    'case': (0.35, 6, [282, 482, 775, 1472, 2090]),
    'spring': (0.55, 4, [497, 1086, 1902, 2651, 3910]),
    'pawl': (0.48, 2, [810, 1264, 2051, 2860, 4253]),
    'stop': (0.19, 4, [245, 403, 640, 971, 1208]),
    'card': (0.24, 7, [183, 326, 619, 986, 1630]),
    'can': (0.26, 6, [318, 704, 1296, 1852, 3230]),
    'door': (0.21, 9, [163, 279, 468, 771, 1290]),
    'tank': (0.29, 8, [209, 381, 596, 819, 1410]),
}
EVENTS = {
    'cassetteSeat': (155, 1, [(0,.69,'can'), (6,1,'stop'), (19,.23,'spring'), (28,.16,'can')]),
    'leaderDraw': (510, 1, []),
    'takeUp': (179, 1, [(0,.91,'pawl'), (4,.58,'can'), (58,.54,'spring'), (121,.38,'stop')]),
    'doorLock': (238, 1, [(0,.97,'door'), (5,.65,'stop'), (48,.72,'spring'), (54,.39,'case')]),
    'release': (88, 4, [(0,.58,'case'),(2,1,'spring'),(6,.62,'blade'),(11,.24,'blade')]),
    'shutter': (154, 5, [(0,.82,'blade'),(2.7,.5,'blade'),(6,1,'case'),(13,.38,'spring'),(24,.22,'stop')]),
    'empty': (85, 2, [(0,1,'stop'),(9,.23,'case')]),
    'tick': (35, 9, [(0,1,'pawl'),(2.6,.34,'spring')]),
    'wind': (176, 4, [(0,.64,'pawl'),(5,.4,'spring'),(14,1,'case'),(21,.55,'stop'),(43,.19,'pawl')]),
    'unspool': (236, 1, [(0,.86,'stop'),(9,.39,'spring'),(29,.29,'pawl'),(71,.15,'pawl')]),
    'back': (192, 2, [(0,.95,'case'),(7,.64,'stop'),(32,.67,'spring'),(41,.25,'case')]),
    'unlatch': (223, 1, [(0,.94,'spring'),(9,.48,'case'),(87,.35,'stop')]),
    'lever': (92, 2, [(0,.63,'pawl'),(9,.91,'stop')]),
    'dial': (47, 4, [(0,.55,'pawl'),(3,.91,'stop')]),
    'perforation': (37, 4, []),
    'ticketSnap': (112, 1, [(0,.56,'card'), (14,.31,'case')]),
    'stamp': (195, 1, [(0,1,'stop'),(3,.8,'card'),(66,.21,'spring')]),
    'lid': (208, 1, [(0,.94,'tank'),(13,.56,'stop'),(30,.32,'tank')]),
    'feed': (212, 2, [(0,.35,'pawl'),(106,.15,'card')]),
    'cloth': (245, 3, []),
    'paper': (340, 4, [(14,.1,'card'),(184,.15,'card')]),
    'turn': (183, 3, [(57,.18,'card'),(110,.09,'card')]),
    'reveal': (490, 1, [(211,.34,'card'),(228,.2,'card')]),
    'eject': (329, 1, [(0,.34,'case'),(153,.31,'pawl'),(170,.65,'card')]),
    'receipt': (173, 1, [(0,.61,'stop'),(43,.48,'case')]),
}
# Sliding materials: start, duration, band limits (one-pole coefficients), force.
SLIDES = {
    'leaderDraw': [(8,474,.035,.16,.36), (87,332,.09,.37,.12)],
    'takeUp': [(0,114,.035,.24,.10)],
    'doorLock': [(0,32,.017,.14,.17)],
    'perforation': [(0,29,.09,.49,.44)],
    'ticketSnap': [(0,22,.075,.66,.65),(7,79,.024,.21,.35)],
    'cloth': [(0,233,.013,.105,.85),(39,144,.029,.18,.32)],
    'paper': [(0,262,.036,.29,.51),(83,156,.105,.51,.23)],
    'turn': [(0,168,.065,.39,.46)],
    'feed': [(0,194,.061,.43,.32)],
    'reveal': [(0,276,.024,.23,.45),(101,228,.046,.34,.18)],
    'eject': [(5,163,.025,.22,.45),(111,162,.06,.34,.24)],
    'unspool': [(0,141,.06,.35,.59)],
    'unlatch': [(5,110,.021,.14,.29)],
    'wind': [(0,48,.048,.32,.23)],
    'release': [(0,15,.115,.64,.31)],
    'shutter': [(0,19,.071,.56,.38)],
}


def frames(ms):
    return round(ms * RATE / 1000)


def impact(buf, rng, at, force, part, jitter=True):
    color, decay, modes = PARTS[part]
    start = frames(at * rng.uniform(.91, 1.09) if jitter else at)
    end = min(len(buf), start + frames(decay * 13))
    low = dc = 0.
    force *= rng.uniform(.93, 1.07)
    for i in range(start, end):
        ms = (i-start)*1000/RATE
        low += color * (rng.uniform(-1, 1) - low)
        dc += .048 * (low - dc)
        buf[i] += force * (low-dc) * min(1, ms*5) * math.exp(-ms/decay)
    for k, hz in enumerate(modes):
        phase = rng.uniform(-.6, .6)
        step = math.tau * hz * rng.uniform(.986, 1.014) / RATE
        gain = force * rng.uniform(.065,.145) / (1 + .18*k)
        tau = decay * rng.uniform(2.2,3.4) / (1 + .24*k)
        for i in range(start, end):
            ms = (i-start)*1000/RATE
            buf[i] += gain * min(1, ms*3) * math.sin(step*(i-start)+phase) * math.exp(-ms/tau)


def slide(buf, rng, at, duration, lo, hi, force):
    start = frames(at)
    length = frames(duration * rng.uniform(.93,1.05))
    low = base = texture = 0.
    for j in range(min(length, len(buf)-start)):
        envelope = math.sin(math.pi*j/length)
        texture += .013 * (rng.uniform(-1,1)-texture)
        low += hi * (.58+.42*envelope) * (rng.uniform(-1,1)-low)
        base += lo * (low-base)
        buf[start+j] += force * (low-base) * envelope * max(.18, .73+texture*5)


def fibres(buf, rng, ms, paper):
    # A few clusters of stick-slip contacts as the leading edge flexes.
    # Cloth has denser, quieter fibres and no stiff edge.
    for _ in range(7 if paper else 22):
        center = rng.uniform(.12,.62)*ms
        force = rng.uniform(.022,.081) if paper else rng.uniform(.007,.021)
        for _ in range(rng.randrange(3,10)):
            start = frames(center + rng.uniform(-7,7))
            step = math.tau * rng.uniform(900,4200 if paper else 2000)/RATE
            for i in range(frames(4)):
                buf[start+i] += force * math.sin(step*i) * math.exp(-i/23)


def loop(name, rng):
    water = name == 'water'
    length = frames(20000 if water else 3640)
    overlap = frames(120)
    buf = [0.] * (length + overlap)
    low = base = 0.
    for i in range(len(buf)):
        t = i/RATE
        low += (.15 if water else .24) * (rng.uniform(-1,1)-low)
        base += .026 * (low-base)
        buf[i] = (low-base) * (.51+.14*math.sin(4*t)+.09*math.sin(9.1*t))
    if water:
        # Short upward chirps in irregular clusters, spread over a quiet liquid bed.
        for _ in range(1240):
            start = rng.randrange(len(buf))
            freq = rng.uniform(360,2510)
            gain = rng.uniform(.018,.23) * (620/freq)**.5
            tau = rng.uniform(.005,.018)
            for j in range(min(frames(75), len(buf)-start)):
                t = j/RATE
                buf[start+j] += gain * min(1,t*900) * math.exp(-t/tau) * math.sin(math.tau*freq*t*(1+3*t))
    else:
        # The hub and flange share a slight eccentricity. Integrate phase
        # continuously so even the low, quiet rotational layer has no steps.
        phase = 0.
        for i in range(len(buf)):
            t = i/RATE
            phase += math.tau*(98 + 2.1*math.sin(13*t) + .7*math.sin(27*t))/RATE
            buf[i] += (.018*math.sin(phase) + .025*math.sin(phase*2) +
                       .012*math.sin(phase*3)) * (.7 + .3*math.sin(13*t))
        at = 0
        tooth = 0
        while at < 3760:
            impact(buf,rng,at,.18 if tooth % 5 else .32,'pawl', jitter=False)
            at += rng.uniform(36,44)
            tooth += 1
    for j in range(overlap):
        theta = math.pi*.5*j/overlap
        buf[j] = buf[j]*math.sin(theta) + buf[length+j]*math.cos(theta)
    return buf[:length]


def pour():
    # The first stream hits a hollow vessel, then breaks into smaller splashes.
    rng = random.Random("pour")
    buf = [0.] * frames(940)
    slide(buf, rng, 0, 814, .023, .32, .59)
    for _ in range(170):
        start = rng.randrange(frames(40), frames(797))
        freq = rng.uniform(320, 2200) * (1 + .42*start/len(buf))
        gain = rng.uniform(.02, .16) * math.sin(math.pi*start/len(buf))
        for j in range(frames(68)):
            t = j / RATE
            buf[start+j] += gain * min(1,t*1400) * math.exp(-t*94) * math.sin(math.tau*freq*t*(1+4*t))
    return buf


def write(name, buf, peak):
    scale = 32767 * peak / max(map(abs,buf))
    pcm = [round(v*scale) for v in buf]
    with wave.open(str(OUTPUT / (name+'.wav')), 'wb') as handle:
        handle.setparams((1,2,RATE,0,'NONE',''))
        handle.writeframes(struct.pack('<%dh' % len(pcm), *pcm))


def generate():
    OUTPUT.mkdir(parents=True,exist_ok=True)
    for name, (ms,count,contacts) in EVENTS.items():
        takes = {}
        for take in range(count):
            key = name + (str(take+1) if take else '')
            rng = random.Random(key)
            buf = [0.] * frames(ms)
            for args in contacts:
                impact(buf,rng,*args)
            for args in SLIDES.get(name,[]):
                slide(buf,rng,*args)
            if name == 'leaderDraw':
                # A leader sliding past the felt light trap. Pitch follows ease-in-out.
                for hole in range(10):
                    t = math.acos(1 - 2 * (hole + .5) / 10) / math.pi
                    slide(buf, rng, 510*t, 15, .06, .33, .062)
            if name in ('cloth', 'turn', 'paper', 'reveal', 'eject'):
                fibres(buf, rng, ms, name != 'cloth')
            if name in ('perforation', 'ticketSnap'):
                # Short, irregular clusters of breaking fibres. No sustaining loop.
                for _ in range(19 if name == 'perforation' else 46):
                    start = frames(rng.uniform(.3, 22 if name == 'perforation' else 37))
                    step = math.tau * rng.uniform(840, 5200) / RATE
                    force = rng.uniform(.05, .19)
                    for j in range(frames(4)):
                        buf[start+j] += force * math.sin(step*j) * math.exp(-j/32)
            # Two damped early reflections, no long artificial room tail.
            for offset, gain in [(frames(4.3),.071),(frames(8.1),-.046)]:
                for i in range(len(buf)-1,offset-1,-1):
                    buf[i] += gain*buf[i-offset]
            for i in range(frames(6)):
                buf[-1-i] *= i/frames(6)
            # Dampen the brittle top octave of the raw contact noise and
            # remove subsonic motion before matching the takes by RMS.
            dc = shell = lining = 0.
            for i, value in enumerate(buf):
                shell += .69 * (value - shell)
                lining += .69 * (shell - lining)
                dc += .009 * (lining - dc)
                buf[i] = (lining-dc) * min(1, (len(buf)-1-i)/frames(5))
            crest = max(map(abs, buf)) / math.sqrt(sum(x*x for x in buf)/len(buf))
            takes[key] = (buf, crest)
        target = sum(c for _, c in takes.values()) / count
        for key, (buf, crest) in takes.items():
            ceiling = .79 if name == 'release' else .86
            write(key, buf, min(ceiling, .78 * crest/target))
    write("pour", pour(), .69)
    for name in ['water','rewind']:
        write(name,loop(name,random.Random(name)),.64)


if __name__ == '__main__':
    generate()
