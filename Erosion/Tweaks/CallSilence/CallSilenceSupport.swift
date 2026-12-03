//
//  CallSilenceSupport.swift
//  Erosion
//
//  AirliftSilence x Erosion fusion.
//  Device-side implementation of the AirliftSilence file swap on top of worse_query.
//

import Foundation
import CryptoKit

struct CallSilenceTarget: Identifiable, Codable, Hashable {
    var id: String { fileName }
    let fileName: String
    let displayName: String
    let devicePath: String
    let expectedSize: Int
    let expectedSHA256: String
}

enum CallSilenceFS {
    /// Root of the whole CallServices tree; worse_query grants recursively.
    static let accessRoot = "/var/mobile/Library/CallServices"
    static let greetingsDir = "/var/mobile/Library/CallServices/Greetings/default"
    static let backupRoot = URL.documentsDirectory.appendingPathComponent("CallSilenceBackup", isDirectory: true)
    static let originalDir = backupRoot.appendingPathComponent("original", isDirectory: true)
    static let snapshotsDir = backupRoot.appendingPathComponent("snapshots", isDirectory: true)
    static let manifestFile = backupRoot.appendingPathComponent("manifest.json")
}

enum CallSilenceCatalog {
    // Bundled stand-ins are byte-identical to AirliftSilence/silent/*.
    static let targets: [CallSilenceTarget] = [
        CallSilenceTarget(
            fileName: "StartDisclosureWithTone.m4a",
            displayName: "录音开始提示音",
            devicePath: CallSilenceFS.greetingsDir + "/StartDisclosureWithTone.m4a",
            expectedSize: 1455,
            expectedSHA256: "efcde5b82b4ec6e9716e34622350dfed288142cbe4692d216141f347c8369580"
        ),
        CallSilenceTarget(
            fileName: "StopDisclosure.caf",
            displayName: "录音结束提示音",
            devicePath: CallSilenceFS.greetingsDir + "/StopDisclosure.caf",
            expectedSize: 170021,
            expectedSHA256: "c8ccb2c43e24cdd8ffb49bc33b6c523003158685d312cbb2c835d81ecbe8349e"
        )
    ]
}

enum CallSilenceCompat {
    enum Verdict {
        case supported(String)
        case experimental(String)
        case blocked(String)

        var isBlocked: Bool {
            if case .blocked = self { return true }
            return false
        }

        var summary: String {
            switch self {
            case .supported(let s): return s
            case .experimental(let s): return s
            case .blocked(let s): return s
            }
        }
    }

    /// The fusion works wherever worse_query issues a sandbox extension.
    /// worse_query covers 26.0 - 26.7.x and 27.0 - 27.2.1 (plus 27.3 beta 1);
    /// it is patched from 27.3 beta 2 (24C5049d) onward.
    static func verdict() -> Verdict {
        let major = vrs.majorVersion
        let minor = vrs.minorVersion
        let build = buildNumber()

        if major >= 28 {
            return .blocked("iOS \(major).\(minor) (\(build)) 没有可用的沙盒逃逸，无法访问 CallServices 目录。")
        }
        if major == 27, minor >= 3 {
            if minor == 3, build.hasPrefix("24C5037") {
                return .supported("iOS 27.3 beta 1 (\(build))：worse_query 仍可用。")
            }
            return .blocked("worse_query 在 iOS 27.3 beta 2 (24C5049d) 起被修补，当前 \(build) 无法申请沙盒扩展。")
        }
        if major == 27 {
            return .supported("iOS 27.\(minor) (\(build))：worse_query 可用，设备端替换路径可用，不依赖 AirTraffic。")
        }
        if major == 26 {
            return .experimental("iOS 26.\(minor) (\(build))：文件替换路径通常可用，但 Erosion 在 26.x 属于受限支持。")
        }
        return .blocked("iOS \(major).\(minor) 低于 worse_query 的支持范围 (26.0+)。")
    }

    /// AirliftSilence's desktop AirTraffic path stops at 27.2; the device-side path does not.
    static func airtrafficStatus() -> String {
        let major = vrs.majorVersion
        let minor = vrs.minorVersion
        if major > 27 || (major == 27 && minor >= 2) {
            return "封堵点说明：桌面版 AirliftSilence 依赖的 AirTraffic 资产移动在 iOS 27.2+ 已被修补 (CVE-2026-112612)。本融合版不经过 AirTraffic，改用 worse_query 的沙盒扩展直接改写文件，因此 27.2.1 不受该修补影响。"
        }
        return "桌面版 AirliftSilence 在 iOS 27.0 - 27.2 beta 2 上可用；本机优先走设备端 worse_query 路径，无需电脑。"
    }
}

enum CallSilenceHash {
    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

}

enum CallSilenceFileState: String, Codable {
    case unknown
    case original
    case silenced
    case modified

    var label: String {
        switch self {
        case .unknown: return "未检测"
        case .original: return "原版提示音"
        case .silenced: return "静音已生效"
        case .modified: return "内容被改动"
        }
    }
}
