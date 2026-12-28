//
//  InventoryManagerInitialLoadTests.swift
//  BeadInventoryTests
//
//  首次读取和刷新都改到后台之后，读取途中用户已经能改数据了。这里管的是：
//  晚回来的结果不能盖掉用户刚改的内容，读不出来时也要有出口，不能一直转圈。
//

import XCTest
import SwiftData
import UIKit
@testable import BeadInventory

@MainActor
final class InventoryManagerInitialLoadTests: XCTestCase {
    private var storeDir: URL!

    override func setUpWithError() throws {
        storeDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("initial-load-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: storeDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: storeDir)
    }

    /// 真实磁盘文件存储（不是内存库）—— 首次读取的 fetch 要打到真实 SQLite 文件，
    /// 才谈得上复现「首次开库 + 大表扫描」的耗时；内存库没有 pread 之类的磁盘 I/O。
    private func makeFileBackedContainer() throws -> ModelContainer {
        let schema = Schema(versionedSchema: CurrentSchema.self)
        let storeURL = storeDir.appendingPathComponent("initial-load.store")
        let config = ModelConfiguration(schema: schema, url: storeURL, cloudKitDatabase: .none)
        return try ModelContainer(for: schema, configurations: [config])
    }

    /// 随机噪声 PNG：逐像素随机字节让 DEFLATE 基本失效，文件大小逼近原始像素数据，
    /// 模拟老项目里「全分辨率照片直接存 blob」的真实体量。
    private func makeNoisyPNG(width: Int, height: Int) -> Data {
        var buffer = Data(count: width * height * 4)
        buffer.withUnsafeMutableBytes { raw in
            arc4random_buf(raw.baseAddress, raw.count)
        }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.noneSkipLast.rawValue
        guard let provider = CGDataProvider(data: buffer as CFData),
              let cgImage = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
              ) else {
            fatalError("构造噪声 CGImage 失败")
        }
        guard let png = UIImage(cgImage: cgImage).pngData() else {
            fatalError("噪声图编码 PNG 失败")
        }
        return png
    }

    /// 播种一个「大库」：品牌 + 整套库存 + 带大 blob 的项目。
    /// 数量级参照历史事故里反复出现的重度用户（数百项目 / 每品牌整套色号库存）。
    @discardableResult
    private func seedLargeStore(
        in container: ModelContainer,
        brandCount: Int,
        stocksPerBrand: Int,
        projectCount: Int,
        blob: Data
    ) throws -> [UUID] {
        let ctx = ModelContext(container)
        var brandIDs: [UUID] = []
        for b in 0..<brandCount {
            let brand = SDBrand(from: Brand(name: "品牌\(b)", sortOrder: b))
            ctx.insert(brand)
            brandIDs.append(brand.id)
            for s in 0..<stocksPerBrand {
                ctx.insert(SDBrandStock(from: BrandStock(
                    brandId: brand.id,
                    mardCode: "H\(String(format: "%03d", s))",
                    stock: 1000,
                    used: 0
                )))
            }
        }
        for p in 0..<projectCount {
            // 一半带 thumbnail、一半带 finishedImage，让 4 个 blob 存在性查询都有活干。
            ctx.insert(SDProjectRecord(
                name: "项目\(p)",
                totalBeads: p,
                thumbnail: p % 2 == 0 ? blob : nil,
                finishedImage: p % 2 == 1 ? blob : nil,
                displayThumbnail: nil,
                beadUsages: []
            ))
        }
        try ctx.save()
        return brandIDs
    }

    // MARK: - refresh 路径（2.4GB 种子库实测的白屏真凶）

