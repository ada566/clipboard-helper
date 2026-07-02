import AppKit
import SwiftUI
import Carbon.HIToolbox

// MARK: - 存储路径

enum Paths {
    static let dir: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let d = base.appendingPathComponent("剪贴板助手", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()
    static let images: URL = {
        let d = dir.appendingPathComponent("images", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()
    static let historyFile = dir.appendingPathComponent("history.json")
    static let snippetsFile = dir.appendingPathComponent("snippets.json")
}

// MARK: - 数据模型

struct Item: Identifiable, Codable, Equatable {
    enum Kind: String, Codable { case text, image }
    var id = UUID()
    var kind: Kind
    var text: String?        // 文字内容
    var imageFile: String?   // 图片文件名(存在 images 目录)
    var title: String = ""   // 话术库用的标题
    var date = Date()

    var imageURL: URL? { imageFile.map { Paths.images.appendingPathComponent($0) } }

    // 用于去重与显示
    var signature: String {
        switch kind {
        case .text: return "t:" + (text ?? "")
        case .image: return "i:" + (imageFile ?? "")
        }
    }
    var preview: String {
        switch kind {
        case .text:
            let t = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? "(空)" : t
        case .image: return "🖼 图片"
        }
    }
}

// MARK: - 图片工具

func pngData(from image: NSImage) -> Data? {
    guard let tiff = image.tiffRepresentation,
          let rep = NSBitmapImageRep(data: tiff) else { return nil }
    return rep.representation(using: .png, properties: [:])
}

func saveImageData(_ data: Data) -> String? {
    let name = UUID().uuidString + ".png"
    let url = Paths.images.appendingPathComponent(name)
    do { try data.write(to: url); return name } catch { return nil }
}

// MARK: - 数据仓库

final class Store: ObservableObject {
    static let shared = Store()
    @Published var history: [Item] = []
    @Published var snippets: [Item] = []
    private(set) var lastSignature = ""   // 防止粘贴回写造成重复记录
    @Published var maxHistory: Int = (UserDefaults.standard.object(forKey: "maxHistory") as? Int) ?? 30 {
        didSet {
            UserDefaults.standard.set(maxHistory, forKey: "maxHistory")
            trimHistory(); saveHistory()
        }
    }

    init() { load() }

    private func load() {
        let dec = JSONDecoder()
        if let d = try? Data(contentsOf: Paths.historyFile),
           let arr = try? dec.decode([Item].self, from: d) { history = arr }
        if let d = try? Data(contentsOf: Paths.snippetsFile),
           let arr = try? dec.decode([Item].self, from: d) { snippets = arr }
        lastSignature = history.first?.signature ?? ""
    }

    private func saveHistory() {
        if let d = try? JSONEncoder().encode(history) { try? d.write(to: Paths.historyFile) }
    }
    func saveSnippets() {
        if let d = try? JSONEncoder().encode(snippets) { try? d.write(to: Paths.snippetsFile) }
    }

    // 监听到的新剪贴板内容
    func addClip(_ item: Item) {
        if item.signature == lastSignature { return }              // 与最近一条相同则忽略
        if item.kind == .text, (item.text ?? "").isEmpty { return }
        history.removeAll { $0.signature == item.signature }       // 去重(把旧的同内容删掉)
        history.insert(item, at: 0)
        trimHistory()
        lastSignature = item.signature
        saveHistory()
    }

    private func trimHistory() {
        guard history.count > maxHistory else { return }
        let dropped = history[maxHistory...]
        for d in dropped where d.kind == .image {
            if let u = d.imageURL { try? FileManager.default.removeItem(at: u) }
        }
        history = Array(history.prefix(maxHistory))
    }

    func noteOwnWrite(_ signature: String) { lastSignature = signature }

    func deleteHistory(_ item: Item) {
        history.removeAll { $0.id == item.id }
        if item.kind == .image, let u = item.imageURL { try? FileManager.default.removeItem(at: u) }
        saveHistory()
    }
    func clearHistory() {
        for d in history where d.kind == .image {
            if let u = d.imageURL { try? FileManager.default.removeItem(at: u) }
        }
        history = []; saveHistory()
    }

    // 话术库
    func addSnippet(_ item: Item) { snippets.insert(item, at: 0); saveSnippets() }
    func updateSnippet(_ item: Item) {
        if let i = snippets.firstIndex(where: { $0.id == item.id }) { snippets[i] = item; saveSnippets() }
    }
    func deleteSnippet(_ item: Item) {
        snippets.removeAll { $0.id == item.id }
        if item.kind == .image, let u = item.imageURL { try? FileManager.default.removeItem(at: u) }
        saveSnippets()
    }
    // 把图片复制一份给话术库专用(避免历史清理时被删)
    func duplicateImageFile(_ name: String) -> String? {
        let src = Paths.images.appendingPathComponent(name)
        guard let d = try? Data(contentsOf: src) else { return nil }
        return saveImageData(d)
    }
}

// MARK: - 剪贴板监听

final class ClipboardMonitor {
    private var changeCount = NSPasteboard.general.changeCount
    private var timer: Timer?
    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.tick()
        }
    }
    private func tick() {
        let pb = NSPasteboard.general
        guard pb.changeCount != changeCount else { return }
        changeCount = pb.changeCount
        // 优先文字,其次图片
        if let s = pb.string(forType: .string),
           !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Store.shared.addClip(Item(kind: .text, text: s))
        } else if let img = NSImage(pasteboard: pb), let data = pngData(from: img),
                  let name = saveImageData(data) {
            Store.shared.addClip(Item(kind: .image, imageFile: name))
        }
    }
}

