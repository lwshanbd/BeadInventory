//
//  BackupArchive.swift
//  BeadInventory
//
//  备份归档格式(v1)与**流式写出器**。
//
//  ## 它取代的是什么
//
//  旧的每周自动备份把整库编成一个巨型 JSON,图片走 base64 塞在里面:
//
//      每张图的 base64 **同时驻留**,再由 JSONSerialization 物化一份完整副本,
//      峰值随项目数线性增长;3244 项目的真机上主线程就此停摆并被看门狗杀掉
//
//  两个独立的病灶:
//    1. **base64 的 +33% 是白付的** —— 图片本来就是二进制,没有任何理由编成文本;
//    2. **全部同时驻留** —— 字典持有每一张图的 base64 直到序列化结束,峰值随项目数线性增长,
//       不存在单张上界。
//
//  本格式两条都消掉:图片以**原始二进制**逐个落成独立文件,写完即释放。
//
//  **峰值内存受"单个项目的 blob 总量"约束,与项目总数无关。**
//  注意不是"单张最大图" —— 写出时 `blobs(for:)` 会一次取回同一项目的全部 blob
//  (逐记录一致所必需),恢复时也是先读全部再写;恢复侧的理论上界是
//  blob 种类数 × `maxBlobBytes`(写出侧没有这个上界 —— blob 直接来自 store)。
//  真正被消掉的是"随项目总数线性增长"这个 F1 形状,而不是"恒为一张图"。
//  早期注释写成"峰值 = 单张最大图"是不准确的,已更正。
//
//  ## 格式
//
//      <name>.beadbackup/
//        manifest.json          —— formatVersion + 全部 metadata + 每个 blob 的 file/bytes/sha256
//        blobs/<uuid>.thumbnail
//        blobs/<uuid>.finished
//        blobs/<uuid>.display
//        blobs/<uuid>.grid
//        blobs/<uuid>.parts
//
//  `patternGrid` 也进了归档 —— 旧 JSON 格式一直漏着它,恢复后用户的网格标定会丢。
//
//  ## 原子提交
//
//  先写 `<name>.beadbackup.partial/`,全部条目与 manifest 落盘后再 `rename` 成最终名字。
//  **`.partial` 永远不出现在备份列表里,也不可被恢复** —— 中断留下的半成品不能被当成
//  可用备份,否则用户会拿一份残缺数据去覆盖好数据。
//
//  ## 一致性模型:逐记录一致(产品已裁决)
//
//  **保证的**:每个项目的全部 blob 由**一次 fetch**取回(`ProjectImageLoader.blobs(for:)`),
//  所以单条记录内部的图片来自同一事务视图,不会出现"新缩略图 + 旧成品图"这种自相矛盾。
//
//  **不保证的**:整库不是同一时刻的快照。metadata 在主线程一次性取,各项目的图片随后
//  逐条取,所以项目之间、以及同一项目的 metadata 与图片之间,可能跨越用户的修改。
//  这是备份工具的常规取舍,已明确接受,并写进 manifest 的 `consistencyModel` 备查。
//
//  初版实现其实**连逐记录一致都没做到** —— 一个项目的几张图分几次取,来自几个不同时刻,
//  却仍在 manifest 里声称 `per-record`。复审指出后改成单次 fetch 补齐。
//  记在这里是因为:声称的语义和实现的语义脱节,比语义本身弱要危险得多。
//
//  要做到全库同一时刻需要单一持久化事务视图,复杂度高一个量级,防的却是低频且后果轻微
//  的情况 —— 不做。
//
//  ## 读失败绝不等于"没有图"
//
//  `blobs(for:)` 读取失败会 **throw,整次备份终止**。这一条不是防御性编程,是必需的:
//  恢复端按"完整快照"语义处理缺失字段(有则写、无则**显式清空**),所以一旦把读失败
//  记成"这条没图",恢复就会把用户的图**永久删掉** —— 一次瞬时错误被转写成"用户删了图"。

import Foundation
import CryptoKit
import os

// MARK: - 格式定义

/// 单个二进制条目的引用。校验和用于恢复前的完整性校验。
struct ArchivedBlobRef: Codable {
    let file: String        // 相对归档根的路径
    let bytes: Int
    let sha256: String
}

struct ArchivedProject: Codable {
    let id: UUID
    var name: String
    var date: Date
    var totalBeads: Int
    var brandId: UUID?
    var isArchived: Bool
    var parentId: UUID?
    var isPlanned: Bool
    var executedDate: Date?
    var completedDate: Date?
    var colorSystemRaw: String
    var beadUsage: [ArchivedBeadUsage]

    var thumbnail: ArchivedBlobRef?
    var finishedImage: ArchivedBlobRef?
    var displayThumbnail: ArchivedBlobRef?
    /// 拼图模式网格。旧 JSON 格式漏了它，本格式补上。
    var patternGrid: ArchivedBlobRef?
    /// 多零件图纸（`BeadPartsSheet` 的 JSON 字节）。
    ///
    /// 本格式初版没有这一节 —— 那会是与 `patternGrid` 完全同类的静默数据丢失：
    /// 用户换新手机恢复后，每个零件的框、逐格色号、拼豆板摆位全没了，只剩一张图。
    /// 旧 JSON 备份是带它的（`partsSheet` + `partsSheetProvided`），新格式不能倒退。
    var partsSheet: ArchivedBlobRef?
    /// 拼图模式里点「拼完了」的时间（`SDProjectRecord.patternFinishedAt`）。
    /// 早先的归档没有这一项，解出来是 nil；`hasPatternFinishedAt` 用来区分「没拼完」和「旧归档」。
    var patternFinishedAt: Date? = nil
    /// 这份归档写的时候已经有拼完时间这一列。旧归档没有这个键，解出来是 nil。
    var hasPatternFinishedAt: Bool? = nil
    /// 网站下载的图纸。备份里只有名字、豆子用量这些，没有图纸内容，恢复后要拼得回网站重新下载。
    /// 归档会被拿来转发，图纸跟着出去就等于二次传播。旧归档没有这个键，解出来是 nil。
    var isWebPattern: Bool? = nil
}

struct ArchivedBeadUsage: Codable {
    let colorCode: String
    let brandId: UUID?
    let quantity: Int
    let isDeducted: Bool
}

struct BackupArchiveManifest: Codable {
    /// 格式版本。恢复时必须校验 —— 未来版本不得被旧代码当成可读。
    let formatVersion: Int
    let createdAt: Date
    let appVersion: String
    /// 记录本归档的一致性语义，供将来排查"恢复出来的数据为什么不是同一时刻"。
    let consistencyModel: String

    var projects: [ArchivedProject]
    var brands: [ArchivedBrand]
    var brandStocks: [ArchivedBrandStock]
    var customColors: [ArchivedCustomColor]
    /// 进货记录。旧 JSON 格式有这一节（`data["purchaseRecords"]`），
    /// 新格式初版漏了 —— 那会是与 patternGrid 完全同类的静默数据丢失，补上。
    var purchaseRecords: [ArchivedPurchaseRecord]
    var currentBrandId: UUID?
}

struct ArchivedPurchaseRecord: Codable {
    let id: UUID
    var name: String
    var date: Date
    var brandId: UUID
    var items: [ArchivedPurchaseItem]
    var note: String?
}

struct ArchivedPurchaseItem: Codable {
    let id: UUID
    let colorCode: String
    var quantity: Int
}

