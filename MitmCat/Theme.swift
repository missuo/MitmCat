import UIKit

enum CapturePalette {
    static let adaptiveIndigo = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.56, green: 0.58, blue: 1.0, alpha: 1)
            : UIColor.systemIndigo
    }

    static let jsonStringColor = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.45, green: 0.85, blue: 0.55, alpha: 1)
            : UIColor(red: 0.08, green: 0.52, blue: 0.24, alpha: 1)
    }

    static func methodColor(_ method: String) -> UIColor {
        switch method.uppercased() {
        case "GET": return .systemBlue
        case "POST": return .systemGreen
        case "PUT": return .systemOrange
        case "PATCH": return .systemPurple
        case "DELETE": return .systemRed
        case "HEAD", "OPTIONS": return .systemTeal
        case "CONNECT": return adaptiveIndigo
        default: return .secondaryLabel
        }
    }

    static func statusColor(status: Int, hasError: Bool) -> UIColor {
        if status == 0 || (hasError && status < 400) {
            return .systemRed
        }
        switch status {
        case 200..<300: return .systemGreen
        case 300..<400: return .systemBlue
        case 400..<500: return .systemOrange
        case 500..<600: return .systemRed
        default: return .secondaryLabel
        }
    }
}

final class BadgeLabel: UILabel {
    var contentInsets = UIEdgeInsets(top: 2, left: 6, bottom: 2, right: 6)

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        layer.cornerRadius = 5
        layer.cornerCurve = .continuous
        textAlignment = .center
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func drawText(in rect: CGRect) {
        super.drawText(in: rect.inset(by: contentInsets))
    }

    override var intrinsicContentSize: CGSize {
        let size = super.intrinsicContentSize
        return CGSize(
            width: size.width + contentInsets.left + contentInsets.right,
            height: size.height + contentInsets.top + contentInsets.bottom
        )
    }

    func configureMethod(_ method: String) {
        let color = CapturePalette.methodColor(method)
        text = method.uppercased()
        font = .monospacedSystemFont(ofSize: 11, weight: .semibold)
        textColor = color
        backgroundColor = color.withAlphaComponent(0.12)
        contentInsets = UIEdgeInsets(top: 2, left: 6, bottom: 2, right: 6)
        layer.cornerRadius = 5
    }

    func configureStatus(_ status: Int, hasError: Bool) {
        let color = CapturePalette.statusColor(status: status, hasError: hasError)
        text = status > 0 ? "\(status)" : "ERR"
        font = .monospacedSystemFont(ofSize: 12, weight: .semibold)
        textColor = color
        backgroundColor = color.withAlphaComponent(0.12)
        contentInsets = UIEdgeInsets(top: 2, left: 7, bottom: 2, right: 7)
        layer.cornerRadius = 5
    }

    func configureContentType(_ tag: String) {
        text = tag
        font = .monospacedSystemFont(ofSize: 10, weight: .medium)
        textColor = .secondaryLabel
        backgroundColor = .tertiarySystemFill
        contentInsets = UIEdgeInsets(top: 1.5, left: 5, bottom: 1.5, right: 5)
        layer.cornerRadius = 4
    }

    func configureActivePill() {
        text = "进行中"
        font = .systemFont(ofSize: 11, weight: .semibold)
        textColor = .systemGreen
        backgroundColor = UIColor.systemGreen.withAlphaComponent(0.12)
        contentInsets = UIEdgeInsets(top: 2, left: 7, bottom: 2, right: 7)
        layer.cornerRadius = 9
    }
}

// MARK: - Toast Presenter

@MainActor
final class ToastPresenter {
    private weak var hostView: UIView?
    private var toastView: UIVisualEffectView?
    private var dismissWorkItem: DispatchWorkItem?

    init(hostView: UIView) {
        self.hostView = hostView
    }

    func copy(_ text: String, label: String = "已复制") {
        UIPasteboard.general.string = text
        Haptics.selection()
        show(label)
    }

