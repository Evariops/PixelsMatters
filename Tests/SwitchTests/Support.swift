@testable import Switch

func window(
    _ id: WindowID, width: Float = 1600, height: Float = 1000, onScreen: Bool = true,
    hidden: Bool = false, otherSpace: Bool = false
) -> WindowDescriptor {
    WindowDescriptor(
        id: id, pid: ProcessID(id), appName: "App \(id)", title: "Window \(id)",
        frame: Rect(x: 0, y: 0, width: width, height: height), isOnScreen: onScreen,
        isHidden: hidden, isOnOtherSpace: otherSpace)
}

func snapshot(_ windows: [WindowDescriptor], front: WindowID? = nil) -> WindowSnapshot {
    WindowSnapshot(
        windows: windows, allIDs: Set(windows.map(\.id)), front: front ?? windows.first?.id)
}

func entry(
    _ id: WindowID, pid: ProcessID = 100, layer: Int = 0, width: Float = 800,
    height: Float = 600, onScreen: Bool = true, title: String? = "Title", alpha: Double = 1,
    otherSpace: Bool = false
) -> CGWindowInfo {
    CGWindowInfo(
        windowID: id, pid: pid, layer: layer,
        bounds: Rect(x: 0, y: 0, width: width, height: height),
        isOnScreen: onScreen, ownerName: "Owner", title: title, alpha: alpha,
        isOnOtherSpace: otherSpace)
}

let screen = Rect(x: 0, y: 0, width: 1600, height: 1000)

func near(_ a: Float, _ b: Float, _ tolerance: Float = 1) -> Bool { abs(a - b) <= tolerance }

/// A BGRA frame for `FrameSignature`: gray at `level`, opaque, with rectangles painted on it.
struct TestFrame {
    let width: Int
    let height: Int
    private var bytes: [UInt8]

    init(width: Int = 640, height: Int = 640, level: UInt8 = 128) {
        self.width = width
        self.height = height
        bytes = [UInt8](repeating: level, count: width * height * 4)
        for index in stride(from: 3, to: bytes.count, by: 4) { bytes[index] = 255 }
    }

    /// The same frame, `x` × `y` painted at `level`.
    func painting(x: Range<Int>, y: Range<Int>, level: UInt8) -> TestFrame {
        var frame = self
        for row in y {
            for column in x {
                let pixel = (row * width + column) * 4
                frame.bytes[pixel] = level
                frame.bytes[pixel + 1] = level
                frame.bytes[pixel + 2] = level
            }
        }
        return frame
    }

    var signature: FrameSignature {
        bytes.withUnsafeBytes { buffer in
            FrameSignature(
                bgra: buffer.baseAddress!, width: width, height: height, rowBytes: width * 4)
        }
    }
}
