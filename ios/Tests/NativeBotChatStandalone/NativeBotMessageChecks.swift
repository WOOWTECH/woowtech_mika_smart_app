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
        check(mixed.activity != nil && mixed.hasUnsupportedContent && mixed.attachments.isEmpty, "malformed attachment stays unsupported")
        let files = BotNativeMessage.parse(try row("""
          {"id":"files","role":"bot","kind":"text","attachments":[
            {"kind":"file","path":"/api/attachments/private","mime":"application/pdf","name":"folder/report.pdf","source":"/private/original"},
            {"kind":"audio","path":"/api/attachments/voice","mime":"audio/wav","durationMs":1000,"text":"A spoken note"},
            {"kind":"audio","path":"/api/attachments/other","mime":"audio/example"}]}
          """))!
        check(files.attachments == [.file(name: "report.pdf", reference: "/api/attachments/private"),
                                    .audio(transcript: "A spoken note", reference: "/api/attachments/voice"),
                                    .audio(transcript: nil, reference: "/api/attachments/other")],
              "file and audio display metadata in wire order")
        check(!files.hasUnsupportedContent && files.text.isEmpty && files.permitsAttachmentRequest, "metadata-only bot messages remain visible")
        check(!files.attachments[0].isAudioCandidate && files.attachments[1].isAudioCandidate,
              "only explicit audio or a known audio filename offers playback")
        check(BotNativeMessage.Attachment.file(name: "SOUND.MP3", reference: "p").isAudioCandidate,
              "audio filename recognition is case insensitive")
        let csv = BotNativeMessage.parse(try row("""
          {"id":"csv","role":"bot","kind":"text","attachments":[
            {"kind":"file","path":"synthetic-opaque-reference","mime":"text/csv","name":"中文驗收.csv"}]}
          """))!
        check(csv.permitsAttachmentRequest && csv.attachments.count == 1 && csv.attachments[0].isCSVCandidate,
              "structured CSV attachment offers preview")
        check(csv.attachments == [.file(name: "中文驗收.csv", reference: "synthetic-opaque-reference")] &&
              !csv.attachments[0].audioOnly, "Chinese name and opaque reference stay bound to a non-audio file")
        check(!BotNativeMessage.Attachment.file(name: "report.csv.txt", reference: "p").isCSVCandidate,
              "misleading final extension does not offer CSV preview")
        let partial = BotNativeMessage.parse(try row("""
          {"id":"partial","role":"user","kind":"text","text":"see files","attachments":[
            {"kind":"file","path":"p","mime":"application/pdf","name":"C:\\\\private\\\\safe.pdf"},
            {"kind":"file","path":"p","mime":"application/pdf","name":".."},
            {"kind":"image","path":"p","mime":"image/png"},
            {"kind":"file","mime":"application/pdf","name":"missing-path.pdf"},
            42]}
          """))!
        check(partial.attachments == [.file(name: "safe.pdf", reference: "p")] && partial.hasUnsupportedContent && !partial.permitsAttachmentRequest,
              "valid metadata survives alongside unknown or malformed attachments")
        let unsafeName = BotNativeMessage.parse(try row("""
          {"id":"safe","role":"bot","kind":"text","attachments":[
            {"kind":"file","path":"p","mime":"x","name":"a\\u202E\\u000Ab.pdf"}]}
          """))!
        check(unsafeName.attachments == [.file(name: "ab.pdf", reference: "p")], "control and bidi characters removed from filename")
        let boundedName = BotNativeMessage.parse(["id": "long", "role": "bot", "kind": "text", "attachments": [
            ["kind": "file", "path": "p", "mime": "x", "name": String(repeating: "a", count: 200)]]])!
        check(boundedName.attachments == [.file(name: String(repeating: "a", count: 160), reference: "p")], "filename length bounded")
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
