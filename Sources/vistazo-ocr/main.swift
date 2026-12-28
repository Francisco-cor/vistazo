import Darwin
import Foundation
import ImageIO
import PaddleOCR

// Reads the text of a picture with PP-OCRv6 and ends, which gives back all of its memory. It is a
// program of its own because it opens a library that does not come with Vistazo.
//   sandbox-exec -p '(version 1)(allow default)(deny network*)' vistazo-ocr libonnxruntime.dylib model-folder picture
// The answer is a line of JSON: {"text": "…"} or {"error": "…"}

setvbuf(stdout, nil, _IOLBF, 0)
func answer(_ key: String, _ value: String) -> Never {
    print(String(decoding: try! JSONEncoder().encode([key: value]), as: UTF8.self))
    exit(key == "error" ? 1 : 0)
}

let arguments = CommandLine.arguments
guard arguments.count == 4 else { answer("error", "usage: vistazo-ocr library folder picture") }
// Nothing of the capture can leave the Mac, whatever the library does.
guard !hasNetwork() else { answer("error", "The network is not blocked.") }

do {
    guard let source = CGImageSourceCreateWithURL(URL(filePath: arguments[3]) as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { answer("error", "The image could not be prepared.") }
    let ocr = try PaddleOCR(library: URL(filePath: arguments[1]), folder: URL(filePath: arguments[2]))
    answer("text", try ocr.read(image))
} catch { answer("error", error.localizedDescription) }

/// Vistazo starts this program in a sandbox without network. There even this Mac cannot be reached;
/// without it, the answer would be that nobody listens at that port.
func hasNetwork() -> Bool {
    let s = socket(AF_INET, SOCK_STREAM, 0)
    guard s >= 0 else { return false }
    defer { close(s) }
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = UInt16(9).bigEndian
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    let result = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
    }
    return result == 0 || errno != EPERM
}
