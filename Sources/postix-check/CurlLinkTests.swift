import Foundation
import PostixCore

extension Tests {
    /// postix://curl?c=… (Snifix "Open in Postix") carries a curl command that becomes a request in a new tab.
    static func curlLinkTests() {
        let curl = #"curl -X POST 'https://httpbin.org/post?lang=ru' -H 'X-Test: 1' -d '{"a":"Ташкент"}'"#
        let link = CurlLink.url(for: curl)
        check(link?.absoluteString.hasPrefix("postix://curl?c=") == true, "curl link: postix://curl?c=")
        check(link.map { !$0.absoluteString.contains("=") || $0.absoluteString.filter { $0 == "=" }.count == 1 } == true,
              "curl link: base64url without padding")
        let back = link.flatMap(CurlLink.curl(from:))
        check(back == curl, "curl link: decodes to the same curl")
        let spec = back.flatMap { try? RequestSpec(pastedCurl: $0) }
        check(spec?.method == "POST", "curl link: method")
        check(spec?.url.hasPrefix("https://httpbin.org/post") == true, "curl link: URL")
        check(spec?.headers.contains { $0.key == "X-Test" && $0.value == "1" } == true, "curl link: header")
        check(spec?.body.raw.contains("Ташкент") == true, "curl link: body keeps UTF-8")
        check(CurlLink.curl(from: URL(string: "postix://curl?curl=curl%20https://a.test")!) == "curl https://a.test", "curl link: plain curl item")
        check(CurlLink.curl(from: URL(string: "postix://other?c=Y3VybA")!) == nil, "curl link: other hosts ignored")
        check(CurlLink.curl(from: URL(string: "https://curl?c=Y3VybA")!) == nil, "curl link: other schemes ignored")
    }
}