struct ArchivedBrand: Codable {
    let id: UUID
    var name: String
    var sortOrder: Int
    var createdAt: Date
    var lowStockThreshold: Int
    var colorSystemRaw: String
}

struct ArchivedBrandStock: Codable {
    let id: UUID
    var brandId: UUID
    var mardCode: String
    var stock: Int
    var used: Int
    var isHidden: Bool
}

struct ArchivedCustomColor: Codable {
    let id: UUID
    var colorCode: String
    var colorName: String
    var colorHex: String
    var createdAt: Date
    var updatedAt: Date
}

// MARK: - 写出

enum BackupArchiveWriter {

    static let currentFormatVersion = 1
    static let directoryExtension = "beadbackup"
    /// 半成品的扩展名。**这是唯一的真相来源** —— `partialSuffix` 由它派生。
    /// 反过来（从 `".partial"` 用 `dropFirst()` 推扩展名）改一个字符就会静默失配。
    static let partialExtension = "partial"
    static var partialSuffix: String { ".\(partialExtension)" }

    /// 本进程内正在写的 `.partial` 路径。
    ///
    /// 存在的唯一理由是让 `sweepStalePartials` **不可能**删掉在飞的那一份。
    /// 上一版靠一句"只在启动时调用一次"的注释来保证，而调用点是个 `Task.detached(.utility)`，
    /// 与 t+5s 的自动备份无序并发 —— 注释保证不了任何事，这里改成运行时检查。
    private static let inFlightPartials = OSAllocatedUnfairLock<Set<URL>>(initialState: [])

    private static func claimPartial(_ url: URL) {
        inFlightPartials.withLock { $0.insert(url.standardizedFileURL) }
    }

    private static func releasePartial(_ url: URL) {
        inFlightPartials.withLock { _ = $0.remove(url.standardizedFileURL) }
    }

    private static func isPartialInFlight(_ url: URL) -> Bool {
        inFlightPartials.withLock { $0.contains(url.standardizedFileURL) }
    }

    enum WriteError: Error {
        case cancelled
        case ioFailed(String)
    }

    /// 主线程侧的 blob-free 快照。
    ///
    /// **刻意不含任何图片字节** —— 它就是"逐记录一致"里那份 metadata 基准。
    /// `InventoryManager.projects` 缓存本来就不带 blob（v2.0.x 起为避免 jetsam），
    /// 所以这一步是纯拷贝，不触发任何取图。
    struct MetadataSnapshot {
        let projects: [ProjectRecord]
        let brands: [Brand]
        let brandStocks: [BrandStock]
        let customColors: [CustomColor]
        let purchaseRecords: [PurchaseRecord]
        let currentBrandId: UUID?
        let appVersion: String
    }

    /// 流式写出归档。
    ///
    /// - 图片经 `ProjectImageLoader.blobs(for:)` **逐项目**取出（单次 fetch，同一事务视图），
    ///   写完即释放；任何时刻内存里最多**一个项目的全部 blob**，与项目总数无关。
    /// - 每写完一条检查一次取消。
    /// - 全部写完才 `rename` 成最终名字；中途失败留下的 `.partial` 不会被列出或恢复。
    ///
    /// - Returns: 最终归档目录 URL。
    static func write(
        snapshot: MetadataSnapshot,
        imageLoader: ProjectImageLoader,
        to destinationDirectory: URL,
        archiveName: String,
        onPhase: (String) -> Void = { _ in }
    ) async throws -> URL {
        let fm = FileManager.default
        let finalURL = destinationDirectory.appendingPathComponent("\(archiveName).\(directoryExtension)")
        let partialURL = destinationDirectory.appendingPathComponent("\(archiveName).\(directoryExtension)\(partialSuffix)")

        // **认领必须发生在任何可能创建 partialURL 的操作之前**，包括下面的
        // createDirectory —— 它可以先建出 `<name>.beadbackup.partial/` 再在 `blobs/` 上失败。
        // 上一版把 defer 装在 createDirectory 之后，那条路径的泄漏仍然逃掉了。
        claimPartial(partialURL)
        var committed = false
        defer {
            releasePartial(partialURL)
            if !committed {
                do {
                    try fm.removeItem(at: partialURL)
                    AppLogger.shared.info("BackupArchive", "partial_reclaimed", metadata: [
                        "name": partialURL.lastPathComponent
                    ])
                } catch let error as NSError
                    where error.domain == NSCocoaErrorDomain && error.code == NSFileNoSuchFileError {
                    // 还没建出来就失败了，正常。
                } catch {
                    // 回收失败要留痕：这是"App 显示 3.4 GB、文件夹实占 12 GB"的唯一线索。
                    AppLogger.shared.warning("BackupArchive", "partial_reclaim_failed", metadata: [
                        "name": partialURL.lastPathComponent, "error": "\(error)"
                    ])
                }
            }
        }

        // 残留的同名 .partial（上次中断）直接清掉 —— 它按定义不可用。
        if fm.fileExists(atPath: partialURL.path) {
            try? fm.removeItem(at: partialURL)
        }
        let blobsURL = partialURL.appendingPathComponent("blobs", isDirectory: true)
        do {
            try fm.createDirectory(at: blobsURL, withIntermediateDirectories: true)
        } catch {
            throw WriteError.ioFailed("创建归档目录失败: \(error)")
        }

        onPhase("writing_blobs")

        var archivedProjects: [ArchivedProject] = []
        archivedProjects.reserveCapacity(snapshot.projects.count)

        for project in snapshot.projects {
            if Task.isCancelled { throw WriteError.cancelled }

            var archived = ArchivedProject(
                id: project.id,
                name: project.name,
                date: project.date,
                totalBeads: project.totalBeads,
                brandId: project.brandId,
                isArchived: project.isArchived,
                parentId: project.parentId,
                isPlanned: project.isPlanned,
                executedDate: project.executedDate,
                completedDate: project.completedDate,
                colorSystemRaw: project.colorSystem.rawValue,
                beadUsage: project.beadUsage.map {
                    ArchivedBeadUsage(colorCode: $0.colorCode, brandId: $0.brandId,
                                      quantity: $0.quantity, isDeducted: $0.isDeducted)
                }
            )

            // **单次 fetch 取回该项目的全部 blob** —— 同一事务视图，
            // 这才让「逐记录一致」名副其实。分几次取的话，同一个项目的几张图会来自几个
            // 不同时刻，归档里可能出现"新缩略图 + 旧成品图"这种自身矛盾的记录。
            //
            // **读失败会 throw，整次备份就此终止**（不再往下写）。绝不能把读失败当成
            // "这条没图" —— 恢复端按完整快照语义会显式清空，那等于把一次瞬时读取错误
            // 转写成"用户删了图"，造成永久数据丢失。
            let blobs = try await imageLoader.blobs(for: project.id)

            // 网站图纸：封面、列表小图、网格、零件都是图纸内容，一样都不写。成品照是用户自己拍的，照留。
            let isWebPattern = BeadPartsSheet.ownerQQ(in: blobs.partsSheetData) != nil
            if isWebPattern { archived.isWebPattern = true }

            if !isWebPattern, let data = blobs.thumbnail {
                archived.thumbnail = try writeBlob(data, name: "\(project.id.uuidString).thumbnail",
                                                   in: blobsURL, root: partialURL)
            }
            if let data = blobs.finishedImage {
                archived.finishedImage = try writeBlob(data, name: "\(project.id.uuidString).finished",
                                                       in: blobsURL, root: partialURL)
            }
            if !isWebPattern, let data = blobs.displayThumbnail {
                archived.displayThumbnail = try writeBlob(data, name: "\(project.id.uuidString).display",
                                                          in: blobsURL, root: partialURL)
            }
            // patternGrid：旧 JSON 格式一直漏着，恢复后用户的网格标定会丢。
            // 这里直接搬原始 JSON 字节，不做解码再编码 —— 原来用 `try?` 编码，
            // 编码失败会静默丢掉网格，同样是"失败被转写成没有"。
            if !isWebPattern, let gridData = blobs.patternGridData {
                archived.patternGrid = try writeBlob(gridData, name: "\(project.id.uuidString).grid",
                                                     in: blobsURL, root: partialURL)
            }
            // partsSheet：同样搬原始字节，不解码再编码 —— 快照可能是别的设备用更新的版本
            // 写的，解码会把本版本不认识的字段悄悄抹掉，解码失败还会整份丢弃。
            if !isWebPattern, let partsData = blobs.partsSheetData {
                archived.partsSheet = try writeBlob(partsData, name: "\(project.id.uuidString).parts",
                                                    in: blobsURL, root: partialURL)
            }
            archived.patternFinishedAt = blobs.patternFinishedAt
            archived.hasPatternFinishedAt = true

            archivedProjects.append(archived)
        }

        onPhase("writing_manifest")
        if Task.isCancelled { throw WriteError.cancelled }

        let manifest = BackupArchiveManifest(
            formatVersion: currentFormatVersion,
            createdAt: Date(),
            appVersion: snapshot.appVersion,
            consistencyModel: "per-record",
            projects: archivedProjects,
            brands: snapshot.brands.map {
                ArchivedBrand(id: $0.id, name: $0.name, sortOrder: $0.sortOrder,
                              createdAt: $0.createdAt, lowStockThreshold: $0.lowStockThreshold,
                              colorSystemRaw: $0.colorSystem.rawValue)
            },
            brandStocks: snapshot.brandStocks.map {
                ArchivedBrandStock(id: $0.id, brandId: $0.brandId, mardCode: $0.mardCode,
                                   stock: $0.stock, used: $0.used, isHidden: $0.isHidden)
            },
            customColors: snapshot.customColors.map {
                ArchivedCustomColor(id: $0.id, colorCode: $0.colorCode, colorName: $0.colorName,
                                    colorHex: $0.colorHex, createdAt: $0.createdAt, updatedAt: $0.updatedAt)
            },
            purchaseRecords: snapshot.purchaseRecords.map { record in
                ArchivedPurchaseRecord(
                    id: record.id, name: record.name, date: record.date, brandId: record.brandId,
                    items: record.items.map {
                        ArchivedPurchaseItem(id: $0.id, colorCode: $0.colorCode, quantity: $0.quantity)
                    },
                    note: record.note
                )
            },
            currentBrandId: snapshot.currentBrandId
        )

        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(manifest)
            try data.write(to: partialURL.appendingPathComponent("manifest.json"), options: .atomic)
        } catch {
            throw WriteError.ioFailed("写 manifest 失败: \(error)")
        }