// MARK: - 粘贴 / 写剪贴板

enum Paster {
    static func writeToPasteboard(_ item: Item) {
        let pb = NSPasteboard.general
        pb.clearContents()
        switch item.kind {
        case .text:
            pb.setString(item.text ?? "", forType: .string)
        case .image:
            if let u = item.imageURL, let img = NSImage(contentsOf: u) {
                pb.writeObjects([img])
            }
        }
        Store.shared.noteOwnWrite(item.signature)
    }

    // 不靠模拟按键:直接把文字写进当前聚焦的输入框(光标处)
    // 返回 false 表示这个输入框不支持直插,应改用 Cmd+V
    static func insertTextViaAX(_ text: String) -> Bool {
        let system = AXUIElementCreateSystemWide()
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let raw = focused else { return false }
        let element = raw as! AXUIElement
        // 只有当"选中文本"属性确实可写时才直插,否则交回 Cmd+V(终端/部分自研App 不支持)
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &settable) == .success,
              settable.boolValue else { return false }
        guard AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFTypeRef) == .success
        else { return false }
        // 回读验证:WKWebView 等会"假装成功"但其实没插进去 → 读不到这段文字就退回 Cmd+V
        var v: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &v) == .success,
           let s = v as? String {
            return s.contains(text)
        }
        return true   // 读不到值的原生控件:保守认为已插入,避免重复粘贴
    }

    static func simulatePaste() {
        let src = CGEventSource(stateID: .combinedSessionState)
        let v = CGKeyCode(kVK_ANSI_V)
        let cmd = CGKeyCode(kVK_Command)
        // 完整且平衡的一组事件:按下Command → 按V → 松V → 松Command,不留残留
        guard let cmdDown = CGEvent(keyboardEventSource: src, virtualKey: cmd, keyDown: true),
              let vDown = CGEvent(keyboardEventSource: src, virtualKey: v, keyDown: true),
              let vUp = CGEvent(keyboardEventSource: src, virtualKey: v, keyDown: false),
              let cmdUp = CGEvent(keyboardEventSource: src, virtualKey: cmd, keyDown: false)
        else { return }
        vDown.flags = .maskCommand
        vUp.flags = .maskCommand
        let tap: CGEventTapLocation = .cghidEventTap
        cmdDown.post(tap: tap)
        vDown.post(tap: tap)
        vUp.post(tap: tap)
        cmdUp.post(tap: tap)
    }
}

// MARK: - 全局快捷键 (Carbon, 无需辅助功能权限)

var globalHotKeyHandler: (() -> Void)?

// 虚拟键码 → 显示名
let keyNames: [Int: String] = [
    0:"A",11:"B",8:"C",2:"D",14:"E",3:"F",5:"G",4:"H",34:"I",38:"J",40:"K",37:"L",46:"M",
    45:"N",31:"O",35:"P",12:"Q",15:"R",1:"S",17:"T",32:"U",9:"V",13:"W",7:"X",16:"Y",6:"Z",
    18:"1",19:"2",20:"3",21:"4",23:"5",22:"6",26:"7",28:"8",25:"9",29:"0",
    49:"空格",36:"回车",48:"Tab",53:"Esc",27:"-",24:"=",33:"[",30:"]",43:",",47:".",44:"/",41:";",39:"'",50:"`",
    123:"←",124:"→",125:"↓",126:"↑",
    122:"F1",120:"F2",99:"F3",118:"F4",96:"F5",97:"F6",98:"F7",100:"F8",101:"F9",109:"F10",103:"F11",111:"F12"]

