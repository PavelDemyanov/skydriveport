import AppKit
import CallCore
import CoreImage.CIFilterBuiltins
import PairKit
import SwiftUI

enum PairArtwork {
    static func image(_ window: PairWindow) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        guard let text = window.invitation.qr else { return nil }
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: .init(scaleX: 6, y: 6)),
              let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: image, size: .init(width: image.width,height: image.height))
    }
}

/// Keeps the QR image crisp, the digits selectable by a single copy button,
/// and both deadlines visible even on a compact MacBook screen.
struct PairPanel: View {
    let window: PairWindow
    let image: NSImage
    let paired: Bool
    let remaining: Int
    let feedback: String?
    let enrolling: Bool
    let copy: () -> Void
    let refresh: () -> Void
    let close: () -> Void
    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Label("Привязка iPhone", systemImage: "iphone.and.arrow.right.outward")
                    .font(.title2.bold())
                Spacer()
                TimelineView(.periodic(from: Date(), by: 1)) { context in
                    let seconds = Int(ceil(window.remaining(at: context.date)))
                    Label(String(format:"%d:%02d",seconds/60,seconds%60), systemImage:"timer")
                        .monospacedDigit().foregroundStyle(seconds > 20 ? Color.secondary : .orange)
                        .accessibilityLabel("Осталось \(seconds) секунд")
                }
            }
            Text("Подключите устройства к одной сети. На iPhone отсканируйте QR или выберите «Ввести код».")
                .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                .frame(maxWidth:.infinity,alignment:.leading)
            Image(nsImage:image).interpolation(.none).resizable().frame(width:228,height:228).padding(18)
                .background(.white,in:RoundedRectangle(cornerRadius:18))
                .accessibilityLabel("Одноразовый QR-код SkyPort").privacySensitive()
            VStack(spacing: 7) {
                HStack {
                    Text("Код для ввода").font(.callout.weight(.medium))
                    Spacer()
                    Text("Метка Mac · \(window.service.tag)").font(.caption).foregroundStyle(.secondary)
                        .help("Выберите эту метку, если iPhone нашёл несколько Mac.")
                }
                if remaining > 0 {
                    HStack(spacing: 8) {
                        Text(verbatim: window.digits.grouped)
                            .font(.system(size: 28, weight:.semibold, design:.monospaced))
                            .minimumScaleFactor(0.78).lineLimit(1).privacySensitive()
                            .accessibilityLabel(window.digits.digits.map(String.init).joined(separator:" "))
                        Spacer(minLength:0)
                        Button(action:copy) {
                            Label(feedback ?? "Скопировать", systemImage:feedback == "Скопировано" ? "checkmark" : "doc.on.doc")
                        }.controlSize(.large).disabled(enrolling)
                            .keyboardShortcut("c",modifiers:.command)
                            .accessibilityIdentifier("pair.copy")
                            .help("Скопировать восемь цифр без пробела (⌘C)")
                    }
                    if remaining < CodeBudget.limit && !enrolling {
                        Text("Осталось попыток для кода — \(remaining)").font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Text(enrolling ? "Проверяю подключение…" : "Попытки закончились. Обновите коды или отсканируйте QR.")
                        .font(.callout.weight(.medium)).fixedSize(horizontal:false,vertical:true)
                        .frame(maxWidth:.infinity,alignment:.leading).foregroundStyle(.orange)
                }
            }
            .padding(.horizontal,15).padding(.vertical,11)
            .background(Color.primary.opacity(0.055),in:RoundedRectangle(cornerRadius:14))
            .overlay(RoundedRectangle(cornerRadius:14).stroke(Color.primary.opacity(0.08)).allowsHitTesting(false))
            if paired {
                Text("После привязки доступ останется у одного iPhone.").font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Button(action:refresh) { Label("Обновить коды",systemImage:"arrow.clockwise") }
                    .disabled(enrolling).help("Сразу отменить оба прежних кода")
                Spacer()
                Button("Закрыть",action:close).keyboardShortcut(.cancelAction)
            }
        }.padding(22).frame(width:428)
    }
}