        onPhase("committing")

        // 原子提交：目录 rename 在同卷上是原子的。到这一步之前，外界看到的一直是
        // `.partial`（不可列出、不可恢复）。
        //
        // **绝不为了提交先删掉同名旧归档。** 原来这里是 removeItem + moveItem ——
        // 一旦 move 失败（磁盘满、权限、卷变化），旧备份已经没了、新备份也没到位，
        // 两头空。而备份的全部意义就是"出事时还有一份"，为了写新的先毁掉旧的
        // 是把它最该起作用的场景拆掉。
        //
        // 改为：撞名就换一个唯一名字。多留一份备份的代价，远小于丢一份的代价；
        // 多出来的旧备份由既有的保留策略（maxBackupCount）自然轮转。
        var committedURL = finalURL
        if fm.fileExists(atPath: committedURL.path) {
            var suffix = 2
            repeat {
                committedURL = destinationDirectory
                    .appendingPathComponent("\(archiveName)-\(suffix).\(directoryExtension)")
                suffix += 1
            } while fm.fileExists(atPath: committedURL.path) && suffix < 100
        }
        do {
            try fm.moveItem(at: partialURL, to: committedURL)
        } catch {
            throw WriteError.ioFailed("提交归档失败: \(error)")
        }
        // rename 成功 = partial 这个路径已经不存在了，defer 不该再去删（那会删掉刚提交的归档吗？
        // 不会 —— 路径不同 —— 但会留下一条误导性的 reclaim_failed 日志）。
        committed = true
        return committedURL
    }

    /// 清扫遗留的 `.beadbackup.partial`。
    ///
    /// `write()` 的 defer 覆盖的是"进程还活着"的失败；进程被 SIGKILL（jetsam / 看门狗）时
    /// defer 不会执行，那种 partial 只能靠这里回收。两条路径缺一不可。
    ///
    /// ## 为什么它可以在任何时候被调用
    ///
    /// 上一版的说明是"不能在备份进行中调用（现约束为启动时一次）"，而实际调用点是个
    /// `Task.detached(.utility)`，与 t+5s 的自动备份、以及用户随时可点的手动备份**无序并发**。
    /// 那句约束保证不了任何事：清扫恰好跑在写出器建目录之后，就会把正在写的归档删掉，
    /// 写出器随即 ENOENT 失败，本周备份丢失 —— 而且非确定性，表现为"某些设备上备份莫名停了"。
    ///
    /// 现在改成两道运行时检查，**不依赖调用时机**：
    ///   1. `isPartialInFlight` —— 本进程正在写的那一份绝不动；
    ///   2. `staleThreshold` —— 最近修改过的一概跳过，兜住"上一版进程刚被杀、清扫紧接着跑"
    ///      这类边界，也兜住未来可能出现的其它写入者。
    ///
    /// 匹配的是完整后缀 `.beadbackup.partial`，不是任意 `.partial` —— 后者会让这个函数
    /// 在被指向别的目录时误删（例如导入暂存区）。
    @discardableResult
    static func sweepStalePartials(in directory: URL, staleThreshold: TimeInterval = 300) -> Int {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil
        ) else { return 0 }

        let fullSuffix = ".\(directoryExtension).\(partialExtension)"
        var reclaimed = 0
        for url in entries where url.lastPathComponent.hasSuffix(fullSuffix) {
            if isPartialInFlight(url) {
                AppLogger.shared.info("BackupArchive", "partial_sweep_skipped_in_flight", metadata: [
                    "name": url.lastPathComponent
                ])
                continue
            }
            // 用 attributesOfItem 而非 resourceValues —— 后者按 URL 实例缓存
            //（只匹配后缀不看类型的话，一个名字对得上的普通文件会被当成半成品目录处理）。
            if let attrs = try? fm.attributesOfItem(atPath: url.path),
               let modified = attrs[.modificationDate] as? Date,
               Date().timeIntervalSince(modified) < staleThreshold {
                AppLogger.shared.info("BackupArchive", "partial_sweep_skipped_recent", metadata: [
                    "name": url.lastPathComponent
                ])
                continue
            }
            do {
                try fm.removeItem(at: url)
                reclaimed += 1
                AppLogger.shared.info("BackupArchive", "stale_partial_swept", metadata: [
                    "name": url.lastPathComponent
                ])
            } catch {
                AppLogger.shared.warning("BackupArchive", "stale_partial_sweep_failed", metadata: [
                    "name": url.lastPathComponent, "error": "\(error)"
                ])
            }
        }
        return reclaimed
    }

    /// 列出目录里的可用归档。
    ///
    /// **`.partial` 一律不列出** —— 它按定义是中断留下的半成品,把它当成可恢复备份
    /// 会让用户拿残缺数据覆盖好数据。
    static func listArchives(in directory: URL) -> [URL] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return []
        }
        return entries.filter { $0.pathExtension == directoryExtension }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    /// 写一个二进制条目并返回其引用(含 sha256)。
    ///
    /// 本函数自身不额外持有 `data`；整体峰值见文件头（调用方在写出期间持有该项目的全部 blob）。
    private static func writeBlob(
        _ data: Data, name: String, in blobsURL: URL, root: URL
    ) throws -> ArchivedBlobRef {
        let fileURL = blobsURL.appendingPathComponent(name)
        do {
            try data.write(to: fileURL, options: .atomic)
        } catch {
            throw WriteError.ioFailed("写 blob 失败 \(name): \(error)")
        }
        let digest = SHA256.hash(data: data)
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return ArchivedBlobRef(file: "blobs/\(name)", bytes: data.count, sha256: hex)
    }
}

