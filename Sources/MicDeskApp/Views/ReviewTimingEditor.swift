import SwiftUI

struct ReviewTimingEditor: View {
    @Binding var timing: ReviewTiming
    let zh: Bool

    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 12) {
                LabeledContent(zh ? "先显示" : "Show first") {
                    Picker(zh ? "先显示" : "Show first", selection: $timing.first) {
                        Text(zh ? "继续听写" : "Continue").tag(ReviewTiming.Choice.resume)
                        Text(zh ? "检查并发送" : "Review & Send").tag(ReviewTiming.Choice.review)
                    }
                    .labelsHidden().pickerStyle(.segmented).fixedSize()
                }
                ForEach([timing.first, timing.first.other], id: \.self) { choice in
                    switch choice {
                    case .resume:
                        duration(zh ? "继续听写" : "Continue dictating", icon: "waveform", color: .blue,
                                 value: $timing.resumeDuration, range: ReviewTiming.resumeRange)
                    case .review:
                        duration(zh ? "检查并发送" : "Review & Send", icon: "paperplane", color: .orange,
                                 value: $timing.reviewDuration, range: ReviewTiming.reviewRange)
                    }
                }
                Divider()
                duration(zh ? "确认倒计时" : "Confirmation countdown", icon: "checkmark.circle", color: .green,
                         value: $timing.confirmationDuration, range: ReviewTiming.confirmationRange)
                duration(zh ? "防误触锁定" : "Safety lock", icon: "lock", color: .secondary,
                         value: $timing.confirmationDelay, range: ReviewTiming.delayRange, step: 0.25)
                Text(zh ? "确认倒计时包含锁定时间。等纸飞机变绿后再确认。" :
                    "The countdown includes the safety lock. Wait for green to confirm.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button(zh ? "恢复默认时间和顺序" : "Reset timing and order") { timing = ReviewTiming() }
                    .controlSize(.small).disabled(timing == ReviewTiming())
            }
            .padding(.top, 8)
        } label: {
            Text(zh ? "提示时间与顺序" : "Timing and order").fontWeight(.medium)
        }
    }

    private func duration(_ title: String, icon: String, color: Color, value: Binding<Double>,
                          range: ClosedRange<Double>, step: Double = 0.5) -> some View {
        let seconds = value.wrappedValue.formatted(.number.precision(.fractionLength(0...2)))
        let label = seconds + (zh ? " 秒" : " s")
        return HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(color).frame(width: 18).accessibilityHidden(true)
            Text(title)
            Spacer()
            Text(label).monospacedDigit().foregroundStyle(.secondary)
            Stepper(title, value: value, in: range, step: step)
                .labelsHidden().fixedSize().accessibilityValue(label)
        }
    }
}
