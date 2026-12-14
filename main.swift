// SysBar — a floating system monitor. Horizontal at the top/bottom of a screen, vertical at the sides; click to expand.
import AppKit
import IOKit
import SwiftUI

// MARK: - Private IOHID API for Apple Silicon temperature sensors (no public API exists)

@_silgen_name("IOHIDEventSystemClientCreate") func hidCreate(_ a: CFAllocator?) -> CFTypeRef
@_silgen_name("IOHIDEventSystemClientSetMatching") func hidMatch(_ c: CFTypeRef, _ m: CFDictionary) -> Int32
@_silgen_name("IOHIDEventSystemClientCopyServices") func hidServices(_ c: CFTypeRef) -> CFArray?
@_silgen_name("IOHIDServiceClientCopyProperty") func hidProp(_ s: CFTypeRef, _ k: CFString) -> CFTypeRef?
@_silgen_name("IOHIDServiceClientCopyEvent") func hidEvent(_ s: CFTypeRef, _ t: Int64, _ a: Int32, _ b: Int64) -> CFTypeRef?
@_silgen_name("IOHIDEventGetFloatValue") func hidFloat(_ e: CFTypeRef, _ f: Int32) -> Double

// MARK: - Sampling

struct Snapshot {
    var cpu = 0.0, cores: [Double] = [], gpu = 0.0
    var cpuTemp = 0.0, cpuTempMax = 0.0, ssdTemp = 0.0, batTemp = 0.0, thermal = "Normal"
    var ramUsed = 0.0, ramTotal = Double(ProcessInfo.processInfo.physicalMemory), swapUsed = 0.0
    var down = 0.0, up = 0.0, totalDown = 0.0, totalUp = 0.0
    var diskFree = 0.0, diskTotal = 0.0
}

final class Stats: ObservableObject {
    @Published var s = Snapshot()
    @Published var hist: [String: [Double]] = [:]
    private var prevTicks: [[UInt32]] = []
    private var prevNet: (rx: UInt64, tx: UInt64, t: Date)?
    private var sensors: [(name: String, svc: CFTypeRef)] = []
    private var hidClient: CFTypeRef?
    private var gpuService: io_object_t = 0

    init() {
        let c = hidCreate(kCFAllocatorDefault)
        hidClient = c
        _ = hidMatch(c, ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary)
        for svc in (hidServices(c) as? [AnyObject]) ?? [] {
            if let n = hidProp(svc, "Product" as CFString) as? String { sensors.append((n, svc)) }
        }
        gpuService = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOAccelerator"))
    }

    func sample() {
        var n = s
        sampleCPU(&n); sampleGPU(&n); sampleTemps(&n); sampleRAM(&n); sampleNet(&n); sampleDisk(&n)
        s = n
        for (k, v) in [("cpu", n.cpu), ("gpu", n.gpu), ("temp", n.cpuTemp), ("ram", n.ramUsed / n.ramTotal),
                       ("down", n.down), ("up", n.up)] {
            hist[k, default: []].append(v)
            if hist[k]!.count > 60 { hist[k]!.removeFirst() }
        }
    }

