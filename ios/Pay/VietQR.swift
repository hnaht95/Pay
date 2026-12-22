import Foundation
import UIKit
import SwiftUI
import WebKit

/// Nội dung một mã VietQR (chuẩn EMVCo).
struct VietQR: Hashable {
    var raw: String
    var bin: String?
    var acct: String?
    var amount: Int?
    var name: String
    var purpose: String

    var bank: String { bin.map { BankData.names[$0] ?? L("Ngân hàng %@", $0) } ?? "" }
    var memoKey: String? { bin.flatMap { b in acct.map { "\(b):\($0)" } } }

    /// Đọc chuỗi kiểu ID(2) + độ dài(2) + giá trị
    private static func tlv(_ s: String) -> [String: String] {
        let ch = Array(s)
        var out: [String: String] = [:], i = 0
        while i + 4 <= ch.count {
            let id = String(ch[i..<i + 2])
            // Mã QR là dữ liệu từ ngoài: độ dài "-1" vẫn qua được Int() và phép so ở sau, rồi làm khoảng cắt bị ngược (dừng app)
            guard let len = Int(String(ch[i + 2..<i + 4])), len >= 0, i + 4 + len <= ch.count else { break }
            out[id] = String(ch[i + 4..<i + 4 + len])
            i += 4 + len
        }
        return out
    }

    static func parse(_ text: String) -> VietQR? {
        guard text.hasPrefix("000201") else { return nil }
        let top = tlv(text)
        // Số tiền: "nan", "inf", "1e30" hay 20 chữ số đều qua được Double() rồi làm Int() dừng app,
        // nên chỉ nhận số dương không quá 12 chữ số (bằng giới hạn của bàn phím số), còn lại coi như mã không ghi số tiền
        let amount = top["54"].flatMap { Double($0) }.map { $0.rounded() }.flatMap { $0 >= 1 && $0 < 1e12 ? Int($0) : nil }
        var q = VietQR(raw: text, amount: amount,
                       name: (top["59"] ?? "").trimmingCharacters(in: .whitespaces), purpose: "")
        for id in ["38", "26", "27", "28"] {
            guard let v = top[id] else { continue }
            let sub = tlv(v)
            if sub["00"] == "A000000727", let b = sub["01"] {
                let ben = tlv(b)
                q.bin = ben["00"]; q.acct = ben["01"]
            }
        }
        if let add = top["62"] { q.purpose = (tlv(add)["08"] ?? "").trimmingCharacters(in: .whitespaces) }
        return q
    }
    /// Tên / tên viết tắt ngân hàng hay gặp trong tin nhắn ("MB 0123456789 200k") -> mã BIN. Ghép từ tên ngắn và mã của
    /// BankData, thêm vài cách gọi quen
    private static let bankWords: [String: String] = {
        var out: [String: String] = [:]
        for (bin, name) in BankData.names { out[fold(name)] = bin }
        for (bin, code) in BankData.codes { out[fold(code)] = bin }
        let extra: [String: String] = [
            "mb": "970422", "mbbank": "970422", "quandoi": "970422",
            "vcb": "970436", "vietcom": "970436", "ngoaithuong": "970436",
            "ctg": "970415", "vietin": "970415", "viettin": "970415", "congthuong": "970415",
            "tcb": "970407", "techcom": "970407", "agri": "970405", "agribank": "970405",
            "vpb": "970432", "tpb": "970423", "stb": "970403", "sacom": "970403", "hdb": "970437",
            "momo": "971025", "timo": "963388", "cake": "546034", "msb": "970426", "shb": "970443",
            "eximbank": "970431", "eib": "970431", "seabank": "970440", "lpbank": "970449", "lienviet": "970449",
        ]
        for (k, v) in extra where BankData.names[v] != nil { out[k] = v }
        return out
    }()

