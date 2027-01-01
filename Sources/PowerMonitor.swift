import Foundation
import IOKit
import IOKit.ps

func number(_ value: Any?) -> Double? {
    guard let n = value as? NSNumber else { return nil }
    let x = n.doubleValue
    return x.isFinite ? x : nil
}

func bounded(_ value: Any?, scale: Double = 1, max: Double = 1000) -> Double? {
    guard let v = number(value), v >= 0, v / scale <= max else { return nil }
    return v / scale
}

struct PortReading: Identifiable, Equatable {
    let id: String
    let label: String
    let active: Bool?
    let incomingWatts: Double?
    let incomingVoltage: Double?
    let incomingAmps: Double?
    var status: String {
        if active == false { return "Disconnected" }
        if incomingWatts != nil { return "Power input • negotiated" }
        if active == true { return "Connected • direction not verified" }
        return "Status unavailable"
    }
}

struct USBReading: Identifiable, Equatable {
    let id: UInt64
    let name: String
    let vendor: String?
    let requestedMA: Double?
    let availableMA: Double?
}

struct PowerReading: Equatable {
    var at = Date()
    var external: Bool?
    var adapterName: String?
    var adapterWatts: Double?
    var inputWatts: Double?
    var loadWatts: Double?
    var inputVoltage: Double?
    var inputAmps: Double?
    var batteryWatts: Double?
    var ports: [PortReading] = []
    var devices: [USBReading] = []

