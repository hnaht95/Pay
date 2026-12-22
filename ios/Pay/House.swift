import CloudKit
import UserNotifications
import SwiftUI
import UIKit

// MARK: Dữ liệu nhóm "Nhà chung"

/// Thành viên trong nhóm. Ai cũng thêm được, kể cả người chưa cài Pay (như sổ Tab).
/// Một người đang xin vào nhóm (chủ nhóm thấy)
struct JoinRequest: Identifiable, Hashable {
    let code: String
    let slot: Int
    let nonce: String
    let name: String
    let date: Date
    var id: String { nonce }
}

/// Một lần mình xin vào nhóm người khác, còn chờ duyệt (lưu trên máy)
struct MyJoinRequest: Codable, Hashable, Identifiable {
    let code: String
    let slot: Int
    let nonce: String
    let group: String
    var id: String { nonce }

    static var saved: [MyJoinRequest] {
        get { (UserDefaults.standard.data(forKey: "house.myRequests")).flatMap { try? JSONDecoder().decode([MyJoinRequest].self, from: $0) } ?? [] }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "house.myRequests") }
    }
}

struct HouseMember: Identifiable, Hashable {
    let id: String
    var name: String
    /// Tài khoản nhận tiền (mã BIN ngân hàng + số tài khoản), để người khác bấm "Trả ngay"
    var bin: String? = nil
    var acct: String? = nil
    /// Apple ID (mã người dùng iCloud) đã nhận thành viên này là mình: mở máy khác tự biết "tôi là ai"
    var user: String? = nil
    /// Ảnh đại diện (JPEG nhỏ) mỗi người tự chọn; lưu trong nhóm nên cả nhà cùng thấy
    var photo: Data? = nil

    var hasBank: Bool { bin != nil && !(acct ?? "").isEmpty }
}

/// Một khoản chi chung: ai ứng tiền, chia cho những ai.
struct HouseSpend: Identifiable, Hashable {
    let id: String
    var amount: Int
    var note: String
    var payer: String
    var shares: [String]
    var date: Date
    var cat: String
    /// Số tiền riêng của một số người trong `shares` (mã thành viên → số tiền), vd mỗi người gọi một món giá khác nhau.
    /// Người trong `shares` mà không có ở đây thì chia đều phần còn lại. Trống = chia đều cả khoản
    var fixed: [String: Int] = [:]
    /// Ảnh hoá đơn của khoản (trường `photo` của bản ghi Spend, cả nhóm cùng xem): tệp iCloud đã tải về máy
    var photo: URL? = nil

    /// Trên iCloud: danh sách chuỗi "mã=số tiền" (trường `fixed` của bản ghi Spend)
    var fixedField: [String] { fixed.filter { $0.value > 0 }.map { "\($0.key)=\($0.value)" }.sorted() }
    static func fixed(from field: [String]) -> [String: Int] {
        var out: [String: Int] = [:]
        for s in field {
            guard let i = s.lastIndex(of: "="), let v = Int(s[s.index(after: i)...]), v > 0 else { continue }
            out[String(s[..<i])] = v
        }
        return out
    }
}

/// Một lần chuyển trả nhau.
struct HouseSettle: Identifiable, Hashable {
    let id: String
    var from: String
    var to: String
    var amount: Int
    var date: Date
    /// ok: đã xong; wait: người trả báo đã chuyển, chờ người nhận xác nhận; no: người nhận báo chưa nhận được;
    /// close: không phải lần trả mà là mốc chốt sổ (xem HouseGroup.closes)
    var status = "ok"
    static let close = "close"
}

struct HouseTransfer: Hashable {
    let from: String
    let to: String
    let amount: Int
}

/// Cách tính lấy từ Tab (lib/settle.ts): chia đều trên số nguyên, phần dư rải 1đ mỗi người theo mã khoản chi,
/// số dư = đã ứng − phần phải chịu + đã chuyển trả − đã nhận, rồi ghép cặp khớp đúng trước, tham lam sau.
enum Settle {
    static func hash(_ s: String) -> UInt32 {
        var h: UInt32 = 0
        for c in s.utf16 { h = h &* 31 &+ UInt32(c) }
        return h
    }

    static func split(_ amount: Int, _ shareIds: [String], seed: String) -> [String: Int] {
        let ids = Array(Set(shareIds)).sorted()
        guard !ids.isEmpty, amount != 0 else { return [:] }
        let base = amount / ids.count
        let rem = amount - base * ids.count
        var out = Dictionary(uniqueKeysWithValues: ids.map { ($0, base) })
        let offset = Int(hash(seed) % UInt32(ids.count))
        for k in 0..<rem { out[ids[(offset + k) % ids.count], default: 0] += 1 }
        return out
    }

    /// Phần mỗi người phải chịu trong một khoản: ai có số riêng thì chịu đúng số đó, phần còn lại chia đều cho những người kia.
    /// Số riêng không khớp tổng (cộng lại quá tổng, hoặc ai cũng có số riêng mà chưa đủ tổng) thì coi như chia đều cả khoản
    static func parts(_ amount: Int, _ shareIds: [String], fixed: [String: Int], seed: String) -> [String: Int] {
        let ids = Set(shareIds)
        let own = fixed.filter { ids.contains($0.key) && $0.value > 0 }
        guard !own.isEmpty else { return split(amount, shareIds, seed: seed) }
        let rest = amount - own.values.reduce(0, +)
        let free = ids.subtracting(own.keys)
        guard rest >= 0, !(free.isEmpty && rest != 0) else { return split(amount, shareIds, seed: seed) }
        var out = own
        for id in free { out[id] = 0 }
        for (id, p) in split(rest, Array(free), seed: seed) { out[id] = p }
        return out
    }

    static func parts(_ e: HouseSpend) -> [String: Int] { parts(e.amount, e.shares, fixed: e.fixed, seed: e.id) }

    /// > 0: cả nhóm còn nợ người này; < 0: người này còn nợ nhóm.
    static func balances(_ spends: [HouseSpend], _ settles: [HouseSettle]) -> [String: Int] {
        var net: [String: Int] = [:]
        for e in spends {
            net[e.payer, default: 0] += e.amount
            for (id, part) in parts(e) { net[id, default: 0] -= part }
        }
        // Lần trả đang chờ xác nhận vẫn tính (để không gợi ý trả lần nữa); bị báo chưa nhận được thì bỏ
        for s in settles where s.status != "no" {
            net[s.from, default: 0] += s.amount
            net[s.to, default: 0] -= s.amount
        }
        return net
    }

    static func transfers(_ net: [String: Int]) -> [HouseTransfer] {
        var debtors = net.filter { $0.value < 0 }.map { (id: $0.key, amt: -$0.value) }
        var creditors = net.filter { $0.value > 0 }.map { (id: $0.key, amt: $0.value) }
        let desc: ((id: String, amt: Int), (id: String, amt: Int)) -> Bool = { $0.amt != $1.amt ? $0.amt > $1.amt : $0.id < $1.id }
        debtors.sort(by: desc); creditors.sort(by: desc)
        var out: [HouseTransfer] = []
        // Lượt 1: khớp đúng số tiền
        for i in debtors.indices where debtors[i].amt > 0 {
            if let j = creditors.firstIndex(where: { $0.amt == debtors[i].amt }) {
                out.append(HouseTransfer(from: debtors[i].id, to: creditors[j].id, amount: debtors[i].amt))
                debtors[i].amt = 0; creditors[j].amt = 0
            }
        }
        // Lượt 2: tham lam
        var d = debtors.filter { $0.amt > 0 }.sorted(by: desc), c = creditors.filter { $0.amt > 0 }.sorted(by: desc)
        var i = 0, j = 0
        while i < d.count && j < c.count {
            let a = min(d[i].amt, c[j].amt)
            if a > 0 { out.append(HouseTransfer(from: d[i].id, to: c[j].id, amount: a)); d[i].amt -= a; c[j].amt -= a }
            if d[i].amt == 0 { i += 1 }
            if c[j].amt == 0 { j += 1 }
        }
        return out.sorted { $0.amount != $1.amount ? $0.amount > $1.amount : $0.from < $1.from }
    }
}

// MARK: Lưu trên iCloud (CloudKit, chia sẻ cả vùng dữ liệu cho người được mời)

/// Một nhóm chung: một vùng dữ liệu (zone) trong iCloud của người tạo, chia sẻ bằng CKShare cho cả vùng.
struct HouseGroup: Identifiable {
    var id: String { zone.zoneName }
    let zone: CKRecordZone.ID
    let scope: CKDatabase.Scope
    var isOwner: Bool
    var name = ""
    var members: [HouseMember] = []
    var spends: [HouseSpend] = []
    var settles: [HouseSettle] = []
    /// Các lần chốt sổ (mới nhất trước): khoản chi trước mốc chốt thuộc đợt đã chốt, gom lại để xem; số dư vẫn tính trên tất cả
    var closes: [HouseSettle] = []
    var me: String?
    /// Ảnh đại diện của nhóm do người dùng chọn: màu (chỉ số trong CategoryTone) hoặc ảnh. Chưa chọn thì màu theo mã nhóm
    var tone: Int?
    var photo: Data?
    var records: [CKRecord.ID: CKRecord] = [:]
    /// Chỉ dữ liệu mẫu (-houseDemo): mã khoản → Apple ID giả của người đã thêm (bản ghi thật thì iCloud cho biết)
    var demoCreators: [String: String] = [:]

    /// > 0: nhóm còn nợ mình; < 0: mình còn phải trả
    var myNet: Int { me.map { Settle.balances(spends, settles)[$0] ?? 0 } ?? 0 }
    /// Lần trả cần mình để ý (xác nhận, chờ, bị báo chưa nhận)
    var pending: [HouseSettle] {
        let net = me.map { Settle.balances(spends, settles)[$0] ?? 0 } ?? 0
        return settles.filter { s in
            if s.to == me { return s.status == "wait" }
            guard s.from == me, s.status != "ok" else { return false }
            if s.status == "wait" { return usesApp(s.to) }
            // "Chưa nhận được": chỉ còn là việc của mình khi mình vẫn còn nợ, và chưa có lần trả nào sau đó cho cùng người đó.
            // Người nhận có thể bấm "Chưa nhận được" lúc tiền chưa về rồi sau đó tự "Báo đã nhận" (một lần trả mới): lúc ấy
            // phần mình đã xong, thẻ "chưa nhận được" cũ không được treo mãi
            return net < 0 && !settles.contains { $0.from == s.from && $0.to == s.to && $0.status != "no" && $0.date > s.date }
        }
    }
    /// Thành viên có dùng Payso (đã nhận mình là ai bằng Apple ID). Chỉ thêm tên thì không ai xác nhận hộ được: lần trả cho người
    /// đó ghi là xong luôn, không chờ
    func usesApp(_ id: String) -> Bool { members.first { $0.id == id }?.user != nil }
    /// Lần trả còn chờ người nhận xác nhận (người nhận chỉ là tên thì không tính là chờ)
    var waiting: [HouseSettle] { settles.filter { $0.status == "wait" && usesApp($0.to) } }
    var lastActivity: Date { max(spends.first?.date ?? .distantPast, settles.first?.date ?? .distantPast) }

    /// Mã người dùng iCloud đã tạo / sửa lần cuối một mục. Mục của chính mình thì iCloud trả về CKCurrentUserDefaultName
    func creator(_ id: String) -> String? { demoCreators[id] ?? records[CKRecord.ID(recordName: id, zoneID: zone)]?.creatorUserRecordID?.recordName }
    func editor(_ id: String) -> String? { records[CKRecord.ID(recordName: id, zoneID: zone)]?.lastModifiedUserRecordID?.recordName }

    /// Ai được sửa / xoá một khoản chung: người đã thêm khoản đó, và chủ nhóm (sửa được tất cả).
    /// Chưa rõ ai thêm (dữ liệu mẫu, khoản chưa có trên iCloud) thì không chặn
    func canEdit(_ id: String) -> Bool {
        guard !isOwner, let who = creator(id) else { return true }
        return who == CKCurrentUserDefaultName
    }

    /// Tên thành viên gắn với một tài khoản iCloud (qua "tôi là ai"); của chính mình thì "Bạn"
    func userName(_ user: String?) -> String? {
        guard let user else { return nil }
        if user == CKCurrentUserDefaultName { return L("Bạn") }
        return members.first { $0.user == user }?.name
    }

    /// Khoản đã bị sửa sau khi thêm: trả về tên người sửa (hoặc chuỗi rỗng nếu không rõ ai), nil nếu chưa sửa lần nào
    func editedBy(_ id: String) -> String? {
        guard let r = records[CKRecord.ID(recordName: id, zoneID: zone)], let c = r.creationDate, let m = r.modificationDate,
              m.timeIntervalSince(c) > 5 else { return nil }
        return userName(r.lastModifiedUserRecordID?.recordName) ?? ""
    }

    /// Người này đã có trong sổ (ứng tiền, được chia, chuyển / nhận tiền): xoá đi thì các khoản cũ và số dư thành "Người đã xoá"
    func inUse(_ id: String) -> Bool {
        spends.contains { $0.payer == id || $0.shares.contains(id) } || settles.contains { $0.from == id || $0.to == id }
    }

    /// Tóm tắt bằng chữ để gửi vào nhóm Zalo / Messenger: tổng đợt đang mở (sau lần chốt gần nhất), phần mỗi người trong đợt,
    /// rồi ai chuyển ai bao nhiêu theo số dư hiện tại, kèm tài khoản người nhận (nếu có) để chuyển luôn
    func summary() -> String {
        let names = Dictionary(members.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let name = { (id: String) in names[id] ?? L("Người đã xoá") }
        let money = { (n: Int) in fmt(n) + "đ" }
        let open = spends.filter { e in closes.first.map { e.date > $0.date } ?? true }
        var lines = [self.name.isEmpty ? L("Nhóm chung") : self.name]
        lines.append(L("Tổng đợt này: %@ (%ld khoản)", money(open.reduce(0) { $0 + $1.amount }), open.count))
        var share: [String: Int] = [:]
        for e in open { for (id, p) in Settle.parts(e) { share[id, default: 0] += p } }
        let rows = share.filter { $0.value > 0 }.sorted { $0.value != $1.value ? $0.value > $1.value : name($0.key) < name($1.key) }
        if !rows.isEmpty {
            lines += ["", L("Phần mỗi người:")]
            for (id, v) in rows { lines.append("• \(name(id)): \(money(v))") }
        }
        lines.append("")
        let ts = Settle.transfers(Settle.balances(spends, settles))
        if ts.isEmpty {
            lines.append(L("Không ai nợ ai, cả nhóm đã trả xong."))
        } else {
            lines.append(L("Cần chuyển:"))
            for t in ts {
                var line = "• \(name(t.from)) → \(name(t.to)): \(money(t.amount))"
                if let m = members.first(where: { $0.id == t.to }), m.hasBank, let bin = m.bin, let acct = m.acct {
                    line += " (\(BankData.names[bin] ?? bin) \(acct))"
                }
                lines.append(line)
            }
        }
        lines += ["", L("Gửi từ Payso")]
        return lines.joined(separator: "\n")
    }
}

/// Người tạo nhóm có vùng dữ liệu trong iCloud của mình; người được mời thấy vùng đó trong cơ sở dữ liệu "được chia sẻ".
/// Ai trong nhóm cũng thêm / sửa / xoá được. Có thể ở nhiều nhóm cùng lúc (nhà, phòng trọ, chuyến đi…).
@MainActor
final class House: ObservableObject {
    static let shared = House()