    /// Chữ thường, bỏ dấu, chỉ giữ chữ và số: "MB Bank" -> "mbbank", "Vietin" -> "vietin"
    private static func fold(_ s: String) -> String {
        s.replacingOccurrences(of: "đ", with: "d").replacingOccurrences(of: "Đ", with: "D")
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "vi"))
            .filter { $0.isLetter || $0.isNumber }
    }

    /// Các tên ngân hàng trong câu kèm vị trí. Thử cụm dài trước: "Bao Viet Bank" là BaoVietBank, không phải VietBank
    private static func bankHits(_ tokens: [String]) -> [(bin: String, from: Int, to: Int)] {
        var out: [(bin: String, from: Int, to: Int)] = [], i = 0
        while i < tokens.count {
            var hit = false
            for n in [4, 3, 2, 1] where i + n <= tokens.count {
                let w = fold(tokens[i..<i + n].joined())
                if let b = bankWords[w] { out.append((b, i, i + n - 1)); i += n; hit = true; break }
            }
            if !hit { i += 1 }
        }
        return out
    }

    /// Dòng bạn bè nhắn để chuyển tiền (dán ở màn quét): "MB 0123456789 200k", "STK 1903 4567 8901 Techcombank NGUYEN VAN A".
    /// Cần một số tài khoản (6–19 chữ số liền, cho phép cách nhau bởi dấu cách / chấm / gạch). Ngân hàng nhận theo tên hoặc tên
    /// viết tắt; không rõ thì bin = nil (màn hình hỏi chọn ngân hàng). Số tiền đọc như ô nhập nhanh, nếu có
    static func fromText(_ text: String) -> VietQR? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t.count <= 300, !t.hasPrefix("000201") else { return nil }
        // Số tài khoản: một nhóm 6–19 chữ số ("0123456789", "107-8765-4321"), hoặc vài nhóm ngắn (≤ 5 chữ số) liền nhau cách bởi
        // dấu cách ("1903 4567 8901"). Không gộp số dài với số đứng sau: "0123456789 200k", "0987654321 1tr2" là STK + số tiền
        // "STK:0123456789", "NH:Vietcombank", "Momo/ZaloPay", "Vietcombank-CN" viết liền: tách ra
        let spaced = t.replacingOccurrences(of: #"(?<=\p{L})[:/\-](?=[\p{L}\d])"#, with: " ", options: .regularExpression)
        let tokens = spaced.split(whereSeparator: \.isWhitespace).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ",:;()")) }
        func digitsOnly(_ w: String) -> String? {
            guard let f = w.first, f.isNumber, w.allSatisfy({ $0.isNumber || $0 == "-" || $0 == "." }) else { return nil }
            // Kiểu tiền "1.500.000" không phải số tài khoản
            if w.wholeMatch(of: #/[0-9]{1,3}(?:\.[0-9]{3})+/#) != nil { return nil }
            return w.filter(\.isNumber)
        }
        // Chữ sau dãy số có phải đơn vị tiền không. So đúng dấu: "Ngân hàng" không phải "ngàn"; không dấu thì "ngan hang" cũng vậy
        func unitAt(_ i: Int, _ units: Set<String>) -> Bool {
            guard tokens.indices.contains(i) else { return false }
            let w = tokens[i].lowercased().precomposedStringWithCanonicalMapping
            if w == "ngan", i + 1 < tokens.count, fold(tokens[i + 1]) == "hang" { return false }
            return units.contains(w)
        }
        let thousands: Set<String> = ["k", "nghìn", "nghin", "ngàn", "ngan", "tr", "triệu", "trieu", "củ"]
        let anyUnit = thousands.union(["đ", "d", "₫", "đồng", "vnd", "vnđ"])
        var cands: [(acct: String, from: Int, to: Int)] = [], run: [String] = [], runStart = 0
        func closeRun(before i: Int) {
            // Nhóm cuối mà theo sau là đơn vị tiền ("1903 4567 8901 200 nghìn") là số tiền, không thuộc số tài khoản
            if run.count > 1, run.last!.count <= 3, unitAt(i, thousands) { run.removeLast() }
            let acct = run.joined()
            if (6...19).contains(acct.count) { cands.append((acct, runStart, runStart + run.count - 1)) }
            run = []
        }
        for (i, w) in tokens.enumerated() {
            let d = digitsOnly(w)
            if let d, d.count <= 5 {
                if run.isEmpty { runStart = i }
                run.append(d)
                continue
            }
            closeRun(before: i)
            if let d, (6...19).contains(d.count), !(d.hasSuffix("000") && !d.hasPrefix("0") && unitAt(i + 1, anyUnit)) { cands.append((d, i, i)) }
        }
        closeRun(before: tokens.count)
        // Nhiều dãy số: dãy đứng ngay sau "STK" / tên ngân hàng là số tài khoản, sau "SĐT" / "Zalo" là số điện thoại; còn lại lấy dãy dài hơn
        let banks = bankHits(tokens)
        func score(_ c: (acct: String, from: Int, to: Int)) -> Int {
            let before = c.from > 0 ? fold(tokens[c.from - 1]) : "", before2 = c.from > 1 ? fold(tokens[c.from - 2]) + before : ""
            var s = c.acct.count
            if ["stk", "tk", "sotk", "taikhoan", "account", "acc"].contains(where: { before == $0 || before2.hasSuffix($0) }) { s += 100 }
            if ["sdt", "dt", "zalo", "phone", "tel", "lh", "goi", "dienthoai", "lienhe", "hotline"].contains(where: { before == $0 || before2.hasSuffix($0) }) { s -= 100 }
            if banks.contains(where: { $0.to == c.from - 1 }) { s += 60 } else if banks.contains(where: { $0.from == c.to + 1 }) { s += 50 }
            return s
        }
        guard let pick = cands.max(by: { score($0) < score($1) }) else { return nil }
        let acct = pick.acct
        // Ngân hàng gần số tài khoản nhất; bằng nhau thì lấy tên đứng trước
        func gap(_ b: (bin: String, from: Int, to: Int)) -> Int { b.to < pick.from ? (pick.from - b.to) * 2 : (b.from - pick.to) * 2 + 1 }
        let bin = banks.filter { $0.to < pick.from || $0.from > pick.to }.min { gap($0) < gap($1) }?.bin
        // Số tiền: đọc như ô nhập nhanh trên phần còn lại, bỏ cả các dãy số khác (số điện thoại, tài khoản thứ hai) trừ dãy tròn nghìn
        // kiểu "200000"
        var skip = Set(pick.from...pick.to)
        for c in cands where !(c.from == c.to && c.acct.count <= 9 && !c.acct.hasPrefix("0") && c.acct.hasSuffix("000")) { skip.formUnion(c.from...c.to) }
        let rest = tokens.indices.filter { !skip.contains($0) }.map { tokens[$0] }.joined(separator: " ")
        // Số trơn dưới 1.000 không có đơn vị ("2 ly cafe") không phải số tiền chuyển khoản
        let amount = QuickParse.expense(rest).flatMap { $0.amount >= 1000 ? $0.amount : nil }
        let raw = "paste:\(bin ?? "?"):\(acct):\(amount ?? 0)"
        return VietQR(raw: raw, bin: bin, acct: acct, amount: amount, name: "", purpose: "")
    }
}

