import Foundation

protocol GoveeClientDelegate: AnyObject {
    func goveeDiscovered(deviceID: String, address: String, sku: String?)
    func goveeDidUpdate(deviceID: String, isOn: Bool, brightness: Int, r: Int, g: Int, b: Int, kelvin: Int)
    /// One send failed. `kind` is the queue kind (`turn`, `status`, …) so a
    /// background poll can be told apart from something the user asked for.
    func goveeCommandFailed(deviceID: String, kind: String, error: Error)
    /// What the last discovery pass actually put on the wire.
    func goveeDiscoveryProbe(_ report: DiscoveryProbeReport)
}

/// Drives Govee LAN discovery and control. The bulbs respond to scan and
/// status requests on UDP 4002 (so we bind there) and accept commands on 4003.
final class GoveeClient {
    weak var delegate: GoveeClientDelegate?
    let musicMetrics = MusicDispatchMetrics()

    private let socket: UDPSocket
    private let queue = DispatchQueue(label: "LumenDesk.govee")
    private var addressByDevice: [String: String] = [:]
    private var deviceByAddress: [String: String] = [:]

    /// Minimum spacing between commands sent to one device. Govee firmware
    /// processes one LAN command at a time and drops datagrams that arrive
    /// back-to-back; multi-segment devices (curtain and string lights) are the
    /// slowest, so power/color/brightness bursts from themes and effects were
    /// only partially applied on them. Commands of the same kind coalesce to
    /// the newest payload so effect frames never back up the queue.
    private let commandGap: TimeInterval = 0.1
    private var queuedOrder: [String: [String]] = [:]          // deviceID -> kinds in send order
    private var queuedPayloads: [String: [String: Data]] = [:] // deviceID -> kind -> latest payload
    private var volatileQueuedAt: [String: [String: TimeInterval]] = [:]
    private var drainScheduled: Set<String> = []
    private var earliestSend: [String: DispatchTime] = [:]
    /// Interface addresses we already hold a multicast membership on, so a
    /// rescan does not re-join and collect `EADDRINUSE` for each one.
    private var joinedInterfaces: Set<UInt32> = []

    /// Written from the socket queue; thread-safe.
    private let debugLog: DebugLog

    init(debugLog: DebugLog = .shared) throws {
        self.debugLog = debugLog
        socket = try UDPSocket(boundPort: GoveeProtocol.responsePort, queue: queue)
        do {
            // A baseline join on the default multicast interface. `discover`
            // adds one per real interface; this covers the window before the
            // first scan.
            try socket.joinMulticast(GoveeProtocol.multicastGroup)
            joinedInterfaces.insert(0)
        } catch {
            // iOS denies multicast membership without the restricted
            // entitlement; discovery still works via the unicast sweep below.
            debugLog.record(.warning, .govee,
                            "Multicast join failed: \(error). Discovery falls back to the unicast sweep.")
        }
        socket.onReceive = { [weak self] data, host, _ in
            self?.handle(data: data, from: host)
        }
    }