    enum Phase: Equatable { case loading, ready, noAccount, failed(String) }

    @Published private(set) var phase: Phase = .loading
    @Published private(set) var groups: [HouseGroup] = [] { didSet { scheduleSave() } }
    /// Nhóm đang mở; nil = đang xem danh sách nhóm
    @Published var currentID: String?
    @Published private(set) var busy = false
    /// Nhóm đã lưu trữ (xong việc, ẩn khỏi danh sách chính) — chỉ trên máy này
    @Published private(set) var archived: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "house.archived") ?? [])

    private let container = CKContainer(identifier: "iCloud.com.hnaht95.sochipay")
    /// Mã người dùng iCloud của máy này (hỏi một lần): biết thành viên nào đã được Apple ID khác nhận
    @Published private(set) var userID: String?
    private static let zonePrefix = "nha-"

    /// Bản Debug chạy với "-houseDemo YES": dữ liệu mẫu, không cần iCloud, sửa gì cũng chỉ trên máy (để xem giao diện trên máy ảo)
    private var demo = false

    /// Số lần máy này tự đổi `groups` (lưu, xoá, tạo, rời nhóm, chọn "tôi là ai"). Sổ hiện ngay từ bản lưu nên người dùng bấm được
    /// trong lúc load() còn chạy; load() so số này trước và sau khi tải để không lấy bản đã cũ đè lên thay đổi vừa lưu
    private var edits = 0
    /// Đang tạo nhóm / đang lưu khoản chung: bấm nút lần nữa khi mạng chậm thì bỏ qua, không tạo hai lần
    private var creatingGroup = false, addingSpend = false
    /// Các lần trả đang ghi
    private var settling: Set<HouseTransfer> = []
    /// Khoản / lần trả vừa vuốt xoá: ẩn ngay trên máy, chờ hết thanh Hoàn tác mới xoá thật trên iCloud (xem softDelete)
    @Published private(set) var hidden: Set<String> = []

    private init() {
        #if DEBUG
        demo = UserDefaults.standard.bool(forKey: "houseDemo")
        #endif
        if !demo { loadCache() }
    }

    // MARK: Bản lưu trên máy (mở màn Nhóm chung là thấy ngay, iCloud tải lại phía sau)

    private static let cacheURL = URL.applicationSupportDirectory.appending(path: "house-cache.bin")

    /// Đọc bản lưu của lần tải trước. Có nhóm thì coi như sẵn sàng; `load()` vẫn tải lại đầy đủ từ iCloud rồi thay vào.
    private func loadCache() {
        guard let data = try? Data(contentsOf: Self.cacheURL),
              let list = try? NSKeyedUnarchiver.unarchivedObject(
                ofClasses: [NSArray.self, NSDictionary.self, NSString.self, NSNumber.self, CKRecordZone.ID.self, CKRecord.self],
                from: data) as? [[String: Any]] else { return }
        var out: [HouseGroup] = []
        for d in list {
            guard let zone = d["zone"] as? CKRecordZone.ID, let records = d["records"] as? [CKRecord] else { continue }
            let shared = (d["shared"] as? Bool) ?? false
            var g = HouseGroup(zone: zone, scope: shared ? .shared : .private, isOwner: (d["owner"] as? Bool) ?? !shared)
            g.records = Dictionary(records.map { ($0.recordID, $0) }, uniquingKeysWith: { a, _ in a })
            Self.rebuild(&g)
            g.me = UserDefaults.standard.string(forKey: "house.me.\(g.id)").flatMap { id in g.members.contains { $0.id == id } ? id : nil }
            out.append(g)
        }
        guard !out.isEmpty else { return }
        groups = out.sorted { $0.lastActivity > $1.lastActivity }
        phase = .ready
    }

    private var saving: Task<Void, Never>?

    /// Nhóm đổi (tải xong, thêm / sửa / xoá): lưu lại sau một nhịp, gộp các lần đổi liền nhau
    private func scheduleSave() {
        saving?.cancel()
        saving = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            if !Task.isCancelled { self?.saveCache() }
        }
    }

    /// Ghi bản lưu ngay, không chờ nhịp gộp: việc chạy nền (đẩy im lặng, nút trên thông báo) xong là iOS có thể treo app luôn
    private func flushCache() { saving?.cancel(); saveCache() }

    private func saveCache() {
        guard !demo else { return }
        let list: [[String: Any]] = groups.map {
            ["zone": $0.zone, "shared": $0.scope == .shared, "owner": $0.isOwner, "records": Array($0.records.values)]
        }
        let url = Self.cacheURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? NSKeyedArchiver.archivedData(withRootObject: list, requiringSecureCoding: true) {
            try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    /// Không còn đăng nhập iCloud: bỏ bản lưu để không hiện sổ của tài khoản cũ
    private func dropCache() {
        try? FileManager.default.removeItem(at: Self.cacheURL)
        groups = []; currentID = nil; userID = nil
        subscribed = []   // tài khoản đăng nhập sau phải đăng ký nhận đẩy lại
    }

    // MARK: Nhóm đang mở

    private var cur: Int? { currentID.flatMap { id in groups.firstIndex { $0.id == id } } }
    var current: HouseGroup? { cur.map { groups[$0] } }
    var name: String { current?.name ?? "" }
    var members: [HouseMember] { current?.members ?? [] }
    var spends: [HouseSpend] { current?.spends ?? [] }
    var settles: [HouseSettle] { current?.settles ?? [] }
    var closes: [HouseSettle] { current?.closes ?? [] }
    var isOwner: Bool { current?.isOwner ?? false }
    /// Thành viên là chính mình trong nhóm đang mở (mỗi máy tự chọn, nhớ theo nhóm)
    var me: String? {
        get { current?.me }
        set {
            guard let i = cur else { return }
            edits += 1
            groups[i].me = newValue
            UserDefaults.standard.set(newValue, forKey: "house.me.\(groups[i].id)")
        }
    }
    private var zone: CKRecordZone.ID? { current?.zone }
    private var db: CKDatabase { container.database(with: current?.scope ?? .private) }

    func open(_ id: String?) { currentID = id }

    func setArchived(_ id: String, _ on: Bool) {
        if on { archived.insert(id) } else { archived.remove(id) }
        UserDefaults.standard.set(Array(archived), forKey: "house.archived")
    }

    /// Tổng việc cần xác nhận ở mọi nhóm (số trên nút nhóm ở màn hình chính)
    /// Số việc cần để ý ở các nhóm đang hiện (nhóm đã cất đi không tính: huy hiệu không được đếm thứ người dùng không tìm thấy)
    var pendingTotal: Int {
        groups.filter { !archived.contains($0.id) }.reduce(0) { $0 + $1.pending.count + (joinRequests[$1.id]?.count ?? 0) }
    }

    private func loadDemo() {
        let now = Date()
        func ago(_ d: Double) -> Date { now.addingTimeInterval(-d * 86_400) }
        var home = HouseGroup(zone: CKRecordZone.ID(zoneName: "nha-demo1"), scope: .private, isOwner: true, name: L("Nhà mình"))
        home.members = [HouseMember(id: "a", name: "Thành"), HouseMember(id: "b", name: "Lan", bin: "970416", acct: "123456789", user: "demo-lan"),
                        HouseMember(id: "c", name: "Minh"), HouseMember(id: "d", name: "Hà", user: "demo-ha")]
        home.spends = [
            HouseSpend(id: "e1", amount: 420_000, note: L("Đi chợ cuối tuần"), payer: "a", shares: ["a", "b", "c", "d"], date: ago(0.2), cat: "an"),
            HouseSpend(id: "e2", amount: 860_000, note: L("Tiền điện tháng 9"), payer: "b", shares: ["a", "b", "c", "d"], date: ago(2), cat: "hd"),
            HouseSpend(id: "e3", amount: 300_000, note: L("Lẩu tối thứ 6"), payer: "c", shares: ["a", "c", "d"], date: ago(4), cat: "an"),
            HouseSpend(id: "e4", amount: 250_000, note: "Internet", payer: "a", shares: ["a", "b", "c", "d"], date: ago(8), cat: "hd"),
        ]
        home.settles = [HouseSettle(id: "s1", from: "d", to: "a", amount: 100_000, date: ago(1)),
                        HouseSettle(id: "s2", from: "a", to: "c", amount: 50_000, date: ago(0.1), status: "wait")]
        home.me = "c"
        var trip = HouseGroup(zone: CKRecordZone.ID(zoneName: "nha-demo2"), scope: .shared, isOwner: false, name: L("Đi Đà Lạt"))
        trip.members = [HouseMember(id: "c", name: "Minh"), HouseMember(id: "x", name: "Khoa", user: "demo-khoa"), HouseMember(id: "y", name: "Vy")]
        trip.demoCreators = ["t2": "demo-khoa"]   // Khoa thêm "Lẩu gà lá é": máy này (không phải chủ nhóm) không sửa được
        trip.spends = [HouseSpend(id: "t1", amount: 1_800_000, note: L("Homestay 2 đêm"), payer: "c", shares: ["c", "x", "y"], date: ago(12), cat: "di"),
                       HouseSpend(id: "t2", amount: 450_000, note: L("Lẩu gà lá é"), payer: "x", shares: ["c", "x", "y"], date: ago(11), cat: "an")]
        trip.me = "c"
        groups = [home, trip]
        joinRequests[home.id] = [JoinRequest(code: "demo", slot: 0, nonce: "demo-tuan", name: "Tuấn", date: now.addingTimeInterval(-120))]
        // -houseDemoNo YES: mình trả Hạnh, Hạnh báo "chưa nhận được" rồi sau đó tự "báo đã nhận" (một lần trả mới) — thẻ
        // "chưa nhận được" cũ không được còn treo
        if UserDefaults.standard.bool(forKey: "houseDemoNo") {
            var g = HouseGroup(zone: CKRecordZone.ID(zoneName: "nha-demo3"), scope: .shared, isOwner: false, name: "Tùng của")
            g.members = [HouseMember(id: "c", name: "Minh", user: "u1"), HouseMember(id: "h", name: "Hạnh", user: "u2")]
            g.spends = [HouseSpend(id: "h1", amount: 590_000, note: "", payer: "h", shares: ["c", "h"], date: ago(0.02), cat: "an",
                                   fixed: ["c": 530_000])]
            g.settles = [HouseSettle(id: "n2", from: "c", to: "h", amount: 530_000, date: ago(0.005), status: "ok"),
                         HouseSettle(id: "n1", from: "c", to: "h", amount: 530_000, date: ago(0.01), status: "no")]
            g.me = "c"
            groups.insert(g, at: 0)
        }
        phase = .ready
    }

    /// Màu riêng cho mỗi người (theo mã), dùng cho ảnh đại diện
    func tone(_ id: String) -> Int { Int(Settle.hash(id) % 16) }   // 16 màu nhạt + đậm: thêm bộ màu mới không làm đổi màu ảnh đại diện đã quen

    var memberName: (String) -> String {
        let m = Dictionary(uniqueKeysWithValues: members.map { ($0.id, $0.name) })
        return { m[$0] ?? L("Người đã xoá") }
    }

    // MARK: Tải

    /// Tải mọi nhóm: vùng mình tạo và vùng người khác chia sẻ cho mình.
    /// prompt = false (tải trước lúc mở app): không hỏi quyền thông báo, việc đó để tới khi người dùng mở màn Nhóm chung
    func load(prompt: Bool = true) async {
        if demo { if groups.isEmpty { loadDemo() }; return }
        if phase != .ready { phase = .loading }
        do {
            switch try await container.accountStatus() {
            case .available: break
            case .noAccount: dropCache(); phase = .noAccount; return
            default:
                // Vẫn đăng nhập nhưng iCloud tạm chưa dùng được (đòi nhập lại mật khẩu, bị giới hạn…): vẫn là tài khoản đó nên
                // giữ bản lưu. Đang có sổ thì xem tiếp, chưa có gì thì báo lỗi kèm nút Thử lại
                if phase != .ready { phase = .failed(L("iCloud tạm thời chưa sẵn sàng. Kiểm tra iCloud trong Cài đặt rồi thử lại.")) }
                return
            }
            // Thay đổi vừa lưu xong trong lúc đang tải (xác nhận, thêm, xoá, tạo, rời nhóm…) có thể chưa nằm trong bản vừa tải,
            // thay vào là mất thay đổi đó trên máy. Thấy `edits` đổi thì bỏ bản này và tải lại, tối đa 3 lượt
            var loaded: [(String, HouseGroup?, Error?)] = []
            var stamp = edits, tries = 0
            repeat {
                stamp = edits; tries += 1
                // Hai cơ sở dữ liệu (của mình, được chia sẻ) hỏi cùng lúc, rồi các nhóm cũng tải cùng lúc thay vì lần lượt
                async let mine = container.privateCloudDatabase.allRecordZones()
                async let theirs = container.sharedCloudDatabase.allRecordZones()
                var found: [(CKRecordZone.ID, CKDatabase.Scope)] = []
                for (zones, scope) in [(try await mine, CKDatabase.Scope.private), (try await theirs, .shared)] {
                    for z in zones where z.zoneID.zoneName.hasPrefix(Self.zonePrefix) { found.append((z.zoneID, scope)) }
                }
                let known = groups
                loaded = await withTaskGroup(of: (String, HouseGroup?, Error?).self) { tasks in
                    for (zid, scope) in found {
                        let g = known.first { $0.id == zid.zoneName } ?? HouseGroup(zone: zid, scope: scope, isOwner: scope == .private)
                        tasks.addTask { @MainActor in
                            do { return (g.id, try await self.fetch(g), nil) } catch { return (g.id, nil, error) }
                        }
                    }
                    var out: [(String, HouseGroup?, Error?)] = []
                    for await one in tasks { out.append(one) }
                    return out
                }
            } while stamp != edits && tries < 3
            // Hết lượt mà vẫn có thay đổi mới: giữ `groups` đang có (nó chứa thay đổi của người dùng), lần tải sau sẽ đồng bộ
            guard stamp == edits else { phase = .ready; return }
            var next: [HouseGroup] = [], failure: Error?, missing = false
            for (id, fresh, why) in loaded {
                if let fresh { next.append(fresh) }
                // Một nhóm đọc lỗi: giữ bản đang có trên máy. Máy chưa có bản nào thì bỏ qua nhóm đó, không đưa nhóm rỗng vào
                // danh sách và bản lưu ("0 người", người dùng thêm lại chính mình thành trùng thành viên)
                else if let old = groups.first(where: { $0.id == id }) { next.append(old) }
                else { missing = true }
                if failure == nil { failure = why }
            }
            if next.isEmpty, let failure {
                // Trên iCloud có nhóm mà không đọc được nhóm nào, máy cũng chưa có sổ: màn báo lỗi có nút Thử lại,
                // không hiện form "Tạo nhóm" như thể chưa có nhóm nào
                phase = groups.isEmpty ? .failed(Self.describe(failure)) : .ready
                return
            }
            groups = next.sorted { $0.lastActivity > $1.lastActivity }
            if let id = currentID, !groups.contains(where: { $0.id == id }) { currentID = nil }
            phase = .ready
            for i in groups.indices { notifyChanges(i) }
            syncPersonal(fresh: Set(loaded.compactMap { $0.1?.id }))
            // Nhóm chưa từng tải về máy mà lần này đọc lỗi thì tạm vắng trong danh sách: người dùng đang xem thì báo cho biết
            if missing, prompt, !Task.isCancelled, let failure { Store.shared.showError(Self.describe(failure)) }
            if !groups.isEmpty, prompt { await enableNotifications() }
            // Yêu cầu xin vào nhóm của mình đang chờ duyệt, và mình đang xin vào nhóm người khác: xem có gì mới
            for g in groups where g.isOwner { await refreshJoinRequests(g) }
            await checkMyRequests()
        } catch let e as CKError where e.code == .notAuthenticated {
            dropCache(); phase = .noAccount
        } catch {
            phase = phase == .ready ? .ready : .failed(Self.describe(error))
        }
    }

    /// Đọc toàn bộ một nhóm và nhận ra "tôi là ai" trong nhóm đó.
    private func fetch(_ group: HouseGroup) async throws -> HouseGroup {
        var g = group
        let db = container.database(with: g.scope)
        var all: [CKRecord.ID: CKRecord] = [:]
        var token: CKServerChangeToken?
        var more = true
        while more {
            let r = try await db.recordZoneChanges(inZoneWith: g.zone, since: token)
            for (id, res) in r.modificationResultsByID { if case .success(let m) = res { all[id] = m.record } }
            token = r.changeToken
            more = r.moreComing
        }
        g.records = all
        Self.rebuild(&g)
        g.me = UserDefaults.standard.string(forKey: "house.me.\(g.id)").flatMap { id in g.members.contains { $0.id == id } ? id : nil }
        // Máy mới / cài lại: nhận ra mình qua Apple ID đã gắn với thành viên
        if g.me == nil, let u = await myUser() {
            g.me = g.members.first { $0.user == u }?.id
        }
        return g
    }

    private static func rebuild(_ g: inout HouseGroup) {
        var ms: [HouseMember] = [], sp: [HouseSpend] = [], st: [HouseSettle] = [], cl: [HouseSettle] = []
        for r in g.records.values {
            let id = r.recordID.recordName
            switch r.recordType {
            case "Member":
                ms.append(HouseMember(id: id, name: r["name"] as? String ?? "", bin: r["bin"] as? String,
                                      acct: r["acct"] as? String, user: r["user"] as? String,
                                      photo: (r["photo"] as? CKAsset)?.fileURL.flatMap { try? Data(contentsOf: $0) }))
            case "Spend":
                sp.append(HouseSpend(id: id, amount: (r["amount"] as? Int64).map(Int.init) ?? 0, note: r["note"] as? String ?? "",
                                     payer: r["payer"] as? String ?? "", shares: r["shares"] as? [String] ?? [],
                                     date: r["date"] as? Date ?? r.creationDate ?? Date(), cat: r["cat"] as? String ?? "khac",
                                     fixed: HouseSpend.fixed(from: r["fixed"] as? [String] ?? []),
                                     photo: (r["photo"] as? CKAsset)?.fileURL))
            case "Settle":
                let s = HouseSettle(id: id, from: r["from"] as? String ?? "", to: r["to"] as? String ?? "",
                                    amount: (r["amount"] as? Int64).map(Int.init) ?? 0, date: r["date"] as? Date ?? Date(),
                                    status: r["status"] as? String ?? "ok")
                // Mốc chốt sổ lưu cùng loại bản ghi với lần trả (status "close", 0đ): không phải thêm loại bản ghi mới trên iCloud
                if s.status == HouseSettle.close { cl.append(s) } else { st.append(s) }
            case "Info":
                g.name = r["name"] as? String ?? g.name
                g.tone = (r["tone"] as? Int64).map(Int.init)
                g.photo = (r["photo"] as? CKAsset)?.fileURL.flatMap { try? Data(contentsOf: $0) }
            default: break
            }
        }
        g.members = ms.sorted { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) }
        g.spends = sp.sorted { $0.date > $1.date }
        g.settles = st.sorted { $0.date > $1.date }
        g.closes = cl.sorted { $0.date > $1.date }
    }

    // MARK: Tạo / tham gia / rời nhóm

    /// Tạo nhóm mới với chính mình là thành viên đầu tiên, rồi mở nhóm đó.
    func create(name groupName: String, me myName: String) async {
        if demo {
            var g = HouseGroup(zone: CKRecordZone.ID(zoneName: "nha-" + UUID().uuidString.prefix(6)), scope: .private, isOwner: true, name: groupName)
            g.members = [HouseMember(id: "me", name: myName)]; g.me = "me"
            groups.insert(g, at: 0); currentID = g.id
            return
        }
        guard !creatingGroup else { return }
        creatingGroup = true; defer { creatingGroup = false }
        busy = true; defer { busy = false }
        do {
            let z = CKRecordZone(zoneName: Self.zonePrefix + UUID().uuidString.prefix(8).lowercased())
            _ = try await container.privateCloudDatabase.modifyRecordZones(saving: [z], deleting: [])
            edits += 1
            groups.insert(HouseGroup(zone: z.zoneID, scope: .private, isOwner: true, name: groupName), at: 0)
            currentID = z.zoneID.zoneName
            let info = CKRecord(recordType: "Info", recordID: CKRecord.ID(recordName: "info", zoneID: z.zoneID))
            info["name"] = groupName
            let m = CKRecord(recordType: "Member", recordID: CKRecord.ID(recordName: UUID().uuidString, zoneID: z.zoneID))
            m["name"] = myName
            if let u = try? await container.userRecordID().recordName { m["user"] = u }
            // Nhớ "tôi là ai" trước khi lưu: lần tải lại chạy song song cũng nhận ra ngay, khỏi hỏi lại
            UserDefaults.standard.set(m.recordID.recordName, forKey: "house.me.\(z.zoneID.zoneName)")
            try await save([info, m])
            // Gán theo mã nhóm vừa tạo, không theo nhóm đang mở: trong lúc chờ lưu người dùng có thể đã mở nhóm khác
            if let i = groups.firstIndex(where: { $0.id == z.zoneID.zoneName }) { edits += 1; groups[i].me = m.recordID.recordName }
            phase = .ready
            await enableNotifications()
        } catch {
            fail(error)
        }
    }

    /// Người được mời bấm vào link: nhận lời mời rồi mở đúng nhóm đó.
    func accept(_ metadata: CKShare.Metadata) async {
        do {
            _ = try await container.accept(metadata)
            await load()
            currentID = metadata.share.recordID.zoneID.zoneName
            QuickAction.shared.openHouse = true
        } catch {
            // Lời mời được bấm từ ngoài app, màn Nhóm chung thường chưa mở: báo bằng thanh báo trên màn đang hiện.
            // Chỉ đặt phase = .failed thì không ai thấy, lần load() kế tiếp lại xoá mất
            Store.shared.showError(L("Không mở được lời mời") + ". " + Self.describe(error))
        }
    }

    /// Chủ nhóm: xoá cả nhóm. Người được mời: rời nhóm (dữ liệu vẫn còn ở chủ nhóm).
    func leave() async {
        guard let g = current else { return }
        if demo { groups.removeAll { $0.id == g.id }; currentID = nil; return }
        busy = true; defer { busy = false }
        do {
            _ = try await container.database(with: g.scope).modifyRecordZones(saving: [], deleting: [g.zone])
            edits += 1
            UserDefaults.standard.removeObject(forKey: "house.me.\(g.id)")
            groups.removeAll { $0.id == g.id }
            currentID = nil
        } catch {
            fail(error)
        }
    }

    /// Lời mời của nhóm đang mở (tạo nếu chưa có), để mở bảng chia sẻ của iOS.
    func share() async throws -> CKShare {
        guard let zone else { throw CKError(.zoneNotFound) }
        let shareID = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: zone)
        if let s = try? await db.record(for: shareID) as? CKShare { return s }
        let s = CKShare(recordZoneID: zone)
        s[CKShare.SystemFieldKey.title] = name.isEmpty ? "Nhóm chung" : name
        s.publicPermission = .none
        try await save([s])
        return s
    }

    var cloud: CKContainer { container }

    /// Khoản chung gốc của một khoản chi cá nhân ghi từ nhóm (acct = "h:<mã khoản chung>", xem Store.groupLink)
    func linkedSpend(_ e: Expense) -> (group: HouseGroup, spend: HouseSpend)? {
        guard let a = e.acct, a.hasPrefix("h:") else { return nil }
        let id = String(a.dropFirst(2))
        for g in groups { if let s = g.spends.first(where: { $0.id == id }) { return (g, s) } }
        return nil
    }

    // MARK: Mời bằng mã QR

    /// Chủ nhóm: một link mời dùng một lần (iOS 18). Mỗi link chỉ một người vào được, nên nhóm vẫn riêng tư: không phải bật
    /// "ai có link đều vào" (bật rồi tắt lại thì iCloud loại hết người đã vào bằng link).
    /// Trả về link và mã người tham gia (để xem người đó đã vào chưa, hoặc gỡ link chưa dùng)
    @available(iOS 18.0, *)
    func oneTimeInvite() async throws -> (url: URL, pid: String) {
        if demo { return (URL(string: "https://www.icloud.com/share/0DemoPaysoInvite#" + UUID().uuidString.prefix(8))!, UUID().uuidString) }
        guard let zone else { throw CKError(.zoneNotFound) }
        _ = try await share()   // nhóm chưa có lời mời nào thì tạo
        // Lấy bản mới nhất ngay trước khi lưu; người khác vừa vào (hoặc bảng mời của iOS vừa sửa) thì lấy lại và thử lần nữa
        for attempt in 0..<2 {
            guard let s = try await db.record(for: CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: zone)) as? CKShare else { throw CKError(.unknownItem) }
            let p = CKShare.Participant.oneTimeURLParticipant()
            p.permission = .readWrite
            s.addParticipant(p)
            do {
                // Lưu bằng CKModifyRecordsOperation, không dùng db.modifyRecords(saving:…): hàm async đó văng ngay trong CloudKit
                // (EXC_BREAKPOINT) khi lưu lời mời có người tham gia bằng link một lần (iOS 27.2, 16/10/2026)
                let saved = try await saveShare(s)
                // Hàm gốc của iOS 18; bản bọc Swift oneTimeURL(for:) chỉ có từ iOS 26
                guard let url = saved.__oneTimeURL(forParticipantID: p.participantID) else { throw CKError(.internalError) }
                return (url, p.participantID)
            } catch let e as CKError where e.code == .serverRecordChanged && attempt == 0 { continue }
        }
        throw CKError(.serverRecordChanged)
    }

    /// Lưu lời mời (CKShare) bằng thao tác CloudKit kiểu cũ, chỉ ghi khi bản trên iCloud chưa bị đổi; trả về bản đã lưu
    private func saveShare(_ s: CKShare) async throws -> CKShare {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<CKShare, Error>) in
            let op = CKModifyRecordsOperation(recordsToSave: [s], recordIDsToDelete: nil)
            op.savePolicy = .ifServerRecordUnchanged
            var saved: Result<CKRecord, Error>?
            op.perRecordSaveBlock = { _, r in saved = r }
            op.modifyRecordsResultBlock = { r in
                switch (saved, r) {
                case (.some(.success(let x)), _):
                    if let share = x as? CKShare { c.resume(returning: share) } else { c.resume(throwing: CKError(.internalError)) }
                case (.some(.failure(let e)), _): c.resume(throwing: e)
                case (nil, .failure(let e)): c.resume(throwing: e)
                case (nil, .success): c.resume(throwing: CKError(.internalError))
                }
            }
            db.add(op)
        }
    }

    /// Người có link một lần này đã vào nhóm chưa
    @available(iOS 18.0, *)
    func inviteAccepted(_ pid: String) async -> Bool {
        guard !demo, let zone else { return false }
        guard let s = try? await db.record(for: CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: zone)) as? CKShare else { return false }
        return s.participants.contains { $0.participantID == pid && $0.acceptanceStatus == .accepted }
    }

    /// Gỡ các link một lần chưa ai dùng (đóng màn mã QR): không để lại người "đang chờ" trống tên trong danh sách mời
    @available(iOS 18.0, *)
    func dropInvites(_ pids: [String]) async {
        guard !demo, !pids.isEmpty, let zone else { return }
        guard let s = try? await db.record(for: CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: zone)) as? CKShare else { return }
        let unused = s.participants.filter { pids.contains($0.participantID) && $0.acceptanceStatus == .pending }
        guard !unused.isEmpty else { return }
        unused.forEach { s.removeParticipant($0) }
        _ = try? await saveShare(s)
    }

    /// Vào nhóm từ link mời quét được (mã QR nhóm, hoặc link chủ nhóm gửi qua mã của mình)
    func join(_ url: URL) async {
        do {
            let m = try await withCheckedThrowingContinuation { (c: CheckedContinuation<CKShare.Metadata, Error>) in
                let op = CKFetchShareMetadataOperation(shareURLs: [url])
                var got: Result<CKShare.Metadata, Error>?
                op.perShareMetadataResultBlock = { _, r in got = r }
                op.fetchShareMetadataResultBlock = { r in
                    switch (got, r) {
                    case (.some(let x), _): c.resume(with: x)
                    case (nil, .failure(let e)): c.resume(throwing: e)
                    case (nil, .success): c.resume(throwing: CKError(.unknownItem))
                    }
                }
                container.add(op)
            }
            // Đã ở trong nhóm này rồi (chủ nhóm quét mã của chính nhóm mình, hoặc quét lại lần nữa): chỉ mở nhóm
            if m.participantStatus == .accepted || m.share.recordID.zoneID.ownerName == CKCurrentUserDefaultName {
                await load()
                currentID = m.share.recordID.zoneID.zoneName
                QuickAction.shared.openHouse = true
                return
            }
            await accept(m)
        } catch {
            let ck = error as? CKError
            Store.shared.showError(ck?.code == .unknownItem || ck?.code == .participantMayNeedVerification
                ? L("Mã mời đã được dùng hoặc đã hết hạn. Nhờ chủ nhóm mở mã mới.")
                : L("Không mở được lời mời") + ". " + Self.describe(error))
        }
    }

    /// Bản ghi chuyển link mời qua iCloud công khai, đặt tên theo mã ngẫu nhiên của người chờ. Dùng loại bản ghi Member có sẵn
    /// (trường name chứa link) để không phải thêm loại bản ghi mới vào iCloud bản chính thức
    private static func relayID(_ nonce: String) -> CKRecord.ID { CKRecord.ID(recordName: "join-" + nonce) }

    /// Chủ nhóm quét mã của người muốn vào: tạo link một lần rồi gửi cho máy kia qua iCloud công khai; máy kia đang mở
    /// "Vào nhóm bằng mã" sẽ tự nhận và vào nhóm
    @available(iOS 18.0, *)
    func inviteByCode(_ nonce: String) async {
        busy = true; defer { busy = false }
        do {
            let (url, pid) = try await oneTimeInvite()
            if demo { Store.shared.show(L("Đã mời. Máy kia sẽ tự vào nhóm")); return }
            let r = CKRecord(recordType: "Member", recordID: Self.relayID(nonce))
            r["name"] = url.absoluteString
            r["user"] = "invite"
            let pub = container.publicCloudDatabase
            _ = try await pub.modifyRecords(saving: [r], deleting: [], savePolicy: .allKeys)
            Store.shared.show(L("Đã mời. Máy kia sẽ tự vào nhóm"))
            // Máy kia vào xong (hoặc quá 3 phút) thì xoá bản ghi chuyển link; chỉ người tạo mới xoá được
            Task {
                for _ in 0..<60 {
                    try? await Task.sleep(for: .seconds(3))
                    if await inviteAccepted(pid) { await load(prompt: false); break }
                }
                _ = try? await pub.modifyRecords(saving: [], deleting: [r.recordID])
            }
        } catch {
            fail(error)
        }
    }

    /// Người muốn vào: hỏi xem chủ nhóm đã quét mã của mình chưa. Có link thì trả về (máy này sẽ dùng nó để vào nhóm)
    func relayedInvite(_ nonce: String) async -> URL? {
        if demo { return nil }
        guard let r = try? await container.publicCloudDatabase.record(for: Self.relayID(nonce)),
              let s = r["name"] as? String else { return nil }
        return URL(string: s)
    }

    // MARK: Mã nhóm dùng lâu dài (kiểu Telegram): quét mã → xin vào → chủ nhóm duyệt

    /// Các yêu cầu xin vào đang chờ chủ nhóm duyệt, theo mã nhóm (chỉ các nhóm mình là chủ)
    @Published private(set) var joinRequests: [String: [JoinRequest]] = [:]
    /// Các lần mình xin vào nhóm người khác còn chờ (lưu trên máy để mở lại app vẫn tiếp tục chờ)
    @Published private(set) var myRequests: [MyJoinRequest] = MyJoinRequest.saved

    /// Số chỗ cho yêu cầu xin vào của một mã nhóm. iCloud công khai không tìm bản ghi theo tên được (cần chỉ mục),
    /// nên mỗi yêu cầu nằm ở một chỗ cố định "req-<mã>-<số>"; chủ nhóm đọc hết các chỗ theo tên. Đầy thì đặt lại mã
    private static let slots = 30

    /// Mã nhóm (chỉ chủ nhóm có): tạo lần đầu, lưu trên máy này và đăng lên iCloud công khai kèm tên nhóm
    func groupCode(_ g: HouseGroup) async throws -> String {
        let key = "house.code.\(g.id)"
        if let c = UserDefaults.standard.string(forKey: key) { return c }
        let c = Self.newCode()
        if !demo { try await publishCode(c, name: g.name) }
        UserDefaults.standard.set(c, forKey: key)
        return c
    }

    /// Đặt lại mã: mã cũ (và link, ảnh mã QR đã gửi đi) hết dùng được, các yêu cầu đang chờ của mã cũ bỏ đi
    func resetCode(_ g: HouseGroup) async throws -> String {
        let key = "house.code.\(g.id)"
        if let old = UserDefaults.standard.string(forKey: key), !demo {
            _ = try? await container.publicCloudDatabase.modifyRecords(saving: [], deleting: [CKRecord.ID(recordName: "grp-" + old)])
        }
        UserDefaults.standard.removeObject(forKey: key)
        joinRequests[g.id] = nil
        return try await groupCode(g)
    }

    private static func newCode() -> String {
        let chars = Array("abcdefghijkmnpqrstuvwxyz23456789")
        return String((0..<12).map { _ in chars.randomElement()! })
    }

    /// Bản ghi công khai của mã nhóm: tên nhóm để người quét thấy mình đang xin vào đâu. Dùng loại bản ghi Member có sẵn
    /// (name = tên nhóm, user = "group") để không phải thêm loại bản ghi mới vào iCloud bản chính thức
    private func publishCode(_ c: String, name: String) async throws {
        let r = CKRecord(recordType: "Member", recordID: CKRecord.ID(recordName: "grp-" + c))
        r["name"] = name.isEmpty ? L("Nhóm chung") : name
        r["user"] = "group"
        _ = try await container.publicCloudDatabase.modifyRecords(saving: [r], deleting: [], savePolicy: .allKeys)
    }

    /// Link của mã nhóm: camera iPhone quét là mở Payso (máy chưa cài thì không mở được, xem màn mã QR)
    static func joinLink(_ code: String) -> String { "sochipay://join?c=" + code }

    /// Mã nhóm trong một chuỗi quét được / link mở app, nil nếu không phải
    static func code(in s: String) -> String? {
        guard let u = URL(string: s.trimmingCharacters(in: .whitespacesAndNewlines)), u.scheme == "sochipay", u.host == "join",
              let c = URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "c" })?.value,
              c.count >= 8, c.allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
        return c
    }

    /// Người quét: tên nhóm của mã (nil: mã không còn dùng được)
    func groupName(forCode c: String) async -> String? {
        if demo { return "Nhóm demo" }
        guard let r = try? await container.publicCloudDatabase.record(for: CKRecord.ID(recordName: "grp-" + c)) else { return nil }
        return r["name"] as? String
    }

    /// Người quét: gửi yêu cầu xin vào nhóm, kèm tên để chủ nhóm biết ai. Lấy chỗ trống đầu tiên
    func requestJoin(code c: String, group: String, name: String) async -> Bool {
        let nonce = UUID().uuidString
        UserDefaults.standard.set(name, forKey: "house.myName")
        if demo {
            myRequests.append(MyJoinRequest(code: c, slot: 0, nonce: nonce, group: group)); MyJoinRequest.saved = myRequests
            return true
        }
        let pub = container.publicCloudDatabase
        for i in 0..<Self.slots {
            let r = CKRecord(recordType: "Member", recordID: CKRecord.ID(recordName: "req-\(c)-\(i)"))
            r["name"] = name
            r["user"] = nonce
            do {
                // Bản ghi mới mà tên đã có người dùng thì iCloud báo trùng: thử chỗ kế tiếp
                _ = try await saveNew(r, in: pub)
                myRequests.append(MyJoinRequest(code: c, slot: i, nonce: nonce, group: group))
                MyJoinRequest.saved = myRequests
                return true
            } catch let e as CKError where e.code == .serverRecordChanged || e.code == .permissionFailure {
                continue
            } catch {
                Store.shared.showError(L("Chưa gửi được yêu cầu") + ". " + Self.describe(error))
                return false
            }
        }
        Store.shared.showError(L("Nhóm này đang có nhiều yêu cầu chờ. Nhờ chủ nhóm đặt lại mã rồi quét lại."))
        return false
    }

    /// Lưu một bản ghi mới, báo lỗi nếu tên bản ghi đã có (không ghi đè)
    private func saveNew(_ r: CKRecord, in db: CKDatabase) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            let op = CKModifyRecordsOperation(recordsToSave: [r], recordIDsToDelete: nil)
            op.savePolicy = .ifServerRecordUnchanged
            var res: Result<CKRecord, Error>?
            op.perRecordSaveBlock = { _, x in res = x }
            op.modifyRecordsResultBlock = { x in
                switch (res, x) {
                case (.some(.success), _): c.resume()
                case (.some(.failure(let e)), _), (nil, .failure(let e)): c.resume(throwing: e)
                case (nil, .success): c.resume()
                }
            }
            db.add(op)
        }
    }

    /// Người xin vào: hỏi xem chủ nhóm đã duyệt chưa. Duyệt rồi thì vào nhóm; bị từ chối thì báo. Gọi khi mở app / tải nhóm
    func checkMyRequests() async {
        guard !demo, !myRequests.isEmpty else { return }
        let pub = container.publicCloudDatabase
        for q in myRequests {
            guard let r = try? await pub.record(for: CKRecord.ID(recordName: "res-\(q.code)-\(q.slot)")),
                  r["user"] as? String == q.nonce, let v = r["name"] as? String else { continue }
            drop(q)
            _ = try? await pub.modifyRecords(saving: [], deleting: [CKRecord.ID(recordName: "req-\(q.code)-\(q.slot)")])
            if v == "no" { Store.shared.showError(L("Chủ nhóm %@ chưa đồng ý cho bạn vào.", q.group)); continue }
            if let u = URL(string: v) { await join(u) }
        }
    }

    /// Thôi chờ (bấm Huỷ yêu cầu): gỡ yêu cầu khỏi iCloud để chủ nhóm không thấy nữa
    func cancelRequest(_ q: MyJoinRequest) async {
        drop(q)
        if !demo { _ = try? await container.publicCloudDatabase.modifyRecords(saving: [], deleting: [CKRecord.ID(recordName: "req-\(q.code)-\(q.slot)")]) }
    }

    private func drop(_ q: MyJoinRequest) {
        myRequests.removeAll { $0.nonce == q.nonce }
        MyJoinRequest.saved = myRequests
    }

    /// Chủ nhóm: đọc các yêu cầu đang chờ của mã nhóm (bỏ những cái đã trả lời)
    func refreshJoinRequests(_ g: HouseGroup) async {
        guard g.isOwner, let c = UserDefaults.standard.string(forKey: "house.code.\(g.id)") else { return }
        if demo { return }
        let ids = (0..<Self.slots).map { CKRecord.ID(recordName: "req-\(c)-\($0)") }
        guard let found = try? await container.publicCloudDatabase.records(for: ids) else { return }
        let handled = Set(UserDefaults.standard.stringArray(forKey: "house.handled.\(c)") ?? [])
        var out: [JoinRequest] = []
        for (i, id) in ids.enumerated() {
            guard case .success(let r)? = found[id], let n = r["name"] as? String, let nonce = r["user"] as? String,
                  !handled.contains(nonce) else { continue }
            out.append(JoinRequest(code: c, slot: i, nonce: nonce, name: n, date: r.creationDate ?? Date()))
        }
        joinRequests[g.id] = out
    }

    /// Chủ nhóm: duyệt (tạo link mời một lần gửi cho đúng người đó) hoặc từ chối
    @available(iOS 18.0, *)
    func answer(_ q: JoinRequest, in g: HouseGroup, accept: Bool) async {
        busy = true; defer { busy = false }
        let back = currentID
        currentID = g.id
        defer { currentID = back }
        do {
            let value: String
            if accept { value = try await oneTimeInvite().url.absoluteString } else { value = "no" }
            if !demo {
                let r = CKRecord(recordType: "Member", recordID: CKRecord.ID(recordName: "res-\(q.code)-\(q.slot)"))
                r["name"] = value
                r["user"] = q.nonce
                _ = try await container.publicCloudDatabase.modifyRecords(saving: [r], deleting: [], savePolicy: .allKeys)
            }
            let key = "house.handled.\(q.code)"
            UserDefaults.standard.set((UserDefaults.standard.stringArray(forKey: key) ?? []) + [q.nonce], forKey: key)
            joinRequests[g.id]?.removeAll { $0.nonce == q.nonce }
            Store.shared.show(accept ? L("Đã duyệt %@. Máy họ sẽ tự vào nhóm", q.name) : L("Đã từ chối %@", q.name))
        } catch {
            fail(error)
        }
    }

    // MARK: Sửa dữ liệu (nhóm đang mở)

    /// Tên đã có người khác dùng trong nhóm đang mở (không phân biệt hoa thường, bỏ khoảng trắng thừa; dấu vẫn tính: Minh ≠ Mình)
    func nameTaken(_ n: String, except id: String? = nil) -> Bool {
        let k = Self.nameKey(n)
        return !k.isEmpty && members.contains { $0.id != id && Self.nameKey($0.name) == k }
    }
    private static func nameKey(_ n: String) -> String {
        n.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }

    /// Ai được sửa tên, ảnh, tài khoản nhận tiền của một thành viên: người dùng Payso thì chỉ chính họ (kể cả chủ nhóm cũng không
    /// sửa hộ, nhất là tài khoản nhận tiền); người chỉ có tên (không dùng Payso) thì ai trong nhóm cũng ghi giúp được
    func canEditMember(_ id: String) -> Bool {
        guard let m = members.first(where: { $0.id == id }) else { return false }
        return m.user == nil || id == me
    }

    func addMember(_ n: String) async -> String? {
        if nameTaken(n) { Store.shared.showError(L("Trong nhóm đã có người tên %@. Đặt tên khác để khỏi nhầm.", n)); return nil }
        if demo, let i = cur { let id = UUID().uuidString; groups[i].members.append(HouseMember(id: id, name: n)); return id }
        guard let zone else { return nil }
        let r = CKRecord(recordType: "Member", recordID: CKRecord.ID(recordName: UUID().uuidString, zoneID: zone))
        r["name"] = n
        return await run([r]) ? r.recordID.recordName : nil
    }

    /// Sửa tên và tài khoản nhận tiền của một thành viên.
    /// photo: nil = giữ nguyên, Data rỗng = bỏ ảnh
    @discardableResult
    func updateMember(_ id: String, name n: String, bin: String?, acct: String?, photo: Data? = nil) async -> Bool {
        if nameTaken(n, except: id) { Store.shared.showError(L("Trong nhóm đã có người tên %@. Đặt tên khác để khỏi nhầm.", n)); return false }
        guard canEditMember(id) else { Store.shared.showError(L("Chỉ chính người này mới sửa được.")); return false }
        if demo, let g = cur {
            if let i = groups[g].members.firstIndex(where: { $0.id == id }) {
                groups[g].members[i].name = n; groups[g].members[i].bin = bin; groups[g].members[i].acct = acct
                if let photo { groups[g].members[i].photo = photo.isEmpty ? nil : photo }
            }
            return true
        }
        guard let r = record(id) else { stale(); return false }
        r["name"] = n; r["bin"] = bin; r["acct"] = acct
        if let photo {
            if photo.isEmpty { r["photo"] = nil } else {
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("avatar-\(id).jpg")
                try? photo.write(to: url)
                r["photo"] = CKAsset(fileURL: url)
            }
        }
        return await run([r], strict: true)
    }

    /// Đổi tên và ảnh đại diện của một nhóm (nhóm bất kỳ, không cần đang mở). Cả nhóm cùng thấy.
    /// tone: nil = màu mặc định theo mã nhóm. photo: nil = giữ nguyên, Data rỗng = bỏ ảnh
    func updateGroup(_ gid: String, name n: String, tone: Int?, photo: Data? = nil) async {
        guard let i = groups.firstIndex(where: { $0.id == gid }) else { return }
        if demo {
            groups[i].name = n; groups[i].tone = tone
            if let photo { groups[i].photo = photo.isEmpty ? nil : photo }
            return
        }
        let g = groups[i]
        let rid = CKRecord.ID(recordName: "info", zoneID: g.zone)
        // Sửa trên bản sao (xem record(_:in:)): lưu hỏng thì bản đang dùng không dính thay đổi chưa lên iCloud
        let r = (g.records[rid]?.copy() as? CKRecord) ?? CKRecord(recordType: "Info", recordID: rid)
        r["name"] = n
        r["tone"] = tone.map { Int64($0) }
        if let photo {
            if photo.isEmpty { r["photo"] = nil } else {
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("group-\(gid).jpg")
                try? photo.write(to: url)
                r["photo"] = CKAsset(fileURL: url)
            }
        }
        busy = true; defer { busy = false }
        do {
            let res = try await container.database(with: g.scope).modifyRecords(saving: [r], deleting: [], savePolicy: .changedKeys)
            edits += 1
            guard let j = groups.firstIndex(where: { $0.id == gid }) else { return }
            for (id, one) in res.saveResults { groups[j].records[id] = try one.get() }
            Self.rebuild(&groups[j])
        } catch { fail(error) }
    }

    private func myUser() async -> String? {
        if userID == nil { userID = try? await container.userRecordID().recordName }
        return userID
    }

    func knowUser() async { if !demo { _ = await myUser() } }

    /// "Tôi là người này": nhớ trên máy và gắn Apple ID vào thành viên, lần sau máy khác tự nhận ra.
    /// Đổi từ người khác sang (lúc trước chọn nhầm): gỡ Apple ID khỏi người cũ để người đó trống lại cho chủ thật nhận.
    /// Người đã được một Apple ID khác nhận thì không nhận được (kẻo hai máy cùng là một người). Trả về false khi không nhận
    @discardableResult
    func claim(_ id: String) async -> Bool {
        guard let gid = currentID else { return false }
        let old = me
        if old == id { return true }
        // Đã chọn "tôi là ai" thì không đổi sang người khác được: tránh nhận làm người khác để ghi hộ, sửa hộ
        if old != nil {
            Store.shared.showError(L("Bạn đã chọn mình là ai trong nhóm này, không đổi được."))
            return false
        }
        // Nhóm đang mở có thể vừa đổi trong lúc chờ (thêm mình xong mới nhận): không lấy mã thành viên của nhóm khác làm "tôi"
        guard currentID == gid, let m = members.first(where: { $0.id == id }) else { return false }
        let u = demo ? nil : await myUser()
        // Apple ID này đã nhận một người khác trong nhóm (ở máy khác, hoặc trước khi cài lại app): giữ người đó
        if let u, let mine = members.first(where: { $0.user == u }), mine.id != id {
            Store.shared.showError(L("Tài khoản iCloud của bạn đã là %@ trong nhóm này, không đổi được.", mine.name))
            return false
        }
        if let taken = m.user, taken != u {
            Store.shared.showError(L("%@ đã được một tài khoản iCloud khác nhận.", m.name))
            return false
        }
        guard currentID == gid else { return false }
        // Các lần trả cũ của người mới nhận coi như đã thấy: không bật thông báo dồn cho chuyện đã qua
        if old != nil, let g = current {
            let key = "house.seen.\(gid)"
            var seen = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
            for s in g.settles { seen.insert("\(s.id).\(s.status)") }
            UserDefaults.standard.set(Array(seen), forKey: key)
        }
        me = id
        if !demo, let u {
            var rs: [CKRecord] = []
            if let r = record(id), r["user"] as? String != u { r["user"] = u; rs.append(r) }
            if let old, let r = record(old), r["user"] as? String == u { r["user"] = nil; rs.append(r) }
            if !rs.isEmpty { _ = await run(rs) }
        }
        // Phần của mình đã ghi vào chi tiêu cá nhân tính lại theo người mới
        syncPersonal(fresh: [])
        return true
    }

    /// Chủ nhóm xoá một người chưa có trong sổ (thêm nhầm, trùng tên). Người đã có khoản chi / lần trả thì không xoá: các khoản cũ
    /// và số dư sẽ thành "Người đã xoá", cộng lại không còn khớp
    func removeMember(_ id: String) async {
        guard isOwner, id != me, let g = current, !g.inUse(id) else { return }
        if !demo {
            await load(prompt: false)   // máy khác có thể vừa ghi khoản cho người này
            guard let g = current, g.members.contains(where: { $0.id == id }) else { return }
            if g.inUse(id) { Store.shared.showError(L("Người này vừa có khoản chi hoặc lần trả nên không xoá được.")); return }
        }
        await delete(id)
    }

    // MARK: Trả ngay qua app ngân hàng

    /// Lần trả đang chờ: đã mở app ngân hàng, quay lại Pay thì hỏi "đã chuyển xong chưa"
    @Published var pendingPay: HouseTransfer?

    /// Mở app ngân hàng đã chọn trong Cài đặt với sẵn người nhận, số tiền, nội dung.
    func payNow(_ t: HouseTransfer, app: BankApp) async {
        guard let to = members.first(where: { $0.id == t.to }), let bin = to.bin, let acct = to.acct else { return }
        let qr = VietQR(raw: "", bin: bin, acct: acct, amount: t.amount, name: strip(to.name).uppercased(),
                        purpose: "Payso " + strip(name.isEmpty ? "Nhom chung" : name))
        // App chỉ mở được (không điền sẵn): chép số tài khoản để dán
        if !app.fill { UIPasteboard.general.string = acct }
        pendingPay = t
        await BankLauncher.open(app, qr: qr, amount: t.amount)
    }

    @discardableResult
    /// Câu nói nhắc tới một nhóm ("300k đi chợ nhà mình", "nhóm Đà Lạt 500k ăn tối", "200k lẩu vào nhà chung"):
    /// nhóm đó và câu đã bỏ phần nhắc nhóm. Chỉ nhóm đã chọn "tôi là ai" (mới biết ai trả). Nói "nhà chung" / "nhóm chung"
    /// mà chỉ có một nhóm thì là nhóm đó.
    func groupMentioned(in text: String) -> (group: HouseGroup, rest: String)? {
        let usable = groups.filter { $0.me != nil && !archived.contains($0.id) && !$0.name.isEmpty }
        guard !usable.isEmpty else { return nil }
        let opts: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        func wholeWord(_ r: Range<String.Index>, in t: String) -> Bool {
            (r.lowerBound == t.startIndex || t[t.index(before: r.lowerBound)].isWhitespace)
                && (r.upperBound == t.endIndex || !t[r.upperBound].isLetter)
        }
        var hit: (HouseGroup, Range<String.Index>)?
        for g in usable.sorted(by: { $0.name.count > $1.name.count }) {
            if let r = text.range(of: g.name, options: opts), wholeWord(r, in: text) { hit = (g, r); break }
        }
        if hit == nil, usable.count == 1 {
            for phrase in ["nhà chung", "nhóm chung", "group"] {
                if let r = text.range(of: phrase, options: opts), wholeWord(r, in: text) { hit = (usable[0], r); break }
            }
        }
        guard let (g, r) = hit else { return nil }
        // Bỏ tên nhóm và các chữ đi kèm ngay trước nó ("vào nhóm", "cho nhà", "nhóm"…)
        var before = text[..<r.lowerBound].split(whereSeparator: \.isWhitespace).map(String.init)
        let fillers: Set<String> = ["vao", "nhom", "cho", "o", "trong", "into", "to", "for", "group"]
        while let w = before.last, fillers.contains(strip(w)) { before.removeLast() }
        let rest = (before + [String(text[r.upperBound...])]).joined(separator: " ")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return (g, rest)
    }

    /// Ghi nhanh một khoản chung vào nhóm `g` (từ giọng nói). Không nói ai trả thì mình trả; không nói chia cho ai thì chia đều
    /// cả nhóm. Trả về mã khoản và phần của mình (0 nếu mình không nằm trong phần chia) nếu lưu được.
    func quickSpend(in g: HouseGroup, amount: Int, note: String, cat: String, payer: String? = nil, shares: [String]? = nil) async -> (id: String, mine: Int)? {
        guard let me = g.me else { return nil }
        let shares = shares ?? g.members.map(\.id)
        let back = currentID
        currentID = g.id
        defer { currentID = back }
        let id = UUID().uuidString
        guard await addSpend(id: id, amount: amount, note: note, payer: payer ?? me, shares: shares, cat: cat) else { return nil }
        return (id, Settle.split(amount, shares, seed: id)[me] ?? 0)
    }

    /// Ghi bằng giọng nói (thẻ voice, Siri) một khoản vào nhóm `g`, phần của mình ghi luôn vào chi tiêu cá nhân.
    /// Trả về câu báo và việc hoàn tác (xoá cả khoản chung lẫn phần cá nhân); nil nếu không lưu được
    /// text: câu đầy đủ (Siri đọc); short + detail: thanh báo có nút Hoàn tác ("Tùng của +500.000", dòng nhỏ "Hạnh trả")
    func voiceSpend(in g: HouseGroup, amount total: Int, note: String, payer: String?, shares: [String]?, discount: Int = 0) async -> (text: String, short: String, detail: String?, undo: () -> Void)? {
        let store = Store.shared
        // "Ăn trưa 315 nghìn, giảm giá 82 nghìn": số đã trả là 233 nghìn, chia đều (bằng chia đều 315 rồi trừ phần giảm chia đều)
        let off = discount > 0 && discount < total ? discount : 0
        let amount = total - off
        let cat = store.guessCategory(note)
        guard let (spend, mine) = await quickSpend(in: g, amount: amount, note: note, cat: cat, payer: payer, shares: shares) else { return nil }
        var personal: String?
        if mine > 0 {
            store.add(amount: mine, note: note.isEmpty ? g.name : note, cat: cat, acct: Store.groupLink(spend), toast: false)
            personal = store.all.last { $0.acct == Store.groupLink(spend) }?.id
        }
        var text = mine > 0 ? L("Đã ghi %@ vào %@ · bạn %@", fmt(amount), g.name, fmt(mine)) : L("Đã ghi %@ vào %@", fmt(amount), g.name)
        let short = "\(g.name) +\(fmt(amount))"
        var detail: String?
        if let p = payer, p != g.me, let n = g.members.first(where: { $0.id == p })?.name {
            text += " · " + L("%@ trả", n); detail = L("%@ trả", n)
            if mine > 0 { detail! += " · " + L("bạn %@", fmt(mine)) }
        } else if mine > 0 { detail = off > 0 ? L("bạn %@", fmt(mine)) : L("Bạn trả · phần bạn %@", fmt(mine)) }
        if off > 0 {
            // Dòng phụ viết hoa chữ đầu ("Giảm 82.000 · bạn 116.500"); câu Siri đọc ghép sau dấu chấm giữa nên giữ chữ thường
            let d = L("giảm %@", fmt(off))
            detail = detail.map { d.capFirst + " · " + $0 } ?? d.capFirst
            text += " · " + d
        }
        let gid = g.id
        return (text, short, detail, { [weak self] in
            if let personal { store.remove(id: personal, toast: false) }
            Task { await self?.undoQuickSpend(spend, in: gid) }
        })
    }

    /// Hoàn tác khoản vừa ghi bằng giọng nói vào nhóm `group` (không cần đang mở nhóm đó)
    func undoQuickSpend(_ id: String, in group: String) async {
        await delete(id, in: group)
    }

    /// Đọc trong câu nói ai trả và chia cho ai, rồi bỏ các chữ đó khỏi câu (phần còn lại là số tiền và ghi chú):
    /// - "Hạnh trả", "Hạnh ứng", "do Hạnh trả", "tôi trả" -> người trả
    /// - "chia cho tôi với Hạnh", "chia Hạnh, Vy và mình", "chia đôi với Hạnh" (mình + Hạnh) -> phần chia
    /// Tên người so không dấu, không phân biệt hoa thường; "tôi / mình / tao / tớ" (đúng dấu) là chính mình. Không có thì nil.
    /// Giảm giá trong câu nói: "giảm giá 82 nghìn", "giảm 82k", "mã giảm 82 nghìn", "voucher 50k", "được giảm 30k".
    /// Trả về câu đã bỏ phần đó và số tiền giảm (0 nếu không có). Số giảm là cụm số ngay sau chữ khoá, tới hết câu hoặc dấu phẩy
    static func speechDiscount(_ text: String) -> (rest: String, discount: Int) {
        let pattern = #"(?i)(?:,\s*)?(?:được\s+|mã\s+)?(?:giảm\s+giá|giảm|voucher|khuyến\s+mãi)\s+([^,.;]+)"#
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let r = Range(m.range, in: text), let num = Range(m.range(at: 1), in: text) else { return (text, 0) }
        let part = String(text[num])
        // Chỉ lấy đúng cụm số: "82 nghìn" -> 82000; câu sau số (nếu có) trả lại cho ghi chú
        guard let q = QuickParse.spoken(part) ?? QuickParse.expense(part), q.amount > 0 else { return (text, 0) }
        let rest = (String(text[..<r.lowerBound]) + " " + q.note + " " + String(text[r.upperBound...]))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return (rest, q.amount)
    }

    static func speechRoles(_ text: String, in g: HouseGroup) -> (rest: String, payer: String?, shares: [String]?) {
        var words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        func key(_ w: String) -> String { strip(w).trimmingCharacters(in: .punctuationCharacters) }
        let meWords: Set<String> = ["tôi", "mình", "tao", "tớ", "me"]
        let byLength = g.members.sorted { $0.name.count > $1.name.count }
        /// Người được nhắc ở vị trí i: (mã, số chữ của tên)
        func member(at i: Int) -> (id: String, len: Int)? {
            let w = words[i].lowercased().trimmingCharacters(in: .punctuationCharacters)
            if let me = g.me, meWords.contains(w) { return (me, 1) }
            for m in byLength {
                let parts = m.name.split(whereSeparator: \.isWhitespace).map { key(String($0)) }
                guard !parts.isEmpty, i + parts.count <= words.count else { continue }
                if (0..<parts.count).allSatisfy({ key(words[i + $0]) == parts[$0] }) { return (m.id, parts.count) }
            }
            return nil
        }
        // Phần chia: sau chữ "chia"
        var shares: [String]?
        if let c = words.firstIndex(where: { key($0) == "chia" }) {
            var j = c + 1, pair = false, found: [String] = [], lastName = c
            while j < words.count {
                let k = key(words[j])
                if ["cho", "deu", "giua", "ra"].contains(k) { j += 1; lastName = j - 1; continue }
                if k == "doi" { pair = true; j += 1; lastName = j - 1; continue }
                if let m = member(at: j) { if !found.contains(m.id) { found.append(m.id) }; j += m.len; lastName = j - 1; continue }
                if ["va", "voi", ""].contains(k) { j += 1; continue }   // "và", "với", dấu phẩy đứng riêng
                break
            }
            if pair, let me = g.me, !found.contains(me) { found.insert(me, at: 0) }
            if !found.isEmpty { shares = found }
            words.removeSubrange(c...lastName)   // bỏ cả "chia đều" không kèm tên (chia đều cả nhóm, như mặc định)
        }
        // Người trả: tên ngay trước "trả" / "ứng" / "bao"
        var payer: String?
        var i = 0
        while i < words.count {
            if let m = member(at: i), i + m.len < words.count, ["tra", "ung", "bao"].contains(key(words[i + m.len])) {
                payer = m.id
                let from = i > 0 && key(words[i - 1]) == "do" ? i - 1 : i
                words.removeSubrange(from...(i + m.len))
                break
            }
            i += 1
        }
        return (words.joined(separator: " "), payer, shares)
    }

    /// Sửa một khoản chung (số tiền, ghi chú, ai trả, chia cho ai, danh mục); giữ nguyên ngày.
    /// original: khoản như lúc mở bảng sửa. Trong lúc bảng mở mà người khác đã sửa khoản này thì không ghi đè, báo để mở lại
    func updateSpend(_ e: HouseSpend, original: HouseSpend) async -> Bool {
        if demo, let i = cur, let j = groups[i].spends.firstIndex(where: { $0.id == e.id }) { groups[i].spends[j] = e; return true }
        guard current?.canEdit(e.id) ?? true else { Store.shared.showError(L("Chỉ người thêm khoản này hoặc chủ nhóm mới sửa được.")); return false }
        guard let r = record(e.id), let live = current?.spends.first(where: { $0.id == e.id }) else { stale(); return false }
        guard Self.spendSig(live) == Self.spendSig(original) else { Store.shared.showError(Self.changedByOther); return false }
        guard knows(e.shares + [e.payer]) else { stale(); return false }
        r["amount"] = Int64(e.amount); r["note"] = e.note; r["payer"] = e.payer; r["shares"] = e.shares; r["cat"] = e.cat
        // Chỉ đụng tới trường `fixed` khi khoản có số riêng, hoặc trước đó có mà nay bỏ: khoản chia đều không cần trường này
        let f = e.fixedField
        if !f.isEmpty { r["fixed"] = f } else if r["fixed"] != nil { r["fixed"] = nil }
        return await run([r], strict: true)
    }

    /// Đặt / bỏ ảnh hoá đơn của một khoản chung (data nil = bỏ ảnh). Lưu riêng sau khi khoản đã lưu: ảnh lỗi (mạng, iCloud
    /// chưa có trường `photo`) thì khoản vẫn còn, chỉ báo chưa lưu được ảnh
    func setSpendPhoto(_ id: String, _ data: Data?) async -> Bool {
        if demo, let i = cur, let j = groups[i].spends.firstIndex(where: { $0.id == id }) {
            var url: URL?
            if let data { url = FileManager.default.temporaryDirectory.appendingPathComponent("spend-\(id).jpg"); try? data.write(to: url!) }
            groups[i].spends[j].photo = url
            return true
        }
        guard current?.canEdit(id) ?? false, let r = record(id) else { return false }
        if let data {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("spend-\(id)-\(UUID().uuidString.prefix(6)).jpg")
            guard (try? data.write(to: url)) != nil else { return false }
            r["photo"] = CKAsset(fileURL: url)
        } else {
            r["photo"] = nil
        }
        // Không qua run(): lỗi ảnh không đưa thanh báo lỗi chung lên, bảng nhập tự báo "chưa lưu được ảnh"
        busy = true; defer { busy = false }
        do { try await save([r]); return true } catch { return false }
    }

    /// Ảnh hoá đơn nén gọn để gửi lên iCloud: cạnh dài tối đa 1600 điểm ảnh, JPEG
    static func spendPhotoData(_ img: UIImage) -> Data? {
        let side = max(img.size.width, img.size.height), scale = min(1, 1600 / max(side, 1))
        let size = CGSize(width: (img.size.width * scale).rounded(), height: (img.size.height * scale).rounded())
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1
        return UIGraphicsImageRenderer(size: size, format: fmt).image { _ in img.draw(in: CGRect(origin: .zero, size: size)) }
            .jpegData(compressionQuality: 0.7)
    }

    /// id: mã của khoản mới, cũng là "hạt" chia số lẻ (ai chịu 1đ dư): bảng nhập tạo sẵn để phần của mình hiện trên bảng và phần
    /// ghi vào chi tiêu cá nhân đúng bằng phần trong nhóm
    func addSpend(id: String = UUID().uuidString, amount: Int, note: String, payer: String, shares: [String], cat: String, fixed: [String: Int] = [:]) async -> Bool {
        if demo, let i = cur {
            groups[i].spends.insert(HouseSpend(id: id, amount: amount, note: note, payer: payer, shares: shares, date: Date(), cat: cat, fixed: fixed), at: 0)
            return true
        }
        guard let zone, !addingSpend else { return false }
        guard knows(shares + [payer]) else { stale(); return false }
        addingSpend = true; defer { addingSpend = false }
        let r = CKRecord(recordType: "Spend", recordID: CKRecord.ID(recordName: id, zoneID: zone))
        r["amount"] = Int64(amount); r["note"] = note; r["payer"] = payer; r["shares"] = shares; r["date"] = Date(); r["cat"] = cat
        let f = HouseSpend(id: "", amount: amount, note: "", payer: payer, shares: shares, date: Date(), cat: cat, fixed: fixed).fixedField
        if !f.isEmpty { r["fixed"] = f }
        guard await run([r]) else { return false }
        // Nhớ ngay khoản này thuộc nhóm nào: người khác xoá nó trước lần tải kế tiếp thì vẫn biết mà xoá phần đã ghi vào chi tiêu cá nhân
        if let me = groups.first(where: { $0.id == zone.zoneName })?.me {
            let part = shares.contains(me) ? Settle.parts(amount, shares, fixed: fixed, seed: id)[me] ?? 0 : 0
            link(id, group: zone.zoneName, part: part)
        }
        return true
    }

    // MARK: Phần của mình trong chi tiêu cá nhân

    /// Khoản chung đã gặp mà có thể đã ghi phần của mình vào chi tiêu cá nhân (acct = "h:<mã khoản>", xem Store.groupLink):
    /// mã khoản → "mã nhóm|phần lần cuối đã khớp". Chỉ trên máy này. Biết khoản thuộc nhóm nào mới dám coi khoản vắng mặt là đã bị
    /// xoá (nhóm đọc lỗi, đã rời hay chưa tải về thì không phải)
    private var links: [String: String] = UserDefaults.standard.dictionary(forKey: "house.links") as? [String: String] ?? [:]

    /// Tên nhóm của một khoản chi cá nhân ghi từ nhóm, kể cả khi khoản chung gốc chưa tải / đã bị xoá (nhớ theo sổ links)
    func linkedGroupName(_ e: Expense) -> String? {
        guard let a = e.acct, a.hasPrefix("h:") else { return nil }
        let id = String(a.dropFirst(2))
        let gid = linkedSpend(e)?.group.id ?? links[id]?.split(separator: "|").first.map(String.init)
        guard let g = groups.first(where: { $0.id == gid }) else { return nil }
        return g.name.isEmpty ? L("Nhóm chung") : g.name
    }

    private func link(_ spend: String, group: String, part: Int) {
        let v = "\(group)|\(part)"
        guard links[spend] != v else { return }
        links[spend] = v
        UserDefaults.standard.set(links, forKey: "house.links")
    }

    /// Khớp các khoản chi cá nhân đã ghi từ khoản chung với sổ nhóm: ai đó (mình hay người khác, máy nào cũng vậy) sửa số tiền /
    /// cách chia thì phần của mình đổi theo; khoản chung bị xoá hoặc mình không còn trong phần chia thì xoá khoản cá nhân đó.
    /// Chỉ đụng khoản có nối (acct "h:…"), không bao giờ tạo khoản mới. fresh: các nhóm vừa tải đủ từ iCloud — chỉ ở đó khoản vắng
    /// mặt mới chắc là đã bị xoá (bản lưu trên máy có thể chưa có khoản máy khác vừa thêm)
    private func syncPersonal(fresh: Set<String>) {
        guard !demo else { return }   // dữ liệu mẫu: không đụng chi tiêu thật của máy
        let store = Store.shared
        let mine = store.all.filter { $0.acct?.hasPrefix("h:") == true }
        guard !mine.isEmpty else { return }
        var at: [String: (group: HouseGroup, spend: HouseSpend)] = [:]
        for g in groups { for e in g.spends { at[e.id] = (g, e) } }
        var gone: [String] = []
        for e in mine {
            let sid = String(e.acct!.dropFirst(2))
            let saved = links[sid]?.split(separator: "|", maxSplits: 1).map(String.init)
            if let (g, s) = at[sid] {
                guard let me = g.me else { continue }   // chưa chọn "tôi là ai" ở nhóm này: chưa biết phần nào là của mình
                let part = s.shares.contains(me) ? Settle.parts(s)[me] ?? 0 : 0
                let before = saved.flatMap { $0.count == 2 ? Int($0[1]) : nil }
                link(sid, group: g.id, part: part)
                if part <= 0 { store.remove(id: e.id, toast: false); continue }
                // Phần trong nhóm không đổi từ lần khớp trước mà số tiền cá nhân khác: người dùng tự sửa khoản của mình, để nguyên
                if before == part { continue }
                // Máy này chưa từng khớp khoản này (máy thứ hai, cài lại) mà khoản đã được sửa: có thể là sửa tay ở máy kia, để nguyên
                if before == nil, e.u != nil { continue }
                if e.a != part { var e = e; e.a = part; store.update(e) }
            } else if let gid = saved?.first, fresh.contains(gid) {
                // Nhóm vừa tải đủ mà không còn khoản này: đã bị xoá
                store.remove(id: e.id, toast: false)
                gone.append(sid)
            }
        }
        if !gone.isEmpty {
            for sid in gone { links[sid] = nil }
            UserDefaults.standard.set(links, forKey: "house.links")
        }
    }

    /// Các mã này có thuộc nhóm đang mở không (thành viên, kể cả người đã xoá nhưng còn trong sổ). Nhóm đang mở có thể bị đổi
    /// (chạm thông báo của nhóm khác) khi bảng nhập của nhóm cũ còn trên màn hình: không ghi mã của nhóm này vào nhóm kia
    private func knows(_ ids: [String]) -> Bool {
        guard let g = current else { return false }
        var all = Set(g.members.map(\.id))
        for e in g.spends { all.insert(e.payer); all.formUnion(e.shares) }
        for s in g.settles { all.insert(s.from); all.insert(s.to) }
        return ids.allSatisfy { all.contains($0) }
    }

    /// Thao tác bị từ chối vì không còn khớp với nhóm đang mở: báo để người dùng mở lại rồi nhập lại, thay vì bấm Lưu mà không thấy gì
    private func stale() { Store.shared.showError(L("Nhóm đang mở vừa đổi nên chưa lưu được. Mở lại rồi nhập lại.")) }

    /// Ghi một lần trả. Người trả báo thì chờ người nhận xác nhận; người nhận tự bấm "Đã nhận" thì xong luôn.
    func settle(_ t: HouseTransfer) async {
        // Bấm hai lần liền: lần sau đi vào khi lần trước chưa ghi xong nên phép kiểm tra "đã ghi rồi" bên dưới chưa thấy gì
        guard settling.insert(t).inserted else { return }
        defer { settling.remove(t) }
        // Ai báo thay người nhận (người trả, hoặc người thứ ba ghi "Đã trả" giữa hai người khác) thì chờ người nhận xác nhận, nếu
        // người nhận dùng Payso. Chỉ chính người nhận tự báo, hoặc người nhận chỉ có tên, thì xong luôn
        let status = t.to != me && (current?.usesApp(t.to) ?? true) ? "wait" : "ok"
        if demo, let i = cur {
            groups[i].settles.insert(HouseSettle(id: UUID().uuidString, from: t.from, to: t.to, amount: t.amount, date: Date(), status: status), at: 0)
            return
        }
        guard let zone else { return }
        guard knows([t.from, t.to]) else { stale(); return }
        // Tải lại trước khi ghi: người kia có thể vừa ghi chính lần trả này (người nhận bấm "Báo đã nhận" trong lúc người trả còn
        // ở app ngân hàng). Ghi thêm thì một lần trả bị tính hai lần, thành ra người nhận lại nợ người trả
        await load(prompt: false)
        if let g = groups.first(where: { $0.id == zone.zoneName }) {
            // Lần trả vừa vuốt xoá (đang chờ xoá thật) không tính, như trên màn hình
            let net = Settle.balances(g.spends, g.settles.filter { !hidden.contains($0.id) })
            if (net[t.from] ?? 0) >= 0 || (net[t.to] ?? 0) <= 0 {
                Store.shared.show(L("Lần trả này đã được ghi rồi")); return
            }
        }
        // Ghi nhận đã nhận (status ok) mà trước đó lần trả cùng người, cùng số tiền đã bị báo "chưa nhận được": tiền về muộn, sửa
        // lại chính lần trả đó thành đã nhận thay vì ghi thêm một lần mới (không để lại lần "chưa nhận được" treo ở máy người trả)
        if status == "ok", let g = groups.first(where: { $0.id == zone.zoneName }),
           let old = g.settles.first(where: { !hidden.contains($0.id) && $0.from == t.from && $0.to == t.to && $0.status == "no" && $0.amount == t.amount }),
           let r = record(old.id, in: g.id) {
            r["status"] = "ok"
            _ = await run([r], strict: true)
            return
        }
        let r = CKRecord(recordType: "Settle", recordID: CKRecord.ID(recordName: UUID().uuidString, zoneID: zone))
        r["from"] = t.from; r["to"] = t.to; r["amount"] = Int64(t.amount); r["date"] = Date(); r["status"] = status
        guard await run([r]), status == "wait", let i = groups.firstIndex(where: { $0.id == zone.zoneName }) else { return }
        // Ghi nhớ đã thấy lần trả này ở trạng thái "chờ" (iCloud không đẩy về chính máy vừa ghi, nên không có load() nào làm việc đó):
        // thiếu thẻ này thì lúc người nhận xác nhận, notifyChanges không báo "đã nhận" cho người trả
        notifyChanges(i)
    }

    /// Chốt sổ: đánh dấu mốc bây giờ. Khoản chi đến lúc này gom vào một đợt đã chốt (thu gọn, xem lại được), đợt mới bắt đầu từ 0.
    /// Chỉ chốt khi cả nhóm đã trả xong (xem HouseView), nên không có khoản nợ nào bị khoá lại trong đợt cũ
    func closeBook() async {
        let who = me ?? ""
        // Tải lại rồi xem lại: trong lúc hỏi "Chốt sổ?" có thể vừa có khoản mới / lần trả mới từ máy khác. Còn nợ thì không chốt,
        // kẻo khoản đó bị xếp vào đợt đã chốt mà vẫn còn nợ
        if !demo {
            await load(prompt: false)
            guard let g = current, Settle.balances(g.spends, g.settles).values.allSatisfy({ $0 == 0 }), g.waiting.isEmpty else {
                Store.shared.showError(L("Nhóm vừa có thay đổi, chưa chốt được. Xem lại rồi chốt sau.")); return
            }
        }
        if demo, let i = cur {
            groups[i].closes.insert(HouseSettle(id: UUID().uuidString, from: who, to: who, amount: 0, date: Date(), status: HouseSettle.close), at: 0)
            return
        }
        guard let zone else { return }
        let r = CKRecord(recordType: "Settle", recordID: CKRecord.ID(recordName: UUID().uuidString, zoneID: zone))
        // Mốc chốt sau mọi khoản đang có (đồng hồ các máy có thể lệch nhau): khoản đã có không lọt sang đợt mới
        let latest = current?.spends.map(\.date).max() ?? .distantPast
        r["from"] = who; r["to"] = who; r["amount"] = Int64(0); r["date"] = max(Date(), latest.addingTimeInterval(1)); r["status"] = HouseSettle.close
        _ = await run([r])
    }

    /// Người nhận trả lời: đã nhận (xong) hoặc chưa nhận được (báo lại người trả).
    func respond(_ id: String, received: Bool) async {
        let status = received ? "ok" : "no"
        if demo, let g = cur { if let i = groups[g].settles.firstIndex(where: { $0.id == id }) { groups[g].settles[i].status = status }; return }
        guard let r = record(id) else { return }
        r["status"] = status
        _ = await run([r], strict: true)   // lần trả vừa bị xoá / sửa ở máy khác thì không dựng lại nó
    }

    /// Bấm nút trên thông báo: app có thể vừa được mở lại ở nền với bản lưu cũ hơn thông báo, nên thiếu nhóm hoặc thiếu
    /// lần trả này thì tải lại trước khi trả lời. Ghi thẳng vào nhóm của thông báo, không đổi nhóm đang mở:
    /// bảng nhập của nhóm đang mở có thể còn trên màn hình và sẽ lưu nhầm sang nhóm kia
    func respondFromNotification(_ id: String, group: String, received: Bool) async {
        if record(id, in: group) == nil { await load(prompt: false) }
        if let r = record(id, in: group) {
            r["status"] = received ? "ok" : "no"
            _ = await run([r], strict: true)
        }
        flushCache()
    }

    // MARK: Thông báo giữa các máy

    /// Cơ sở dữ liệu đã đăng ký nhận đẩy trong lần chạy app này. Chỉ nhớ trong bộ nhớ: đăng ký nằm trên máy chủ theo tài khoản
    /// và môi trường iCloud, cờ lưu trên máy sẽ sai khi đổi Apple ID hoặc cài bản TestFlight đè lên bản chạy từ Xcode
    /// (máy đó không bao giờ nhận đẩy nữa). Lưu lại một đăng ký cùng mã thì không sao
    private var subscribed: Set<String> = []

    /// Nhận thông báo đẩy im lặng mỗi khi dữ liệu nhóm đổi (máy khác ghi), để tải lại và báo cho người liên quan.
    private func subscribe() async {
        for scope in [CKDatabase.Scope.private, .shared] {
            let id = "house-\(scope == .private ? "private" : "shared")"
            guard !subscribed.contains(id) else { continue }
            let sub = CKDatabaseSubscription(subscriptionID: id)
            let info = CKSubscription.NotificationInfo()
            info.shouldSendContentAvailable = true
            // Kèm một câu có chữ để iOS tự hiện thông báo, kể cả khi app đã bị tắt hẳn (tín hiệu im lặng thì iOS hay hoãn,
            // và không đánh thức app đã tắt). iCloud không điền được nội dung khoản chi vào đây nên chỉ là câu chung;
            // app còn chạy nền thì tự soạn thông báo đầy đủ rồi gỡ câu chung này đi (xem dropGenericAlerts)
            info.alertBody = L("Nhóm chung có cập nhật mới")
            info.soundName = "default"
            sub.notificationInfo = info
            // Lệnh không ném lỗi của riêng từng đăng ký: phải xem kết quả của chính nó mới coi là xong, không thì lần sau thử lại
            if let r = try? await container.database(with: scope).modifySubscriptions(saving: [sub], deleting: []),
               let one = r.saveResults[id], case .success = one {
                subscribed.insert(id)
            }
        }
    }

    /// Máy khác vừa đổi dữ liệu (app đang chạy nền): tải lại rồi báo. Không hỏi quyền hay đăng ký lại ở nền.
    /// Ghi bản lưu luôn: thông báo vừa hiện có nút "Đã nhận", lần mở app sau (để trả lời) phải thấy đúng lần trả đó
    func backgroundRefresh() async {
        await load(prompt: false); flushCache()
        // iOS giao câu chung của iCloud gần như cùng lúc đánh thức app: chờ một nhịp cho nó vào Trung tâm thông báo rồi mới gỡ
        try? await Task.sleep(for: .milliseconds(800))
        dropGenericAlerts()
    }

    /// Khoản chung máy này vừa xoá: không tự báo "đã bị xoá" cho chính mình
    private var deletedHere: Set<String> = []

    /// Dấu nội dung một khoản chung (đổi là có người sửa) kèm tên + số tiền để còn báo khi khoản bị xoá
    private static func spendSig(_ e: HouseSpend) -> String {
        [String(e.amount), e.note, e.payer, e.shares.sorted().joined(separator: ","), e.cat, e.fixedField.joined(separator: ",")]
            .joined(separator: "\u{1F}")
    }

    /// Báo những lần trả liên quan tới mình mà máy này chưa báo: có người báo đã chuyển cho mình,
    /// người nhận xác nhận hoặc báo chưa nhận được tiền mình chuyển. Lần đầu mở nhóm thì chỉ ghi nhớ, không báo dồn.
    private func notifyChanges(_ gi: Int) {
        let g = groups[gi]
        guard let me = g.me else { return }
        let key = "house.seen.\(g.id)"
        let first = UserDefaults.standard.object(forKey: key) == nil
        var seen = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
        let names = Dictionary(uniqueKeysWithValues: g.members.map { ($0.id, $0.name) })
        let name = { (id: String) in names[id] ?? L("Người đã xoá") }
        for s in g.settles where s.to == me || s.from == me {
            let tag = "\(s.id).\(s.status)"
            guard seen.insert(tag).inserted, !first else { continue }
            let c = UNMutableNotificationContent()
            c.sound = .default
            c.subtitle = g.name
            c.userInfo = ["settle": s.id, "group": g.id]
            if s.to == me && s.from != me && s.status == "wait" {
                c.title = L("%@ báo đã chuyển %@", name(s.from), fmt(s.amount))
                c.body = L("Kiểm tra tài khoản rồi xác nhận đã nhận.")
                c.categoryIdentifier = "HOUSE_CONFIRM"
            } else if s.from == me && s.to != me && s.status == "no" {
                c.title = L("%@ chưa nhận được %@", name(s.to), fmt(s.amount))
                c.body = L("Kiểm tra lại giao dịch trong app ngân hàng hoặc chuyển lại.")
            } else if s.from == me && s.to != me && s.status == "ok"
                        && (seen.contains("\(s.id).wait") || g.usesApp(s.to) && s.date > Date().addingTimeInterval(-7 * 86_400)) {
                // Máy này có thể chưa từng thấy lần trả ở trạng thái chờ (báo trả từ máy khác / trang web của mình): người nhận
                // dùng Payso thì lần trả "xong" luôn do chính họ xác nhận, vẫn báo
                c.title = L("%@ đã nhận %@", name(s.to), fmt(s.amount))
                c.body = L("Khoản trả đã được xác nhận.")
            } else { continue }
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: tag, content: c, trigger: nil))
        }
        UserDefaults.standard.set(Array(seen), forKey: key)

        // Khoản chung người khác vừa thêm: báo kèm phần mình phải chịu. Sổ riêng (không dùng chung với sổ các lần trả ở trên):
        // máy đã dùng từ trước chưa có sổ này, lần đầu chỉ ghi nhớ các khoản đang có chứ không báo dồn
        let spendKey = "house.seenSpends.\(g.id)"
        let firstSpends = UserDefaults.standard.object(forKey: spendKey) == nil
        var seenSpends = Set(UserDefaults.standard.stringArray(forKey: spendKey) ?? [])
        let inFront = UIApplication.shared.applicationState == .active
        for e in g.spends {
            guard seenSpends.insert(e.id).inserted, !firstSpends else { continue }
            // App đang mở trước mắt thì không bật băng báo: khoản mới đã hiện ngay trong nhóm và trong chuông của app
            guard !inFront else { continue }
            // Khoản do chính tài khoản iCloud này tạo (ở máy này hay máy khác của mình) thì không báo; chưa rõ ai tạo cũng không báo
            guard let who = g.records.first(where: { $0.key.recordName == e.id })?.value.creatorUserRecordID?.recordName,
                  who != CKCurrentUserDefaultName else { continue }
            let c = UNMutableNotificationContent()
            c.sound = .default
            c.subtitle = g.name
            c.userInfo = ["group": g.id]
            c.title = "\(e.note.isEmpty ? Category.get(e.cat).name : e.note) · \(fmt(e.amount))"
            let part = e.shares.contains(me) ? Settle.parts(e)[me] ?? 0 : 0
            let payer = e.payer == me ? L("Bạn") : name(e.payer)
            c.body = part > 0 ? L("%@ ứng. Phần bạn %@.", payer, fmt(part)) : L("%@ ứng. Bạn không chịu khoản này.", payer)
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "spend.\(e.id)", content: c, trigger: nil))
        }
        UserDefaults.standard.set(Array(seenSpends), forKey: spendKey)

        // Khoản chung bị người khác sửa hoặc xoá: báo cho mọi người trong nhóm (kể cả khi đang mở app), kèm số cũ → số mới
        let sigKey = "house.spendSigs.\(g.id)"
        let oldSigs = UserDefaults.standard.dictionary(forKey: sigKey) as? [String: String]
        var sigs: [String: String] = [:]
        for e in g.spends { sigs[e.id] = Self.spendSig(e) }
        if let oldSigs {
            func title(_ note: String, _ cat: String, _ amount: Int) -> String { "\(note.isEmpty ? Category.get(cat).name : note.capFirst) · \(fmt(amount))" }
            for e in g.spends {
                guard let o = oldSigs[e.id], o != sigs[e.id] else { continue }
                // Mình sửa (ở máy này hay máy khác của mình) thì không báo
                guard let who = g.editor(e.id), who != CKCurrentUserDefaultName else { continue }
                let old = o.components(separatedBy: "\u{1F}")
                let oldAmount = Int(old.first ?? "") ?? e.amount
                let c = UNMutableNotificationContent()
                c.sound = .default
                c.subtitle = g.name
                c.userInfo = ["group": g.id]
                c.title = L("%@ sửa khoản chung", g.userName(who) ?? L("Một người trong nhóm"))
                let part = e.shares.contains(me) ? Settle.parts(e)[me] ?? 0 : 0
                var body = oldAmount != e.amount ? title(e.note, e.cat, oldAmount) + " → " + fmt(e.amount) : title(e.note, e.cat, e.amount)
                body += ". " + (part > 0 ? L("Phần bạn %@.", fmt(part)) : L("Bạn không chịu khoản này."))
                c.body = body
                UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "edit.\(e.id).\(sigs[e.id]!.hashValue)", content: c, trigger: nil))
            }
            for (id, o) in oldSigs where sigs[id] == nil && !deletedHere.contains(id) {
                let f = o.components(separatedBy: "\u{1F}")
                guard f.count >= 5 else { continue }
                let c = UNMutableNotificationContent()
                c.sound = .default
                c.subtitle = g.name
                c.userInfo = ["group": g.id]
                c.title = L("Một khoản chung đã bị xoá")
                c.body = title(f[1], f[4], Int(f[0]) ?? 0)
                UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "del.\(id)", content: c, trigger: nil))
            }
        }
        UserDefaults.standard.set(sigs, forKey: sigKey)

        // Thành viên đổi tên, ảnh hoặc tài khoản nhận tiền: báo cả nhóm (người tự đổi thì không báo cho chính mình)
        let memKey = "house.memberSigs.\(g.id)"
        let oldMem = UserDefaults.standard.dictionary(forKey: memKey) as? [String: String]
        var mem: [String: String] = [:]
        for m in g.members { mem[m.id] = Self.memberSig(m) }
        if let oldMem {
            for m in g.members {
                guard let o = oldMem[m.id], o != mem[m.id] else { continue }
                guard let who = g.editor(m.id), who != CKCurrentUserDefaultName else { continue }
                let a = o.components(separatedBy: "\u{1F}"), b = mem[m.id]!.components(separatedBy: "\u{1F}")
                guard a.count == 4, b.count == 4 else { continue }
                var what: [String] = []
                if a[0] != b[0] { what.append(L("đổi tên thành %@", m.name)) }
                if a[1] != b[1] { what.append(L("đổi ảnh đại diện")) }
                if a[2] != b[2] || a[3] != b[3] { what.append(L("đổi tài khoản nhận tiền")) }
                guard !what.isEmpty else { continue }
                let c = UNMutableNotificationContent()
                c.sound = .default
                c.subtitle = g.name
                c.userInfo = ["group": g.id]
                c.title = a[0].isEmpty ? m.name : a[0]
                c.body = what.joined(separator: ", ").capFirst + "."
                UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "member.\(m.id).\(mem[m.id]!.hashValue)", content: c, trigger: nil))
            }
        }
        UserDefaults.standard.set(mem, forKey: memKey)
    }

    /// Dấu tên / ảnh / tài khoản của một thành viên (ảnh tính bằng một mã ngắn của dữ liệu ảnh, giống nhau giữa các lần mở app)
    private static func memberSig(_ m: HouseMember) -> String {
        var h: UInt32 = 2166136261
        m.photo?.forEach { h = (h ^ UInt32($0)) &* 16777619 }
        return [m.name, m.photo == nil ? "" : String(h), m.bin ?? "", m.acct ?? ""].joined(separator: "\u{1F}")
    }

    /// Thông báo có chữ do iCloud gửi thẳng (câu chung "Nhóm chung có cập nhật mới"): nhận ra nhờ khoá "ck" trong dữ liệu kèm theo
    static func isGenericAlert(_ info: [AnyHashable: Any]) -> Bool { info["ck"] != nil }

    /// Gỡ các câu chung đang nằm trong Trung tâm thông báo: app đã chạy và đã tự báo đầy đủ (hoặc người dùng đang mở app), câu chung thành thừa
    func dropGenericAlerts() {
        let center = UNUserNotificationCenter.current()
        center.getDeliveredNotifications { list in
            let ids = list.filter { House.isGenericAlert($0.request.content.userInfo) }.map(\.request.identifier)
            if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
        }
    }

    /// Xin quyền thông báo và đăng ký nhận đẩy (một lần, khi đã ở trong nhóm).
    private func enableNotifications() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        UIApplication.shared.registerForRemoteNotifications()
        await subscribe()
    }

    /// Xoá có Hoàn tác: ẩn ngay, hiện "Đã xoá · Hoàn tác" như khoản chi của mình; hết thanh mà không hoàn tác mới xoá thật
    /// (cả nhóm thấy mất sau lúc đó). Nhớ nhóm từ lúc vuốt: trong lúc chờ người dùng có thể đã về danh sách nhóm hay đóng bảng.
    /// Phần của mình trong chi tiêu cá nhân chỉ bỏ khi khoản chung đã xoá được; không xoá được (mất mạng) thì khoản hiện lại
    func softDelete(_ id: String) {
        guard let gid = currentID, !hidden.contains(id) else { return }
        withAnimation(.snappy) { _ = hidden.insert(id) }
        let token = UUID()
        deleting[id] = token
        Store.shared.show(L("Đã xoá")) { [weak self] in
            self?.deleting[id] = nil
            withAnimation(.snappy) { _ = self?.hidden.remove(id) }
        }
        Task {
            try? await Task.sleep(for: .seconds(3.6))
            guard deleting[id] == token else { return }
            deleting[id] = nil
            let ok = await delete(id, in: gid)
            withAnimation(.snappy) { _ = hidden.remove(id) }
            if ok { Store.shared.syncGroupShare(id, mine: nil) }
        }
    }
    private var deleting: [String: UUID] = [:]

    /// group nil: nhóm đang mở. Trả về true khi đã xoá trên iCloud
    @discardableResult
    func delete(_ id: String, in group: String? = nil) async -> Bool {
        if demo, let i = group == nil ? cur : groups.firstIndex(where: { $0.id == group }) {
            groups[i].spends.removeAll { $0.id == id }; groups[i].settles.removeAll { $0.id == id }; groups[i].closes.removeAll { $0.id == id }
            groups[i].members.removeAll { $0.id == id }
            return true
        }
        guard let g = group == nil ? current : groups.first(where: { $0.id == group }) else { return false }
        let gid = g.id, rid = CKRecord.ID(recordName: id, zoneID: g.zone)
        if g.records[rid]?.recordType == "Spend", !g.canEdit(id) {
            Store.shared.showError(L("Chỉ người thêm khoản này hoặc chủ nhóm mới xoá được.")); return false
        }
        busy = true; defer { busy = false }
        deletedHere.insert(id)
        do {
            let r = try await container.database(with: g.scope).modifyRecords(saving: [], deleting: [rid])
            // Kết quả của riêng bản ghi này: lệnh chạy xong mà iCloud vẫn có thể từ chối xoá nó. Đã bị xoá từ trước thì coi như xong
            if case .failure(let e)? = r.deleteResults[rid], (e as? CKError)?.code != .unknownItem { throw e }
            edits += 1
            // Trong lúc chờ, load() có thể đã xếp lại hoặc thay mảng groups, người dùng có thể đã sang nhóm khác:
            // tìm lại nhóm theo mã, không dùng chỉ số lấy từ trước
            guard let i = groups.firstIndex(where: { $0.id == gid }) else { return true }
            groups[i].records[rid] = nil
            Self.rebuild(&groups[i])
            return true
        } catch {
            deletedHere.remove(id)
            fail(error)
            return false
        }
    }

    /// Bản ghi của một thành viên / lần trả để sửa rồi lưu (gid = nil: trong nhóm đang mở). Trả về bản sao: lưu hỏng thì bỏ bản sao,
    /// bản đang dùng trong `groups` (và bản lưu trên máy) không dính thay đổi chưa lên iCloud
    private func record(_ id: String, in gid: String? = nil) -> CKRecord? {
        guard let g = gid == nil ? current : groups.first(where: { $0.id == gid }) else { return nil }
        return g.records[CKRecord.ID(recordName: id, zoneID: g.zone)]?.copy() as? CKRecord
    }

    /// strict: sửa bản ghi đã có (khoản chi, thành viên) chỉ khi trên iCloud nó chưa bị ai sửa kể từ lúc tải về. Ghi đè thì phần
    /// người kia vừa sửa (số tiền, tài khoản…) mất mà không ai biết
    private func run(_ rs: [CKRecord], strict: Bool = false) async -> Bool {
        busy = true; defer { busy = false }
        do { try await save(rs, policy: strict ? .ifServerRecordUnchanged : .changedKeys); return true }
        catch let e as CKError where e.code == .serverRecordChanged || (e.partialErrorsByItemID?.values.contains { ($0 as? CKError)?.code == .serverRecordChanged } ?? false) {
            await load(prompt: false)
            Store.shared.showError(Self.changedByOther)
            return false
        }
        catch { fail(error); return false }
    }

    private static var changedByOther: String { L("Vừa có người khác sửa mục này. Đã tải bản mới, bạn sửa lại nhé.") }

    /// Khoản này trên sổ có còn đúng như bản `e` không (người khác vừa sửa / xoá thì không)
    func isCurrent(_ e: HouseSpend) -> Bool {
        current?.spends.first { $0.id == e.id }.map { Self.spendSig($0) == Self.spendSig(e) } ?? false
    }

    private func save(_ rs: [CKRecord], policy: CKModifyRecordsOperation.RecordSavePolicy = .changedKeys) async throws {
        // Nhóm đích lấy từ chính bản ghi, không theo nhóm đang mở: trong lúc chờ iCloud người dùng có thể đã lùi ra danh sách
        // hoặc sang nhóm khác, khi đó bản ghi vừa lưu bị bỏ khỏi máy hoặc gắn nhầm nhóm
        guard let gid = rs.first?.recordID.zoneID.zoneName, let g = groups.first(where: { $0.id == gid }) else { throw CKError(.zoneNotFound) }
        let r = try await container.database(with: g.scope).modifyRecords(saving: rs, deleting: [], savePolicy: policy)
        edits += 1
        guard let i = groups.firstIndex(where: { $0.id == gid }) else { return }
        for (id, res) in r.saveResults {
            let saved = try res.get()
            if !(saved is CKShare) { groups[i].records[id] = saved }
        }
        Self.rebuild(&groups[i])
    }

    /// Một thao tác (lưu, xoá, rời nhóm…) không thành: đang có sổ thì giữ nguyên màn hình, chỉ báo lỗi bằng thanh báo;
    /// chưa có gì để hiện thì mới chuyển sang màn báo lỗi có nút Thử lại
    private func fail(_ error: Error) {
        if groups.isEmpty { phase = .failed(Self.describe(error)); return }
        phase = .ready
        Store.shared.showError(Self.describe(error))
    }

    static func describe(_ e: Error) -> String {
        guard let ck = e as? CKError else { return e.localizedDescription }
        switch ck.code {
        case .networkUnavailable, .networkFailure: return L("Không có mạng. Thử lại khi có mạng.")
        case .notAuthenticated: return L("Máy chưa đăng nhập iCloud.")
        case .quotaExceeded: return L("iCloud đã đầy dung lượng.")
        case .permissionFailure: return L("Bạn không có quyền sửa nhóm này.")
        default: return ck.localizedDescription
        }
    }
}