    private func sampleCPU(_ n: inout Snapshot) {
        var count: natural_t = 0, len: mach_msg_type_number_t = 0
        var info: processor_info_array_t?
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &count, &info, &len) == KERN_SUCCESS,
              let info else { return }
        let stride = Int(CPU_STATE_MAX)
        let ticks = (0..<Int(count)).map { c in (0..<stride).map { UInt32(bitPattern: info[c * stride + $0]) } }
        vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(len) * vm_size_t(MemoryLayout<integer_t>.stride))
        if prevTicks.count == ticks.count {
            var busyAll = 0.0, totalAll = 0.0
            n.cores = zip(ticks, prevTicks).map { now, old in
                let d = (0..<stride).map { Double(now[$0] &- old[$0]) }  // &- survives counter wrap
                let total = d.reduce(0, +), idle = d[Int(CPU_STATE_IDLE)]
                busyAll += total - idle; totalAll += total
                return total > 0 ? (total - idle) / total : 0
            }
            n.cpu = totalAll > 0 ? busyAll / totalAll : 0
        }
        prevTicks = ticks
    }

    private func sampleGPU(_ n: inout Snapshot) {
        guard gpuService != 0,
              let p = IORegistryEntryCreateCFProperty(gpuService, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any],
              let u = p["Device Utilization %"] as? Double else { return }
        n.gpu = u / 100
    }

    private func sampleTemps(_ n: inout Snapshot) {
        var dies: [Double] = [], ssd: [Double] = [], bat: [Double] = []
        for (name, svc) in sensors {
            guard let e = hidEvent(svc, 15, 0, 0) else { continue }  // 15 = kIOHIDEventTypeTemperature
            let t = hidFloat(e, 15 << 16)
            guard t > 0 && t < 150 else { continue }  // idle "tdev" sensors report garbage like -9201
            if name.contains("tdie") { dies.append(t) } else if name.contains("NAND") { ssd.append(t) }
            else if name.contains("battery") { bat.append(t) }
        }
        if !dies.isEmpty { n.cpuTemp = dies.reduce(0, +) / Double(dies.count); n.cpuTempMax = dies.max()! }
        if let m = ssd.max() { n.ssdTemp = m }
        if !bat.isEmpty { n.batTemp = bat.reduce(0, +) / Double(bat.count) }
        n.thermal = ["Normal", "Fair", "Serious", "Critical"][min(ProcessInfo.processInfo.thermalState.rawValue, 3)]
    }

    private func sampleRAM(_ n: inout Snapshot) {
        var vm = vm_statistics64()
        var c = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(c)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &c) }
        }
        if r == KERN_SUCCESS {
            // Same formula as Activity Monitor's "Memory Used": app (internal - purgeable) + wired + compressed
            let pages = Double(vm.internal_page_count) - Double(vm.purgeable_count) + Double(vm.wire_count) + Double(vm.compressor_page_count)
            n.ramUsed = pages * Double(vm_kernel_page_size)
        }
        var xsw = xsw_usage(), size = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &xsw, &size, nil, 0) == 0 { n.swapUsed = Double(xsw.xsu_used) }
    }

    private func sampleNet(_ n: inout Snapshot) {
        var rx: UInt64 = 0, tx: UInt64 = 0
        var ifa: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifa) == 0 else { return }
        defer { freeifaddrs(ifa) }
        var p = ifa
        while let a = p {
            let i = a.pointee
            // shortcut: counts only en* (Wi-Fi/Ethernet) so VPN tunnels aren't double-counted; add others if you use e.g. USB modems
            if i.ifa_addr?.pointee.sa_family == UInt8(AF_LINK), String(cString: i.ifa_name).hasPrefix("en"),
               let d = i.ifa_data?.assumingMemoryBound(to: if_data.self) {
                rx += UInt64(d.pointee.ifi_ibytes); tx += UInt64(d.pointee.ifi_obytes)
            }
            p = i.ifa_next
        }
        let now = Date()
        if let prev = prevNet {
            let dt = max(now.timeIntervalSince(prev.t), 0.1)
            // 32-bit counters wrap at 4 GB; skip that one tick instead of showing a huge spike
            let dr = rx >= prev.rx ? Double(rx - prev.rx) : 0, dw = tx >= prev.tx ? Double(tx - prev.tx) : 0
            n.down = dr / dt; n.up = dw / dt; n.totalDown += dr; n.totalUp += dw
        }
        prevNet = (rx, tx, now)
    }

    private func sampleDisk(_ n: inout Snapshot) {
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        guard let v = try? URL(fileURLWithPath: "/").resourceValues(forKeys: keys) else { return }
        n.diskTotal = Double(v.volumeTotalCapacity ?? 0)
        n.diskFree = Double(v.volumeAvailableCapacityForImportantUsage ?? 0)
    }
}

// MARK: - Formatting

func bytes(_ b: Double, base: Double = 1000) -> String {
    let units = ["B", "K", "M", "G", "T"]
    var v = b, i = 0
    while v >= base && i < units.count - 1 { v /= base; i += 1 }
    return String(format: v < 10 && i > 0 ? "%.1f%@" : "%.0f%@", v, units[i])
}
func pct(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }
func deg(_ v: Double) -> String { v > 0 ? "\(Int(v.rounded()))°" : "–" }
func levelColor(_ v: Double) -> Color { v < 0.6 ? .green : v < 0.85 ? .yellow : .red }

// MARK: - UI

final class UIState: ObservableObject {
    @Published var vertical = false
    @Published var expanded = false
}

struct Metric: Identifiable {
    let id: String, icon: String, value: String, level: Double
}