func carbonModifiers(_ f: NSEvent.ModifierFlags) -> Int {
    var m = 0
    if f.contains(.control) { m |= controlKey }
    if f.contains(.option)  { m |= optionKey }
    if f.contains(.shift)   { m |= shiftKey }
    if f.contains(.command) { m |= cmdKey }
    return m
}

func describeHotKey(code: Int, mods: Int) -> String {
    var s = ""
    if mods & controlKey != 0 { s += "⌃" }
    if mods & optionKey  != 0 { s += "⌥" }
    if mods & shiftKey   != 0 { s += "⇧" }
    if mods & cmdKey     != 0 { s += "⌘" }
    s += keyNames[code] ?? "键\(code)"
    return s
}

final class HotKey {
    static let shared = HotKey()
    private var ref: EventHotKeyRef?
    private var installed = false

    var keyCode: Int { UserDefaults.standard.object(forKey: "hotKeyCode") as? Int ?? kVK_ANSI_R }
    var mods: Int { UserDefaults.standard.object(forKey: "hotKeyMods") as? Int ?? cmdKey }
    var description: String { describeHotKey(code: keyCode, mods: mods) }

    func register() {
        if let r = ref { UnregisterEventHotKey(r); ref = nil }
        if !installed {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                     eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ -> OSStatus in
                globalHotKeyHandler?()
                return noErr
            }, 1, &spec, nil, nil)
            installed = true
        }
        let id = EventHotKeyID(signature: OSType(0x434c4950), id: 1) // 'CLIP'
        RegisterEventHotKey(UInt32(keyCode), UInt32(mods), id, GetApplicationEventTarget(), 0, &ref)
    }

    func update(code: Int, mods: Int) {
        UserDefaults.standard.set(code, forKey: "hotKeyCode")
        UserDefaults.standard.set(mods, forKey: "hotKeyMods")
        register()
    }
}

// MARK: - 开机自启 (LaunchAgent)

enum LoginItem {
    static let label = "com.openmedia.clipboardhelper"
    static var plistURL: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LaunchAgents/\(label).plist")
    }
    static var isEnabled: Bool { FileManager.default.fileExists(atPath: plistURL.path) }
    static func setEnabled(_ on: Bool) {
        if on {
            guard let exe = Bundle.main.executablePath else { return }
            let plist: [String: Any] = [
                "Label": label,
                "ProgramArguments": [exe],
                "RunAtLoad": true,
                "KeepAlive": false
            ]
            try? FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            if let d = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
                try? d.write(to: plistURL)
            }
        } else {
            try? FileManager.default.removeItem(at: plistURL)
        }
    }
}

// MARK: - SwiftUI 界面

struct ItemRow: View {
    let item: Item
    var body: some View {
        HStack(spacing: 10) {
            if item.kind == .image, let u = item.imageURL, let img = NSImage(contentsOf: u) {
                Image(nsImage: img).resizable().aspectRatio(contentMode: .fit)
                    .frame(width: 44, height: 44).cornerRadius(4)
            } else {
                Image(systemName: item.kind == .image ? "photo" : "doc.text")
                    .frame(width: 44, height: 44)
                    .foregroundColor(.secondary)
            }
            VStack(alignment: .leading, spacing: 2) {
                if !item.title.isEmpty {
                    Text(item.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                }
                Text(item.preview)
                    .font(.system(size: item.title.isEmpty ? 13 : 11))
                    .foregroundColor(item.title.isEmpty ? .primary : .secondary)
                    .lineLimit(2)
            }
            Spacer()
        }
        .padding(.vertical, 4).padding(.horizontal, 8)
        .contentShape(Rectangle())
    }
}

struct RootView: View {
    @ObservedObject var store = Store.shared
    @State private var tab = 0
    @State private var search = ""
    @State private var editing: Item? = nil
    @State private var showEditor = false
    @State private var showRecorder = false
    @AppStorage("autoPaste") private var autoPaste = true
    var onPick: (Item) -> Void
    var onHotKeyChanged: () -> Void = {}

