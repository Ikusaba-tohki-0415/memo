import AppKit

/// Stands in for a password manager: Copy puts the selection on the pasteboard marked ConcealedType.
final class SecretView: NSTextView {
  override func copy(_ sender: Any?) {
    let selected = (string as NSString).substring(with: selectedRange())
    guard !selected.isEmpty else { return }
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    let item = NSPasteboardItem()
    item.setString(selected, forType: .string)
    item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
    pasteboard.writeObjects([item])
  }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)

let edit = NSMenu(title: "Edit")
edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
let editItem = NSMenuItem()
editItem.submenu = edit
let menu = NSMenu()
menu.addItem(editItem)
app.mainMenu = menu

let view = SecretView(frame: NSRect(x: 0, y: 0, width: 420, height: 120))
view.string = "hunter2-is-not-a-real-password"
view.isEditable = false
view.font = .systemFont(ofSize: 18)
let window = NSWindow(
  contentRect: NSRect(x: 240, y: 240, width: 420, height: 120), styleMask: [.titled, .closable], backing: .buffered,
  defer: false)
window.title = "Concealed source"
window.contentView = view
window.makeKeyAndOrderFront(nil)
app.activate()
app.run()