    func show(_ message: String) {
        guard let host = hostView?.window ?? hostView else { return }
        dismissWorkItem?.cancel()
        toastView?.removeFromSuperview()

        let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
        blur.translatesAutoresizingMaskIntoConstraints = false
        blur.layer.cornerRadius = 18
        blur.layer.cornerCurve = .continuous
        blur.clipsToBounds = true
        blur.layer.borderWidth = 0.5
        blur.layer.borderColor = UIColor.label.withAlphaComponent(0.08).cgColor

        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.text = message
        label.font = .preferredFont(forTextStyle: .footnote)
        label.font = .systemFont(ofSize: label.font.pointSize, weight: .medium)
        label.textColor = .label

        blur.contentView.addSubview(label)
        host.addSubview(blur)

        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: blur.contentView.topAnchor, constant: 9),
            label.bottomAnchor.constraint(equalTo: blur.contentView.bottomAnchor, constant: -9),
            label.leadingAnchor.constraint(equalTo: blur.contentView.leadingAnchor, constant: 14),
            label.trailingAnchor.constraint(equalTo: blur.contentView.trailingAnchor, constant: -14),
            blur.centerXAnchor.constraint(equalTo: host.centerXAnchor),
            blur.bottomAnchor.constraint(equalTo: host.safeAreaLayoutGuide.bottomAnchor, constant: -20),
        ])

        blur.alpha = 0
        blur.transform = CGAffineTransform(translationX: 0, y: 12)
        toastView = blur

        UIView.animate(withDuration: 0.2, delay: 0, options: .curveEaseOut) {
            blur.alpha = 1
            blur.transform = .identity
        }

        let work = DispatchWorkItem { [weak self, weak blur] in
            guard let blur else { return }
            UIView.animate(withDuration: 0.2, animations: {
                blur.alpha = 0
                blur.transform = CGAffineTransform(translationX: 0, y: 8)
            }, completion: { _ in
                blur.removeFromSuperview()
                if self?.toastView === blur {
                    self?.toastView = nil
                }
            })
        }
        dismissWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }
}

// MARK: - JSON Syntax Highlighter

enum JSONSyntaxHighlighter {
    static func highlight(_ source: String, fontSize: CGFloat = 12) -> NSAttributedString {
        let font = UIFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        let result = NSMutableAttributedString()
        let chars = Array(source)
        let count = chars.count
        var i = 0

        let keyAttrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: CapturePalette.adaptiveIndigo]
        let strAttrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: CapturePalette.jsonStringColor]
        let numAttrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.systemOrange]
        let kwAttrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.systemPurple]
        let punctAttrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.secondaryLabel]

        while i < count {
            let ch = chars[i]

            if ch == "\"" {
                let start = i
                i += 1
                while i < count {
                    if chars[i] == "\\" && i + 1 < count {
                        i += 2
                        continue
                    }
                    if chars[i] == "\"" {
                        i += 1
                        break
                    }
                    i += 1
                }
                let token = String(chars[start..<i])
                var lookahead = i
                while lookahead < count && (chars[lookahead] == " " || chars[lookahead] == "\t") {
                    lookahead += 1
                }
                let isKey = lookahead < count && chars[lookahead] == ":"
                result.append(NSAttributedString(string: token, attributes: isKey ? keyAttrs : strAttrs))
                continue
            }

            if ch == "-" || ch.isNumber {
                let start = i
                i += 1
                while i < count && (chars[i].isNumber || chars[i] == "." || chars[i] == "e" || chars[i] == "E" || chars[i] == "+" || chars[i] == "-") {
                    i += 1
                }
                result.append(NSAttributedString(string: String(chars[start..<i]), attributes: numAttrs))
                continue
            }

            if ch == "t" || ch == "f" || ch == "n" {
                let remaining = count - i
                if remaining >= 4, String(chars[i..<(i + 4)]) == "true" {
                    result.append(NSAttributedString(string: "true", attributes: kwAttrs))
                    i += 4
                    continue
                }
                if remaining >= 5, String(chars[i..<(i + 5)]) == "false" {
                    result.append(NSAttributedString(string: "false", attributes: kwAttrs))
                    i += 5
                    continue
                }
                if remaining >= 4, String(chars[i..<(i + 4)]) == "null" {
                    result.append(NSAttributedString(string: "null", attributes: kwAttrs))
                    i += 4
                    continue
                }
            }

            let start = i
            i += 1
            while i < count {
                let next = chars[i]
                if next == "\"" || next == "-" || next.isNumber || next == "t" || next == "f" || next == "n" {
                    break
                }
                i += 1
            }
            result.append(NSAttributedString(string: String(chars[start..<i]), attributes: punctAttrs))
        }

        return result
    }
}