struct BankApp: Identifiable, Hashable {
    let id: String
    let name: String
    let scheme: String
    let fill: Bool
}

enum BankLauncher {
    /// Trang quay về sau khi chuyển khoản (VietQR chỉ nhận https). Trang này mở lại app bằng sochipay://
    static let returnURL = "https://hnaht95.github.io/Pay/back.html"

    /// Mở app ngân hàng. App có fill: chạy trang dl.vietqr.io trong khung web của app để lấy link có chữ ký, mở thẳng app (ACB One điền sẵn người nhận + số tiền).
    /// Link mở thẳng màn chuyển khoản theo mã QR của app ngân hàng: chính các link Zalo / ZaloPay dùng để giao mã VietQR cho app
    /// ngân hàng (không cần máy chủ hay chữ ký; theo bảng của các dự án mã nguồn mở caulongdi và 6pm, 10/2026). "{qr}" là mã
    /// VietQR đã mã hoá cho URL. Mã app (BankData.apps) → mẫu link
    static let qrPayLinks: [String: String] = [
        // ACB ONE: cả link kiểu applink lẫn acbone://ZaloPay/… đều chỉ mở màn quét QR (thử trên máy thật 22/10/2026), ACB cần
        // chữ ký đối tác: đi qua dl.vietqr.io trong khung web (link có chữ ký của Casso)
        "mb": "mbbank://applink?targetPage=QRPay&qrContent={qr}",
        "icb": "vietinbankipay://host.qrTransfer?targetPage=QRPay&qrContent={qr}",
        "tcb": "tcb://applink?targetPage=QRPay&qrContent={qr}",
        "vpb": "vpbankneo://applink?targetPage=DLPay&qrContent={qr}",
        "msb": "msbmbank://applink?targetPage=QRPay&qrContent={qr}",
        "bidv": "dl.bidvsmartbanking.vn://applink?targetPage=QRPay&qrContent={qr}",
        "ocb": "newomni-app://applink?targetPage=QRPay&qrContent={qr}",
        "vib-2": "myvib2://applink?targetPage=QRPay&qrContent={qr}",
        "timo": "timo://applink?targetPage=QRPay&qrContent={qr}",
        "cake": "cake.vn://zalopay?qr_value={qr}",
        "tpb": "hydro://ZaloPay/{qr}",
        "stb": "sacombankpay://zalopay?qr_value={qr}",
        "shb": "saha://zalopay?qr_value={qr}",
        "eib": "eximbankomnimobile://ZaloPay/{qr}",
        "pvcb": "pvcb://ZaloPay/{qr}",
    ]