    /// 内存里有未保存编辑时，后台 refresh 的结果必须被丢弃，不得整份盖掉用户改动。
    ///
    /// 旧同步实现靠「主线程被占住、用户根本没机会编辑」来保证这一点；异步化之后
    /// fetch 在途窗口有几百 ms 到数秒，这个闸门（基线脏检查）是替代保障。
    func test_refresh_discards_result_when_local_unsaved_edits_exist() async throws {
        let container = try makeFileBackedContainer()
        try seedLargeStore(
            in: container,
            brandCount: 3,
            stocksPerBrand: 50,
            projectCount: 10,
            blob: makeNoisyPNG(width: 600, height: 360)
        )
        let m = InventoryManager(modelContext: ModelContext(container))
        m.performInitialLoadIfNeeded(reason: "unitTest.dirtyGuard")
        await m.initialLoadTask?.value
        XCTAssertTrue(m.hasCompletedInitialLoad)

        // 未保存的本地编辑：基线（refreshBaselines 已在加载时建立）与内存出现差异
        let edited = m.brands + [Brand(name: "本地未保存新品牌")]
        m.brands = edited

        m.refreshFromPersistentStore(reason: "unitTest.dirtyRefresh")
        XCTAssertNotNil(m.refreshTask)
        await m.refreshTask?.value

        XCTAssertEqual(m.brands, edited, "refresh 结果应被丢弃——应用它会把未保存的本地编辑整份盖掉")
    }

    // MARK: - 异步化之后新增的竞态闸门

    /// 用户在读取在途时点「以本地模式继续」，随后的后台结果不得覆盖内存。
    ///
    /// 同步实现里「在途」窗口是 0，所以这个竞态不存在；改成异步后窗口有几百毫秒到数秒，
    /// 用户在这段时间里已经可以浏览并修改内存中的数据。若不作废在途结果，
    /// 它返回时会把用户刚改的内容整份盖掉 —— 属于静默数据丢失。
    func test_local_fallback_during_flight_discards_stale_background_result() async throws {
        let container = try makeFileBackedContainer()
        let blob = makeNoisyPNG(width: 700, height: 420)
        try seedLargeStore(
            in: container,
            brandCount: 4,
            stocksPerBrand: 150,
            projectCount: 30,
            blob: blob
        )

        let m = InventoryManager(modelContext: ModelContext(container))
        m.performInitialLoadIfNeeded(reason: "unitTest.fallbackRace")
        XCTAssertTrue(m.isInitialLoadInProgress)

        let inFlightTask = m.initialLoadTask
        XCTAssertNotNil(inFlightTask, "应存在在途的后台读取任务")

        // 用户放弃等待，进入本地模式，并在内存里留下自己的改动。
        m.continueInLocalFallbackMode(reason: "unitTest")
        XCTAssertTrue(m.isUsingLocalFallbackMode)
        XCTAssertTrue(m.hasCompletedInitialLoad, "本地模式应立即解除 UI 屏蔽")

        let userEditedBrand = Brand(name: "用户在本地模式下新建的品牌")
        m.brands = [userEditedBrand]

        // 等在途读取真正跑完（它无法被取消，只能让结果失效）。
        await inFlightTask?.value

        // 关键断言：后台结果必须被丢弃，用户的内存改动原封不动。
        XCTAssertEqual(
            m.brands, [userEditedBrand],
            "在途后台读取的结果覆盖了用户在本地模式下的改动——代次闸门失效"
        )
        XCTAssertTrue(m.isUsingLocalFallbackMode, "过期结果不应把用户拉出本地模式")
    }

