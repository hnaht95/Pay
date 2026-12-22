#if DEBUG
import CloudKit
import Foundation

/// Bộ kiểm tra logic chạy ngay trong app (chỉ bản Debug): "-selfTest YES" khi mở app trên máy ảo. Dùng đúng Store, CSVImport,
/// Settle của app trên dữ liệu thật của máy ảo (xoá sạch trước khi chạy). Kết quả ghi ra Documents/selftest.txt và log.
@MainActor
enum SelfTest {
    private static var out: [String] = []
    private static var failed = 0

    private static func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        if !ok { failed += 1 }
        out.append((ok ? "✓ " : "✗ ") + name + (ok ? "" : "  — " + detail()))
    }

    static func runIfAsked(store: Store) {
        guard UserDefaults.standard.bool(forKey: "selfTest") else { return }
        out = []; failed = 0
        store.eraseAll()

        // MARK: Đoán chi / thu
        let notIncome = ["trả lương giúp việc", "lì xì cho cháu", "gift for mom", "pay loan interest", "đóng tiền lương hưu cho mẹ"]
        for s in notIncome { check("chi, không phải thu: \(s)", !Category.isIncome(store.guessEntry(s)), store.guessEntry(s)) }
        let income = ["nhận lương", "lương tháng 10", "được chuyển", "tiền thưởng tết", "hoàn tiền"]
        for s in income { check("khoản thu: \(s)", Category.isIncome(store.guessEntry(s)), store.guessEntry(s)) }
        check("giao dịch thẻ luôn là chi: Phở Lương Sơn", !Category.isIncome(store.guessCategory("Phở Lương Sơn")))

        // Dán số tài khoản (màn quét › Dán STK): ngân hàng, số tài khoản, số tiền
        let pastes: [(String, String?, String, Int?)] = [
            ("MB 0123456789 200k", "970422", "0123456789", 200_000),
            ("STK 1903 4567 8901 Techcombank NGUYEN VAN A", "970407", "190345678901", nil),
            ("vcb 1012345678 - 1.500.000", "970436", "1012345678", 1_500_000),
            ("Vietinbank: 107-8765-4321, 350k tiền ăn", "970415", "10787654321", 350_000),
            ("MB Bank 9999888877", "970422", "9999888877", nil),
            ("0987654321 1tr2", nil, "0987654321", 1_200_000),
            ("Techcombank 1903 4567 8901 200 nghìn", "970407", "190345678901", 200_000),
            ("Techcombank 1903 4567 8901 200k", "970407", "190345678901", 200_000),
            ("STK 1012345678 VCB, SĐT 0987654321, 200k", "970436", "1012345678", 200_000),
            ("STK 1012345678 VCB, SĐT 0987654321", "970436", "1012345678", nil),
            ("Zalo 0987654321 BIDV 12345678", "970418", "12345678", nil),
            ("BIDV 12510001234567 hoặc MoMo 0987654321", "970418", "12510001234567", nil),
            ("MoMo 0987654321 hoặc BIDV 12510001234567", "970418", "12510001234567", nil),
            ("Bao Viet Bank 0123456789", "970438", "0123456789", nil),
            ("2 ly cafe 70k vcb 1012345678", "970436", "1012345678", 70_000),
            ("vcb 1012345678 200000", "970436", "1012345678", 200_000),
            ("1903 4567 8901 Ngân hàng Techcombank", "970407", "190345678901", nil),
            ("1903 4567 8901 Ngan hang Techcombank", "970407", "190345678901", nil),
            ("0071 0001 23456 Ngân hàng Vietcombank", "970436", "0071000123456", nil),
            ("Số tài khoản: 0987654321\nNgân hàng: MB Bank\nChủ TK: TRAN VAN D", "970422", "0987654321", nil),
            ("STK 1012345678 ngân hàng Vietcombank 500k", "970436", "1012345678", 500_000),
            ("MB 0123456789 DONG THI HOA", "970422", "0123456789", nil),
            ("MB 0123456789 Đồng Văn Tú", "970422", "0123456789", nil),
            ("NH:Vietcombank STK:1012345678", "970436", "1012345678", nil),
            ("Vietcombank-CN HCM 1012345678", "970436", "1012345678", nil),
            ("vcb 1012345678 phòng 302 1500000", "970436", "1012345678", 1_500_000),
            ("Hạnh 0987654321 VCB 1012345678", "970436", "1012345678", nil),
        ]
        for (t, bin, acct, amt) in pastes {
            let q = VietQR.fromText(t)
            check("dán STK: \(t)", q?.bin == bin && q?.acct == acct && q?.amount == amt,
                  "\(q?.bin ?? "nil") \(q?.acct ?? "nil") \(q?.amount.map(String.init) ?? "nil")")
        }
        check("dán chữ không có STK → nil", VietQR.fromText("ăn trưa 35k") == nil)
        // Máy tính trong màn nhập: kết quả rất lớn / rất âm không được văng
        for (x, want) in [("1−9999999999×9999999999", nil), ("9999999999×9999999999", nil), ("5−10", 0), ("120×3520+15000", 437_400), ("5÷0", nil)] as [(String, Int?)] {
            check("máy tính: \(x)", Calc.value(x) == want, "\(Calc.value(x) ?? -1)")
        }
        // Học danh mục cho đúng câu
        store.learnCategory("trả lương giúp việc", "hd")
        check("đã học: trả lương giúp việc → hd", store.guessEntry("trả lương giúp việc") == "hd", store.guessEntry("trả lương giúp việc"))
        store.learnCategory("mẹ cho", "in-nhan")
        check("đã học: mẹ cho → in-nhan", store.guessEntry("mẹ cho") == "in-nhan", store.guessEntry("mẹ cho"))

        // MARK: Số dư, thẻ tín dụng
        check("chưa đặt số dư thì nil", store.balance == nil)
        store.setBalance(1_000_000)
        check("đặt số dư 1.000.000", store.balance == 1_000_000, "\(store.balance ?? -1)")
        store.add(amount: 100_000, note: "an trua", cat: "an", toast: false)
        check("chi 100k → 900k", store.balance == 900_000, "\(store.balance ?? -1)")
        store.add(amount: 200_000, note: "uniqlo", cat: "mua", credit: true, toast: false)
        check("quẹt thẻ 200k: số dư giữ 900k", store.balance == 900_000, "\(store.balance ?? -1)")
        check("chi tiêu thẻ 200k", store.cardDebt == 200_000, "\(store.cardDebt)")
        check("quẹt thẻ vẫn là chi tiêu tháng", store.monthItems(Date()).contains { $0.isCredit && $0.a == 200_000 })
        store.payCard(300_000)
        check("trả thẻ 300k: chi tiêu thẻ về 0", store.cardDebt == 0, "\(store.cardDebt)")
        check("trả thẻ 300k: số dư 600k", store.balance == 600_000, "\(store.balance ?? -1)")
        check("trả thẻ không tính là chi", !store.items.contains { $0.isCardPay })
        store.add(amount: 50_000, note: "grab", cat: "di", credit: true, toast: false)
        check("trả dư không bù cho lần quẹt sau: chi tiêu thẻ 50k", store.cardDebt == 50_000, "\(store.cardDebt)")
        store.add(amount: 5_000_000, note: "nhận lương", cat: "in-luong", toast: false)
        check("khoản thu cộng số dư: 5.600.000", store.balance == 5_600_000, "\(store.balance ?? -1)")
        store.add(amount: 70_000, note: "x", cat: "in-luong", credit: true, toast: false)
        check("khoản thu không mang dấu thẻ tín dụng", store.all.last?.cr == nil)
        // Bỏ / đánh dấu thẻ tín dụng
        if let e = store.items.first(where: { $0.n == "grab" }) {
            store.setCredit(e, false)
            check("bỏ dấu thẻ: chi tiêu thẻ 0, số dư trừ 50k", store.cardDebt == 0 && store.balance == 5_620_000, "debt \(store.cardDebt) bal \(store.balance ?? -1)")
            if let e2 = store.items.first(where: { $0.n == "grab" }) { store.setCredit(e2, true) }
            check("đánh dấu lại: chi tiêu thẻ 50k", store.cardDebt == 50_000, "\(store.cardDebt)")
        }
        // Điều chỉnh số dư
        let before = store.balance ?? 0
        store.setBalance(before - 20_000)
        check("điều chỉnh số dư giảm 20k", store.balance == before - 20_000, "\(store.balance ?? -1)")
        check("2 lần điều chỉnh, trả thẻ không nằm trong đó", store.adjusts.count == 2 && store.cardPays.count == 1,
              "adjusts \(store.adjusts.count) pays \(store.cardPays.count)")

        // MARK: Lặp hằng tháng giữ dấu thẻ
        if let e = store.items.first(where: { $0.n == "uniqlo" }) {
            store.repeatMonthly(e)
            check("lặp hằng tháng giữ dấu thẻ tín dụng", store.rules.values.contains { $0.src == e.id && $0.cr == true })
        }

        // MARK: CSV xuất rồi nhập lại
        if let url = store.exportCSV() {
            if case .success(let r) = CSVImport.read(url, store: store) {
                check("nhập lại file vừa xuất: không có khoản mới", r.items.isEmpty, "\(r.items.count) khoản mới")
                check("nhập lại: các dòng trả thẻ / điều chỉnh bị bỏ qua (không thành khoản chi)", !r.items.contains { $0.a == 300_000 })
            } else { check("đọc file CSV vừa xuất", false) }
            // Nhập vào sổ trống: dấu thẻ giữ nguyên, trả thẻ không thành khoản chi
            let saved = store.all
            store.eraseAll()
            if case .success(let r) = CSVImport.read(url, store: store) {
                check("sổ trống: quẹt thẻ giữ dấu thẻ tín dụng", r.items.contains { $0.isCredit && $0.a == 200_000 })
                check("sổ trống: trả thẻ 300k không thành khoản chi", !r.items.contains { $0.a == 300_000 })
                check("sổ trống: khoản thu 5tr là khoản thu", r.items.contains { $0.isIncome && $0.a == 5_000_000 })
            } else { check("đọc CSV vào sổ trống", false) }
            _ = saved
        }
        func csv(_ text: String) -> CSVImport.Result? {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("selftest-\(UUID().uuidString).csv")
            try? text.write(to: url, atomically: true, encoding: .utf8)
            if case .success(let r) = CSVImport.read(url, store: store) { return r }
            return nil
        }
        let r1 = csv("Ngày,Tiền vào,Tiền ra,Ghi chú\n01/10/2026,15000000,,Lương\n02/10/2026,,35000,cà phê\n")
        check("CSV Tiền vào / Tiền ra: lương là khoản thu", r1?.items.contains { $0.isIncome && $0.a == 15_000_000 } == true, "\(r1?.items.map { "\($0.a) \($0.c)" } ?? [])")
        check("CSV Tiền vào / Tiền ra: cà phê là khoản chi", r1?.items.contains { !$0.isIncome && $0.a == 35_000 } == true)
        let r2 = csv("Ngày,Giờ,Số tiền,Ghi chú\n12/10/2026,08:00,35000,cà phê\n12/10/2026,15:00,35000,cà phê\n")
        check("CSV hai dòng giống nhau cùng ngày: nhập cả hai", r2?.items.count == 2, "\(r2?.items.count ?? -1)")
        let r3 = csv("Ngày,Số tiền,Ghi chú\n15/07/26,50000,test\n")
        let y = r3?.items.first.map { Calendar.current.component(.year, from: $0.date) }
        check("CSV năm hai chữ số 15/07/26 → 2026", y == 2026, "\(y ?? -1)")

        let r4 = csv("Ngày;Số tiền;Ghi chú\r\n12/10/2026;35000;cà phê, trà, bánh, kẹo\r\n13/10/2026;40000;a,b,c\r\n")
        check("CSV Windows (CRLF, chấm phẩy)", r4?.items.count == 2 && r4?.items.contains { $0.n == "cà phê, trà, bánh, kẹo" } == true, "\(r4?.items.count ?? -1)")
        let r5 = csv("Ngày,Loại,Số tiền,Ghi chú\n01/10/2026,Lương,15000000,\n02/10/2026,Ăn uống,35000,phở\n")
        check("CSV cột Loại chứa danh mục: lương là thu, ăn uống là chi", r5?.incomes == 1 && r5?.spends == 1, "\(r5?.incomes ?? -1) \(r5?.spends ?? -1)")
        for n in ["Lương thực", "Lương giúp việc", "Thưởng thức ẩm thực"] { check("CSV: \(n) không phải thu", !CSVImport.isIncomeName(n)) }
        for n in ["Lương", "Tiền lương", "Lương tháng 12", "Thưởng", "Salary"] { check("CSV: \(n) là thu", CSVImport.isIncomeName(n)) }
        for (x, want) in [("1,5 triệu", 1_500_000), ("-35k", -35_000), ("VND -50,000", -50_000), ("50.000-", -50_000), ("(50.000)", -50_000), ("1.234.567 ₫", 1_234_567), ("35 nghìn", 35_000)] as [(String, Int)] {
            check("CSV số tiền \(x)", CSVImport.amount(x) == want, "\(CSVImport.amount(x) ?? 0)")
        }
        let r6 = csv("Ngày,Số tiền,Ghi chú\n01/10/2026,1234567890123456,mã GD\n02/10/2026,35000,phở\n")
        check("CSV số quá lớn bị bỏ", r6?.items.count == 1 && r6?.skipped == 1)
        let odd = "Ngày,Số tiền,Danh mục,Ghi chú\n05/10/2026,77000,Thú cưng,\n"
        if let r = csv(odd) { store.importItems(r.items) }
        check("CSV nhập lại dòng không ghi chú, danh mục lạ: trùng", csv(odd)?.items.isEmpty == true)

        // MARK: Hai máy, file hỏng
        syncTests(store)

        // MARK: Số tiền giao dịch thẻ (Phím tắt Ví)
        let amounts: [(String, Int?)] = [("₫35.000", 35_000), ("35,000.00 VND", 35_000), ("35000", 35_000), ("1.234.567 ₫", 1_234_567),
                                         ("VND 1,234,567.89", 1_234_567), ("35.000,00 ₫", 35_000), ("-35.000 ₫", -35_000),
                                         ("−120,000 VND", -120_000), ("(50.000 ₫)", -50_000), ("₫ -1 000 000", -1_000_000), ("VND", nil), ("", nil)]
        for (s, v) in amounts { check("số tiền thẻ \"\(s)\" → \(v.map(String.init) ?? "nil")", CardPaymentIntent.parse(s) == v, "\(CardPaymentIntent.parse(s) ?? -1)") }
        for s in ["Refund", "Hoàn tiền", "hoàn", "Shopee - hoàn tiền", "REFUND Apple"] { check("hoàn tiền: \(s)", CardPaymentIntent.isRefund(s)) }
        for s in ["Hoàn Kiếm Coffee", "Highlands", ""] { check("không phải hoàn tiền: \(s)", !CardPaymentIntent.isRefund(s)) }
        // Thông báo biến động số dư: số tiền giao dịch (không lấy số dư), tiền ra / vào, nội dung
        let notices: [(String, BankNotice.Txn?)] = [
            ("Số dư TK VCB 1012345678 -50,000 VND lúc 18-11-2026 10:05:12. Số dư 1,234,567 VND. Ref MBVCB.1234567.abc. ND: thanh toan Pho Thin",
             .init(amount: 50_000, income: false, note: "thanh toan Pho Thin")),
            ("Số dư TK VCB 1234 +2,000,000 VND lúc 18-11-2026 08:00:00. Số dư 3,234,567 VND. ND: NGUYEN VAN A chuyen tien",
             .init(amount: 2_000_000, income: true, note: "NGUYEN VAN A")),
            ("TK 19031234567890\nSố tiền: -125,000 VND\nSố dư: 4,500,000 VND\nND: Highlands Coffee",
             .init(amount: 125_000, income: false, note: "Highlands Coffee")),
            ("TK 0123xxx789|GD: -35,000VND 18/11/26 12:01|SD: 980,000VND|ND: grab an trua",
             .init(amount: 35_000, income: false, note: "grab an trua")),
            ("ACB: TK 12345(VND) - 80,000 luc 10:00 18/11/2026. So du 1,234,567. GD: CK cafe sang",
             .init(amount: 80_000, income: false, note: "cafe sang")),
            ("Tài khoản 1234 vừa giảm 250.000 VND vào 18/11/2026 19:30. Số dư khả dụng: 5.000.000 VND. Nội dung: tien dien thang 11",
             .init(amount: 250_000, income: false, note: "tien dien thang 11")),
            ("Bạn đã thanh toán thành công 45.000đ cho Circle K", .init(amount: 45_000, income: false, note: "Circle K")),
            ("Nhận tiền thành công +300.000đ từ TRAN THI B", .init(amount: 300_000, income: true, note: "TRAN THI B")),
            ("Mã OTP của bạn là 123456, giao dịch 1.000.000 VND", nil),
            ("Ưu đãi hoàn tiền 20% tại Shopee đến hết 30/11", nil),
            // VPBank NEO: nội dung trơn sau số dư, mở đầu bằng tên người gửi + "chuyen tien"
            ("Tài khoản 150239966 -5,000 VND lúc 18:21 25/11/2026. Số dư 4,252,200 VND. NGUYEN VAN THANH chuyen tien an sang",
             .init(amount: 5_000, income: false, note: "an sang")),
            ("TK 150239966 | -106,000 VND | 13:35 25/11/2026 | SD: 4,257,200 VND | ND: NGUYEN VAN THANH chuyen tien",
             .init(amount: 106_000, income: false, note: "")),
            ("TK 150239966 +300,000 VND. SD 4,552,200 VND. ND: TRAN THI B CK tra tien lau", .init(amount: 300_000, income: true, note: "TRAN THI B · tra tien lau")),
            ("TK 150239966 -45,000 VND. SD 4,207,200 VND. ND: HIGHLANDS COFFEE", .init(amount: 45_000, income: false, note: "HIGHLANDS COFFEE")),
            ("Bạn vừa thanh toán 45.000đ cho Circle K", .init(amount: 45_000, income: false, note: "Circle K")),
            // Hoàn tiền thật có số dư: vẫn ghi
            ("TK 150239966 +20,000 VND. SD 4,227,200 VND. ND: Hoan tien Shopee", .init(amount: 20_000, income: true, note: "Hoan tien Shopee")),
            // Có số tiền nhưng không phải giao dịch đã xong: không ghi
            ("Nhận ngay 50.000đ khi mở thẻ tín dụng hôm nay", nil),
            ("MoMo tặng bạn voucher 100.000đ, dùng trước 30/11", nil),
            ("Thanh toán hoá đơn điện 350.000đ trước ngày 25 để tránh phí trễ hạn", nil),
            ("Hoá đơn internet tháng 11: 220.000đ đã đến hạn", nil),
            ("Giao dịch chuyển tiền 500.000 VND không thành công", nil),
            ("Giảm -30.000đ cho đơn từ 99.000đ, chỉ hôm nay", nil),
            ("Bạn có 1 lời mời nhận 200.000đ từ bạn bè", nil),
            ("Lãi suất tiết kiệm 6% cho khoản gửi từ 10.000.000đ", nil),
            ("Tổng chi tiêu tháng 11 của bạn là 5.400.000đ", nil),
            // SMS biến động số dư (tự động hoá Tin nhắn, iOS 18 / 26)
            ("SD TK 0071000123456 -200,000VND luc 12-12-2026 09:15:01. SD 1,500,000VND. Ref MBVCB.1234567.abc. ND: an trua com tam",
             .init(amount: 200_000, income: false, note: "an trua com tam")),
            ("TK 19031234567890 So tien GD:-150,000 So du:2,350,000 ND: thanh toan grab", .init(amount: 150_000, income: false, note: "thanh toan grab")),
            ("BIDV: TK1234567890 tai BIDV -100,000VND vao 10:20 13/12/2026. So du:5,000,000VND. ND: tien dien T12",
             .init(amount: 100_000, income: false, note: "tien dien T12")),
            ("Agribank: 13/12 10:20 TK 1234567890123: -50,000VND (ND: chuyen tien an trua). SD: 3,450,000VND.",
             .init(amount: 50_000, income: false, note: "an trua")),
            ("VietinBank:13/12/2026 10:20|TK:1234567890|GD:-500,000VND|SDC:2,000,000VND|ND:tien nha",
             .init(amount: 500_000, income: false, note: "tien nha")),
            ("Sacombank 13/12/2026 10:20 TK 0201xxxx1234 PS: -75,000 VND So du kha dung: 1,925,000 VND ND: Highlands Coffee",
             .init(amount: 75_000, income: false, note: "Highlands Coffee")),
            ("TPBank: 13/12/26;10:20 TK: xxxx1234 PS:+3,000,000VND SD: 8,000,000VND ND: LE THI C chuyen tien thang 12",
             .init(amount: 3_000_000, income: true, note: "LE THI C · thang 12")),
            ("Vietcombank: Ma OTP cua Quy khach la 654321. Giao dich 2,000,000 VND. Khong chia se ma OTP", nil),
            ("TPBank: Uu dai hoan 50,000VND khi thanh toan QR tai Circle K. Chi tiet LH 1900xxxx", nil),
            ("BIDV: Khoan vay 50,000,000VND den han thanh toan ngay 20/12. Vui long thanh toan dung han", nil),
            // Code review 19/12: có dấu, số tiền ở cuối (từng văng app vì vị trí lệch giữa bản có dấu và bản bỏ dấu)
            ("Tài khoản 1234 đã được ghi có ở đây với nhiều chữ có dấu ở đầu đây này rồi tiền về +2,000,000đ",
             .init(amount: 2_000_000, income: true, note: "")),
            ("NGUYỄN VĂN THANH chuyển tiền ăn sáng. TK 1234 -30,000đ", .init(amount: 30_000, income: false, note: "ăn sáng")),
            ("TK 1234 -30,000d. SD 100,000d. NGUYỄN VĂN THANH chuyển tiền ăn sáng", .init(amount: 30_000, income: false, note: "ăn sáng")),
            // Hotline sau dấu "-" không phải số tiền
            ("Vietcombank - 19001234: TK 0071000123456 -100,000 VND ND: cafe", .init(amount: 100_000, income: false, note: "cafe")),
            // Giao dịch thật không có số dư: nội dung có chữ "vay", "tăng 500.000", số TK viết liền, "đã chuyển"
            ("Chuyen tien thanh cong 2.000.000d toi TK 0123456 noi dung tra no vay",
             .init(amount: 2_000_000, income: false, note: "")),
            ("TK 1234 vua tang 500.000 VND tu NGUYEN VAN A", .init(amount: 500_000, income: true, note: "")),
            ("BIDV: TK1234567890 tai BIDV -45,000VND luc 10:00 ND: tra tien", .init(amount: 45_000, income: false, note: "")),
            ("Bạn đã chuyển 500.000đ cho người nhận TRAN VAN B", .init(amount: 500_000, income: false, note: "TRAN VAN B")),
            // Vẫn là quảng cáo
            ("Vay tiêu dùng lên tới 500.000.000đ, lãi suất ưu đãi. Đăng ký ngay", nil),
            ("Tặng 50.000đ cho bạn mới mở tài khoản", nil),
            // Review 22/12: các mẫu bản 1.0.1 đọc sai
            ("NGUYEN VAN A đã chuyển 500.000đ cho bạn", .init(amount: 500_000, income: true, note: "NGUYEN VAN A")),
            ("MoMo: Trần Thị B vừa chuyển 200.000đ vào ví của bạn", .init(amount: 200_000, income: true, note: "Trần Thị B")),
            ("Bạn đã chuyển 500.000đ cho Ban Quản Lý", .init(amount: 500_000, income: false, note: "Ban Quản Lý")),
            ("HD SAISON: Hop dong vay 123456789 can thanh toan 2,000,000 VND truoc 25/12", nil),
            ("Shopee vừa tặng 50.000đ cho TK 0987654321", nil),
            ("Shopee vua tang 50.000d cho TK 0987654321", nil),
            ("TK 19031234567890 So tien GD:-150000 So du:2350000 ND: grab", .init(amount: 150_000, income: false, note: "grab")),
            ("TK 1234 -50000₫. SD 100000₫", .init(amount: 50_000, income: false, note: "")),
            ("TK 1234 tăng 500.000đ", .init(amount: 500_000, income: true, note: "")),
            ("Thanh toán thành công 45.000₫ cho Circle K", .init(amount: 45_000, income: false, note: "Circle K")),
            ("Chuyển tiền thành công. Người nhận: LE VAN C. Số tiền: 300.000đ", .init(amount: 300_000, income: false, note: "LE VAN C")),
            ("TK 1234 -120,000 VND, tich luy +1.000 diem. SD 900,000 VND", .init(amount: 120_000, income: false, note: "")),
            ("Tích +1.000 điểm. TK 1234 -120,000 VND. SD 900,000 VND", .init(amount: 120_000, income: false, note: "")),
            ("Card 1234 -1,000.00 USD at Amazon. Balance 5,000.00 USD", nil),
            ("TK 1234 -200,000VND. SD 1,000,000VND. ND: dang ky hoc tieng anh", .init(amount: 200_000, income: false, note: "dang ky hoc tieng anh")),
            ("TK 1234 -200,000VND luc 10:00. SD 1,000,000VND. Khong chia se OTP cho bat ky ai", .init(amount: 200_000, income: false, note: "")),
            ("You have paid VND 45,000 to GRAB", .init(amount: 45_000, income: false, note: "")),
            ("Vietcombank: Quy khach vui long duy tri so du toi thieu 50,000 VND", nil),
            ("Viettel: Cuoc thang 12 cua TK 0987654321 la 250.000d. Vui long thanh toan", nil),
            ("SPX: Don hang 123456 thu ho 150.000d dang giao, TK 0987654321", nil),
            ("Hạnh yêu cầu chuyển tiền 200.000đ vào TK 123456", nil),
            // Thử chéo 22/12
            ("Uu dai: The VIB 1234 -50,000VND cho don tu 500,000VND tai WinMart", nil),
            ("Khuyen mai nap tien TK 0987654321 +50.000d khi nap tu 100.000d", nil),
            ("TK vay 1234567: -1,850,000 VND den han 25/12. Vui long thanh toan", nil),
            ("SHOPEE: Thanh toan 2,000,000 VND the 1234. Ma: 654321. Khong chia se ma OTP cho bat ky ai", nil),
            ("Quy khach dang thanh toan 2,000,000 VND the 1234, nhap 654321 de xac nhan. Khong chia se OTP", nil),
            ("Tài khoản VCB 1234567 của bạn vừa chuyển 200.000đ vào ví của bạn", .init(amount: 200_000, income: false, note: "")),
            ("MoMo: Bạn đã thanh toán thành công 220.000đ cước internet FPT", .init(amount: 220_000, income: false, note: "")),
            ("The 4123xxxx5678 vua thanh toan 19.99 USD tai APPLE.COM. Han muc con lai 29,000,000 VND", nil),
            ("The 4123xxxx5678 vua thanh toan 250,000 VND tai GRAB. Han muc con lai 29,000,000 VND", .init(amount: 250_000, income: false, note: "")),
            ("Lê Văn C đã chuyển cho bạn 100.000đ", .init(amount: 100_000, income: true, note: "Lê Văn C")),
            ("Lê Văn C đã chuyển 100.000đ đến ví MoMo của bạn", .init(amount: 100_000, income: true, note: "Lê Văn C")),
            ("Cake: Hạnh vừa chuyển cho bạn 200.000đ. Số dư 1.200.000đ", .init(amount: 200_000, income: true, note: "Hạnh")),
            ("Số dư ví của bạn không đủ để thanh toán 260.000đ", nil),
            ("Thanh toán 260.000đ bị lỗi. Số dư 100.000đ", nil),
            ("Bạn đã huỷ giao dịch thanh toán 260.000đ. TK 123456", nil),
            ("Báo cáo tháng 12: Tổng chi tiêu 5.000.000đ, số dư 2.000.000đ", nil),
            ("Shop đã nhận đơn hàng 250.000đ của bạn", nil),
            ("Hạn mức chuyển tiền của TK 123456 đã được tăng lên 100.000.000 VND/ngày", nil),
            ("Mua sam bang the VIB 1234: -200.000d cho hoa don tu 1.000.000d. Chi tiet LH 18008180", nil),
            ("Bạn có tiền về! Hạnh đã chuyển 200.000đ cho bạn qua MoMo", .init(amount: 200_000, income: true, note: "Hạnh")),
            ("Phí giao dịch -1.100đ. TK 1234567 -1.000.000đ. SD 5.000.000đ", .init(amount: 1_000_000, income: false, note: "")),
            ("Chuyển khoản thành công 300.000 VND đến LE VAN C", .init(amount: 300_000, income: false, note: "LE VAN C")),
        ]
        for (t, want) in notices {
            let got = BankNotice.parse(t)
            check("thông báo NH: \(t.suffix(40))", got == want, "\(got.map { "\($0.amount) \($0.income) [\($0.note)]" } ?? "nil")")
        }
        for (t, want) in [("TK 1 -45,000 VND. SD 955,000 VND", 955_000), ("GD:-45000 So du:955000", 955_000),
                          ("Số dư TK VCB 1012 -50,000 VND. Số dư 1,234,567 VND", 1_234_567), ("Bạn đã thanh toán 45.000đ", nil),
                          ("Số dư TK 1012345678 -50,000 VND lúc 10:00. Số dư 950,000 VND", 950_000), ("So du TK 1012345678 la 950,000 VND", 950_000),
                          ("Đã thanh toán 45.000đ. Số dư ví: 955.000đ", 955_000), ("The 4123 chi tieu 45,000 VND. Han muc con lai 29,541,000 VND", 29_541_000)] as [(String, Int?)] {
            check("số dư trong thông báo: \(t)", BankNotice.balance(t) == want, "\(BankNotice.balance(t) ?? -1)")
        }
        // Chống ghi trùng: mỗi dòng là một chuỗi tin đến liền nhau (45.000đ), số cuối là số khoản phải có
        typealias F = AutoLog.Fact
        enum In { case bank(String, Int?), wallet(String) }
        func entries(_ ins: [In], gap: Double = 5) -> Int {
            var log = AutoLog(), n = 0
            for (i, x) in ins.enumerated() {
                let t = 1e12 + Double(i) * gap * 1000
                switch x {
                case .bank(let note, let bal):
                    if log.pairBank(F(note: note, balance: bal), amount: 45_000, income: false, now: t) != nil { continue }
                    log.entries.append(.init(id: "b\(i)", amount: 45_000, income: false, t: t, bank: [F(note: note, balance: bal)]))
                case .wallet(let shop):
                    if log.pairWallet(shop, amount: 45_000, income: false, now: t) != nil { continue }
                    log.entries.append(.init(id: "w\(i)", amount: 45_000, income: false, t: t, shop: shop.lowercased()))
                }
                n += 1
            }
            return n
        }
        for (name, ins, want) in [
            ("app + SMS cùng số dư, khác nội dung", [.bank("cafe", 955_000), .bank("MBVCB cafe sang", 955_000)], 1),
            ("hai giao dịch thật, nội dung trống, khác số dư", [.bank("", 955_000), .bank("", 910_000)], 2),
            ("hai giao dịch thật, cùng nội dung, khác số dư", [.bank("cafe", 955_000), .bank("cafe", 910_000)], 2),
            ("hai giao dịch, mỗi cái app + SMS", [.bank("", 955_000), .bank("cafe", 955_000), .bank("", 910_000), .bank("cafe", 910_000)], 2),
            ("xen kẽ: app 1, app 2, SMS 1, SMS 2", [.bank("", 955_000), .bank("", 910_000), .bank("x", 955_000), .bank("y", 910_000)], 2),
            ("thiếu số dư, một bên trống nội dung", [.bank("cafe", 955_000), .bank("", nil)], 1),
            ("thiếu số dư, khác nội dung", [.bank("cafe", nil), .bank("an sang", nil)], 2),
            ("Ví rồi thông báo rồi SMS", [.wallet("Circle K"), .bank("POS", 955_000), .bank("the 1234", 955_000)], 1),
            ("thông báo rồi Ví", [.bank("POS", 955_000), .wallet("Circle K")], 1),
            ("Ví chạy lại", [.wallet("Circle K"), .wallet("circle k")], 1),
            ("hai lần quẹt hai cửa hàng, mỗi lần một thông báo", [.wallet("Circle K"), .bank("", 955_000), .wallet("Highlands"), .bank("", 910_000)], 2),
            ("hai thông báo rồi hai Ví", [.bank("", 955_000), .bank("", 910_000), .wallet("Circle K"), .wallet("Highlands")], 2),
            ("hai Ví rồi hai thông báo", [.wallet("Circle K"), .wallet("Highlands"), .bank("", 955_000), .bank("", 910_000)], 2),
            ("Ví một lần, thông báo hai giao dịch", [.wallet("Circle K"), .bank("", 955_000), .bank("", 910_000)], 2),
        ] as [(String, [In], Int)] {
            check("chống trùng: \(name)", entries(ins) == want, "\(entries(ins))")
        }
        check("chống trùng: cách 4 phút là khoản khác", entries([.bank("cafe", nil), .bank("cafe", nil)], gap: 240) == 2)
        // Ví báo sau thông báo ngân hàng: khoản lấy tên cửa hàng, dấu thẻ
        let bid = store.add(amount: 45_000, note: "POS 1234", cat: "khac", toast: false, idPrefix: BankNoticeIntent.idPrefix)
        store.enrich(bid, shop: "Highlands Coffee", cat: store.guessCategory("Highlands Coffee"), credit: true)
        let en = store.all.first { $0.id == bid }
        check("Ví bổ sung khoản ngân hàng: tên, danh mục, thẻ", en?.n == "Highlands Coffee" && en?.c == store.guessCategory("Highlands Coffee") && en?.isCredit == true, "\(String(describing: en))")
        check("thông báo NH \"an sang\" → Ăn uống", store.guessCategory("an sang") == "an", store.guessCategory("an sang"))
        check("thông báo NH không nhãn: dò cả thông báo → Ăn uống",
              Category.guess("TK 150239966 | -5,000 VND | NGUYEN VAN THANH chuyen tien an sang") == "an")

        // MARK: Chia tiền nhóm
        for (amt, n) in [(100_000, 3), (1, 3), (999_999, 7), (50_000, 4)] {
            let ids = (0..<n).map { "m\($0)" }
            let parts = Settle.parts(amt, ids, fixed: [:], seed: "seed")
            check("chia \(amt) cho \(n) người cộng đủ", parts.values.reduce(0, +) == amt, "\(parts.values.reduce(0, +))")
        }
        let fixedParts = Settle.parts(300_000, ["a", "b", "c"], fixed: ["a": 200_000], seed: "s")
        check("số riêng: a 200k, b và c chia 100k", fixedParts["a"] == 200_000 && fixedParts.values.reduce(0, +) == 300_000, "\(fixedParts)")
        let over = Settle.parts(100_000, ["a", "b"], fixed: ["a": 200_000], seed: "s")
        check("số riêng lớn hơn tổng: chia đều", over.values.reduce(0, +) == 100_000, "\(over)")
        let net = Settle.balances([HouseSpend(id: "s1", amount: 300_000, note: "", payer: "a", shares: ["a", "b", "c"], date: Date(), cat: "an", fixed: [:])],
                                  [HouseSettle(id: "p1", from: "b", to: "a", amount: 100_000, date: Date(), status: "ok"),
                                   HouseSettle(id: "p2", from: "c", to: "a", amount: 100_000, date: Date(), status: "no")])
        check("số dư nhóm: a +100k, b 0, c −100k (lần trả bị báo chưa nhận không tính)", net["a"] == 100_000 && net["b"] == 0 && net["c"] == -100_000, "\(net)")
        let tr = Settle.transfers(net)
        check("gợi ý trả: c → a 100k", tr.count == 1 && tr[0].from == "c" && tr[0].to == "a" && tr[0].amount == 100_000, "\(tr)")

        // MARK: Nói vào nhóm: ai trả, chia cho ai
        var g = HouseGroup(zone: CKRecordZone.ID(zoneName: "selftest"), scope: .private, isOwner: true, name: "Tùng của")
        g.members = [HouseMember(id: "c", name: "Minh"), HouseMember(id: "h", name: "Hạnh"), HouseMember(id: "v", name: "Vy"),
                     HouseMember(id: "x", name: "Khoa")]
        g.me = "c"
        func roles(_ t: String) -> String {
            let r = House.speechRoles(t, in: g)
            return "\(r.rest)|\(r.payer ?? "-")|\((r.shares ?? []).joined(separator: ","))"
        }
        for (t, want) in [("ăn lẩu 500k Hạnh trả", "ăn lẩu 500k|h|"),
                          ("500k lẩu chia cho tôi với Hạnh", "500k lẩu|-|c,h"),
                          ("chia đôi với Vy 200k cafe", "200k cafe|-|c,v"),
                          ("do khoa trả 300k taxi chia Khoa, Vy và mình", "300k taxi|x|x,v,c"),
                          ("Minh trả 100k", "100k|c|"),
                          ("chia đều 300k", "300k|-|"),
                          ("ăn lẩu 500k", "ăn lẩu 500k|-|")] {
            check("nhóm, câu nói: \(t)", roles(t) == want, roles(t))
        }
        for (t, want, off) in [("ăn trưa 315 nghìn, giảm giá 82 nghìn", "ăn trưa 315 nghìn", 82_000),
                               ("cơm 200k mã giảm 30k", "cơm 200k", 30_000),
                               ("ăn trưa 315 nghìn", "ăn trưa 315 nghìn", 0)] {
            let d = House.speechDiscount(t)
            check("giảm giá trong câu: \(t)", d.rest == want && d.discount == off, "\(d.rest) | \(d.discount)")
        }

        store.eraseAll()
        let report = "SELFTEST \(failed == 0 ? "PASS" : "FAIL \(failed)")\n" + out.joined(separator: "\n")
        print(report)
        let url = URL.documentsDirectory.appending(path: "selftest.txt")
        try? report.write(to: url, atomically: true, encoding: .utf8)
    }

    /// Đồng bộ hai máy (máy này nhận bản của "máy kia") và đọc sổ hỏng / chưa đọc được
    private static func syncTests(_ store: Store) {
        store.eraseAll()
        let cal = Calendar.current, now = Date(), ms = now.timeIntervalSince1970 * 1000
        let key = Store.monthKey(now)
        let run = String(UUID().uuidString.prefix(6))   // mã riêng mỗi lần chạy: dấu xoá của lần trước còn trong sổ
        let rule = Rule(id: "R1\(run)", a: 3_000_000, n: "tien nha", c: "hd", day: 1, minute: 0, start: key, src: nil, on: true, u: ms - 9e6)
        let auto = Expense(id: "r-R1\(run)-\(key)", t: cal.dateInterval(of: .month, for: now)!.start.timeIntervalSince1970 * 1000, a: 3_000_000, n: "tien nha", c: "hd")
        // Máy này: ghi tay, kỳ đã đánh dấu 0. Máy kia: tự ghi
        let hand = Expense(id: "hand", t: ms - 1000, a: 3_000_000, n: "tien nha", c: "hd")
        store.absorbForTest(Backup(items: [hand], memo: nil, deleted: [auto.id: 0], rules: ["R1\(run)": rule]))
        store.absorbForTest(Backup(items: [auto], memo: nil, rules: ["R1\(run)": rule]))
        check("2 máy: khoản định kỳ tự ghi + ghi tay chỉ còn khoản ghi tay", store.all.filter { $0.a == 3_000_000 }.map(\.id) == ["hand"], "\(store.all.map(\.id))")
        // Nhận lại bản cũ của máy kia: khoản tự ghi không sống lại
        store.absorbForTest(Backup(items: [auto], memo: nil, rules: ["R1\(run)": rule]))
        check("2 máy: nhận lại bản cũ không làm khoản sống lại", !store.all.contains { $0.id == auto.id })
        // Chiều ngược lại: máy này tự ghi, máy kia có khoản ghi tay và dấu 0
        store.eraseAll()
        let rule2 = Rule(id: "R2\(run)", a: 3_000_000, n: "tien nha", c: "hd", day: 1, minute: 0, start: key, src: nil, on: true, u: ms + 1000)
        var auto2 = auto; auto2.id = "r-R2\(run)-\(key)"
        var hand2 = hand; hand2.id = "hand2"
        store.absorbForTest(Backup(items: [auto2], memo: nil, rules: ["R2\(run)": rule2]))
        store.absorbForTest(Backup(items: [hand2], memo: nil, deleted: [auto2.id: 0], rules: ["R2\(run)": rule2]))
        check("2 máy (chiều ngược): chỉ còn khoản ghi tay", store.all.map(\.id) == ["hand2"], "\(store.all.map(\.id))")
        // Hai khoản định kỳ giống hệt đặt ở hai máy, mỗi máy tự ghi một khoản và đánh dấu 0 khoản kia: không được mất cả hai
        store.eraseAll()
        let ra = Rule(id: "RA\(run)", a: 3_000_000, n: "tien nha", c: "hd", day: 1, minute: 0, start: key, src: nil, on: true, u: ms + 2000)
        let rb = Rule(id: "RB\(run)", a: 3_000_000, n: "tien nha", c: "hd", day: 1, minute: 0, start: key, src: nil, on: true, u: ms + 2000)
        var ia = auto; ia.id = "r-RA\(run)-\(key)"
        var ib = auto; ib.id = "r-RB\(run)-\(key)"
        store.absorbForTest(Backup(items: [ia], memo: nil, deleted: [ib.id: 0], rules: ["RA\(run)": ra, "RB\(run)": rb]))
        store.absorbForTest(Backup(items: [ib], memo: nil, deleted: [ia.id: 0], rules: ["RA\(run)": ra, "RB\(run)": rb]))
        check("2 máy, 2 khoản lặp giống hệt: không mất khoản nào", !store.all.isEmpty, "\(store.all.map(\.id))")
        // Đồng hồ từng chạy nhanh một ngày: xoá / sửa vẫn thắng bản cũ khi gộp
        store.eraseAll()
        let ahead = Expense(id: "ahead", t: ms, a: 10_000, n: "x", c: "an", u: ms + 86_400_000)
        store.absorbForTest(Backup(items: [ahead], memo: nil))
        var fixed = ahead; fixed.a = 20_000
        store.update(fixed)
        store.absorbForTest(Backup(items: [ahead], memo: nil))
        check("đồng hồ lệch: sửa không bị hoàn lại", store.all.first { $0.id == "ahead" }?.a == 20_000)
        let edited = store.all.first { $0.id == "ahead" }!
        store.remove(id: "ahead", toast: false)
        store.absorbForTest(Backup(items: [edited], memo: nil))
        check("đồng hồ lệch: xoá không sống lại", !store.all.contains { $0.id == "ahead" })

        // Sổ hỏng: cất riêng, lấy bản sao gần nhất, không ghi đè
        store.eraseAll()
        store.add(amount: 12_345, note: "giu lai", cat: "an", toast: false)
        let url = store.ledgerURLForTest, dir = url.deletingLastPathComponent(), fm = FileManager.default
        let spare = dir.appendingPathComponent("pay-truoc.json")
        func broken() -> [String] { ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasPrefix("pay-hong-") } }
        for f in broken() { try? fm.removeItem(at: dir.appendingPathComponent(f)) }
        try? fm.removeItem(at: spare)
        store.reloadForTest()
        check("đọc được sổ thì có bản sao", fm.fileExists(atPath: spare.path) && store.all.contains { $0.a == 12_345 })
        try? Data("{hong".utf8).write(to: url)
        store.reloadForTest()
        check("sổ hỏng: lấy lại từ bản sao", store.all.contains { $0.a == 12_345 })
        store.reloadForTest()
        check("sổ hỏng: mở lại lần nữa vẫn còn dữ liệu", store.all.contains { $0.a == 12_345 })
        try? fm.removeItem(at: url)
        store.reloadForTest()
        check("mất pay.json: lấy lại từ bản sao", store.all.contains { $0.a == 12_345 })
        check("sổ hỏng: file hỏng được cất riêng", broken().count == 1, "\(broken())")
        for f in broken() { try? fm.removeItem(at: dir.appendingPathComponent(f)) }
        // Chưa đọc được (máy chưa mở khoá): ghi khoản mới không đè sổ cũ, đọc được thì gộp
        store.add(amount: 1, note: "a", cat: "an", toast: false)
        let good = try? Data(contentsOf: url)
        try? fm.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        store.reloadForTest()
        store.add(amount: 54_321, note: "luc khoa", cat: "an", toast: false)
        check("chưa đọc được sổ: báo chưa lưu, không đè", store.writeFailed)
        try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        check("chưa đọc được sổ: file cũ còn nguyên", (try? Data(contentsOf: url)) == good)
        store.show("x") {}
        check("chưa lưu được: thanh báo lỗi vẫn có Hoàn tác", store.toast?.error == true && store.toast?.undo != nil)
        store.catchUpRecurring()
        check("mở lại app: tự lưu lại", !store.writeFailed)
        store.reloadForTest()
        check("đọc được rồi: gộp cả khoản cũ và khoản mới", [12_345, 54_321].allSatisfy { a in store.all.contains { $0.a == a } } && !store.writeFailed, "\(store.all.map(\.a))")
        // Ghi câu cho hôm qua: trả về đúng khoản vừa ghi; hoàn tác nhập CSV có mốc trưa nay không sống lại
        let q = store.quickAdd("hôm qua 77k phở", toast: false)
        check("ghi câu hôm qua trả đúng khoản", q?.a == 77_000)
        let noon = Expense(id: "csv1", t: ms + 3_600_000, a: 88_000, n: "x", c: "an", u: ms + 3_600_000)
        store.importItems([noon])
        store.toast?.undo?()
        store.absorbForTest(Backup(items: [noon], memo: nil))
        check("hoàn tác nhập CSV không sống lại", !store.all.contains { $0.id == "csv1" })
        store.eraseAll()
    }
}
#endif