    func discover() {
        let pkt = GoveeProtocol.scanRequest()
        let interfaces = LocalSubnet.interfaces()

        queue.async { [weak self] in
            guard let self else { return }
            var multicastSent = 0
            var multicastUnoccupied = 0
            var multicastFailed = 0
            var lastError: String?

            // One multicast send per interface, each pinned with
            // IP_MULTICAST_IF. Left unset, the kernel sends the scan out
            // whichever interface the default route names — on a Mac holding a
            // VPN route, bridging a Thunderbolt link, or tethered to a phone,
            // that is reliably not the one the lights are on. The membership is
            // pinned the same way for the same reason: INADDR_ANY joins one
            // interface, not all of them.
            for interface in interfaces {
                if self.joinedInterfaces.insert(interface.address).inserted {
                    do {
                        try self.socket.joinMulticast(GoveeProtocol.multicastGroup,
                                                      interfaceAddress: interface.address)
                    } catch {
                        self.joinedInterfaces.remove(interface.address)
                    }
                }
                // Best effort: the directed broadcast and the unicast sweep
                // below do not depend on multicast working at all.
                try? self.socket.setMulticastInterface(interface.address)
                if let code = self.socket.sendReturningErrno(pkt,
                                                             to: GoveeProtocol.multicastGroup,
                                                             port: GoveeProtocol.discoveryPort) {
                    if UDPSocket.isUnoccupied(code) {
                        multicastUnoccupied += 1
                    } else {
                        multicastFailed += 1
                        lastError = UDPSocket.errorText(code)
                    }
                } else {
                    multicastSent += 1
                }
            }
            if interfaces.isEmpty {
                // Nothing to pin to. Still send one unpinned multicast so a
                // host whose only interface the enumerator rejected is no
                // worse off than before it existed.
                if let code = self.socket.sendReturningErrno(pkt,
                                                             to: GoveeProtocol.multicastGroup,
                                                             port: GoveeProtocol.discoveryPort) {
                    if UDPSocket.isUnoccupied(code) {
                        multicastUnoccupied += 1
                    } else {
                        multicastFailed += 1
                        lastError = UDPSocket.errorText(code)
                    }
                } else {
                    multicastSent += 1
                }
            }
            try? self.socket.setMulticastInterface(0)

            // Govee bulbs also answer a scan sent to their own address or to
            // the subnet broadcast, which is what carries discovery on iOS
            // (no multicast entitlement) and on any router that filters
            // multicast.
            self.socket.probeSubnets(pkt,
                                     port: GoveeProtocol.discoveryPort,
                                     interfaces: interfaces) { [weak self] report in
                var merged = report
                merged.datagramsSent += multicastSent
                merged.addressesUnoccupied += multicastUnoccupied
                merged.datagramsFailed += multicastFailed
                if merged.lastError == nil { merged.lastError = lastError }
                self?.delegate?.goveeDiscoveryProbe(merged)
            }
        }
    }

    /// Queue kind for the automatic status poll, which runs on a timer and
    /// after every discovery response rather than at the user's request.
    static let backgroundPollKind = "status"

    func refresh(deviceID: String) {
        enqueue(deviceID: deviceID, kind: Self.backgroundPollKind, payload: GoveeProtocol.statusRequest())
    }

    func registerAddress(_ address: String, for deviceID: String) {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !deviceID.isEmpty else { return }
        queue.async { [weak self] in
            guard let self else { return }
            Self.learnAddress(deviceID: deviceID, address: trimmed,
                              addressesByDevice: &self.addressByDevice,
                              deviceByAddress: &self.deviceByAddress)
        }
    }

    func setPower(deviceID: String, on: Bool) {
        enqueue(deviceID: deviceID, kind: "turn", payload: GoveeProtocol.turnRequest(on: on))
    }

    func setBrightness(deviceID: String, percent: Int) {
        enqueue(deviceID: deviceID, kind: "brightness", payload: GoveeProtocol.brightnessRequest(percent))
    }

    func setColor(deviceID: String, r: Int, g: Int, b: Int, kelvin: Int = 0) {
        enqueue(deviceID: deviceID, kind: "colorwc", payload: GoveeProtocol.colorRequest(r: r, g: g, b: b, kelvin: kelvin))
    }

    // MARK: - Segment control

    func setRazerMode(deviceID: String, on: Bool) {
        if on {
            enqueue(deviceID: deviceID, kind: "razer-mode", payload: GoveeProtocol.razerModeRequest(on: true))
        } else {
            enqueueRazerModeOff(deviceID: deviceID)
        }
    }

    /// Streams one razer frame. Frames coalesce to the newest payload, so
    /// scrubbing a color or brightness control can emit freely without
    /// backing up the per-device queue.
    func sendRazerFrame(deviceID: String, colors: [(r: Int, g: Int, b: Int)], blend: Bool) {
        enqueue(deviceID: deviceID, kind: "razer-frame", payload: GoveeProtocol.razerFrameRequest(colors: colors, blend: blend))
    }

    /// Volatile solid frames use a distinct queue key and expiry so Stop can
    /// cancel them before the ordinary restoration commands enter this queue.
    func sendMusicColor(deviceID: String, r: Int, g: Int, b: Int) {
        enqueue(deviceID: deviceID, kind: "music-color", payload: GoveeProtocol.colorRequest(r: r, g: g, b: b, kelvin: 0))
    }

    func cancelMusicFrames(deviceID: String) {
        queue.async { [weak self] in
            guard let self else { return }
            self.queuedOrder[deviceID, default: []].removeAll { $0 == "music-color" || $0 == "razer-frame" }
            for kind in ["music-color", "razer-frame"] {
                self.queuedPayloads[deviceID]?.removeValue(forKey: kind)
                self.volatileQueuedAt[deviceID]?.removeValue(forKey: kind)
            }
        }
    }

