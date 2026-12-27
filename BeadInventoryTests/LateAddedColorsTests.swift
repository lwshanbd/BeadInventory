//
//  LateAddedColorsTests.swift
//  BeadInventoryTests
//
//  色表新增色号后，老的卡卡品牌要自动看得到（库存 0），
//  而且不能动到用户已有的库存。错了用户只会觉得「这个颜色找不到」或「我填的数没了」。
//

import XCTest
import SwiftData
@testable import BeadInventory

@MainActor
final class LateAddedColorsTests: XCTestCase {
    private let kaka = Brand(name: "老卡卡", colorSystem: .kaka)
    private let mard = Brand(name: "老MARD", colorSystem: .mard)

    private func makeContainer(stocks: [BrandStock], customs: [CustomColor] = []) throws -> ModelContainer {
        let schema = Schema(versionedSchema: CurrentSchema.self)
        let container = try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)]
        )
        let context = ModelContext(container)
        context.insert(SDBrand(from: kaka))
        context.insert(SDBrand(from: mard))
        stocks.forEach { context.insert(SDBrandStock(from: $0)) }
        customs.forEach { context.insert(SDCustomColor(from: $0)) }
        try context.save()
        return container
    }

    private func loadManager(_ container: ModelContainer) async throws -> InventoryManager {
        let manager = InventoryManager(modelContext: ModelContext(container))
        manager.loadData()
        for _ in 0..<500 where !manager.hasCompletedInitialLoad {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(manager.hasCompletedInitialLoad)
        return manager
    }

    private func storedCodes(_ container: ModelContainer) throws -> [String] {
        try ModelContext(container).fetch(FetchDescriptor<SDBrandStock>()).map(\.mardCode)
    }

    func test_old_kaka_brand_gets_new_colors_at_zero_without_touching_existing() async throws {
        let container = try makeContainer(stocks: [
            BrandStock(brandId: kaka.id, mardCode: "H7", stock: 300),
            BrandStock(brandId: kaka.id, mardCode: "KK-B300", stock: 50),
            BrandStock(brandId: kaka.id, mardCode: "KK-B301", stock: 0, isHidden: true),
            BrandStock(brandId: mard.id, mardCode: "H7", stock: 100),
        ])
        let m = try await loadManager(container)

        let added = try XCTUnwrap(m.getStock(brandId: kaka.id, mardCode: "KK-B348"))
        XCTAssertEqual(added.stock, 0)
        XCTAssertFalse(added.isHidden)
        XCTAssertEqual(m.getStock(brandId: kaka.id, mardCode: "H7")?.stock, 300)
        XCTAssertEqual(m.getStock(brandId: kaka.id, mardCode: "KK-B300")?.stock, 50)
        XCTAssertEqual(m.getStock(brandId: kaka.id, mardCode: "KK-B301")?.isHidden, true)
        XCTAssertNil(m.getStock(brandId: mard.id, mardCode: "KK-B348"))
    }

    func test_only_edited_new_color_is_saved_and_survives_reload() async throws {
        let container = try makeContainer(stocks: [BrandStock(brandId: kaka.id, mardCode: "H7", stock: 300)])
        let m = try await loadManager(container)
        m.addStock(brandId: kaka.id, mardCode: "KK-B348", amount: 200)

        XCTAssertEqual(try storedCodes(container).sorted(), ["H7", "KK-B348"])
        // 存完之后，没动过的新色号还得留在列表里
        XCTAssertEqual(m.getStock(brandId: kaka.id, mardCode: "KK-B347")?.stock, 0)

        let reloaded = try await loadManager(container)
        XCTAssertEqual(reloaded.getStock(brandId: kaka.id, mardCode: "KK-B348")?.stock, 200)
        XCTAssertEqual(reloaded.brandStocks.filter { $0.mardCode == "KK-B348" }.count, 1)
    }

    func test_row_synced_from_another_device_replaces_placeholder() async throws {
        let container = try makeContainer(stocks: [BrandStock(brandId: kaka.id, mardCode: "H7", stock: 300)])
        let m = try await loadManager(container)
        let other = ModelContext(container)
        other.insert(SDBrandStock(from: BrandStock(brandId: kaka.id, mardCode: "KK-B348", stock: 80)))
        try other.save()

        m.addStock(brandId: kaka.id, mardCode: "H7", amount: 1)

        XCTAssertEqual(m.getStock(brandId: kaka.id, mardCode: "KK-B348")?.stock, 80)
        XCTAssertEqual(m.brandStocks.filter { $0.mardCode == "KK-B348" }.count, 1)
    }

    // MARK: - 用户早就自己建过同名色号

    func test_users_own_color_wins_over_new_preset_with_same_code() async throws {
        let own = CustomColor(colorCode: "B348", colorHex: "123456")
        let container = try makeContainer(
            stocks: [BrandStock(brandId: kaka.id, mardCode: own.mardCode, stock: 500)],
            customs: [own]
        )
        let m = try await loadManager(container)

        XCTAssertEqual(m.allBeadColors.filter { $0.displayCode(for: .kaka) == "B348" }.map(\.mardCode), ["#B348"])
        XCTAssertEqual(m.findColor(byCode: "B348")?.mardCode, "#B348")
        XCTAssertNil(m.getStock(brandId: kaka.id, mardCode: "KK-B348"))
        XCTAssertEqual(m.getStock(brandId: kaka.id, mardCode: "#B348")?.stock, 500)
        // 没重名的照常出现
        XCTAssertEqual(m.getStock(brandId: kaka.id, mardCode: "KK-B347")?.stock, 0)

        // 扣减扣在用户自己的那份上
        XCTAssertTrue(m.deductFromStock(brandId: kaka.id, colorCode: "B348", amount: 20))
        XCTAssertEqual(m.getStock(brandId: kaka.id, mardCode: "#B348")?.available, 480)

        // 用户改名之后，预设的才出现；自己的库存跟着新名字走
        XCTAssertTrue(m.updateCustomColor(id: own.id, colorCode: "MY348"))
        XCTAssertEqual(m.getStock(brandId: kaka.id, mardCode: "KK-B348")?.stock, 0)
        XCTAssertEqual(m.getStock(brandId: kaka.id, mardCode: "#MY348")?.available, 480)
        XCTAssertEqual(m.findColor(byCode: "B348")?.mardCode, "KK-B348")
    }

    func test_existing_preset_stock_is_merged_into_users_own_color_once() async throws {
        let own = CustomColor(colorCode: "B348", colorHex: "123456")
        let container = try makeContainer(
            stocks: [
                BrandStock(brandId: kaka.id, mardCode: "KK-B348", stock: 80, used: 10),
                BrandStock(brandId: kaka.id, mardCode: own.mardCode, stock: 500),
            ],
            customs: [own]
        )
        // 加载两次：第二次不能再加一遍
        _ = try await loadManager(container)
        let m = try await loadManager(container)

        XCTAssertEqual(try storedCodes(container), ["#B348"])
        XCTAssertEqual(m.getStock(brandId: kaka.id, mardCode: "#B348")?.stock, 580)
        XCTAssertEqual(m.getStock(brandId: kaka.id, mardCode: "#B348")?.used, 10)
        // 旧计划里写着预设色号的，认到用户自己的颜色
        XCTAssertEqual(m.findColor(byMardCode: "KK-B348")?.colorHex, "123456")
        XCTAssertEqual(m.findColor(byCode: "KK-B348")?.colorHex, "123456")
    }

    func test_preset_stock_survives_when_brand_has_no_row_for_users_color() async throws {
        // 自定义色号先同步到、它在这个品牌下的条目还没到
        let own = CustomColor(colorCode: "B348", colorHex: "123456")
        let container = try makeContainer(
            stocks: [BrandStock(brandId: kaka.id, mardCode: "KK-B348", stock: 80)],
            customs: [own]
        )
        _ = try await loadManager(container)
        let m = try await loadManager(container)
        XCTAssertEqual(try storedCodes(container), ["#B348"])
        XCTAssertEqual(m.getStock(brandId: kaka.id, mardCode: "#B348")?.stock, 80)
    }

    // MARK: - 两台设备各填各的

    func test_two_devices_filled_same_new_color_offline() async throws {
        let container = try makeContainer(stocks: [
            BrandStock(brandId: kaka.id, mardCode: "KK-B348", stock: 200),
            BrandStock(brandId: kaka.id, mardCode: "KK-B348", stock: 80),
        ])
        let m = try await loadManager(container)
        XCTAssertEqual(m.brandStocks.filter { $0.mardCode == "KK-B348" }.map(\.stock), [200])
        XCTAssertEqual(try storedCodes(container), ["KK-B348"])

        // 用户改小的数不能弹回去
        m.updateStock(brandId: kaka.id, mardCode: "KK-B348", newStock: 50)
        let reloaded = try await loadManager(container)
        XCTAssertEqual(reloaded.getStock(brandId: kaka.id, mardCode: "KK-B348")?.stock, 50)
    }

    /// 另一台设备填的数已经同步进库，本机界面还没刷新，这时本机改了数
    private func remoteWrites(_ stock: BrandStock, to container: ModelContainer, deleting code: String? = nil) throws {
        let other = ModelContext(container)
        if let code {
            for row in try other.fetch(FetchDescriptor<SDBrandStock>()) where row.mardCode == code { other.delete(row) }
        }
        other.insert(SDBrandStock(from: stock))
        try other.save()
    }

    func test_edit_before_refresh_keeps_both_devices_changes_and_undo_is_exact() async throws {
        let container = try makeContainer(stocks: [])
        let m = try await loadManager(container)
        try remoteWrites(BrandStock(brandId: kaka.id, mardCode: "KK-B348", stock: 80), to: container)

        m.updateStock(brandId: kaka.id, mardCode: "KK-B348", newStock: 5)
        XCTAssertEqual(m.getStock(brandId: kaka.id, mardCode: "KK-B348")?.stock, 85)
        XCTAssertEqual(try storedCodes(container), ["KK-B348"])

        let record = try XCTUnwrap(HistoryManager.shared.records.first)
        let previousManager = HistoryManager.shared.inventoryManager
        HistoryManager.shared.inventoryManager = m
        defer { HistoryManager.shared.inventoryManager = previousManager }
        _ = HistoryManager.shared.revert(record.id)
        XCTAssertEqual(m.getStock(brandId: kaka.id, mardCode: "KK-B348")?.stock, 80)
    }

    func test_row_replaced_by_other_device_is_not_bounced_back() async throws {
        let container = try makeContainer(stocks: [
            BrandStock(brandId: kaka.id, mardCode: "KK-B348", stock: 200),
            BrandStock(brandId: kaka.id, mardCode: "H7", stock: 300),
        ])
        let m = try await loadManager(container)
        // 旧版 App 重置库存会删旧条目、建新条目
        try remoteWrites(BrandStock(brandId: kaka.id, mardCode: "KK-B348", stock: 30), to: container, deleting: "KK-B348")

        m.addStock(brandId: kaka.id, mardCode: "H7", amount: 1)

        XCTAssertEqual(m.brandStocks.filter { $0.mardCode == "KK-B348" }.map(\.stock), [30])
    }

    func test_color_hidden_on_other_device_stays_hidden() async throws {
        let container = try makeContainer(stocks: [BrandStock(brandId: kaka.id, mardCode: "H7", stock: 300)])
        let m = try await loadManager(container)
        try remoteWrites(BrandStock(brandId: kaka.id, mardCode: "KK-B348", stock: 0, isHidden: true), to: container)

        m.addStock(brandId: kaka.id, mardCode: "H7", amount: 1)

        XCTAssertEqual(m.getStock(brandId: kaka.id, mardCode: "KK-B348")?.isHidden, true)
        let reloaded = try await loadManager(container)
        XCTAssertEqual(reloaded.getStock(brandId: kaka.id, mardCode: "KK-B348")?.isHidden, true)
    }

    func test_empty_hidden_preset_row_does_not_hide_users_own_color() async throws {
        let own = CustomColor(colorCode: "B285", colorHex: "123456")
        let container = try makeContainer(stocks: [
            BrandStock(brandId: kaka.id, mardCode: own.mardCode, stock: 0),
            BrandStock(brandId: kaka.id, mardCode: "KK-B285", stock: 0, isHidden: true),
        ], customs: [own])
        let m = try await loadManager(container)
        XCTAssertEqual(m.getStock(brandId: kaka.id, mardCode: "#B285")?.isHidden, false)
        XCTAssertEqual(try storedCodes(container), ["#B285"])
    }

    func test_two_preset_rows_merge_into_users_color_without_double_counting() async throws {
        let own = CustomColor(colorCode: "B348", colorHex: "123456")
        let container = try makeContainer(stocks: [
            BrandStock(brandId: kaka.id, mardCode: own.mardCode, stock: 500),
            BrandStock(brandId: kaka.id, mardCode: "KK-B348", stock: 200),
            BrandStock(brandId: kaka.id, mardCode: "KK-B348", stock: 80),
        ], customs: [own])
        _ = try await loadManager(container)
        let m = try await loadManager(container)
        XCTAssertEqual(m.brandStocks.filter { $0.mardCode == "#B348" }.map(\.stock), [700])
    }

    // MARK: - 到货、导入、撤回、重置都认得用户自己的那个

    func test_arrival_import_and_reset_use_users_own_color() async throws {
        let own = CustomColor(colorCode: "B348", colorHex: "123456")
        let container = try makeContainer(
            stocks: [BrandStock(brandId: kaka.id, mardCode: own.mardCode, stock: 500)],
            customs: [own]
        )
        let m = try await loadManager(container)
        // 运输记录和当前品牌存在 UserDefaults 里，跑完要还原
        let (savedRecords, savedBrandId) = (m.purchaseRecords, m.currentBrandId)
        defer { m.purchaseRecords = savedRecords; m.currentBrandId = savedBrandId; m.saveData() }

        let record = PurchaseRecord(name: "测试", brandId: kaka.id, items: [
            PurchaseItem(colorCode: "KK-B348", quantity: 100),
            PurchaseItem(colorCode: "B348", quantity: 10),
            PurchaseItem(colorCode: "没有这个", quantity: 7),
        ])
        m.purchaseRecords = [record]
        XCTAssertEqual(m.confirmPurchaseRecord(id: record.id), .unmatched(["没有这个"]))
        XCTAssertEqual(m.getStock(brandId: kaka.id, mardCode: "#B348")?.stock, 610)
        // 没入库的留在记录里
        XCTAssertEqual(m.purchaseRecords.first?.items.map(\.colorCode), ["没有这个"])

        XCTAssertEqual(m.importStock(brandId: kaka.id, items: [("B348", 40)]), 1)
        XCTAssertEqual(m.getStock(brandId: kaka.id, mardCode: "#B348")?.stock, 650)
        // 撤回合并前的旧记录时，用它换算出现在的条目
        XCTAssertEqual(m.stockCode(brandId: kaka.id, recordedCode: "KK-B348"), "#B348")
        XCTAssertNil(m.stockCode(brandId: kaka.id, recordedCode: "没有这个"))
        // MARD 的 B8 是绿色，卡卡的 B8 是近黑色（H6）。不能把前者记到后者上
        m.brandStocks.append(BrandStock(brandId: kaka.id, mardCode: "H6", stock: 0))
        XCTAssertNil(m.stockCode(brandId: kaka.id, recordedCode: "B8"))

        m.currentBrandId = kaka.id
        m.resetAllStock(to: 30)
        XCTAssertEqual(m.getStock(brandId: kaka.id, mardCode: "#B348")?.stock, 30)
    }

    func test_merging_brands_keeps_hidden_new_colors_hidden() async throws {
        let target = Brand(name: "新卡卡", colorSystem: .kaka)
        let container = try makeContainer(stocks: [
            BrandStock(brandId: target.id, mardCode: "KK-B348", stock: 0, isHidden: true)
        ])
        let context = ModelContext(container)
        context.insert(SDBrand(from: target))
        try context.save()
        let m = try await loadManager(container)

        XCTAssertTrue(m.mergeBrands(sourceBrandId: kaka.id, targetBrandId: target.id))
        XCTAssertEqual(m.getStock(brandId: target.id, mardCode: "KK-B348")?.isHidden, true)
    }

    func test_background_refresh_still_applies_with_placeholders() async throws {
        let container = try makeContainer(stocks: [BrandStock(brandId: kaka.id, mardCode: "H7", stock: 300)])
        // 多几个卡卡品牌，补出来的空条目超过 200 条、库里只有 1 条：不能被当成「库存骤降」拦下
        let context = ModelContext(container)
        for i in 0..<4 { context.insert(SDBrand(from: Brand(name: "卡卡\(i)", colorSystem: .kaka))) }
        try context.save()
        let m = try await loadManager(container)
        XCTAssertGreaterThan(m.brandStocks.count, 200)
        let other = ModelContext(container)
        try other.fetch(FetchDescriptor<SDBrandStock>()).first?.stock = 250
        try other.save()

        m.refreshFromPersistentStore(reason: "test")
        for _ in 0..<300 where m.getStock(brandId: kaka.id, mardCode: "H7")?.stock != 250 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(m.getStock(brandId: kaka.id, mardCode: "H7")?.stock, 250)
    }
}
