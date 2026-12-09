## 更新说明 / What's Changed

### 双包名发布 / Dual Install Identities
- 参考 `GKUIRecorder` 新增独立安装版（`standalone`），每次发布同时提供两个独立包名版本（使用同一 Release 密钥签名、数据相互隔离，可共存安装）：
  - **`legacy`**（`com.android.deskclock`）：`DeskClock-legacy-<versionName>.apk` — 沿用系统/原版包名与升级路径。
  - **`standalone`**（`io.github.gxbangsong.gkuiclock`）：`DeskClock-standalone-<versionName>.apk` — 独立包名，可与系统内置时钟并存安装，无需替换系统应用。

### 新功能与体验优化 / Features & UI Polish
- **工作日类型与轮班制设置页（`WorkdayTypeActivity`）**
  - 支持法定工作日、单休（仅休周日）、大小周（本周休周日 / 本周休周六日）、轮班制以及「仅法定节假日响铃」。
  - 选中**轮班制（Shift rotation）**后，在下方内联展开第二张轮班设置卡片，可配置轮班周期、开始日期、节假日跳过及每日响铃时间，并与第一张卡片共用底部 **保存（Save）** 按钮一次性提交。
  - **仅法定节假日响铃**开关固定在第一张卡片底部；开启时保留工作日选项但视觉淡出提示忽略常规规则。
  - 采用无边框（`0dp` 描边）且无内部 `1dp` 分割线的 Material 3 分组卡片排版，统一 `20dp` 内边距与图标/正文垂直对齐网格，卡片标题采用柔和样式（`14sp`）。
- **快捷计时器（Quick Timers）**
  - 去掉快捷计时器胶囊及 `+` 按钮外圈的 `1dp` 描边，呈现更柔和的无边框胶囊样式。
  - 首次启动自动预置 4 个常用快捷计时器（支持长按删除，删除全部后重启不会自动恢复），并按创建顺序稳定排序：
    - 泡面（03:00）/ Instant noodles (03:00)
    - 面膜（15:00）/ Face mask (15:00)
    - 刷牙（02:00）/ Brush teeth (02:00)
    - 午睡（30:00）/ Nap (30:00)
- **节假日与交互体验**
  - 支持通过节假日数据 URL 更新或导入本地 JSON 文件配置法定节假日与调休补班日。
  - 新增重复闹钟关闭选择弹窗（仅本次跳过 / 关闭整个重复闹钟）。
  - 适配系统栏 Edge-to-Edge，并修复底部导航栏双重 inset 抬高问题。
  - 同步 LineageOS 上游自适应快捷方式图标与定时器/秒表通知状态栏胶囊更新。

### 问题修复 / Bug Fixes
- 修复**仅法定节假日响铃**模式下闹钟重建实例时未跳过调休补班日、未正确调度至下一个法定节假日，以及单次闹钟被意外关闭的问题。
- 修复 `Alarms` 标签页切换崩溃及无节假日数据时工作日策略调度异常的问题。
- 修复数据库升级及每次打开时补齐工作日相关列（`ClockDatabaseHelper` / `ClockProvider`）。

### 测试与验证 / Verification
- `build` CI 校验 `legacy`（`com.android.deskclock.dev`）与 `standalone`（`io.github.gxbangsong.gkuiclock.dev`）各自独立的 `applicationId`、`ClockProvider` authority 及微件广播 Action 隔离。
- JVM 单元测试矩阵（工作日策略、轮班调度、节假日解析、快捷计时器持久化）全部通过。
- Android 模拟器端到端响铃矩阵（场景 A–G）与 Pixel 7 实机系统镜像 UI 检查（工作日/轮班双卡、无边框快捷计时器）全部通过。
