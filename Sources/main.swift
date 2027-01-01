import AppKit
import SwiftUI
import Combine
import UserNotifications

private func watts(_ value: Double?) -> String {
    guard let value else { return "—" }
    return String(format: "%.1f W", value)
}
private func scalar(_ value: Double?, unit: String) -> String {
    guard let value else { return "—" }
    return String(format: "%.2f %@", value, unit)
}

@MainActor
final class DashboardModel: ObservableObject {
    @Published var reading = PowerReading()
    @Published var history: [PowerReading] = []
    @Published var threshold: Double = 25 {
        didSet { UserDefaults.standard.set(threshold, forKey: "alertThreshold"); notified = false }
    }
    @Published var mode = "Input" {
        didSet { UserDefaults.standard.set(mode, forKey: "displayMode"); notified = false }
    }
    @Published var alerts = false
    @Published var feedback = ""
    var timer: Timer?
    private var notified = false
    private var sequence = 0

    init() {
        let saved = UserDefaults.standard.double(forKey:"alertThreshold")
        if (1...100).contains(saved) { threshold = saved }
        if let savedMode = UserDefaults.standard.string(forKey:"displayMode"), ["Input","System"].contains(savedMode) { mode = savedMode }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        timer?.tolerance = 0.5
    }

    var metric: Double? { mode == "Input" ? reading.inputWatts : reading.loadWatts }
    var series: [Double?] { history.map { mode == "Input" ? $0.inputWatts : $0.loadWatts } }
    var above: Bool { (metric ?? -.infinity) >= threshold }
    var metricName: String { mode == "Input" ? "Estimated input" : "Estimated system load" }

    func refresh() {
        sequence += 1
        let inventory = sequence == 1 || sequence % 3 == 0
        var next = PowerMonitor.read(includeInventory: inventory)
        if !inventory { next.ports = reading.ports; next.devices = reading.devices }
        reading = next
        history.append(next)
        if history.count > 120 { history.removeFirst(history.count - 120) }
        guard alerts else { return }
        if let value = metric, value >= threshold, !notified {
            notified = true
            let content = UNMutableNotificationContent()
            content.title = "WattDock power threshold"
            content.body = "\(metricName): \(watts(value)); threshold \(watts(threshold)). This is an alert, not a hardware limit."
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        } else if let value = metric, value < threshold - 1 { notified = false }
    }

    func toggleNotifications() {
        if alerts { alerts = false; feedback = "Notifications off."; return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            Task { @MainActor in
                self.alerts = granted
                self.feedback = granted ? "Notifications enabled for this session." : "Notifications unavailable. The on-screen threshold still works."
                self.notified = false
            }
        }
    }

    func copyReport() {
        if let data = try? JSONSerialization.data(withJSONObject: reading.json, options: [.prettyPrinted, .sortedKeys]),
           let text = String(data: data, encoding: .utf8) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            feedback = "Power report copied (no serial numbers)."
        }
    }
}

struct PowerGraph: View {
    let values: [Double?]
    let threshold: Double
    var body: some View {
        GeometryReader { g in
            let maximum = max(10, threshold * 1.15, (values.compactMap { $0 }.max() ?? 0) * 1.15)
            let y = { (v: Double) in g.size.height * (1 - min(1, v / maximum)) }
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.07))
                Path { p in
                    for n in 1...3 {
                        let h = g.size.height * Double(n) / 4
                        p.move(to: CGPoint(x: 0,y: h)); p.addLine(to: CGPoint(x:g.size.width,y:h))
                    }
                }.stroke(.secondary.opacity(0.13), lineWidth: 1)
                Path { p in
                    p.move(to: CGPoint(x:0,y:y(threshold))); p.addLine(to: CGPoint(x:g.size.width,y:y(threshold)))
                }.stroke(.orange.opacity(0.8), style: StrokeStyle(lineWidth:1,dash:[4,4]))
                Path { p in
                    var started = false
                    for (idx, value) in values.enumerated() {
                        guard let value else { started = false; continue }
                        let x = g.size.width * Double(idx) / Double(max(values.count - 1, 1))
                        let point = CGPoint(x:x,y:y(value))
                        if !started { p.move(to:point); started = true } else { p.addLine(to:point) }
                    }
                }.stroke(Color.teal, style: StrokeStyle(lineWidth:2.2,lineCap:.round,lineJoin:.round))
            }.overlay(alignment:.topLeading) {
                if values.compactMap({$0}).isEmpty { Text("No valid telemetry").font(.caption).foregroundStyle(.secondary).padding(10) }
            }
        }.frame(height: 82)
    }
}

