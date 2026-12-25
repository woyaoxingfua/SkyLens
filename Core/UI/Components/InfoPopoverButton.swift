//
//  InfoPopoverButton.swift
//  Core / UI / Components  [App + Widget 共用]
//
//  卡片右上角轻量 (i) 入口：把长段工程免责/算法说明收纳进弹窗，
//  保持主屏清爽，同时让诚实说明始终一键可读。
//

import SwiftUI

/// 信息按钮 + 弹窗（SwiftUI `.popover`，iPhone 上自动呈现为 sheet）。
struct InfoPopoverButton: View {

    /// 弹窗标题（如「短时降水说明」）。
    let title: String
    /// 正文说明（可多行）。
    let message: String
    @State private var isPresented = false

    var body: some View {
        Button {
            isPresented = true
        } label: {
            Image(systemName: "info.circle")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.secondaryText)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title)说明")
        .popover(isPresented: $isPresented, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 10) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.primaryText)
                Text(message)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(18)
            .frame(maxWidth: 320, maxHeight: .infinity, alignment: .topLeading)
            .presentationDetents([.medium])
        }
    }
}
