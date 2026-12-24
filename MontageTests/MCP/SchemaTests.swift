import Foundation
import Testing

struct SchemaTests {
    private let schema = Schema.object([
        "name": Schema.string(), "count": Schema.integer(nil, 1...5), "kind": Schema.choice(["a", "b"]), "on": Schema.boolean(),
        "items": Schema.array(Schema.object(["time": Schema.number()], required: ["time"]), minimum: 1, maximum: 2),
    ], required: ["name"])

    @Test func acceptsWhatFits() throws {
        try Schema.check(["name": "x", "count": 5, "kind": "b", "on": false, "items": [["time": 1.5]]], against: schema)
    }

    @Test(arguments: [
        ([:], "name is required."),
        (["name": 1], "name must be a string."),
        (["name": "x", "count": 6], "count must be from 1 to 5."),
        (["name": "x", "count": 1.5], "count must be a whole number."),
        (["name": "x", "kind": "c"], "kind can't be \"c\". Use: a, b."),
        (["name": "x", "on": 1], "on must be true or false."),
        (["name": "x", "items": []], "items needs at least 1 item."),
        (["name": "x", "items": [["time": 1], [:]]], "items[1].time is required."),
        (["name": "x", "nmae": "y"], "nmae isn't known. Use: count, items, kind, name, on."),
        ("text", "The arguments must be an object."),
    ] as [(JSON, String)])
    func explainsWhatDoesNot(_ arguments: JSON, message: String) {
        #expect(throws: ToolError(message)) { try Schema.check(arguments, against: schema) }
    }

    @Test func jsonKeepsNumbersAndBooleansApart() throws {
        let json = try JSON(data: Data(#"{"a":1,"b":true,"c":0.5,"d":null,"e":[1]}"#.utf8))
        #expect(json == ["a": 1, "b": true, "c": 0.5, "d": .null, "e": [1]])
        #expect(json.text == #"{"a":1,"b":true,"c":0.5,"d":null,"e":[1]}"#)
    }

    @Test func refusesNumbersNoIntegerCanHold() {
        for number in [Double.nan, .infinity, 1e300, -1e300, 9.3e18] {
            #expect(throws: ToolError.self) { try Schema.check(["name": "x", "count": .number(number)], against: schema) }
            #expect(JSON.number(number).int == nil)
        }
        #expect(JSON.number(.nan).text == "null")
    }
}
