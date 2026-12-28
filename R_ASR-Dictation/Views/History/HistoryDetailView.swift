import SwiftUI

struct HistoryDetailView: View {
    let record: TranscriptionRecord

    var body: some View {
        ScrollView {
            VStack(alignment: .leading) {
                Text(record.fileName ?? String(localized: "Microphone Dictation")).font(.headline)
                Text(record.startedAt.formatted()).foregroundStyle(.secondary)
                if let error = record.error { Text(error) }
                transcript(record.text, title: record.rawText == nil ? "Transcript" : "Polished Text", action: "Copy")
                if let raw = record.rawText {
                    Divider()
                    transcript(raw, title: "Verbatim", action: "Copy Verbatim")
                }
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(.background)
        .frame(minWidth: LayoutConstants.enhancementReviewSheetWidth, minHeight: LayoutConstants.enhancementReviewTextMinHeight)
    }

    private func transcript(_ text: String, title: LocalizedStringKey, action: LocalizedStringKey) -> some View {
        VStack(alignment: .leading) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                Button(action) { PasteService.copyToPasteboard(text) }
            }
            Text(text).textSelection(.enabled)
        }
    }
}