// MARK: - 读取与校验

/// 归档读取器。
///
/// ## 为什么校验必须**全部先做完**再动数据
///
/// 现有的 JSON 恢复是**分段落盘**的:先把内存数组整体赋给 manager、`saveData()` 写
/// metadata,**再**由 `restoreProjectBlobsFromBackup` 单独写图。中间任何一步失败,
/// 用户就留在一个"metadata 是新的、图还是旧的"的半恢复状态 —— 而恢复往往正是
/// 用户数据已经出问题时才做的操作,再给他一个半损坏状态是最坏的结果。
///
/// 所以本读取器的契约是:**`validate()` 通过之前,一个字节都不写入 store。**
///
/// ## 威胁模型
///
/// 归档将来可由用户从「文件」App 导入 —— 也就是说 **manifest 的内容是不可信输入**。
/// 具体防的:
///
///   - **路径穿越**:manifest 里的 `file` 字段是相对路径,恶意归档可以写
///     `../../../../private/etc/passwd` 或绝对路径,让我们把任意文件当图片读进库。
///     防法是三层:拒绝绝对路径、拒绝任何 `..` 段、**规范化并解析符号链接后再验证
///     仍在归档根内**(只做前两层挡不住归档里放一个指向外部的 symlink)。
///   - **超大条目**:单个 blob 文件被做成几 GB,`Data(contentsOf:)` 直接 OOM。
///     所以读之前先看**文件系统报告的大小**,超限直接拒。
///   - **谎报大小 / 内容被篡改**:逐条校验实际字节数与 sha256。
///   - **未来格式**:`formatVersion` 高于本版一律拒绝,不做"尽力而为"解析。
enum BackupArchiveReader {

    /// 单个 blob 的大小上限。
    ///
    /// 正常图片经 `ProjectImageEncoder` 落在 1-2 MB;历史遗留的无损 PNG 最大见过 13 MB。
    /// 64 MB 给足余量,同时把"一个条目就能撑爆内存"挡在门外。
    static let maxBlobBytes = 64 * 1024 * 1024

    /// manifest.json 的大小上限。
    ///
    /// 原来直接 `Data(contentsOf:)` 整个读进来 —— 一个几 GB 的 manifest 就能在校验开始
    /// 之前把进程干掉。**先看文件大小再决定读不读**,与单条 blob 同理。
    /// 32 MB 对一个只含 metadata 的 JSON 是极宽的余量(几千个项目也只有 MB 量级)。
    static let maxManifestBytes: Int64 = 32 * 1024 * 1024

    /// 本版本**能读**的最低格式版本。
    ///
    /// **升 `currentFormatVersion` 时不要跟着动它。** 两者曾经是同一个常量，
    /// 那意味着把版本号提到 2 的那一次发版，用户盘上每一份 v1 归档会立刻全部变成
    /// "格式版本高于当前版本，无法读取"（文案还是反的）—— 一次发版就毁掉全部历史备份，
    /// 而备份的全部意义就是历史那份还在。
    static let minimumReadableFormatVersion = 1

    /// 条目数与总量上限。防的是"每条都不超限、但条数无限"这种绕过方式。
    static let maxProjects = 100_000
    static let maxBlobCount = 500_000          // 每项目最多 5 个
    static let maxTotalBlobBytes: Int64 = 64 * 1024 * 1024 * 1024   // 64 GB

    struct ValidationReport {
        let manifest: BackupArchiveManifest
        let root: URL
        let totalBlobBytes: Int64
        let blobCount: Int

        /// **刻意收成 `fileprivate`。**
        ///
        /// 这个类型存在的唯一理由是当"已校验"的凭证：`apply` 只收 `ValidationReport`
        /// 而不是 URL，传不进来一份没验过的归档。而全 `let` 属性 struct 的合成
        /// memberwise init 是 internal —— 单模块里谁都能凭空造一个喂进去，
        /// 凭证就退化成了参数包，那条不变量重新变成靠纪律维持。
        /// 唯一的构造点是 `validate(archiveAt:)`，与它同文件。
        fileprivate init(manifest: BackupArchiveManifest, root: URL, totalBlobBytes: Int64, blobCount: Int) {
            self.manifest = manifest
            self.root = root
            self.totalBlobBytes = totalBlobBytes
            self.blobCount = blobCount
        }
    }

    enum ValidationError: Error, CustomStringConvertible {
        case manifestMissing
        case manifestUndecodable(String)
        case unsupportedFormatVersion(Int)
        case unsafeBlobPath(String)
        case blobMissing(String)
        case blobTooLarge(String, bytes: Int64)
        /// 拿不到文件大小 —— 不能当成 0 或 -1 放行，见 validate 里的说明。
        case blobUnreadable(String)
        case blobSizeMismatch(String, declared: Int, actual: Int)
        case checksumMismatch(String)
        case insufficientDiskSpace(needed: Int64, available: Int64)
        case manifestTooLarge(bytes: Int64)
        case tooManyEntries(kindLabel: String, count: Int)
        case totalSizeExceedsLimit(bytes: Int64)

        /// 不带 payload 的稳定标识。
        ///
        /// 两个用途:①遥测 —— 上报只发这个,不发路径/文件名等用户内容(路径里可能有项目
        /// UUID,`description` 里还可能带解码器吐出的原始片段);②测试断言按 case 比对,
        /// 不依赖会随实现变化的描述文案。
        var kind: String {
            switch self {
            case .manifestMissing: return "manifestMissing"
            case .manifestUndecodable: return "manifestUndecodable"
            case .unsupportedFormatVersion: return "unsupportedFormatVersion"
            case .unsafeBlobPath: return "unsafeBlobPath"
            case .blobMissing: return "blobMissing"
            case .blobTooLarge: return "blobTooLarge"
            case .blobUnreadable: return "blobUnreadable"
            case .blobSizeMismatch: return "blobSizeMismatch"
            case .checksumMismatch: return "checksumMismatch"
            case .insufficientDiskSpace: return "insufficientDiskSpace"
            case .manifestTooLarge: return "manifestTooLarge"
            case .tooManyEntries: return "tooManyEntries"
            case .totalSizeExceedsLimit: return "totalSizeExceedsLimit"
            }
        }

