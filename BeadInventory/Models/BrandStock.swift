//
//  BrandStock.swift
//  BeadInventory
//
//  品牌库存模型 - 记录某品牌下某颜色的库存
//

import Foundation

struct BrandStock: Identifiable, Codable, Hashable, Sendable {
    /// 单色库存、已用的上限。
    ///
    /// 没有上限的时候，数量框里多按几个 0 就能存进 10^18 这样的数；十个这样的颜色
    /// 一求和就超出 Int，库存页一算「总库存」进程就被系统终止 —— 数已经落盘，
    /// 之后每次启动都崩，用户再也打不开 App。
    ///
    /// 上限放在模型上：读库、iCloud 同步、合并、导入、输入写进来的数都过这一关，
    /// 任何地方再对库存求和都不用各自设防。取 9 位，正常使用到不了
    /// （一次输入最多 6 位，见 `maxInputDigits`），全部色号加起来也远在 Int 范围内。
    static let maxCount = 999_999_999

    let id: UUID
    let brandId: UUID          // 关联的品牌 ID
    let mardCode: String       // 使用 MARD 色号作为颜色的唯一标识
    var stock: Int {           // 库存数量
        didSet { stock = Self.clamped(stock) }
    }
    var used: Int {            // 已使用数量
        didSet { used = Self.clamped(used) }
    }
    var isHidden: Bool         // 是否隐藏（隐藏的色号不显示在库存列表中）

    var available: Int {
        stock - used
    }

    /// 把数量收进 ±`maxCount`。下限对称：撤回类操作会把数减下去，负数照旧保留。
    static func clamped(_ value: Int) -> Int {
        min(max(value, -maxCount), maxCount)
    }

    init(
        id: UUID = UUID(),
        brandId: UUID,
        mardCode: String,
        stock: Int = 1000,
        used: Int = 0,
        isHidden: Bool = false
    ) {
        self.id = id
        self.brandId = brandId
        self.mardCode = mardCode
        // 初始化不会触发 didSet，这里要自己收一次
        self.stock = Self.clamped(stock)
        self.used = Self.clamped(used)
        self.isHidden = isHidden
    }

    // 自定义解码器以支持向后兼容（旧数据没有 isHidden 字段）
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        brandId = try container.decode(UUID.self, forKey: .brandId)
        mardCode = try container.decode(String.self, forKey: .mardCode)
        stock = try Self.clamped(container.decode(Int.self, forKey: .stock))
        used = try Self.clamped(container.decode(Int.self, forKey: .used))
        // 向后兼容：旧数据没有 isHidden 字段时默认为 false
        isHidden = try container.decodeIfPresent(Bool.self, forKey: .isHidden) ?? false
    }
}

// MARK: - 数量输入

extension BrandStock {
    /// 数量输入框一次最多收几位。
    static let maxInputDigits = 6

    /// 数量输入框的把关：只收 0-9（全角数字转成半角），最多 `maxInputDigits` 位。
    /// 有别的字符或超长，整段不收、返回原值，免得悄悄存成另一个数。
    ///
    /// 原值本身就不合格时（库里已有的大数、负数被填进了输入框），只许往短里删，
    /// 不然这种数用户连退格都退不掉。
    static func sanitizedAmountText(old: String, new: String) -> String {
        if let digits = amountDigits(new) { return digits }
        if amountDigits(old) == nil, new.count < old.count { return new }
        return old
    }

    /// 合格的数量文本转成半角数字；不合格返回 nil。
    private static func amountDigits(_ text: String) -> String? {
        let digits = text.compactMap { c -> Character? in
            guard let v = c.wholeNumberValue, (0...9).contains(v) else { return nil }
            return Character(String(v))
        }
        guard digits.count == text.count, digits.count <= maxInputDigits else { return nil }
        return String(digits)
    }
}
