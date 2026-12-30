import CoreImage
import Foundation

/// 방송 확장과 앱이 폰 안에서 주고받는 꼴: 종류 1바이트 + 길이 4바이트 + 내용
enum Wire {
    static let port: UInt16 = 47_123
    static let headerSize = 5
    enum Kind: UInt8 { case sound = 0, picture = 1 }
    /// 앱이 확장에 보내는 한 바이트. 받을 때마다 화면을 한 장만 보낸다.
    static let pictureRequest = Data([1])

    static func pack(_ kind: Kind, _ body: Data) -> Data {
        var out = Data([kind.rawValue])
        withUnsafeBytes(of: UInt32(body.count).bigEndian) { out.append(contentsOf: $0) }
        out.append(body)
        return out
    }
    static func header(_ d: Data) -> (kind: Kind, size: Int)? {
        let b = [UInt8](d)
        guard b.count == headerSize, let kind = Kind(rawValue: b[0]) else { return nil }
        let size = b[1...].reduce(0) { $0 << 8 | Int($1) }
        return size <= 8_000_000 ? (kind, size) : nil
    }

    /// 확장은 메모리를 50MB밖에 못 쓴다. 줄여서 한 장만 만들고 바로 놓는다.
    static func jpeg(_ pixels: CVPixelBuffer, _ orientation: CGImagePropertyOrientation, _ context: CIContext) -> Data? {
        let image = CIImage(cvPixelBuffer: pixels).oriented(orientation)
        let scale = min(1, 1280 / max(image.extent.width, image.extent.height))
        return context.jpegRepresentation(
            of: image.transformed(by: CGAffineTransform(scaleX: scale, y: scale)),
            colorSpace: CGColorSpaceCreateDeviceRGB(),
            options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.7]
        )
    }
}
