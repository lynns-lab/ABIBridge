import ABIBridgeCore
import ABIBridgeCore.Backend
import ABIBridgeRuntime

extension RuntimeEnumMetadata {
    func caseIndex(named caseName: String) throws -> Int {
        let matches = cases.indices.filter {
            cases[$0].name.utf8.elementsEqual(caseName.utf8)
        }
        guard let index = matches.first else {
            throw NativeSwiftValueError.enumCaseNotFound(name: caseName)
        }
        guard matches.count == 1 else {
            throw NativeSwiftValueError.ambiguousEnumCase(name: caseName)
        }
        return index
    }
}

extension NativeSwiftValue {
    /// Returns an owned copy of the named enum case's payload.
    ///
    /// Use a case name that uniquely identifies a case in the runtime metadata. Both the enum and payload must be `Copyable`, and the payload must be `Escapable`. Copying leaves the original value unchanged.
    ///
    /// A worker prepares any closure signatures in the payload. The caller's executor copies the payload and binds captured contexts. Supply `valueABIs` for concrete parameter or result types whose ABI the runtime can't infer.
    ///
    /// - Returns: The payload, or `nil` if another case is active or this case has no payload. Multiple associated values have the same tuple representation as a single tuple payload.
    public nonisolated(nonsending) func copyEnumPayload(
        forCase caseName: String,
        valueABIs: [NativeSwiftType: NativeType] = [:]
    ) async throws -> NativeSwiftValue? {
        guard let payload = try enumPayloadSource(forCase: caseName) else { return nil }
        let enumType = type
        let caseIndex = payload.index
        let prepared = try await NativePreparation.run {
            try Self.prepareEnumPayload(
                enumType: enumType,
                caseIndex: caseIndex,
                valueABIs: valueABIs
            )
        }
        return copyEnumPayload(payload, prepared: prepared)
    }

    /// Copies an independently owned enum payload synchronously on the caller's thread.
    ///
    /// Returns `nil` if another case is active or this case has no payload. The original value stays intact. If preparation would block your actor, use ``copyEnumPayload(forCase:valueABIs:)`` instead.
    public func copyEnumPayloadAndWait(
        forCase caseName: String,
        valueABIs: [NativeSwiftType: NativeType] = [:]
    ) throws -> NativeSwiftValue? {
        guard let payload = try enumPayloadSource(forCase: caseName) else { return nil }
        let prepared = try Self.prepareEnumPayload(
            enumType: type,
            caseIndex: payload.index,
            valueABIs: valueABIs
        )
        return copyEnumPayload(payload, prepared: prepared)
    }

    private struct EnumPayloadSource {
        let storage: NativeValueStorage
        let index: Int
        let isIndirect: Bool
    }

    private func enumPayloadSource(forCase caseName: String) throws -> EnumPayloadSource? {
        let source = try access(.borrowing)
        let enumMetadata = try RuntimeEnumMetadata(type.metadata)
        let index = try enumMetadata.caseIndex(named: caseName)
        guard try enumMetadata.tag(of: source.address) == index,
            enumMetadata.cases[index].hasPayload
        else { return nil }
        guard isCopyable else {
            throw NativeSwiftValueError.noncopyableType
        }
        return EnumPayloadSource(
            storage: source,
            index: index,
            isIndirect: enumMetadata.cases[index].isIndirect
        )
    }

    private static func prepareEnumPayload(
        enumType: NativeSwiftType,
        caseIndex: Int,
        valueABIs: [NativeSwiftType: NativeType]
    ) throws -> (NativeSwiftType, SwiftRuntimeValueProjectionPlan) {
        let runtime = try RuntimeEnumMetadata(enumType.metadata)
        guard let metadata = try runtime.payloadType(at: caseIndex)
        else {
            throw ABIResolutionError.metadataUnavailable("The enum case has no payload metadata.")
        }
        guard SwiftCopyability.accepts(metadata) else {
            throw NativeSwiftValueError.noncopyableType
        }
        guard SwiftEscapability.accepts(metadata) else {
            throw ABIResolutionError.unsupportedDeclaration(
                "An owned runtime value requires an Escapable native type."
            )
        }
        let payloadType = try swiftRuntimeValueType(
            metadata: metadata,
            derivedFrom: enumType,
            retaining: Array(valueABIs.keys)
        )
        let plan = try SwiftRuntimeValueProjectionPlan(
            enumType: enumType,
            caseIndex: caseIndex,
            payload: metadata,
            valueABIs: valueABIs
        )
        return (payloadType, plan)
    }

