import Combine
import NetworkExtension
import UIKit

@MainActor
final class MainViewController: UIViewController {
    private enum Section: Int, CaseIterable {
        case capture
        case filters
        case traffic
    }

    private let store = CaptureStore()
    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private let searchController = UISearchController(searchResultsController: nil)
    private let refreshControl = UIRefreshControl()
    private lazy var toast = ToastPresenter(hostView: view)

    private var cancellables: Set<AnyCancellable> = []
    private var foregroundObserver: NSObjectProtocol?
    private var reloadScheduled = false

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "MitmCat"
        view.backgroundColor = .systemGroupedBackground

        navigationController?.navigationBar.prefersLargeTitles = true
        navigationItem.largeTitleDisplayMode = .always

        let logsItem = UIBarButtonItem(
            image: UIImage(systemName: "doc.text"),
            style: .plain,
            target: self,
            action: #selector(openLogs)
        )
        logsItem.accessibilityLabel = "日志"
        navigationItem.leftBarButtonItem = logsItem

        let historyItem = UIBarButtonItem(
            image: UIImage(systemName: "clock.arrow.circlepath"),
            style: .plain,
            target: self,
            action: #selector(openHistory)
        )
        historyItem.accessibilityLabel = "历史与收藏"
        navigationItem.rightBarButtonItem = historyItem

        searchController.searchResultsUpdater = self
        searchController.obscuresBackgroundDuringPresentation = false
        searchController.searchBar.placeholder = "按域名、路径、方法或状态筛选"
        navigationItem.searchController = searchController
        navigationItem.hidesSearchBarWhenScrolling = false
        navigationItem.preferredSearchBarPlacement = .stacked
        definesPresentationContext = true

        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 76
        tableView.sectionHeaderTopPadding = 10
        tableView.register(CaptureToggleCell.self, forCellReuseIdentifier: CaptureToggleCell.reuseIdentifier)
        tableView.register(ErrorBannerCell.self, forCellReuseIdentifier: ErrorBannerCell.reuseIdentifier)
        tableView.register(FilterChipsCell.self, forCellReuseIdentifier: FilterChipsCell.reuseIdentifier)
        tableView.register(CaptureTableViewCell.self, forCellReuseIdentifier: CaptureTableViewCell.reuseIdentifier)
        tableView.register(EmptyStateCell.self, forCellReuseIdentifier: EmptyStateCell.reuseIdentifier)

        refreshControl.addTarget(self, action: #selector(handlePullToRefresh), for: .valueChanged)
        tableView.refreshControl = refreshControl

        view.addSubview(tableView)
        let tableLeading = tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor)
        tableLeading.priority = UILayoutPriority(999)
        let tableTrailing = tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        tableTrailing.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.topAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            tableLeading,
            tableTrailing,
            // iPad 横屏：内容列最宽 760pt 居中，避免行被拉得过宽
            tableView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            tableView.widthAnchor.constraint(lessThanOrEqualToConstant: 760),
        ])

        store.objectWillChange
            .sink { [weak self] _ in
                self?.scheduleReload()
            }
            .store(in: &cancellables)

        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                await self?.store.refreshCaptures()
            }
        }
    }

    deinit {
        if let foregroundObserver {
            NotificationCenter.default.removeObserver(foregroundObserver)
        }
    }

    private func scheduleReload() {
        guard !reloadScheduled else { return }
        reloadScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.reloadScheduled = false
            self.tableView.reloadData()
        }
    }

    @objc private func openLogs() {
        let logsVC = ProxyLogViewController(store: store)
        let nav = UINavigationController(rootViewController: logsVC)
        present(nav, animated: true)
    }

    @objc private func openHistory() {
        let vc = HistoryViewController(store: store)
        navigationController?.pushViewController(vc, animated: true)
    }

    @objc private func handlePullToRefresh() {
        Task { @MainActor in
            await store.refreshCaptures()
            refreshControl.endRefreshing()
        }
    }

    private var proxySubtitle: String {
        if store.isEffectivelyConnected {
            return "127.0.0.1:11451"
        }
        switch store.tunnel.status {
        case .connecting, .reasserting:
            return "连接中…"
        case .disconnecting:
            return "断开中…"
        default:
            return "已停止"
        }
    }

    private func share(_ capture: Capture, sourceView: UIView?) {
        let activity = UIActivityViewController(activityItems: [capture.detailText], applicationActivities: nil)
        if let popover = activity.popoverPresentationController {
            popover.sourceView = sourceView ?? view
            popover.sourceRect = sourceView?.bounds ?? CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
        }
        present(activity, animated: true)
    }
}

