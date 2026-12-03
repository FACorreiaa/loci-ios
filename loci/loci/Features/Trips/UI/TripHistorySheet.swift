import LociConnectProto
import SwiftProtobuf
import SwiftUI

/// A trip's saved versions with Restore. The editor opens it with the trip's id
/// and current version and adopts the trip `onRestored` hands back.
struct TripHistorySheet: View {
  let currentVersion: Int64
  let onRestored: (Loci_Trip_TripDraft) -> Void

  @Environment(\.dismiss) private var dismiss
  @State private var store: TripHistoryStore
  @State private var pending: Loci_Trip_TripVersion?
  @State private var isRestoring = false

  init(
    tripID: String,
    currentVersion: Int64,
    client: TripTrackingClient = .live,
    onRestored: @escaping (Loci_Trip_TripDraft) -> Void
  ) {
    self.currentVersion = currentVersion
    self.onRestored = onRestored
    _store = State(initialValue: TripHistoryStore(tripID: tripID, client: client))
  }

  /// A conflict reload can find a newer head than the editor knows.
  private var head: Int64 { store.headVersion(fallback: currentVersion) }

  var body: some View {
    NavigationStack {
      content
        .navigationTitle("History")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        .background(Color.lociPaper.ignoresSafeArea())
    }
    .task { await store.load() }
    .confirmationDialog(
      "Restore this version? Your current plan stays in history.",
      isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
      titleVisibility: .visible,
      presenting: pending
    ) { row in
      Button("Restore") { Task { await restore(row) } }
    }
    .errorAlert(Binding(get: { store.error }, set: { if $0 == nil { store.clearError() } }))
    .alert(
      "History",
      isPresented: Binding(get: { store.notice != nil }, set: { if !$0 { store.clearNotice() } }),
      actions: { Button("OK", role: .cancel) {} },
      message: { Text(store.notice ?? "") }
    )
    .presentationDetents([.medium, .large])
  }

  @ViewBuilder private var content: some View {
    if store.rows.isEmpty {
      if store.isLoading || !store.hasLoaded {
        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ContentUnavailableView("No history yet", systemImage: "clock.arrow.circlepath")
      }
    } else {
      ScrollView {
        LazyVStack(spacing: 10) {
          ForEach(store.rows, id: \.version) { row in rowView(row) }
        }
        .padding(16)
      }
    }
  }

  private func rowView(_ row: Loci_Trip_TripVersion) -> some View {
    HStack(alignment: .center, spacing: 12) {
      VStack(alignment: .leading, spacing: 3) {
        Text(TripHistoryStore.title(row)).font(.lociBody()).foregroundStyle(Color.lociInk)
        Text("\(TripHistoryStore.sourceLabel(row.source)) \u{00B7} \(row.createdAt.date.formatted(.relative(presentation: .named)))")
          .font(.lociCaption()).foregroundStyle(Color.lociMutedInk)
      }
      Spacer(minLength: 8)
      if !store.canRestore(row, currentVersion: head) {
        Text("Current").font(.lociCaption()).foregroundStyle(Color.lociMutedInk)
      } else {
        Button("Restore") { pending = row }.disabled(isRestoring)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .lociCard()
    .accessibilityElement(children: .combine)
  }

  private func restore(_ row: Loci_Trip_TripVersion) async {
    isRestoring = true
    defer { isRestoring = false }
    if let trip = await store.restore(version: row.version, baseVersion: store.baseVersion(editor: currentVersion)) {
      onRestored(trip)
      dismiss()
    }
  }
}
