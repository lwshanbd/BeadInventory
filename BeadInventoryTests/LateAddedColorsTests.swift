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

    /// 自动补的那条在各设备上 id 相同，从一次干净的加载里拿到它
    private func placeholderID() async throws -> UUID {
        let m = try await loadManager(try makeContainer(stocks: []))
        return try XCTUnwrap(m.getStock(brandId: kaka.id, mardCode: "KK-B348")).id
    }

    func test_edit_still_persists_when_two_devices_wrote_the_same_new_color() async throws {
        let id = try await placeholderID()
        let container = try makeContainer(stocks: [
            BrandStock(id: id, brandId: kaka.id, mardCode: "KK-B348", stock: 200),
            BrandStock(id: id, brandId: kaka.id, mardCode: "KK-B348", stock: 80),
        ])
        let m = try await loadManager(container)
        XCTAssertEqual(m.brandStocks.filter { $0.mardCode == "KK-B348" }.map(\.stock), [200])
        m.updateStock(brandId: kaka.id, mardCode: "KK-B348", newStock: 150)

        let reloaded = try await loadManager(container)
        XCTAssertEqual(reloaded.getStock(brandId: kaka.id, mardCode: "KK-B348")?.stock, 150)
    }

    func test_first_edit_does_not_overwrite_other_devices_count() async throws {
        let id = try await placeholderID()
        for remoteID in [id, UUID()] {
            let container = try makeContainer(stocks: [])
            let m = try await loadManager(container)
            // 另一台设备填的 80 已经同步进库，本机界面还没刷新
            let other = ModelContext(container)
            other.insert(SDBrandStock(from: BrandStock(id: remoteID, brandId: kaka.id, mardCode: "KK-B348", stock: 80)))
            try other.save()

            m.addStock(brandId: kaka.id, mardCode: "KK-B348", amount: 5)

            let reloaded = try await loadManager(container)
            XCTAssertEqual(reloaded.brandStocks.filter { $0.mardCode == "KK-B348" }.map(\.stock), [80])
        }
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
        XCTAssertEqual(m.confirmPurchaseRecord(id: record.id), ["没有这个"])
        XCTAssertEqual(m.getStock(brandId: kaka.id, mardCode: "#B348")?.stock, 610)
        // 没入库的留在记录里
        XCTAssertEqual(m.purchaseRecords.first?.items.map(\.colorCode), ["没有这个"])

        XCTAssertEqual(m.importStock(brandId: kaka.id, items: [("B348", 40)]), 1)
        XCTAssertEqual(m.getStock(brandId: kaka.id, mardCode: "#B348")?.stock, 650)
        // 撤回合并前的旧记录时，用它换算出现在的条目
        XCTAssertEqual(m.stockCode(brandId: kaka.id, recordedCode: "KK-B348"), "#B348")
        XCTAssertNil(m.stockCode(brandId: kaka.id, recordedCode: "没有这个"))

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
        let m = try await loadManager(container)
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
