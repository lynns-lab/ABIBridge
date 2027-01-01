#if os(macOS) && DEBUG
@testable import ABIBridgeRuntime
import ABIBridgeTestSupport
import Foundation
import MachO
import MachOKit
import Testing

struct SymbolIndexStorageTests {
    private func withExports(
        _ trie: [UInt8],
        _ body: (SymbolTables, UInt64) -> Void
    ) {
        let fixture = ImageMetadataFixture(linkeditCommand: LC_DYLD_EXPORTS_TRIE, payload: trie)
        fixture.withImage { address, slide in
            let identity = NativeImageIdentity(
                headerAddress: address,
                slide: slide,
                loadGeneration: 1
            )
            body(SymbolTables(identity: identity), address)
        }
    }

    @Test func dyldSlidesCrossingTheSigned32BitBoundary() {
        let high = RuntimeImageSnapshot.displacement(
            header: UInt32(0xa400_0000),
            dyldSlide: Int(Int32(bitPattern: 0xa400_0000))
        )
        #expect(SymbolIndex.slid(0x1000, by: high) == 0xa400_1000)
        let low = RuntimeImageSnapshot.displacement(
            header: UInt32(0x1000_0000),
            dyldSlide: 0x5000_0000
        )
        #expect(SymbolIndex.slid(0xc000_1000, by: low) == 0x1000_1000)
    }

    @Test func linkEditTablesAcrossTheSigned32BitBoundary() throws {
        let trie: [UInt8] = [0, 1, 65, 0, 5, 2, 0, 42, 0]
        var fixture = ImageMetadataFixture(
            wide: false,
            preferredAddress: 0x7fff_ff00,
            linkeditCommand: LC_DYLD_EXPORTS_TRIE,
            payload: trie
        )
        let command =
            fixture.linkeditOffset + MemoryLayout<segment_command>.size
            + MemoryLayout<linkedit_data_command>.size
        let indirect = command + MemoryLayout<symtab_command>.size
        fixture.store(UInt32(5), at: 16)
        fixture.store(
            UInt32(indirect + MemoryLayout<dysymtab_command>.size - fixture.headerSize),
            at: 20
        )
        fixture.store(LC_SYMTAB, at: command)
        fixture.store(UInt32(MemoryLayout<symtab_command>.size), at: command + 4)
        fixture.store(UInt32(528), at: command + 8)
        fixture.store(UInt32(1), at: command + 12)
        fixture.store(UInt32(540), at: command + 16)
        fixture.store(UInt32(2), at: command + 20)
        fixture.store(LC_DYSYMTAB, at: indirect)
        fixture.store(UInt32(MemoryLayout<dysymtab_command>.size), at: indirect + 4)
        fixture.store(UInt32(544), at: indirect + 56)
        fixture.store(UInt32(2), at: indirect + 60)
        fixture.store(UInt32(0x8000_0080), at: 528 + 8)
        fixture.store(UInt8(ascii: "A"), at: 540)
        fixture.store(UInt32(INDIRECT_SYMBOL_LOCAL), at: 544)
        try fixture.withImage { address, _ in
            let image = MachOImage(
                ptr: try #require(UnsafePointer<mach_header>(bitPattern: UInt(address)))
            )
            #expect(image.hasHighLinkEditAddresses32)
            let slots = try #require(image.linkEditIndirectSymbols32)
            #expect(slots.map(\.index) == [nil, 0])
            let table = try #require(image.linkEditSymbols32)
            #expect(table.numberOfSymbols == 1)
            #expect(table.symbols[0].n_value == 0x8000_0080)
            #expect(String(cString: table.stringBase) == "A")
            #expect(Array(try #require(image.exportTrie32)) == trie)
        }
    }

    @Test func exactLookupFollowsOnlyTheFirstMatchingExportEdge() {
        let trie: [UInt8] = [
            0, 2, 65, 0, 8, 65, 0, 13,  // Both root edges spell "A".
            0, 1, 66, 0, 13,  // The first edge leads to "AB" only.
            2, 0, 42, 0,
        ]
        withExports(trie) { tables, address in
            let a = SymbolQuery(NativeDeclaration(machOName: "A", language: .c))
            let ab = SymbolQuery(NativeDeclaration(machOName: "AB", language: .c))
            #expect(tables.matches(a).isEmpty)
            #expect(tables.matches(ab).map(\.address) == [address + 42])
        }
    }

