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
}
