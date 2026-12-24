import AppKit
import WebKit

func checkpoint(_ text:String) {
    if CommandLine.arguments.contains("--smoke-test") {
        FileHandle.standardError.write(Data((text + "\n").utf8))
    }
}
final class PullApplication: NSApplication {
    override func reportException(_ exception:NSException) {
        if CommandLine.arguments.contains("--smoke-test") {
            checkpoint("AppKit exception " + (exception.reason ?? "unknown") + " " + exception.callStackSymbols.prefix(12).joined(separator:" "))
            _exit(2)
        }
        super.reportException(exception)
    }
}
struct Profile: Codable {
    let id: UUID
    var name: String
}
struct Page: Codable {
    var id = UUID()
    let profile: UUID
    var address = ""
    var title = ""
}
struct Library: Codable {
    var profiles: [Profile]
    var pages: [Page]
    var current: UUID
    var split: [UUID] = []
    init() {
        let p = Profile(id: UUID(), name: "Personal")
        let t = Page(profile: p.id)
        profiles = [p]
        pages = [t]
        current = t.id
    }
    var active: Page { pages.first { $0.id == current }! }
    var visible: [UUID] { split.isEmpty ? [current] : split }
    var valid: Bool {
        let ids = Set(pages.map { $0.id })
        let owners = Set(profiles.map { $0.id })
        return ids.count == pages.count && owners.count == profiles.count &&
            ids.contains(current) && pages.allSatisfy { owners.contains($0.profile) } &&
            (split.isEmpty || ((2...4).contains(split.count) && split.contains(current) &&
            Set(split).count == split.count && Set(split).isSubset(of: ids)))
    }
    mutating func add(_ profile: UUID) {
        let t = Page(profile: profile)
        pages.append(t)
        current = t.id
        split.removeAll()
    }
    mutating func close(_ id: UUID) {
        guard let i = pages.firstIndex(where: { $0.id == id }) else { return }
        let profile = pages.remove(at: i).profile
        split.removeAll { $0 == id }
        if pages.isEmpty { add(profile) }
        else if current == id { current = split.first ?? pages[min(i, pages.count-1)].id }
        if split.count < 2 { split.removeAll() }
    }
}

func safeURL(_ raw: String) -> URL? {
    guard let u = URL(string: raw), let scheme = u.scheme?.lowercased(),
          ["http","https"].contains(scheme), !(u.host ?? "").isEmpty, u.user == nil,
          u.password == nil else { return nil }
    return u
}
func destination(_ raw: String) -> URL? {
    let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if s.isEmpty { return nil }
    if s.contains("://") { return safeURL(s) }
    if !s.contains(" ") && (s.contains(".") || s == "localhost" || s.hasPrefix("localhost:")) {
        return safeURL("https://" + s)
    }
    if s.lowercased().hasPrefix("javascript:") || s.lowercased().hasPrefix("data:") || s.lowercased().hasPrefix("file:") { return nil }
    var q = URLComponents(string: "https://duckduckgo.com/")!
    q.queryItems = [URLQueryItem(name:"q",value:s)]
    return q.url
}
func frames(_ n: Int, _ b: CGRect) -> [CGRect] {
    let gap: CGFloat = 7
    if n == 1 { return [b] }
    let w = floor((b.width-gap)/2), h = floor((b.height-gap)/2)
    let left = CGRect(x:0,y:0,width:w,height:b.height)
    let right = CGRect(x:w+gap,y:0,width:b.width-w-gap,height:b.height)
    func pair(_ rect: CGRect) -> [CGRect] {
        [CGRect(x:rect.minX,y:h+gap,width:rect.width,height:b.height-h-gap),
         CGRect(x:rect.minX,y:0,width:rect.width,height:h)]
    }
    if n == 2 { return [left,right] }
    if n == 3 { return [left] + pair(right) }
    return [pair(left)[0],pair(right)[0],pair(left)[1],pair(right)[1]]
}