    /// Sends the Bluetooth-format packets that make a segment layout durable.
    /// Packets are chunked across datagrams to stay far below the UDP MTU,
    /// and queueing is exclusive: a rapid second apply replaces any unsent
    /// chunks from the first instead of interleaving with them.
    ///
    /// The batch always leads with a razer-off. Disabling the streaming
    /// overlay restores the device's pre-razer state, so a static layout
    /// written while the overlay is up gets discarded when the overlay later
    /// comes down — the write must land after the overlay is gone. Bundling
    /// the razer-off into the same exclusive batch (its own kind, not the
    /// shared "razer-mode" kind) also means a preview re-enable arriving
    /// mid-apply queues after these packets instead of replacing the off.
    func applySegments(deviceID: String, packets: [[UInt8]], chunkSize: Int = 6) {
        guard !packets.isEmpty else { return }
        // Each relayed packet is a full mode command the device's MCU has to
        // execute; string and curtain lights (the slowest firmware, see
        // `commandGap`) fall behind when too many arrive in one datagram.
        // Small chunks + the paced queue keep every command inside the
        // firmware's budget.
        let chunkSize = max(1, chunkSize)
        let batch = [GoveeProtocol.razerModeRequest(on: false)]
            + stride(from: 0, to: packets.count, by: chunkSize).map { start in
                GoveeProtocol.ptRealRequest(packets: Array(packets[start..<min(start + chunkSize, packets.count)]))
            }
        queue.async { [weak self] in
            guard let self, self.addressByDevice[deviceID] != nil else { return }
            var order = self.queuedOrder[deviceID, default: []]
            order.removeAll { $0.hasPrefix("segments-") }
            var payloads = self.queuedPayloads[deviceID, default: [:]]
                .filter { !$0.key.hasPrefix("segments-") }
            for (index, payload) in batch.enumerated() {
                let kind = "segments-\(index)"
                payloads[kind] = payload
                order.append(kind)
            }
            self.queuedOrder[deviceID] = order
            self.queuedPayloads[deviceID] = payloads
            self.scheduleDrain(deviceID)
        }
    }

    // MARK: - Paced per-device send queue

    private func enqueue(deviceID: String, kind: String, payload: Data) {
        let enqueuedAt = ProcessInfo.processInfo.systemUptime
        queue.async { [weak self] in
            guard let self, self.addressByDevice[deviceID] != nil else { return }
            if self.queuedPayloads[deviceID, default: [:]].updateValue(payload, forKey: kind) == nil {
                self.queuedOrder[deviceID, default: []].append(kind)
            }
            if kind == "music-color" || kind == "razer-frame" {
                self.volatileQueuedAt[deviceID, default: [:]][kind] = enqueuedAt
            }
            self.scheduleDrain(deviceID)
        }
    }

    /// Leaves volatile Razer preview mode before sending durable `ptReal`
    /// segment packets. Curtain lights are especially sensitive here: if a
    /// stale preview frame remains queued, or if `ptReal` lands while preview
    /// mode is still active, the app appears to apply the layout but the device
    /// falls back to the old color scheme when preview ends.
    private func enqueueRazerModeOff(deviceID: String) {
        queue.async { [weak self] in
            guard let self, self.addressByDevice[deviceID] != nil else { return }
            self.queuedOrder[deviceID, default: []].removeAll { $0 == "razer-frame" }
            self.queuedPayloads[deviceID, default: [:]].removeValue(forKey: "razer-frame")
            let payload = GoveeProtocol.razerModeRequest(on: false)
            if self.queuedPayloads[deviceID, default: [:]].updateValue(payload, forKey: "razer-mode") == nil {
                self.queuedOrder[deviceID, default: []].append("razer-mode")
            }
            self.scheduleDrain(deviceID)
        }
    }

    private func scheduleDrain(_ deviceID: String) {
        guard !drainScheduled.contains(deviceID) else { return }
        drainScheduled.insert(deviceID)
        let now = DispatchTime.now()
        let deadline = max(earliestSend[deviceID] ?? now, now)
        queue.asyncAfter(deadline: deadline) { [weak self] in self?.drainQueued(deviceID) }
    }

