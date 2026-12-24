import Foundation

/// The part of JSON Schema the tools use: making it, and checking arguments against it.
enum Schema {
    static func object(_ properties: [String: JSON], required: [String] = [], _ description: String? = nil) -> JSON {
        describe([
            "type": "object", "properties": .object(properties), "required": .array(required.map(JSON.string)),
            "additionalProperties": false,
        ], description)
    }

    static func string(_ description: String? = nil) -> JSON { describe(["type": "string"], description) }
    static func boolean(_ description: String? = nil) -> JSON { describe(["type": "boolean"], description) }

    static func number(_ description: String? = nil, _ range: ClosedRange<Double>? = nil) -> JSON {
        limit(describe(["type": "number"], description), range)
    }

    static func integer(_ description: String? = nil, _ range: ClosedRange<Double>? = nil) -> JSON {
        limit(describe(["type": "integer"], description), range)
    }

    static func choice(_ values: [String], _ description: String? = nil) -> JSON {
        describe(["type": "string", "enum": .array(values.map(JSON.string))], description)
    }

    static func array(_ items: JSON, _ description: String? = nil, minimum: Int = 0, maximum: Int? = nil) -> JSON {
        var schema: JSON = ["type": "array", "items": items]
        if minimum > 0 { schema = schema.merging(["minItems": .number(Double(minimum))]) }
        if let maximum { schema = schema.merging(["maxItems": .number(Double(maximum))]) }
        return describe(schema, description)
    }

    private static func describe(_ schema: JSON, _ description: String?) -> JSON {
        description.map { schema.merging(["description": .string($0)]) } ?? schema
    }

    private static func limit(_ schema: JSON, _ range: ClosedRange<Double>?) -> JSON {
        range.map { schema.merging(["minimum": .number($0.lowerBound), "maximum": .number($0.upperBound)]) } ?? schema
    }

    // MARK: - Checking

    static func check(_ value: JSON, against schema: JSON, at path: String = "") throws {
        let name = path.isEmpty ? "The arguments" : path
        switch schema["type"].string {
        case "object":
            guard let members = value.object else { throw ToolError("\(name) must be an object.") }
            let properties = schema["properties"].object ?? [:]
            for key in members.keys.sorted() {
                guard let property = properties[key] else {
                    throw ToolError("\(member(key, of: path)) isn't known. Use: \(properties.keys.sorted().joined(separator: ", ")).")
                }
                try check(members[key] ?? .null, against: property, at: member(key, of: path))
            }
            for key in schema["required"].array ?? [] {
                guard let key = key.string, members[key] == nil else { continue }
                throw ToolError("\(member(key, of: path)) is required.")
            }
        case "array":
            guard let items = value.array else { throw ToolError("\(name) must be an array.") }
            if let minimum = schema["minItems"].int, items.count < minimum {
                throw ToolError("\(name) needs at least \(minimum) item\(minimum == 1 ? "" : "s").")
            }
            if let maximum = schema["maxItems"].int, items.count > maximum {
                throw ToolError("\(name) can have at most \(maximum) items.")
            }
            for (index, item) in items.enumerated() {
                try check(item, against: schema["items"], at: "\(path)[\(index)]")
            }
        case "string":
            guard let string = value.string else { throw ToolError("\(name) must be a string.") }
            if let choices = schema["enum"].array, !choices.contains(value) {
                throw ToolError("\(name) can't be \"\(string)\". Use: \(choices.compactMap(\.string).joined(separator: ", ")).")
            }
        case "boolean":
            guard value.bool != nil else { throw ToolError("\(name) must be true or false.") }
        case let type:
            guard let number = value.double, number.isFinite else { throw ToolError("\(name) must be a number.") }
            if type == "integer", value.int == nil { throw ToolError("\(name) must be a whole number.") }
            if let minimum = schema["minimum"].double, let maximum = schema["maximum"].double, !(minimum...maximum).contains(number) {
                throw ToolError("\(name) must be from \(JSON.number(minimum).text) to \(JSON.number(maximum).text).")
            }
        }
    }

    private static func member(_ key: String, of path: String) -> String {
        path.isEmpty ? key : "\(path).\(key)"
    }
}
