#!/bin/sh
# Chạy bộ mẫu thông báo / SMS ngân hàng (BankNotice.parse) mà không cần máy ảo: ghép strip() + enum BankNotice + bảng mẫu
# trong SelfTest.swift rồi biên dịch. Sai mẫu nào thì in ra và thoát mã 1
set -e
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
{
  echo 'import Foundation'
  sed -n '/^func strip/,/^}/p' Pay/Category.swift
  sed -n '/^enum BankNotice/,/^}/p' Pay/BankNotice.swift
  echo 'func run() -> Int32 {'
  sed -n '/let notices: \[(String, BankNotice.Txn?)\]/,/^        \]$/p' Pay/SelfTest.swift
  cat <<'SWIFT'
    var bad = 0
    for (t, want) in notices {
        let got = BankNotice.parse(t)
        if got != want { bad += 1; print("✗ \(t)\n   cần \(String(describing: want))\n   ra   \(String(describing: got))") }
    }
    print(bad == 0 ? "PASS \(notices.count)/\(notices.count)" : "FAIL \(bad)/\(notices.count)")
    return bad == 0 ? 0 : 1
}
exit(run())
SWIFT
} > "$tmp/main.swift"
swiftc -o "$tmp/run" "$tmp/main.swift"
"$tmp/run"