        var description: String {
            switch self {
            case .manifestMissing: return "归档缺少 manifest.json"
            case .manifestUndecodable(let e): return "manifest 无法解析: \(e)"
            case .unsupportedFormatVersion(let v): return "备份格式版本 \(v) 高于当前版本，无法读取"
            case .unsafeBlobPath(let p): return "归档包含不安全的路径: \(p)"
            case .blobMissing(let p): return "归档缺少文件: \(p)"
            case .blobTooLarge(let p, let b): return "归档条目过大: \(p) (\(b) 字节)"
            case .blobUnreadable(let p): return "无法读取归档条目的大小: \(p)"
            case .blobSizeMismatch(let p, let d, let a): return "条目大小不符: \(p) 声明 \(d) 实际 \(a)"
            case .checksumMismatch(let p): return "条目校验和不符: \(p)"
            case .insufficientDiskSpace(let n, let a): return "磁盘空间不足：需要 \(n) 字节，可用 \(a)"
            case .manifestTooLarge(let b): return "manifest 过大: \(b) 字节"
            case .tooManyEntries(let k, let c): return "\(k) 条目数超限: \(c)"
            case .totalSizeExceedsLimit(let b): return "归档总量超限: \(b) 字节"
            }
        }
    }

    /// 完整校验。**通过之前不写入任何数据。**
    static func validate(archiveAt root: URL) throws -> ValidationReport {
        let fm = FileManager.default
        let manifestURL = root.appendingPathComponent("manifest.json")
        guard fm.fileExists(atPath: manifestURL.path) else { throw ValidationError.manifestMissing }

        // 先看大小再决定读不读 —— 否则一个几 GB 的 manifest 能在校验开始前就干掉进程。
        // 同样不能 `?? -1` —— 见 blob 循环里的说明。读不到大小就等于没有上限。
        guard let manifestAttrs = try? fm.attributesOfItem(atPath: manifestURL.path),
              let manifestSize = (manifestAttrs[.size] as? NSNumber)?.int64Value, manifestSize >= 0 else {
            throw ValidationError.blobUnreadable("manifest.json")
        }
        guard manifestSize <= maxManifestBytes else {
            throw ValidationError.manifestTooLarge(bytes: manifestSize)
        }

        let manifest: BackupArchiveManifest
        do {
            let data = try Data(contentsOf: manifestURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            manifest = try decoder.decode(BackupArchiveManifest.self, from: data)
        } catch {
            throw ValidationError.manifestUndecodable("\(error)")
        }

        // **闭区间，不是 `<=`，也不是相等。**
        // 写 `<= current` 等于放行 0 和负数版本；写 `== current` 则会在
        // `currentFormatVersion` 升到 2 的那天让盘上所有 v1 归档变成不可读
        // （见 `minimumReadableFormatVersion`）。
        let readable = minimumReadableFormatVersion...BackupArchiveWriter.currentFormatVersion
        guard readable.contains(manifest.formatVersion) else {
            throw ValidationError.unsupportedFormatVersion(manifest.formatVersion)
        }

        // 条目数上限：防"每条都不超限、但条数无限"绕过单条限制。
        guard manifest.projects.count <= maxProjects else {
            throw ValidationError.tooManyEntries(kindLabel: "projects", count: manifest.projects.count)
        }

        var totalBytes: Int64 = 0
        var count = 0
        for project in manifest.projects {
            for ref in [project.thumbnail, project.finishedImage, project.displayThumbnail,
                        project.patternGrid, project.partsSheet].compactMap({ $0 }) {
                let url = try safeBlobURL(ref.file, root: root)
                guard fm.fileExists(atPath: url.path) else { throw ValidationError.blobMissing(ref.file) }

                // 先问文件系统要大小，再决定读不读 —— 顺序反过来就等于让归档决定我们分配多少内存。
                //
                // **读不到大小必须硬失败，不能用 `-1` 兜底。** 原来是 `?? -1`，
                // 而 `-1 <= maxBlobBytes` 恒成立 —— 所有体积上限一起失效。
                // 更糟的是 `ref.bytes` 来自不可信 manifest：声明 `-1` 就能让相等检查通过，
                // 随后 `totalBytes += actual` **递减**，几条就能把累计压成负数，
                // 同时击穿总量上限和磁盘余量检查。
                guard let attrs = try? fm.attributesOfItem(atPath: url.path),
                      let actual = (attrs[.size] as? NSNumber)?.int64Value else {
                    throw ValidationError.blobUnreadable(ref.file)
                }
                guard ref.bytes >= 0, actual >= 0 else {
                    throw ValidationError.blobSizeMismatch(ref.file, declared: ref.bytes, actual: Int(actual))
                }
                guard actual <= Int64(maxBlobBytes) else {
                    throw ValidationError.blobTooLarge(ref.file, bytes: actual)
                }
                guard actual == Int64(ref.bytes) else {
                    throw ValidationError.blobSizeMismatch(ref.file, declared: ref.bytes, actual: Int(actual))
                }

                // **上限必须在读盘 + 哈希之前检查。**
                //
                // 原来是先 `Data(contentsOf:)` + SHA-256、再累加后判断 —— 那样恶意归档
                // 仍能诱导我们把海量 I/O 和哈希**全做完**才被拒，限额等于形同虚设。
                // 用 `count + 1` / `totalBytes + actual` 预判，超限就在读之前退出。
                guard count + 1 <= maxBlobCount else {
                    throw ValidationError.tooManyEntries(kindLabel: "blobs", count: count + 1)
                }
                guard totalBytes + actual <= maxTotalBlobBytes else {
                    throw ValidationError.totalSizeExceedsLimit(bytes: totalBytes + actual)
                }

                let data = try Data(contentsOf: url)
                let hex = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                guard hex == ref.sha256 else { throw ValidationError.checksumMismatch(ref.file) }

                totalBytes += actual
                count += 1
            }
        }

        // 恢复要把这些字节写进 store，先确认盘装得下。
        if let values = try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let available = values.volumeAvailableCapacityForImportantUsage,
           available < totalBytes {
            throw ValidationError.insufficientDiskSpace(needed: totalBytes, available: available)
        }

        return ValidationReport(manifest: manifest, root: root, totalBlobBytes: totalBytes, blobCount: count)
    }

    /// 把 manifest 里的相对路径解析成安全的绝对 URL。
    ///
    /// 三层防护缺一不可,见类型头注释的「威胁模型」。
    static func safeBlobURL(_ relative: String, root: URL) throws -> URL {
        guard !relative.isEmpty, !relative.hasPrefix("/") else {
            throw ValidationError.unsafeBlobPath(relative)
        }
        let components = relative.split(separator: "/", omittingEmptySubsequences: false)
        guard !components.contains("..") else {
            throw ValidationError.unsafeBlobPath(relative)
        }

        let rootStd = root.standardizedFileURL.resolvingSymlinksInPath()
        let candidate = root.appendingPathComponent(relative).standardizedFileURL

        // 第一道：规范化后必须在根内。
        guard candidate.path.hasPrefix(rootStd.path + "/") || candidate.path.hasPrefix(root.standardizedFileURL.path + "/") else {
            throw ValidationError.unsafeBlobPath(relative)
        }
        // 第二道：文件存在时解析符号链接再验一次 —— 只做路径字符串检查挡不住
        // 归档里放一个指向外部的 symlink。
        if FileManager.default.fileExists(atPath: candidate.path) {
            let resolved = candidate.resolvingSymlinksInPath()
            guard resolved.path.hasPrefix(rootStd.path + "/") else {
                throw ValidationError.unsafeBlobPath(relative)
            }
        }
        return candidate
    }

    /// 按需读取单个 blob。**恢复时逐条调用,不要一次性全读** ——
    /// 一次性读全部正是写出器刚修掉的那个 OOM 形状。
    static func readBlob(_ ref: ArchivedBlobRef, root: URL) throws -> Data {
        let url = try safeBlobURL(ref.file, root: root)
        return try Data(contentsOf: url)
    }
}

// MARK: - 恢复(应用阶段)

/// 恢复日志。
///
/// `validate()` 保证了"格式和内容是好的",但保证不了"写到一半不被杀"。
/// 恢复过程要改 metadata + 逐条写图,进程若在中途被终止,库就停在半恢复状态 ——
/// 而恢复往往正是用户数据已经出问题时才做的操作,再给他一个半损坏的库是最坏结果。
///
/// 这里的做法与备份哨兵同型:**开工前落一条记录,完成后清掉**。下次启动读到残留,
/// 就知道库可能是半恢复的,并且知道该用哪个归档重跑 —— 归档还在盘上,重跑是幂等的。
///
/// 注:这不是事务。它做不到"回滚",能做到的是**不静默** —— 让半恢复状态可被发现、可被修复。
/// 真正的回滚需要在恢复前把整个 store 复制一份,对 GB 级库代价过高,不在本轮范围。
struct RestoreJournalEntry: Codable {
    let archivePath: String
    let startedAt: Date
    var phase: String
}

enum RestoreJournal {

