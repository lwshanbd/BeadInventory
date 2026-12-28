//
//  ProjectImageCompactionScannerTests.swift
//  BeadInventoryTests
//
//  后台瘦身挑哪些项目：缺小图的要挑上，压过还是太大的不能反复挑。
//

import XCTest
import SwiftData
import SQLite3
import UIKit
@testable import BeadInventory

final class ProjectImageCompactionScannerTests: XCTestCase {
    private var storeDir: URL!

    override func setUpWithError() throws {
        storeDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("compaction-scan-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: storeDir, withIntermediateDirectories: true)
        ThumbnailMigrationCoordinator.resetStubbornIDsForTesting()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: storeDir)
        ThumbnailMigrationCoordinator.resetStubbornIDsForTesting()
    }

    /// 不可压缩的随机字节 —— 保证每行真的占那么多磁盘（用纯色图会被 PNG 压掉，测不出东西）。
    private func makeFatBlob(bytes: Int) -> Data {
        var d = Data(count: bytes)
        d.withUnsafeMutableBytes { arc4random_buf($0.baseAddress, $0.count) }
        return d
    }

    private func makeStore(
        fatCount: Int,
        fatBytes: Int,
        thinCount: Int
    ) throws -> (container: ModelContainer, storeURL: URL, fatIDs: Set<UUID>) {
        let storeURL = storeDir.appendingPathComponent("scan.store")
        let config = ModelConfiguration(url: storeURL, cloudKitDatabase: .none)
        let container = try ModelContainer(
            for: SDBrand.self, SDBrandStock.self, SDProjectRecord.self,
            SDBeadUsage.self, SDCustomColor.self, SDHistoryRecord.self, SDColorScheme.self,
            configurations: config
        )
        let ctx = ModelContext(container)
        var fatIDs = Set<UUID>()
        for i in 0..<fatCount {
            let r = SDProjectRecord(
                name: "胖行\(i)",
                thumbnail: makeFatBlob(bytes: fatBytes),
                // 已经有小图 —— 保证它被选中的唯一理由是「字节数超阈值」，
                // 否则这个测试会被「缺 displayThumbnail」那条分支蒙混过关。
                displayThumbnail: Data([0xFF, 0xD8, 0xFF])
            )
            ctx.insert(r)
            fatIDs.insert(r.id)
        }
        for i in 0..<thinCount {
            ctx.insert(SDProjectRecord(
                name: "瘦行\(i)",
                thumbnail: makeFatBlob(bytes: 50_000),
                displayThumbnail: Data([0xFF, 0xD8, 0xFF])
            ))
        }
        try ctx.save()
        return (container, storeURL, fatIDs)
    }

    // MARK: - 选行条件

    func test_scan_picks_rows_missing_display_thumbnail() throws {
        let storeURL = storeDir.appendingPathComponent("scan.store")
        let config = ModelConfiguration(url: storeURL, cloudKitDatabase: .none)
        let container = try ModelContainer(
            for: SDBrand.self, SDBrandStock.self, SDProjectRecord.self,
            SDBeadUsage.self, SDCustomColor.self, SDHistoryRecord.self, SDColorScheme.self,
            configurations: config
        )
        let ctx = ModelContext(container)
        // 小图缺失但字节数很小 —— 只能靠第二条命中条件选中
        let needsBackfill = SDProjectRecord(
            name: "老数据", thumbnail: Data(repeating: 7, count: 40_000), displayThumbnail: nil
        )
        ctx.insert(needsBackfill)
        ctx.insert(SDProjectRecord(
            name: "干净", thumbnail: Data(repeating: 7, count: 40_000),
            displayThumbnail: Data([0xFF, 0xD8, 0xFF])
        ))
        try ctx.save()

        let result = ProjectImageCompactionScanner.scanCandidates(
            storeURL: storeURL,
            thresholdBytes: ProjectImageEncoder.compactionThresholdBytes,
            limit: 100,
            excluding: []
        )
        guard case .success(let ids) = result else { return XCTFail("扫描失败：\(result)") }
        XCTAssertEqual(ids.map(\.id), [needsBackfill.id])
    }

    func test_scan_honours_exclusions_and_limit() throws {
        let (container, storeURL, fatIDs) = try makeStore(
            fatCount: 5, fatBytes: 3 * 1024 * 1024, thinCount: 0
        )
        _ = container

        let excluded = Set(fatIDs.prefix(2))
        let result = ProjectImageCompactionScanner.scanCandidates(
            storeURL: storeURL,
            thresholdBytes: ProjectImageEncoder.compactionThresholdBytes,
            limit: 100,
            excluding: excluded
        )
        guard case .success(let ids) = result else { return XCTFail("扫描失败：\(result)") }
        XCTAssertEqual(Set(ids.map(\.id)), fatIDs.subtracting(excluded),
                       "排除集合必须生效 —— 否则 stubborn 行每轮都被重新选中，死循环重写")

        // limit 生效，且**排除项不占 limit 名额**（实现里多取 excluding.count 行再过滤）
        let limited = ProjectImageCompactionScanner.scanCandidates(
            storeURL: storeURL,
            thresholdBytes: ProjectImageEncoder.compactionThresholdBytes,
            limit: 2,
            excluding: excluded
        )
        guard case .success(let limitedIDs) = limited else { return XCTFail("扫描失败：\(limited)") }
        XCTAssertEqual(limitedIDs.count, 2)
        XCTAssertTrue(Set(limitedIDs.map(\.id)).isDisjoint(with: excluded))
    }
}
