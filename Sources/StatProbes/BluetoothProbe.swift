import Foundation
import IOBluetooth
import IOKit
import StatCore

public final class BluetoothProbe: @unchecked Sendable {
    public init() {}

    public func sample(demand: DemandFlags) -> BluetoothSnapshot {
        _ = demand
        guard let rawDevices = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice],
              !rawDevices.isEmpty else {
            return BluetoothSnapshot(devices: [])
        }

        let batteryByAddress = readIORegistryBatteryLevels()
        var entries: [BluetoothDeviceEntry] = []
        entries.reserveCapacity(rawDevices.count)

        for device in rawDevices {
            let address = device.addressString ?? ""
            let name = (device.name?.isEmpty == false ? device.name : nil) ?? (address.isEmpty ? "Bluetooth Device" : address)
            let normalized = Self.normalizeAddress(address)
            let battery = batteryByAddress[normalized]
            entries.append(BluetoothDeviceEntry(
                address: address,
                name: name,
                isConnected: device.isConnected(),
                batteryPercent: battery
            ))
        }

        entries.sort { lhs, rhs in
            if lhs.isConnected != rhs.isConnected { return lhs.isConnected }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }

        return BluetoothSnapshot(devices: entries)
    }

    private func readIORegistryBatteryLevels() -> [String: Int] {
        var result: [String: Int] = [:]
        let serviceClasses = [
            "AppleDeviceManagementHIDEventService",
            "BNBTrackpadDevice",
            "AppleBluetoothHIDDevice",
        ]

        for cls in serviceClasses {
            var iterator: io_iterator_t = 0
            guard IOServiceGetMatchingServices(
                kIOMainPortDefault,
                IOServiceMatching(cls),
                &iterator
            ) == KERN_SUCCESS, iterator != 0 else {
                continue
            }
            defer { IOObjectRelease(iterator) }

            while true {
                let service = IOIteratorNext(iterator)
                if service == 0 { break }
                defer { IOObjectRelease(service) }

                guard let rawAddr = IORegistryEntryCreateCFProperty(
                    service,
                    "DeviceAddress" as CFString,
                    kCFAllocatorDefault,
                    0
                )?.takeRetainedValue() as? String else {
                    continue
                }
                let addr = Self.normalizeAddress(rawAddr)
                guard !addr.isEmpty else { continue }

                if let pct = readBatteryPercent(service: service) {
                    result[addr] = pct
                }
            }
        }
        return result
    }

    private func readBatteryPercent(service: io_object_t) -> Int? {
        let keys = ["BatteryPercent", "BatteryPercentSingle", "BatteryPercentLeft", "BatteryPercentRight"]
        for key in keys {
            if let num = IORegistryEntryCreateCFProperty(
                service,
                key as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? NSNumber {
                let val = num.intValue
                if (0...100).contains(val) {
                    return val
                }
            }
        }
        return nil
    }

    private static func normalizeAddress(_ raw: String) -> String {
        raw.lowercased()
            .replacingOccurrences(of: ":", with: "")
            .replacingOccurrences(of: "-", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
