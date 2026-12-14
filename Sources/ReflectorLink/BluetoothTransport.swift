import DStarCore
import Foundation
import IOBluetooth

struct BluetoothDeviceInfo: Identifiable, Hashable {
    var address: String
    var name: String
    var id: String { address }
    var isKenwood: Bool { name.uppercased().hasPrefix("TH-D7") }
}

enum BluetoothDevices {
    /// Paired Classic devices, Kenwood radios first.
    static func paired() -> [BluetoothDeviceInfo] {
        let devs = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
        return devs.compactMap { d in
            guard let a = d.addressString else { return nil }
            return BluetoothDeviceInfo(address: a, name: d.name ?? a)
        }
        .sorted { ($0.isKenwood ? 0 : 1, $0.name) < ($1.isKenwood ? 0 : 1, $1.name) }
    }
}

/// Serial Port Profile over IOBluetooth RFCOMM. Finds the SPP channel by SDP (the D75 uses channel 2), opens it
/// and keeps it open, avoiding macOS's /dev/cu.<radio> port, which drops the link whenever a program closes it.
/// IOBluetooth runs on the main run loop, so every call hops to the main thread.
final class BluetoothTransport: NSObject, RadioTransport, IOBluetoothRFCOMMChannelDelegate {
    let address: String
    let name: String
    var displayName: String { name }
    var isBluetooth: Bool { true }
    var onData: (([UInt8]) -> Void)?
    var onState: ((TransportState) -> Void)?

    private var device: IOBluetoothDevice?
    private var channel: IOBluetoothRFCOMMChannel?
    private var closing = false

    init(address: String, name: String) {
        self.address = address
        self.name = name
    }

    func open() {
        DispatchQueue.main.async { [self] in
            closing = false
            onState?(.connecting)
            guard let dev = IOBluetoothDevice(addressString: address) else {
                onState?(.disconnected("unknown Bluetooth device \(address)"))
                return
            }
            device = dev
            if let ch = sppChannel(dev) {
                openChannel(ch)
            } else {
                // No cached SDP record: query, then retry in sdpQueryComplete.
                let r = dev.performSDPQuery(self)
                if r != kIOReturnSuccess { onState?(.disconnected("SDP query failed (\(r))")) }
            }
        }
    }

    private func sppChannel(_ dev: IOBluetoothDevice) -> BluetoothRFCOMMChannelID? {
        let spp = IOBluetoothSDPUUID(uuid16: BluetoothSDPUUID16(kBluetoothSDPUUID16ServiceClassSerialPort.rawValue))
        guard let rec = dev.getServiceRecord(for: spp) else { return nil }
        var id: BluetoothRFCOMMChannelID = 0
        return rec.getRFCOMMChannelID(&id) == kIOReturnSuccess ? id : nil
    }

    @objc func sdpQueryComplete(_ device: IOBluetoothDevice!, status: IOReturn) {
        guard !closing else { return }
        if status == kIOReturnSuccess, let dev = self.device, let ch = sppChannel(dev) {
            openChannel(ch)
        } else {
            onState?(.disconnected("radio has no Serial Port service (is Bluetooth on, menu 930?)"))
        }
    }

    private func openChannel(_ id: BluetoothRFCOMMChannelID) {
        guard let dev = device else { return }
        var ch: IOBluetoothRFCOMMChannel?
        let r = dev.openRFCOMMChannelAsync(&ch, withChannelID: id, delegate: self)
        if r != kIOReturnSuccess {
            onState?(.disconnected("RFCOMM open failed (\(String(format: "0x%08X", r)))"))
        } else {
            channel = ch
        }
    }

    func rfcommChannelOpenComplete(_ ch: IOBluetoothRFCOMMChannel!, status error: IOReturn) {
        if error == kIOReturnSuccess {
            channel = ch
            onState?(.connected)
        } else {
            onState?(.disconnected("RFCOMM open failed (\(String(format: "0x%08X", error)))"))
        }
    }

    func rfcommChannelData(_ ch: IOBluetoothRFCOMMChannel!, data ptr: UnsafeMutableRawPointer!, length: Int) {
        guard let ptr, length > 0 else { return }
        onData?(Array(UnsafeRawBufferPointer(start: ptr, count: length)))
    }

    func rfcommChannelClosed(_ ch: IOBluetoothRFCOMMChannel!) {
        channel = nil
        if !closing { onState?(.disconnected("Bluetooth link closed")) }
    }

    func write(_ bytes: [UInt8]) {
        DispatchQueue.main.async { [self] in
            guard let ch = channel else { return }
            let mtu = max(Int(ch.getMTU()), 16)
            var off = 0
            var buf = bytes
            while off < buf.count {
                let n = min(mtu, buf.count - off)
                _ = buf.withUnsafeMutableBytes { ch.writeSync($0.baseAddress! + off, length: UInt16(n)) }
                off += n
            }
        }
    }

    func close() {
        DispatchQueue.main.async { [self] in
            closing = true
            channel?.close()
            channel = nil
            device?.closeConnection()
            device = nil
            onState?(.idle)
        }
    }
}