// MARK: Bảng mời thành viên của iOS

/// Mở bảng chia sẻ iCloud (gửi lời mời qua Tin nhắn, Zalo…, xem / xoá người tham gia).
enum HouseInvite {
    @MainActor static func present(share: CKShare, container: CKContainer) {
        let c = UICloudSharingController(share: share, container: container)
        c.availablePermissions = [.allowReadWrite, .allowPrivate]
        guard let root = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first?.rootViewController else { return }
        var top = root
        while let p = top.presentedViewController { top = p }
        top.present(c, animated: true)
    }
}

// MARK: Gửi chữ qua bảng chia sẻ của iOS

/// Bảng chia sẻ của iOS với một đoạn chữ (Zalo, Messenger, Tin nhắn đều nhận chữ thường)
enum ShareText {
    @MainActor static func present(_ text: String) {
        // Chờ menu vừa bấm đóng hẳn: đang đóng mà mở bảng thì iOS bỏ qua
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            guard let root = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first?.rootViewController else { return }
            var top = root
            while let p = top.presentedViewController { top = p }
            let c = UIActivityViewController(activityItems: [text], applicationActivities: nil)
            if let pop = c.popoverPresentationController {   // iPad: bảng nổi cần chỗ neo
                pop.sourceView = top.view
                pop.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 0, height: 0)
                pop.permittedArrowDirections = []
            }
            top.present(c, animated: true)
        }
    }
}

