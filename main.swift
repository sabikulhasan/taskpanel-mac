import AppKit
import SwiftUI
import UniformTypeIdentifiers
import CryptoKit
import Network
import Security
import Foundation

struct Failure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
typealias Object = [String: Any]
func form(_ values: [String:String]) -> String {
    values.map { k,v in k + "=" + (v.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "") }.joined(separator:"&")
}
func base64url(_ data: Data) -> String {
    data.base64EncodedString().replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"=",with:"")
}
let key: Object = [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"org.taskpanel.google",kSecAttrAccount as String:"refresh"]
func savedToken() -> String? {
    var q = key; q[kSecReturnData as String] = true
    var item: CFTypeRef?
    guard SecItemCopyMatching(q as CFDictionary,&item) == errSecSuccess, let data = item as? Data else { return nil }
    return String(data:data,encoding:.utf8)
}
func saveToken(_ value: String) throws {
    let update: Object = [kSecValueData as String:Data(value.utf8)]
    var status = SecItemUpdate(key as CFDictionary,update as CFDictionary)
    if status == errSecItemNotFound { status = SecItemAdd(key.merging(update){_,new in new} as CFDictionary,nil) }
    guard status == errSecSuccess else { throw Failure("Keychain could not save the login.") }
}

// Listen on loopback only. Validate state before accepting a browser callback.
final class Login {
    let listener: NWListener
    let queue = DispatchQueue(label:"org.taskpanel.login")
    var finished = false
    init() throws {
        let p = NWParameters.tcp
        p.requiredLocalEndpoint = .hostPort(host:"127.0.0.1",port:.any)
        listener = try NWListener(using:p)
    }
    func authorize(id:String, verifier:String) async throws -> (String,String) {
        let state = UUID().uuidString
        return try await withCheckedThrowingContinuation { continuation in
            var redirect = ""
            func finish(_ result:Result<(String,String),Error>) {
                guard !self.finished else { return }; self.finished = true
                self.listener.cancel(); continuation.resume(with:result)
            }
            listener.stateUpdateHandler = { status in
                if case .failed(let e) = status { finish(.failure(e)) }
                guard case .ready = status, let port = self.listener.port else { return }
                redirect = "http://127.0.0.1:" + String(port.rawValue) + "/"
                let args = ["client_id":id,"redirect_uri":redirect,"response_type":"code","scope":"https://www.googleapis.com/auth/tasks","access_type":"offline","prompt":"consent","state":state,"code_challenge_method":"S256","code_challenge":base64url(Data(SHA256.hash(data:Data(verifier.utf8))))]
                let url = URL(string:"https://accounts.google.com/o/oauth2/v2/auth?" + form(args))!
                DispatchQueue.main.async { NSWorkspace.shared.open(url) }
            }
            listener.newConnectionHandler = { connection in
                connection.start(queue:self.queue)
                connection.receive(minimumIncompleteLength:1,maximumLength:16384) { data,_,_,_ in
                    let line = String(decoding:data ?? Data(),as:UTF8.self).components(separatedBy:"\r\n").first ?? ""
                    let fields = line.split(separator:" ")
                    guard fields.count == 3, fields[0] == "GET", let parts = URLComponents(string:String(fields[1])), parts.path == "/", parts.queryItems?.first(where:{$0.name=="state"})?.value == state else { connection.cancel(); return }
                    let code = parts.queryItems?.first(where:{$0.name=="code"})?.value
                    let response = "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nConnection: close\r\n\r\nReturn to TaskPanel."
                    connection.send(content:Data(response.utf8),completion:.contentProcessed { _ in connection.cancel() })
                    if let code { finish(.success((code,redirect))) } else { finish(.failure(Failure("Google sign-in was cancelled."))) }
                }
            }
            listener.start(queue:queue)
            queue.asyncAfter(deadline:.now()+180) { finish(.failure(Failure("Sign-in timed out. Try again."))) }
        }
    }
}
struct Row: Identifiable {
    let id:String, title:String, parent:String?, position:String, notes:String
    let done:Bool
    init?(_ o:Object) {
        guard let id=o["id"] as? String else { return nil }
        self.id=id; title=o["title"] as? String ?? ""; parent=o["parent"] as? String
        position=o["position"] as? String ?? ""; notes=o["notes"] as? String ?? ""; done=o["status"] as? String=="completed"
    }
}
private struct TaskDrag {
    let listID: String
    let taskID: String
}

