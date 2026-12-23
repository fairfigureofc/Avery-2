#if os(iOS)
    import Foundation
    import SwiftData
    import SwiftUI

    struct AveryImportSection: View {
        @Environment(\.modelContext) private var context
        @Binding var isLoading: Bool
        let finished: () -> Void
        @State private var feeds: [AveryFeed] = []
        @State private var message: String?

        var body: some View {
            Section("Import from Avery") {
                Button("Use saved providers") {
                    load(hosted: false)
                }
                Button("Check GitHub for updates") {
                    load(hosted: true)
                }
                if let message {
                    Text(message).font(.callout)
                }
                ForEach(feeds) { feed in
                    Button {
                        add(feed)
                    } label: {
                        Label("Add \(feed.name)", systemImage: feed.guide == nil ? "tv" : "calendar.badge.plus")
                    }
                }
            }
            .disabled(isLoading)
        }

        private func load(hosted: Bool) {
            isLoading = true
            message = nil
            feeds = []
            Task {
                defer { isLoading = false }
                do {
                    if hosted {
                        feeds = try await AveryImport.hosted(
                            source: AveryVault.string("provider-update-source-v1"),
                            token: AveryVault.string("provider-update-github-token-v1"),
                            key: AveryVault.read("provider-update-key-v1"),
                            fetch: AveryImport.download
                        )
                    } else {
                        feeds = try AveryImport.local(AveryVault.read("providers-v2"))
                    }
                } catch AveryImport.Failure.unavailable {
                    message = hosted ? "Set up the GitHub source, read-only token and update key in Avery first."
                        : "No saved M3U providers found. Open Avery on this device and check your providers."
                } catch {
                    message = "Could not load or verify the provider list. Your playlists are unchanged."
                }
            }
        }

        private func add(_ feed: AveryFeed) {
            isLoading = true
            message = nil
            Task {
                defer { isLoading = false }
                do {
                    let address = M3UClient.normalizedPlaylistURL(feed.playlist)
                    try await M3UClient().validatePlaylist(at: address)
                    let store = ModelContext(context.container)
                    let existing = try store.fetch(FetchDescriptor<Playlist>()).first {
                        $0.sourceType == .m3u && $0.serverURL == address
                    }
                    let playlist = existing ?? Playlist(name: feed.name, m3uURL: address)
                    if existing == nil {
                        store.insert(playlist)
                    }
                    if let guide = feed.guide {
                        playlist.epgURL = guide
                    }
                    EPGSourceReconciler.apply(playlist, in: store)
                    try store.save()
                    AutoSync.addedThisSession.insert(playlist.id)
                    finished()
                } catch {
                    message = "Could not validate or save this playlist."
                }
            }
        }
    }
#endif