extension MainViewController: UISearchResultsUpdating {
    func updateSearchResults(for searchController: UISearchController) {
        let text = searchController.searchBar.text ?? ""
        if store.searchText != text {
            store.searchText = text
        }
    }
}

extension MainViewController: UITableViewDataSource, UITableViewDelegate {
    func numberOfSections(in tableView: UITableView) -> Int {
        Section.allCases.count
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        guard let sec = Section(rawValue: section) else { return 0 }
        switch sec {
        case .capture:
            let hasError = !(store.tunnel.lastError?.isEmpty ?? true)
            return hasError ? 2 : 1
        case .filters:
            return store.captures.isEmpty ? 0 : 1
        case .traffic:
            return max(1, store.filteredCaptures.count)
        }
    }

    func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard section == Section.capture.rawValue else { return nil }
        if !store.isEffectivelyConnected && store.captures.isEmpty {
            return "拦截使用系统代理的 App 的 HTTP/HTTPS 流量。"
        }
        return nil
    }

    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        guard section == Section.traffic.rawValue else { return nil }
        guard !store.captures.isEmpty || store.isEffectivelyConnected else { return nil }

        let container = UIView()
        let left = UILabel()
        left.text = "流量"
        left.font = .preferredFont(forTextStyle: .footnote)
        left.textColor = .secondaryLabel
        left.translatesAutoresizingMaskIntoConstraints = false

        let right = UILabel()
        right.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        right.textColor = .secondaryLabel
        right.translatesAutoresizingMaskIntoConstraints = false
        if store.isFiltered {
            right.text = "\(store.filteredCaptures.count) / \(store.captures.count)"
        } else if !store.captures.isEmpty {
            right.text = "\(store.captures.count) · \(Capture.formatBytes(store.totalBytes))"
        }

        container.addSubview(left)
        container.addSubview(right)
        NSLayoutConstraint.activate([
            left.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            left.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -6),
            left.topAnchor.constraint(equalTo: container.topAnchor, constant: 8),

            right.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
            right.centerYAnchor.constraint(equalTo: left.centerYAnchor),
        ])
        return container
    }

    func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        guard let sec = Section(rawValue: section) else { return 0 }
        switch sec {
        case .capture:
            return 8
        case .filters:
            return store.captures.isEmpty ? 0.01 : 4
        case .traffic:
            return (!store.captures.isEmpty || store.isEffectivelyConnected) ? UITableView.automaticDimension : 0.01
        }
    }

    func tableView(_ tableView: UITableView, heightForFooterInSection section: Int) -> CGFloat {
        guard let sec = Section(rawValue: section) else { return 0 }
        switch sec {
        case .capture:
            return (!store.isEffectivelyConnected && store.captures.isEmpty) ? UITableView.automaticDimension : 6
        case .filters:
            return store.captures.isEmpty ? 0.01 : 4
        case .traffic:
            return 16
        }
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let sec = Section(rawValue: indexPath.section) else { return UITableViewCell() }
        switch sec {
        case .capture:
            if indexPath.row == 0 {
                let cell = tableView.dequeueReusableCell(withIdentifier: CaptureToggleCell.reuseIdentifier, for: indexPath) as! CaptureToggleCell
                let isActive = store.isEffectivelyConnected || store.tunnel.isConnectedOrConnecting
                let isBusy = store.isStartingVPN || store.tunnel.isTransitioning
                let isDisabled = store.tunnel.status == .disconnecting || store.isStartingVPN
                cell.configure(
                    subtitle: proxySubtitle,
                    isOn: isActive,
                    isBusy: isBusy,
                    isDisabled: isDisabled
                )
                cell.onToggle = { [weak self] enabled in
                    self?.store.setVPNEnabled(enabled)
                }
                return cell
            } else {
                let cell = tableView.dequeueReusableCell(withIdentifier: ErrorBannerCell.reuseIdentifier, for: indexPath) as! ErrorBannerCell
                cell.configure(message: store.tunnel.lastError ?? "")
                cell.onDismiss = { [weak self] in
                    self?.store.tunnel.clearError()
                }
                return cell
            }

        case .filters:
            let cell = tableView.dequeueReusableCell(withIdentifier: FilterChipsCell.reuseIdentifier, for: indexPath) as! FilterChipsCell
            var counts: [CaptureFilter: Int] = [:]
            for filter in CaptureFilter.allCases {
                counts[filter] = store.count(for: filter)
            }
            cell.configure(selected: store.selectedFilter, counts: counts)
            cell.onSelect = { [weak self] filter in
                self?.store.selectedFilter = filter
            }
            return cell

        case .traffic:
            if store.filteredCaptures.isEmpty {
                let cell = tableView.dequeueReusableCell(withIdentifier: EmptyStateCell.reuseIdentifier, for: indexPath) as! EmptyStateCell
                if store.isFiltered {
                    cell.configure(
                        title: "没有匹配的请求",
                        message: "换个关键词搜索，或清除筛选条件。",
                        showReset: true
                    )
                } else if store.isEffectivelyConnected {
                    cell.configure(
                        title: "正在监听流量",
                        message: "打开 Safari 或其他 App 查看 HTTP / HTTPS 请求。",
                        showReset: false
                    )
                } else {
                    cell.configure(
                        title: "还没有捕获记录",
                        message: "打开上方「捕获」开关开始监听请求。",
                        showReset: false
                    )
                }
                cell.onResetFilters = { [weak self] in
                    guard let self else { return }
                    self.searchController.searchBar.text = ""
                    self.store.resetFilters()
                }
                return cell
            }

            let cell = tableView.dequeueReusableCell(withIdentifier: CaptureTableViewCell.reuseIdentifier, for: indexPath) as! CaptureTableViewCell
            let capture = store.filteredCaptures[indexPath.row]
            cell.configure(with: capture, isFavorite: store.isFavorite(capture))
            return cell
        }
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.section == Section.traffic.rawValue,
              !store.filteredCaptures.isEmpty,
              store.filteredCaptures.indices.contains(indexPath.row)
        else { return }
        let capture = store.filteredCaptures[indexPath.row]
        let detail = CaptureDetailViewController(capture: capture, store: store)
        navigationController?.pushViewController(detail, animated: true)
    }

    func tableView(
        _ tableView: UITableView,
        trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? {
        guard indexPath.section == Section.traffic.rawValue,
              !store.filteredCaptures.isEmpty,
              store.filteredCaptures.indices.contains(indexPath.row)
        else { return nil }

        let capture = store.filteredCaptures[indexPath.row]
        let isFav = store.isFavorite(capture)
        let action = UIContextualAction(style: .normal, title: isFav ? "取消收藏" : "收藏") { [weak self] _, _, completion in
            guard let self else {
                completion(false)
                return
            }
            let added = self.store.toggleFavorite(capture)
            self.toast.show(added ? "已加入收藏" : "已取消收藏")
            completion(true)
        }
        action.image = UIImage(systemName: isFav ? "star.slash" : "star.fill")
        action.backgroundColor = .systemOrange
        return UISwipeActionsConfiguration(actions: [action])
    }

    func tableView(
        _ tableView: UITableView,
        contextMenuConfigurationForRowAt indexPath: IndexPath,
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard indexPath.section == Section.traffic.rawValue,
              !store.filteredCaptures.isEmpty,
              store.filteredCaptures.indices.contains(indexPath.row)
        else { return nil }

        let capture = store.filteredCaptures[indexPath.row]
        let cell = tableView.cellForRow(at: indexPath)

        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            let isFav = self.store.isFavorite(capture)
            let favAction = UIAction(
                title: isFav ? "取消收藏" : "加入收藏",
                image: UIImage(systemName: isFav ? "star.slash" : "star")
            ) { _ in
                let added = self.store.toggleFavorite(capture)
                self.toast.show(added ? "已加入收藏" : "已取消收藏")
            }

            var copyActions: [UIAction] = [
                UIAction(title: "复制 URL") { _ in
                    self.toast.copy(capture.fullURL, label: "已复制 URL")
                },
                UIAction(title: "复制为 cURL") { _ in
                    self.toast.copy(capture.cURLCommand, label: "已复制 cURL")
                },
            ]
            if !capture.respPreview.isEmpty {
                copyActions.append(UIAction(title: "复制响应体") { _ in
                    self.toast.copy(capture.respPreview, label: "已复制响应体")
                })
            }

            let shareAction = UIAction(title: "分享记录", image: UIImage(systemName: "square.and.arrow.up")) { _ in
                self.share(capture, sourceView: cell)
            }

            return UIMenu(children: [
                UIMenu(options: .displayInline, children: [favAction]),
                UIMenu(options: .displayInline, children: copyActions),
                shareAction,
            ])
        }
    }
}

