# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## 第零条：一律用汉语

**跟这个项目相关的所有对话，全部用简体中文。** 没有例外，也不用等用户提醒。包括但不限于：

- 聊天里的回复、解释、方案讨论、汇报；
- 计划（plan）、待办列表、进度说明；
- commit message、PR 标题和正文、PR 评论（含代码审查报告）；
- 交给用户看的任何总结、表格、清单。

代码本身照旧：标识符、类型名、API 用英文；注释和用户可见文案用中文（见 Code Conventions）。
引用工具/框架的专有名词（SwiftUI、SwiftData、`ΔE`、`@State` 等）不用硬翻。

子 agent、skill 产出的报告如果是英文的，**由你翻成中文再交给用户**，不要原样贴出去。

## 第一原则：我们在做一个给人用的 App

BeadInventory 是一个真人每天拿在手上用的 iOS GUI App，不是一个库、不是一个跑分项目。**本文件里其它所有规则，都服从这一条。**

任何改动、任何测试、任何"验证通过"的结论，判定基准只有一个：
> **用户在 App 里能不能更顺、更少困惑、更少返工地把事情做完。**

### 怎么验证一个改动"做好了"

按这个优先级来，能用高优先级的就不要退回低优先级：

1. **在模拟器里真的走一遍用户路径**（iPhone 17 Pro Max），并截图。改了扫描就从选图 → 裁剪 → 识别 → 确认 → 扣库存整条走完；改了库存页就真的滚动、筛选、改数量。
2. **看 UI 本身**：文字有没有截断、深浅色模式、空状态、错误态、长列表滚动是否卡。这些用户一眼能感知，单元测试永远测不出来。
   - **无障碍字号（Accessibility Extra Large 那几档）不用测，也不要为它写代码。** 拼豆是个要盯着几十上百个小格子、一颗一颗按进板子的活儿，看不清这些格子的人根本不会玩这个。为 AX 字号加的 `isAccessibilitySize` 判断、专门的 LabelStyle、图标降级，一律算过度设计，删掉。常规字号范围内不截断就够了。
3. **单元测试只用于确实会静默出错的纯逻辑**——色号/跨品牌换算、库存加减、撤销回滚、数据迁移。这类地方错了用户看不见，才值得写测试。
4. 拿不准 UI 效果好不好时，截图给用户看，让用户判断；不要自己拍脑袋定"这样更好"。

现有的 `BeadInventoryTests` 照常跑、不要删；这里说的是**不要再新增没人受益的测试**。

### 明确禁止

- **不要为了"有测试"而堆测试。** 不写只是把实现照抄一遍的测试，不追求覆盖率，不把覆盖率写进 PR 描述或验收标准。
- **不要用一堆冷冰冰的数字当交付。** 覆盖率 %、识别准确率 %、耗时毫秒数、内存占用百分比——这些本身不是目标。用户感受不到的指标改善，等于没改善。
  - 反面教材：`phys_footprint` 在模拟器上根本不准，基于它写的"内存优化 X%"结论全是假的。
- **不要用指标代替体验判断。** "准确率从 82% 提到 85%" 不是成果；"识别错了用户两下就能改回来" 才是。
- **不要因为某个指标好看就宣布完成。** 完成 = 用户路径在真机/模拟器里跑通且看着对。

### 什么样的数字才值得提

只有能翻译成一句用户视角的话时才提，并且要那样写出来：

- ✅ "冷启动白屏 3 秒 → 不到 1 秒，打开就能看到库存"
- ✅ "扫 200 颗的图不再卡死被系统杀掉"
- ❌ "内存占用下降 12%"
- ❌ "新增 14 个测试用例，覆盖率 76%"

### 功能与 AI 识别的取向

AI 识别一定会错。设计目标不是把准确率数字堆高，而是**让识别错了也不难受**：

- 结果必须可编辑、可撤销、可重来；
- 不确定的地方要让用户看得见（而不是默默猜一个数写进库存）；
- 宁可多问一句让用户确认，也不要静默改掉用户的库存数据。

同理，任何新功能先回答："用户在哪一步会用到它？少点几下了吗？还是又多了一个要理解的东西？"答不上来就先别做。

### 汇报方式

说清楚用户能看到的变化 + 截图。不要堆数字表格，不要用测试数量证明工作量。做了什么、用户那边变成什么样，讲清楚就够了。

## Build & Run

**模拟器目标：永远使用 `iPhone 17 Pro Max`（最新版本），不要用其它型号（如 iPhone 16）。**
- 命令行 `xcodebuild` 的 `-destination` 必须写 `name=iPhone 17 Pro Max`。
- 通过 `ios-simulator-skill` 等工具启动/截图时，也指定 iPhone 17 Pro Max。
- 用户已经把它作为日常调试机型，切换会破坏现有 booted 实例和 UI 调优。

