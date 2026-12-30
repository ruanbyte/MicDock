import Foundation
import MicDeskCore

enum LinkAction: String, CaseIterable {
    case off, dictate, mute, record, pause
    func name(_ zh: Bool) -> String {
        switch self {
        case .off: zh ? "无操作" : "No action"
        case .dictate: zh ? "开始 / 停止听写" : "Start / stop dictation"
        case .mute: zh ? "虚拟麦克风静音 / 取消" : "Mute / unmute virtual mic"
        case .record: zh ? "开始 / 停止本地录音" : "Start / stop recording"
        case .pause: zh ? "暂停 / 继续本地录音" : "Pause / resume recording"
        }
    }
}

enum LinkPress { case single, double, triple }

struct LinkGestures {
    private var seen = -Double.infinity
    private var pending: (stamp: Double, press: LinkPress)?
    private var revision: Int?
    mutating func cancel() { pending = nil }

    mutating func poll(_ presses: [Double], revision: Int, now: Double,
                       doubleEnabled: Bool, tripleEnabled: Bool = false,
                       policy: MicModel.LinkKeyPolicy = .multiPress) -> [LinkPress] {
        if revision != self.revision { cancel(); self.revision = revision }
        if policy != .multiPress { cancel() }
        var events: [LinkPress] = []
        for stamp in presses where stamp > seen {
            guard stamp <= now else { cancel(); continue }
            let gap = stamp - seen
            seen = stamp
            guard now - stamp < 0.55 else { cancel(); continue }
            // Suppress the rest of a rapid burst even across polls. The
            // transmitter itself may already have switched wireless modes.
            if policy != .multiPress {
                if policy == .singleOnly && gap > 0.54 { events.append(.single) }
                continue
            }
            if !doubleEnabled && !tripleEnabled { events.append(.single); continue }
            if let last = pending {
                if stamp - last.stamp <= 0.42 {
                    if last.press == .single && tripleEnabled {
                        pending = (stamp, .double)
                    } else {
                        events.append(last.press == .double ? .triple : .double)
                        cancel()
                    }
                    continue
                }
                if now - last.stamp < 0.85 { events.append(last.press) }
            }
            pending = (stamp, .single)
        }
        if let last = pending, now - last.stamp >= 0.54 {
            if now - last.stamp < 0.85 { events.append(last.press) }
            cancel()
        }
        return events
    }
}