func metrics(_ s: Snapshot) -> [Metric] {
    [Metric(id: "CPU", icon: "cpu", value: pct(s.cpu), level: s.cpu),
     Metric(id: "GPU", icon: "square.stack.3d.up.fill", value: pct(s.gpu), level: s.gpu),
     Metric(id: "Heat", icon: "thermometer.medium", value: deg(s.cpuTemp), level: s.cpuTemp / 100),
     Metric(id: "RAM", icon: "memorychip", value: bytes(s.ramUsed, base: 1024), level: s.ramUsed / s.ramTotal),
     Metric(id: "Down", icon: "arrow.down", value: bytes(s.down), level: 0),
     Metric(id: "Up", icon: "arrow.up", value: bytes(s.up), level: 0),
     Metric(id: "Disk", icon: "internaldrive", value: bytes(s.diskFree), level: 1 - s.diskFree / max(s.diskTotal, 1))]
}

struct Root: View {
    @ObservedObject var stats: Stats
    @ObservedObject var ui: UIState

    var body: some View {
        Group {
            if ui.expanded { Expanded(s: stats.s, hist: stats.hist) }
            else if ui.vertical { VStack(spacing: 8) { ForEach(metrics(stats.s)) { cell($0, vertical: true) } }.padding(.vertical, 10).padding(.horizontal, 6) }
            else { HStack(spacing: 14) { ForEach(metrics(stats.s)) { cell($0, vertical: false) } }.padding(.horizontal, 12).padding(.vertical, 6) }
        }
        .background(RoundedRectangle(cornerRadius: 10).fill(.ultraThinMaterial))
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.35)))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .environment(\.colorScheme, .dark)
        .fixedSize()
    }

    func cell(_ m: Metric, vertical: Bool) -> some View {
        let color = m.level > 0 ? levelColor(m.level) : Color.white
        let icon = Image(systemName: m.icon).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
        let text = Text(m.value).font(.system(size: 11, weight: .semibold, design: .monospaced)).foregroundStyle(color)
        return Group {
            if vertical { VStack(spacing: 2) { icon; text }.frame(width: 50) }
            else { HStack(spacing: 4) { icon; text.frame(width: 46, alignment: .leading) } }
        }
        .help(m.id)
    }
}

struct Spark: View {
    let values: [Double], color: Color, floor: Double
    var body: some View {
        GeometryReader { g in
            let top = max(values.max() ?? 0, floor)
            Path { p in
                for (i, v) in values.enumerated() {
                    let pt = CGPoint(x: g.size.width * CGFloat(i + 60 - values.count) / 59, y: g.size.height * (1 - CGFloat(v / top)))
                    i == 0 ? p.move(to: pt) : p.addLine(to: pt)
                }
            }
            .stroke(color, lineWidth: 1.5)
        }
        .frame(height: 30)
    }
}

struct Bar: View {
    let value: Double
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.12))
                Capsule().fill(levelColor(value)).frame(width: g.size.width * CGFloat(min(max(value, 0), 1)))
            }
        }
        .frame(height: 6)
    }
}