    var filteredHistory: [Item] {
        search.isEmpty ? store.history :
        store.history.filter { ($0.text ?? "").localizedCaseInsensitiveContains(search) }
    }
    var filteredSnippets: [Item] {
        search.isEmpty ? store.snippets :
        store.snippets.filter {
            $0.title.localizedCaseInsensitiveContains(search) ||
            ($0.text ?? "").localizedCaseInsensitiveContains(search)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $tab) {
                Text("📋 历史记录").tag(0)
                Text("⭐ 话术库").tag(1)
            }.pickerStyle(.segmented).labelsHidden().padding(8)

            HStack {
                Image(systemName: "magnifyingglass").foregroundColor(.secondary)
                TextField("搜索…", text: $search).textFieldStyle(.plain)
            }.padding(.horizontal, 10).padding(.vertical, 6)
            Divider()

            ScrollView {
                LazyVStack(spacing: 0) {
                    if tab == 0 {
                        ForEach(filteredHistory) { item in
                            row(item, isHistory: true)
                        }
                    } else {
                        ForEach(filteredSnippets) { item in
                            row(item, isHistory: false)
                        }
                    }
                }
            }

            Divider()
            footer
        }
        .frame(width: 380, height: 460)
        .sheet(isPresented: $showEditor) {
            SnippetEditor(item: editing ?? Item(kind: .text, text: "")) { saved in
                if store.snippets.contains(where: { $0.id == saved.id }) {
                    store.updateSnippet(saved)
                } else {
                    store.addSnippet(saved)
                }
            }
        }
    }

    @ViewBuilder
    func row(_ item: Item, isHistory: Bool) -> some View {
        ItemRow(item: item)
            .onTapGesture { onPick(item) }
            .contextMenu {
                Button("粘贴") { onPick(item) }
                if isHistory {
                    Button("存入话术库 ⭐") { saveToSnippets(item) }
                    Button("删除", role: .destructive) { store.deleteHistory(item) }
                } else {
                    Button("编辑") { editing = item; showEditor = true }
                    Button("删除", role: .destructive) { store.deleteSnippet(item) }
                }
            }
        Divider()
    }

    var footer: some View {
        HStack {
            if tab == 1 {
                Button { editing = Item(kind: .text, text: ""); showEditor = true } label: {
                    Label("新文案", systemImage: "plus")
                }
                Button { addClipboardAsSnippet() } label: {
                    Label("存当前剪贴板", systemImage: "tray.and.arrow.down")
                }
            } else {
                Button(role: .destructive) { store.clearHistory() } label: {
                    Label("清空历史", systemImage: "trash")
                }
            }
            Spacer()
            Menu {
                if AXIsProcessTrusted() {
                    Label("自动粘贴：已授权 ✓", systemImage: "checkmark.circle")
                } else {
                    Button("⚠️ 自动粘贴未授权 → 点此打开设置") {
                        NSWorkspace.shared.open(URL(string:
                            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                    }
                }
                Toggle("点选后自动粘贴", isOn: $autoPaste)
                Divider()
                Button("修改唤出快捷键(当前 \(HotKey.shared.description))") { showRecorder = true }
                Picker("历史最多保存", selection: $store.maxHistory) {
                    Text("20 条").tag(20)
                    Text("30 条").tag(30)
                    Text("50 条").tag(50)
                    Text("100 条").tag(100)
                    Text("200 条").tag(200)
                }
                Toggle("开机自启", isOn: Binding(
                    get: { LoginItem.isEnabled },
                    set: { LoginItem.setEnabled($0) }))
                Button("退出") { NSApp.terminate(nil) }
            } label: { Image(systemName: "gearshape") }
                .menuStyle(.borderlessButton).frame(width: 30)
        }
        .padding(8)
        .buttonStyle(.borderless)
        .sheet(isPresented: $showRecorder) {
            RecorderView { code, mods in
                HotKey.shared.update(code: code, mods: mods)
                onHotKeyChanged()
            }
        }
    }

    func saveToSnippets(_ item: Item) {
        var s = item; s.id = UUID(); s.date = Date()
        if item.kind == .image, let name = item.imageFile {
            s.imageFile = store.duplicateImageFile(name)
        }
        editing = s; showEditor = true
    }

    func addClipboardAsSnippet() {
        let pb = NSPasteboard.general
        if let str = pb.string(forType: .string),
           !str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            editing = Item(kind: .text, text: str); showEditor = true
        } else if let img = NSImage(pasteboard: pb), let data = pngData(from: img),
                  let name = saveImageData(data) {
            editing = Item(kind: .image, imageFile: name); showEditor = true
        }
    }
}

struct SnippetEditor: View {
    @State var item: Item
    var onSave: (Item) -> Void
    @Environment(\.dismiss) var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("编辑话术").font(.headline)
            TextField("标题(方便查找)", text: $item.title)
            if item.kind == .image {
                if let u = item.imageURL, let img = NSImage(contentsOf: u) {
                    Image(nsImage: img).resizable().aspectRatio(contentMode: .fit)
                        .frame(maxHeight: 220)
                }
            } else {
                Text("文案内容:").font(.caption).foregroundColor(.secondary)
                TextEditor(text: Binding(
                    get: { item.text ?? "" }, set: { item.text = $0 }))
                    .font(.system(size: 13))
                    .frame(height: 200)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.gray.opacity(0.3)))
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("保存") {
                    if item.title.isEmpty {
                        item.title = String((item.text ?? "图片").prefix(20))
                    }
                    onSave(item); dismiss()
                }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 420)
    }
}

