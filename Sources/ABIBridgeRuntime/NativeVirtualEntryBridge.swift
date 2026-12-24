import ABIBridgeCore
import ABIBridgeCore.Backend
import Foundation

private final class NativeVirtualEntryBox {
    let info: ABIVirtualEntryInfo
    let resolution: RuntimeVirtualEntryResolution
    let symbol: UnsafeMutablePointer<CChar>
    init(info: ABIVirtualEntryInfo, resolution: RuntimeVirtualEntryResolution) {
        self.info = info
        self.resolution = resolution
        symbol = strdup(resolution.symbol)!
    }
    deinit { free(symbol) }
}

@c(ABICopyVirtualEntry)
package func copyVirtualEntry(
    _ runtime: OpaquePointer,
    _ addressPoint: UnsafeRawPointer?,
    _ entryCount: UInt,
    _ name: UnsafePointer<CChar>,
    _ error: UnsafeMutablePointer<OpaquePointer?>?
) -> OpaquePointer? {
    do {
        guard let addressPoint, let count = Int(exactly: entryCount) else {
            throw ABIResolutionError.invalidAddress
        }
        let resolver = Unmanaged<RuntimeSymbolResolver>.fromOpaque(UnsafeRawPointer(runtime))
            .takeUnretainedValue()
        let result = try resolver.virtualEntry(
            named: String(cString: name),
            addressPoint: UInt(bitPattern: addressPoint),
            entryCount: count
        )
        let auth = result.authentication
        let info = ABIVirtualEntryInfo(
            addressPoint: addressPoint,
            entryCount: count,
            index: result.index,
            key: auth.keyCode,
            discriminator: auth.discriminator,
            addressDiversity: auth.addressDiversity
        )
        error?.pointee = nil
        return OpaquePointer(
            Unmanaged.passRetained(NativeVirtualEntryBox(info: info, resolution: result)).toOpaque()
        )
    } catch let failure {
        if let error { error.pointee = nativeFailure(failure) }
        return nil
    }
}

@c(ABIVirtualEntryGetInfo)
package func virtualEntryGet(_ entry: OpaquePointer) -> ABIVirtualEntryInfo {
    Unmanaged<NativeVirtualEntryBox>.fromOpaque(UnsafeRawPointer(entry)).takeUnretainedValue().info
}

@c(ABIVirtualEntryGetSymbolName)
package func virtualEntrySymbolName(_ entry: OpaquePointer) -> UnsafePointer<CChar> {
    UnsafePointer(
        Unmanaged<NativeVirtualEntryBox>.fromOpaque(UnsafeRawPointer(entry)).takeUnretainedValue()
            .symbol
    )
}

@c(ABIReleaseVirtualEntry)
package func releaseVirtualEntry(_ entry: OpaquePointer?) {
    if let entry { Unmanaged<NativeVirtualEntryBox>.fromOpaque(UnsafeRawPointer(entry)).release() }
}

extension ResolvedSymbol {
    @unsafe package func virtualTableAddressPoint(
        byteOffset addressPointOffset: Int,
        entryCount: Int
    ) throws -> UnsafeRawPointer {
        guard declaration.kind != .function else {
            throw ABIResolutionError.unsupportedDeclaration(
                "A virtual table requires a data symbol."
            )
        }
        let stride = MemoryLayout<UnsafeRawPointer>.stride
        let remaining = sectionRange.upperBound - self.address
        guard addressPointOffset >= 0, UInt64(addressPointOffset) <= remaining else {
            throw ABIResolutionError.invalidAddress
        }
        guard entryCount >= 0,
            UInt64(entryCount) <= (remaining - UInt64(addressPointOffset)) / UInt64(stride)
        else {
            throw ABIResolutionError.invalidAddress
        }
        let point = self.address + UInt64(addressPointOffset)
        guard let address = UnsafeRawPointer(bitPattern: UInt(point)) else {
            throw ABIResolutionError.invalidAddress
        }
        return address
    }

    @unsafe package func virtualEntryIndex(
        addressPoint: UnsafeRawPointer,
        entryCount: Int,
        key: Int32,
        discriminator: UInt,
        addressDiversity: Bool
    ) throws -> Int {
        let stride = MemoryLayout<UnsafeRawPointer>.stride
        guard entryCount >= 0, entryCount <= Int.max / stride,
            UInt(bitPattern: addressPoint) <= UInt.max - UInt(entryCount * stride)
        else { throw ABIResolutionError.invalidAddress }
        guard declaration.kind == .function else {
            throw ABIResolutionError.unsupportedDeclaration(
                "A virtual implementation requires a function symbol."
            )
        }
        return try unsafe withUnsafeAddress { address in
            let function = ABIUnsafeFunctionAtAddress(address)
            var match: Int?
            for index in 0..<entryCount {
                let slot = addressPoint.advanced(by: index * stride)
                var expected: UInt = 0
                guard
                    ABIEncodePointerSlotFunction(
                        function,
                        slot,
                        key,
                        discriminator,
                        addressDiversity,
                        &expected
                    )
                else { throw ABIResolutionError.invalidAddress }
                guard ABIUnsafeOriginalFunctionSlotBits(slot) == expected else { continue }
                if let previous = match {
                    throw ABIResolutionError.ambiguousDeclaration(
                        declaration,
                        candidates: ["slot \(previous)", "slot \(index)"]
                    )
                }
                match = index
            }
            guard let match else { throw ABIResolutionError.declarationNotFound(declaration) }
            return match
        }
    }
}

@c(ABIVirtualTableAddressPoint)
package func virtualTableAddressPoint(
    _ symbol: OpaquePointer,
    _ offset: UInt,
    _ count: UInt,
    _ failure: UnsafeMutablePointer<OpaquePointer?>?
) -> UnsafeRawPointer? {
    do {
        guard let offset = Int(exactly: offset), let count = Int(exactly: count) else {
            throw ABIResolutionError.invalidAddress
        }
        failure?.pointee = nil
        return try unsafe ResolvedSymbol(retainingNativeHandle: symbol)
            .virtualTableAddressPoint(byteOffset: offset, entryCount: count)
    } catch {
        if let failure { failure.pointee = nativeFailure(error) }
        return nil
    }
}

@c(ABIFindVirtualEntry)
package func findVirtualEntry(
    _ point: UnsafeRawPointer?,
    _ count: UInt,
    _ symbol: OpaquePointer,
    _ key: Int32,
    _ discriminator: UInt,
    _ addressDiversity: Bool,
    _ info: UnsafeMutablePointer<ABIVirtualEntryInfo>,
    _ failure: UnsafeMutablePointer<OpaquePointer?>?
) -> Bool {
    do {
        guard let point, let count = Int(exactly: count) else {
            throw ABIResolutionError.invalidAddress
        }
        let index = try unsafe ResolvedSymbol(retainingNativeHandle: symbol)
            .virtualEntryIndex(
                addressPoint: point,
                entryCount: count,
                key: key,
                discriminator: discriminator,
                addressDiversity: addressDiversity
            )
        info.pointee = ABIVirtualEntryInfo(
            addressPoint: point,
            entryCount: count,
            index: index,
            key: key,
            discriminator: discriminator,
            addressDiversity: addressDiversity
        )
        failure?.pointee = nil
        return true
    } catch {
        if let failure { failure.pointee = nativeFailure(error) }
        return false
    }
}
