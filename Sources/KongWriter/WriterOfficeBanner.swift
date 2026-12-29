import SwiftUI

struct WriterOfficeBanner: View {
    private let gold = Color(red: 0.90, green: 0.79, blue: 0.56)
    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 9) {
                Text("KONGOFFICE    /    " + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""))
                    .tracking(2).font(.system(size: 11, weight: .medium)).opacity(0.8)
                Text("KongWriter").font(.custom("Georgia-Bold", size: 39))
                Rectangle().fill(gold).frame(width: 42, height: 2)
                Text("学术写作     /     课程讲稿     /     文献笔记").font(.system(size: 13))
            }.fixedSize()
            Spacer(minLength: 0)
            Canvas { context, size in
                let w = size.width, h = size.height
                guard w > 100 else { return }
                for (i, fraction) in [0.52, 0.96, 0.88, 0.97, 0.75, 0.43, 0.89, 0.69].enumerated() {
                    let y = CGFloat(i) * h / 8 + 7
                    let bar = CGRect(x: 0, y: y, width: w * fraction, height: i == 0 ? 4 : 1.5)
                    context.fill(Path(bar), with: .color(i == 0 ? gold : .white.opacity(0.23)))
                }
                context.draw(Text(Image(systemName: "pencil.tip")).font(.system(size: 43)).foregroundColor(gold),
                             at: CGPoint(x: w * 0.87, y: h * 0.83))
            }.frame(maxWidth: 295).accessibilityHidden(true)
        }
        .foregroundStyle(.white).padding(.horizontal, 26).padding(.vertical, 22)
        .frame(maxWidth: .infinity).frame(height: 156)
        .background(LinearGradient(colors: [Color(red: 0.075, green: 0.145, blue: 0.25),
                                           Color(red: 0.16, green: 0.33, blue: 0.52)],
                                   startPoint: .leading, endPoint: .trailing), in: .rect(cornerRadius: 18))
    }
}

struct WriterOfficeCard: View {
    let number: String
    let title: String
    let detail: String
    let icon: String
    let color: Color
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Image(systemName: icon).font(.system(size: 18))
                    Spacer()
                    Text(number).font(.custom("Georgia", size: 15))
                }.foregroundStyle(color)
                Text(title).font(.system(size: 15, weight: .semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }.lineLimit(1).minimumScaleFactor(0.85).padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(color.opacity(hover ? 0.15 : 0.065), in: .rect(cornerRadius: 12))
                .overlay { RoundedRectangle(cornerRadius: 12).stroke(color.opacity(hover ? 0.5 : 0.2)) }
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hover = $0 }.help("新建" + title)
    }
}