struct RecorderView: View {
    var onSave: (Int, Int) -> Void
    @Environment(\.dismiss) var dismiss
    @State private var captured = "等待按键…"
    @State private var monitor: Any?

    var body: some View {
        VStack(spacing: 14) {
            Text("修改唤出快捷键").font(.headline)
            Text("当前:\(HotKey.shared.description)").foregroundColor(.secondary).font(.system(size: 12))
            Text("请直接按下你想用的组合键\n(必须含 ⌘ / ⌥ / ⌃ / ⇧ 其中至少一个)")
                .font(.system(size: 12)).foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            Text(captured)
                .font(.system(size: 24, weight: .bold))
                .frame(height: 44)
            Button("取消") { dismiss() }
        }
        .padding(20)
        .frame(width: 320)
        .onAppear {
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
                let code = Int(e.keyCode)
                let mods = carbonModifiers(e.modifierFlags)
                if code == 53 { dismiss(); return nil }          // Esc 取消
                if mods == 0 {
                    captured = "⚠️ 需要带修饰键(⌘/⌥/⌃/⇧)"
                    return nil
                }
                captured = describeHotKey(code: code, mods: mods)
                let savedCode = code, savedMods = mods
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    onSave(savedCode, savedMods)
                    dismiss()
                }
                return nil
            }
        }
        .onDisappear { if let m = monitor { NSEvent.removeMonitor(m) } }
    }
}

// MARK: - 应用控制器

final class AppController: NSObject, NSWindowDelegate, NSApplicationDelegate {
    let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    var window: NSWindow!
    let monitor = ClipboardMonitor()
    var lastApp: NSRunningApplication?   // 你最后使用的那个程序(粘贴目标)

    func setup() {
        if let btn = statusItem.button {
            btn.image = NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: "剪贴板助手")
            btn.action = #selector(toggleWindow)
            btn.target = self
        }
        let root = RootView { [weak self] item in self?.pick(item) }
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 460),
                          styleMask: [.titled, .closable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.level = .floating          // 钉在普通窗口之上
        window.hidesOnDeactivate = true   // 切到别的程序立刻收起、交还键盘焦点 → 永远不抢你的 Cmd+V
        window.contentView = NSHostingView(rootView: root)
        window.delegate = self

        monitor.start()
        HotKey.shared.register()
        globalHotKeyHandler = { [weak self] in self?.showWindow() }   // 快捷键永远是"弹出"

        // 记住"最后使用的程序"(排除自己),作为粘贴目标
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            else { return }
            if app.bundleIdentifier != Bundle.main.bundleIdentifier { self?.lastApp = app }
        }

        // Esc 关闭窗口
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            if e.keyCode == 53 { self?.window.orderOut(nil); return nil }  // 53 = Esc
            return e
        }
    }

    // 双击 Dock/访达里的 App(已在运行时)也能重新弹出窗口
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow(); return true
    }

    func showWindow() {
        if let front = NSWorkspace.shared.frontmostApplication,
           front.bundleIdentifier != Bundle.main.bundleIdentifier { lastApp = front }
        positionWindow()
        NSApp.unhide(nil)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()      // 菜单栏小程序需要这句才能稳定置顶
    }

    @objc func toggleWindow() {            // 菜单栏图标:点一下开/关
        if window.isVisible { window.orderOut(nil) } else { showWindow() }
    }

    func positionWindow() {
        guard let screen = NSScreen.main else { return }
        let f = screen.visibleFrame
        let w: CGFloat = 380, h: CGFloat = 460
        // 默认靠右上角(菜单栏附近)
        let x = f.maxX - w - 20
        let y = f.maxY - h - 20
        window.setFrame(NSRect(x: x, y: y, width: w, height: h), display: true)
    }

    func pick(_ item: Item) {
        Paster.writeToPasteboard(item)
        // 收起窗口 + 让本程序彻底退后台 → 焦点真正回到你刚才的输入框
        window.orderOut(nil)
        NSApp.hide(nil)
        // 自动粘贴开关(默认开);关掉就只复制,绝不碰你的 Cmd+V
        let autoPaste = UserDefaults.standard.object(forKey: "autoPaste") as? Bool ?? true
        guard autoPaste else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
            guard AXIsProcessTrusted() else { return }
            if item.kind == .text, let t = item.text {
                if !Paster.insertTextViaAX(t) { Paster.simulatePaste() }  // 先直插,失败才模拟
            } else {
                Paster.simulatePaste()                                    // 图片走 Cmd+V
            }
        }
    }
}