// MARK: - Capture Toggle & Error Cells

private final class CaptureToggleCell: UITableViewCell {
    static let reuseIdentifier = "CaptureToggleCell"

    var onToggle: ((Bool) -> Void)?

    private let titleLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let subtitleLabel = UILabel()
    private let toggleSwitch = UISwitch()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none

        titleLabel.text = "捕获"
        titleLabel.font = .preferredFont(forTextStyle: .body)
        titleLabel.textColor = .label

        spinner.hidesWhenStopped = true
        spinner.transform = CGAffineTransform(scaleX: 0.72, y: 0.72)

        subtitleLabel.font = .preferredFont(forTextStyle: .footnote)
        subtitleLabel.textColor = .secondaryLabel

        let subtitleStack = UIStackView(arrangedSubviews: [spinner, subtitleLabel])
        subtitleStack.axis = .horizontal
        subtitleStack.alignment = .center
        subtitleStack.spacing = 6

        let textStack = UIStackView(arrangedSubviews: [titleLabel, subtitleStack])
        textStack.axis = .vertical
        textStack.spacing = 2
        textStack.translatesAutoresizingMaskIntoConstraints = false

        toggleSwitch.onTintColor = .systemGreen
        toggleSwitch.addTarget(self, action: #selector(switchChanged), for: .valueChanged)
        accessoryView = toggleSwitch

        contentView.addSubview(textStack)
        NSLayoutConstraint.activate([
            textStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
            textStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10),
            textStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -12),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(subtitle: String, isOn: Bool, isBusy: Bool, isDisabled: Bool) {
        subtitleLabel.text = subtitle
        if toggleSwitch.isOn != isOn {
            toggleSwitch.setOn(isOn, animated: true)
        }
        toggleSwitch.isEnabled = !isDisabled
        if isBusy {
            spinner.startAnimating()
        } else {
            spinner.stopAnimating()
        }
    }

    @objc private func switchChanged() {
        onToggle?(toggleSwitch.isOn)
    }
}

private final class ErrorBannerCell: UITableViewCell {
    static let reuseIdentifier = "ErrorBannerCell"

    var onDismiss: (() -> Void)?

    private let messageLabel = UILabel()
    private let dismissButton = UIButton(type: .system)

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none

        messageLabel.font = .preferredFont(forTextStyle: .footnote)
        messageLabel.textColor = .systemRed
        messageLabel.numberOfLines = 0

        dismissButton.setTitle("忽略", for: .normal)
        dismissButton.titleLabel?.font = .systemFont(ofSize: 13, weight: .medium)
        dismissButton.setTitleColor(.systemRed, for: .normal)
        dismissButton.setContentHuggingPriority(.required, for: .horizontal)
        dismissButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        dismissButton.addAction(UIAction { [weak self] _ in
            self?.onDismiss?()
        }, for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [messageLabel, dismissButton])
        stack.axis = .horizontal
        stack.alignment = .top
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false

        contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10),
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(message: String) {
        messageLabel.text = message
    }
}