let lilac = NSColor(srgbRed:0.77,green:0.72,blue:1,alpha:1)
let surface = NSColor(srgbRed:0.11,green:0.11,blue:0.15,alpha:1)
func fill(_ v:NSView,_ color:NSColor,_ radius:CGFloat=0) {
    v.wantsLayer = true
    v.layer?.backgroundColor = color.cgColor
    v.layer?.cornerRadius = radius
}
func label(_ title:String,_ size:CGFloat,_ bold:Bool=false) -> NSTextField {
    let f = NSTextField(labelWithString:title)
    f.font = .systemFont(ofSize:size,weight:bold ? .semibold : .regular)
    f.textColor = bold ? .white : .secondaryLabelColor
    f.lineBreakMode = .byTruncatingTail
    return f
}
class Flipped: NSView { override var isFlipped:Bool { true } }
final class Pane: NSView {
    let caption = label("",12,true)
    let message = label("",12)
    let web: WKWebView
    var watches:[NSKeyValueObservation] = []
    init(_ profile: UUID) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = WKWebsiteDataStore(forIdentifier:profile)
        web = WKWebView(frame:.zero, configuration:config)
        super.init(frame:.zero)
        fill(self,surface,10)
        layer?.masksToBounds = true
        web.allowsBackForwardNavigationGestures = true
        web.isHidden = true
        message.alignment = .center
        addSubview(caption)
        addSubview(web)
        addSubview(message)
        showMessage("Enter a website or search above   ⌘L")
    }
    required init?(coder: NSCoder) { fatalError() }
    func showMessage(_ text:String) {
        message.stringValue = text
        message.isHidden = text.isEmpty
        web.isHidden = !text.isEmpty
    }
    override func layout() {
        super.layout()
        caption.frame = NSRect(x:14,y:bounds.height-24,width:bounds.width-26,height:18)
        web.frame = NSRect(x:2,y:2,width:max(1,bounds.width-4),height:max(1,bounds.height-34))
        message.frame = NSRect(x:8,y:bounds.midY-10,width:bounds.width-16,height:22)
    }
}

