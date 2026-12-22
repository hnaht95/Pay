import AppIntents
import Foundation

/// Đọc thông báo biến động số dư của app ngân hàng / ví (VCB, Techcombank, MB, ACB, VPBank NEO, MoMo…): số tiền giao dịch,
/// tiền ra hay vào, nội dung chuyển khoản. Không đọc được số tiền giao dịch hoặc là tin OTP / khuyến mãi thì trả nil
enum BankNotice {
    struct Txn: Equatable { let amount: Int; let income: Bool; let note: String }

    /// Đơn vị tiền Việt đứng sau số; ngoại tệ / điểm / phần trăm đứng sau số thì đó không phải tiền đồng
    private static let unit = #"(?:vnd|₫|d\b|dong\b)"#
    private static let notVND = #"(?!\s?(?:usd|eur|jpy|gbp|sgd|aud|krw|thb|\$|€|diem|points?|xu\b|coins?|dam\b|sao\b|gb\b|mb\b|%))"#

    static func parse(_ raw: String) -> Txn? {
        let text = raw.replacingOccurrences(of: "\u{2212}", with: "-").replacingOccurrences(of: "\u{2013}", with: "-").precomposedStringWithCanonicalMapping
        let fold = folded(text)
        let signed = signedAmount(fold)
        guard isTransaction(text, fold, signed: signed != nil) else { return nil }
        if let signed { return Txn(amount: signed.amount, income: signed.income, note: note(text, fold, income: signed.income)) }

        // Không có dấu + / -: chữ cho biết hướng ("giảm", "thanh toán" / "tăng", "nhận") và số tiền đầu tiên không phải số dư
        let out = #"giam|bi tru|da tru|thanh toan|chi tieu|chuyen tien thanh cong|chuyen khoan thanh cong|chuyen di|da chuyen|vua chuyen|ghi no|debit|paid|payment|sent"#
        // "Người nhận", "tài khoản nhận", "xác nhận" không phải là mình nhận tiền
        let inn = #"tang|duoc cong|cong tien|cong vao|(?<!nguoi )(?<!ben )(?<!tk )(?<!khoan )(?<!xac )(?<!ghi )(?<!don vi )nhan|duoc chuyen|chuyen den|ghi co|credit|received"#
        let money = #"(?<![\w.,])(?:(?:vnd|₫)\s?(\d{1,3}(?:[.,]\d{3})++|\d{4,}+)(?:[.,]\d{1,2})?+(?!\d)|(\d{1,3}(?:[.,]\d{3})++|\d{4,}+)(?:[.,]\d{1,2})?+\s?"# + unit + ")"
        guard let m = matches(money, in: fold).first(where: { !afterBalance($0.range, in: fold) }),
              let v = Int((m.groups[0] + m.groups[1]).filter(\.isNumber)), v > 0, v <= maxAmount else { return nil }
        // "NGUYEN VAN A đã chuyển 500.000đ cho bạn": người khác chuyển cho mình
        if let sender = sender(text, fold) { return Txn(amount: v, income: true, note: sender) }
        // Chữ chỉ hướng gần số tiền nhất (đứng trước nó) quyết định
        let head = String(fold[..<m.range.lowerBound])
        let lastOut = lastMatch(out, in: head), lastIn = lastMatch(inn, in: head)
        guard lastOut != nil || lastIn != nil else { return nil }
        let income = (lastIn ?? -1) > (lastOut ?? -1)
        return Txn(amount: v, income: income, note: note(text, fold, income: income))
    }

    /// Số tiền lớn nhất còn nhận (12 chữ số, như màn nhập)
    private static let maxAmount = 999_999_999_999

