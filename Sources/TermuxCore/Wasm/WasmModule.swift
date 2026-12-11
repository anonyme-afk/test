import Foundation

/// Value types in WebAssembly 1.0.
public enum WasmValueType: UInt8, Sendable, Equatable {
    case i32 = 0x7F
    case i64 = 0x7E
    case f32 = 0x7D
    case f64 = 0x7C
    case funcref = 0x70
    case externref = 0x6F

    public var displayName: String {
        switch self {
        case .i32: return "i32"
        case .i64: return "i64"
        case .f32: return "f32"
        case .f64: return "f64"
        case .funcref: return "funcref"
        case .externref: return "externref"
        }
    }
}

/// Runtime value on the WebAssembly stack.
public enum WasmValue: Sendable, Equatable {
    case i32(UInt32)
    case i64(UInt64)
    case f32(Float)
    case f64(Double)

    public var asI32: UInt32 {
        switch self {
        case .i32(let v): return v
        case .i64(let v): return UInt32(truncatingIfNeeded: v)
        case .f32(let v): return v.bitPattern
        case .f64(let v): return UInt32(truncatingIfNeeded: v.bitPattern)
        }
    }

    public var asI64: UInt64 {
        switch self {
        case .i64(let v): return v
        case .i32(let v): return UInt64(v)
        case .f32(let v): return UInt64(v.bitPattern)
        case .f64(let v): return v.bitPattern
        }
    }

    public var asF32: Float {
        switch self {
        case .f32(let v): return v
        case .i32(let v): return Float(bitPattern: v)
        default: return 0
        }
    }

    public var asF64: Double {
        switch self {
        case .f64(let v): return v
        case .i64(let v): return Double(bitPattern: v)
        default: return 0
        }
    }

    public static func zero(for type: WasmValueType) -> WasmValue {
        switch type {
        case .i32, .funcref, .externref: return .i32(0)
        case .i64: return .i64(0)
        case .f32: return .f32(0)
        case .f64: return .f64(0)
        }
    }
}

public struct WasmFuncType: Sendable, Equatable {
    public var params: [WasmValueType]
    public var results: [WasmValueType]

    public init(params: [WasmValueType], results: [WasmValueType]) {
        self.params = params
        self.results = results
    }
}

public struct WasmLimits: Sendable, Equatable {
    public var min: UInt32
    public var max: UInt32?
}

public struct WasmImport: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case funcType(UInt32)
        case table(WasmValueType, WasmLimits)
        case memory(WasmLimits)
        case global(WasmValueType, mutable: Bool)
    }

    public var module: String
    public var name: String
    public var kind: Kind
}

public struct WasmExport: Sendable, Equatable {
    public enum Kind: UInt8, Sendable, Equatable {
        case funcIndex = 0x00
        case tableIndex = 0x01
        case memoryIndex = 0x02
        case globalIndex = 0x03
    }

    public var name: String
    public var kind: Kind
    public var index: UInt32
}

public struct WasmGlobalDef: Sendable, Equatable {
    public var type: WasmValueType
    public var mutable: Bool
    public var initValue: WasmValue
}

public struct WasmCodeBody: Sendable, Equatable {
    public var locals: [WasmValueType]
    public var code: [UInt8]
}

public struct WasmElementSegment: Sendable, Equatable {
    public var tableIndex: UInt32
    public var offset: Int
    public var funcIndices: [UInt32]
}

public struct WasmDataSegment: Sendable, Equatable {
    public var memoryIndex: UInt32
    public var offset: Int
    public var bytes: [UInt8]
    public var passive: Bool
}

public enum WasmDecodeError: Error, CustomStringConvertible, Equatable {
    case invalidMagic
    case unsupportedVersion(UInt32)
    case unexpectedEOF
    case malformedLEB128
    case malformedSection(UInt8, String)

    public var description: String {
        switch self {
        case .invalidMagic: return "not a WebAssembly binary (missing \\0asm magic)"
        case .unsupportedVersion(let v): return "unsupported WebAssembly version \(v)"
        case .unexpectedEOF: return "unexpected end of WebAssembly module"
        case .malformedLEB128: return "malformed LEB128 integer"
        case .malformedSection(let id, let detail): return "malformed section \(id): \(detail)"
        }
    }
}

/// Decoded WebAssembly 1.0 binary module.
public struct WasmModule: Sendable {
    public var types: [WasmFuncType] = []
    public var imports: [WasmImport] = []
    public var functionTypeIndices: [UInt32] = []
    public var tables: [WasmLimits] = []
    public var memories: [WasmLimits] = []
    public var globals: [WasmGlobalDef] = []
    public var exports: [WasmExport] = []
    public var startFunctionIndex: UInt32?
    public var elements: [WasmElementSegment] = []
    public var codes: [WasmCodeBody] = []
    public var dataSegments: [WasmDataSegment] = []

    public init() {}

