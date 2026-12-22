# Code review cả app, 22/12/2026 (HEAD 565df43, bản 1.0.1 đang trên App Store)

Ký hiệu: [chạy] đã chạy thử ra đúng lỗi · [đọc] đã đối chiếu code, chưa chạy · [chưa] reviewer nêu, chưa kiểm lại

## Nhóm 1: lỗi do bản sửa 4424d80 gây ra
- [chạy] BankNotice.swift:25 "NGUYEN VAN A đã chuyển 500.000đ cho bạn" thành khoản chi
- [chạy] BankNotice.swift:47 "Hop dong vay ... can thanh toan 2,000,000 VND" thành khoản chi
- [chạy] BankNotice.swift:47 "Shopee vừa tặng 50.000đ cho TK ..." thành khoản thu
- [chạy] BankNotice.swift:18 "GD:-150000 So du", "-50000₫" bị bỏ qua
- [đọc] BankNotice.swift:152 app và SMS của cùng giao dịch khác ghi chú thì ghi 2 lần; hai giao dịch thật cùng ghi chú trống thì mất 1
- [đọc] PayApp.swift:152 thông báo ngân hàng đến trước Ví: mất tên cửa hàng, danh mục, dấu thẻ tín dụng
- [đọc] BankNotice.swift:156, PayApp.swift:153 một khoản nuốt nhiều khoản cùng số tiền trong 3 phút
- [đọc] BankNotice.swift:142 parameterSummary chưa dịch

## Nhóm 2: mất hoặc sai dữ liệu
- [chạy] Model.swift:119 khoản định kỳ + khoản ghi tay từ 2 máy: gộp xong còn cả hai
- [đọc] Model.swift:252, 345 đọc / giải mã pay.json lỗi thì coi như sổ trống, lần lưu sau ghi đè
- [đọc] Model.swift:346, 374 ghi file lỗi vẫn báo "Đã lưu"
- [đọc] HouseView.swift:999 xoá khoản chung rồi thoát nhóm trong 3,6 giây, hoặc mất mạng: khoản chung còn, khoản cá nhân mất
- [đọc] House.swift:1453 bấm "Đã trả" hai lần nhanh: ghi 2 lần trả
- [đọc] House.swift:1314 sửa khoản chung đè lên bản người khác vừa sửa
- [chưa] House.swift syncPersonal: máy thứ hai đè phần cá nhân đã sửa tay
- [chưa] Model.swift:463 xoá / sửa bị hoàn lại sau khi đồng hồ từng chỉnh sang tương lai
- [chưa] Model.swift:586 đặt số dư trên 2 máy chưa đồng bộ thì cộng dồn

## Nhóm 3: đọc số sai / văng app
- [chạy] VietQR.swift:93 dán STK "1903 4567 8901 200 nghìn": số tiền dính vào số tài khoản
- [chạy] VietQR.swift:105 SĐT đọc thành số tiền 987.654.321; "2 ly cafe 70k" thành 2đ; lấy nhầm ngân hàng khi có 2 số
- [chạy] VietQR.swift:111 "Bao Viet Bank" thành VietBank
- [chạy] QuickParse "1.500k" = 1.500; "1 triệu 5 người" = 1.500.000; "2 triệu 3 tháng" = 2.300.000; "35 nghìn 2 ly" = 35.200
- [chạy] QuickParse "cong ty 50k" = 1.000.050.000; "anh Triệu 500k" = 1.500.000; "tỷ giá 50k" = 1 tỷ; "một triệu hai lăm" = 1.025.000
- [chạy] QuickParse.when "ngày 5 tháng 10" thành ngày 5 tháng này
- [chạy] EntryView.swift:779 văng app với kết quả âm rất lớn
- [chạy] CSVImport.swift:212 file Windows (CRLF) có thể chọn sai dấu ngăn cột
- [đọc] CSVImport.swift:73 nhập lại file CSV: dòng không ghi chú, danh mục lạ bị trùng
- [đọc] CSVImport.swift:38 cột "Loại" chứa danh mục: lương thành khoản chi
- [đọc] CSVImport.swift:154 không chặn số quá lớn
- [đọc] EntryView.swift:552 nút Lưu không chặn bấm hai lần
- [chưa] VietQR.swift:309 link ngân hàng của số tiền cũ gắn vào số tiền mới
- [chưa] EntryView.swift:288 nút micro kẹt sau khi mở camera lúc đang nói
- [chưa] ReceiptScan.swift:651 bấm chụp lúc đang đổi ống kính có thể văng app (cần máy thật)

## Nhóm 4: thông báo ngân hàng, lỗi có từ trước
- [chạy] "Chuyển tiền thành công. Người nhận: ..." thành khoản thu; điểm thưởng "+1.000 điểm" thay số tiền thật; USD ghi như VND
- [chạy] Nhắc cước, yêu cầu thanh toán, "duy trì số dư", SMS giao hàng "thu ho" bị ghi thành giao dịch
- [chạy] Bỏ sót: "45.000₫", "tăng 500.000đ", ND có "dang ky", chân tin "Khong chia se OTP", "paid VND 45,000"

## Nhóm 5: khoá app, Pro, nhà chung, giao diện
- [đọc] AppLock.swift:68 tắt mật mã iPhone thì không mở được Payso
- [đọc] House.swift:982 link mời một lần nằm công khai, tên bản ghi đoán được từ mã nhóm; schema cho mọi người đọc
- [đọc] HouseJoin.swift:305 đang chờ duyệt mà được duyệt: màn tự huỷ lượt vào nhóm
- [đọc] House.swift:1120 nhận "tôi là ai" lúc mất mạng: không bao giờ thử lại
- [đọc] House.swift:643 người rời nhóm còn khoản chờ xác nhận: nhóm không chốt sổ được
- [đọc] StatsView.swift:1221 xoá trong Thống kê không hiện Hoàn tác
- [đọc] StatsView.swift:229 bản miễn phí xem được ngày bị khoá Pro
- [đọc] SettingsView.swift:100 "Xoá tất cả" cảnh báo sai với người chưa có Pro
- [đọc] Pro.swift:137 khôi phục giao dịch lỗi không báo gì
- [đọc] Thiếu tiếng Anh: "Đã trả" và 4 câu trong Nhóm chung
- [chưa] PayApp.swift:184 Siri đọc tổng chi khi máy đang khoá
- [chưa] Ảnh hoá đơn / danh mục thay ở máy này không cập nhật ở máy kia
- [chưa] Reminder.swift: nhắc "chưa ghi" dù đã ghi khoản thu
- [chưa] House.swift:461, 544, 648 tải chồng nhau; bản ghi tải lỗi coi như đã xoá; lỗi từng bản ghi báo thành công
- [chưa] HomeView.swift:347 lệnh widget không mở được khi đang có màn khác