// MARK: Nhận lời mời

/// iOS gọi khi người được mời bấm vào link nhóm: chuyển cho House nhận lời mời.
final class HouseSceneDelegate: NSObject, UIWindowSceneDelegate {
    func windowScene(_ windowScene: UIWindowScene, userDidAcceptCloudKitShareWith metadata: CKShare.Metadata) {
        Task { @MainActor in await House.shared.accept(metadata) }
    }

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        if let m = options.cloudKitShareMetadata { Task { @MainActor in await House.shared.accept(m) } }
    }
}

final class PayAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        // Nút ngay trên thông báo: xác nhận mà không cần mở app
        center.setNotificationCategories([UNNotificationCategory(identifier: "HOUSE_CONFIRM", actions: [
            UNNotificationAction(identifier: "yes", title: L("Đã nhận được"), options: []),
            UNNotificationAction(identifier: "no", title: L("Chưa nhận được"), options: [.destructive]),
        ], intentIdentifiers: [])])
        application.registerForRemoteNotifications()
        return true
    }

    /// Đẩy im lặng từ iCloud: nhóm vừa đổi trên máy khác
    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        await House.shared.backgroundRefresh()
        return .newData
    }

    /// Đang mở app vẫn hiện thông báo
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        // Câu chung của iCloud tới lúc app đang mở trước mắt: không hiện (thay đổi đã thấy ngay trong app), chỉ tải lại nhóm
        if House.isGenericAlert(notification.request.content.userInfo) {
            Task { await House.shared.load(prompt: false) }
            return []
        }
        return [.banner, .sound]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        // Thông báo khoản chung mới chỉ có mã nhóm (chạm là mở nhóm); thông báo lần trả có thêm mã lần trả và hai nút trả lời
        // Chạm vào câu chung của iCloud (không có mã nhóm): mở mục Nhóm chung
        guard let group = info["group"] as? String else {
            if House.isGenericAlert(info) { await MainActor.run { QuickAction.shared.openHouse = true } }
            return
        }
        let id = info["settle"] as? String
        switch (response.actionIdentifier, id) {
        case ("yes", let id?): await House.shared.respondFromNotification(id, group: group, received: true)
        case ("no", let id?): await House.shared.respondFromNotification(id, group: group, received: false)
        default: await MainActor.run { House.shared.open(group); QuickAction.shared.openHouse = true }
        }
    }

    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let c = UISceneConfiguration(name: nil, sessionRole: session.role)
        c.delegateClass = HouseSceneDelegate.self
        return c
    }
}
