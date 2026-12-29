import Foundation
@testable import Richer

@main @MainActor struct ReflowTests {
    static func main() {
        let reflow = TranscriptReflow()
        var applied = [CGFloat]()
        func update(_ width:CGFloat) {
            reflow.resize(to:width,current:applied.last) { applied.append($0) }
        }
        func wait(_ t:TimeInterval) { RunLoop.main.run(until:Date(timeIntervalSinceNow:t)) }
        update(800)
        precondition(applied == [800])
        for n in 1...60 {
            update(800 + CGFloat(n))
            wait(0.016)
        }
        precondition(applied == [800])
        wait(0.2)
        precondition(applied == [800,860])
        print("PASS: 60 intermediate widths, one settled reflow")
        update(880)
        update(860)
        wait(0.18)
        update(900)
        update(1040)
        precondition(applied == [800,860,1040])
        update(970)
        reflow.cancel()
        wait(0.2)
        precondition(applied == [800,860,1040])
        print("PASS: reverse drag, immediate full screen, cancellation and no stale width")
    }
}
