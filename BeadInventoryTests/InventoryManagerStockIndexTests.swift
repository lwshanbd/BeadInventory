//
//  InventoryManagerStockIndexTests.swift
//  BeadInventoryTests
//
//  覆盖 InventoryManager.stockPositionIndex 与 getStock 的核心不变量：
//  - 查过一次之后再改，查到的是新值
//  - 多品牌同 mardCode 不串色
//  - 重复 (brandId, mardCode) 行返回 first-match（与 mutator 的 firstIndex(where:) 语义一致）
//

import XCTest
@testable import BeadInventory

@MainActor
final class InventoryManagerStockIndexTests: XCTestCase {
    private let brandA = UUID()
    private let brandB = UUID()

    private func makeManager() -> InventoryManager {
        let m = InventoryManager()
        m.brandStocks = []
        return m
    }

    // MARK: - 跨品牌隔离

    func test_multi_brand_same_mardCode_does_not_cross() {
        let m = makeManager()
        m.brandStocks = [
            BrandStock(brandId: brandA, mardCode: "H01", stock: 100),
            BrandStock(brandId: brandB, mardCode: "H01", stock: 300),
        ]
        XCTAssertEqual(m.getStock(brandId: brandA, mardCode: "H01")?.stock, 100)
        XCTAssertEqual(m.getStock(brandId: brandB, mardCode: "H01")?.stock, 300)
    }

    // MARK: - 重复行 first-match 兼容

    func test_duplicate_rows_return_first_match() {
        // 历史/iCloud 同步可能在极少数情况下产生重复 (brandId, mardCode) 行。
        // 所有 mutator 都用 firstIndex(where:) 改第一条，索引必须保留 first-match
        // 语义，否则 getStock 看到的是 last-write、写路径改的是 first-write，读写错位。
        let m = makeManager()
        m.brandStocks = [
            BrandStock(brandId: brandA, mardCode: "H01", stock: 100),
            BrandStock(brandId: brandA, mardCode: "H01", stock: 999),
        ]
        XCTAssertEqual(m.getStock(brandId: brandA, mardCode: "H01")?.stock, 100)
    }

    // MARK: - lazy rebuild 时序

    func test_write_read_write_read_stays_consistent() {
        // 「第一次读把 dirty 清零后，第二次写没 mark dirty」是 lazy rebuild
        // 模式的另一典型回归。这条用例专门钉住"读后再写仍能感知到新值"。
        let m = makeManager()
        m.brandStocks = [BrandStock(brandId: brandA, mardCode: "H01", stock: 100)]
        XCTAssertEqual(m.getStock(brandId: brandA, mardCode: "H01")?.stock, 100)
        m.brandStocks[0].stock = 999
        XCTAssertEqual(m.getStock(brandId: brandA, mardCode: "H01")?.stock, 999)
    }
}
