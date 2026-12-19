import Foundation
@preconcurrency import LiveKitWebRTC

LKRTCInitializeSSL()
do {
    try await run()
} catch {
    FileHandle.standardError.write(Data("Loopback failed: \(error)\n".utf8))
    exit(1)
}
