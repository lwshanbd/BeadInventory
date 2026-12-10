//
//  BrandStockLimitTests.swift
//  BeadInventoryTests
//
//  单色库存的上限，和数量输入框的把关。
//
//  起因是一次线上事故：新建品牌时「每色库存」填进了 10^18，合并品牌后每个颜色
//  都是 10^18 + 1000，库存页一算「总库存」就整数溢出，App 从此打不开。
//

import XCTest
@testable import BeadInventory

final class BrandStockLimitTests: XCTestCase {
    private let brand = UUID()

    // MARK: - 上限

    /// 事故现场的原样数据：十个颜色、每个 10^18 + 1000，求和不能再溢出。
    func test_sum_of_huge_stocks_does_not_overflow() {
        let stocks = (1...10).map {
            BrandStock(brandId: brand, mardCode: "A\($0)", stock: 1_000_000_000_000_001_000)
        }
        let total = stocks.reduce(0) { $0 + $1.available }
        XCTAssertEqual(total, 10 * BrandStock.maxCount)
    }

    /// 合并、加库存这类「在原数上再加一笔」的写法，结果同样停在上限。
    func test_assignment_and_accumulation_are_clamped() {
        var stock = BrandStock(brandId: brand, mardCode: "A1", stock: 1000)
        stock.stock += 1_000_000_000_000_000_000
        XCTAssertEqual(stock.stock, BrandStock.maxCount)

        stock.used = Int.max
        XCTAssertEqual(stock.used, BrandStock.maxCount)
        stock.used = Int.min
        XCTAssertEqual(stock.used, -BrandStock.maxCount)
    }

    /// 正常范围里的数一个都不能动，负数（撤回减出来的）也照旧保留。
    func test_normal_values_are_untouched() {
        var stock = BrandStock(brandId: brand, mardCode: "A1", stock: 1000, used: 300)
        stock.stock += 500
        stock.used -= 400
        XCTAssertEqual(stock.stock, 1500)
        XCTAssertEqual(stock.used, -100)
        XCTAssertEqual(stock.available, 1600)
    }

    /// 备份恢复、旧数据迁移走解码这条路，也要过上限。
    func test_decoding_clamps() throws {
        let json = """
        {"id":"\(UUID().uuidString)","brandId":"\(brand.uuidString)","mardCode":"A1","stock":1000000000000001000,"used":5}
        """
        let stock = try JSONDecoder().decode(BrandStock.self, from: Data(json.utf8))
        XCTAssertEqual(stock.stock, BrandStock.maxCount)
        XCTAssertEqual(stock.used, 5)
    }

    // MARK: - 数量输入框

    func test_amount_text_accepts_up_to_six_digits() {
        XCTAssertEqual(BrandStock.sanitizedAmountText(old: "", new: "5"), "5")
        XCTAssertEqual(BrandStock.sanitizedAmountText(old: "99999", new: "999999"), "999999")
        XCTAssertEqual(BrandStock.sanitizedAmountText(old: "5", new: ""), "")
        XCTAssertEqual(BrandStock.sanitizedAmountText(old: "", new: "１２３"), "123")
    }

    /// 超长、带别的字符的输入整段不收，保持原值。
    func test_amount_text_rejects_overlong_and_non_digits() {
        XCTAssertEqual(BrandStock.sanitizedAmountText(old: "999999", new: "9999999"), "999999")
        XCTAssertEqual(BrandStock.sanitizedAmountText(old: "1000", new: "10.5"), "1000")
        XCTAssertEqual(BrandStock.sanitizedAmountText(old: "1000", new: "-1000"), "1000")
    }

    /// 库里已有的大数、负数填进输入框以后，要能一位一位退掉，但不能再往长里加。
    func test_amount_text_lets_user_delete_out_of_range_value() {
        XCTAssertEqual(BrandStock.sanitizedAmountText(old: "999999999", new: "99999999"), "99999999")
        XCTAssertEqual(BrandStock.sanitizedAmountText(old: "999999999", new: "9999999990"), "999999999")
        XCTAssertEqual(BrandStock.sanitizedAmountText(old: "-5", new: "-"), "-")
        XCTAssertEqual(BrandStock.sanitizedAmountText(old: "-", new: ""), "")
    }
}
