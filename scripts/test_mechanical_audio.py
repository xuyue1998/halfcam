import math
import re
from pathlib import Path
import struct
import tempfile
import unittest
from unittest.mock import patch
import wave

import generate_mechanics as mechanics


class MechanicalAudio(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.root = mechanics.OUTPUT.parents[2]
        cls.swift = (cls.root / 'HalfCam/Feel/Soundboard.swift').read_text()
        levels = cls.swift.split('private let levels:')[1].split('= [')[1].split(']')[0]
        cls.gain = {k: float(v) for k, v in re.findall(r'"(\w+)": ([\d.]+)', levels)}

    def test_prebuilt_foley_matches_generator_and_has_headroom(self):
        project = (mechanics.OUTPUT.parents[2] / 'HalfCam.xcodeproj' / 'project.pbxproj').read_text()
        with tempfile.TemporaryDirectory() as tmp:
            target = Path(tmp)
            with patch.object(mechanics, 'OUTPUT', target):
                mechanics.generate()
            for rendered in target.glob('*.wav'):
                name = rendered.stem
                asset = mechanics.OUTPUT / (name + '.wav')
                with self.subTest(name=name):
                    self.assertIn(asset.name + ' in Resources', project)
                    self.assertEqual(asset.read_bytes(), (target / asset.name).read_bytes())
                    with wave.open(str(asset), 'rb') as f:
                        self.assertEqual((f.getnchannels(), f.getframerate(), f.getsampwidth()), (1, 44100, 2))
                        pcm = struct.unpack('<%dh' % f.getnframes(), f.readframes(f.getnframes()))
                    if name not in ('water', 'rewind'):
                        self.assertEqual((pcm[0], pcm[-1]), (0, 0))
                    self.assertLess(max(map(abs, pcm)), 0.89 * 32767)
                    self.assertGreater(math.sqrt(sum(i*i for i in pcm) / len(pcm)), 500)

    def test_release_and_catch_cannot_clip_at_minimum_spacing(self):
        def read(name):
            with wave.open(str(mechanics.OUTPUT / (name + '.wav')), 'rb') as f:
                return struct.unpack('<%dh' % f.getnframes(), f.readframes(f.getnframes()))
        opened, closed = read('release'), read('shutter')
        for delay in (0.022, 0.04, 0.08):
            for rate in (0.95, 1, 1.014):
                index = int(mechanics.RATE * delay * rate)
                overlap = zip(opened[index:], closed)
                self.assertLess(max(abs(self.gain['release'] * x + self.gain['shutter'] * y) for x, y in overlap), 32767)

    def test_bank_matches_runtime_and_xcode(self):
        project = (self.root / 'HalfCam.xcodeproj/project.pbxproj').read_text()
        counts = self.swift.split('private let counts = [')[1].split(']')[0]
        names = set(self.gain)
        self.assertEqual(names, set(mechanics.EVENTS) | {'rewind', 'water', 'pour', 'assembly'})
        expected = {name: count for name, (_, count, _) in mechanics.EVENTS.items() if count > 1}
        self.assertEqual(expected, {k: int(v) for k, v in re.findall(r'"(\w+)": (\d+)', counts)})
        for name in names:
            for i in range(expected.get(name, 1)):
                file = name + (str(i+1) if i else '') + '.wav'
                self.assertTrue((mechanics.OUTPUT / file).is_file(), file)
                self.assertEqual(project.count('/* ' + file + ' in Resources */'), 2, file)

    def test_all_takes_match_energy_and_leave_headroom(self):
        def samples(name):
            with wave.open(str(mechanics.OUTPUT / (name+'.wav'))) as f:
                return struct.unpack('<%dh' % f.getnframes(), f.readframes(f.getnframes()))
        for name, (_, count, _) in mechanics.EVENTS.items():
            takes = [samples(name + (str(i+1) if i else '')) for i in range(count)]
            with self.subTest(name=name):
                self.assertEqual(len(set(takes)), count)
                energies = [sum(v*v for v in x) for x in takes]
                self.assertLess(10*math.log10(max(energies)/min(energies)), 1.5)
                for x in takes:
                    self.assertEqual((x[0],x[-1]),(0,0))
                    self.assertLess(max(map(abs,x)), .87*32767)
        for a in ['', '2', '3', '4']:
            opened = samples('release'+a)
            for b in ['', '2', '3', '4', '5']:
                closed = samples('shutter'+b)
                # Even aligning the largest remaining release peak with the catch is safe.
                tail = opened[int(.022*.95*mechanics.RATE):]
                self.assertLess(self.gain['release']*max(map(abs,tail)) +
                                self.gain['shutter']*max(map(abs,closed)), .95*32767)

    def test_loop_seam_is_within_normal_sample_steps(self):
        for name, duration in [('water',20), ('rewind',3.6)]:
            with wave.open(str(mechanics.OUTPUT / (name+'.wav'))) as f:
                self.assertGreaterEqual(f.getnframes(), duration*f.getframerate())
                x = struct.unpack('<%dh' % f.getnframes(), f.readframes(f.getnframes()))
            steps = sorted(abs(a-b) for a,b in zip(x[:44100],x[1:44101]))
            self.assertLess(abs(x[0]-x[-1]), steps[int(.999*len(steps))])
