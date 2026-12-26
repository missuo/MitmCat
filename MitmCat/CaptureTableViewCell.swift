import UIKit

final class CaptureTableViewCell: UITableViewCell {
    static let reuseIdentifier = "CaptureTableViewCell"

    private let methodBadge = BadgeLabel()
    private let hostLabel = UILabel()
    private let starImageView = UIImageView()
    private let statusBadge = BadgeLabel()
    private let pathLabel = UILabel()
    private let metaLabel = UILabel()
    private let contentTypeBadge = BadgeLabel()
    private let errorLabel = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        accessoryType = .disclosureIndicator

        hostLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        hostLabel.textColor = .label
        hostLabel.lineBreakMode = .byTruncatingMiddle
        hostLabel.numberOfLines = 1
        hostLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let starConfig = UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        starImageView.image = UIImage(systemName: "star.fill", withConfiguration: starConfig)
        starImageView.tintColor = .systemOrange
        starImageView.contentMode = .scaleAspectFit
        starImageView.setContentHuggingPriority(.required, for: .horizontal)
        starImageView.setContentCompressionResistancePriority(.required, for: .horizontal)

        let topRow = UIStackView(arrangedSubviews: [methodBadge, hostLabel, UIView(), starImageView, statusBadge])
        topRow.axis = .horizontal
        topRow.alignment = .center
        topRow.spacing = 7
        topRow.setCustomSpacing(5, after: starImageView)

        pathLabel.font = .monospacedSystemFont(ofSize: 12.5, weight: .regular)
        pathLabel.textColor = .secondaryLabel
        pathLabel.numberOfLines = 2
        pathLabel.lineBreakMode = .byTruncatingTail

        metaLabel.numberOfLines = 1
        metaLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let bottomRow = UIStackView(arrangedSubviews: [metaLabel, UIView(), contentTypeBadge])
        bottomRow.axis = .horizontal
        bottomRow.alignment = .center
        bottomRow.spacing = 6

        errorLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        errorLabel.textColor = .systemRed
        errorLabel.numberOfLines = 1
        errorLabel.lineBreakMode = .byTruncatingTail

        let rootStack = UIStackView(arrangedSubviews: [topRow, pathLabel, bottomRow, errorLabel])
        rootStack.axis = .vertical
        rootStack.spacing = 5
        rootStack.translatesAutoresizingMaskIntoConstraints = false

        contentView.addSubview(rootStack)
        NSLayoutConstraint.activate([
            rootStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
            rootStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10),
            rootStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            rootStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -12),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(with capture: Capture, isFavorite: Bool = false, showDate: Bool = false) {
        methodBadge.configureMethod(capture.method)
        hostLabel.text = capture.host
        starImageView.isHidden = !isFavorite
        statusBadge.configureStatus(capture.status, hasError: capture.hasError)
        pathLabel.text = capture.path.isEmpty ? "/" : capture.path

        let monoFont = UIFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        let dot = NSAttributedString(
            string: " · ",
            attributes: [.font: UIFont.systemFont(ofSize: 11), .foregroundColor: UIColor.quaternaryLabel]
        )
        let meta = NSMutableAttributedString()
        if !capture.isHTTPS {
            meta.append(NSAttributedString(
                string: capture.scheme.uppercased(),
                attributes: [
                    .font: UIFont.monospacedSystemFont(ofSize: 10, weight: .semibold),
                    .foregroundColor: UIColor.systemOrange,
                ]
            ))
            meta.append(dot)
        }
        meta.append(NSAttributedString(
            string: showDate ? capture.compactDateTime : capture.shortTime,
            attributes: [.font: monoFont, .foregroundColor: UIColor.tertiaryLabel]
        ))
        meta.append(dot)
        meta.append(NSAttributedString(
            string: capture.formattedDuration,
            attributes: [
                .font: monoFont,
                .foregroundColor: capture.durationMs >= 1000 ? UIColor.systemOrange : UIColor.secondaryLabel,
            ]
        ))
        meta.append(dot)
        meta.append(NSAttributedString(
            string: capture.formattedRespSize,
            attributes: [.font: monoFont, .foregroundColor: UIColor.secondaryLabel]
        ))
        metaLabel.attributedText = meta

        if let tag = capture.shortContentType {
            contentTypeBadge.configureContentType(tag)
            contentTypeBadge.isHidden = false
        } else {
            contentTypeBadge.isHidden = true
        }

        if let error = capture.error, !error.isEmpty {
            errorLabel.text = error
            errorLabel.isHidden = false
        } else {
            errorLabel.isHidden = true
        }
    }
}

final class EmptyStateCell: UITableViewCell {
    static let reuseIdentifier = "EmptyStateCell"

    var onResetFilters: (() -> Void)?

    private let titleLabel = UILabel()
    private let messageLabel = UILabel()
    private let resetButton = UIButton(type: .system)

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.textColor = .label
        titleLabel.textAlignment = .center

        messageLabel.font = .preferredFont(forTextStyle: .subheadline)
        messageLabel.textColor = .secondaryLabel
        messageLabel.textAlignment = .center
        messageLabel.numberOfLines = 0

        var buttonConfig = UIButton.Configuration.tinted()
        buttonConfig.title = "重置筛选"
        buttonConfig.cornerStyle = .medium
        buttonConfig.buttonSize = .small
        resetButton.configuration = buttonConfig
        resetButton.addAction(UIAction { [weak self] _ in
            self?.onResetFilters?()
        }, for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [titleLabel, messageLabel, resetButton])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 8
        stack.setCustomSpacing(14, after: messageLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false

        contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 48),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -48),
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -24),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(title: String, message: String, showReset: Bool) {
        titleLabel.text = title
        messageLabel.text = message
        resetButton.isHidden = !showReset
    }
}