    func test_local_fallback_does_not_persist_project_image_updates() async throws {
        let container = try makeFileBackedContainer()
        let seedContext = ModelContext(container)
        let originalThumbnail = Data([0x01, 0x02, 0x03])
        let project = SDProjectRecord(
            name: "本地模式图片",
            thumbnail: originalThumbnail,
            beadUsages: []
        )
        seedContext.insert(project)
        try seedContext.save()
        let projectID = project.id

        let manager = InventoryManager(modelContext: ModelContext(container))
        manager.performInitialLoadIfNeeded(reason: "unitTest.localFallbackBlobs")
        await manager.initialLoadTask?.value
        manager.continueInLocalFallbackMode(reason: "unitTest")

        manager.updateProjectThumbnail(projectID, thumbnail: Data([0xAA]))
        manager.updateProjectFinishedImage(projectID, finishedImage: Data([0xBB]))

        let verificationContext = ModelContext(container)
        var descriptor = FetchDescriptor<SDProjectRecord>(predicate: #Predicate { $0.id == projectID })
        descriptor.fetchLimit = 1
        let stored = try XCTUnwrap(verificationContext.fetch(descriptor).first)
        XCTAssertEqual(stored.thumbnail, originalThumbnail)
        XCTAssertNil(stored.finishedImage)
    }

    /// 读取迟迟不返回时，超时看门狗必须放出出口按钮，而不是让 UI 永远转圈。
    ///
    /// 这是异步化引入的新失败模式：旧同步实现卡死至少还会被系统看门狗杀掉进程；异步版本
    /// 里 `await` 不返回就等于一个软死锁 —— ContentView 的「重试 / 以本地模式继续 /
    /// 关闭 iCloud 同步」三个按钮只在 `initialLoadErrorMessage != nil` 时才渲染，
    /// 不给超时兜底的话用户连退出的按钮都看不到。
    func test_initial_load_timeout_surfaces_escape_hatch() async throws {
        let container = try makeFileBackedContainer()
        try seedLargeStore(
            in: container,
            brandCount: 10,
            stocksPerBrand: 200,
            projectCount: 200,
            blob: makeNoisyPNG(width: 900, height: 520)
        )

        let m = InventoryManager(modelContext: ModelContext(container))
        // 把超时压到远小于这个库的真实读取耗时（实测约 250ms），稳定触发超时分支。
        m.initialLoadTimeout = 0.02
        m.performInitialLoadIfNeeded(reason: "unitTest.timeout")

        // 等到出口按钮的渲染条件成立（`initialLoadErrorMessage != nil`）。
        let deadline = Date().addingTimeInterval(5)
        while m.initialLoadErrorMessage == nil && Date() < deadline {
            try await Task.sleep(nanoseconds: 5_000_000)
        }

        XCTAssertNotNil(
            m.initialLoadErrorMessage,
            "读取超时后必须给出错误信息——否则 ContentView 三个出口按钮一个都不会渲染，用户永远转圈"
        )
        XCTAssertFalse(m.isInitialLoadInProgress, "超时后不应仍标记为加载中")

        // 超时后用户点「重试」必须能真正重新发起（不被在途标志挡住）。
        // 注意顺序：看门狗在 `retryInitialLoad` 内部就按当时的 `initialLoadTimeout` 布防，
        // 所以必须先把超时调回正常值，否则这一轮会再次被 20ms 判负。
        m.initialLoadTimeout = 20
        m.retryInitialLoad(reason: "unitTest.retryAfterTimeout")
        XCTAssertNotNil(m.initialLoadTask, "超时后重试应能真正发起新一轮读取")
        await m.initialLoadTask?.value
        XCTAssertTrue(m.hasCompletedInitialLoad, "重试应当成功收敛")
        XCTAssertEqual(m.brands.count, 10)
        XCTAssertEqual(m.brandStocks.count, 10 * 200)
    }

    /// 重试会作废在途读取并真正重新发起一轮，而不是被 `isLoadingPersistentStore` 静默挡掉。
    func test_retry_during_flight_starts_a_new_load_instead_of_no_op() async throws {
        let container = try makeFileBackedContainer()
        try seedLargeStore(
            in: container,
            brandCount: 3,
            stocksPerBrand: 120,
            projectCount: 12,
            blob: makeNoisyPNG(width: 600, height: 360)
        )

        let m = InventoryManager(modelContext: ModelContext(container))
        m.performInitialLoadIfNeeded(reason: "unitTest.retryRace")
        let firstTask = m.initialLoadTask
        XCTAssertNotNil(firstTask)

        m.retryInitialLoad(reason: "unitTest.retry")
        let secondTask = m.initialLoadTask
        XCTAssertNotNil(secondTask, "重试应真正发起新一轮读取，而不是被在途标志挡掉变成空操作")

        await firstTask?.value
        await secondTask?.value

        // 新一轮读取正常收敛，数据完整。
        XCTAssertTrue(m.hasCompletedInitialLoad)
        XCTAssertEqual(m.brands.count, 3)
        XCTAssertEqual(m.brandStocks.count, 3 * 120)
        XCTAssertEqual(m.projects.count, 12)
    }
}