    public static func decode(_ data: Data) throws -> WasmModule {
        var reader = WasmBinaryReader(bytes: [UInt8](data))
        guard reader.remaining >= 8 else { throw WasmDecodeError.invalidMagic }
        let magic = try reader.readBytes(4)
        guard magic == [0x00, 0x61, 0x73, 0x6D] else {
            throw WasmDecodeError.invalidMagic
        }
        let version = try reader.readUInt32LE()
        guard version == 1 else {
            throw WasmDecodeError.unsupportedVersion(version)
        }

        var module = WasmModule()
        while reader.remaining > 0 {
            let sectionID = try reader.readByte()
            let sectionSize = Int(try reader.readULEB128())
            let sectionBytes = try reader.readBytes(sectionSize)
            var sec = WasmBinaryReader(bytes: sectionBytes)

            switch sectionID {
            case 0:
                // Custom section (debug/name metadata); safely skipped.
                break
            case 1:
                module.types = try readVector(&sec) { r in
                    let form = try r.readByte()
                    guard form == 0x60 else {
                        throw WasmDecodeError.malformedSection(1, "expected functype 0x60")
                    }
                    let params = try readVector(&r) { try readValueType(&$0) }
                    let results = try readVector(&r) { try readValueType(&$0) }
                    return WasmFuncType(params: params, results: results)
                }
            case 2:
                module.imports = try readVector(&sec) { r in
                    let mod = try readName(&r)
                    let name = try readName(&r)
                    let kindByte = try r.readByte()
                    let kind: WasmImport.Kind
                    switch kindByte {
                    case 0x00:
                        kind = .funcType(try r.readULEB128())
                    case 0x01:
                        let elem = try readValueType(&r)
                        kind = .table(elem, try readLimits(&r))
                    case 0x02:
                        kind = .memory(try readLimits(&r))
                    case 0x03:
                        let vtype = try readValueType(&r)
                        let mut = (try r.readByte()) != 0
                        kind = .global(vtype, mutable: mut)
                    default:
                        throw WasmDecodeError.malformedSection(2, "unknown import kind \(kindByte)")
                    }
                    return WasmImport(module: mod, name: name, kind: kind)
                }
            case 3:
                module.functionTypeIndices = try readVector(&sec) { try $0.readULEB128() }
            case 4:
                module.tables = try readVector(&sec) { r in
                    _ = try readValueType(&r)
                    return try readLimits(&r)
                }
            case 5:
                module.memories = try readVector(&sec) { try readLimits(&$0) }
            case 6:
                module.globals = try readVector(&sec) { r in
                    let type = try readValueType(&r)
                    let mutable = (try r.readByte()) != 0
                    let initVal = try readConstExpr(&r)
                    return WasmGlobalDef(type: type, mutable: mutable, initValue: initVal)
                }
            case 7:
                module.exports = try readVector(&sec) { r in
                    let name = try readName(&r)
                    let kindByte = try r.readByte()
                    guard let kind = WasmExport.Kind(rawValue: kindByte) else {
                        throw WasmDecodeError.malformedSection(7, "unknown export kind \(kindByte)")
                    }
                    let index = try r.readULEB128()
                    return WasmExport(name: name, kind: kind, index: index)
                }
            case 8:
                module.startFunctionIndex = try sec.readULEB128()
            case 9:
                module.elements = try readVector(&sec) { r in
                    let flags = try r.readULEB128()
                    if flags == 0 {
                        let offset = Int(try readConstExpr(&r).asI32)
                        let indices = try readVector(&r) { try $0.readULEB128() }
                        return WasmElementSegment(tableIndex: 0, offset: offset, funcIndices: indices)
                    }
                    throw WasmDecodeError.malformedSection(9, "unsupported element flags \(flags)")
                }
            case 10:
                module.codes = try readVector(&sec) { r in
                    let bodySize = Int(try r.readULEB128())
                    var bodyReader = WasmBinaryReader(bytes: try r.readBytes(bodySize))
                    let localDeclCount = Int(try bodyReader.readULEB128())
                    var locals: [WasmValueType] = []
                    for _ in 0..<localDeclCount {
                        let count = Int(try bodyReader.readULEB128())
                        let vtype = try readValueType(&bodyReader)
                        locals.append(contentsOf: repeatElement(vtype, count: count))
                    }
                    let codeBytes = try bodyReader.readBytes(bodyReader.remaining)
                    return WasmCodeBody(locals: locals, code: codeBytes)
                }
            case 11:
                module.dataSegments = try readVector(&sec) { r in
                    let mode = try r.readULEB128()
                    switch mode {
                    case 0:
                        let offset = Int(try readConstExpr(&r).asI32)
                        let len = Int(try r.readULEB128())
                        return WasmDataSegment(memoryIndex: 0, offset: offset, bytes: try r.readBytes(len), passive: false)
                    case 1:
                        let len = Int(try r.readULEB128())
                        return WasmDataSegment(memoryIndex: 0, offset: 0, bytes: try r.readBytes(len), passive: true)
                    case 2:
                        let memIdx = try r.readULEB128()
                        let offset = Int(try readConstExpr(&r).asI32)
                        let len = Int(try r.readULEB128())
                        return WasmDataSegment(memoryIndex: memIdx, offset: offset, bytes: try r.readBytes(len), passive: false)
                    default:
                        throw WasmDecodeError.malformedSection(11, "unknown data segment mode \(mode)")
                    }
                }
            case 12:
                // DataCount section; ignored by single-pass decoder.
                break
            default:
                throw WasmDecodeError.malformedSection(sectionID, "unknown section id")
            }
        }
        return module
    }

