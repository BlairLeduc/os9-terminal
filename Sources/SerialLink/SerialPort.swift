import Darwin
import Foundation
import IOKit
import IOKit.serial

/// A serial device the Mac has. Finding them opens none of them.
public struct SerialPort: Hashable, Sendable, Identifiable {
    /// `/dev/cu.…`
    public let path: String
    /// The USB device's own name, if it has one.
    public let product: String?
    public let vendorID: Int?

    public var id: String { path }
    public var name: String { (path as NSString).lastPathComponent.replacingOccurrences(of: "cu.", with: "") }
    /// The PicoCalc's USB-C port is a CH340C, made by WCH. So are many other things.
    public var mayBePicoCalc: Bool { vendorID == 0x1A86 }

    public static func all() -> [SerialPort] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(kIOSerialBSDServiceValue),
                                           &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var ports: [SerialPort] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            func up(_ key: String) -> Any? {
                IORegistryEntrySearchCFProperty(service, kIOServicePlane, key as CFString, kCFAllocatorDefault,
                                                IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents))
            }
            guard let path = up(kIOCalloutDeviceKey) as? String else { continue }
            ports.append(SerialPort(path: path, product: up("USB Product Name") as? String,
                                    vendorID: up("idVendor") as? Int))
        }
        return ports.sorted { ($0.mayBePicoCalc ? 0 : 1, $0.path) < ($1.mayBePicoCalc ? 0 : 1, $1.path) }
    }

    /// A serial device has two names, and a program may have it open by either.
    static func twins(of path: String) -> Set<String> {
        [path, path.replacingOccurrences(of: "/dev/cu.", with: "/dev/tty."),
         path.replacingOccurrences(of: "/dev/tty.", with: "/dev/cu.")]
    }

    /// Other programs of yours that have the device open, as `uart-log.sh` may. Two
    /// programs that read one port get some of the bytes each.
    public static func users(of path: String) -> [String] {
        var names: [String] = []
        for path in twins(of: path) where access(path, F_OK) == 0 {
            var pids = [pid_t](repeating: 0, count: 256)
            let bytes = proc_listpidspath(UInt32(PROC_ALL_PIDS), 0, path, 0, &pids,
                                          Int32(pids.count * MemoryLayout<pid_t>.size))
            for pid in pids.prefix(max(0, Int(bytes)) / MemoryLayout<pid_t>.size) where pid != getpid() && pid != 0 {
                var buffer = [CChar](repeating: 0, count: 256)
                proc_name(pid, &buffer, UInt32(buffer.count))
                let name = String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
                names.append("\(name.isEmpty ? "process" : name) (\(pid))")
            }
        }
        return names
    }
}
