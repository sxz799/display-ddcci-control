import SwiftUI
import Foundation
import IOKit
import IOKit.graphics
import Darwin

private typealias ServiceCreate = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<AnyObject>?
private typealias ServiceCopyEDID = @convention(c) (AnyObject, UnsafeMutablePointer<Unmanaged<CFData>?>) -> IOReturn
private typealias I2CWrite = @convention(c) (AnyObject, UInt32, UInt32, UnsafeRawPointer, UInt32) -> IOReturn
private typealias I2CRead = @convention(c) (AnyObject, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn

private enum DDCError: LocalizedError {
    case unavailable(String)
    case writeFailed(Int32)
    case readFailed(String)

    var errorDescription: String? {
        switch self {
        case .unavailable(let message): return message
        case .writeFailed(let code): return "DDC/CI 写入失败（IOReturn 0x\(String(code, radix: 16))）"
        case .readFailed(let message): return message
        }
    }
}

private final class DDCTransport {
    private let service: AnyObject
    let displayName: String
    private let writeFunction: I2CWrite
    private let readFunction: I2CRead

    init(service: AnyObject, displayName: String, writeFunction: @escaping I2CWrite, readFunction: @escaping I2CRead) {
        self.service = service
        self.displayName = displayName
        self.writeFunction = writeFunction
        self.readFunction = readFunction
    }

    func setVCP(_ code: UInt8, value: UInt16) throws {
        let high = UInt8(value >> 8)
        let low = UInt8(value & 0xff)
        try write(Self.packet(command: [0x03, code, high, low]))
    }

    func getVCP(_ code: UInt8) throws -> (current: UInt16, maximum: UInt16) {
        let request = Self.packet(command: [0x01, code])
        var lastError = "显示器未回复"
        for _ in 0..<5 {
            usleep(10_000)
            let writeResult = request.withUnsafeBytes { raw in
                writeFunction(service, 0x37, 0x51, raw.baseAddress!, UInt32(request.count))
            }
            guard writeResult == kIOReturnSuccess else {
                lastError = "读取请求失败（IOReturn 0x\(String(writeResult, radix: 16))）"
                usleep(20_000)
                continue
            }

            usleep(50_000)
            // IOAVServiceReadI2C at offset 0 returns 6E ... CHK (11 bytes).
            var reply = [UInt8](repeating: 0, count: 11)
            let replyLength = UInt32(reply.count)
            let readResult = reply.withUnsafeMutableBytes { raw in
                readFunction(service, 0x37, 0, raw.baseAddress!, replyLength)
            }
            guard readResult == kIOReturnSuccess else {
                lastError = "读取显示器回复失败（IOReturn 0x\(String(readResult, radix: 16))）"
                usleep(20_000)
                continue
            }
            let checksum = reply.reduce(UInt8(0x50), ^)
            guard reply[0] == 0x6e, reply[1] & 0x7f == 0x08,
                  reply[2] == 0x02, reply[3] == 0x00, reply[4] == code,
                  checksum == 0 else {
                lastError = "VCP 0x\(String(code, radix: 16)) 回复无效或校验失败"
                usleep(20_000)
                continue
            }
            return (UInt16(reply[8]) << 8 | UInt16(reply[9]), UInt16(reply[6]) << 8 | UInt16(reply[7]))
        }
        throw DDCError.readFailed(lastError)
    }

    private func write(_ packet: [UInt8]) throws {
        var lastResult: IOReturn = kIOReturnError
        for _ in 0..<5 {
            usleep(10_000)
            for _ in 0..<2 {
                lastResult = packet.withUnsafeBytes { raw in
                    writeFunction(service, 0x37, 0x51, raw.baseAddress!, UInt32(packet.count))
                }
            }
            if lastResult == kIOReturnSuccess { return }
            usleep(20_000)
        }
        throw DDCError.writeFailed(lastResult)
    }

    private static func packet(command: [UInt8]) -> [UInt8] {
        // The command includes DDC/CI opcode plus VCP data. Length covers those bytes.
        let body = [UInt8(0x80 | command.count)] + command
        let checksum = body.reduce(UInt8(0x6e ^ 0x51), ^)
        return body + [checksum]
    }
}

@MainActor
private final class DisplayModel: ObservableObject {
    @Published var brightness = 50.0
    @Published var volume = 50.0
    @Published var isMuted = false
    @Published var muteSupported = false
    @Published var red = 50.0
    @Published var green = 50.0
    @Published var blue = 50.0
    @Published var isConnected = false
    @Published var status = "正在查找显示器…"
    @Published var isWorking = false
    @Published var brightnessRange = UInt16(100)
    @Published var volumeRange = UInt16(100)
    @Published var redRange = UInt16(100)
    @Published var greenRange = UInt16(100)
    @Published var blueRange = UInt16(100)
    @Published var displayNames: [String] = []
    @Published var selectedDisplay = 0

    private var displays: [DDCTransport] = []
    private var lastVolumeValue: UInt16?

    func connect() {
        do {
            displays = try Self.discover()
            displayNames = displays.map(\.displayName)
            selectedDisplay = min(selectedDisplay, displays.count - 1)
            isConnected = true
            status = "已验证 \(displays.count) 台显示器支持 DDC/CI 亮度控制。"
            readCurrentValues()
        } catch {
            displays = []
            displayNames = []
            isConnected = false
            status = error.localizedDescription
        }
    }

    func setBrightness(_ value: Double) { send(code: 0x10, value: value, label: "亮度") }
    func setVolume(_ value: Double) { send(code: 0x62, value: value, label: "音量") }
    func setRed(_ value: Double) { setColor(code: 0x16, value: value, label: "红色") }
    func setGreen(_ value: Double) { setColor(code: 0x18, value: value, label: "绿色") }
    func setBlue(_ value: Double) { setColor(code: 0x1a, value: value, label: "蓝色") }

    func setRGBTo50() {
        red = 50
        green = 50
        blue = 50
        applyRGB(red: 50, green: 50, blue: 50)
    }

    func readCurrentValues() {
        guard let display = selectedTransport else { status = "没有可用的外接显示器。"; return }
        isWorking = true
        var results: [String] = []
        var volumeReadable = false
        do {
            let result = try display.getVCP(0x10)
            brightnessRange = max(1, result.maximum)
            brightness = min(100, Double(result.current) * 100 / Double(brightnessRange))
            results.append("亮度 \(result.current)/\(result.maximum)")
        } catch { results.append("亮度读取失败：\(error.localizedDescription)") }
        do {
            let result = try display.getVCP(0x62)
            volumeRange = max(1, result.maximum)
            volumeReadable = true
            volume = min(100, Double(result.current) * 100 / Double(volumeRange))
            isMuted = result.current == 0
            if result.current > 0 { lastVolumeValue = result.current }
            results.append("音量 \(result.current)/\(result.maximum)")
        } catch { results.append("音量读取失败：\(error.localizedDescription)") }
        muteSupported = volumeReadable
        results.append(isMuted ? "音量为 0（静音）" : "未静音")
        do {
            let result = try display.getVCP(0x16)
            redRange = max(1, result.maximum)
            red = min(100, Double(result.current) * 100 / Double(redRange))
            results.append("红色 \(result.current)/\(result.maximum)")
        } catch { results.append("红色读取失败：\(error.localizedDescription)") }
        do {
            let result = try display.getVCP(0x18)
            greenRange = max(1, result.maximum)
            green = min(100, Double(result.current) * 100 / Double(greenRange))
            results.append("绿色 \(result.current)/\(result.maximum)")
        } catch { results.append("绿色读取失败：\(error.localizedDescription)") }
        do {
            let result = try display.getVCP(0x1a)
            blueRange = max(1, result.maximum)
            blue = min(100, Double(result.current) * 100 / Double(blueRange))
            results.append("蓝色 \(result.current)/\(result.maximum)")
        } catch { results.append("蓝色读取失败：\(error.localizedDescription)") }
        status = results.joined(separator: "；")
        isWorking = false
    }

    func toggleMute() {
        guard muteSupported, let display = selectedTransport else {
            status = "无法读取显示器音量，不能执行静音。"
            return
        }
        isWorking = true
        let requested: UInt16
        if isMuted {
            requested = lastVolumeValue ?? max(1, volumeRange / 2)
        } else {
            requested = 0
        }
        do {
            try display.setVCP(0x62, value: requested)
            usleep(80_000)
            let actual = try display.getVCP(0x62)
            volumeRange = max(1, actual.maximum)
            if actual.current == 0 {
                isMuted = true
                volume = 0
                status = "已静音（音量 VCP 0）"
            } else {
                isMuted = false
                volume = min(100, Double(actual.current) * 100 / Double(volumeRange))
                lastVolumeValue = actual.current
                status = "已恢复音量：\(actual.current)/\(actual.maximum)"
            }
        } catch {
            status = "静音控制失败：\(error.localizedDescription)"
        }
        isWorking = false
    }

    private func setColor(code: UInt8, value: Double, label: String) {
        guard let display = selectedTransport else { status = "没有可用的外接显示器。"; return }
        let range: UInt16
        switch code {
        case 0x16: range = redRange
        case 0x18: range = greenRange
        default: range = blueRange
        }
        let requested = UInt16((min(100, max(0, value)) * Double(range) / 100).rounded())
        isWorking = true
        do {
            try selectCustomColorMode(on: display)
            try display.setVCP(code, value: requested)
            usleep(80_000)
            let actual = try display.getVCP(code)
            let percent = actual.maximum == 0 ? 0 : min(100, Double(actual.current) * 100 / Double(actual.maximum))
            switch code {
            case 0x16: red = percent; redRange = max(1, actual.maximum)
            case 0x18: green = percent; greenRange = max(1, actual.maximum)
            default: blue = percent; blueRange = max(1, actual.maximum)
            }
            status = "已切到自定义色彩模式；\(label)增益回读：\(actual.current)/\(actual.maximum)"
        } catch {
            status = "\(label)增益控制失败：\(error.localizedDescription)"
        }
        isWorking = false
    }

    private func applyRGB(red: Double, green: Double, blue: Double) {
        guard let display = selectedTransport else { status = "没有可用的外接显示器。"; return }
        isWorking = true
        let channels: [(code: UInt8, value: Double, range: UInt16, label: String)] = [
            (0x16, red, redRange, "红"),
            (0x18, green, greenRange, "绿"),
            (0x1a, blue, blueRange, "蓝")
        ]
        var results: [String] = []
        do {
            try selectCustomColorMode(on: display)
        } catch {
            isWorking = false
            status = "无法切换到自定义色彩模式，未写入 RGB：\(error.localizedDescription)"
            return
        }
        for channel in channels {
            let requested = UInt16((min(100, max(0, channel.value)) * Double(channel.range) / 100).rounded())
            do {
                try display.setVCP(channel.code, value: requested)
                usleep(80_000)
                let actual = try display.getVCP(channel.code)
                let percent = actual.maximum == 0 ? 0 : min(100, Double(actual.current) * 100 / Double(actual.maximum))
                switch channel.code {
                case 0x16: self.red = percent; redRange = max(1, actual.maximum)
                case 0x18: self.green = percent; greenRange = max(1, actual.maximum)
                default: self.blue = percent; blueRange = max(1, actual.maximum)
                }
                results.append("\(channel.label) \(actual.current)/\(actual.maximum)")
            } catch {
                results.append("\(channel.label)失败：\(error.localizedDescription)")
            }
        }
        status = "自定义色彩模式已启用；RGB 回读：" + results.joined(separator: "；")
        isWorking = false
    }

    private func selectCustomColorMode(on display: DDCTransport) throws {
        // MCCS VCP 0x14 value 0x0B selects User 1 / custom color mode.
        try display.setVCP(0x14, value: 0x000b)
        usleep(80_000)
        let selected = try display.getVCP(0x14)
        guard selected.current == 0x000b else {
            throw DDCError.readFailed("显示器没有切到用户/自定义色彩模式（VCP 0x14 当前值 0x\(String(selected.current, radix: 16))）")
        }
    }

    private var selectedTransport: DDCTransport? {
        guard displays.indices.contains(selectedDisplay) else { return nil }
        return displays[selectedDisplay]
    }

    private func send(code: UInt8, value: Double, label: String) {
        guard isConnected else { status = "未连接显示器，请检查 DDC/CI 设置。"; return }
        guard let display = selectedTransport else { status = "没有可用的外接显示器。"; return }
        let range = code == 0x10 ? brightnessRange : volumeRange
        let integerValue = UInt16((min(100, max(0, value)) * Double(range) / 100).rounded())
        perform {
            try display.setVCP(code, value: integerValue)
            usleep(80_000)
            do {
                let actual = try display.getVCP(code)
                let percent = actual.maximum == 0 ? 0 : Int((Double(actual.current) * 100 / Double(actual.maximum)).rounded())
                if code == 0x10 { brightness = Double(percent); brightnessRange = max(1, actual.maximum) }
                if code == 0x62 {
                    volumeRange = max(1, actual.maximum)
                    volume = Double(percent)
                    if actual.current > 0 { lastVolumeValue = actual.current }
                    isMuted = actual.current == 0
                }
                return "\(label)已回读：\(actual.current)/\(actual.maximum)（\(percent)%）"
            } catch {
                return "写入命令已发送，但设备回读失败：\(error.localizedDescription)"
            }
        }
    }

    private func perform(action: () throws -> String) {
        guard isConnected else { status = "未连接显示器，请检查 DDC/CI 设置。"; return }
        isWorking = true
        do {
            status = try action()
        } catch {
            status = error.localizedDescription
        }
        isWorking = false
    }

    private static func discover() throws -> [DDCTransport] {
        guard let framework = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY) else {
            throw DDCError.unavailable("无法加载 IOKit。请使用 Apple Silicon Mac。")
        }
        defer { dlclose(framework) }
        guard let createSymbol = dlsym(framework, "IOAVServiceCreateWithService"),
              let writeSymbol = dlsym(framework, "IOAVServiceWriteI2C"),
              let readSymbol = dlsym(framework, "IOAVServiceReadI2C") else {
            throw DDCError.unavailable("当前 macOS 没有提供 IOAVService DDC 接口。")
        }
        let create = unsafeBitCast(createSymbol, to: ServiceCreate.self)
        let write = unsafeBitCast(writeSymbol, to: I2CWrite.self)
        let read = unsafeBitCast(readSymbol, to: I2CRead.self)
        let copyEDID = dlsym(framework, "IOAVServiceCopyEDID").map { unsafeBitCast($0, to: ServiceCopyEDID.self) }
        let matching = IOServiceMatching("DCPAVServiceProxy")
        var iterator: io_iterator_t = 0
        let result = IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator)
        guard result == KERN_SUCCESS else { throw DDCError.unavailable("无法枚举显示器服务（\(result)）。") }
        defer { IOObjectRelease(iterator) }

        var transports: [DDCTransport] = []
        while true {
            let entry = IOIteratorNext(iterator)
            if entry == 0 { break }
            let location = IORegistryEntryCreateCFProperty(entry, "Location" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
            if location == "External", let unmanaged = create(kCFAllocatorDefault, entry) {
                let service = unmanaged.takeRetainedValue()
                let fallbackName = "外接显示器 \(transports.count + 1)"
                let name = copyEDID.flatMap { readDisplayName(service: service, copyEDID: $0) } ?? fallbackName
                transports.append(DDCTransport(service: service, displayName: name, writeFunction: write, readFunction: read))
            }
            IOObjectRelease(entry)
        }
        guard !transports.isEmpty else {
            throw DDCError.unavailable("没有找到外接显示器服务。请检查连接和 DDC/CI 设置。")
        }
        // Treat a valid VCP 0x10 response as proof of a usable DDC/CI control path.
        // Devices that time out or return an invalid response are omitted from the picker.
        let compatible = transports.filter { (try? $0.getVCP(0x10)) != nil }
        guard !compatible.isEmpty else {
            throw DDCError.unavailable("未发现能响应 DDC/CI 亮度查询的显示器；不支持或未开启 DDC/CI 的设备不会列出。")
        }
        return compatible
    }

    private static func readDisplayName(service: AnyObject, copyEDID: ServiceCopyEDID) -> String? {
        var edidResult: Unmanaged<CFData>?
        guard copyEDID(service, &edidResult) == kIOReturnSuccess,
              let edidData = edidResult?.takeRetainedValue() else { return nil }
        let edid = [UInt8](edidData as Data)
        guard edid.count >= 128 else { return nil }

        // EDID base-block monitor-name descriptor: 00 00 00 FC 00 followed by text.
        for offset in stride(from: 54, through: 108, by: 18) {
            let descriptor = Array(edid[offset..<(offset + 18)])
            guard descriptor[0] == 0, descriptor[1] == 0, descriptor[2] == 0,
                  descriptor[3] == 0xfc else { continue }
            let nameBytes = descriptor[5..<18].prefix { $0 != 0 && $0 != 0x0a && $0 != 0x0d }
            let name = String(bytes: nameBytes, encoding: .ascii)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let name, !name.isEmpty { return name }
        }
        return nil
    }
}

