## Deferred from: code review (2026-12-19)

- BankNoticeIntent `@Parameter var text: String` is required: if an automation passes empty / non-text input, Shortcuts may stop and ask for "Nội dung" instead of silently skipping. Unverified (maybe-false); settle by running the Message automation on a real device with an empty or image-only SMS.

## Deferred from: sửa theo code review 2026-12-22 và thử chéo

Danh sách đầy đủ của lần review: `code-review-2026-12-22.md`. Nhóm 5 (link mời, giao diện nhỏ, tiếng Anh) chưa làm, trừ khoá app.

- Thông báo ngân hàng chưa đọc được (bỏ qua, không ghi sai): "(-) 1,250,000" (MSB, HDBank), "PS No / PS Co" (OCB), "tru 99,000", rút tiền ATM, hoàn tiền, "Bạn nhận được ... từ", tin thành công có kèm điểm thưởng / hoàn tiền, số tiền dưới 1.000đ, thông báo tiếng Anh "purchase of VND".
- Thông báo còn ghi nhầm: "Bạn đã nhận chuyến xe 85.000đ", "đã nhận được kiện hàng trị giá ...", "Bạn đã thanh toán 3/12 kỳ. Kỳ tiếp theo ...", "Tổng kết tuần: bạn đã chi tiêu ...".
- Chống trùng: ví (MoMo, ZaloPay) và ngân hàng cùng báo một lần thanh toán vẫn thành 2 khoản; hai thẻ khác nhau cùng số tiền trong 3 phút, một tin không có số dư và nội dung thì gộp thành 1.
- Câu nói: "3m dây điện 80k" ra 3 triệu; "một triệu ba mẹ biếu", "1 triệu tư vấn luật" lấy chữ sau làm số lẻ; tiếng Anh "three fifty", "last night", "on friday".
- Chưa xác nhận: UserDefaults khi máy chưa mở khoá lần đầu; phần của tôi cũ sau khi cài lại app; app bị tắt trong 3,6 giây chờ hoàn tác khi xoá khoản chung.
- Chưa thử trên máy thật: iCloud / CloudKit hai máy, Face ID, tự động hoá Phím tắt, máy hết bộ nhớ.