    private func copyEnumPayload(
        _ payload: EnumPayloadSource,
        prepared: (NativeSwiftType, SwiftRuntimeValueProjectionPlan)
    ) -> NativeSwiftValue {
        let (payloadType, plan) = prepared
        let payloadMetadata = unsafeBitCast(payloadType.metadata, to: UnsafeRawPointer.self)
        let metadata = unsafeBitCast(type.metadata, to: UnsafeRawPointer.self)
        let payloadLayout = ABISwiftGetValueLayout(payloadMetadata)
        let enumLayout = ABISwiftGetValueLayout(metadata)
        let storage = NativeValueStorage(
            size: payloadLayout.stride,
            alignment: payloadLayout.alignment,
            owner: payloadType,
            codeLifetime: payloadType.codeLifetime
        )
        let scratch = NativeValueStorage(
            size: enumLayout.stride,
            alignment: enumLayout.alignment,
            owner: type,
            codeLifetime: type.codeLifetime
        )
        return withExtendedLifetime(payload.storage) {
            // Projection consumes this independent enum copy, leaving scratch uninitialized.
            ABISwiftCopyValue(metadata, scratch.address, payload.storage.address)
            ABISwiftTakeEnumPayload(
                metadata,
                scratch.address,
                payloadMetadata,
                payload.isIndirect,
                storage.address
            )
            storage.assumeInitialized { ABISwiftDestroyValue(payloadMetadata, $0) }
            plan.apply(to: storage)
            return NativeSwiftValue(storage: storage, type: payloadType)
        }
    }

    /// Copies one zero-based element from this value's native tuple representation.
    ///
    /// The returned value preserves the element's runtime type and implementation lifetime. The element must be Copyable and Escapable; other tuple elements need not be Copyable. The tuple is neither modified nor consumed. Copying runs on the caller's thread without symbol scanning or call preparation.
    public func copyTupleElement(at index: Int) throws -> NativeSwiftValue {
        let source = try access(.borrowing)
        guard let tuple = RuntimeTupleMetadata(type.metadata) else {
            throw ABIResolutionError.unsupportedDeclaration("The runtime value is not a tuple.")
        }
        guard tuple.elements.indices.contains(index) else {
            throw NativeSwiftValueError.tupleElementIndexOutOfBounds(
                index: index,
                count: tuple.elements.count
            )
        }
        let element = tuple.elements[index]
        let elementType = try swiftRuntimeValueType(metadata: element.type, derivedFrom: type)
        return try withExtendedLifetime(source) {
            try Self.copy(from: source.address.advanced(by: element.offset), type: elementType)
        }
    }

    /// Copies the concrete value contained in an existential into independently owned storage.
    ///
    /// This opens only an existential container and any directly nested existential containers. It does not unpack Optional, enums, tuples, type-erasing structs, or metatypes. The underlying value must be Copyable and Escapable. Class values retain the same instance. The original container is neither modified nor consumed. Metadata projection and copying run on the caller's thread without symbol scanning or call preparation.
    public func copyUnderlyingValue() throws -> NativeSwiftValue {
        let source = try access(.borrowing)
        func copyUnderlying(
            type underlyingType: Any.Type,
            address: UnsafeRawPointer
        ) throws -> NativeSwiftValue {
            let kind = runtimeMetadataKind(underlyingType)
            if kind == .existential || kind == .extendedExistential {
                return try withRuntimeExistentialProjection(type: underlyingType, value: address) {
                    projectedType,
                    projectedValue in
                    try copyUnderlying(type: projectedType, address: projectedValue)
                }
            }
            let valueType = try swiftRuntimeValueType(metadata: underlyingType, derivedFrom: type)
            return try Self.copy(from: address, type: valueType)
        }
        return try withExtendedLifetime(source) {
            try withRuntimeExistentialProjection(type: type.metadata, value: source.address) {
                projectedType,
                projectedValue in
                try copyUnderlying(type: projectedType, address: projectedValue)
            }
        }
    }
}