    /// Mã VietQR đưa cho app ngân hàng: mã quét được giữ nguyên nếu đã đúng số tiền (mã cửa hàng thì luôn giữ nguyên);
    /// không thì dựng lại mã chuyển nhanh tới tài khoản với số tiền và nội dung
    static func payload(_ qr: VietQR, amount: Int?) -> String? {
        let raw = qr.raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let isQR = raw.hasPrefix("000201")
        if isQR, qr.amount == amount || amount == nil || amount == 0 || !raw.contains("QRIBFTTA") { return raw }
        guard let bin = qr.bin, let acct = qr.acct else { return isQR ? raw : nil }
        let note = plainName(qr.purpose).prefix(25)
        return MyQR(bin: bin, acct: acct, amount: amount ?? 0, note: String(note)).payload
    }

    @MainActor
    static func open(_ app: BankApp, qr: VietQR?, amount: Int?) async {
        // Mở thẳng màn chuyển khoản theo mã QR (nhanh, không qua web). App chưa cài thì đi tiếp các cách dưới
        if let tpl = qrPayLinks[app.id], let qr, let p = payload(qr, amount: amount),
           let q = p.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
           let u = URL(string: tpl.replacingOccurrences(of: "{qr}", with: q)), await UIApplication.shared.open(u) { return }
        // Cài đặt › "Mở màn quét QR của ACB": mở thẳng màn quét QR trong ACB ONE (tức thì, không qua Casso), quét lại mã là điền sẵn
        if app.id == "acb", UserDefaults.standard.bool(forKey: "acbScanMode"), let qr, let p = payload(qr, amount: amount),
           let q = p.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
           let u = URL(string: "acbone://ZaloPay/external/transactions/v1/qrcode?qrCode=\(q)"), await UIApplication.shared.open(u) { return }
        // Link có chữ ký đã lấy sẵn (hoặc đang lấy) ở màn xác nhận (BankPrefetch) cho đúng lần trả này: mở ngay / chờ nốt
        if let qr, let link = await BankPrefetch.shared.link(app: app, qr: qr, amount: amount), await UIApplication.shared.open(link) { return }
        if let qr, let acct = qr.acct, let url = cassoURL(app, qr: qr, amount: amount)?.absoluteString {
            // Từ 10/2026 trang dl.vietqr.io chỉ đưa link điền sẵn cho trình duyệt thật (trang tự chạy rồi đổi vé lấy link). Chạy chính
            // trang đó trong một khung web của app (không nhảy sang Safari, không phải bấm "Mở" thêm): trang chuyển sang link app
            // ngân hàng thì app bắt lấy và mở thẳng. Không được (mạng lỗi, hết lượt…) thì mở app ngân hàng trơn, chép sẵn số tài khoản
            UIPasteboard.general.string = acct
            if let u = URL(string: url), let link = await BankWebClaim.run(u, timeout: 8), await UIApplication.shared.open(link) { return }
            Store.shared.show(L("Đã chép số tài khoản %@. Dán vào app ngân hàng", acct))
            if let u = URL(string: app.scheme), await UIApplication.shared.open(u) { return }
            if let u = URL(string: url) { await UIApplication.shared.open(u) }   // app chưa cài: trang web dẫn tới App Store
            return
        }
        if let u = URL(string: app.scheme), await UIApplication.shared.open(u) { return }
        if let u = URL(string: "https://dl.vietqr.io/pay?app=\(app.id)") { await UIApplication.shared.open(u) }   // chưa cài app -> App Store
    }