final class Browser: NSObject, NSApplicationDelegate, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate, NSTextFieldDelegate {
    let testing = CommandLine.arguments.contains("--smoke-test")
    let win = NSWindow(contentRect:NSRect(x:0,y:0,width:1250,height:805),styleMask:[.titled,.closable,.resizable,.miniaturizable],backing:.buffered,defer:false)
    let side = NSView(), canvas = NSView(), rows = Flipped(), scroll = NSScrollView()
    let address = NSTextField(), profileMenu = NSPopUpButton()
    let logo = NSImageView(), brand = label("Pull Browser",17,true), badge = label("BETA",10,true)
    let hint = label("⌘-click 2–4 tabs to compare",12), title = label("OPEN TABS",11,true)
    let notice = label("Profiles stay on this Mac",11)
    var state = Library()
    var picked = Set<UUID>()
    var panes:[UUID:Pane] = [:]
    var monitor: Any?
    var writing: DispatchWorkItem?
    var canSave = true
    var storage:URL {
        FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
            .appendingPathComponent("Pull Browser Mac").appendingPathComponent("workspace.json")
    }
    lazy var back = button("","chevron.left",#selector(goBack),"Back")
    lazy var forward = button("","chevron.right",#selector(goForward),"Forward")
    lazy var refresh = button("","arrow.clockwise",#selector(reload),"Reload")
    lazy var split = button("Split View","rectangle.split.2x1",#selector(toggleSplit),"Toggle Split View  ⇧⌘S")
    lazy var newProfile = button("","person.badge.plus",#selector(addProfile),"New profile")
    lazy var newTab = button("New tab","plus",#selector(addTab),"New tab  ⌘T")
    func button(_ text:String,_ icon:String,_ action:Selector,_ tip:String) -> NSButton {
        let b = NSButton(title:text,target:self,action:action)
        b.isBordered = false
        b.image = NSImage(systemSymbolName:icon,accessibilityDescription:tip)
        b.imagePosition = text.isEmpty ? .imageOnly : .imageLeading
        b.toolTip = tip
        b.contentTintColor = lilac
        b.font = .systemFont(ofSize:13, weight:.semibold)
        fill(b,surface,8)
        return b
    }
    func applicationDidFinishLaunching(_ notification:Notification) {
        checkpoint("Application launched")
        NSApp.appearance = NSAppearance(named:.darkAqua)
        if !testing && FileManager.default.fileExists(atPath:storage.path) {
            if let bytes = try? Data(contentsOf:storage), let saved = try? JSONDecoder().decode(Library.self,from:bytes), saved.valid {
                state = saved
            } else {
                canSave = false
                notice.stringValue = "Read error · Changes won’t save"
            }
        }
        DispatchQueue.main.async { self.buildWindow() }
    }
    func buildWindow() {
        checkpoint("Setting up window")
        win.title = "Pull Browser  ·  macOS beta"
        win.minSize = NSSize(width:850,height:520)
        win.isReleasedWhenClosed = false
        win.center()
        if !testing { win.setFrameAutosaveName("PullBrowserMac") }
        checkpoint("Content")
        let root = win.contentView!
        fill(root,NSColor(srgbRed:0.05,green:0.05,blue:0.07,alpha:1))
        fill(side,NSColor(srgbRed:0.078,green:0.078,blue:0.104,alpha:1))
        checkpoint("Buttons")
        for v in [side,back,forward,refresh,address,split,canvas] as [NSView] { root.addSubview(v) }
        for v in [logo,brand,badge,profileMenu,newProfile,newTab,title,scroll,hint,notice] as [NSView] { side.addSubview(v) }
        checkpoint("Brand")
        logo.image = NSApp.applicationIconImage
        badge.textColor = lilac
        title.textColor = .secondaryLabelColor
        profileMenu.target = self
        profileMenu.action = #selector(selectProfile)
        checkpoint("Tab list")
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = rows
        checkpoint("Address")
        address.font = .systemFont(ofSize:14)
        address.placeholderString = "Search or enter a website     ⌘L"
        address.isBezeled = true
        address.bezelStyle = .roundedBezel
        address.focusRingType = .none
        address.target = self
        address.action = #selector(go)
        address.delegate = self
        (address.cell as? NSTextFieldCell)?.sendsActionOnEndEditing = false
        checkpoint("Mouse events")
        monitor = NSEvent.addLocalMonitorForEvents(matching:.leftMouseDown) { [weak self] event in
            guard let self = self, event.window === self.win else { return event }
            let point = self.canvas.convert(event.locationInWindow,from:nil)
            for id in self.state.split where id != self.state.current {
                if self.panes[id]?.frame.contains(point) == true {
                    self.state.current = id
                    self.win.makeFirstResponder(nil)
                    self.refreshUI()
                    break
                }
            }
            return event
        }
        checkpoint("First layout")
        layout()
        checkpoint("Presenting")
        display()
        checkpoint("Showing window")
        win.delegate = self
        win.makeKeyAndOrderFront(nil)
        checkpoint("Building menu bar")
        installMenus()
        checkpoint("Menu bar ready")
        if testing { DispatchQueue.main.async { self.smoke() } }
        else {
            NSApp.activate(ignoringOtherApps:true)
            if state.active.address.isEmpty { focusAddress() }
        }
    }
    func windowDidResize(_ notification:Notification) { layout() }
    func layout() {
        guard let bounds = win.contentView?.bounds else { return }
        let w = bounds.width, h = bounds.height
        side.frame = NSRect(x:0,y:0,width:239,height:h)
        logo.frame = NSRect(x:13,y:h-54,width:38,height:38)
        brand.frame = NSRect(x:55,y:h-45,width:131,height:25)
        badge.frame = NSRect(x:186,y:h-42,width:42,height:18)
        profileMenu.frame = NSRect(x:12,y:h-103,width:174,height:34)
        newProfile.frame = NSRect(x:190,y:h-100,width:34,height:32)
        newTab.frame = NSRect(x:14,y:h-149,width:210,height:36)
        title.frame = NSRect(x:18,y:h-187,width:205,height:18)
        scroll.frame = NSRect(x:8,y:70,width:223,height:max(1,h-266))
        hint.frame = NSRect(x:17,y:36,width:212,height:20)
        notice.frame = NSRect(x:17,y:14,width:214,height:18)
        for (i,b) in [back,forward,refresh].enumerated() {
            b.frame = NSRect(x:252+i*39,y:Int(h)-50,width:34,height:34)
        }
        address.frame = NSRect(x:374,y:h-49,width:w-516,height:32)
        split.frame = NSRect(x:w-133,y:h-50,width:119,height:34)
        canvas.frame = NSRect(x:251,y:12,width:w-263,height:h-78)
        let boxes = frames(state.visible.count,canvas.bounds)
        for (idx,id) in state.visible.enumerated() { panes[id]?.frame = boxes[idx] }
    }
    func name(_ id:UUID) -> String { state.profiles.first { $0.id == id }?.name ?? "Profile" }
    func saveSoon() {
        guard !testing && canSave else { return }
        writing?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.save() }
        writing = work
        DispatchQueue.main.asyncAfter(deadline:.now()+0.35,execute:work)
    }
    func save() {
        guard !testing && canSave && state.valid else { return }
        do {
            try FileManager.default.createDirectory(at:storage.deletingLastPathComponent(),withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            try JSONEncoder().encode(state).write(to:storage,options:.atomic)
            try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:storage.path)
        } catch { notice.stringValue = "Couldn’t save this session" }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification:Notification) { save() }
    func refreshUI() {
        let pg = state.active
        let web = panes[pg.id]?.web
        if address.currentEditor() == nil { address.stringValue = pg.address }
        back.isEnabled = web?.canGoBack ?? false
        forward.isEnabled = web?.canGoForward ?? false
        profileMenu.removeAllItems()
        profileMenu.addItems(withTitles:state.profiles.map { $0.name })
        if let idx = state.profiles.firstIndex(where: { $0.id == pg.profile }) { profileMenu.selectItem(at:idx) }
        picked = picked.intersection(state.pages.map { $0.id })
        hint.stringValue = picked.isEmpty ? "⌘-click 2–4 tabs to compare" : "\(picked.count) selected   ·   ⌘-click to toggle"
        split.title = picked.count > 1 ? "Split (\(picked.count))" : state.split.isEmpty ? "Split View" : "Exit Split"
        split.isEnabled = picked.count >= 2 || !state.split.isEmpty || (picked.isEmpty && state.pages.count >= 2)
        title.stringValue = "OPEN TABS    \(state.pages.count)"
        let origin = scroll.contentView.bounds.origin
        rows.subviews.forEach { $0.removeFromSuperview() }
        rows.frame = NSRect(x:0,y:0,width:218,height:max(scroll.bounds.height,CGFloat(state.pages.count*59)))
        for (i,t) in state.pages.enumerated() {
            let active = pg.id == t.id
            let selected = picked.contains(t.id)
            let owner = name(t.profile)
            let text = t.title.isEmpty ? (URL(string:t.address)?.host ?? "New tab") : t.title
            let row = NSView(frame:NSRect(x:3,y:59*i,width:212,height:55))
            fill(row,selected ? lilac.withAlphaComponent(0.25) : active ? lilac.withAlphaComponent(0.14) : .clear,10)
            let choose = NSButton(title:"",target:self,action:#selector(chooseTab(_:)))
            choose.isBordered = false
            choose.frame = NSRect(x:0,y:0,width:180,height:55)
            choose.tag = i
            choose.toolTip = owner + " · " + text + "\n" + t.address
            let a = NSMutableAttributedString(string:text+"\n",attributes:[.foregroundColor:active || selected ? lilac : NSColor.white,.font:NSFont.systemFont(ofSize:13,weight:.medium)])
            a.append(NSAttributedString(string:(selected ? "✓  " : "") + owner,attributes:[.foregroundColor:NSColor.secondaryLabelColor,.font:NSFont.systemFont(ofSize:11)]))
            choose.attributedTitle = a
            choose.alignment = .left
            choose.frame.origin.x = 10
            choose.cell?.wraps = false
            choose.cell?.lineBreakMode = .byTruncatingTail
            choose.setAccessibilityLabel(text + ", " + owner)
            let x = button("","xmark",#selector(closeButton(_:)),"Close tab")
            x.tag = i
            x.frame = NSRect(x:184,y:15,width:23,height:24)
            row.addSubview(choose)
            row.addSubview(x)
            rows.addSubview(row)
            if let pane = panes[t.id] {
                pane.caption.stringValue = owner + "   /   " + (URL(string:t.address)?.host ?? "New tab")
                pane.caption.textColor = active ? lilac : .secondaryLabelColor
                pane.layer?.borderWidth = active && !state.split.isEmpty ? 2 : 0
                pane.layer?.borderColor = lilac.cgColor
            }
        }
        scroll.contentView.scroll(to:origin)
        saveSoon()
    }
    func mount(_ t:Page) -> Pane {
        if let pane = panes[t.id] { return pane }
        checkpoint("Creating WebKit view")
        let p = Pane(t.profile)
        panes[t.id] = p
        p.web.navigationDelegate = self
        p.web.uiDelegate = self
        p.watches = [
            p.web.observe(\.title,options:.new) { [weak self] w,_ in
                DispatchQueue.main.async { self?.update(w) }
            },
            p.web.observe(\.url,options:.new) { [weak self] w,_ in
                DispatchQueue.main.async { self?.update(w) }
            }
        ]
        if let url = safeURL(t.address) {
            p.showMessage("")
            p.web.load(URLRequest(url:url))
        }
        return p
    }
    func update(_ web:WKWebView) {
        guard let i = state.pages.firstIndex(where:{ panes[$0.id]?.web === web }) else { return }
        if let url = web.url, safeURL(url.absoluteString) != nil { state.pages[i].address = url.absoluteString }
        state.pages[i].title = String((web.title ?? "").prefix(120)).components(separatedBy:.newlines).joined(separator:" ")
        refreshUI()
    }
    func display() {
        win.makeFirstResponder(nil)
        for (id,p) in panes where !state.visible.contains(id) { p.removeFromSuperview() }
        for id in state.visible {
            guard let t = state.pages.first(where:{ $0.id == id }) else { continue }
            let p = mount(t)
            if p.superview !== canvas { canvas.addSubview(p) }
        }
        layout()
        refreshUI()
        if let i = state.pages.firstIndex(where:{$0.id == state.current}) {
            rows.scrollToVisible(NSRect(x:0,y:59*i,width:212,height:55))
        }
    }
    func select(_ id:UUID) {
        if !state.split.contains(id) { state.split = [] }
        state.current = id
        picked.removeAll()
        display()
    }
    @objc func chooseTab(_ sender:NSButton) {
        guard state.pages.indices.contains(sender.tag) else { return }
        let id = state.pages[sender.tag].id
        if NSApp.currentEvent?.modifierFlags.contains(.command) == true {
            if picked.contains(id) { picked.remove(id) }
            else if picked.count < 4 { picked.insert(id) }
            else { hint.stringValue = "Choose up to four tabs" }
            refreshUI()
        } else { select(id) }
    }
    @objc func toggleSplit() {
        if picked.count < 2 && !state.split.isEmpty {
            state.split.removeAll()
        } else if picked.count >= 2 {
            state.split = state.pages.map { $0.id }.filter { picked.contains($0) }
        } else if picked.isEmpty && state.pages.count >= 2 {
            state.split = [state.current] + state.pages.map { $0.id }.filter { $0 != state.current }.prefix(3)
        } else { hint.stringValue = "⌘-click at least two tabs"; return }
        if let first = state.split.first, !state.split.contains(state.current) { state.current = first }
        picked.removeAll()
        display()
    }
    @objc func selectProfile() {
        let i = profileMenu.indexOfSelectedItem
        guard state.profiles.indices.contains(i) else { return }
        let id = state.profiles[i].id
        if let t = state.pages.last(where:{ $0.profile == id }) { select(t.id) }
        else { newPage(id) }
    }
    @objc func addProfile() { editProfile(new:true) }
    @objc func renameProfile() { editProfile(new:false) }
    func editProfile(new:Bool) {
        let owner = state.active.profile
        let ask = NSAlert()
        ask.messageText = new ? "New local profile" : "Rename profile"
        ask.informativeText = "Each profile keeps separate website data on this Mac."
        let field = NSTextField(frame:NSRect(x:0,y:0,width:278,height:26))
        field.placeholderString = "Profile name"
        if !new { field.stringValue = name(owner) }
        ask.accessoryView = field
        ask.addButton(withTitle:new ? "Create" : "Save")
        ask.addButton(withTitle:"Cancel")
        ask.window.initialFirstResponder = field
        while ask.runModal() == .alertFirstButtonReturn {
            let s = field.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
            if s.isEmpty || s.count > 32 || state.profiles.contains(where:{ (new || $0.id != owner) && $0.name.caseInsensitiveCompare(s) == .orderedSame }) {
                ask.informativeText = "Choose a unique name up to 32 characters."
                continue
            }
            if new {
                let p = Profile(id:UUID(),name:s)
                state.profiles.append(p)
                newPage(p.id)
            } else if let i = state.profiles.firstIndex(where:{$0.id == owner}) {
                state.profiles[i].name = s
                refreshUI()
            }
            break
        }
    }
    func newPage(_ profile:UUID) {
        state.add(profile)
        picked.removeAll()
        display()
        focusAddress()
    }
    @objc func addTab() { newPage(state.active.profile) }
    @objc func closeButton(_ sender:NSButton) {
        if state.pages.indices.contains(sender.tag) { close(state.pages[sender.tag].id) }
    }
    @objc func closeActive() { close(state.current) }
    func close(_ id:UUID) {
        let pane = panes.removeValue(forKey:id)
        pane?.web.stopLoading()
        pane?.watches.removeAll()
        pane?.removeFromSuperview()
        state.close(id)
        display()
    }
    @objc func cycle() {
        let ids = state.pages.map { $0.id }
        if let i = ids.firstIndex(of:state.current) { select(ids[(i+1)%ids.count]) }
    }
    @objc func goBack() { panes[state.current]?.web.goBack() }
    @objc func goForward() { panes[state.current]?.web.goForward() }
    @objc func focusAddress() { win.makeFirstResponder(address); address.selectText(nil) }
    @objc func reload() {
        guard let p = panes[state.current],let url = safeURL(state.active.address) else { focusAddress(); return }
        let retry = p.web.isHidden
        p.showMessage("")
        if retry || p.web.url == nil { p.web.load(URLRequest(url:url)) }
        else { p.web.reload() }
    }
    @objc func go() {
        guard let url = destination(address.stringValue),let p = panes[state.current] else { focusAddress(); return }
        win.makeFirstResponder(nil)
        if let i = state.pages.firstIndex(where: { $0.id == state.current }) { state.pages[i].address = url.absoluteString }
        p.showMessage("")
        p.web.load(URLRequest(url:url))
        refreshUI()
    }
    func webView(_ web:WKWebView,decidePolicyFor action:WKNavigationAction,decisionHandler:@escaping (WKNavigationActionPolicy)->Void) {
        guard let url = action.request.url else { decisionHandler(.cancel); return }
        let ok = safeURL(url.absoluteString) != nil || url.absoluteString == "about:blank" || (action.targetFrame?.isMainFrame == false && ["blob","data"].contains(url.scheme ?? ""))
        decisionHandler(ok ? .allow : .cancel)
    }
    func webView(_ web:WKWebView,createWebViewWith config:WKWebViewConfiguration,for action:WKNavigationAction,windowFeatures:WKWindowFeatures) -> WKWebView? {
        if action.navigationType == .linkActivated, let u = action.request.url, safeURL(u.absoluteString) != nil,
           let original = state.pages.first(where:{panes[$0.id]?.web === web}) {
            state.add(original.profile)
            state.pages[state.pages.count-1].address = u.absoluteString
            picked.removeAll()
            display()
        }
        return nil
    }
    func webView(_ web:WKWebView,didFinish navigation:WKNavigation!) { update(web) }
    func failed(_ web:WKWebView,_ error:Error) {
        if (error as NSError).code == NSURLErrorCancelled { return }
        panes.values.first(where:{$0.web === web})?.showMessage("Page unavailable. Reload or enter another address.")
    }
    func webView(_ web:WKWebView,didFail navigation:WKNavigation!,withError error:Error) { failed(web,error) }
    func webView(_ web:WKWebView,didFailProvisionalNavigation navigation:WKNavigation!,withError error:Error) { failed(web,error) }
    func webViewWebContentProcessDidTerminate(_ web:WKWebView) {
        panes.values.first(where:{$0.web === web})?.showMessage("Page stopped. Press ⌘R to reload.")
    }
    func installMenus() {
        let bar = NSMenu()
        func group(_ name:String)->NSMenu {
            let root = NSMenuItem(title:name,action:nil,keyEquivalent:"")
            let m = NSMenu(title:name)
            bar.addItem(root)
            root.submenu = m
            return m
        }
        func item(_ m:NSMenu,_ title:String,_ key:String,_ action:Selector,_ target:AnyObject? = nil,_ mods:NSEvent.ModifierFlags = .command) {
            let i = NSMenuItem(title:title,action:action,keyEquivalent:key)
            i.target = target
            i.keyEquivalentModifierMask = mods
            m.addItem(i)
        }
        checkpoint("Application menu")
        let app = group("Pull Browser")
        item(app,"About Pull Browser","",#selector(NSApplication.orderFrontStandardAboutPanel(_:)),NSApp)
        item(app,"Hide Pull Browser","h",#selector(NSApplication.hide(_:)),NSApp)
        item(app,"Quit Pull Browser","q",#selector(NSApplication.terminate(_:)),NSApp)
        checkpoint("File menu")
        let file = group("File")
        item(file,"New Tab","t",#selector(addTab),self)
        item(file,"New Profile","n",#selector(addProfile),self)
        item(file,"Rename Profile","",#selector(renameProfile),self)
        item(file,"Close Tab","w",#selector(closeActive),self)
        checkpoint("Edit menu")
        let edit = group("Edit")
        for (name,key) in [("Undo","z"),("Cut","x"),("Copy","c"),("Paste","v"),("Select All","a")] {
            item(edit,name,key,NSSelectorFromString(name == "Select All" ? "selectAll:" : name.lowercased()+":"))
        }
        checkpoint("View menu")
        let view = group("View")
        item(view,"Focus Address Bar","l",#selector(focusAddress),self)
        item(view,"Reload","r",#selector(reload),self)
        item(view,"Back","[",#selector(goBack),self)
        item(view,"Forward","]",#selector(goForward),self)
        item(view,"Next Tab","\t",#selector(cycle),self,.control)
        item(view,"Toggle Split View","s",#selector(toggleSplit),self,[.command,.shift])
        item(view,"Toggle Full Screen","f",#selector(NSWindow.toggleFullScreen(_:)),win,[.control,.command])
        checkpoint("Installing menus")
        NSApp.mainMenu = bar
    }
    func smoke() {
        checkpoint("Validating tabs and layout")
        precondition(state.valid && state.pages.count == 1)
        precondition(destination("example.org")?.scheme == "https")
        precondition(destination("file:///tmp/secret") == nil && destination("javascript:alert(1)") == nil)
        precondition(destination("two words")?.host == "duckduckgo.com")
        for n in 1...4 {
            let b = CGRect(x:0,y:0,width:811,height:517)
            let slots = frames(n,b)
            precondition(slots.count == n)
            for (i,f) in slots.enumerated() {
                precondition(b.contains(f) && !slots.dropFirst(i+1).contains(where:{ $0.intersects(f) }))
            }
        }
        let initial = state.active
        let second = Profile(id:UUID(),name:"Second")
        state.profiles.append(second)
        newPage(second.id)
        let other = state.current
        addTab()
        addTab()
        for n in 2...4 {
            picked = Set(state.pages.prefix(n).map { $0.id })
            toggleSplit()
            precondition(state.valid && canvas.subviews.count == n)
        }
        let copy = try! JSONDecoder().decode(Library.self,from:JSONEncoder().encode(state))
        precondition(copy.valid && copy.split == state.split && copy.profiles.count == 2)
        close(state.current)
        precondition(canvas.subviews.count == 3 && state.valid)
        toggleSplit()
        precondition(canvas.subviews.count == 1 && state.valid)
        let firstWeb = panes[initial.id]!.web
        let secondWeb = panes[other]!.web
        let a = firstWeb.configuration.websiteDataStore
        let b = secondWeb.configuration.websiteDataStore
        precondition(a.isPersistent && b.isPersistent && a.identifier == initial.profile && b.identifier == second.id)
        let cookie = HTTPCookie(properties:[.domain:"test.invalid",.path:"/",.name:"pullSmoke",.value:"1",.secure:"TRUE"])!

        checkpoint("Validating isolated cookie stores")
        a.httpCookieStore.setCookie(cookie) {
            a.httpCookieStore.getAllCookies { own in
                precondition(own.contains { $0.name == "pullSmoke" })
                b.httpCookieStore.getAllCookies { otherCookies in
                    precondition(!otherCookies.contains { $0.name == "pullSmoke" })
                    checkpoint("Testing local WebKit navigation")
                    firstWeb.loadHTMLString("<title>Pull rendered</title><p>Local test</p>",baseURL:nil)
                    self.checkRender(firstWeb)
                }
            }
        }
    }
    func checkRender(_ web:WKWebView) {
        if web.title == "Pull rendered" {
            checkpoint("PASS profile cookie isolation, WebKit load, URL inputs, tab restore, closing, 2/3/4 panes")
            _exit(0)
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+0.2) { self.checkRender(web) }
    }
}

if CommandLine.arguments.contains("--smoke-test") {
    checkpoint("Starting macOS test")
    DispatchQueue.global().asyncAfter(deadline:.now()+20) {
        let sample = Process()
        sample.executableURL = URL(fileURLWithPath:"/usr/bin/sample")
        let file = NSTemporaryDirectory()+"pull-smoke-sample.txt"
        sample.arguments = [String(getpid()),"1","50","-file",file]
        if (try? sample.run()) != nil {
            sample.waitUntilExit()
            if let report = try? String(contentsOfFile:file, encoding:.utf8) {
                checkpoint(String((report.components(separatedBy:"Call graph:").last ?? "").prefix(5000)))
            }
        }
    }
    DispatchQueue.global().asyncAfter(deadline:.now()+55) {
        checkpoint("Mac app timed out")
        _exit(3)
    }
}
let app = PullApplication.shared
checkpoint("Preparing window")
let browser = Browser()
app.setActivationPolicy(.regular)
app.delegate = browser
checkpoint("Starting event loop")
app.run()
