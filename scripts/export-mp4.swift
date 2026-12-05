import AVFoundation

let args = CommandLine.arguments
guard args.count == 3 else {
  print("usage: export-mp4 <in.mov> <out.mp4>")
  exit(2)
}
let input = URL(fileURLWithPath: args[1])
let output = URL(fileURLWithPath: args[2])
try? FileManager.default.removeItem(at: output)

let asset = AVURLAsset(url: input)
guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPreset1920x1080) else {
  print("cannot create export session")
  exit(1)
}
session.outputURL = output
session.outputFileType = .mp4
session.shouldOptimizeForNetworkUse = true

let done = DispatchSemaphore(value: 0)
session.exportAsynchronously { done.signal() }
done.wait()
guard session.status == .completed else {
  print("export failed: \(session.error.map { "\($0)" } ?? "unknown")")
  exit(1)
}
let duration = CMTimeGetSeconds(asset.duration)
let size = (try? FileManager.default.attributesOfItem(atPath: output.path)[.size] as? Int) ?? 0
print("wrote \(output.path) duration=\(String(format: "%.1f", duration))s bytes=\(size)")