    /// App này đi qua dl.vietqr.io (Casso) để điền sẵn: app có autofill mà không có link mở thẳng
    static func viaCasso(_ app: BankApp) -> Bool { app.fill && qrPayLinks[app.id] == nil }

    /// Link dl.vietqr.io cho một lần trả (nil nếu thiếu số tài khoản / ngân hàng)
    static func cassoURL(_ app: BankApp, qr: VietQR, amount: Int?) -> URL? {
        guard app.fill, let acct = qr.acct, let bin = qr.bin, let code = BankData.codes[bin] else { return nil }
        var url = "https://dl.vietqr.io/pay?app=\(app.id)&ba=\(enc(acct))@\(code)"
        if let amount, amount > 0 { url += "&am=\(amount)" }
        if !qr.purpose.isEmpty { url += "&tn=\(enc(qr.purpose))" }
        // dl.vietqr.io chỉ nhận tên người nhận gồm chữ không dấu, số và dấu cách: có dấu hay ký tự như - . & là báo
        // "invalid accountName" (đã thử 10/2026), cả lần chuyển hỏng. Bỏ dấu, bỏ ký tự lạ; không còn gì thì không gửi tên
        let bn = Self.plainName(qr.name)
        if !bn.isEmpty { url += "&bn=\(enc(bn))" }
        url += "&url=\(enc(returnURL))&fr=Payso"   // fr: tên app hiện trên màn chuyển của VietQR
        return URL(string: url)
    }

    /// "Nguyễn Văn Á - CN.1" → "NGUYEN VAN A CN 1"
    static func plainName(_ s: String) -> String {
        let folded = s.replacingOccurrences(of: "đ", with: "d").replacingOccurrences(of: "Đ", with: "D")
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "vi")).uppercased()
        let kept = String(folded.unicodeScalars.map { CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789").contains($0) ? Character($0) : " " })
        return kept.split(separator: " ").joined(separator: " ")
    }

    private static func enc(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? s
    }
}


/// Mở trang dl.vietqr.io trong một tấm web nhỏ của app (trình duyệt thật, người dùng thấy màn chuyển của VietQR) và chờ trang tự
/// chuyển sang link app ngân hàng (vd "acbone://…" có điền sẵn). Bắt link đó thay vì để khung web mở, rồi đóng tấm.
/// Trả về link bắt được, nil nếu quá hạn hoặc trang không chuyển (khi đó tấm cũng đóng)
@MainActor
final class BankWebClaim: NSObject, WKNavigationDelegate {
    private var done: CheckedContinuation<URL?, Never>?
    private weak var sheet: UIViewController?
    private static var current: BankWebClaim?

    static func run(_ url: URL, timeout: Double) async -> URL? {
        guard let top = topController() else { return nil }
        let me = BankWebClaim()
        current = me
        let web = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        web.navigationDelegate = me
        let vc = UIViewController()
        vc.view = web
        vc.sheetPresentationController?.detents = [.medium()]
        vc.sheetPresentationController?.prefersGrabberVisible = true
        me.sheet = vc
        top.present(vc, animated: true)
        web.load(URLRequest(url: url))
        let link = await withCheckedContinuation { (c: CheckedContinuation<URL?, Never>) in
            me.done = c
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(timeout))
                me.finish(nil)
            }
        }
        current = nil
        return link
    }

    private func finish(_ link: URL?) {
        guard let c = done else { return }
        done = nil
        sheet?.dismiss(animated: true)
        c.resume(returning: link)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard let u = action.request.url, let scheme = u.scheme?.lowercased() else { decisionHandler(.allow); return }
        if scheme == "http" || scheme == "https" || scheme == "about" || scheme == "data" { decisionHandler(.allow); return }
        // Link app ngân hàng: chỉ nhận link có kèm thông tin chuyển; link trơn ("acbone://", trang hết lượt) để phương án dự phòng lo
        decisionHandler(.cancel)
        finish(u.absoluteString.contains("?") || (u.host?.isEmpty == false) ? u : nil)
    }

    private static func topController() -> UIViewController? {
        guard var top = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first?.rootViewController else { return nil }
        while let p = top.presentedViewController { top = p }
        return top
    }
}


