import Foundation
import Photos
import os

/// Puts files into the iPhone's Photos. Works in the app and in its broadcast extension, whatever app is in front: Apple
/// says that an extension has the privacy permissions of the app it lies in (Platform Security, "Supporting extensions"),
/// though not in so many words that this holds for Photos in a broadcast. So as long as no file has gone in from the
/// extension, a failure there means "not from here", and the app in front gets the file.
final class PhotoLibrary: MediaLibrary {
    private let inExtension: Bool
    private var proven: Bool
    private var misses = 0

    init(inExtension: Bool = false) {
        self.inExtension = inExtension
        proven = !inExtension
    }

    var access: MediaAccess {
        switch PHPhotoLibrary.authorizationStatus(for: .addOnly) {
        case .authorized, .limited: return .ok
        case .notDetermined: return .ask
        default: return .denied
        }
    }

    /// iOS asks once and never again; after that this calls back at once. Not from the extension: it has no screen.
    static func ask(then: @escaping () -> Void) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { _ in then() }
    }

    var cannot: MediaFailure? {
        if !proven, misses >= 2 { return .init(code: .photos, why: "iOS does not let the broadcast save to Photos.") }
        #if os(iOS)
        if inExtension {  // iOS ends a broadcast that uses more than some 50 MB; 0: it does not say
            let left = os_proc_available_memory()
            if left > 0, left < 8 << 20 { return .init(code: .photos, why: "The broadcast has no memory left for it.") }
        }
        #endif
        return nil
    }

    func save(_ file: URL, _ offer: MediaOffer, on queue: DispatchQueue, done: @escaping (MediaFailure?) -> Void) {
        PHPhotoLibrary.shared().performChanges({
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = (offer.name as NSString).lastPathComponent
            options.uniformTypeIdentifier = MediaOffer.types[offer.type]
            options.shouldMoveFile = true  // a video does not need its size twice
            PHAssetCreationRequest.forAsset().addResource(with: offer.isVideo ? .video : .photo, fileURL: file, options: options)
        }, completionHandler: { ok, error in
            queue.async { [self] in
                if ok {
                    proven = true
                    return done(nil)
                }
                misses += 1
                done(failure(error))
            }
        })
    }

    private func failure(_ error: Error?) -> MediaFailure {
        let why = error?.localizedDescription ?? "Photos did not say why."
        switch (error as? PHPhotosError)?.code {
        case .notEnoughSpace: return .init(code: .space, why: why)
        case .accessRestricted, .accessUserDenied: return .init(code: .photos, why: why)
        case .invalidResource, .missingResource, .changeNotSupported, .requestNotSupportedForAsset:
            return .init(code: proven ? .type : .photos, why: why)
        default: return .init(code: proven ? nil : .photos, why: why)
        }
    }
}