    static func parse(external: Bool?, adapter: [String: Any], telemetry: [String: Any],
                      batteryVoltage: Any?, batteryCurrent: Any?) -> PowerReading {
        var r = PowerReading()
        r.external = external
        if external == true {
            r.adapterName = (adapter["Name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            r.adapterWatts = bounded(adapter["Watts"], max: 300)
            r.inputVoltage = bounded(telemetry["SystemVoltageIn"], scale: 1000, max: 60)
            r.inputAmps = bounded(telemetry["SystemCurrentIn"], scale: 1000, max: 15)
            // These IORegistry telemetry fields are not a stable public contract.
            // Validate against voltage × current when all values exist.
            if let p = bounded(telemetry["SystemPowerIn"], scale: 1000, max: 300),
               let v = r.inputVoltage, let i = r.inputAmps, v > 0,
               abs(p - v * i) <= max(2.0, p * 0.25) {
                r.inputWatts = p
            }
        }
        r.loadWatts = bounded(telemetry["SystemLoad"], scale: 1000, max: 300)
        if let v = bounded(batteryVoltage, scale: 1000, max: 30), v > 0,
           let i = (batteryCurrent as? NSNumber)?.int64Value, abs(Double(i)) <= 20000 {
            r.batteryWatts = v * Double(i) / 1000
        }
        return r
    }

    var json: [String: Any] {
        var d: [String: Any] = ["measurementNote":"Input and system load are reported telemetry estimates; USB output per device is unavailable."]
        func add(_ key: String, _ value: Any?) { d[key] = value ?? NSNull() }
        add("externalPower", external)
        add("adapterName", adapterName)
        add("adapterCapacityW", adapterWatts)
        add("estimatedInputW", inputWatts)
        add("estimatedSystemLoadW", loadWatts)
        add("inputVoltageV", inputVoltage)
        add("inputCurrentA", inputAmps)
        add("netBatteryPowerW", batteryWatts)
        d["ports"] = ports.map { p -> [String: Any] in
            ["label": p.label, "status": p.status, "negotiatedInputW": p.incomingWatts as Any? ?? NSNull(),
             "actualOutputW": NSNull()]
        }
        d["usbDevices"] = devices.map { u -> [String: Any] in
            ["name": u.name, "reportedRequestedMA": u.requestedMA as Any? ?? NSNull(),
             "reportedAvailableMA": u.availableMA as Any? ?? NSNull(), "actualOutputW": NSNull()]
        }
        return d
    }
}

enum PowerMonitor {
    static func property(_ service: io_service_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    static func services(_ className: String, _ block: (io_service_t) -> Void) {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(className), &iterator) == KERN_SUCCESS else { return }
        defer { IOObjectRelease(iterator) }
        while true {
            let service = IOIteratorNext(iterator)
            if service == 0 { break }
            block(service)
            IOObjectRelease(service)
        }
    }

    static func ports() -> [PortReading] {
        // Read-only, best-effort discovery. Never write a private property,
        // issue an SMC command, reset a port, or infer output wattage.
        struct Key: Hashable { let type: String; let number: Int }
        var active: [Key: Bool] = [:]
        var negotiated: [Key: [String: Any]] = [:]
        func key(_ s: io_service_t) -> Key? {
            guard let type = property(s, "ParentBuiltInPortTypeDescription") as? String,
                  let n = number(property(s, "ParentBuiltInPortNumber")), n > 0, n < 100 else { return nil }
            return Key(type: type, number: Int(n))
        }
        services("IOPortTransportStateCC") { s in
            guard let k = key(s), let flag = (property(s, "Active") as? NSNumber)?.boolValue else { return }
            active[k] = (active[k] == true || flag)
        }
        services("IOPortFeaturePowerSource") { s in
            guard let k = key(s), active[k] == true,
                  let option = property(s, "WinningPowerSourceOption") as? [String: Any],
                  bounded(option["Max Power (mW)"], scale: 1000, max: 300) != nil else { return }
            // A winning input power option is a negotiated ceiling, NOT measured consumption.
            if negotiated[k] == nil { negotiated[k] = option }
        }
        return active.keys.sorted { ($0.type, $0.number) < ($1.type, $1.number) }.map { k in
            let option = negotiated[k] ?? [:]
            return PortReading(id: "\(k.type)-\(k.number)", label: "\(k.type) \(k.number)",
                               active: active[k],
                               incomingWatts: bounded(option["Max Power (mW)"], scale: 1000, max: 300),
                               incomingVoltage: bounded(option["Voltage (mV)"], scale: 1000, max: 60),
                               incomingAmps: bounded(option["Max Current (mA)"], scale: 1000, max: 15))
        }
    }

    static func usbDevices() -> [USBReading] {
        var devices: [USBReading] = []
        services("IOUSBHostDevice") { s in
            var id: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(s, &id) == KERN_SUCCESS else { return }
            let name = property(s, "USB Product Name") as? String ?? "USB device"
            let vendor = property(s, "USB Vendor Name") as? String
            let required = bounded(property(s, "USB Current Required") ?? property(s, "kUSBCurrentRequired"), max: 10000)
            let available = bounded(property(s, "USB Current Available") ?? property(s, "kUSBCurrentAvailable"), max: 10000)
            devices.append(USBReading(id: id, name: name, vendor: vendor, requestedMA: required, availableMA: available))
        }
        return devices.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }

    static func read(includeInventory: Bool = true) -> PowerReading {
        var result = PowerReading()
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        if service != 0 {
            defer { IOObjectRelease(service) }
            let external = (property(service, "ExternalConnected") as? NSNumber)?.boolValue
            // Official IOPS adapter API where available; AppleSmartBattery is a read-only fallback.
            var adapter = property(service, "AdapterDetails") as? [String: Any] ?? [:]
            if let details = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any] {
                adapter.merge(details) { old, new in
                    if let s = new as? String, s.isEmpty { return old }
                    return new
                }
            }
            let telemetry = property(service, "PowerTelemetryData") as? [String: Any] ?? [:]
            result = PowerReading.parse(external: external, adapter: adapter, telemetry: telemetry,
                                        batteryVoltage: property(service, "Voltage"),
                                        batteryCurrent: property(service, "InstantAmperage") ?? property(service, "Amperage"))
        }
        if includeInventory {
            result.ports = ports()
            result.devices = usbDevices()
        }
        return result
    }

    static func selfTest() {
        let result = PowerReading.parse(external: true,
            adapter: ["Watts": 68, "Name": " 70W USB-C Power Adapter "],
            telemetry: ["SystemPowerIn": 12270, "SystemVoltageIn": 20447, "SystemCurrentIn": 600, "SystemLoad": 6403],
            batteryVoltage: 13098, batteryCurrent: 447)
        precondition(result.adapterWatts == 68 && result.adapterName == "70W USB-C Power Adapter")
        precondition(abs((result.inputWatts ?? 0) - 12.27) < 0.001)
        precondition(abs((result.loadWatts ?? 0) - 6.403) < 0.001)
        precondition(abs((result.batteryWatts ?? 0) - 5.854806) < 0.001)
        let unplugged = PowerReading.parse(external: false, adapter: ["Watts":68],
            telemetry: ["SystemPowerIn":12270, "SystemVoltageIn":20447, "SystemCurrentIn":600, "SystemLoad": 6403],
            batteryVoltage: 12000, batteryCurrent: -500)
        precondition(unplugged.adapterWatts == nil && unplugged.inputWatts == nil && unplugged.batteryWatts == -6)
        let absent = PowerReading.parse(external: true, adapter: ["Watts":65], telemetry: [:], batteryVoltage: nil, batteryCurrent: nil)
        precondition(absent.inputWatts == nil && absent.adapterWatts == 65)
        let inconsistent = PowerReading.parse(external: true, adapter: [:], telemetry: ["SystemPowerIn": 65000, "SystemVoltageIn": 5000, "SystemCurrentIn": 500], batteryVoltage: nil, batteryCurrent: nil)
        precondition(inconsistent.inputWatts == nil)
        precondition(PortReading(id:"p",label:"USB-C 1",active:false,incomingWatts:nil,incomingVoltage:nil,incomingAmps:nil).status == "Disconnected")
        precondition(PortReading(id:"p",label:"USB-C 1",active:true,incomingWatts:nil,incomingVoltage:nil,incomingAmps:nil).status.contains("not verified"))
        precondition(bounded(-3) == nil && bounded(3000000,scale:1000,max:300) == nil)
        print("WattDock: 10 parser and port-state checks passed.")
    }
}