    /// 日志自身写不下去时抛这个。
    ///
    /// **必须让调用方停手，不能吞。** 日志的全部作用是"让半恢复可被发现"；它没落盘还照常
    /// 改数据，等于在最需要留痕的那次恢复里静默关掉了留痕 —— 而磁盘将满恰恰既是日志写失败的
    /// 原因，也是后续 blob 写失败的原因，两者高度相关。
    enum JournalError: Error, CustomStringConvertible {
        case unavailableLocation
        case writeFailed(String)

        var description: String {
            switch self {
            case .unavailableLocation:
                return "无法定位恢复日志目录，已中止恢复（继续下去会让半恢复状态无法被发现）"
            case .writeFailed(let detail):
                return "恢复日志写入失败，已中止恢复：\(detail)"
            }
        }
    }

    private static func resolveFileURL() throws -> URL {
        guard let base = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first else { throw JournalError.unavailableLocation }
        let dir = base.appendingPathComponent("BackupState", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            throw JournalError.writeFailed("创建目录失败: \(error)")
        }
        return dir.appendingPathComponent("restore_journal.json")
    }

    /// 只读场景用。定位失败时返回 nil（读不到 = 没有残留，是安全方向）。
    private static var fileURLForReading: URL? {
        guard let base = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first else { return nil }
        return base.appendingPathComponent("BackupState", isDirectory: true)
            .appendingPathComponent("restore_journal.json")
    }

    /// 开工。**抛错即表示日志没落盘，调用方必须中止恢复。**
    static func begin(archive: URL) throws {
        try write(RestoreJournalEntry(archivePath: archive.path, startedAt: Date(), phase: "metadata"))
        AppLogger.shared.info("RestoreJournal", "restore_journal_begin", metadata: [
            "archive": archive.lastPathComponent
        ])
    }

    /// 阶段推进。失败只记警告、不抛 —— 此时 `begin` 已经成功，
    /// 盘上有一条（阶段偏旧的）日志，残留仍然可被发现；为一个诊断字段中止恢复不划算。
    static func setPhase(_ phase: String) {
        guard var entry = residual() else {
            AppLogger.shared.warning("RestoreJournal", "restore_journal_phase_without_entry", metadata: [
                "phase": phase
            ])
            return
        }
        entry.phase = phase
        do {
            try write(entry)
        } catch {
            AppLogger.shared.warning("RestoreJournal", "restore_journal_phase_write_failed", metadata: [
                "phase": phase, "error": "\(error)"
            ])
        }
    }

    /// 收尾。删除失败要记错误：那会在**成功恢复之后**留下一个永久的红色横幅，
    /// 用户会以为自己的库坏了。无声的话没人能解释这个横幅从哪来。
    static func finish() {
        guard let url = fileURLForReading else { return }
        do {
            try FileManager.default.removeItem(at: url)
        } catch let error as NSError
            where error.domain == NSCocoaErrorDomain && error.code == NSFileNoSuchFileError {
            // 本来就没有，正常。
        } catch {
            AppLogger.shared.error("RestoreJournal", "restore_journal_clear_failed", metadata: [
                "error": "\(error)"
            ])
        }
    }

    /// 上一次恢复是否没走完 —— 供 UI 展示持久提示。
    ///
    /// **只记日志是不够的**：metadata 已替换、blob 恢复中断的用户会在毫不知情的情况下
    /// 继续使用一个半恢复的库。日志只有开发者看得到。
    static var hasResidual: Bool { residual() != nil }

    /// 非 nil = 上一次恢复没有走完，库可能处于半恢复状态。
    static func residual() -> RestoreJournalEntry? {
        guard let url = fileURLForReading, let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(RestoreJournalEntry.self, from: data)
    }

    /// 落盘 + fsync。
    ///
    /// fsync 是必要的：这条日志存在的意义就是"进程被 SIGKILL 之后还能读到"，
    /// 而对掉电 / 内核 panic，仅 `write(options: .atomic)` 不保证已经到介质上。
    private static func write(_ entry: RestoreJournalEntry) throws {
        let url = try resolveFileURL()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data: Data
        do {
            data = try encoder.encode(entry)
        } catch {
            throw JournalError.writeFailed("编码失败: \(error)")
        }
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            throw JournalError.writeFailed("写盘失败: \(error)")
        }
        do {
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.synchronize()
        } catch {
            // 内容已经落盘，只是没能强制刷到介质 —— 对 SIGKILL（我们的主要场景）已经够用，
            // 不足以中止恢复。记警告即可。
            AppLogger.shared.warning("RestoreJournal", "restore_journal_fsync_failed", metadata: [
                "error": "\(error)"
            ])
        }
    }
}

extension BackupArchiveReader {

    /// `apply` 改动内存之前的原样，用于失败时**同步**还原。
    ///
    /// 只覆盖 `apply` 会写的那六个字段 —— 多存无益，少存就会留下不一致。
    /// `beadColors` 也会跟着变，但它由自定义色号推出来，还原时调 `reconcileLateAddedColors()` 重算，不用存。
    /// 这些都是值类型数组/可选值，拷贝是 O(条目数) 的指针搬运，不含任何图片字节
    /// （`ProjectRecord` 在 `apply` 的调用时序下只含 metadata —— 这是时序保证，不是类型保证：
    /// `ProjectRecord` 本身是有 blob 字段的，legacy 恢复路径就会临时塞带图的进去。
    /// 别在别的时序下复用本类型，否则会拷进几百 MB）。
    struct InMemorySnapshot {
        private let brands: [Brand]
        private let brandStocks: [BrandStock]
        private let customColors: [CustomColor]
        private let purchaseRecords: [PurchaseRecord]
        private let currentBrandId: UUID?
        private let projects: [ProjectRecord]

