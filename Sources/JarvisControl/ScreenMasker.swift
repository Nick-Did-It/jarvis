import CoreGraphics
import Foundation
import JarvisCore

public enum ScreenMasker {
  public static func mask(_ image: CGImage, bounds: CGRect, secure: [CGRect]?, app: String) throws
    -> CGImage
  {
    guard !denied(app), secure != nil || heavyApps.contains(app), bounds.width > 0,
      bounds.height > 0
    else { throw ErrorCode.denied }
    let w = image.width
    let h = image.height
    guard
      let context = CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw ErrorCode.invalid }
    context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    let sx = CGFloat(w) / bounds.width
    let sy = CGFloat(h) / bounds.height
    context.setFillColor(gray: 0, alpha: 1)
    context.setShouldAntialias(false)
    for frame in secure ?? [] {
      guard frame.width > 0, frame.height > 0, frame.intersects(bounds), frame.minX.isFinite,
        frame.minY.isFinite
      else { throw ErrorCode.denied }
      let rect = CGRect(
        x: (frame.minX - bounds.minX) * sx, y: (bounds.maxY - frame.maxY) * sy,
        width: frame.width * sx, height: frame.height * sy)
      context.fill(rect.integral)
    }
    guard let result = context.makeImage() else { throw ErrorCode.invalid }
    return result
  }
}