struct Expanded: View {
    let s: Snapshot, hist: [String: [Double]]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("System").font(.system(size: 13, weight: .bold))
                Spacer()
                Text("click to collapse · right-click for menu").font(.system(size: 10)).foregroundStyle(.secondary)
            }
            HStack(alignment: .top, spacing: 10) {
                VStack(spacing: 10) {
                    card("CPU", pct(s.cpu), "cpu") {
                        Spark(values: hist["cpu"] ?? [], color: levelColor(s.cpu), floor: 1)
                        HStack(alignment: .bottom, spacing: 2) {
                            ForEach(Array(s.cores.enumerated()), id: \.offset) { _, c in
                                RoundedRectangle(cornerRadius: 1).fill(levelColor(c))
                                    .frame(width: 8, height: max(2, 24 * CGFloat(c)))
                            }
                        }
                        .frame(height: 24, alignment: .bottom)
                        Text("\(s.cores.count) cores").font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                    card("Heat", deg(s.cpuTemp), "thermometer.medium") {
                        Spark(values: hist["temp"] ?? [], color: levelColor(s.cpuTemp / 100), floor: 100)
                        row("CPU hottest core", deg(s.cpuTempMax))
                        row("SSD", deg(s.ssdTemp))
                        row("Battery", deg(s.batTemp))
                        row("macOS thermal state", s.thermal)
                    }
                    card("Storage", bytes(s.diskFree) + " free", "internaldrive") {
                        Bar(value: 1 - s.diskFree / max(s.diskTotal, 1))
                        row("Used", bytes(s.diskTotal - s.diskFree))
                        row("Total", bytes(s.diskTotal))
                    }
                }
                VStack(spacing: 10) {
                    card("GPU", pct(s.gpu), "square.stack.3d.up.fill") {
                        Spark(values: hist["gpu"] ?? [], color: levelColor(s.gpu), floor: 1)
                    }
                    card("Memory", bytes(s.ramUsed, base: 1024), "memorychip") {
                        Bar(value: s.ramUsed / s.ramTotal)
                        row("Total", bytes(s.ramTotal, base: 1024))
                        row("Free", bytes(s.ramTotal - s.ramUsed, base: 1024))
                        row("Swap used", bytes(s.swapUsed, base: 1024))
                    }
                    card("Network", "↓\(bytes(s.down))/s", "network") {
                        let top = max((hist["down"] ?? []).max() ?? 0, (hist["up"] ?? []).max() ?? 0, 50_000)
                        ZStack {
                            Spark(values: hist["down"] ?? [], color: .cyan, floor: top)
                            Spark(values: hist["up"] ?? [], color: .orange, floor: top)
                        }
                        row("Download", bytes(s.down) + "/s")
                        row("Upload", bytes(s.up) + "/s")
                        row("Since launch ↓ / ↑", bytes(s.totalDown) + " / " + bytes(s.totalUp))
                    }
                }
            }
        }
        .padding(12)
        .frame(width: 470)
    }

    func card<C: View>(_ title: String, _ value: String, _ icon: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(title, systemImage: icon).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                Text(value).font(.system(size: 14, weight: .bold, design: .monospaced))
            }
            content()
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.06)))
    }

    func row(_ k: String, _ v: String) -> some View {
        HStack { Text(k).foregroundStyle(.secondary); Spacer(); Text(v).monospacedDigit() }.font(.system(size: 11))
    }
}

// MARK: - Window: drag anywhere to move, click to expand, right-click for menu

final class Host: NSHostingView<Root> {
    var onClick: () -> Void = {}
    var onDrop: () -> Void = {}
    private var start: (mouse: NSPoint, origin: NSPoint)?
    private var moved = false

    override func hitTest(_ p: NSPoint) -> NSView? { frame.contains(p) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with e: NSEvent) { start = (NSEvent.mouseLocation, window!.frame.origin); moved = false }
    override func mouseDragged(with e: NSEvent) {
        guard let start else { return }
        let m = NSEvent.mouseLocation, dx = m.x - start.mouse.x, dy = m.y - start.mouse.y
        if abs(dx) + abs(dy) > 3 { moved = true }
        if moved { window!.setFrameOrigin(NSPoint(x: start.origin.x + dx, y: start.origin.y + dy)) }
    }
    override func mouseUp(with e: NSEvent) { if moved { onDrop() } else { onClick() }; start = nil }
}

enum Side: String { case top, bottom, left, right }

final class AppDelegate: NSObject, NSApplicationDelegate {
    let stats = Stats(), ui = UIState()
    var panel: NSPanel!
    var host: Host!
    var side = Side(rawValue: UserDefaults.standard.string(forKey: "side") ?? "") ?? .top
    var timer: Timer?
    var collapsedFrame: NSRect?

    func applicationDidFinishLaunching(_ n: Notification) {
        stats.sample()
        host = Host(rootView: Root(stats: stats, ui: ui))
        host.onClick = { [unowned self] in
            if ui.expanded, let f = collapsedFrame {  // collapse back to exactly where the bar was
                ui.expanded = false; panel.setFrame(f, display: true)
            } else { collapsedFrame = panel.frame; ui.expanded = true; resize() }
        }
        host.onDrop = { [unowned self] in dropped() }
        let menu = NSMenu()
        menu.addItem(withTitle: "Quit SysBar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        host.menu = menu

        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = host
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false

        ui.vertical = side == .left || side == .right
        let d = UserDefaults.standard
        if d.object(forKey: "x") != nil { panel.setFrameOrigin(NSPoint(x: d.double(forKey: "x"), y: d.double(forKey: "y"))) }
        else if let sc = NSScreen.main { panel.setFrameOrigin(NSPoint(x: sc.visibleFrame.midX, y: sc.visibleFrame.maxY)) }
        resize(firstLaunch: d.object(forKey: "x") == nil)
        panel.orderFrontRegardless()

        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [unowned self] _ in stats.sample() }
    }