    private func drainQueued(_ deviceID: String) {
        drainScheduled.remove(deviceID)
        guard let host = addressByDevice[deviceID],
              var order = queuedOrder[deviceID], !order.isEmpty else { return }
        let kind = order.removeFirst()
        queuedOrder[deviceID] = order
        guard let payload = queuedPayloads[deviceID]?.removeValue(forKey: kind) else {
            if !order.isEmpty { scheduleDrain(deviceID) }
            return
        }
        let queuedAt = volatileQueuedAt[deviceID]?.removeValue(forKey: kind)
        let expired = queuedAt.map { ProcessInfo.processInfo.systemUptime - $0 > MusicLightingRenderer.maximumFrameAge } ?? false
        if expired, let queuedAt { musicMetrics.record(age: ProcessInfo.processInfo.systemUptime - queuedAt, expired: true) }
        if !expired {
            earliestSend[deviceID] = DispatchTime.now() + commandGap
            sendCommand(payload, to: host, deviceID: deviceID, kind: kind, queuedAt: queuedAt)
        }
        if order.isEmpty {
            queuedOrder.removeValue(forKey: deviceID)
            if queuedPayloads[deviceID]?.isEmpty == true {
                queuedPayloads.removeValue(forKey: deviceID)
            }
        } else {
            scheduleDrain(deviceID)
        }
    }

    private func sendCommand(_ data: Data, to host: String, deviceID: String, kind: String, queuedAt: TimeInterval? = nil) {
        do {
            try socket.send(data, to: host, port: GoveeProtocol.controlPort)
            if let queuedAt { musicMetrics.record(age: ProcessInfo.processInfo.systemUptime - queuedAt) }
        } catch {
            if let queuedAt { musicMetrics.record(age: ProcessInfo.processInfo.systemUptime - queuedAt, failed: true) }
            delegate?.goveeCommandFailed(deviceID: deviceID, kind: kind, error: error)
        }
    }

    // MARK: - Receive

    /// Which address to send commands to.
    ///
    /// The datagram we are holding arrived *from* `source`, which proves that
    /// address is reachable. `reported` is the device's own claim about its
    /// address, and Govee firmware bakes that field at join time: after a DHCP
    /// renewal it keeps announcing the address it no longer has. Trusting the
    /// claim pointed every command at a dead address and `sendto` answered
    /// with `EHOSTUNREACH` — "no route to host" — while discovery kept
    /// reporting the light as present. LIFX has always used the source
    /// address; this makes Govee agree.
    static func commandAddress(source: String, reported: String?, log: DebugLog = .shared) -> String {
        guard let reported, !reported.isEmpty, reported != source else { return source }
        // Every reply from a moved light says this; the address change
        // itself is logged once, as a discovery change.
        log.record(.debug, .govee,
                   "A light reports address \(reported) but answered from \(source); commands go to \(source)")
        return source
    }

    /// Keep both routing directions consistent when DHCP moves or swaps
    /// addresses. Another device may already have claimed the old address.
    static func learnAddress(deviceID: String, address: String,
                             addressesByDevice: inout [String: String],
                             deviceByAddress: inout [String: String]) {
        if let oldAddress = addressesByDevice[deviceID], oldAddress != address,
           deviceByAddress[oldAddress] == deviceID {
            deviceByAddress.removeValue(forKey: oldAddress)
        }
        addressesByDevice[deviceID] = address
        deviceByAddress[address] = deviceID
    }

    private func handle(data: Data, from host: String) {
        // Govee occasionally emits truncated/duplicated frames; ignore failures.
        if let scan = GoveeProtocol.decodeScanResponse(data) {
            let id = scan.msg.data.device
            let address = Self.commandAddress(source: host, reported: scan.msg.data.ip, log: debugLog)
            Self.learnAddress(deviceID: id, address: address,
                              addressesByDevice: &addressByDevice, deviceByAddress: &deviceByAddress)
            // Every valid response is evidence that the device is reachable.
            // Suppressing repeated responses made manual rescans report zero
            // devices when the address had not changed.
            delegate?.goveeDiscovered(deviceID: id, address: address, sku: scan.msg.data.sku)
            // Pull status right after discovery.
            refresh(deviceID: id)
            return
        }

        if let status = GoveeProtocol.decodeStatusResponse(data) {
            // We don't have a device ID in the status payload, so we match by source IP.
            guard let id = deviceByAddress[host] else { return }
            let d = status.msg.data
            delegate?.goveeDidUpdate(deviceID: id,
                                     isOn: d.onOff == 1,
                                     brightness: d.brightness,
                                     r: d.color?.r ?? 255,
                                     g: d.color?.g ?? 255,
                                     b: d.color?.b ?? 255,
                                     kelvin: d.colorTemInKelvin ?? 0)
        }
    }
}
