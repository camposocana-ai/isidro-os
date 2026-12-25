import Accelerate
import CoreGraphics
import CoreVideo

/// ReplayKit frame (NV12 or BGRA pixel buffer, full screen pixels) → a smaller RGB CGImage, with Accelerate.
/// Scaling the Y and CbCr planes first keeps the big full-size RGB copy (15 MB on a Pro Max) out of memory.
enum PixelConvert {
    private static var info: [Bool: vImage_YpCbCrToARGB] = [:]

    static func formatName(_ f: OSType) -> String {
        switch f {
        case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange: return "420f"
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange: return "420v"
        case kCVPixelFormatType_32BGRA: return "BGRA"
        default:
            let c = [24, 16, 8, 0].map { Character(UnicodeScalar(UInt8((f >> $0) & 0xff))) }
            return String(c)
        }
    }

    private static func conversion(full: Bool) -> vImage_YpCbCrToARGB? {
        if let i = info[full] { return i }
        var range = full
            ? vImage_YpCbCrPixelRange(Yp_bias: 0, CbCr_bias: 128, YpRangeMax: 255, CbCrRangeMax: 255, YpMax: 255, YpMin: 0, CbCrMax: 255, CbCrMin: 0)
            : vImage_YpCbCrPixelRange(Yp_bias: 16, CbCr_bias: 128, YpRangeMax: 235, CbCrRangeMax: 240, YpMax: 235, YpMin: 16, CbCrMax: 240, CbCrMin: 16)
        var out = vImage_YpCbCrToARGB()
        guard vImageConvert_YpCbCrToARGB_GenerateConversion(kvImage_YpCbCrToARGBMatrix_ITU_R_709_2, &range, &out,
                                                            kvImage420Yp8_CbCr8, kvImageARGB8888, vImage_Flags(kvImageNoFlags)) == kvImageNoError
        else { return nil }
        info[full] = out
        return out
    }

    /// Turn a frame upright. `o` = ReplayKit's RPVideoSampleOrientationKey (EXIF numbering): 6 = turn 90° clockwise,
    /// 8 = 90° counter-clockwise, 3 = 180°. Dec 19 2026: the unfolded test iPhone sends 1080x1536 frames with Clash
    /// lying on its side.
    static func upright(_ img: CGImage, _ o: UInt32) -> CGImage? {
        guard o == 6 || o == 8 || o == 3 else { return img }
        let turn = o != 3, W = turn ? img.height : img.width, H = turn ? img.width : img.height
        guard let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return nil }
        // CoreGraphics' origin is bottom-left: these turn the picture the way EXIF says it should be shown
        switch o {
        case 6: ctx.translateBy(x: 0, y: CGFloat(H)); ctx.rotate(by: -.pi / 2)
        case 8: ctx.translateBy(x: CGFloat(W), y: 0); ctx.rotate(by: .pi / 2)
        default: ctx.translateBy(x: CGFloat(W), y: CGFloat(H)); ctx.rotate(by: .pi)
        }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        return ctx.makeImage()
    }

    /// `width` = the output width in pixels (height keeps the frame's shape).
    static func image(_ pb: CVPixelBuffer, width: Int) -> CGImage? {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let fmt = CVPixelBufferGetPixelFormatType(pb)
        let W = CVPixelBufferGetWidth(pb), H = CVPixelBufferGetHeight(pb)
        let dw = min(width, W) & ~1, dh = (Int(Double(H) * Double(dw) / Double(W))) & ~1
        guard dw > 0, dh > 0 else { return nil }

        switch fmt {
        case kCVPixelFormatType_32BGRA:
            guard let ctx = CGContext(data: nil, width: dw, height: dh, bitsPerComponent: 8, bytesPerRow: dw * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                  let base = CVPixelBufferGetBaseAddress(pb), let out = ctx.data else { return nil }
            var src = vImage_Buffer(data: base, height: vImagePixelCount(H), width: vImagePixelCount(W), rowBytes: CVPixelBufferGetBytesPerRow(pb))
            var dst = vImage_Buffer(data: out, height: vImagePixelCount(dh), width: vImagePixelCount(dw), rowBytes: dw * 4)
            guard vImageScale_ARGB8888(&src, &dst, nil, vImage_Flags(kvImageNoFlags)) == kvImageNoError else { return nil }
            return ctx.makeImage()

        case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange:
            guard var conv = conversion(full: fmt == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange),
                  let yBase = CVPixelBufferGetBaseAddressOfPlane(pb, 0), let cBase = CVPixelBufferGetBaseAddressOfPlane(pb, 1),
                  let ctx = CGContext(data: nil, width: dw, height: dh, bitsPerComponent: 8, bytesPerRow: dw * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
                  let out = ctx.data else { return nil }
            var y = vImage_Buffer(data: yBase, height: vImagePixelCount(H), width: vImagePixelCount(W),
                                  rowBytes: CVPixelBufferGetBytesPerRowOfPlane(pb, 0))
            var c = vImage_Buffer(data: cBase, height: vImagePixelCount(H / 2), width: vImagePixelCount(W / 2),
                                  rowBytes: CVPixelBufferGetBytesPerRowOfPlane(pb, 1))
            var ys = vImage_Buffer(), cs = vImage_Buffer()
            defer { free(ys.data); free(cs.data) }
            guard vImageBuffer_Init(&ys, vImagePixelCount(dh), vImagePixelCount(dw), 8, vImage_Flags(kvImageNoFlags)) == kvImageNoError,
                  vImageBuffer_Init(&cs, vImagePixelCount(dh / 2), vImagePixelCount(dw / 2), 16, vImage_Flags(kvImageNoFlags)) == kvImageNoError,
                  vImageScale_Planar8(&y, &ys, nil, vImage_Flags(kvImageNoFlags)) == kvImageNoError,
                  vImageScale_CbCr8(&c, &cs, nil, vImage_Flags(kvImageNoFlags)) == kvImageNoError else { return nil }
            var dst = vImage_Buffer(data: out, height: vImagePixelCount(dh), width: vImagePixelCount(dw), rowBytes: dw * 4)
            let permute: [UInt8] = [0, 1, 2, 3]
            guard vImageConvert_420Yp8_CbCr8ToARGB8888(&ys, &cs, &dst, &conv, permute, 255, vImage_Flags(kvImageNoFlags)) == kvImageNoError
            else { return nil }
            return ctx.makeImage()

        default:
            return nil
        }
    }
}