// MARK: - 自测(命令行 --selftest 触发,验证粘贴是否真的落进目标输入框)

func axStr(_ el: AXUIElement, _ attr: String) -> String {
    var v: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success else { return "(无)" }
    return (v as? String) ?? "(非文本)"
}

func runSelfTest(appNameContains: String) {
    let marker = "SELFTEST_8842_粘贴成功"
    var log = "trusted=\(AXIsProcessTrusted())\n"
    let target = NSWorkspace.shared.runningApplications.first {
        ($0.localizedName ?? "").contains(appNameContains)
    }
    log += "target=\(target?.localizedName ?? "未找到") pid=\(target?.processIdentifier ?? -1)\n"
    // 先切到访达,再切回目标,强制触发目标的 windowDidBecomeKey(复现真实操作)
    NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == "com.apple.finder" }?.activate()
    usleep(500_000)
    target?.activate()
    NSApp.hide(nil)
    usleep(1_600_000)                     // 等目标回前台、windowDidBecomeKey 聚焦输入框、焦点稳定
    log += "frontmost=\(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?")\n"

    let pb = NSPasteboard.general
    pb.clearContents(); pb.setString(marker, forType: .string)
    usleep(150_000)

    // 诊断:粘贴前看聚焦的是什么
    let sys = AXUIElementCreateSystemWide()
    var f0: CFTypeRef?
    AXUIElementCopyAttributeValue(sys, kAXFocusedUIElementAttribute as CFString, &f0)
    if let raw = f0 {
        let el = raw as! AXUIElement
        var pid: pid_t = 0; AXUIElementGetPid(el, &pid)
        log += "粘贴前聚焦: role=\(axStr(el, kAXRoleAttribute)) pid=\(pid) value前60=\(axStr(el, kAXValueAttribute).prefix(60))\n"
    } else { log += "粘贴前聚焦: 无\n" }

    let forceCmdV = CommandLine.arguments.contains("cmdv")
    let usedAX = forceCmdV ? false : Paster.insertTextViaAX(marker)
    if !usedAX { Paster.simulatePaste() }
    log += "method=\(usedAX ? "AX直插" : "模拟Cmd+V")\n"
    usleep(700_000)

    var f1: CFTypeRef?
    AXUIElementCopyAttributeValue(sys, kAXFocusedUIElementAttribute as CFString, &f1)
    var valueStr = "(读不到)"
    if let raw = f1 {
        let el = raw as! AXUIElement
        var pid: pid_t = 0; AXUIElementGetPid(el, &pid)
        valueStr = axStr(el, kAXValueAttribute)
        log += "粘贴后聚焦: role=\(axStr(el, kAXRoleAttribute)) pid=\(pid)\n"
    }
    log += "focusedValue=\(valueStr.prefix(120))\n"
    log += "RESULT=\(valueStr.contains(marker) ? "PASS ✅" : "FAIL ❌")\n"
    let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("clipboard-helper/selftest.log")
    try? log.write(to: url, atomically: true, encoding: .utf8)
}

// MARK: - 启动

let app = NSApplication.shared
app.setActivationPolicy(.accessory)   // 不显示在 Dock,只在菜单栏

if let idx = CommandLine.arguments.firstIndex(of: "--selftest") {
    let name = CommandLine.arguments.count > idx + 1 ? CommandLine.arguments[idx + 1] : "海报"
    runSelfTest(appNameContains: name)
    exit(0)
}
let controller = AppController()
app.delegate = controller
controller.setup()

// 首次启动请求辅助功能权限(用于自动粘贴)
let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
_ = AXIsProcessTrustedWithOptions(opts)

app.run()
