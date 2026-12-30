import Foundation
import UIKit
import ImageIO
import UniformTypeIdentifiers
import AVFoundation
import CoreMedia
import CoreVideo
import Photos

// MARK: - 配置

struct LivePhotoSettings {
    var overlayText: String = ""
    var subtitle: String = ""
    var textPosition: TextPosition = .bottom
    var fontSize: CGFloat = 56
    var textColor: UIColor = .white
    var shadowEnabled: Bool = true
    var motion: MotionType = .zoomIn
    var duration: Double = 2.5
    var fps: Int32 = 30
    var outputWidth: Int = 1080   // 竖图 1080x1440 (3:4)，横向自动适配
    var quality: Float = 0.92

    enum TextPosition: String, CaseIterable, Identifiable {
        case top = "顶部"
        case center = "居中"
        case bottom = "底部"
        var id: String { rawValue }
    }

    enum MotionType: String, CaseIterable, Identifiable {
        case zoomIn = "缓慢推近"
        case zoomOut = "缓慢拉远"
        case panLeft = "向左平移"
        case panRight = "向右平移"
        case gentleSway = "轻微晃动"
        var id: String { rawValue }
    }
}

enum LivePhotoError: LocalizedError {
    case imageRenderFailed
    case heicEncodeFailed
    case writerFailed(String)
    case photoLibraryDenied
    case saveFailed(String)

    var errorDescription: String? {
        switch self {
        case .imageRenderFailed: return "图片渲染失败"
        case .heicEncodeFailed: return "HEIC 编码失败"
        case .writerFailed(let m): return "视频生成失败：\(m)"
        case .photoLibraryDenied: return "没有相册写入权限，请在「设置」中允许"
        case .saveFailed(let m): return "保存到相册失败：\(m)"
        }
    }
}

// MARK: - 引擎

final class LivePhotoEngine {

    /// 批量把静态图转成原生 Live Photo 存进相册
    func convert(images: [UIImage], settings: LivePhotoSettings,
                 progress: @escaping (Int, Int, String) -> Void) async throws {
        guard PHPhotoLibrary.authorizationStatus(for: .addOnly) == .authorized ||
              PHPhotoLibrary.authorizationStatus(for: .addOnly) == .limited else {
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard status == .authorized || status == .limited else { throw LivePhotoError.photoLibraryDenied }
        }

        let total = images.count
        for (index, image) in images.enumerated() {
            let number = index + 1
            progress(number, total, "第 \(number)/\(total) 张：加字渲染")
            let still = try renderStill(image: image, settings: settings)
            let identifier = UUID().uuidString

            progress(number, total, "第 \(number)/\(total) 张：编码 HEIC")
            let heicData = try encodeHEIC(still, identifier: identifier, quality: settings.quality)

            progress(number, total, "第 \(number)/\(total) 张：生成动效视频")
            let movieURL = try await makeMotionMovie(
                from: still, identifier: identifier, settings: settings
            )
            defer { try? FileManager.default.removeItem(at: movieURL) }

            progress(number, total, "第 \(number)/\(total) 张：配对存入相册")
            try await saveLivePhoto(heicData: heicData, movieURL: movieURL)
        }
        progress(total, total, "完成，共 \(total) 张实况图已存入相册")
    }

    // MARK: 1. 加字 + 统一画幅

