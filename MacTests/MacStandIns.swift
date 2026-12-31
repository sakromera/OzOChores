import UIKit
import Vision

// The Mac has no live QR scanner. These stand in for it, so that the rest of the app builds for the unit tests.
@MainActor
class DataScannerViewController: UIViewController {
    enum RecognizedDataType {
        case any
        static func barcode(symbologies: [VNBarcodeSymbology]) -> RecognizedDataType { .any }
    }
    enum ScanningUnavailable: Error { case unsupported }

    static let isSupported = false
    static let isAvailable = false
    weak var delegate: DataScannerViewControllerDelegate?

    init(recognizedDataTypes: Set<RecognizedDataType>) { super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { nil }
    func startScanning() throws { throw ScanningUnavailable.unsupported }
    func stopScanning() {}
}

@MainActor
protocol DataScannerViewControllerDelegate: AnyObject {}

enum RecognizedItem {
    struct Barcode { let payloadStringValue: String? }
    case barcode(Barcode)
}