    /// Decide orientation from where the cursor was dropped: near a side edge → vertical, else horizontal.
    func dropped() {
        guard let sc = screen(at: NSEvent.mouseLocation) else { return }
        let m = NSEvent.mouseLocation, f = sc.frame, edge: CGFloat = 90
        side = m.x - f.minX < edge ? .left : f.maxX - m.x < edge ? .right : m.y < f.midY ? .bottom : .top
        let wasVertical = ui.vertical
        ui.vertical = side == .left || side == .right
        DispatchQueue.main.async { [self] in
            host.layoutSubtreeIfNeeded()
            let size = host.fittingSize
            var r = panel.frame
            if wasVertical != ui.vertical { r = NSRect(x: m.x - size.width / 2, y: m.y - size.height / 2, width: size.width, height: size.height) }
            let v = sc.visibleFrame
            switch side {  // snap flush to the edge it was dragged to
            case .left: r.origin.x = v.minX + 4
            case .right: r.origin.x = v.maxX - r.width - 4
            case .top where f.maxY - r.maxY < edge: r.origin.y = topEdge(sc) - r.height
            case .bottom where r.minY - v.minY < edge: r.origin.y = v.minY + 4
            default: break
            }
            panel.setFrame(clamp(r, to: sc.frame), display: true)
            save()
        }
    }

    /// Resize to fit content, growing away from the edge it is docked to.
    func resize(firstLaunch: Bool = false) {
        DispatchQueue.main.async { [self] in
            host.layoutSubtreeIfNeeded()
            let size = host.fittingSize, old = panel.frame
            var r = NSRect(origin: old.origin, size: size)
            switch side {
            case .left: r.origin.y = old.maxY - size.height
            case .right: r.origin.x = old.maxX - size.width; r.origin.y = old.maxY - size.height
            case .top: r.origin.x = old.midX - size.width / 2; r.origin.y = old.maxY - size.height
            case .bottom: r.origin.x = old.midX - size.width / 2
            }
            if firstLaunch, let sc = NSScreen.main { r.origin = NSPoint(x: sc.visibleFrame.midX - size.width / 2, y: sc.visibleFrame.maxY - size.height - 4) }
            panel.setFrame(clamp(r, to: (panel.screen ?? NSScreen.main)?.frame ?? r), display: true)
            if !ui.expanded { save() }
        }
    }

    func clamp(_ r: NSRect, to f: NSRect) -> NSRect {
        var r = r
        r.origin.x = min(max(r.minX, f.minX), f.maxX - r.width)
        r.origin.y = min(max(r.minY, f.minY), f.maxY - r.height)
        return r
    }

    /// Very top of the screen (over the menu bar) on displays without a notch; just under the menu bar on notched ones,
    /// because the notch would hide the middle of the bar.
    func topEdge(_ sc: NSScreen) -> CGFloat { sc.safeAreaInsets.top > 0 ? sc.visibleFrame.maxY - 4 : sc.frame.maxY }

    func screen(at p: NSPoint) -> NSScreen? { NSScreen.screens.first { $0.frame.contains(p) } ?? panel.screen }

    func save() {
        let d = UserDefaults.standard
        d.set(Double(panel.frame.minX), forKey: "x"); d.set(Double(panel.frame.minY), forKey: "y"); d.set(side.rawValue, forKey: "side")
    }
}

// MARK: - Entry

@main
enum Main {
    static func main() {
        if CommandLine.arguments.contains("--selftest") { selfTest(); return }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    /// Samples twice and checks every reading is in a sane range.
    static func selfTest() {
        let st = Stats()
        st.sample(); Thread.sleep(forTimeInterval: 1); st.sample()
        let s = st.s
        print(s)
        precondition((0...1).contains(s.cpu) && s.cores.count > 0, "cpu")
        precondition((0...1).contains(s.gpu), "gpu")
        precondition(s.cpuTemp > 10 && s.cpuTemp < 120, "temp")
        precondition(s.ramUsed > 0 && s.ramUsed < s.ramTotal, "ram")
        precondition(s.down >= 0 && s.up >= 0, "net")
        precondition(s.diskFree > 0 && s.diskFree < s.diskTotal, "disk")
        precondition(bytes(1_500_000) == "1.5M" && bytes(512) == "512B" && pct(0.234) == "23%", "format")
        print("selftest OK")
    }
}