// Grab events stay in the panel, including when the floating window is inactive.
private struct ReorderGrip: NSViewRepresentable {
    let title: String
    let color: NSColor
    let enabled: Bool
    let move: (CGPoint, Bool) -> Void

    func makeNSView(context: Context) -> GripView { GripView() }

    func updateNSView(_ view: GripView, context: Context) {
        view.toolTip = enabled ? "Drag to reorder " + title : nil
        view.setAccessibilityLabel("Reorder " + title)
        if view.enabled != enabled { view.window?.invalidateCursorRects(for: view) }
        view.enabled = enabled
        view.color = color
        view.move = move
        view.needsDisplay = true
    }

    final class GripView: NSView {
        var enabled = true
        var color = NSColor.secondaryLabelColor
        var move: ((CGPoint, Bool) -> Void)?
        private var down: CGPoint?
        private var dragging = false

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func resetCursorRects() {
            if enabled { addCursorRect(bounds, cursor: .openHand) }
        }

        override func draw(_ dirtyRect: NSRect) {
            color.setFill()
            for row in -1...1 {
                for column in [-1, 1] {
                    let x = bounds.midX + CGFloat(column) * 2.25
                    let y = bounds.midY + CGFloat(row) * 4.5
                    NSBezierPath(ovalIn: CGRect(x: x - 1.25, y: y - 1.25, width: 2.5, height: 2.5)).fill()
                }
            }
        }

        override func mouseDown(with event: NSEvent) {
            if enabled { down = event.locationInWindow }
        }

        override func mouseDragged(with event: NSEvent) {
            guard let down, let point = panelPoint(for: event) else { return }
            let location = event.locationInWindow
            guard dragging || hypot(location.x - down.x, location.y - down.y) >= 4 else { return }
            dragging = true
            NSCursor.closedHand.set()
            move?(point, false)
        }

        override func mouseUp(with event: NSEvent) {
            defer { down = nil; dragging = false }
            guard dragging else { return }
            NSCursor.openHand.set()
            move?(panelPoint(for: event) ?? CGPoint(x: -1, y: -1), true)
        }

        private func panelPoint(for event: NSEvent) -> CGPoint? {
            guard let root = window?.contentView else { return nil }
            let point = root.convert(event.locationInWindow, from: nil)
            let y = root.isFlipped ? point.y : root.bounds.height - point.y
            return CGPoint(x: point.x, y: y)
        }
    }
}

enum TaskOrder {
    static func moving(_ source: String, onto target: String, among siblings: [String]) -> [String]? {
        guard source != target,
              let from = siblings.firstIndex(of: source),
              let to = siblings.firstIndex(of: target) else { return nil }
        var result = siblings
        result.remove(at: from)
        // Dropping downward places the task after the target; upward places it before.
        result.insert(source, at: to)
        return result
    }
}

@MainActor final class Model: ObservableObject {
    @Published var lists:[Row]=[]
    @Published var tasks:[Row]=[]
    @Published var selected=""
    @Published var message=""
    @Published var busy=false
    @Published var connected=false
    @Published var showControls = false
    var access="", expires=Date.distantPast
    func run(_ action:@escaping () async throws -> Void) {
        guard !busy else { return }; busy=true
        Task { defer { busy=false }; do { try await action(); message="" } catch { message=error.localizedDescription } }
    }
    func exchange(_ values:[String:String]) async throws {
        var r=URLRequest(url:URL(string:"https://oauth2.googleapis.com/token")!); r.httpMethod="POST"
        r.setValue("application/x-www-form-urlencoded",forHTTPHeaderField:"Content-Type"); r.httpBody=Data(form(values).utf8)
        let (d,res)=try await URLSession.shared.data(for:r)
        guard (res as? HTTPURLResponse)?.statusCode==200, let o=try JSONSerialization.jsonObject(with:d) as? Object, let t=o["access_token"] as? String else {
            if (try? JSONSerialization.jsonObject(with:d) as? Object)?["error"] as? String == "invalid_grant" { connected=false }
            throw Failure("Google could not renew access. Check your connection or sign in again.")
        }
        if let refresh=o["refresh_token"] as? String { try saveToken(refresh) }
        access=t; expires=Date().addingTimeInterval((o["expires_in"] as? Double ?? 3600)-60)
    }
    private var localClient: URL {
        URL.applicationSupportDirectory
            .appendingPathComponent("TaskPanel", isDirectory: true)
            .appendingPathComponent("google-client.json")
    }

