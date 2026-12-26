//
//  PatternJSONImporterTests.swift
//  BeadInventoryTests
//
//  导入网站图纸时会静默出错的两件事：零件方向（弄反了是镜像，对称的零件看不出来）
//  和色号（弄错了照样能拼，拼完才发现颜色不对）。
//  期望值来自网站导出的图纸，不是从实现里抄的。
//

import XCTest
@testable import BeadInventory

final class PatternJSONImporterTests: XCTestCase {

    private let colors = [
        BeadColor(colorHex: "FFFFFF", mardCode: "T1"),
        BeadColor(colorHex: "FEFFFF", mardCode: "H2"),
        BeadColor(colorHex: "BC0028", mardCode: "F8"),
        BeadColor(colorHex: "1A4A4B", mardCode: "B21")
    ]

    /// 一个 L 形零件：第一行三颗，第二行只有一颗。`points` 按图纸上从左到右、从上到下给。
    private func sheet(angle: String, points: [[Int]], partIds: [String] = ["part-1"],
                       layoutX: Int = 0) throws -> BeadPartsSheet {
        let voxels = points.enumerated().map { index, p in
            ["x": p[0], "y": p[1], "z": p[2], "colorIndex": index]
        }
        let json: [String: Any] = [
            "schemaVersion": 2,
            "sourceFileName": "测试.vox",
            "colorChart": ["paletteId": "mard", "manualLabels": [["246,173,255", ""], ["30,74,75", "B21"]]],
            "models": [[
                "id": "model-0",
                "voxModel": ["voxels": voxels, "palette": [
                    ["r": 255, "g": 255, "b": 255], ["r": 175, "g": 4, "b": 41],
                    ["r": 246, "g": 173, "b": 255], ["r": 30, "g": 74, "b": 75]
                ]],
                "parts": [["id": "part-1", "name": "C1",
                           "voxelKeys": points.map { $0.map(String.init).joined(separator: ",") }]],
                "groups": [["angle": angle, "order": 0, "partIds": partIds]],
                "layout": ["parts": [["partId": "part-1", "layoutX": layoutX, "layoutY": 0, "width": 3, "height": 2]]]
            ]]
        ]
        let data = try JSONSerialization.data(withJSONObject: json)
        return try PatternJSONDocument(data: data).makeSheet(colors: colors)
    }

    func testEveryAngleLandsTheSameWayAsOnTheSheet() throws {
        // 没标色号的白色取 H2 不取 T1，没标的红色取最近的 F8；标成空的是任意色
        let expected: [[PartCellFill]] = [[.code("H2"), .code("F8"), .anyColor], [.code("B21"), .empty, .empty]]
        let cases: [(String, [[Int]])] = [
            ("front", [[9, 5, 8], [8, 5, 8], [7, 5, 8], [9, 5, 7]]),
            ("back", [[7, 5, 8], [8, 5, 8], [9, 5, 8], [7, 5, 7]]),
            ("right", [[5, 7, 8], [5, 8, 8], [5, 9, 8], [5, 7, 7]]),
            ("left", [[5, 9, 8], [5, 8, 8], [5, 7, 8], [5, 9, 7]]),
            ("up", [[9, 8, 5], [8, 8, 5], [7, 8, 5], [9, 7, 5]]),
            ("down", [[7, 8, 5], [8, 8, 5], [9, 8, 5], [7, 7, 5]]),
            ("plugin", [[7, 8, 5], [8, 8, 5], [9, 8, 5], [7, 7, 5]]),
            ("plugin", [[5, 7, 8], [5, 8, 8], [5, 9, 8], [5, 7, 7]]),
            ("plugin", [[7, 5, 8], [8, 5, 8], [9, 5, 8], [7, 5, 7]])
        ]
        for (angle, points) in cases {
            let part = try XCTUnwrap(sheet(angle: angle, points: points).parts.first)
            XCTAssertEqual(part.cells, expected, angle)
            XCTAssertEqual(part.isConnectorPart, angle == "plugin")
            // 3D 视图按这个位置摆，每一格都得回到它原来那颗豆子的坐标上
            let space = try XCTUnwrap(part.space)
            let beads = [(0, 0), (0, 1), (0, 2), (1, 0)].map { row, col in
                (0..<3).map { space.origin[$0] + space.right[$0] * col + space.down[$0] * row }
            }
            XCTAssertEqual(beads, points, angle)
        }
    }

    /// 两层的零件压平会叠在一起、少算豆子，必须报错，不能悄悄导进去。
    func testLayeredPartIsRejected() {
        XCTAssertThrowsError(try sheet(angle: "front", points: [[9, 5, 8], [8, 5, 8], [7, 5, 7], [9, 6, 8]]))
    }

    /// 同一个零件列两次会多算豆子；离谱的数值以前会直接闪退。都要报错。
    func testRepeatedPartAndAbsurdNumbersAreRejected() {
        let points = [[9, 5, 8], [8, 5, 8], [7, 5, 8], [9, 5, 7]]
        XCTAssertNoThrow(try sheet(angle: "front", points: points))
        XCTAssertThrowsError(try sheet(angle: "front", points: points, partIds: ["part-1", "part-1"]))
        XCTAssertThrowsError(try sheet(angle: "front", points: points, layoutX: .max))
        XCTAssertThrowsError(try sheet(angle: "front", points: [[.max, 5, 8], [8, 5, 8], [.min, 5, 8], [9, 5, 7]]))
    }
}