        @MainActor init(of manager: InventoryManager) {
            brands = manager.brands
            brandStocks = manager.brandStocks
            customColors = manager.customColors
            purchaseRecords = manager.purchaseRecords
            currentBrandId = manager.currentBrandId
            projects = manager.projects
        }

        @MainActor func restore(into manager: InventoryManager) {
            manager.brands = brands
            manager.brandStocks = brandStocks
            manager.customColors = customColors
            manager.purchaseRecords = purchaseRecords
            manager.currentBrandId = currentBrandId
            manager.projects = projects
            manager.reconcileLateAddedColors()
        }
    }

    /// 应用一个**已校验**的归档。
    ///
    /// - Important: 只接受 `ValidationReport` 而不是 URL —— 类型上强制"先校验后应用"。
    ///   传不进来一个没验过的归档,是刻意的。
    ///
    /// 图片**逐条**读取写入:`readBlob` 一次一个。与写出侧对称,受"单个项目的 blob 总量"
    /// 约束(本方法会先把一个项目的全部 blob 读出来再写),而不是"恒为一张图"。**不要**改成先收集成数组再一次性交给
    /// `restoreProjectBlobsFromBackup` —— 那个签名一次收全部条目,正是写出器刚修掉的
    /// OOM 形状(整库的图会一次性全进内存)。
    @MainActor
    static func apply(
        _ report: ValidationReport,
        to manager: InventoryManager,
        onProgress: (Int, Int) -> Void = { _, _ in }
    ) throws {
        // **日志必须先落盘，落不下去就不动数据。**
        // 它是半恢复状态唯一的发现手段；写不成还继续改数据，就等于在最需要留痕的那一次
        // 静默关掉了留痕。抛出即中止，此时一个字节都还没改。
        do {
            try RestoreJournal.begin(archive: report.root)
        } catch {
            // 包成 RestoreError，让 `apply` 只有一种错误类型漏出去（见该类型的注释）。
            throw RestoreError.journalUnavailable(detail: "\(error)")
        }
        // **刻意不用 `defer { finish() }`** —— defer 在抛错退出时同样会执行，
        // 那会把"metadata 已替换、blob 写到一半失败"的库标记成"恢复完成"，
        // 恰好抹掉这个日志唯一的作用。日志只在**全部成功后**才清除，见函数末尾。
        let m = report.manifest

        // **改内存之前先留一份原样。**
        //
        // 上一版这里的补救是 `refreshFromPersistentStore(preserveInMemoryOnFailure: false)`，
        // 那是**确定性的空操作**：它是 fire-and-forget 异步（loadData → startBackgroundRefresh），
        // 而结果回来时必然撞上 InventoryManager 的脏数据门 ——
        // `hasModelChangesComparedToBaseline()` 在这里**由构造保证为 true**
        // （metadata 刚被替换、save 已回滚，而 refreshBaselines() 在 save 成功之后才跑、根本没到），
        // 于是结果被丢弃并重排，重排后撞同一个条件，永远。
        //
        // 后果比它要修的 bug 更隐蔽：弹窗告诉用户"原有数据未被改动"，UI 里却列着归档的内容；
        // 用户点任何东西，下一次自动保存就把这份幻影**提交**了 —— 归档里新增的项目会以
        // `thumbnail = nil` 落库（内存 ProjectRecord 按设计不带 blob），永久无图。
        //
        // 所以失败路径必须**同步**把内存还原成它进来时的样子，一个字段都不差。
        let rollback = InMemorySnapshot(of: manager)

        // ① metadata 替换（语义是"替换全部数据"，不是合并）。
        //
        // **已知偏差（follow-up）**：这里赋值后走的是 `saveDataReportingOutcome()` 的
        // 常规增量保存路径，它对"备份里没有、store 里有"的品牌不会删除。也就是说
        // 恢复后可能残留空壳品牌，与确认弹窗里"替换当前所有数据"的措辞不完全一致。
        // 修它需要一条专用的 restore metadata 事务（按 manifest 精确增删改），
        // 不复用 CloudKit 增量合并逻辑 —— 改动面大，不放在这次崩溃修复里。
        manager.brands = m.brands.map {
            Brand(id: $0.id, name: $0.name, sortOrder: $0.sortOrder, createdAt: $0.createdAt,
                  lowStockThreshold: $0.lowStockThreshold,
                  colorSystem: ColorSystem(rawValue: $0.colorSystemRaw) ?? .mard)
        }
        manager.brandStocks = m.brandStocks.map {
            BrandStock(id: $0.id, brandId: $0.brandId, mardCode: $0.mardCode,
                       stock: $0.stock, used: $0.used, isHidden: $0.isHidden)
        }
        manager.customColors = m.customColors.map {
            CustomColor(id: $0.id, colorCode: $0.colorCode, colorHex: $0.colorHex,
                        colorName: $0.colorName, createdAt: $0.createdAt, updatedAt: $0.updatedAt)
        }
        manager.purchaseRecords = m.purchaseRecords.map { r in
            PurchaseRecord(id: r.id, name: r.name, date: r.date, brandId: r.brandId,
                           items: r.items.map { PurchaseItem(id: $0.id, colorCode: $0.colorCode, quantity: $0.quantity) },
                           note: r.note)
        }
        manager.currentBrandId = m.currentBrandId
        manager.reconcileLateAddedColors()  // 旧备份里没有后来新增的色号
        // projects 只放 metadata —— 图片走下面的直写接口。
        // 塞进 manager.projects 的 ProjectRecord 恒不带 blob（v2.0.x 起的既定约束）。
        manager.projects = m.projects.map { p in
            ProjectRecord(
                id: p.id, name: p.name, date: p.date,
                beadUsage: p.beadUsage.map {
                    BeadUsage(colorCode: $0.colorCode, brandId: $0.brandId,
                              quantity: $0.quantity, isDeducted: $0.isDeducted)
                },
                totalBeads: p.totalBeads, brandId: p.brandId, isArchived: p.isArchived,
                parentId: p.parentId, isPlanned: p.isPlanned, executedDate: p.executedDate,
                completedDate: p.completedDate,
                colorSystem: ColorSystem(rawValue: p.colorSystemRaw) ?? .mard
            )
        }
        // **必须检查落盘结果。** 原来这里是裸的 `manager.saveData()` —— 它返回 Void，
        // 内部有五条静默 early-return 和一个把异常吞掉并 `context.rollback()` 的终止 catch。
        //
        // 被回滚时的后果是本次改动里最危险的一条：metadata 全部退回恢复前，而下面的循环
        // 照常把 669 个项目的图片写进**旧的行**（行存在、ID 匹配，`_setProjectBlobsDirectly`
        // 全部返回 true，`failedIDs` 为空）→ 日志被清除 → UI 显示"恢复成功"。
        // 用户拿到的是"旧元数据绑新图片"，且不知道出过任何事。
        //
        // 恢复时磁盘紧张正是常见情形：`validate()` 只预留了 blob 的体积，
        // SwiftData 自己的写入还需要额外余量。
        let outcome = manager.saveDataReportingOutcome()
        guard outcome.isPersisted else {
            AppLogger.shared.error("BackupArchive", "restore_metadata_commit_failed", metadata: [
                "outcome": outcome.kind
            ])
            // **同步还原。** 见上面 `rollback` 的说明 —— 异步 refresh 在这里救不了场。
            rollback.restore(into: manager)
            // 内存已经和 store 一致了（store 从头到尾没被改动，六条非持久化 outcome
            // 要么在闭包之前返回、要么在 rollback() 之后），所以这里**清除日志**是正确的：
            // 留着它会让用户看到"数据可能不完整"的红色横幅，而事实是什么都没发生 ——
            // 那与弹窗里的"原有数据未被改动"自相矛盾。
            RestoreJournal.finish()
            throw RestoreError.metadataCommitFailed(outcome: outcome.kind)
        }

        // ② 图片逐条写回
        RestoreJournal.setPhase("blobs")
        let total = m.projects.count
        for (index, p) in m.projects.enumerated() {
            // 读失败必须包成 RestoreError。裸的 `readBlob` 抛的是 ValidationError 或
            // Foundation 的错误，而它发生在**提交之后**、循环之中 —— 那是"库已经被改过"的
            // 分支。不包的话 `didMutateStore` 覆盖不到它，UI 就会把一个半恢复的库
            // 说成"原有数据未被改动"。
            let thumbnail: Data?, finished: Data?, display: Data?, gridData: Data?, partsData: Data?
            do {
                thumbnail = try p.thumbnail.map { try readBlob($0, root: report.root) }
                finished = try p.finishedImage.map { try readBlob($0, root: report.root) }
                display = try p.displayThumbnail.map { try readBlob($0, root: report.root) }
                gridData = try p.patternGrid.map { try readBlob($0, root: report.root) }
                partsData = try p.partsSheet.map { try readBlob($0, root: report.root) }
            } catch {
                throw RestoreError.blobReadFailed(projectID: p.id, underlying: "\(error)")
            }

            // 网站图纸的归档里没有图纸，这不表示用户清掉了它。这台设备上要是还有，就原样留着。
            //
            // 归档没写 `isWebPattern` 时还要看本机：图纸恢复到新设备上只剩豆子用量，
            // 新设备再备份一次，写归档时已经认不出它是网站图纸了。
            // 本机这份读不出来也留着，不能把一次读失败变成清空。
            let keepsPattern: Bool
            if p.isWebPattern == true {
                keepsPattern = true
            } else if p.partsSheet == nil {
                switch manager.fetchProjectPartsSheetDataResult(for: p.id) {
                case .success(let local): keepsPattern = BeadPartsSheet.ownerQQ(in: local) != nil
                case .failure: keepsPattern = true
                }
            } else {
                keepsPattern = false
            }

            // 单条调用 —— 见方法注释里关于 OOM 形状的说明。
            //
            // `refreshMetadata: false`：那个刷新会起一个全表扫描，每条都刷的话
            // N 个项目 = N 次并发全库扫描 + N 次 revision bump（每 bump 一次屏幕上
            // 所有 row 重取图）。循环结束后统一刷一次，见下方。
            let result = manager.restoreProjectBlobsFromBackup([(
                id: p.id,
                thumbnail: thumbnail,
                thumbnailProvided: !keepsPattern,
                finishedImage: finished,
                patternGridData: gridData,
                // 本格式**总是**如实表达 patternGrid 的有无：
                // 有则写、没有则显式清空。旧 JSON 格式压根没这个字段，只能 provided=false
                // （不动 store 旧值），那是兼容妥协，不是本格式该继承的行为。
                patternGridProvided: !keepsPattern,
                partsSheetData: partsData,
                // 与 patternGrid 同理：除了要保留的网站图纸，本格式总是如实表达有无。
                partsSheetProvided: !keepsPattern,
                displayThumbnail: display,
                displayThumbnailProvided: !keepsPattern,
                // 旧归档没写这一项，拼完时间在它的网格 / 零件数据里（上面已经整份写回）。
                // 这时把项目那一列清掉，概况才会去读恢复回来的老值（见 ProjectImageLoader.patternWork(for:)）；
                // 不清的话，库里现有的拼完状态会压过备份里的。
                patternFinishedAt: p.hasPatternFinishedAt == true ? p.patternFinishedAt : nil,
                patternFinishedAtProvided: true
            )], refreshMetadata: false)

            // **返回值必须检查。** 原来这里是 `_ =` —— 写失败被静默吞掉，
            // 结果是"部分 blob 没写进去"的库照样被标成恢复完成。
            // 而 metadata 已经替换过了，用户拿到的是一个自己不知道有问题的库。
            guard result.failedIDs.isEmpty else {
                throw RestoreError.blobWriteFailed(projectID: p.id)
            }

            onProgress(index + 1, total)
        }

        // 循环里逐条写时刻意跳过了元数据刷新（见上），这里统一补一次：重建四个 ID 集合
        // 并 bump 一次 revision，让屏幕上的视图拿到恢复后的图。
        manager.refreshProjectBlobMetadata()

        // 只有走到这里才算完成 —— 日志此时才清除。
        RestoreJournal.finish()
    }