    var hasClient: Bool {
        Bundle.main.url(forResource: "google-client", withExtension: "json") != nil
            || FileManager.default.fileExists(atPath: localClient.path)
    }

    private func parseClient(_ data: Data) throws -> [String: String] {
        guard let raw = try JSONSerialization.jsonObject(with: data) as? Object,
              let client = raw["installed"] as? Object,
              let id = client["client_id"] as? String,
              id.hasSuffix(".apps.googleusercontent.com"),
              let secret = client["client_secret"] as? String, !secret.isEmpty else {
            throw Failure("Choose a Google OAuth client JSON created for Desktop app.")
        }
        return ["client_id": id, "client_secret": secret]
    }

    func importClient(_ file: URL) throws {
        let accessed = file.startAccessingSecurityScopedResource()
        defer { if accessed { file.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: file)
        _ = try parseClient(data)
        try FileManager.default.createDirectory(at: localClient.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: localClient, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: localClient.path)
    }

    func client() throws -> [String: String] {
        let url = Bundle.main.url(forResource: "google-client", withExtension: "json") ?? localClient
        guard hasClient else { throw Failure("Import your Google Desktop client to sign in.") }
        return try parseClient(Data(contentsOf: url))
    }
    func login() async throws {
        var args=try client(); let verifier=UUID().uuidString+UUID().uuidString
        let (code,redirect)=try await Login().authorize(id:args["client_id"]!,verifier:verifier)
        args.merge(["grant_type":"authorization_code","code":code,"redirect_uri":redirect,"code_verifier":verifier]){_,v in v}
        try await exchange(args); connected=true; try await refresh()
    }
    func request(_ path:String,_ method:String="GET",_ body:Object?=nil) async throws -> Object {
        if Date()>=expires {
            guard let refresh=savedToken() else { connected=false; throw Failure("Sign in to Google.") }
            var args=try client();args["refresh_token"]=refresh;args["grant_type"]="refresh_token";try await exchange(args)
        }
        var r=URLRequest(url:URL(string:"https://tasks.googleapis.com/tasks/v1/"+path)!);r.httpMethod=method
        r.setValue("Bearer "+access,forHTTPHeaderField:"Authorization")
        if let body { r.httpBody=try JSONSerialization.data(withJSONObject:body);r.setValue("application/json",forHTTPHeaderField:"Content-Type") }
        let (d,res)=try await URLSession.shared.data(for:r);let status=(res as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { if status==401 { expires = .distantPast }; throw Failure("Google Tasks returned HTTP "+String(status)+". Refresh to check the latest state.") }
        return d.isEmpty ? [:] : (try JSONSerialization.jsonObject(with:d) as? Object ?? [:])
    }
    func pages(_ path:String) async throws -> [Row] {
        var rows=[Row](),token=""
        repeat { let o=try await request(path+(token.isEmpty ? "" : "&"+form(["pageToken":token])))
            rows += (o["items"] as? [Object] ?? []).compactMap(Row.init)
            token=o["nextPageToken"] as? String ?? ""
        } while !token.isEmpty
        return rows
    }
    func refresh() async throws {
        lists=try await pages("users/@me/lists?maxResults=100")
        let preferred=selected.isEmpty ? UserDefaults.standard.string(forKey:"list") : selected
        try await choose(lists.first(where:{$0.id==preferred})?.id ?? lists.first?.id ?? "")
    }
    func choose(_ id:String) async throws {
        let rows = id.isEmpty ? [] : try await pages("lists/"+id+"/tasks?maxResults=100&showHidden=true&showCompleted=true")
        tasks=rows; selected=id; UserDefaults.standard.set(id,forKey:"list")
    }
    func add(_ title:String,parent:String?) async throws {
        _=try await request("lists/"+selected+"/tasks"+(parent.map{"?"+form(["parent":$0])} ?? ""),"POST",["title":title]); try await choose(selected)
    }
    func toggle(_ row:Row) async throws {
        _=try await request("lists/"+selected+"/tasks/"+row.id,"PATCH",["status":row.done ? "needsAction":"completed"]);try await choose(selected)
    }
    fileprivate func canMove(_ drag: TaskDrag, onto target: Row) -> Bool {
        guard connected, !busy, !selected.isEmpty, drag.listID == selected,
              drag.taskID != target.id,
              let source = tasks.first(where: { $0.id == drag.taskID }) else { return false }
        return source.parent == target.parent
    }

    fileprivate func move(_ drag: TaskDrag, onto target: Row) {
        guard canMove(drag, onto: target) else { return }
        let siblings = tasks.filter { $0.parent == target.parent }.sorted { $0.position < $1.position }
        guard let order = TaskOrder.moving(drag.taskID, onto: target.id, among: siblings.map(\.id)),
              let index = order.firstIndex(of: drag.taskID) else { return }
        var parameters = [String: String]()
        if let parent = target.parent { parameters["parent"] = parent }
        if index > 0 { parameters["previous"] = order[index - 1] }
        let list = drag.listID
        let path = "lists/" + list + "/tasks/" + drag.taskID + "/move"
        let query = parameters.isEmpty ? "" : "?" + form(parameters)
        run {
            _ = try await self.request(path + query, "POST")
            try await self.choose(list)
        }
    }

    var ordered:[(Row,Int)] {
        var result=[(Row,Int)](), seen=Set<String>()
        let sorted=tasks.sorted{$0.position<$1.position}
        func visit(_ r:Row,_ level:Int) { guard seen.insert(r.id).inserted else{return};result.append((r,level));for child in sorted where child.parent==r.id { visit(child,level+1) } }
        for r in sorted where r.parent==nil {visit(r,0)};for r in sorted where !seen.contains(r.id){visit(r,0)};return result
    }
}
private struct NotebookPaper: View {
    let night: Bool
    let ink: Color
    var body: some View {
        Canvas { context, size in
            let page = Path(CGRect(origin: .zero, size: size))
            context.fill(page, with: .linearGradient(
                Gradient(colors: night ? [
                    Color(red: 0.16, green: 0.18, blue: 0.16),
                    Color(red: 0.10, green: 0.13, blue: 0.12)
                ] : [
                    Color(red: 1, green: 0.98, blue: 0.92),
                    Color(red: 0.96, green: 0.92, blue: 0.83)
                ]),
                startPoint: .zero, endPoint: CGPoint(x: size.width, y: size.height)
            ))

            var fibers = Path()
            for index in 0..<1800 {
                let x = CGFloat((index * 1103) % 2011) / 2011 * size.width
                let y = CGFloat((index * 683) % 1999) / 1999 * size.height
                fibers.addEllipse(in: CGRect(x: x, y: y, width: 1.1, height: 0.65))
            }
            context.fill(fibers, with: .color(ink.opacity(0.10)))

            var margin = Path()
            margin.move(to: CGPoint(x: 20, y: 37))
            margin.addLine(to: CGPoint(x: 20, y: size.height))
            context.stroke(margin, with: .color(Color(red: 0.70, green: 0.35, blue: 0.29).opacity(0.32)), lineWidth: 1)
        }
        .accessibilityHidden(true)
    }
}

struct PanelView:View {
    @ObservedObject var m:Model
    @State var draft=""
    @State private var choosingClient = false
    @State private var dropTarget: String?
    @State private var rowFrames: [String: CGRect] = [:]
    @State private var taskViewport = CGRect.zero
    @State var parent:String?
    @AppStorage("opacity") var opacity=0.94
    @AppStorage("nightPaper") private var night = false
    private var ink: Color {
        night ? Color(red: 0.94, green: 0.91, blue: 0.82) : Color(red: 0.14, green: 0.21, blue: 0.18)
    }
    private var brandAccent: Color {
        night ? Color(red: 0.64, green: 0.88, blue: 0.76) : Color(red: 0.10, green: 0.36, blue: 0.28)
    }
    let window:NSPanel
    var body:some View {
        VStack(alignment: .leading, spacing: 9) {
            titleBar
            if m.showControls {
                HStack(spacing: 8) {
                    Picker("Appearance", selection: $night) {
                        Label("Day", systemImage: "sun.max").tag(false)
                        Label("Night", systemImage: "moon.stars").tag(true)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .accessibilityLabel("Paper appearance")
                    .fixedSize()

                    Spacer(minLength: 0)
                    Text("Opacity").font(.caption).foregroundStyle(ink.opacity(0.76))
                    Slider(value: $opacity, in: 0.35...1)
                        .frame(width: 62)
                        .accessibilityLabel("Panel opacity")
                        .onChange(of: opacity) { window.alphaValue = $0 }
                }
                .padding(.bottom, 6)
            }
            if m.connected {
                Picker("List",selection:Binding(get:{m.selected},set:{id in parent=nil; m.run{try await m.choose(id)}})){ForEach(m.lists){Text($0.title).tag($0.id)}}.disabled(m.busy)
                ScrollView { VStack(alignment:.leading) { ForEach(m.ordered,id:\.0.id){row,level in
                    taskRow(row, level: level)
                } } }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                    taskViewport = $0
                }
                .disabled(m.busy)
                if let parent { HStack {Text("Subtask of "+(m.tasks.first{$0.id==parent}?.title ?? "")).lineLimit(1);Spacer();Button("Cancel"){self.parent=nil}} }
                HStack {TextField("New task",text:$draft);Button("Add"){let title=draft.trimmingCharacters(in:.whitespacesAndNewlines), p=parent;guard !title.isEmpty else{return};m.run{try await m.add(title,parent:p);draft="";parent=nil}} }.disabled(m.busy || m.selected.isEmpty)
                Button("Refresh"){m.run{try await m.refresh()}}.disabled(m.busy)
            } else {
                Text("Your tasks").font(.system(.title2, design: .serif).weight(.semibold))
                Button("Sign in with Google") {
                    if m.hasClient { m.run { try await m.login() } }
                    else { choosingClient = true }
                }.disabled(m.busy)
                if !m.hasClient { Text("Choose your Google Desktop client JSON to connect this preview.").font(.caption) }
            }
            if !m.message.isEmpty {Text(m.message).font(.caption)}
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.top, 4)
        .padding(.bottom, 16)
        .padding(.leading, 31)
        .padding(.trailing, 16)
        .frame(minWidth: 300, minHeight: 205)
        .foregroundStyle(ink)
        .environment(\.colorScheme, night ? .dark : .light)
        .tint(brandAccent)
        .background {
            NotebookPaper(night: night, ink: ink)
                .contentShape(Rectangle())
                .onTapGesture { m.showControls = true }
        }
        .clipShape(RoundedRectangle(cornerRadius: 15))
        .overlay {
            RoundedRectangle(cornerRadius: 15)
                .strokeBorder(ink.opacity(0.19), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification, object: window)) { _ in
            if !choosingClient { m.showControls = false }
        }
        .fileImporter(isPresented: $choosingClient, allowedContentTypes: [.json]) { result in
            m.run {
                try m.importClient(result.get())
                try await m.login()
            }
        }
    }

    private func taskRow(_ row: Row, level: Int) -> some View {
        HStack(spacing: 8) {
            ReorderGrip(title: row.title, color: NSColor(ink.opacity(0.66)), enabled: !m.busy) { point, finished in
                updateReorder(for: row, point: point, finished: finished)
            }
            .frame(width: 21, height: 26)

            Button { m.run { try await m.toggle(row) } } label: {
                Image(systemName: row.done ? "checkmark.circle.fill" : "circle")
            }
            .buttonStyle(.plain)
            Text(row.title)
                .font(.system(.body, design: .serif))
                .strikethrough(row.done)
                .foregroundStyle(ink.opacity(row.done ? 0.68 : 1))
                .help(row.notes)
            Spacer()
            if level == 0 {
                Button { parent = row.id } label: { Image(systemName: "plus") }
                    .help("Add subtask")
            }
        }
        .padding(.leading, CGFloat(level) * 15)
        .padding(.vertical, 6)
        .background {
            RoundedRectangle(cornerRadius: 6)
                .fill(dropTarget == row.id ? brandAccent.opacity(0.14) : .clear)
        }
        .contentShape(Rectangle())
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
            rowFrames[row.id] = $0
        }
        .onDisappear { rowFrames.removeValue(forKey: row.id) }
        .overlay(alignment: .bottom) {
            Rectangle().fill(ink.opacity(0.12)).frame(height: 1).allowsHitTesting(false)
        }
    }

    private func updateReorder(for row: Row, point: CGPoint, finished: Bool) {
        let drag = TaskDrag(listID: m.selected, taskID: row.id)
        let target = taskViewport.contains(point) ? m.tasks.first { candidate in
            m.canMove(drag, onto: candidate)
                && rowFrames[candidate.id]?.contains(point) == true
        } : nil
        dropTarget = finished ? nil : target?.id
        if finished, let target { m.move(drag, onto: target) }
    }

    private var titleBar: some View {
        HStack(spacing: 7) {
            if let mark = NSImage(named: "TaskPanel") {
                Image(nsImage: mark).resizable().frame(width: 19, height: 19)
                    .accessibilityHidden(true)
            }
            Text("TaskPanel").font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if m.showControls {
                Button(action: hidePanel) {
                    Label("Hide", systemImage: "eye.slash")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(brandAccent.opacity(0.13), in: Capsule())
                        .overlay { Capsule().strokeBorder(brandAccent.opacity(0.23)) }
                }
                .buttonStyle(.plain)
                .foregroundStyle(brandAccent)
                .help("Hide TaskPanel until reopened from the menu bar")
            }
            controlsButton
        }
        .frame(height: 32)
        .padding(.leading, 10)
        .padding(.trailing, 8)
        .padding(.leading, -23)
        .padding(.trailing, -8)
        .overlay(alignment: .bottom) { Rectangle().fill(ink.opacity(0.13)).frame(height: 1) }
    }

    private var controlsButton: some View {
        Button { m.showControls.toggle() } label: {
            Image(systemName: m.showControls ? "chevron.up" : "ellipsis")
                .font(.system(size: 14, weight: .semibold))
                .frame(minWidth: 26, minHeight: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(brandAccent)
        .accessibilityLabel(m.showControls ? "Hide panel controls" : "Show panel controls")
        .help(m.showControls ? "Hide panel controls" : "Show panel controls")
    }

    private func hidePanel() {
        m.showControls = false
        window.orderOut(nil)
    }
}
// The panel can accept a text field without drawing the system title bar.
final class NotebookPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor final class Delegate:NSObject,NSApplicationDelegate {
    let model=Model(), panel=NotebookPanel(contentRect:NSRect(x:0,y:0,width:350,height:390),styleMask:[.borderless,.resizable,.nonactivatingPanel],backing:.buffered,defer:false)
    var item:NSStatusItem!
    private var outsideClickMonitor: Any?
    func applicationDidFinishLaunching(_ notification:Notification){
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let mark = NSImage(named: "MenuBar") {
            mark.size = NSSize(width: 19, height: 19)
            mark.isTemplate = true
            item.button?.image = mark
        } else {
            item.button?.title = "☑"
        }
        item.button?.toolTip = "TaskPanel"
        item.button?.setAccessibilityLabel("TaskPanel")
        let menu=NSMenu();item.menu=menu
        for (name,selector) in [("Show / hide tasks",#selector(showHide)),("Toggle click-through",#selector(clickThrough)),("Disconnect Google",#selector(disconnect)),("Quit",#selector(quit))] {let entry=menu.addItem(withTitle:name,action:selector,keyEquivalent:"");entry.target=self}
        panel.title="TaskPanel";panel.isReleasedWhenClosed=false;panel.level = .floating;panel.hidesOnDeactivate=false;panel.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.minSize = NSSize(width: 300, height: 225)
        panel.isMovableByWindowBackground = true
        panel.contentView=NSHostingView(rootView:PanelView(m:model,window:panel));panel.center();panel.setFrameAutosaveName("TaskPanel");panel.alphaValue=UserDefaults.standard.object(forKey:"opacity") as? Double ?? 0.94;panel.orderFrontRegardless()
        // A nonactivating panel may never become key. Observe clicks delivered
        // to other apps as well as the panel's own loss of key status.
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            Task { @MainActor in self?.model.showControls = false }
        }
        if savedToken() != nil {model.connected=true;model.run{try await self.model.refresh()}}
        Timer.scheduledTimer(withTimeInterval:60,repeats:true){_ in Task{@MainActor in if self.model.connected {self.model.run{try await self.model.refresh()}}}}
    }
    func applicationWillTerminate(_ notification: Notification) {
        if let outsideClickMonitor { NSEvent.removeMonitor(outsideClickMonitor) }
    }

    @objc func showHide() {
        model.showControls = false
        if panel.isVisible { panel.orderOut(nil) }
        else { panel.orderFrontRegardless() }
    }
    @objc func clickThrough(){panel.ignoresMouseEvents.toggle()}
    @objc func disconnect(){guard !model.busy else{return};SecItemDelete(key as CFDictionary);model.access="";model.expires = .distantPast;model.tasks=[];model.lists=[];model.selected="";model.connected=false}
    @objc func quit(){NSApp.terminate(nil)}
}
let app=NSApplication.shared
let delegate=MainActor.assumeIsolated { Delegate() }
app.setActivationPolicy(.accessory);app.delegate=delegate;app.run()
