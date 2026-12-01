import Foundation

// Synthetic transport fixture compiled alongside the repository's real policy
// and model sources; this is not the app's WebKit bridge or session projector.
@main struct WorkspacePolicyProbe {
    static func main() {
        while let line = readLine() {
            let response: [String: Any]
            do {
                guard let input = line.data(using: .utf8),
                      let object = try JSONSerialization.jsonObject(with: input) as? [String: Any],
                      let method = object["method"] as? String,
                      let path = object["path"] as? String,
                      let headers = object["headers"] as? [String: String]
                else { throw NativeWorkspacePolicyError.invalidRequest }
                let encoded = object["bodyBase64"] as? String
                let body: Data?
                if let encoded {
                    guard let decoded = Data(base64Encoded: encoded) else { throw NativeWorkspacePolicyError.invalidRequest }
                    body = decoded
                } else { body = nil }
                let contentType = headers.first { $0.key.lowercased() == "content-type" }?.value
                let route = try NativeWorkspaceRoutePolicy.approve(operation: "request", method: method, target: path,
                                                                    contentType: contentType, policy: NativeWorkspaceRoutePolicy.identifier)
                _ = try NativeWorkspaceRoutePolicy.requestHeaders(headers, body: body, route: route)
                // This explicit rejection/projection is the test harness's model of
                // the missing adapter, not an implementation in the real policy.
                if route.requiresNativeSessionProjection && object["attemptRawSession"] as? Bool == true {
                    throw NativeWorkspacePolicyError.invalidRequest
                }
                let syntheticRawSession: [String: Any] = ["authenticated": true, "token": "SYNTHETIC_RAW_SESSION_SECRET"]
                let payload: [String: Any] = route.requiresNativeSessionProjection
                    ? ["authenticated": syntheticRawSession["authenticated"] as! Bool]
                    : ["ok": true]
                let encodedResult = try JSONSerialization.data(withJSONObject: payload).base64EncodedString()
                response = ["ok": true, "projectionRequired": route.requiresNativeSessionProjection,
                            "bodyBase64": encodedResult, "observedBodyBase64": encoded.map { $0 as Any } ?? NSNull()]
            } catch let error as NativeWorkspacePolicyError {
                response = ["ok": false, "error": error.rawValue]
            } catch {
                response = ["ok": false, "error": "HARNESS_ERROR"]
            }
            if let data = try? JSONSerialization.data(withJSONObject: response),
               let text = String(data: data, encoding: .utf8) {
                FileHandle.standardOutput.write(Data((text + "\n").utf8))
            }
        }
    }
}
