import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins

func fail(_ message: String) -> Never {
  FileHandle.standardError.write(Data((message + "\n").utf8))
  exit(1)
}

if CommandLine.arguments.last == "focus" {
  guard let link = URL(string: "t3code://pair"),
        let app = NSWorkspace.shared.urlForApplication(toOpen: link),
        NSWorkspace.shared.open(app)
  else { fail("T3 Codeを開けません。scripts/boat web で接続できます。") }
  exit(0)
}

guard let input = readLine(), let url = URL(string: input) else { fail("接続先を取得できませんでした。") }
if CommandLine.arguments.last != "phone" {
  guard NSWorkspace.shared.open(url) else { fail("T3 Codeを開けません。scripts/boat web で接続できます。") }
  exit(0)
}

let qr = CIFilter.qrCodeGenerator()
qr.message = Data(input.utf8)
qr.correctionLevel = "M"
guard let code = qr.outputImage else { fail("QRコードを作成できませんでした。") }
let scaled = code.transformed(by: CGAffineTransform(scaleX: 6, y: 6))
let white = CIImage(color: .white).cropped(to: scaled.extent.insetBy(dx: -24, dy: -24))
guard let pixels = CIContext().createCGImage(scaled.composited(over: white), from: white.extent) else {
  fail("QRコードを表示できませんでした。")
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let panel = NSAlert()
panel.messageText = "スマホでMEMOを開く"
panel.informativeText = "カメラで読み取ってください。5分間、1回だけ有効です。このQRで開発環境を操作できます。ほかの人に見せないでください。"
let size = NSSize(width: pixels.width / 2, height: pixels.height / 2)
let view = NSImageView(frame: NSRect(origin: .zero, size: size))
view.image = NSImage(cgImage: pixels, size: size)
panel.accessoryView = view
panel.addButton(withTitle: "閉じる")
app.activate(ignoringOtherApps: true)
panel.runModal()