private final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@main
struct DisplayControlApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup("显示器控制") {
            ControlView()
                .frame(minWidth: 500, minHeight: 790)
        }
        .windowResizability(.contentSize)
    }
}

private struct ControlView: View {
    @StateObject private var model = DisplayModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 14) {
                Image(systemName: "display")
                    .font(.system(size: 30, weight: .medium))
                    .foregroundStyle(.tint)
                    .frame(width: 56, height: 56)
                    .background(.tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 14))
                VStack(alignment: .leading, spacing: 4) {
                    Text("显示器控制").font(.title2.bold())
                    Text("DDC/CI 外接显示器").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Circle().fill(model.isConnected ? .green : .orange).frame(width: 9, height: 9)
                Text(model.isConnected ? "已连接" : "未连接")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Divider()

            HStack(spacing: 8) {
                Label("控制目标", systemImage: "display.2")
                    .font(.subheadline.weight(.medium))
                Picker("控制目标", selection: $model.selectedDisplay) {
                    ForEach(model.displayNames.indices, id: \.self) { index in
                        Text(model.displayNames[index]).tag(index)
                    }
                }
                .labelsHidden()
                .frame(width: 145)
                .disabled(!model.isConnected || model.isWorking)
                .onChange(of: model.selectedDisplay) { _ in model.readCurrentValues() }
                Button { model.readCurrentValues() } label: {
                    Label("读取硬件值", systemImage: "arrow.down.to.line")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!model.isConnected || model.isWorking)
                Button { model.connect() } label: {
                    Label("重新查找", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(model.isWorking)
            }

            settingCard(title: "亮度", icon: "sun.max.fill", value: $model.brightness) {
                model.setBrightness($0)
            }
            settingCard(title: "音量", icon: "speaker.wave.2.fill", value: $model.volume) {
                model.setVolume($0)
            }
            HStack {
                Spacer()
                Button { model.toggleMute() } label: {
                    Label(model.isMuted ? "取消静音" : "静音", systemImage: model.isMuted ? "speaker.wave.2.fill" : "speaker.slash.fill")
                }
                .buttonStyle(.bordered)
                .disabled(!model.isConnected || !model.muteSupported || model.isWorking)
            }

            rgbCard

            HStack(spacing: 12) {
                Image(systemName: "info.circle.fill").foregroundStyle(.secondary)
                Text(model.status)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            .frame(minHeight: 38)

            Divider()

            Text("RGB 色温控制需要显示器支持 VCP 0x16/0x18/0x1A。R/G/B 均为 50 是增益数值，不代表固定的 Kelvin 色温。请在显示器菜单中开启 DDC/CI。")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(28)
        .onAppear { model.connect() }
    }

    private var rgbCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("色温（RGB 增益）", systemImage: "thermometer.medium")
                    .font(.headline)
                Spacer()
                Button("全部设为 50 并写入") { model.setRGBTo50() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!model.isConnected || model.isWorking)
            }
            channelRow(title: "红 R", value: $model.red, tint: .red) { model.setRed($0) }
            channelRow(title: "绿 G", value: $model.green, tint: .green) { model.setGreen($0) }
            channelRow(title: "蓝 B", value: $model.blue, tint: .blue) { model.setBlue($0) }
        }
        .padding(18)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 16))
    }

    private func channelRow(title: String, value: Binding<Double>, tint: Color, onCommit: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(tint)
                .frame(width: 42, alignment: .leading)
            Slider(value: value, in: 0...100, step: 1, onEditingChanged: { editing in
                if !editing { onCommit(value.wrappedValue) }
            })
            Text("\(Int(value.wrappedValue.rounded()))")
                .font(.system(.caption, design: .rounded).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 32, alignment: .trailing)
        }
        .disabled(!model.isConnected || model.isWorking)
    }

    private func settingCard(title: String, icon: String, value: Binding<Double>, onCommit: @escaping (Double) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(title, systemImage: icon).font(.headline)
                Spacer()
                Text("\(Int(value.wrappedValue.rounded()))%")
                    .font(.system(.body, design: .rounded).monospacedDigit().weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            Slider(value: value, in: 0...100, step: 1, onEditingChanged: { editing in
                if !editing { onCommit(value.wrappedValue) }
            })
            HStack {
                Text("0%")
                Spacer()
                Text("100%")
            }
            .font(.caption2).foregroundStyle(.tertiary)
        }
        .padding(18)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 16))
    }
}