    /// Bỏ dấu, chữ thường; dài bằng bản gốc tính theo ký tự
    private static func folded(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "vi")).replacingOccurrences(of: "đ", with: "d")
    }

    /// Số tiền có dấu + / - đứng riêng (không dính chữ số trước, như ngày "18-11-2026"): "PS: -50,000 VND", "+1.000.000đ".
    /// Số không có dấu phân cách ("-150000") thì phải có đơn vị tiền theo sau, hoặc đứng ngay sau nhãn ("GD:", "PS:", "So tien:") /
    /// số tài khoản: "Vietcombank - 19001234" là hotline, không phải tiền ra.
    /// Dò trên bản bỏ dấu: vị trí khớp dùng tiếp cho afterBalance(fold), dò trên văn bản có dấu thì lệch vị trí, có khi văng app
    private static func signedAmount(_ fold: String) -> (amount: Int, income: Bool)? {
        let p = #"(?<![\w.,])([+-])\s?(?:vnd|₫)?\s?(\d{1,3}(?:[.,]\d{3})++|\d{4,}+)(?:[.,]\d{1,2})?+(?!\d)"# + notVND
        var fee: (amount: Int, income: Bool)?
        for m in matches(p, in: fold) where !afterBalance(m.range, in: fold) {
            let digits = m.groups[1]
            if !digits.contains(where: { $0 == "." || $0 == "," }) {
                let hasUnit = fold[m.range.upperBound...].range(of: #"^\s?"# + unit, options: .regularExpression) != nil
                    || fold[m.range].contains("vnd") || fold[m.range].contains("₫")
                let labeled = tail(fold, m.range.lowerBound, 40)
                    .range(of: #"(?:\bgd|\bps|\bso tien(?: gd)?|\bphat sinh|\b(?:tk|stk|tai khoan|the)\s*[:.]?\s*[\dx*]*\d{3,}(?:\s*\(?vnd\)?)?)\s*[:=]?\s*$"#, options: .regularExpression) != nil
                guard hasUnit || labeled else { continue }
            }
            guard let v = Int(digits.filter(\.isNumber)), v > 0, v <= maxAmount else { continue }
            // "Phí giao dịch -1.100đ. TK 1234 -1.000.000đ": số tiền thật đứng sau, chỉ có phí thì mới lấy phí
            if tail(fold, m.range.lowerBound, 24).range(of: #"\bphi\b[^.;|\n]*$"#, options: .regularExpression) != nil {
                if fee == nil { fee = (v, m.groups[0] == "+") }
                continue
            }
            return (v, m.groups[0] == "+")
        }
        return fee
    }

    /// Đoạn tối đa `n` ký tự ngay trước vị trí `i`
    private static func tail(_ s: String, _ i: String.Index, _ n: Int) -> Substring {
        s[(s.index(i, offsetBy: -n, limitedBy: s.startIndex) ?? s.startIndex)..<i]
    }

    /// Người khác chuyển cho mình: "A đã chuyển ... cho bạn". Trả về tên người gửi ("" nếu không rõ), nil nếu không phải câu này
    private static func sender(_ text: String, _ fold: String) -> String? {
        guard fold.range(of: #"\bchuyen\b[^\n]*\b(?:cho|toi|den|vao)\s+(?:(?:tai khoan|tk|vi)\s+(?:[a-z0-9*]+\s+){0,2}?(?:cua\s+)?)?(?:ban|quy khach)\b(?=\s*(?:$|[.,;!:(\n|\d]|(?:so tien|qua|vao|luc|tu|voi|thanh cong|noi dung|nd|voi loi nhan)\b))"#,
                         options: .regularExpression) != nil,
              let r = fold.range(of: #"\s*\b(?:(?:da|vua|moi)\s+)+chuyen\b"#, options: .regularExpression) else { return nil }
        let who = String(text.prefix(fold.distance(from: fold.startIndex, to: r.lowerBound)))
            .components(separatedBy: CharacterSet(charactersIn: ":.!?\n|")).last?.trimmingCharacters(in: .whitespaces) ?? ""
        let f = strip(who)
        // "Bạn đã chuyển ...", "Tài khoản 1234 của bạn vừa chuyển ... vào ví của bạn" là tiền ra
        if f.range(of: #"^(?:ban|quy khach)\b|\b(?:cua ban|cua quy khach|tai khoan|tk)\b"#, options: .regularExpression) != nil { return nil }
        return String(who.prefix(80))
    }

    /// Thông báo có phải giao dịch đã xong không. App ngân hàng / ví gửi cả tin OTP, khuyến mãi ("nhận ngay 50.000đ"), nhắc hoá
    /// đơn, giao dịch lỗi: có số tiền nhưng không phải tiền đã ra / vào. Chữ trong phần nội dung chuyển khoản ("ND: dang ky hoc")
    /// là của người dùng, không xét là quảng cáo. Nhận khi:
    /// - số tiền có dấu + / - và có số dư
    /// - có số dư, và không phải lời nhắc trả nợ / cước, tin báo cáo, tin lỗi
    /// - có số tài khoản / thẻ hay câu báo xong ("thanh toán thành công", "vừa nhận"), và không có chữ quảng cáo / nhắc nợ
    static func isTransaction(_ text: String, _ fold: String, signed: Bool) -> Bool {
        var body = fold, bodyText = text
        if let r = fold.range(of: noteLabel, options: .regularExpression) {
            // Bỏ phần nội dung tới hết dòng / dấu "|" / ngoặc / câu (số dư có khi đứng sau nội dung)
            let end = fold[r.upperBound...].range(of: #"[|\n)]|\.\s|\b(?:so du|sdc?\s*[:=])"#, options: .regularExpression)?.lowerBound ?? fold.endIndex
            let lo = fold.distance(from: fold.startIndex, to: r.lowerBound), hi = fold.distance(from: fold.startIndex, to: end)
            body = String(fold[..<r.lowerBound]) + " " + String(fold[end...])
            bodyText = String(text.prefix(lo)) + " " + String(text.dropFirst(hi))
        }
        func has(_ p: String) -> Bool { body.range(of: p, options: .regularExpression) != nil }
        let balance = has(#"(?<!duy tri )(?<!kiem tra )(?<!nap them )\bso du\b(?! toi thieu| khong du)|\bsdc?\s*[:=]?\s*\d|\bbalance\b"#)
        // Câu dặn cuối tin "Không chia sẻ OTP" không phải là tin OTP. Chỉ bỏ qua câu đó khi tin có số dư: tin xác nhận thanh toán
        // ("Ma: 654321. Khong chia se ma OTP") cũng có câu này
        if !balance, has(#"\botps?\b"#) { return false }
        let noFooter = body.replacingOccurrences(of: #"\b(?:khong|dung|never|do not|don't)\s[^.;\n]{0,60}\botps?\b"#, with: " ", options: .regularExpression)
        if noFooter.range(of: #"\botp\b|ma xac thuc|ma xac nhan"#, options: .regularExpression) != nil
            || has(#"\botp\b[^\d.\n]{0,25}(?!1[89]00)\d{4,8}\b"#) { return false }
        if has(#"that bai|khong thanh cong|khong thuc hien duoc|bi tu choi|dang xu ly|cho xu ly|\bfailed\b|declined|unsuccessful"#) { return false }

        if signed, balance { return true }
        if has(#"\bbi loi\b|\bkhong du\b|\bda huy\b|\bhuy giao dich|\btong chi tieu|\bbao cao\b|\bhan muc\b[^.]{0,80}\btang\b|\bnhan don\b|dang thanh toan|de xac nhan"#) { return false }
        let done = #"(?:thanh toan|chuyen tien|chuyen khoan|nhan tien|giao dich|nap tien|rut tien) thanh cong|da thanh toan|vua thanh toan|da chuyen|vua chuyen|da nhan\b|vua nhan|bien dong so du|\byou(?:'ve| have)? (?:just )?(?:paid|received|sent)|\bsuccessful"#
        let acct = #"\b(?:tk|stk|tai khoan|the|card|account|acct)(?:\b|(?=\d))\s*(?:so\s*)?[:.]?\s*(?:[a-z]{2,12}\s)?[\dx*]*\d{3,}|[x*]{2,}\d{3,}"#

        let remind = #"nhac (?:no|thanh toan|cuoc|phi)|(?:can|phai|chua|hay|vui long|yeu cau|de nghi|moi) (?:quy khach )?(?:thanh toan|chuyen tien|chuyen khoan|dong|nap)|(?<!thanh toan )(?<!da )den han|sap het han|qua han|han thanh toan|thu ho\b|\bcod\b|duy tri so du|so du toi thieu|so du khong du"#
        if has(remind) || (!has(done) && has(#"\bcuoc (?:thang|phat sinh|vien thong|dien thoai|internet)"#)) { return false }
        if balance { return true }
        let promo = #"khuyen mai|uu dai|voucher|coupon|ma giam|giam gia|giam ngay|hoan tien|hoan toi|qua tang|nhan ngay|chi tu|lai suat|khoan vay|\bvay (?:tieu dung|tin chap|online|nhanh|ngay|von|len)|mo the|mo tai khoan|dang ky|mien phi|co hoi|trung thuong|tich diem|diem thuong|flash sale|cho (?:hoa don|don(?: hang)?) tu|\d\s?%"#
        if has(promo) || isGift(bodyText, body, acct) { return false }
        return has(acct) || has(done)
    }

    /// "Tặng 50.000đ" là quảng cáo, "tăng 500.000đ" là tiền vào: có dấu thì phân biệt theo dấu. Viết không dấu thì "tang" đứng ngay
    /// sau số tài khoản mới là tăng ("TK 1234 vua tang 500.000")
    private static func isGift(_ text: String, _ fold: String, _ acct: String) -> Bool {
        let low = text.lowercased()
        if low.contains("tặng") { return true }
        if low.contains("tăng") { return false }
        guard fold.range(of: #"\btang\s+(?:ngay|ban|vnd|\d)"#, options: .regularExpression) != nil else { return false }
        return fold.range(of: "(?:" + acct + #")(?:\s+cua\s+(?:ban|quy khach))?\s*(?:\b(?:vua|da|duoc)\s+)*tang\b"#, options: .regularExpression) == nil
    }

    /// Số dư sau giao dịch ghi trong thông báo, nil nếu không có: dấu nhận ra cùng một giao dịch khi app và SMS cùng báo
    static func balance(_ raw: String) -> Int? {
        let fold = folded(raw.precomposedStringWithCanonicalMapping)
        // "Số dư TK 1012345678 -50,000 VND ... Số dư 950,000": số tài khoản sau chữ "Số dư TK" và số có dấu + / - không phải số dư
        let p = #"(?:\bso du(?: vi| tai khoan| tk)?(?=\s*[:=])|\bso du|\bsdc?|\bbalance|\bavailable|\bhan muc(?= con lai| kha dung))(?: con lai| kha dung| hien tai| cuoi(?: ky)?| moi| sau gd)?(?:\s+(?:cua\s+)?(?:tk|tai khoan|the|vi)\s+(?:[a-z]{2,12}\s+)?[\dx*]{3,}+(?![.,]\d))?+\s*[:=]?\s*(?:(?:la|con|vnd|₫)\s*)*(\d{1,3}(?:[.,]\d{3})++|\d++)(?:[.,]\d{1,2})?+(?!\d)"#
        return matches(p, in: fold).first.flatMap { Int($0.groups[0].filter(\.isNumber)) }
    }

    /// Số dư ghi trong tin là số dư khả dụng / hạn mức (có thể khác số dư thường của cùng giao dịch ở tin kia)
    static func isAvailable(_ raw: String) -> Bool {
        folded(raw.precomposedStringWithCanonicalMapping).range(of: #"kha dung|available|han muc con lai"#, options: .regularExpression) != nil
    }

    private static let noteLabel = #"\b(?:nd|noi dung(?: gd| giao dich)?|description|desc|content)\s*:"#

    /// Nội dung giao dịch: phần sau "ND:", "Nội dung:", "Description:", "GD:" (đến hết dòng / dấu "|"); ví điện tử không có
    /// nhãn thì "cho X" / "từ X" (X viết hoa); không có cả hai thì đoạn chữ cuối cùng không có số (VPBank NEO để nội dung trơn
    /// sau số dư). Bỏ mã tham chiếu đầu nội dung kiểu "MBVCB.1234567.", dấu cách thừa, rồi bỏ phần chữ mặc định của lệnh chuyển
    static func note(_ text: String, _ fold: String, income: Bool) -> String {
        var start: Int?
        var bracketed = false, labeled = false
        // Bản bỏ dấu dài bằng văn bản gốc tính theo ký tự (bỏ dấu, đ → d không đổi số ký tự)
        // "GD:" có app dùng cho nội dung (ACB), có app dùng cho số tiền (MB "GD: -35,000VND"): xét sau cùng, bỏ khi theo sau là số
        if let r = fold.range(of: noteLabel, options: .regularExpression)
            ?? fold.range(of: #"\bgd\s*:(?!\s*[+-]?\s*\d)"#, options: .regularExpression) {
            labeled = true
            start = fold.distance(from: fold.startIndex, to: r.upperBound)
            // Agribank để nội dung trong ngoặc "(ND: ...)": cắt ở dấu đóng ngoặc
            bracketed = fold[..<r.lowerBound].last == "("
        } else if let r = text.range(of: #"\b(?:(?:cho\s+|tới\s+|đến\s+)?[Nn]gười nhận\s*:?|cho|tới|đến|từ)\s+(?=[\p{Lu}0-9])"#, options: .regularExpression) {
            start = text.distance(from: text.startIndex, to: r.upperBound)
        }
        var s: String
        if let start, start <= text.count {
            s = String(text[text.index(text.startIndex, offsetBy: start)...])
            if let cut = s.firstIndex(where: { "|\n".contains($0) || (bracketed && $0 == ")") }) { s = String(s[..<cut]) }
            // Không có nhãn "ND:" thì tên người nhận / cửa hàng hết ở cuối câu ("cho LE VAN C. Số tiền: ...")
            if !labeled, let cut = s.range(of: ". ") { s = String(s[..<cut.lowerBound]) }
        } else {
            // Không nhãn: đoạn cuối (tách theo dòng, "|", ";", ". ") có chữ, không có số, không phải chữ mẫu của ngân hàng
            let parts = text.components(separatedBy: CharacterSet(charactersIn: "|\n;"))
                .flatMap { $0.components(separatedBy: ". ") }
            s = parts.last(where: { p in
                let f = strip(p)
                return p.contains(where: \.isLetter) && !p.contains(where: \.isNumber)
                    && f.range(of: #"so du|tai khoan|bien dong|giao dich|thong bao|\btk\b|\bvnd\b|\botp\b"#, options: .regularExpression) == nil
            }) ?? ""
        }
        if let r = s.range(of: #"^\s*[A-Z]{2,}[.\-]?\d{4,}[.\-]\d+[.\-]?"#, options: .regularExpression) { s.removeSubrange(r) }
        s = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " .,;:-"))
        return String(plain(s, income: income).prefix(80))
    }

    /// Bỏ chữ mặc định ngân hàng điền khi chuyển khoản: "NGUYEN VAN THANH chuyen tien an sang" → "an sang". Tên viết hoa đứng
    /// trước "chuyen tien" / "chuyen khoan" / "CK" là người gửi: khoản chi thì đó là chính mình nên bỏ, khoản thu thì giữ tên người
    /// gửi ("NGUYEN VAN A chuyen tien" → "NGUYEN VAN A"). Tên viết hoa không kèm chữ chuyển tiền (cửa hàng "HIGHLANDS COFFEE") giữ
    static func plain(_ s: String, income: Bool) -> String {
        let boiler = #"(?i:chuyen tien|chuyen khoan|chuyển tiền|chuyển khoản|ck|ct|tra tien|trả tiền)\b"#
        var out = s
        // Tên viết hoa (phân biệt hoa thường, chữ cái lẻ "B" cũng tính) ngay trước chữ chuyển tiền
        if let r = out.range(of: #"^((?:\p{Lu}+\s+){2,6}?)"# + boiler, options: .regularExpression),
           let name = out.range(of: #"^(?:\p{Lu}+\s+){2,6}?(?="# + boiler + ")", options: .regularExpression) {
            let who = out[name].trimmingCharacters(in: .whitespaces)
            out = String(out[r.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: " .,;:-"))
            if income { out = out.isEmpty ? who : who + " · " + out }
        } else if let r = out.range(of: "^" + boiler, options: .regularExpression) {
            out = String(out[r.upperBound...])
        }
        return out.trimmingCharacters(in: CharacterSet(charactersIn: " .,;:-"))
    }

    /// Số đứng ngay sau "Số dư:" / "SD:" / "Số dư khả dụng" (chỉ cách bởi dấu hai chấm, khoảng trắng, "VND"): là số dư, không
    /// phải tiền giao dịch
    private static func afterBalance(_ r: Range<String.Index>, in fold: String) -> Bool {
        tail(fold, r.lowerBound, 40).range(of: #"(?:\bhan muc(?: con lai| kha dung| tin dung| the)*(?: la| con)?|\bdu no(?: hien tai| the)?|so du(?: kha dung| hien tai| cuoi(?: ky)?| tk| moi| sau gd)?|\bsdc?|balance|available)\s*[:=]?\s*(?:la\s*)?(?:vnd\s*|₫\s*)?$"#,
                                           options: .regularExpression) != nil
    }

    private static func lastMatch(_ p: String, in s: String) -> Int? {
        matches(#"\b(?:"# + p + #")\b"#, in: s).last.map { s.distance(from: s.startIndex, to: $0.range.lowerBound) }
    }

    private struct Hit { let range: Range<String.Index>; let groups: [String] }
    private static func matches(_ p: String, in s: String) -> [Hit] {
        guard let re = try? NSRegularExpression(pattern: p, options: [.caseInsensitive]) else { return [] }
        return re.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap { m in
            guard let r = Range(m.range, in: s) else { return nil }
            let g = (1..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } ?? "" }
            return Hit(range: r, groups: g)
        }
    }
}

/// Sổ nhớ các giao dịch vừa tự ghi, để một giao dịch được báo nhiều lần (Ví, thông báo app, SMS) chỉ thành một khoản:
/// - hai thông báo có số dư: cùng số dư là một giao dịch, khác số dư là hai (hai ly cà phê 45.000đ liền nhau)
/// - thiếu số dư: so nội dung; một bên trống nội dung thì coi là cùng một giao dịch
/// - một khoản chỉ ghép với một lần quẹt Ví: lần quẹt thứ hai ở cửa hàng khác là khoản mới
/// Chỉ trên máy này, giữ trong `window`. Khoản đã bị người dùng xoá vẫn nhớ, tin đến sau không ghi lại nó
struct AutoLog: Codable, Equatable {
    struct Fact: Codable, Equatable {
        var note: String
        var balance: Int?
        /// `balance` là số dư khả dụng
        var available = false
    }
    struct Entry: Codable, Equatable {
        var id: String
        var amount: Int
        var income: Bool
        var t: Double
        /// Các thông báo ngân hàng đã ghép vào khoản này
        var bank: [Fact] = []
        /// Cửa hàng của lần quẹt Ví đã ghép (chữ thường); nil: chưa có lần quẹt nào
        var shop: String?

        mutating func add(_ f: Fact) { if !bank.contains(f) { bank.append(f) } }
    }
    var entries: [Entry] = []

    /// Tin báo cách nhau không quá khoảng này (ms) mới có thể là cùng giao dịch
    static let window: Double = 3 * 60 * 1000

    private func near(_ amount: Int, _ income: Bool, _ now: Double) -> [Int] {
        entries.indices.filter { entries[$0].amount == amount && entries[$0].income == income && abs(now - entries[$0].t) < Self.window }
            .sorted { abs(now - entries[$0].t) < abs(now - entries[$1].t) }
    }

    /// Chắc chắn giống / chắc chắn khác / có thể giống
    private enum Same { case yes, no, maybe }
    private static func compare(_ a: Fact, _ b: Fact) -> Same {
        if let x = a.balance, let y = b.balance { 
            if x == y { return .yes }
            // Một tin ghi số dư, tin kia ghi số dư khả dụng: khác nhau cũng chưa nói lên gì, so tiếp nội dung
            if a.available == b.available { return .no }
        }
        let m = key(a.note), n = key(b.note)
        if m.isEmpty || n.isEmpty { return .maybe }
        // Một bên bị cắt bớt ("cafe sang" / "MBVCB cafe sang"); chữ quá ngắn ("an" trong "thanh toan") thì không tính
        return m == n || (min(m.count, n.count) >= 5 && (m.contains(n) || n.contains(m))) ? .yes : .no
    }
    private static func key(_ s: String) -> String { strip(s).filter { $0.isLetter || $0.isNumber } }

    /// Khoản đã ghi của giao dịch trong thông báo này (ghép luôn vào khoản đó), nil nếu là giao dịch mới
    mutating func pairBank(_ f: Fact, amount: Int, income: Bool, now: Double) -> String? {
        var maybe: Int?
        for i in near(amount, income, now) {
            let known = entries[i].bank
            // So với tin cùng có số dư trước: đó là bằng chứng chắc nhất
            let strong = known.filter { $0.balance != nil && f.balance != nil }
            let all = (strong.isEmpty ? known : strong).map { Self.compare(f, $0) }
            if all.contains(.yes) { entries[i].add(f); return entries[i].id }
            // Khoản chưa có thông báo nào ghép vào được ưu tiên hơn khoản đã có
            if all.isEmpty ? (maybe == nil || !entries[maybe!].bank.isEmpty) : (maybe == nil && all.contains(.maybe)) { maybe = i }
        }
        guard let i = maybe else { return nil }
        entries[i].add(f)
        return entries[i].id
    }

    /// Khoản đã ghi của lần quẹt Ví này. again: tự động hoá chạy lại đúng lần quẹt đó; không thì khoản do thông báo ngân hàng ghi
    /// trước, cần bổ sung tên cửa hàng, danh mục, dấu thẻ
    mutating func pairWallet(_ shop: String, amount: Int, income: Bool, now: Double) -> (id: String, again: Bool)? {
        let shop = shop.lowercased(), c = near(amount, income, now)
        if let i = c.first(where: { entries[$0].shop == shop }) { return (entries[i].id, true) }
        guard let i = c.first(where: { entries[$0].shop == nil }) else { return nil }
        entries[i].shop = shop
        return (entries[i].id, false)
    }

}

/// Lưu sổ trên máy
extension AutoLog {
    private static let storeKey = "autoLog"

    /// Sổ đang có. Khoản tự ghi gần đây mà sổ không biết (bản trước ghi, hoặc máy khác ghi rồi đồng bộ về) thì thêm vào,
    /// coi như chưa rõ nội dung
    static func load(_ all: [Expense], now: Double) -> AutoLog {
        var log = UserDefaults.standard.data(forKey: storeKey).flatMap { try? JSONDecoder().decode(AutoLog.self, from: $0) } ?? AutoLog()
        log.entries.removeAll { abs(now - $0.t) >= window }
        let have = Set(log.entries.map(\.id))
        for e in all where abs(now - e.t) < window && !have.contains(e.id) {
            let wallet = e.id.hasPrefix(CardPaymentIntent.idPrefix), bank = e.id.hasPrefix(BankNoticeIntent.idPrefix)
            guard wallet || bank else { continue }
            log.entries.append(Entry(id: e.id, amount: e.a, income: e.isIncome, t: e.t,
                                     bank: bank ? [Fact(note: "", balance: nil)] : [], shop: wallet ? (e.n ?? "").lowercased() : nil))
        }
        return log
    }

    func save() {
        if let d = try? JSONEncoder().encode(self) { UserDefaults.standard.set(d, forKey: Self.storeKey) }
    }
}

/// Tự ghi từ thông báo ngân hàng: trong app Phím tắt > Tự động hoá > Thông báo, chọn các app ngân hàng / ví, thêm tác vụ
/// "Ghi từ thông báo ngân hàng" của Payso và gán Thông báo vào ô Nội dung. Mỗi thông báo biến động số dư là một khoản chi / thu.
/// Cùng giao dịch đã tự ghi (từ thông báo khác hoặc từ giao dịch thẻ trong Ví) trong 3 phút thì không ghi lại (xem AutoLog)
struct BankNoticeIntent: AppIntent {
    static let title = LocalizedStringResource("Ghi từ thông báo ngân hàng", table: "Intents")
    static let description = IntentDescription(LocalizedStringResource("Đọc thông báo biến động số dư của app ngân hàng hoặc ví và ghi khoản chi / thu. Dùng trong Tự động hoá > Thông báo: gán Thông báo vào ô Nội dung.", table: "Intents"))
    static let openAppWhenRun = false

    @Parameter(title: LocalizedStringResource("Nội dung", table: "Intents"))
    var text: String

    static var parameterSummary: some ParameterSummary { Summary("Ghi từ \(\.$text)", table: "Intents") }

    static let idPrefix = "bank-"
    /// Lần cuối tự động hoá chạy (giây từ 1970): Cài đặt dựa vào đây để báo đã cài xong chưa
    static let lastRunKey = "bankNoticeLast"

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.lastRunKey)
        guard UserDefaults.standard.bool(forKey: "proActive") else {
            return .result(dialog: IntentDialog(stringLiteral: L("Tự ghi từ thông báo ngân hàng cần Payso Pro. Mở Payso để nâng cấp.")))
        }
        guard let t = BankNotice.parse(text) else {
            return .result(dialog: IntentDialog(stringLiteral: L("Không phải thông báo giao dịch, không ghi.")))
        }
        let store = Store.shared
        let now = Date().timeIntervalSince1970 * 1000
        let fact = AutoLog.Fact(note: t.note, balance: BankNotice.balance(text), available: BankNotice.isAvailable(text))
        var log = AutoLog.load(store.all, now: now)
        if log.pairBank(fact, amount: t.amount, income: t.income, now: now) != nil {
            log.save()
            return .result(dialog: IntentDialog(stringLiteral: L("Đã ghi %@ rồi, không ghi lại.", fmt(t.amount))))
        }
        // Ghi chú không đoán được thì dò từ khoá trên cả thông báo ("an sang" lọt ở chỗ ngân hàng không gắn nhãn)
        var cat = t.income ? store.guessIncome(t.note) : store.guessCategory(t.note)
        if !t.income, cat == "khac" { cat = Category.guess(text) }
        let note = t.note.isEmpty ? (t.income ? L("Được chuyển") : L("Chuyển khoản")) : t.note
        let id = store.add(amount: t.amount, note: note, cat: cat, toast: false, idPrefix: Self.idPrefix)
        guard !store.writeFailed else { return .result(dialog: IntentDialog(stringLiteral: Store.writeError)) }
        log.entries.append(.init(id: id, amount: t.amount, income: t.income, t: now, bank: [fact], shop: nil))
        log.save()
        return .result(dialog: IntentDialog(stringLiteral: t.income ? L("Đã ghi khoản thu %@.", fmt(t.amount)) : L("Đã ghi %@ %@.", fmt(t.amount), note)))
    }
}
