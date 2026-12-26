//
//  PartGroupMenu.swift
//  BeadInventory
//
//  多零件 / 分区对齐模式 · 给零件选分组
//
//  同一组的零件排拼豆板时摆在一起，不跟别的组同板。零件清单和「量格子」两屏共用这一个菜单。
//

import SwiftUI

struct PartGroupMenu<Content: View>: View {
    /// 已经有的自定义分组
    let names: [String]
    /// 现在在哪个自定义分组里。nil = 没有
    let current: String?
    /// 选中的里有没有在自定义分组里的。几个零件不在同一组时 `current` 是 nil，但照样能移出
    let canClear: Bool
    let onPick: (BoardPartsGroup) -> Void
    @ViewBuilder let label: () -> Content

    @State private var naming = false
    @State private var newName = ""

    var body: some View {
        Menu {
            ForEach(names, id: \.self) { name in
                Button { onPick(.custom(name)) } label: {
                    if name == current {
                        Label(name, systemImage: "checkmark")
                    } else {
                        Text(name)
                    }
                }
            }
            if !names.isEmpty { Divider() }
            Button {
                newName = suggestedName
                naming = true
            } label: {
                Label("新建分组", systemImage: "plus")
            }
            if canClear {
                Button { onPick(.regular) } label: {
                    Label("移出分组", systemImage: "minus.circle")
                }
            }
        } label: {
            label()
        }
        .alert("新建分组", isPresented: $naming) {
            TextField("分组名称", text: $newName)
            Button("取消", role: .cancel) {}
            Button("确定") {
                let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                onPick(.custom(name.isEmpty ? suggestedName : name))
            }
        }
    }

    /// 「分组 1」「分组 2」…… 里第一个没用过的
    private var suggestedName: String {
        var index = 1
        while names.contains(String(localized: "分组 \(index)")) { index += 1 }
        return String(localized: "分组 \(index)")
    }
}