    private func renderStill(image: UIImage, settings: LivePhotoSettings) throws -> UIImage {
        guard let cg = image.cgImage else { throw LivePhotoError.imageRenderFailed }
        let srcW = CGFloat(cg.width)
        let srcH = CGFloat(cg.height)
        guard srcW > 0, srcH > 0 else { throw LivePhotoError.imageRenderFailed }

        // 统一成 3:4 竖版；原图更宽则按高度裁切居中
        let outW = CGFloat(settings.outputWidth)
        let outH = outW * 4.0 / 3.0
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: outW, height: outH), format: format)

        return renderer.image { ctx in
            UIColor.black.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: outW, height: outH))

            let scale = max(outW / srcW, outH / srcH)
            let drawW = srcW * scale
            let drawH = srcH * scale
            let drawX = (outW - drawW) / 2
            let drawY = (outH - drawH) / 2
            image.draw(in: CGRect(x: drawX, y: drawY, width: drawW, height: drawH))

            // 叠加文字
            let title = settings.overlayText.trimmingCharacters(in: .whitespacesAndNewlines)
            let sub = settings.subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty || !sub.isEmpty else { return }

            let pad: CGFloat = 48
            let titleFont = UIFont.systemFont(ofSize: settings.fontSize, weight: .heavy)
            let subFont = UIFont.systemFont(ofSize: settings.fontSize * 0.55, weight: .semibold)
            let lineGap: CGFloat = 12
            let titleH = title.isEmpty ? 0 : (title as NSString).boundingRect(
                with: CGSize(width: outW - pad * 2, height: outH),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: titleFont], context: nil).height
            let subH = sub.isEmpty ? 0 : (sub as NSString).boundingRect(
                with: CGSize(width: outW - pad * 2, height: outH),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: subFont], context: nil).height
            let blockH = titleH + (title.isEmpty || sub.isEmpty ? 0 : lineGap) + subH

            let blockY: CGFloat
            switch settings.textPosition {
            case .top:    blockY = pad + 20
            case .center: blockY = (outH - blockH) / 2
            case .bottom: blockY = outH - pad - 40 - blockH
            }

            let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                      colors: [UIColor.clear.cgColor, UIColor(white: 0, alpha: 0.55).cgColor] as CFArray,
                                      locations: [0, 1])!
            switch settings.textPosition {
            case .top:
                let bandH = blockY + blockH + pad
                ctx.cgContext.drawLinearGradient(gradient,
                    start: CGPoint(x: 0, y: bandH), end: CGPoint(x: 0, y: 0), options: [])
            case .bottom:
                let bandTop = blockY - pad
                ctx.cgContext.drawLinearGradient(gradient,
                    start: CGPoint(x: 0, y: bandTop), end: CGPoint(x: 0, y: outH), options: [])
            case .center:
                let bandTop = blockY - pad
                ctx.cgContext.setFillColor(UIColor(white: 0, alpha: 0.35).cgColor)
                ctx.cgContext.fill(CGRect(x: 0, y: bandTop, width: outW, height: blockH + pad * 2))
            }

            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            paragraph.lineBreakMode = .byWordWrapping

            var y = blockY
            if !title.isEmpty {
                var attrs: [NSAttributedString.Key: Any] = [
                    .font: titleFont, .foregroundColor: settings.textColor,
                    .paragraphStyle: paragraph
                ]
                if settings.shadowEnabled {
                    let s = NSShadow()
                    s.shadowColor = UIColor(white: 0, alpha: 0.6)
                    s.shadowOffset = CGSize(width: 0, height: 3)
                    s.shadowBlurRadius = 8
                    attrs[.shadow] = s
                }
                let rect = CGRect(x: pad, y: y, width: outW - pad * 2, height: titleH + 20)
                (title as NSString).draw(in: rect, withAttributes: attrs)
                y += titleH + lineGap
            }
            if !sub.isEmpty {
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: subFont, .foregroundColor: settings.textColor.withAlphaComponent(0.95),
                    .paragraphStyle: paragraph
                ]
                let rect = CGRect(x: pad, y: y, width: outW - pad * 2, height: subH + 20)
                (sub as NSString).draw(in: rect, withAttributes: attrs)
            }
        }
    }

    // MARK: 2. HEIC 静态图（带 Apple MakerNote ContentIdentifier）

    private func encodeHEIC(_ image: UIImage, identifier: String, quality: Float) throws -> Data {
        guard let cg = image.cgImage else { throw LivePhotoError.heicEncodeFailed }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData,
                                                          UTType.heic.identifier as CFString, 1, nil) else {
            throw LivePhotoError.heicEncodeFailed
        }
        var metadata: [String: Any] = [:]
        metadata[kCGImagePropertyMakerAppleDictionary as String] = ["17": identifier]
        metadata[kCGImagePropertyOrientation as String] = 1
        let options: [String: Any] = [
            kCGImageDestinationLossyCompressionQuality as String: quality,
            kCGImageDestinationMetadata as String: metadata
        ]
        CGImageDestinationAddImage(dest, cg, options as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw LivePhotoError.heicEncodeFailed }
        return data as Data
    }

    // MARK: 3. 动效 MOV（带 content.identifier + still-image-time）

    private func makeMotionMovie(from image: UIImage, identifier: String,
                                 settings: LivePhotoSettings) async throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("lp-\(UUID().uuidString).mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)

        let width = settings.outputWidth
        let height = Int(CGFloat(width) * 4.0 / 3.0)
        let fps = settings.fps
        let totalFrames = Int(Double(fps) * settings.duration)

        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 6_000_000,
                AVVideoExpectedSourceFrameRateKey: fps
            ]
        ]
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = false
        let bufferAttrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput, sourcePixelBufferAttributes: bufferAttrs)
        guard writer.canAdd(videoInput) else { throw LivePhotoError.writerFailed("无法添加视频轨") }
        writer.add(videoInput)

        // Live Photo 必备：配对 UUID（QuickTime 元数据 mdta）
        let contentID = AVMutableMetadataItem()
        contentID.key = "com.apple.quicktime.content.identifier" as (NSCopying & NSObjectProtocol)?
        contentID.keySpace = AVMetadataKeySpace(rawValue: "mdta")
        contentID.value = identifier as (NSCopying & NSObjectProtocol)?
        contentID.dataType = "com.apple.metadata.datatype.UTF-8"
        writer.metadata = [contentID]

        // Live Photo 必备：still-image-time 定时元数据轨（int8，0）
        let spec: NSDictionary = [
            kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier as NSString:
                "mdta/com.apple.quicktime.still-image-time",
            kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType as NSString:
                "com.apple.metadata.datatype.int8"
        ]
        var metaDesc: CMMetadataFormatDescription?
        let status = CMMetadataFormatDescriptionCreateWithMetadataSpecifications(
            kCFAllocatorDefault, kCMMetadataFormatType_Boxed, [spec] as CFArray, &metaDesc)
        guard status == noErr, let desc = metaDesc else {
            throw LivePhotoError.writerFailed("无法创建元数据轨 (\(status))")
        }
        let metadataInput = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil,
                                               sourceFormatHint: desc)
        metadataInput.expectsMediaDataInRealTime = false
        let metaAdaptor = AVAssetWriterInputMetadataAdaptor(assetWriterInput: metadataInput)
        guard writer.canAdd(metadataInput) else { throw LivePhotoError.writerFailed("无法添加元数据轨") }
        writer.add(metadataInput)

        guard writer.startWriting() else { throw LivePhotoError.writerFailed(writer.error?.localizedDescription ?? "启动失败") }
        writer.startSession(atSourceTime: .zero)

        let stillItem = AVMutableMetadataItem()
        stillItem.key = "com.apple.quicktime.still-image-time" as (NSCopying & NSObjectProtocol)?
        stillItem.keySpace = AVMetadataKeySpace(rawValue: "mdta")
        stillItem.value = NSNumber(value: Int8(0))
        stillItem.dataType = "com.apple.metadata.datatype.int8"
        let stillTime = CMTime(value: Int64(totalFrames / 2), timescale: fps)
        let group = AVMutableTimedMetadataGroup(
            items: [stillItem],
            timeRange: CMTimeRange(start: stillTime, duration: CMTime(value: 1, timescale: fps)))
        guard metaAdaptor.append(group) else {
            throw LivePhotoError.writerFailed("无法写入 still-image-time 元数据")
        }
        metadataInput.markAsFinished()

        let cgImage = image.cgImage
        for frame in 0..<totalFrames {
            while !videoInput.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 5_000_000)
                if writer.status == .failed { throw LivePhotoError.writerFailed(writer.error?.localizedDescription ?? "写入失败") }
            }
            guard let pool = adaptor.pixelBufferPool,
                  let buffer = createPixelBuffer(from: pool, cgImage: cgImage,
                                                 frame: frame, total: totalFrames,
                                                 width: width, height: height,
                                                 settings: settings) else {
                throw LivePhotoError.writerFailed("帧缓冲分配失败")
            }
            let time = CMTime(value: Int64(frame), timescale: fps)
            if !adaptor.append(buffer, withPresentationTime: time) {
                throw LivePhotoError.writerFailed(writer.error?.localizedDescription ?? "追加帧失败")
            }
        }
        videoInput.markAsFinished()
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            writer.finishWriting { cont.resume() }
        }
        guard writer.status == .completed else {
            throw LivePhotoError.writerFailed(writer.error?.localizedDescription ?? "封装失败")
        }
        return url
    }

    /// 按动效参数把一张 CGImage 绘到指定帧的 CVPixelBuffer
    private func createPixelBuffer(from pool: CVPixelBufferPool, cgImage: CGImage?,
                                   frame: Int, total: Int, width: Int, height: Int,
                                   settings: LivePhotoSettings) -> CVPixelBuffer? {
        var pixel: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixel) == kCVReturnSuccess,
              let buffer = pixel, let cg = cgImage else { return nil }

        CVPixelBufferLockBaseAddress(buffer, [])
        let base = CVPixelBufferGetBaseAddress(buffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        let space = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let ctx = CGContext(data: base, width: width, height: height,
                            bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                            space: space, bitmapInfo: bitmapInfo)
        ctx?.interpolationQuality = .high
        let p = CGFloat(frame) / CGFloat(max(total - 1, 1))
        let eased = p * p * (3 - 2 * p)  // smoothstep

        var scale: CGFloat = 1.03
        var tx: CGFloat = 0
        var ty: CGFloat = 0
        switch settings.motion {
        case .zoomIn:    scale = 1.02 + 0.10 * eased
        case .zoomOut:   scale = 1.12 - 0.10 * eased
        case .panLeft:   scale = 1.10; tx = -0.06 * eased
        case .panRight:  scale = 1.10; tx =  0.06 * eased
        case .gentleSway:
            scale = 1.08
            tx = sin(p * .pi * 2) * 0.025
            ty = cos(p * .pi * 2) * 0.015
        }

        let drawW = CGFloat(width) * scale
        let drawH = CGFloat(height) * scale
        let drawX = (CGFloat(width) - drawW) / 2 + tx * CGFloat(width)
        let drawY = (CGFloat(height) - drawH) / 2 + ty * CGFloat(height)
        ctx?.draw(cg, in: CGRect(x: drawX, y: drawY, width: drawW, height: drawH))
        CVPixelBufferUnlockBaseAddress(buffer, [])
        return buffer
    }

    // MARK: 4. 配对保存为原生 Live Photo

    private func saveLivePhoto(heicData: Data, movieURL: URL) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            PHPhotoLibrary.shared().performChanges({
                let req = PHAssetCreationRequest.forAsset()
                req.addResource(with: .photo, data: heicData, options: nil)
                let opts = PHAssetResourceCreationOptions()
                opts.shouldMoveFile = false
                req.addResource(with: .pairedVideo, fileURL: movieURL, options: opts)
            }) { success, error in
                if success { cont.resume() }
                else { cont.resume(throwing: LivePhotoError.saveFailed(error?.localizedDescription ?? "未知错误")) }
            }
        }
    }
}
