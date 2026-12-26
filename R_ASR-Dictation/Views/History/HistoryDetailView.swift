import SwiftUI

struct HistoryDetailView: View {
    let record: TranscriptionRecord

    var body: some View {
        ScrollView {
            VStack(alignment: .leading) {
                Text(record.fileName ?? "麦克风听写").font(.headline)
                Text(record.startedAt.formatted()).foregroundStyle(.secondary)
                if let error = record.error { Text(error) }
                transcript(record.text, title: record.rawText == nil ? "转写文本" : "整理稿", action: "复制")
                if let raw = record.rawText {
                    Divider()
                    transcript(raw, title: "原话", action: "复制原话")
                }
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(.background)
        .frame(minWidth: LayoutConstants.enhancementReviewSheetWidth, minHeight: LayoutConstants.enhancementReviewTextMinHeight)
    }

    private func transcript(_ text: String, title: String, action: String) -> some View {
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
