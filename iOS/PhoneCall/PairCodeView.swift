import PairKit
import SwiftUI

/// The entry surface has no camera dependency. A complete code never auto-submits:
/// the owner can check it, then explicitly confirm a new binding with biometrics.
struct PairCodeView: View {
    let replacing: Bool
    let issue: String?
    let submit: (PairDigits) -> Void
    let close: () -> Void
    @Environment(\.scenePhase) private var scene
    @FocusState private var focused: Bool
    @State private var input = ""
    @State private var invalid = false
    @State private var finished = false
    private var code: PairDigits? { invalid ? nil : PairDigits(input) }
    private var message: String? {
        if invalid { return "Нужны ровно восемь цифр. Можно с пробелом или дефисом." }
        return input.isEmpty ? issue : nil
    }
    var body: some View {
        GeometryReader { geo in
            let space = DisplaySpace(geo)
            let form = space.division?.second ?? space.safe
            let compact = form.height < 330
            let narrow = form.width < 345
            ZStack(alignment: .topLeading) {
                RadialGradient(colors: [Paint.navy, Paint.base], center: .topLeading,
                               startRadius: 0, endRadius: max(360, geo.size.width))
                    .ignoresSafeArea()
                if let first = space.division?.first {
                    VStack(spacing: 16) {
                        Image(systemName: "laptopcomputer").font(.system(size: 48, weight: .medium)).foregroundStyle(Paint.mint)
                        instructions
                    }.frame(maxWidth: 350).inRegion(first.padded(18))
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: compact ? 7 : 16) {
                        HStack(spacing: 10) {
                            if !narrow {
                                Image(systemName: "number.square.fill").font(.title2).foregroundStyle(Paint.mint)
                            }
                            Text("Код с Mac").font(compact ? .headline : .title2.bold())
                                .lineLimit(1).minimumScaleFactor(0.78)
                            Spacer(minLength: 0)
                            Button {
                                finished = true
                                input = ""
                                focused = false
                                close()
                            } label: { CircleIcon(symbol:"xmark") }
                                .accessibilityLabel("Закрыть").accessibilityIdentifier("pair.close")
                        }
                        if !compact && space.division == nil { instructions }
                        HStack(spacing: 8) {
                            TextField("8 цифр",text:Binding(get:{input}, set:{ accept($0) }))
                                .textFieldStyle(.plain)
                                .font(.system(size:form.width < 280 ? 17 : narrow ? 21 : 26,weight:.semibold,design:.monospaced))
                                .tracking(narrow ? 0.5 : 1.5)
                                .foregroundStyle(.white).tint(Paint.mint)
                                .multilineTextAlignment(.center)
                                .keyboardType(.numberPad).textContentType(.oneTimeCode)
                                .autocorrectionDisabled().textInputAutocapitalization(.never)
                                .submitLabel(.done).onSubmit(continuePair)
                                .focused($focused)
                                .privacySensitive()
                                .accessibilityIdentifier("pair.field")
                                .accessibilityLabel("Восьмизначный код с Mac")
                                .padding(.horizontal,5)
                                .frame(minWidth:0,maxWidth:.infinity,minHeight:compact ? 48 : 56)
                                .background(Paint.glass.opacity(0.8),in: RoundedRectangle(cornerRadius: 15))
                                .overlay(RoundedRectangle(cornerRadius:15)
                                    .stroke(invalid ? .orange : code != nil || focused ? Paint.mint : Paint.quiet, lineWidth: 1.4)
                                    .allowsHitTesting(false))
                            if input.isEmpty && !invalid {
                                PasteButton(payloadType: String.self) { items in
                                    guard !finished else { return }
                                    guard items.count == 1, let text = items.first, PairDigits(text) != nil else {
                                        invalid = true
                                        return
                                    }
                                    accept(text)
                                }
                                .labelStyle(.iconOnly).buttonBorderShape(.roundedRectangle(radius: 13))
                                .controlSize(.large).tint(Paint.mint).frame(width:48,height:48)
                                .accessibilityLabel("Вставить код").accessibilityIdentifier("pair.paste")
                            } else {
                                Button {
                                    input = ""
                                    invalid = false
                                    focused = true
                                } label: {
                                    Image(systemName:"xmark.circle.fill").font(.system(size:20,weight:.medium))
                                        .foregroundStyle(Paint.quiet).frame(width:48,height:48)
                                        .background(.white.opacity(0.10),in:RoundedRectangle(cornerRadius:13))
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Очистить код").accessibilityIdentifier("pair.clear")
                            }
                        }
                        if let message {
                            Text(message).font(.footnote.weight(.medium)).foregroundStyle(.orange)
                                .fixedSize(horizontal:false,vertical:true)
                                .accessibilityIdentifier("pair.error")
                            if issue != nil && !invalid, let url = URL(string:UIApplication.openSettingsURLString),
                               issue?.contains("настройках iPhone") == true {
                                Link("Настройки SkyPort",destination:url)
                            }
                        }
                        Button(action: continuePair) {
                            Label(replacing ? "Заменить привязку" : "Привязать Mac",systemImage:PhoneBiometry.device.symbol)
                                .font(.headline).minimumScaleFactor(0.72)
                                .frame(maxWidth:.infinity,minHeight:compact ? 46 : 54)
                        }
                        .buttonStyle(BrightButton()).disabled(code == nil || finished)
                        .opacity(code == nil ? 0.48 : 1)
                        .accessibilityIdentifier("pair.submit")
                        if compact && space.division == nil { instructions }
                        if replacing {
                            Label("После подтверждения на этом iPhone останется только новый ключ.",
                                  systemImage: "arrow.triangle.2.circlepath")
                                .font(.footnote).foregroundStyle(Paint.quiet).fixedSize(horizontal:false,vertical:true)
                        }
                    }
                    .frame(maxWidth: 430).padding(.horizontal,narrow ? 12 : 20)
                    .padding(.vertical,compact ? 4 : 15)
                    // Keep the field and the action beside it stationary while
                    // iOS switches keyboard modes or shows a validation message.
                    .frame(maxWidth:.infinity,minHeight:max(0,form.height),alignment:.top)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollDismissesKeyboard(.interactively)
                .inRegion(form)
                if scene != .active { Paint.base.ignoresSafeArea().inRegion(space.safe) }
            }
        }
        .tint(Paint.mint).preferredColorScheme(.dark)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .task(id: scene) {
            guard scene == .active else { return }
            // Let UIKit attach the presented field before asking for the number pad.
            try? await Task.sleep(for: .milliseconds(120))
            if !Task.isCancelled, !finished { focused = true }
        }
        .onDisappear { input = ""; finished = true }
    }
    private var instructions: some View {
        VStack(alignment:.leading,spacing:9) {
            Text("На Mac откройте «Показать QR» или «Новый QR». Введите восемь цифр под QR-кодом.")
                .fixedSize(horizontal:false,vertical:true)
            Label("Одна сеть Wi-Fi · код действует 2 минуты",systemImage:"wifi")
                .font(.footnote.weight(.medium)).foregroundStyle(Paint.mint)
                .fixedSize(horizontal:false,vertical:true)
        }.font(.subheadline).foregroundStyle(Paint.quiet)
    }
    private func accept(_ value:String) {
        guard !finished else { return }
        guard let clean = PairDigits.normalized(value) else {
            // Retain a short overflowing entry for correction with Backspace.
            // Never retain an arbitrary long string pasted by mistake.
            input = value.utf8.count <= 96 ? value : ""
            invalid = true
            return
        }
        input = clean
        invalid = false
    }
    private func continuePair() {
        guard !finished, scene == .active, let code else { return }
        finished = true
        input = ""
        focused = false
        submit(code)
    }
}
