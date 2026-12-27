//
//  WebPatternBackupTests.swift
//  BeadInventoryTests
//
//  网站图纸的备份：写归档 → 校验 → 恢复，整条走一遍。两头错了用户都看不见：
//  - 图纸混进了备份：备份一转发，图纸就跟着出去；
//  - 恢复时把「备份里没有」当成「用户清掉了」：手机上正在拼的图纸和进度全没了。
//

import XCTest
import SwiftData
@testable import BeadInventory

@MainActor
final class WebPatternBackupTests: XCTestCase {

    private var directory: URL!
    /// `ModelContext` 不持有容器，没人留着的话库会被提前释放
    private var containers: [ModelContainer] = []
    private weak var previousHistoryOwner: InventoryManager?

    /// 恢复备份会改 App 自己的设置和恢复日志，而测试就跑在模拟器里那份 App 上。
    /// 跑完原样放回去，不然平时用的进货记录就被清掉了。
    private static let touchedKeys = ["purchaseRecords", "currentBrandId", "hasExistingData"]
    private var savedDefaults: [String: Any] = [:]
    private var savedJournal: Data?
    private let journalURL = URL.applicationSupportDirectory.appending(path: "BackupState/restore_journal.json")

    override func setUp() async throws {
        try await super.setUp()
        savedDefaults = UserDefaults.standard.dictionaryWithValues(forKeys: Self.touchedKeys).filter { !($0.value is NSNull) }
        savedJournal = try? Data(contentsOf: journalURL)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("web-backup-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // 不换的话会往模拟器真实库里写历史，理由同 `PartsSheetUsageSyncTests`
        let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        HistoryManager.shared.setModelContext(ModelContext(try ModelContainer(for: SDHistoryRecord.self, configurations: config)))
        await HistoryManager.shared.loadTask?.value
        previousHistoryOwner = HistoryManager.shared.inventoryManager
    }

    override func tearDown() async throws {
        HistoryManager.shared.inventoryManager = previousHistoryOwner
        await HistoryManager.shared.loadTask?.value
        containers = []
        for key in Self.touchedKeys { UserDefaults.standard.set(savedDefaults[key], forKey: key) }
        if let savedJournal { try savedJournal.write(to: journalURL) } else { try? FileManager.default.removeItem(at: journalURL) }
        try? FileManager.default.removeItem(at: directory)
        try await super.tearDown()
    }

    private func makeManager(_ name: String) async throws -> InventoryManager {
        let schema = Schema(versionedSchema: CurrentSchema.self)
        let config = ModelConfiguration(schema: schema, url: directory.appendingPathComponent("\(name).store"),
                                        cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: config)
        containers.append(container)
        // 模拟器上用过这个 App 的话，读出一个全空的库会被当成「数据暂时读不到」而拒绝加载，先放一条垫着
        let seed = ModelContext(container)
        seed.insert(SDBrand(from: Brand(name: "占位", sortOrder: 0)))
        try seed.save()
        let manager = InventoryManager(modelContext: container.mainContext)
        manager.performInitialLoadIfNeeded(reason: "test")
        await manager.initialLoadTask?.value
        XCTAssertTrue(manager.hasCompletedInitialLoad, manager.initialLoadErrorMessage ?? "")
        return manager
    }

    private func addProject(_ name: String, ownerQQ: String?, to manager: InventoryManager) throws -> UUID {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).pngData { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        }
        let project = ProjectRecord(name: name, beadUsage: [BeadUsage(colorCode: "F8", quantity: 3)],
                                    isPlanned: true, thumbnail: image, colorSystem: .mard)
        manager.addPlannedProject(project)
        let cells: [[PartCellFill]] = [[.code("F8"), .code("F8"), .code("F8")]]
        var sheet = BeadPartsSheet(roi: .zero, workingImageSize: .zero, colorSystem: .mard,
                                   parts: [BeadPart(rowBand: 0, bounds: .zero, rows: 1, cols: 3, cells: cells)])
        sheet.ownerQQ = ownerQQ
        XCTAssertTrue(manager.updateProjectPartsSheet(project.id, sheet: sheet))
        return project.id
    }

    func testBackupKeepsOnlyUsageOfWebPatternsAndRestoreDoesNotWipeThem() async throws {
        let manager = try await makeManager("source")
        let web = try addProject("网站图纸", ownerQQ: "123456789", to: manager)
        let own = try addProject("自己扫的", ownerQQ: nil, to: manager)

        let url = try await BackupArchiveWriter.write(
            snapshot: .init(projects: manager.projects, brands: [], brandStocks: [], customColors: [],
                            purchaseRecords: [], currentBrandId: nil, appVersion: "test"),
            imageLoader: try XCTUnwrap(manager.imageLoader), to: directory, archiveName: "test"
        )
        let report = try BackupArchiveReader.validate(archiveAt: url)
        let archived = try XCTUnwrap(report.manifest.projects.first { $0.id == web })
        XCTAssertNil(archived.partsSheet)
        XCTAssertNil(archived.thumbnail)
        XCTAssertNil(archived.displayThumbnail)
        XCTAssertEqual(archived.beadUsage.map(\.quantity), [3])
        XCTAssertNotNil(report.manifest.projects.first { $0.id == own }?.partsSheet, "自己扫的图纸照常备份")

        // 原来那台设备上恢复：图纸还在，水印也还在
        try BackupArchiveReader.apply(report, to: manager)
        XCTAssertEqual(manager.fetchProjectPartsSheet(for: web)?.ownerQQ, "123456789")
        XCTAssertNotNil(manager.fetchProjectThumbnailData(for: web))

        // 新设备上恢复：只有豆子用量
        let other = try await makeManager("other")
        try BackupArchiveReader.apply(report, to: other)
        XCTAssertNil(other.fetchProjectPartsSheet(for: web))
        XCTAssertNil(other.fetchProjectThumbnailData(for: web))
        XCTAssertEqual(other.projects.first { $0.id == web }?.beadUsage.map(\.quantity), [3])
        XCTAssertNotNil(other.fetchProjectPartsSheet(for: own))

        // 新设备再备份一次，拿回原来那台恢复：图纸不能被清掉
        let second = try await BackupArchiveWriter.write(
            snapshot: .init(projects: other.projects, brands: [], brandStocks: [], customColors: [],
                            purchaseRecords: [], currentBrandId: nil, appVersion: "test"),
            imageLoader: try XCTUnwrap(other.imageLoader), to: directory, archiveName: "second"
        )
        try BackupArchiveReader.apply(try BackupArchiveReader.validate(archiveAt: second), to: manager)
        XCTAssertEqual(manager.fetchProjectPartsSheet(for: web)?.ownerQQ, "123456789")
        XCTAssertNotNil(manager.fetchProjectThumbnailData(for: web))
    }
}
