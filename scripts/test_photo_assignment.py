"""Exercise the shipping model and prompt sequence without a simulator."""
from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]


class AssignmentTests(unittest.TestCase):
    def test_relay_and_first_extra_frame(self):
        source = (ROOT / "HalfCam/Camera/PhotoAssignment.swift").read_text()
        code = source[source.index("enum PhotoAssignment"):source.index("struct AssignmentSheet")]
        with tempfile.TemporaryDirectory() as tmp:
            main = Path(tmp) / "main.swift"
            binary = Path(tmp) / "play"
            main.write_text("import Foundation\nfunc L(_ key: String) -> String { key }\n" + code + r"""
let frame = Frame(id: UUID(), index: 1, shotAt: Date(), fileName: "1.neg",
                  posFileName: nil, thumbFileName: nil, leakStrength: 0, leakAngle: 0, leakHue: 0,
                  developed: false)
var film = Roll(id: UUID(), filmId: "test", iso: 400, capacity: 12, shotCount: 0,
                state: .shooting, grain: .fine, leak: .off, diffusion: .off, dateStamp: false,
                rollSeed: 1, loadedAt: Date(), rewindAt: nil, developedAt: nil,
                leaderConsumed: false, armed: false, frames: [])
func reopen(_ roll: Roll) throws -> Roll {
    try JSONDecoder().decode(Roll.self, from: JSONEncoder().encode(roll))
}
film = try reopen(film)
precondition(film.assignmentPrompt == nil && film.returnTicket == nil)
film.assignmentID = "future"
precondition(film.assignmentPrompt == nil)
film.assignmentID = "walk"
film.tailFrames = 2
for i in 0..<12 {
    film.armed = true
    let line = film.assignmentPrompt!
    precondition(line.hasPrefix(i % 2 == 0 ? "左格" : "右格"))
    film.pendingExposure = frame
    film = try reopen(film)
    precondition(film.assignmentPrompt == line)
    film.frames.append(frame)
    film.finishFrame()
    film.stampReturnTicket(alreadyIssued: false)
    precondition(film.returnTicket == nil)
}
precondition(film.assignmentPrompt == nil)
film.armed = true
film.pendingExposure = frame
film.stampReturnTicket(alreadyIssued: false)
precondition(film.returnTicket == nil)
film.frames.append(frame)
film.finishFrame()
var second = film
second.stampReturnTicket(alreadyIssued: true)
precondition(second.returnTicket == nil)
film.stampReturnTicket(alreadyIssued: false)
film = try reopen(film)
precondition(film.returnTicket == true)
film.frames.append(frame)
film.finishFrame()
film = try reopen(film)
precondition(film.returnTicket == true && film.isFull)
film.capacity = 24
film.assignmentID = "echoes"
precondition(film.assignmentPrompt == nil)
film.assignmentID = "red"
precondition(film.assignmentPrompt != nil)
film.promptsPaused = true
film = try reopen(film)
precondition(film.assignmentPrompt == nil && film.photoAssignment == .red)
film.promptsPaused = nil
film.isTutorial = true
precondition(film.assignmentPrompt == nil)
""")
            subprocess.run(["swiftc", ROOT / "HalfCam/Models.swift", main, "-o", binary], check=True)
            subprocess.run([binary], check=True)


if __name__ == "__main__":
    unittest.main()