/// Lấy sẵn link có chữ ký của dl.vietqr.io ngay ở màn xác nhận khoản quét QR, trong lúc người dùng còn xem số tiền: trang của
/// VietQR chạy trong một khung nhỏ hiện rõ trên màn (đúng chính sách dùng miễn phí: người dùng thấy trang và dòng quảng cáo),
/// bắt được link app ngân hàng thì giữ lại cho chính lần trả đó (tối đa 2 phút). Bấm "Lưu & mở Bank" là mở ngay
@MainActor
final class BankPrefetch: NSObject, ObservableObject, WKNavigationDelegate {
    static let shared = BankPrefetch()
    enum State: Equatable { case idle, loading, ready, failed }
    @Published private(set) var state: State = .idle
    private(set) var key: String?
    private var got: URL?
    private var gotAt = Date.distantPast
    private var waiters: [CheckedContinuation<URL?, Never>] = []
    private var timeout: Task<Void, Never>?

    lazy var web: WKWebView = {
        let w = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        w.navigationDelegate = self
        w.scrollView.isScrollEnabled = false
        w.isOpaque = false
        return w
    }()

    static func key(_ app: BankApp, _ qr: VietQR, _ amount: Int?) -> String {
        [app.id, qr.bin ?? "", qr.acct ?? "", String(amount ?? 0), qr.purpose].joined(separator: "|")
    }

    /// Bắt đầu lấy link cho lần trả này (đã có / đang lấy đúng lần này thì thôi)
    func start(app: BankApp, qr: VietQR, amount: Int?) {
        let k = Self.key(app, qr, amount)
        if k == key, state == .loading || (state == .ready && Date().timeIntervalSince(gotAt) < 120) { return }
        guard let url = BankLauncher.cassoURL(app, qr: qr, amount: amount) else { return }
        finish(nil)
        key = k; got = nil; state = .loading
        web.load(URLRequest(url: url))
        timeout?.cancel()
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled, let self, self.state == .loading else { return }
            self.state = .failed
            self.finish(nil)
        }
    }

    /// Link của đúng lần trả này: có sẵn thì trả ngay, đang lấy thì chờ nốt (tối đa tới hạn 10 giây), không thì nil
    func link(app: BankApp, qr: VietQR, amount: Int?) async -> URL? {
        guard Self.key(app, qr, amount) == key else { return nil }
        if state == .ready, let got, Date().timeIntervalSince(gotAt) < 120 { return got }
        guard state == .loading else { return nil }
        return await withCheckedContinuation { waiters.append($0) }
    }

    func reset() {
        web.stopLoading()
        key = nil; got = nil; state = .idle
        finish(nil)
    }

    private func finish(_ link: URL?) {
        let w = waiters; waiters = []
        w.forEach { $0.resume(returning: link) }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard let u = action.request.url, let scheme = u.scheme?.lowercased() else { decisionHandler(.allow); return }
        if ["http", "https", "about", "data"].contains(scheme) { decisionHandler(.allow); return }
        decisionHandler(.cancel)
        timeout?.cancel()
        // Link trơn ("acbone://", hết lượt tự điền) không dùng: để lúc bấm đi đường dự phòng
        if u.absoluteString.contains("?") {
            got = u; gotAt = Date(); state = .ready
            finish(u)
        } else {
            state = .failed
            finish(nil)
        }
    }
}

/// Khung web hiện trang VietQR đang lấy link (người dùng thấy trang và dòng quảng cáo của VietQR)
struct BankPrefetchWeb: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView { BankPrefetch.shared.web }
    func updateUIView(_ v: WKWebView, context: Context) {}
}
