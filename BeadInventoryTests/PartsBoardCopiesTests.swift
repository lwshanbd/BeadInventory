//
//  PartsBoardCopiesTests.swift
//  BeadInventoryTests
//
//  拼豆板上「复制」「镜像」出来的那几份，错了用户看不出来：重排之后板子照样整整齐齐，
//  只是右耳变回了左耳、多拼的那一份悄悄没了。等他发现，豆子已经烫上去了。
//

import XCTest
@testable import BeadInventory

final class PartsBoardCopiesTests: XCTestCase {

    /// 一个 L 形零件：
    ///
    ///     A1 .
    ///     A1 H7
    private func makeLPart() -> BeadPart {
        BeadPart(rowBand: 0, bounds: .zero, rows: 2, cols: 2,
                 cells: [[.code("A1"), .empty], [.code("A1"), .code("H7")]])
    }

    private func beads(_ footprint: PartFootprint) -> Set<String> {
        Set(footprint.beads.map { "\($0.col),\($0.row),\($0.key)" })
    }

    /// 镜像是左右翻：H7 从右下角跑到左下角，A1 那一竖跑到右边。
    func testMirroredFootprintFlipsLeftRight() {
        let part = makeLPart()
        XCTAssertEqual(beads(part.footprint(turns: 0, mirrored: true)),
                       ["1,0,A1", "1,1,A1", "0,1,H7"])
        let placement = PartPlacement(partId: part.id, col: 0, row: 0, mirrored: true)
        XCTAssertEqual(beads(part.footprint(for: placement)), beads(part.footprint(turns: 0, mirrored: true)))
    }

    /// 重排排的是零件要拼的份数，翻没翻沿用板上现有的那几份。
    ///
    /// 镜像那份**排在前面**：省板那一档会让第一个零件去开新板，而开新板和塞进已有板是
    /// `placeOne` 里两处各自新建摆放的地方，两处都得把镜像带上。排在后面的话，漏了其中
    /// 一处也测不出来 —— 用户那边就是右耳重排完变回左耳，最后拼出两只左耳。
    func testRepackKeepsCopiesAndMirrors() {
        var copied = makeLPart()
        copied.copies = 2
        let single = makeLPart()
        let parts = [copied, single]
        let before = [PartsBoard(size: BeadBoardSize(cols: 20, rows: 20), placements: [
            PartPlacement(partId: copied.id, col: 1, row: 1, turns: 3, mirrored: true),
            PartPlacement(partId: copied.id, col: 6, row: 1)
        ])]

        for layout in BoardLayout.allCases {
            let result = PartsBoardPacker.pack(
                pieces: PartsBoardPacker.Piece.keeping(parts, from: before),
                size: BeadBoardSize(cols: 10, rows: 10), spacing: .standard, layout: layout)
            let placements = result.boards.flatMap(\.placements)
            XCTAssertTrue(result.unplaced.isEmpty, "\(layout)")
            XCTAssertEqual(placements.filter { $0.partId == copied.id }.map(\.isMirrored).sorted { !$0 && $1 },
                           [false, true], "\(layout)")
            XCTAssertEqual(placements.filter { $0.partId == single.id }.count, 1, "\(layout)")
            XCTAssertTrue(PartsBoardRepair.offendingPlacements(in: result.boards, parts: parts,
                                                               spacing: .standard).isEmpty, "\(layout)")
        }
    }

    /// 板上一份都没摆的零件，重排照样按它要拼的份数排回来 ——
    /// 上次重排放不下、或者用户取下了先不拼，份数都不能跟着丢。
    func testRepackRestoresCopiesThatAreNotOnAnyBoard() {
        var part = makeLPart()
        part.copies = 3
        let pieces = PartsBoardPacker.Piece.keeping([part], from: [])
        XCTAssertEqual(pieces.count, 3)
        XCTAssertEqual(pieces.map(\.mirrored), [false, false, false])

        let result = PartsBoardPacker.pack(pieces: pieces, size: BeadBoardSize(cols: 10, rows: 10),
                                           spacing: .standard, layout: .compact)
        XCTAssertEqual(result.boards.flatMap(\.placements).count, 3)
    }

    /// 「镜像复制」排出来是一正一反；关掉镜像、取消复制，已经摆在板上的那份也得跟着变。
    func testMirroredCopyFollowsThroughToBoards() {
        var part = makeLPart()
        var boards: [PartsBoard] = []
        PartCopyEdit.addMirrored.apply(to: &part, boards: &boards)
        XCTAssertEqual(PartsBoardPacker.Piece.keeping([part], from: []).map(\.mirrored), [false, true])
        // 原来那份已经在板上：缺的就是镜像那份
        XCTAssertEqual(PartsBoardPacker.missingMirrors(of: part, placed: [false]), [true])

        boards = [PartsBoard(size: BeadBoardSize(cols: 20, rows: 20), placements: [
            PartPlacement(partId: part.id, col: 1, row: 1, mirrored: true),
            PartPlacement(partId: part.id, col: 6, row: 1)
        ])]
        PartCopyEdit.setMirrored(false).apply(to: &part, boards: &boards)
        XCTAssertEqual(PartCopyEdit.placedMirrors(of: part.id, in: boards), [false, false])
        XCTAssertFalse(PartCopyEdit.isCopyMirrored(part, boards: boards))
        PartCopyEdit.setMirrored(true).apply(to: &part, boards: &boards)
        XCTAssertEqual(PartCopyEdit.placedMirrors(of: part.id, in: boards), [false, true])

        PartCopyEdit.remove.apply(to: &part, boards: &boards)
        XCTAssertEqual(part.copyCount, 1)
        XCTAssertEqual(PartCopyEdit.placedMirrors(of: part.id, in: boards), [false])
    }

