//
//  StockHistoryClampTests.swift
//  BeadInventoryTests
//
//  库存碰到 `BrandStock.maxCount` 被收住时，历史里记的量要跟实际变化一致。
//  记成请求量的话，撤回会把用户原有的库存也减掉，而且是静默的：
//  上限的颜色点 +50，库存没变，撤回后却少了 50。
//
//  `HistoryManager.shared` 换成内存库，跟 `PartsSheetUsageSyncTests` 一样，
//  免得往模拟器真实库里写历史。
//

import XCTest
import SwiftData
@testable import BeadInventory

@MainActor
final class StockHistoryClampTests: XCTestCase {
    private let brandId = UUID()
    private var manager: InventoryManager!
    private weak var previousHistoryOwner: InventoryManager?

    override func setUp() async throws {
        try await super.setUp()
        let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: SDHistoryRecord.self, configurations: config)
        HistoryManager.shared.setModelContext(ModelContext(container))
        await HistoryManager.shared.loadTask?.value

        manager = InventoryManager()
        manager.brandStocks = []
        previousHistoryOwner = HistoryManager.shared.inventoryManager
        HistoryManager.shared.inventoryManager = manager
    }

    override func tearDown() async throws {
        HistoryManager.shared.inventoryManager = previousHistoryOwner
        manager = nil
        await HistoryManager.shared.loadTask?.value
        try await super.tearDown()
    }

    private func stockRecords() -> [HistoryRecord] {
        HistoryManager.shared.records.filter { $0.entityName == "A1" }
    }

    private func changeAmount(of record: HistoryRecord) throws -> Int {
        let data = try XCTUnwrap(record.beforeSnapshot)
        return try JSONDecoder().decode(StockChangeSnapshot.self, from: data).changeAmount
    }

    /// 已经在上限的颜色，加多少都不变，也就不该留一条能撤回的记录。
    func test_add_at_cap_records_nothing() {
        manager.brandStocks = [BrandStock(brandId: brandId, mardCode: "A1", stock: BrandStock.maxCount)]

        manager.addStock(brandId: brandId, mardCode: "A1", amount: 50)

        XCTAssertEqual(manager.brandStocks[0].stock, BrandStock.maxCount)
        XCTAssertTrue(stockRecords().isEmpty)
    }

    /// 离上限还差 10 时加 50：只加上 10，撤回也只减 10，回到原来的数。
    func test_add_near_cap_undo_restores_original() throws {
        let original = BrandStock.maxCount - 10
        manager.brandStocks = [BrandStock(brandId: brandId, mardCode: "A1", stock: original)]

        manager.addStock(brandId: brandId, mardCode: "A1", amount: 50)
        XCTAssertEqual(manager.brandStocks[0].stock, BrandStock.maxCount)

        let record = try XCTUnwrap(stockRecords().first)
        XCTAssertEqual(try changeAmount(of: record), 10)

        guard case .success = HistoryManager.shared.revert(record.id) else {
            return XCTFail("撤回失败")
        }
        XCTAssertEqual(manager.brandStocks[0].stock, original)
    }

    /// 扣减同理：已用离上限还差 3 时扣 5，只记 3。
    func test_use_near_cap_records_applied_amount() throws {
        manager.brandStocks = [BrandStock(brandId: brandId, mardCode: "A1", stock: 0, used: BrandStock.maxCount - 3)]

        manager.useStock(brandId: brandId, mardCode: "A1", amount: 5)

        XCTAssertEqual(manager.brandStocks[0].used, BrandStock.maxCount)
        let record = try XCTUnwrap(stockRecords().first)
        XCTAssertEqual(try changeAmount(of: record), 3)
    }

    /// 正常范围里照旧记请求量。
    func test_add_in_normal_range_records_full_amount() throws {
        manager.brandStocks = [BrandStock(brandId: brandId, mardCode: "A1", stock: 1000)]

        manager.addStock(brandId: brandId, mardCode: "A1", amount: 50)

        let record = try XCTUnwrap(stockRecords().first)
        XCTAssertEqual(try changeAmount(of: record), 50)
        XCTAssertEqual(manager.brandStocks[0].stock, 1050)
    }
}
