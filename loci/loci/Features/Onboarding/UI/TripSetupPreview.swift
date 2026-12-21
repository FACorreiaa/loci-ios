import SwiftUI

/// `-designPreview tripSetup`: the wizard on its interests step with three
/// interests picked, offline. `tripSetupFoodAndFeel` goes on to the last step
/// with two dietary needs and two vibes picked.
struct TripSetupPreview: View {
  var step = TripSetupStore.Step.interests

  var body: some View {
    let store = TripSetupStore(service: PreviewTripSetupService())
    TripSetupView(store: store) {}
      .task {
        await store.load()
        store.answers.interests = ["Food & Dining", "History", "Nature & Parks"]
        store.answers.dietaryNeeds = ["vegetarian", "gluten_free"]
        store.answers.vibes = ["cosy", "local"]
        while store.step != step { await store.next() }
      }
  }
}
