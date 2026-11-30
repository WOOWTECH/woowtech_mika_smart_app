import Foundation

@main struct NativeBotMessageChecks {
    static func row(_ json: String) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any]
    }

    static func main() throws {
        var count = 0
        func check(_ condition: @autoclosure () -> Bool, _ name: String) {
            guard condition() else { fatalError(name) }
            count += 1
        }

        let activity = BotNativeMessage.parse(try row("""
          {"id":"a","role":"bot","kind":"activity","tool":{"name":"web_search","label":"Search web","summary":"Find references","ok":true,"output":"results","clipped":true}}
          """))!
        check(activity.activity?.name == "Search web", "server label")
        check(activity.activity?.summary == "Find references", "summary")
        check(activity.activity?.ok == true, "successful step")
        check(activity.activity?.output == "results" && activity.activity?.outputClipped == true, "clipped output")
        check(!activity.hasUnsupportedContent, "known activity")

        let failed = BotNativeMessage.parse(try row("""
          {"id":"b","role":"bot","kind":"activity","tool":{"name":"run","ok":false}}
          """))!
        check(failed.activity?.name == "run" && failed.activity?.ok == false, "failed step")
        let unknown = BotNativeMessage.parse(try row("""
          {"id":"c","role":"bot","kind":"activity","tool":{"name":"run","ok":1,"clipped":"true"}}
          """))!
        check(unknown.activity?.ok == nil && unknown.activity?.outputClipped == false, "only JSON booleans count")
        let waiting = BotNativeMessage.parse(try row("""
          {"id":"d","role":"bot","kind":"activity","tool":{"name":"run"}}
          """))!
        check(waiting.activity?.ok == nil, "missing outcome remains unknown")
        let malformed = BotNativeMessage.parse(try row("""
          {"id":"e","role":"bot","kind":"activity","text":"fallback","tool":{"name":" "}}
          """))!
        check(malformed.text == "fallback" && malformed.activity == nil && malformed.hasUnsupportedContent, "malformed activity fallback")
        let missingName = BotNativeMessage.parse(try row("""
          {"id":"e2","role":"bot","kind":"activity","tool":{"label":"Unnamed"}}
          """))!
        check(missingName.activity == nil && missingName.hasUnsupportedContent, "required name missing")
        let mixed = BotNativeMessage.parse(try row("""
          {"id":"f","role":"bot","kind":"activity","tool":{"name":"run"},"attachments":[{"kind":"audio"}]}
          """))!
        check(mixed.activity != nil && mixed.hasUnsupportedContent, "attachments remain unsupported")
        let badAttachments = BotNativeMessage.parse(try row("""
          {"id":"f2","role":"bot","kind":"text","text":"hello","attachments":{}}
          """))!
        check(badAttachments.hasUnsupportedContent, "malformed attachments remain visible")
        let rich = BotNativeMessage.parse(try row("""
          {"id":"g","role":"bot","kind":"widget","text":"readable fallback"}
          """))!
        check(rich.text == "readable fallback" && rich.hasUnsupportedContent, "unknown card retains fallback text")
        let empty = BotNativeMessage.parse(try row("{\"id\":\"h\",\"role\":\"bot\",\"kind\":\"text\",\"text\":\"\"}"))
        check(empty == nil, "empty text omitted")
        let system = BotNativeMessage.parse(try row("{\"id\":\"i\",\"role\":\"system\",\"kind\":\"text\",\"text\":\"x\"}"))
        check(system == nil, "unknown role omitted")
        print("NativeBotMessage: \(count) checks passed")
    }
}
