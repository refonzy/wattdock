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
    @Published var showingSettings = false
    @Published var thresholdEnabled = UserDefaults.standard.object(forKey: "thresholdEnabled") as? Bool ?? true {
        didSet { UserDefaults.standard.set(thresholdEnabled, forKey: "thresholdEnabled"); notified = false }
    }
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
    var above: Bool { thresholdEnabled && (metric ?? -.infinity) >= threshold }
    var metricName: String { mode == "Input" ? "Estimated input" : "Estimated system load" }

    func refresh() {
        sequence += 1
        let inventory = sequence == 1 || sequence % 3 == 0
        var next = PowerMonitor.read(includeInventory: inventory)
        if !inventory { next.ports = reading.ports; next.devices = reading.devices }
        reading = next
        history.append(next)
        if history.count > 120 { history.removeFirst(history.count - 120) }
        guard alerts && thresholdEnabled else { return }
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
            let maximum = max(10, threshold <= 100 ? threshold * 1.15 : 0, (values.compactMap { $0 }.max() ?? 0) * 1.15)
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
                }.stroke(.orange.opacity(threshold <= 100 ? 0.8 : 0), style: StrokeStyle(lineWidth:1,dash:[4,4]))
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
    @AppStorage("showGraph") private var showGraph = false
    @AppStorage("showPorts") private var showPorts = false
    @AppStorage("showElectrical") private var showElectrical = false
    @AppStorage("showDevices") private var showDevices = true

    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:10) {
                if let icon = NSImage(named: NSImage.applicationIconName) {
                    Image(nsImage:icon).resizable().scaledToFit().frame(width:30,height:30)
                } else {
                    Image(systemName:"bolt.fill").font(.title2).foregroundStyle(.teal)
                }
                Text("WattDock").font(.system(size:19,weight:.semibold))
                Spacer()
                Button {
                    model.showingSettings.toggle()
                } label: {
                    Label(model.showingSettings ? "Done" : "Settings",
                          systemImage:model.showingSettings ? "checkmark" : "gearshape")
                }
                .buttonStyle(.bordered).accessibilityIdentifier("settingsButton")
            }.padding(.horizontal,19).padding(.vertical,14)
            Divider()
            ScrollView {
                VStack(alignment:.leading,spacing:12) {
                    if model.showingSettings { settingsView }
                    else { overview }
                }.padding(19).frame(maxWidth:.infinity,alignment:.leading)
            }
        }
        .frame(minWidth:360,idealWidth:400,minHeight:380,idealHeight:500)
        .background(Color(nsColor:.windowBackgroundColor))
    }

    private var overview: some View {
        Group {
            VStack(spacing:6) {
                Text(model.metricName).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                Text(watts(model.metric)).font(.system(size:56,weight:.semibold,design:.rounded))
                    .monospacedDigit().foregroundStyle(model.above ? Color.orange : Color.primary)
                    .accessibilityIdentifier("primaryWatt")
                HStack(spacing:5) {
                    Circle().fill(model.reading.external == true ? Color.teal : Color.secondary).frame(width:7,height:7)
                    Text(model.reading.external == true ? "Connected to power" : model.reading.external == false ? "Running on battery" : "Power source unknown")
                }.font(.caption).foregroundStyle(.secondary)
                if model.above {
                    Label("Above your watt alert",systemImage:"exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
                }
            }.frame(maxWidth:.infinity).padding(.vertical,19)
                .background(.quaternary.opacity(0.65),in:RoundedRectangle(cornerRadius:16))
            HStack(spacing:10) {
                stat("Adapter capacity",watts(model.reading.adapterWatts),icon:"powerplug.fill")
                stat("System load",watts(model.reading.loadWatts),icon:"cpu")
            }
            if showDevices {
                VStack(alignment:.leading,spacing:7) {
                    HStack {
                        Label("USB devices",systemImage:"cable.connector").font(.subheadline.weight(.semibold))
                        Spacer()
                        Text("\(model.reading.devices.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    if model.reading.devices.isEmpty {
                        Text("No USB devices detected").font(.caption).foregroundStyle(.secondary)
                    } else {
                        ForEach(model.reading.devices) { device in
                            HStack { Text(device.name).lineLimit(1); Spacer(); Text("W —").foregroundStyle(.secondary) }.font(.subheadline)
                            if showElectrical {
                                if let val=device.requestedMA { row("Reported request",scalar(val,unit:"mA")) }
                                if let val=device.availableMA { row("Reported availability",scalar(val,unit:"mA")) }
                            }
                        }
                        Text("Individual USB output watts are not exposed by macOS.").font(.caption2).foregroundStyle(.secondary)
                    }
                }.padding(12).background(.quaternary.opacity(0.5),in:RoundedRectangle(cornerRadius:12))
            }
            if showGraph {
                VStack(alignment:.leading,spacing:7) {
                    Text("Recent power").font(.subheadline.weight(.semibold))
                    PowerGraph(values:model.series,threshold:model.thresholdEnabled ? model.threshold : 1000)
                    let valid = model.series.compactMap{$0}
                    HStack { Text("Avg \(watts(valid.isEmpty ? nil : valid.reduce(0,+)/Double(valid.count)))"); Spacer(); Text("Peak \(watts(valid.max()))") }
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }.padding(12).background(.quaternary.opacity(0.5),in:RoundedRectangle(cornerRadius:12))
            }
            if showElectrical {
                VStack(alignment:.leading,spacing:7) {
                    Text("Electrical details").font(.subheadline.weight(.semibold))
                    if let name=model.reading.adapterName { Text(name).font(.caption).foregroundStyle(.secondary) }
                    row("Input voltage",scalar(model.reading.inputVoltage,unit:"V"))
                    row("Input current",scalar(model.reading.inputAmps,unit:"A"))
                    row("Net battery power",watts(model.reading.batteryWatts))
                }.padding(12).background(.quaternary.opacity(0.5),in:RoundedRectangle(cornerRadius:12))
            }
            if showPorts {
                VStack(alignment:.leading,spacing:7) {
                    Text("Physical ports").font(.subheadline.weight(.semibold))
                    if model.reading.ports.isEmpty { Text("Port inventory unavailable").font(.caption).foregroundStyle(.secondary) }
                    ForEach(model.reading.ports) { port in
                        VStack(alignment:.leading,spacing:2) {
                            HStack {
                                Text(port.label).font(.subheadline.weight(.medium)); Spacer()
                                if let p=port.incomingWatts { Text(watts(p)).monospacedDigit().font(.caption) }
                            }
                            Text(port.status).font(.caption2).foregroundStyle(.secondary)
                        }.padding(.vertical,3)
                    }
                }.padding(12).background(.quaternary.opacity(0.5),in:RoundedRectangle(cornerRadius:12))
            }
            Text("Estimated Mac telemetry • not a USB power meter").font(.caption2).foregroundStyle(.secondary)
                .frame(maxWidth:.infinity,alignment:.center)
        }
    }
    private var settingsView: some View {
        Group {
            Text("Settings").font(.title2.weight(.semibold)).accessibilityIdentifier("settingsTitle")
            VStack(alignment:.leading,spacing:10) {
                Text("Power display").font(.headline)
                Picker("Metric",selection:$model.mode) { Text("Input").tag("Input"); Text("System load").tag("System") }.pickerStyle(.segmented)
                Text("Controls the large reading and menu-bar value.").font(.caption).foregroundStyle(.secondary)
            }.padding(12).frame(maxWidth:.infinity,alignment:.leading).background(.quaternary.opacity(0.5),in:RoundedRectangle(cornerRadius:12))
            VStack(alignment:.leading,spacing:12) {
                Text("Show on dashboard").font(.headline)
                Toggle("Power graph",isOn:$showGraph)
                Toggle("Voltage, current and battery power",isOn:$showElectrical)
                Toggle("Physical USB-C ports",isOn:$showPorts)
                Toggle("Connected USB devices",isOn:$showDevices)
                Button("Restore simple layout") {
                    showGraph=false; showElectrical=false; showPorts=false; showDevices=true
                }.font(.caption)
            }.toggleStyle(.switch).padding(12).background(.quaternary.opacity(0.5),in:RoundedRectangle(cornerRadius:12))
            VStack(alignment:.leading,spacing:9) {
                Toggle("Watt alert",isOn:$model.thresholdEnabled).toggleStyle(.switch)
                HStack { Text("Threshold").foregroundStyle(.secondary); Spacer(); Text("\(Int(model.threshold)) W").monospacedDigit() }
                Slider(value:$model.threshold,in:1...100,step:1).disabled(!model.thresholdEnabled)
                Text("Alerts when your selected metric crosses the threshold. Does not physically limit power.").font(.caption).foregroundStyle(.secondary)
                Button(model.alerts ? "Disable notifications" : "Enable notifications") { model.toggleNotifications() }.disabled(!model.thresholdEnabled)
            }.padding(12).background(.quaternary.opacity(0.5),in:RoundedRectangle(cornerRadius:12))
            HStack {
                Button("Copy power report") { model.copyReport() }
                Spacer()
                Button("Quit WattDock") { NSApplication.shared.terminate(nil) }
            }.buttonStyle(.borderless)
            if !model.feedback.isEmpty { Text(model.feedback).font(.caption).foregroundStyle(.secondary) }
            Text("WattDock 0.1.2 • Local only • No privileged helper").font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func stat(_ label:String,_ value:String,icon:String) -> some View {
        VStack(alignment:.leading,spacing:8) {
            Label(label,systemImage:icon).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Text(value).font(.system(size:22,weight:.semibold,design:.rounded)).monospacedDigit()
        }.padding(12).frame(maxWidth:.infinity,alignment:.leading)
            .background(.quaternary.opacity(0.5),in:RoundedRectangle(cornerRadius:12))
    }
    private func row(_ name:String,_ value:String) -> some View {
        HStack { Text(name).foregroundStyle(.secondary); Spacer(); Text(value).monospacedDigit() }.font(.caption)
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
        model.$reading.combineLatest(model.$mode,model.$threshold,model.$thresholdEnabled)
            .sink { [weak self] reading, mode, threshold, enabled in
                let metric = mode == "Input" ? reading.inputWatts : reading.loadWatts
                self?.item?.button?.title = metric == nil ? "W —" : watts(metric)
                self?.item?.button?.contentTintColor = enabled && (metric ?? -1) >= threshold ? .systemOrange : nil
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
                self.model.showingSettings = true
                window.contentView?.layoutSubtreeIfNeeded()
                guard self.model.showingSettings && window.isVisible else { exit(1) }
                self.model.showingSettings = false
                window.contentView?.layoutSubtreeIfNeeded()
                print("WattDock UI smoke test passed: dashboard, settings transition and status item available.")
                fflush(stdout)
                NSApplication.shared.terminate(nil)
            }
        }
    }

    @objc private func showDashboard() {
        if window == nil {
            let controller = NSHostingController(rootView: Dashboard(model:model))
            let win = NSWindow(contentRect:NSRect(x:0,y:0,width:410,height:490),
                               styleMask:[.titled,.closable,.miniaturizable,.resizable],
                               backing:.buffered,defer:false)
            win.contentViewController = controller
            win.title = "WattDock"
            win.minSize = NSSize(width:365,height:380)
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
