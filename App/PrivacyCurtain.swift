#if os(iOS)
import UIKit

@MainActor
final class PrivacyCurtain {
    private weak var curtain: UIView?

    func setVisible(_ visible: Bool) {
        if !visible {
            curtain?.removeFromSuperview()
            curtain = nil
            return
        }
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
        guard curtain == nil, let window else { return }

        let cover = UIView(frame: window.bounds)
        cover.backgroundColor = .systemBackground
        cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        cover.accessibilityElementsHidden = true

        let shield = UIImageView(image: UIImage(systemName: "lock.shield"))
        shield.tintColor = .label
        shield.contentMode = .scaleAspectFit
        shield.translatesAutoresizingMaskIntoConstraints = false
        cover.addSubview(shield)
        NSLayoutConstraint.activate([
            shield.centerXAnchor.constraint(equalTo: cover.centerXAnchor),
            shield.centerYAnchor.constraint(equalTo: cover.centerYAnchor),
            shield.widthAnchor.constraint(equalToConstant: 40),
            shield.heightAnchor.constraint(equalToConstant: 40)
        ])
        window.addSubview(cover)
        curtain = cover
    }
}
#endif