struct Dashboard: View {
    @ObservedObject var model: DashboardModel
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:14) {
                HStack {
                    Image(systemName:"bolt.circle.fill").font(.system(size:25)).foregroundStyle(.teal)
                    VStack(alignment:.leading,spacing:2) {
                        Text("WattDock").font(.title2.bold())
                        Text("Mac power and USB port monitor").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(model.reading.external == true ? "AC" : model.reading.external == false ? "Battery" : "Unknown")
                        .font(.caption.weight(.medium)).padding(6).background(.quaternary,in:Capsule())
                }
                VStack(alignment:.leading,spacing:8) {
                    Picker("Metric",selection:$model.mode) { Text("Input").tag("Input"); Text("System load").tag("System") }.pickerStyle(.segmented)
                    Text(model.metricName.uppercased()).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    HStack(alignment:.firstTextBaseline) {
                        Text(watts(model.metric)).font(.system(size:42,weight:.semibold,design:.rounded)).monospacedDigit()
                            .foregroundStyle(model.above ? Color.orange : Color.primary)
                        Spacer()
                        if model.above { Label("Above threshold",systemImage:"exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange) }
                    }
                    PowerGraph(values:model.series,threshold:model.threshold)
                    HStack {
                        let valid = model.series.compactMap{$0}
                        Text("Avg \(watts(valid.isEmpty ? nil : valid.reduce(0,+)/Double(valid.count)))")
                        Spacer()
                        Text("Peak \(watts(valid.max()))")
                    }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }.padding(12).background(.quaternary.opacity(0.7),in:RoundedRectangle(cornerRadius:12))
                VStack(alignment:.leading,spacing:7) {
                    Text("Power details").font(.headline)
                    detail("Adapter capacity",watts(model.reading.adapterWatts))
                    if let name = model.reading.adapterName { Text(name).font(.caption).foregroundStyle(.secondary) }
                    detail("Input voltage",scalar(model.reading.inputVoltage,unit:"V"))
                    detail("Input current",scalar(model.reading.inputAmps,unit:"A"))
                    detail("Estimated system load",watts(model.reading.loadWatts))
                    detail("Net battery power",watts(model.reading.batteryWatts))
                    Text("Adapter capacity is negotiated power, not current draw. Telemetry is a best-effort estimate, not a wall meter.").font(.caption).foregroundStyle(.secondary)
                }
                Divider()
                VStack(alignment:.leading,spacing:8) {
                    Text("Physical ports").font(.headline)
                    if model.reading.ports.isEmpty { Text("Port inventory unavailable on this Mac.").font(.caption).foregroundStyle(.secondary) }
                    ForEach(model.reading.ports) { port in
                        VStack(alignment:.leading,spacing:4) {
                            HStack {
                                Image(systemName:"cable.connector").foregroundStyle(port.active == true ? Color.teal : Color.secondary)
                                Text(port.label).font(.subheadline.weight(.medium))
                                Spacer()
                                if let p = port.incomingWatts { Text(watts(p)).font(.subheadline.monospacedDigit()) }
                            }
                            Text(port.status).font(.caption).foregroundStyle(.secondary)
                            if let v=port.incomingVoltage, let a=port.incomingAmps {
                                Text("Negotiated input: \(scalar(v,unit:"V")) × \(scalar(a,unit:"A"))").font(.caption2).foregroundStyle(.secondary)
                            }
                        }.padding(8).frame(maxWidth:.infinity,alignment:.leading).background(.quaternary.opacity(0.6),in:RoundedRectangle(cornerRadius:8))
                    }
                }
                VStack(alignment:.leading,spacing:8) {
                    Text("Connected USB devices").font(.headline)
                    if model.reading.devices.isEmpty { Text("No enumerated USB devices.").font(.caption).foregroundStyle(.secondary) }
                    ForEach(model.reading.devices) { device in
                        VStack(alignment:.leading,spacing:4) {
                            Text(device.name).font(.subheadline.weight(.medium))
                            if let vendor=device.vendor { Text(vendor).font(.caption).foregroundStyle(.secondary) }
                            if let val=device.requestedMA { detail("Reported request",scalar(val,unit:"mA")) }
                            if let val=device.availableMA { detail("Reported availability",scalar(val,unit:"mA")) }
                            detail("Actual output", "Unavailable")
                        }.padding(8).frame(maxWidth:.infinity,alignment:.leading).background(.quaternary.opacity(0.5),in:RoundedRectangle(cornerRadius:8))
                    }
                    Text("macOS does not expose a documented per-device USB watt meter or adjustable USB-PD watt limit. Charge-only cables may not enumerate. External power measurement/control hardware is required for those functions.").font(.caption).foregroundStyle(.secondary)
                }
                Divider()
                VStack(alignment:.leading,spacing:8) {
                    HStack { Text("Watt alert").font(.headline); Spacer(); Text("\(Int(model.threshold)) W").monospacedDigit() }
                    Slider(value:$model.threshold,in:1...100,step:1)
                    Text("Alerts when the selected measured metric crosses the threshold. Does not change hardware power.").font(.caption).foregroundStyle(.secondary)
                    Button(model.alerts ? "Disable notifications" : "Enable notifications") { model.toggleNotifications() }.buttonStyle(.bordered)
                    if !model.feedback.isEmpty { Text(model.feedback).font(.caption).foregroundStyle(.secondary) }
                }
                HStack {
                    Button("Copy report") { model.copyReport() }
                    Spacer()
                    Button("Quit") { NSApplication.shared.terminate(nil) }.keyboardShortcut("q")
                }.buttonStyle(.borderless)
                Text("v0.1.1 • Local only • No privileged helper").font(.caption2).foregroundStyle(.secondary)
            }.padding(16)
        }.frame(width:395,height:625)
    }
    private func detail(_ name:String,_ value:String) -> some View {
        HStack { Text(name).foregroundStyle(.secondary); Spacer(); Text(value).monospacedDigit() }.font(.subheadline)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var item: NSStatusItem?
    private var window: NSWindow?
    private let model = DashboardModel()
    private var subscriptions = Set<AnyCancellable>()
    private let smokeTest = CommandLine.arguments.contains("--ui-smoke-test")

    func applicationDidFinishLaunching(_ notification: Notification) {
        let status = NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
        item = status
        status.button?.image = NSImage(systemSymbolName:"bolt.fill",accessibilityDescription:"WattDock")
        status.button?.imagePosition = .imageLeading
        status.button?.target = self
        status.button?.action = #selector(showDashboard)
        model.$reading.combineLatest(model.$mode,model.$threshold)
            .sink { [weak self] reading, mode, threshold in
                let metric = mode == "Input" ? reading.inputWatts : reading.loadWatts
                self?.item?.button?.title = metric == nil ? "W —" : watts(metric)
                self?.item?.button?.contentTintColor = (metric ?? -1) >= threshold ? .systemOrange : nil
                self?.item?.button?.toolTip = "WattDock • \(mode == "Input" ? "Estimated input" : "Estimated system load")"
            }.store(in:&subscriptions)
        showDashboard()
        if smokeTest {
            DispatchQueue.main.asyncAfter(deadline:.now() + 2) { [weak self] in
                guard let self, let window = self.window, window.isVisible,
                      window.contentViewController != nil, self.item?.button != nil else {
                    fputs("WattDock UI smoke test failed: visible window or status item missing.\n",stderr)
                    exit(1)
                }
                print("WattDock UI smoke test passed: dashboard visible and status item available.")
                fflush(stdout)
                NSApplication.shared.terminate(nil)
            }
        }
    }

    @objc private func showDashboard() {
        if window == nil {
            let controller = NSHostingController(rootView: Dashboard(model:model))
            let win = NSWindow(contentRect:NSRect(x:0,y:0,width:415,height:670),
                               styleMask:[.titled,.closable,.miniaturizable,.resizable],
                               backing:.buffered,defer:false)
            win.contentViewController = controller
            win.title = "WattDock"
            win.minSize = NSSize(width:395,height:400)
            win.isReleasedWhenClosed = false
            win.center()
            window = win
        }
        window?.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate(ignoringOtherApps:true)
    }

    func applicationShouldHandleReopen(_ sender:NSApplication, hasVisibleWindows flag:Bool) -> Bool {
        showDashboard()
        return true
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication) -> Bool { false }
}

if CommandLine.arguments.contains("--self-test") {
    PowerMonitor.selfTest()
    exit(0)
}
if CommandLine.arguments.contains("--diagnose") {
    let reading = PowerMonitor.read()
    let data = try JSONSerialization.data(withJSONObject: reading.json, options:[.prettyPrinted,.sortedKeys])
    print(String(data:data,encoding:.utf8) ?? "{}")
    exit(0)
}
MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let delegate = AppDelegate()
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