    /// 排好板再改：留下的是原件、朝向不变，只作废这个零件自己的勾，取下再摆不会自己翻。
    func testEditingCopiesAfterPackingKeepsOriginal() {
        func board(_ flags: [Bool], of part: BeadPart) -> [PartsBoard] {
            [PartsBoard(size: BeadBoardSize(cols: 40, rows: 40), placements: flags.enumerated().map {
                PartPlacement(partId: part.id, col: 1 + $0.offset * 6, row: 1, mirrored: $0.element)
            })]
        }
        func mirrors(_ part: BeadPart, _ boards: [PartsBoard]) -> [Bool] {
            PartCopyEdit.placedMirrors(of: part.id, in: boards)
        }
        var pair = makeLPart()
        var none: [PartsBoard] = []
        PartCopyEdit.addMirrored.apply(to: &pair, boards: &none)
        XCTAssertEqual(PartsBoardPacker.missingMirrors(of: pair, placed: [true]), [false])

        // 别的零件用的色号，勾要留着
        let ownKey = pair.cells.joined().first(where: \.needsBead)!.groupKey
        var part = pair
        var boards = board([false, true], of: part)
        boards[0].doneColors = [ownKey: 8, "别的色号": 3]
        PartCopyEdit.setMirrored(false).apply(to: &part, boards: &boards)
        XCTAssertEqual(boards[0].doneColors, ["别的色号": 3])

        // 先取下了原件，板上只剩镜像那份
        part = pair
        boards = board([true], of: part)
        PartCopyEdit.remove.apply(to: &part, boards: &boards)
        XCTAssertEqual(mirrors(part, boards), [false])

        // 整板镜像过：翻过来的那份才是原件
        for edit in [PartCopyEdit.remove, .setMirrored(false)] {
            part = pair
            boards = board([true, false], of: part)
            PartCopyEdit.syncMirrors(of: &part, before: [false, true], boards: boards)
            edit.apply(to: &part, boards: &boards)
            XCTAssertEqual(Set(mirrors(part, boards)), [true])
        }

        // 复制之前就在板上翻过原件
        part = makeLPart()
        boards = board([true], of: part)
        PartCopyEdit.addMirrored.apply(to: &part, boards: &boards)
        XCTAssertEqual(PartsBoardPacker.missingMirrors(of: part, placed: [true]), [false])
        boards = board([true, false], of: part)
        PartCopyEdit.remove.apply(to: &part, boards: &boards)
        XCTAssertEqual(mirrors(part, boards), [true])

        // 在板上把镜像那份翻正，取下一份再摆还是正的
        part = pair
        boards = board([false, false], of: part)
        PartCopyEdit.syncMirrors(of: &part, before: [false, true], boards: boards)
        XCTAssertEqual(PartsBoardPacker.missingMirrors(of: part, placed: [false]), [false])

        // 三份里取消掉镜像那份，之后也不再翻
        part = pair
        part.copies = 3
        boards = board([true, false, false], of: part)
        PartCopyEdit.remove.apply(to: &part, boards: &boards)
        XCTAssertEqual(mirrors(part, boards), [false, false])
        XCTAssertEqual(PartsBoardPacker.missingMirrors(of: part, placed: [false]), [false])
    }

    /// 翻过来豆子还占原来那块地方：左右留白不一样的零件不能挪位。
    func testMirroringInPlaceKeepsOccupiedArea() {
        var part = makeLPart()
        part.cells = part.cells.map { [.empty, .empty] + $0 }
        part.cols += 2
        part.copies = 2
        part.mirrorsCopy = true
        var boards = [PartsBoard(size: BeadBoardSize(cols: 40, rows: 40), placements: [
            PartPlacement(partId: part.id, col: 1, row: 1),
            PartPlacement(partId: part.id, col: 20, row: 9, turns: 1, mirrored: true)
        ])]
        func corners() -> [[Int]] {
            boards[0].placements.map {
                let shape = part.footprint(for: $0)
                return [$0.col + shape.minCol, $0.row + shape.minRow]
            }
        }
        let before = corners()
        PartCopyEdit.setMirrored(false).apply(to: &part, boards: &boards)
        XCTAssertEqual(corners(), before)
    }

    /// 老图纸的摆放 JSON 里没有镜像字段，照样解得出来，而且算没翻。
    func testLegacyPlacementWithoutMirrorFieldDecodes() throws {
        let json = #"{"id":"\#(UUID().uuidString)","partId":"\#(UUID().uuidString)","col":2,"row":3,"turns":1}"#
        let placement = try JSONDecoder().decode(PartPlacement.self, from: Data(json.utf8))
        XCTAssertFalse(placement.isMirrored)
        XCTAssertEqual(placement.turns, 1)
    }
}