```bash
# Open project in Xcode
open BeadInventory.xcodeproj

# Build from command line
xcodebuild -project BeadInventory.xcodeproj -scheme BeadInventory -destination 'platform=iOS Simulator,name=iPhone 17 Pro Max' build

# Run tests (if any)
xcodebuild -project BeadInventory.xcodeproj -scheme BeadInventory -destination 'platform=iOS Simulator,name=iPhone 17 Pro Max' test
```

Requirements: iOS 17.0+, Xcode 15.0+

## Architecture

BeadInventory is a SwiftUI + SwiftData iOS app for managing perler bead (拼豆) inventory with AI-powered image recognition.

### Core Data Flow

```
SwiftUI Views (@EnvironmentObject)
         │
         ▼
   InventoryManager (ObservableObject)
   - brands, brandStocks, projects, beadColors
         │
    ┌────┼────┐
    ▼    ▼    ▼
SwiftData  HistoryManager  AIServiceManager
(persistence) (undo/redo)  (OpenAI/Anthropic/Kimi)
```

### Key Components

**Managers/** - Business logic layer
- `InventoryManager.swift`: Central state management for brands, stock, projects. All inventory operations flow through here.
- `AIService.swift`: Multi-provider AI integration (Kimi built-in, OpenAI, Anthropic). Handles image recognition for bead counting.
- `HistoryManager.swift`: Singleton tracking all operations with JSON snapshots for undo support.

**Models/** - Dual model pattern
- Struct models (`BeadColor`, `Brand`, `BrandStock`, `ProjectRecord`): In-memory, Codable
- SwiftData models (`SDBrand`, `SDBrandStock`, `SDProjectRecord`): Persistent, with bi-directional conversion methods

**Views/** - 5 个 Tab（`ContentView`，tag 就是 `TabFlavor.rawValue`）
- 库存 `InventoryView`：按品牌看库存，筛选、排序、低库存高亮
- 计划 `PlannedProjectsView`：还没扣减的项目。缺豆总览、补豆建议、合并、执行扣减
- 工作台 `WorkshopView`：顶上切「拼图 | 识别」两页，记住上次停在哪页
  - 拼图 `PatternBoardView`（同文件）：进过拼图模式的项目，分「正在拼 / 拼完」两组
  - 识别 `ScanView`：选图 → 裁剪 → AI 识别 → 改结果 → 开始拼 / 存为计划 / 扣减
- 记录 `StatisticsView`：扣减过的项目（「项目」）和用量统计（「用量」），右上角是成品日历
- 更多 `MoreView`：设置、历史、色号工具等入口

**拼图模式**（`Views/PatternHighlight/`）：单图纸、多零件、分区对齐三种模式。
- 分区对齐：图纸分成一个或几个区，同一个区的零件画在同一张网格上，每个区只对一次格子。区由用户圈（画手怎么分区猜不准，不要改成自动），
  对准之后按连通区切零件（`PartsSheetGrid`），不走 `PartsDetector`。同一个区里整排错开小半格的零件会自动贴准自己的格线。
  **格子只对一次**：清单里合并、拆分、补零件、编辑格子，改的都是「零件占哪几格」（`PartsCellEdit`），不清格子，也不让用户重新对。
  **合并收的是外框里的全部格子**，不只是认出来的（`BeadPart.maskOpen`），有没有豆子等判色时逐格看颜色。
  以前只收认出来的，漏掉的那几格用户补不回去。「编辑格子」不用先选零件，整张图点哪格改哪格。
  例外是在所有区外面、还没对过格子的零件，它们照多零件模式改框。
  每个画手的图纸都不一样，改识别要拿一批图纸一起比，不要对着一张图调数值。图纸是画手的，没有放进仓库，改之前先问用户要。
  除了整片量，还要比随便框的小块、单圈一个大零件、几排错开的，这几种最容易量错。
  格线也不一定比豆子暗：灰线图纸上的藏青、蓝、棕曾经整块认不出来。真图纸的线大多偏黑，比着看不出问题，
  `testEveryColorSurvivesGrayLines` 把颜色都画一遍，就是管这个的。
  浅蓝底压暗一半就是中性灰，深灰的「任意色」曾经整圈被当成阴影（`testGrayBeadsAreNotShadows`）。
  App 读图前会缩小一点，改识别要拿几种缩放比例都试，只试原尺寸会漏掉问题。
  空白处也可能印满格线，那时没有线的反而是黑豆子，底色要看区的边上（`testBlankCellsWithLinesAreNotBeads`）。
  自动总有量错、量不出来的时候，所以两种模式都留着「重新选择网格大小」，让用户自己框一格。改流程时不要把它弄丢。
  这个模式跟多零件共用 `PartsSheetFlowView`（`alignsSheet`）和存档那一列，
  用 `BeadPartsSheet.isSheetAligned` 区分。改它的时候不要动多零件模式的步骤。
  这个模式不逐个看零件：清单之后直接去底色，只有自动对不上格子的零件才进「量格子」。分组、镜像复制在清单里框选一批来做。
- 排板分组：零件可以标成插件或自定义分组（`BeadPart.group`，改它只走 `setGroup`），自动排版时不同组不同板。
  跟「分区对齐」里的分区是两回事，界面上一个叫「分组」一个叫「分区」，不要混用。
- 入口有四个：工作台拼图页、识别结果「开始拼」、计划详情、记录详情。
  全部走 `PatternModeLauncher.swift` 里的 `.patternModeLauncher(_:)`，不要在页面里另挂一套 `fullScreenCover`。
- **扣减和拼图是两件独立的事**：计划 / 记录只按扣没扣来分；拼图进度单独算，两边的项目都能进拼图模式。
  没扣减的项目点「拼完了」后，会问一句要不要扣。
- **拼没拼完只认用户点的「拼完了」**（记在项目的 `patternFinishedAt` 上，一个项目一份），
  不从颜色勾了几个、零件组装了几块往外推。拼图模式每一屏左上角是「退出」（存好、离开），
  主按钮是「拼完了」；已经拼完的项目，这个位置换成「移回正在拼」。
- 进度从项目里的 `patternGridData` / `partsSheetData` 算（`PatternWorkStore`），跟着 iCloud 走。
  本机 `PatternRecents` 只记最近打开时间和默认模式。
  拼完时间**不要**再写进网格 / 零件数据：流程每一步都整份写回它们，会盖掉别的设备刚点的「拼完了」。

**网站图纸**（`Managers/PatternJSONImporter.swift`）：图纸网站导出的 JSON 直接变成排好板的项目，还没对用户开放，
入口只在 Debug 版的工作台拼图页。
- `BeadPartsSheet.ownerQQ` 有值就是网站图纸，画水印（`PatternWatermark`）、决定备份写什么都看它。改存进度的代码时不能丢了它。
- 备份里只留名字和豆子用量，不留图纸；恢复时不能因此清掉本机还在的图纸（`WebPatternBackupTests`）。
- JSON 里的立体坐标本来就是散开的，没有「装好之后」的位置，3D 视图（`PartsSpaceView`）只能再拉开，合不拢。

### Data Files
- **`allcolors.json`：运行时唯一的色表**（663 条、660 个不重复色值，跨品牌色号，
  `InventoryManager.loadAllColorsFromJSON` 读它）。要算「豆子颜色」相关的任何东西，一律用这份。
- `color.json`：**没有进 App 包，也没有任何 Swift 代码读它**（291 条 MARD 色号 → hex）。
  只是份留在仓库里的参考数据。拿它做统计会得出跟屏幕不符的结论 —— 踩过一次。
- `convert.csv`：跨品牌色号对照表。**同样没进 App 包、没有 Swift 读它**，跟 `color.json` 一样只是参考。

## Git 操作规则

**重要：未经用户明确允许，禁止执行 `git push`！**

- 可以自由执行 `git commit`
- 执行 `git push` 前必须征得用户同意
- 用户说 "push" 或 "推送" 时才可以推送

## Code Conventions

- All user-facing strings use localization (zh-Hans primary, English secondary)
- History operations must call `HistoryManager.shared.addRecord()` before modifying state
- Stock operations are keyed by brand ID - always specify which brand when modifying inventory
- SwiftData models have `.toStruct()` and `init(from:)` for conversion

### UI 文案规范

- **界面文案（标题、按钮、菜单项、字段名）用正常 App 的书面措辞，不用口语。** 写「自定义尺寸」不写「改尺寸」；写「确定」不写「用这块板」。用户口头怎么描述需求，跟这段文字最终显示在界面上该怎么写，是两件事——写之前把它们分开想：iOS 系统 App 会怎么写这一行？
- **不加解释常识的 hint / 提示语。** 别把"这是干什么用的"这种一看就懂的事情写成界面上的说明文字，用户不是需要科普的新手。为什么这么设计、注意事项，写进代码注释或 PR 描述，不要写进界面。
- 吃不准某句文案够不够书面/够不够简洁时，截图给用户判断，不要自己套模板加说明兜底。