    private static func readVector<T>(_ reader: inout WasmBinaryReader, _ element: (inout WasmBinaryReader) throws -> T) throws -> [T] {
        let count = Int(try reader.readULEB128())
        var items: [T] = []
        items.reserveCapacity(min(count, 1024))
        for _ in 0..<count {
            items.append(try element(&reader))
        }
        return items
    }

    private static func readName(_ reader: inout WasmBinaryReader) throws -> String {
        let length = Int(try reader.readULEB128())
        let bytes = try reader.readBytes(length)
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func readValueType(_ reader: inout WasmBinaryReader) throws -> WasmValueType {
        let raw = try reader.readByte()
        guard let type = WasmValueType(rawValue: raw) else {
            throw WasmDecodeError.malformedSection(0, "unknown value type 0x\(String(raw, radix: 16))")
        }
        return type
    }

    private static func readLimits(_ reader: inout WasmBinaryReader) throws -> WasmLimits {
        let flag = try reader.readByte()
        let minVal = try reader.readULEB128()
        if flag == 0x01 {
            return WasmLimits(min: minVal, max: try reader.readULEB128())
        }
        return WasmLimits(min: minVal, max: nil)
    }

    private static func readConstExpr(_ reader: inout WasmBinaryReader) throws -> WasmValue {
        let op = try reader.readByte()
        let value: WasmValue
        switch op {
        case 0x41: value = .i32(UInt32(bitPattern: try reader.readSLEB128_32()))
        case 0x42: value = .i64(UInt64(bitPattern: try reader.readSLEB128_64()))
        case 0x43: value = .f32(Float(bitPattern: try reader.readUInt32LE()))
        case 0x44: value = .f64(Double(bitPattern: try reader.readUInt64LE()))
        case 0xD2: value = .i32(try reader.readULEB128()) // ref.func
        case 0xD0: _ = try reader.readByte(); value = .i32(0) // ref.null
        default:
            throw WasmDecodeError.malformedSection(6, "unsupported const expr opcode 0x\(String(op, radix: 16))")
        }
        let end = try reader.readByte()
        guard end == 0x0B else {
            throw WasmDecodeError.malformedSection(6, "expected 0x0B end after const expr")
        }
        return value
    }
}

/// Cursor over a WebAssembly byte slice.
public struct WasmBinaryReader {
    public let bytes: [UInt8]
    public var offset: Int = 0

    public init(bytes: [UInt8]) {
        self.bytes = bytes
    }

    public var remaining: Int { bytes.count - offset }

    public mutating func readByte() throws -> UInt8 {
        guard offset < bytes.count else { throw WasmDecodeError.unexpectedEOF }
        let b = bytes[offset]
        offset += 1
        return b
    }

    public mutating func readBytes(_ count: Int) throws -> [UInt8] {
        guard count >= 0, offset + count <= bytes.count else {
            throw WasmDecodeError.unexpectedEOF
        }
        let slice = Array(bytes[offset..<(offset + count)])
        offset += count
        return slice
    }

    public mutating func readUInt32LE() throws -> UInt32 {
        let b = try readBytes(4)
        return UInt32(b[0]) | (UInt32(b[1]) << 8) | (UInt32(b[2]) << 16) | (UInt32(b[3]) << 24)
    }

    public mutating func readUInt64LE() throws -> UInt64 {
        let b = try readBytes(8)
        var val: UInt64 = 0
        for idx in 0..<8 {
            val |= UInt64(b[idx]) << (UInt64(idx) * 8)
        }
        return val
    }

    public mutating func readULEB128() throws -> UInt32 {
        var result: UInt32 = 0
        var shift: UInt32 = 0
        while true {
            let byte = try readByte()
            result |= UInt32(byte & 0x7F) << shift
            if (byte & 0x80) == 0 { return result }
            shift += 7
            if shift >= 35 { throw WasmDecodeError.malformedLEB128 }
        }
    }

    public mutating func readSLEB128_32() throws -> Int32 {
        var result: Int64 = 0
        var shift: Int64 = 0
        var byte: UInt8 = 0
        repeat {
            byte = try readByte()
            result |= Int64(byte & 0x7F) << shift
            shift += 7
            if shift > 35 { throw WasmDecodeError.malformedLEB128 }
        } while (byte & 0x80) != 0
        if shift < 32, (byte & 0x40) != 0 {
            result |= (~0 << shift)
        }
        return Int32(truncatingIfNeeded: result)
    }

    public mutating func readSLEB128_64() throws -> Int64 {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        var byte: UInt8 = 0
        repeat {
            byte = try readByte()
            result |= UInt64(byte & 0x7F) << shift
            shift += 7
            if shift > 70 { throw WasmDecodeError.malformedLEB128 }
        } while (byte & 0x80) != 0
        if shift < 64, (byte & 0x40) != 0 {
            result |= (~0 << shift)
        }
        return Int64(bitPattern: result)
    }
}