    @Test func exactLookupSkipsEmptyExportEdgesAndTruncatedTerminals() {
        let trie: [UInt8] = [
            0, 3, 0, 10, 66, 0, 15, 67, 0, 19,  // Root edges "", "B" and "C".
            0, 1, 65, 0, 15,  // "A" is only reachable through the empty edge.
            2, 0, 42, 0,  // "B" is defined at offset 42.
            1, 0, 1, 68, 0, 25,  // "C" has flags only, followed by the edge "D".
            2, 0, 43, 0,  // "CD" is defined independently of "C".
        ]
        withExports(trie) { tables, address in
            func matches(_ name: String) -> [IndexedSymbol] {
                tables.matches(SymbolQuery(NativeDeclaration(machOName: name, language: .c)))
            }
            #expect(matches("A").isEmpty)
            #expect(matches("C").isEmpty)
            #expect(matches("B").map(\.address) == [address + 42])
            #expect(matches("CD").map(\.address) == [address + 43])
            #expect(tables.exportedSymbols(withPrefix: "").map(\.name).sorted() == ["B", "CD"])
            #expect(
                tables.exportedSymbols(withPrefix: "C", endingWith: ["D"]).map(\.address)
                    == [address + 43]
            )
        }
    }

    @Test(
        arguments: [
            [4],  // Only three bytes remain.
            [0x82, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x02],  // 2^64 + 2.
        ] as [[UInt8]]
    )
    func lookupAndEnumerationIgnoreInvalidExportSizes(size: [UInt8]) {
        let trie: [UInt8] = [0, 1, 65, 0, 5] + size + [0, 42, 0]
        withExports(trie) { tables, _ in
            let a = SymbolQuery(NativeDeclaration(machOName: "A", language: .c))
            #expect(tables.matches(a).isEmpty)
            #expect(tables.exportedSymbols(withPrefix: "A").isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func memberAndOrdinaryIndexesCanBeBuiltInEitherOrder(extensionFirst: Bool) async throws {
        let module = "IndexOrder_" + UUID().uuidString.replacingOccurrences(of: "-", with: "_")
        let fixture = try FixtureLibrary(
            swiftModule: module,
            swiftSource: """
                public func echo() -> Int { 42 }
                extension Int { public func café() -> Int { self } }
                extension String { public func café() -> Int { count } }
                """
        )
        defer { fixture.cleanup() }
        let runtime = RuntimeSymbolResolver()
        let image = try #require(try runtime.images(matching: .path(fixture.libraryURL)).first)
        let index = SymbolIndex(image: image)
        let ordinary = NativeDeclaration(name: module + ".echo() -> Swift.Int", language: .swift)
        let member = NativeDeclaration(name: "Swift.Int.café() -> Swift.Int", language: .swift)
        func extensionMembers(_ declaration: NativeDeclaration) -> [RuntimeSwiftCandidate] {
            index.swiftDeclarationCandidates(
                SymbolQuery(declaration),
                source: .image,
                extensionsOnly: true
            )
        }
        for extensionsOnly in [extensionFirst, !extensionFirst, extensionFirst] {
            if extensionsOnly {
                let data = NativeDeclaration(name: member.name, language: .swift, kind: .data)
                #expect(extensionMembers(data).isEmpty)
                let candidate = try #require(extensionMembers(member).first)
                #expect(candidate.symbol.image.identity == image.identity)
            } else {
                let symbol = try #require(try index.resolve(ordinary, source: .image))
                #expect(symbol.image.identity == image.identity)
            }
            let stringMember = NativeDeclaration(
                name: "Swift.String.café() -> Swift.Int",
                language: .swift
            )
            #expect(extensionMembers(stringMember).count == 1)
        }
    }

    @Test func appendedLocalSymbolsInvalidateEmptyCandidateGroups() async throws {
        let fixture = try FixtureLibrary()
        defer { fixture.cleanup() }
        let runtime = RuntimeSymbolResolver()
        let image = try #require(try runtime.images(matching: .path(fixture.libraryURL)).first)
        let declaration = NativeDeclaration(name: "ABICacheFixture::add(int, int)", language: .cxx)
        let expected = try fixture.address(kind: 0)
        let index = SymbolIndex(image: image)
        #expect(index.matches(declaration).isEmpty)
        #expect(try index.resolve(declaration, source: .sharedCache) == nil)
        let exact = NativeDeclaration(machOName: "__ZN15ABICacheFixture3addEii", language: .cxx)
        #expect(index.matches(exact).isEmpty)
        #expect(try index.resolve(exact, source: .sharedCache) == nil)
        index.appendSharedCacheSymbols(
            [
                IndexedSymbol(
                    name: "__ZN15ABICacheFixture3addEii",
                    address: UInt64(expected),
                    source: .sharedCache
                )
            ],
            matching: SymbolQuery(declaration)
        )
        let resolved = try #require(try index.resolve(declaration, source: .sharedCache))
        #expect(unsafe resolved.withUnsafeAddress { UInt(bitPattern: $0) } == expected)
        #expect(try index.resolve(declaration, source: .image) == nil)
        let exactResolved = try #require(try index.resolve(exact, source: .sharedCache))
        #expect(unsafe exactResolved.withUnsafeAddress { UInt(bitPattern: $0) } == expected)
    }

}
#endif
