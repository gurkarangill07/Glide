import CoreGraphics
import Foundation

func desktopChecks() throws {
    let bounds = CGRect(x: -1920, y: -380, width: 1920, height: 1080)
    let frame = Observation(jpeg: Data(), text: "", displayID: 0, bounds: bounds, width: 1440, height: 810)
    precondition(frame.point(0, 0) == bounds.origin)
    precondition(frame.point(500, 500) == CGPoint(x: -960, y: 160))
    precondition(frame.point(1000, 1000) == CGPoint(x: -1, y: 699))
    for x in stride(from: 0, through: 1000, by: 5) {
        for y in stride(from: 0, through: 1000, by: 5) {
            precondition(bounds.contains(frame.point(x, y)))
        }
    }
    precondition(Observation.imageSize(bounds, pixelScale: 2) == (1440, 810))
    precondition(Observation.imageSize(CGRect(x: 0, y: 0, width: 900, height: 1600),
                                       pixelScale: 2) == (810, 1440))
    precondition(Observation.textCenter(CGRect(x: 0.2, y: 0.7, width: 0.1, height: 0.2)) == (250, 200))

    let chord = try DesktopInput.keySequence(["Command", "shift", "S"])
    precondition(chord.map(\.code) == [55, 56, 1, 1, 56, 55])
    precondition(chord.map(\.down) == [true, true, true, false, false, false])
    precondition(chord.map(\.flags) == [.maskCommand, [.maskCommand, .maskShift],
                                      [.maskCommand, .maskShift], [.maskCommand, .maskShift],
                                      .maskCommand, []])
    for bad in [[], ["cmd"], ["cmd", "command", "a"], ["alt", "unrecognized"], ["a", "b"]] {
        precondition((try? DesktopInput.keySequence(bad)) == nil)
    }
    let text = String(repeating: "a", count: 19) + "👩🏽‍💻Glide\n한국어 🚀 🇨🇦 क्‍ष"
    let chunks = try DesktopInput.textChunks(text)
    precondition(chunks.first?.count == 19)
    precondition(chunks.allSatisfy { $0.count <= 20 })
    precondition(chunks.map { String(decoding: $0, as: UTF16.self) }.joined() == text)
    precondition((try? DesktopInput.wheelDelta(900)) == -900)
    precondition((try? DesktopInput.wheelDelta(-900)) == 900)
    for invalid in [0, 3001, -3001, Int.min, Int.max] {
        precondition((try? DesktopInput.wheelDelta(invalid)) == nil)
    }
}
