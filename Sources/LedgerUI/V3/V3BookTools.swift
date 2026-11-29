#if os(macOS)
import SwiftUI

enum V3BookTool: String, Identifiable {
    case captures = "待记录"
    case reimbursements = "报销"
    case subscriptions = "管理订阅"

    var id: Self { self }
}

struct V3BookToolPresenter: ViewModifier {
    @Environment(V3State.self) private var state
    let model: LedgerModel?

    func body(content: Content) -> some View {
        if let model {
            content
                .overlay(alignment: .bottom) {
                    if !state.locked, state.bookTool == nil, model.sheet == nil {
                        V3BookToolToast(model: model).padding(.bottom, 18)
                    }
                }
                .sheet(item: tool) { item in
                    VStack(spacing: 0) {
                        if item == .captures {
                            NavigationStack { PendingCapturesList(showsSyncAction: false) }
                        } else {
                            HStack {
                                Text(item.rawValue).font(.headline)
                                Spacer()
                                Button("完成") { state.bookTool = nil }.keyboardShortcut(.cancelAction)
                            }
                            .padding(16)
                            Divider()
                            ScrollView {
                                switch item {
                                case .reimbursements: ReimbursementPage(embedded: true, visibleLifeOnly: true)
                                case .subscriptions: SubscriptionsCard(showAllBooks: true)
                                case .captures: EmptyView()
                                }
                            }
                            .padding(16)
                        }
                    }
                    .safeAreaInset(edge: .bottom, spacing: 0) { V3BookToolToast(model: model).padding(.bottom, model.toast == nil ? 0 : 10) }
                    .frame(width: item == .captures ? 550 : 730, height: 500)
                    .environment(model)
                }
                .onChange(of: state.locked) { _, locked in
                    if locked {
                        state.bookTool = nil
                        model.sheet = nil
                        model.editingID = nil
                    }
                }
                .onChange(of: model.sheet) { _, sheet in
                    if sheet == .add, model.editingID == nil {
                        model.sheet = nil
                        if !state.locked { state.quickAdd() }
                    }
                }
                .sheet(item: editor(for: model)) { sheet in
                    if sheet == .add {
                        NavigationStack { QuickAdd() }
                            .frame(width: 520, height: 485)
                            .environment(model)
                    } else {
                        NavigationStack { FeedbackSheet() }
                            .frame(width: 520, height: 485)
                            .environment(model)
                    }
                }
        } else {
            content
        }
    }

    private var tool: Binding<V3BookTool?> { Bindable(state).bookTool }

    private func editor(for model: LedgerModel) -> Binding<AppSheet?> {
        Binding {
            guard !state.locked else { return nil }
            if model.sheet == .feedback || (model.sheet == .add && model.editingID != nil) { return model.sheet }
            return nil
        } set: { model.sheet = $0 }
    }
}

private struct V3BookToolToast: View {
    let model: LedgerModel

    var body: some View {
        if let toast = model.toast {
            ToastView(toast: toast) {
                if let id = toast.changeID { model.undo(id) }
            }
            .task(id: toast.id) {
                do { try await Task.sleep(for: .seconds(toast.changeID == nil ? 6 : 12)) }
                catch { return }
                if model.toast?.id == toast.id { model.toast = nil }
            }
        }
    }
}
#endif
