import CoreGraphics
import Testing
@testable import Edits

@Suite struct CropInteractionTests {
    private let photo = PixelSize(width: 4000, height: 3000)
    private let start = CGRect(x: 1000, y: 750, width: 2000, height: 1500)
    private var straight: GeometryTransform { GeometryTransform(GeometrySettings(), distortion: 0, source: photo) }

    private func drag(_ handle: CropHandle, by offset: CGSize, aspect: Double? = nil, symmetric: Bool = false,
                      in transform: GeometryTransform? = nil) -> CGRect {
        let interaction = CropInteraction(crop: start, handle: handle, start: .zero, aspect: aspect, transform: transform ?? straight)
        return interaction.dragged(to: CGPoint(x: offset.width, y: offset.height), symmetric: symmetric)
    }

    @Test func edgesMoveAlone() {
        #expect(drag(.right, by: CGSize(width: 100, height: 40)) == CGRect(x: 1000, y: 750, width: 2100, height: 1500))
        #expect(drag(.top, by: CGSize(width: 9, height: -50)) == CGRect(x: 1000, y: 700, width: 2000, height: 1550))
    }

    @Test func optionKeepsTheCenter() {
        let rect = drag(.bottomRight, by: CGSize(width: 100, height: 50), symmetric: true)
        #expect(rect == CGRect(x: 900, y: 700, width: 2200, height: 1600))
    }

    @Test func movingStopsAtThePhotosEdgeAndSlidesAlongIt() {
        let rect = drag(.inside, by: CGSize(width: 5000, height: 100))
        #expect(abs(rect.maxX - 4000) < 1 && abs(rect.minY - 850) < 1 && rect.size == start.size)
    }

    @Test func dragKeepsAspectAndStaysInside() {
        var geometry = GeometrySettings()
        geometry.angle = 8
        let turned = GeometryTransform(geometry, distortion: 0, source: photo)
        for handle in CropHandle.allCases where handle != .inside {
            for transform in [straight, turned] {
                let rect = drag(handle, by: CGSize(width: 3000, height: 3000), aspect: 1.5, in: transform)
                #expect(abs(rect.width / rect.height - 1.5) < 0.0075, "\(handle)")
                #expect(transform.contains(rect), "\(handle)")
            }
        }
    }

    @Test func draggingAnEdgePastTheOtherKeepsASmallCrop() {
        let rect = drag(.right, by: CGSize(width: -9000, height: 0))
        #expect(rect.width >= CropInteraction.minimumSide && rect.minX == 1000)
        let corner = drag(.topLeft, by: CGSize(width: 9000, height: 9000), aspect: 0.5)
        #expect(corner.width >= 1 && corner.height >= 1 && abs(corner.width / corner.height - 0.5) < 0.01)
    }

    @Test func customRatiosAcceptPositiveNumbersAndRejectInvalidInput() {
        #expect(CropAspect("9:20") == .ratio(width: 9, height: 20))
        #expect(CropAspect(" 2.5 : 1 ") == .ratio(width: 2.5, height: 1))
        #expect(CropAspect("2,5:1") == .ratio(width: 2.5, height: 1))
        for text in ["", "9", ":20", "9:", "9:20:1", "Free", "0:20", "9:0", "-9:20", "nan:1", "1:inf", "1e308:1e-308", "1:1001"] {
            #expect(CropAspect(text) == nil, "\(text) must not be a crop ratio")
        }
    }
}