    /// `apply` 抛出的**唯一**错误类型。
    ///
    /// 「唯一」是 `didMutateStore` 能成立的前提：只要 `apply` 还能漏出别的错误类型，
    /// 调用方就无法回答"库被改过没有"，而那正是这个类型存在的理由。
    /// 所以 `RestoreJournal.begin` 和 `readBlob` 的失败都在 `apply` 内被包进来。
    enum RestoreError: Error, CustomStringConvertible {
        case journalUnavailable(detail: String)
        case metadataCommitFailed(outcome: String)
        case blobReadFailed(projectID: UUID, underlying: String)
        case blobWriteFailed(projectID: UUID)

        var description: String {
            switch self {
            case .journalUnavailable(let detail):
                return String(localized: "无法建立恢复日志，恢复已中止，原有数据未被改动：\(detail)")
            case .metadataCommitFailed(let outcome):
                return String(localized: "数据未能写入存储，恢复已中止，原有数据未被改动（\(outcome)）")
            case .blobReadFailed(let id, _):
                return String(localized: "项目 \(id.uuidString) 的图片读取失败，恢复已中断，数据可能不完整")
            case .blobWriteFailed(let id):
                return String(localized: "项目 \(id.uuidString) 的图片写入失败，恢复已中断，数据可能不完整")
            }
        }

        /// 无载荷标识，供遥测与断言使用。
        var kind: String {
            switch self {
            case .journalUnavailable: return "journalUnavailable"
            case .metadataCommitFailed: return "metadataCommitFailed"
            case .blobReadFailed: return "blobReadFailed"
            case .blobWriteFailed: return "blobWriteFailed"
            }
        }

        /// 抛出时 store 是否已被改动。
        ///
        /// UI 靠它决定说"恢复失败，原数据未动"还是"恢复中断，数据可能不完整" ——
        /// 这两句对用户的含义完全不同，混为一谈会让人以为库还是干净的。
        /// 接入点见 `BackupRestoreView.presentRestoreFailure`。
        ///
        /// 无 `default:` 是刻意的：新增 case 必须在这里做出选择，编译器会强制。
        var didMutateStore: Bool {
            switch self {
            case .journalUnavailable, .metadataCommitFailed: return false
            case .blobReadFailed, .blobWriteFailed: return true
            }
        }
    }
}
