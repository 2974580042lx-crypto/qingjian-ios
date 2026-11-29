# Sermo 1.48.1 · 动效验收

基线 `a63168c`，三批增量提交。秒数是应用弹簧的 response，原生 zoom、菜单和键盘由 iOS 定时。真机验收重点是首发、手势中断与键盘。通用参数在 `Views/Motion.swift`，常用时长／阻尼为 pressDown 0.16／0.94、pressUp 0.19／0.86、snappy 0.34／0.90、lively 0.40／0.84、gentle 0.42／0.94、list 0.38／0.90、fade 0.30／1。

## 第一批　聊天入口、工作反馈、外观

主要文件为 ContentView、Motion、KeyboardChatLayout、WelcomeView、ReasoningView、StreamActivityView、PhotoStackView、HTMLPreviewSheet、AgentTimelineSheet、ToolViews、SavedFileViews、DeliverableCardView、AppTheme、QingJianApp、AppStore、FileTools 和 WebtoonComic。静态样式也覆盖侧栏、项目、设置与学习页面。各提交的 `git show --stat` 可查完整文件名。

- A1 做了。空白对话发送后单花沿 10 pt 弧线由 30 缩至 14 pt，0.55／0.84，欢迎语上移 12 pt。连接、思考、工作与出字阶段共享花相，秒回、滚动、离屏和停止优先交还内容。
- A2 做了。点消息照片、生成图、思考、时间线、下载文件、项目成果、长文稿与 HTML，原生 zoom 回到来源。160–449 字短文稿由菜单直接打开原生页，减弱动态沿用系统 zoom 淡化。
- A3 做了。换对话仅对可见记录交叉淡移 8 pt，0.32／0.90，输入区继续响应。
- C1 做了。新步骤上移 6 pt，snappy。成功画勾 0.28／0.90，失败 4 pt 两次轻抖 0.30／1，前台实际失败轻震一次。等待确认或暂停时小花静止。
- C2 做了。下载、漫画、打包与制作 EPUB 及时间线显示 2 pt 真进度，follow。未知总量或转入无总量阶段显示阶段、字节并按序去旧。完成文件可点并在 1.01 倍轻收。
- C3 做了。允许后立即执行，卡片按 list 收成确认行，停留 0.55 秒后淡出。
- C4 做了。来源数字用 numericText 配 snappy，普通检索和深搜沿用各自真实计数。
- V1 做了。常用间距 4/8/12/16/20/24，圆角 8/12/16/22，图面投影与抽屉阴影减轻。
- V2 做了。界面标题、正文、次要、说明以 20/17/15/13 pt 为基准，聊天仍读取个人字号与字体。
- V3 做了。主要 SF Symbols 使用 regular 与 12/16/18 pt 光学尺寸，保留辅助功能标签。
- V4 做了。通用分隔 0.5 pt，文件、文稿与 Markdown 的重复外框收轻。
- V5 做了。默认暗色以 #181818、#202020、#292929 分层，强调色沿用用户的 Ink.seal。
- V6 做了。代码、公式和表格减轻底色与描边，代码内边距 12 pt、附加行距 4 pt。
- V7 做了。自有面板用统一关闭控件、标题和拖动条，系统选择器继续原生呈现。
- V8 做了。自有普通按钮共用 PressFeedbackStyle，按下 0.97 倍、0.16 秒，松手 0.19 秒。

## 第二批　消息与输入

改动集中在 ContentView、Motion、PhotoStackView、SidebarPan、KeyboardChatLayout、VoiceDictationSheet 和 Services 下的 ImageStore、VoiceDictationController。导航 UI 测试适配现有设置分级入口，Actions 执行整套 NavigationUITests。

- B1 做了。原生长按菜单显示所按消息的轻量文本预览，目标 1.02 倍，原生压暗与松手。
- B2 简化。重试用 0.35／0.92 让旧回答上移 8 pt、模糊 4 pt 后淡出，高度由原消息栈补位，立即开始取新回答。
- B3 做了。编辑页通过消息 ID 从原气泡 zoom 展开，保存、取消反向回去。
- B4 简化。跨宿主引用采用 0.30 秒原位淡入淡出，防止键盘改变飞行终点。
- B5 做了。左滑超过 4 pt 开始显时，再拖 34 pt 全显，松手 snappy，取消阈值震动。
- B6 做了。原有版本时间轴与切回按钮在面板收起后共用 8 pt 双向交叉过渡，0.32／0.90。
- B7 做了。搜索命中的行亮起 8% 强调色，0.30 秒提亮、约 0.50 秒停留、0.40 秒退去。
- B8 做了。回答完成后操作图标上移 4 pt、间隔 0.024 秒，按压缩至 0.90 倍。
- B9 做了。冷读缩略图后台解码，从 8 pt 模糊淡清 0.34 秒。命中缓存直接显示。翻图松手 list，可连续拖动。
- B10 做了。复用复制成功触感。宽表按剩余可滚方向显示 12 pt 边缘遮罩。代码、公式随回答出现。
- D1 做了。输入按实测高度衔接 1–5 行，用 snappy。更长由字段内部滚动。
- D2 做了。待发照片、文件按稳定 ID 从 0.70 倍弹入，最多前八项，移除即时收起并按 list 补位。
- D3 做了。六根竖条只取麦克风 RMS，15 Hz、0.16／1，低电量半速。短句识别后缀 0.18 秒淡入，长句和手动编辑使用原生编辑器，聚焦时可以继续收音。
- D4 做了。通知从下方 8 pt 升起、6 pt 落下，snappy。建议换词只淡变 0.30 秒。
- D5 做了。输入框与指示器跟系统键盘导轨，记录末尾以输入区实测遮挡高度留白。送出时滚到实际内容末端，手指拖动立即接管。

## 第三批　侧栏、项目与设置

主要文件为 HistoryView、SidebarPan、ContentView、ProjectsView、ProjectSheetsView、ProjectWorkspaceSheet、ProjectMemoryEntriesView、ProjectSkillsView、UsageView、InterfaceStyle、SettingsView、AppTheme 和 Motion。开关／选择器的绑定也覆盖各设置子页。

- E1 做了。选中背景按稳定行位置滑移，pressUp 0.19 秒。快速关栏优先响应。横滑由实际拖距判向，打断收栏从当前可见位置接续。
- E2 做了。置顶、移组、批量操作共用 list 0.38 秒，侧栏删除向左 12 pt 后补位。
- E3 做了。搜索聚焦时普通内容降至 40%，结果前八行间隔 0.024 秒，清空恢复。
- E4 做了。离底有新内容时 ↓ 只跳 3 pt 一次，5 pt 强调色点到达底部后清除。
- E5 做了。聊天顶部与侧栏玻璃按钮按至 0.92 倍，松手用 pressUp。
- F1 做了。项目前八行从下方 6 pt 依次出现，list。点行解锁成功后原生 zoom 进入。
- F2 做了。项目记忆按条目 ID 插入、删除、撤回，list，新增底色 6% 后淡出。
- F3 做了。项目各文件入口用实际已处理份数驱动 2 pt 进度，切锁或离页取消剩余导入。全部成功才勾选批次结果，本地固定做法在编辑页收起后画勾。
- F4 做了。名称、指令、开关按 0／0.08／0.16 秒起始淡入，snappy，不阻塞编辑和创建。
- G1 做了。原有热力图 0.40／0.90 淡入，日期与范围数字滚动，按日点选仍可用。
- G2 做了。个性化预览的阅读字号用 snappy，样式变化用 fade，样例小花静止。
- G3 做了。用户写入新选择后调用原 Haptic.select，高级设置的展开用 list。
- G4 简化。手动切换外观用系统窗口交叉淡化 0.30 秒，无自制截图缓存。跟随系统由 iOS 接管。
- G5 做了。空对话列表、项目、项目文件和搜索无结果使用静态五瓣线稿与灰字，fade。欢迎页首发花保持实心。
- G6 做了。图片、最近照片、文档预览用极淡占位，工作时已有扫光 1.7 秒每遍。低电量、减弱动态、后台或离屏时，装饰循环停表。连接用时按真实时间显示，低电量每 2 秒更新，离屏或后台暂停刷新。


<details><summary>本次改动文件</summary>

界面文件均在 QingJian/DeepSeekPocket/Views/ 下，扩展名均为 .swift。

- AddToChatSheet、AgentTimelineSheet、AppTheme、ChatConnectionTestView、ChatMessagingStyle、ColabSettingsView、CompatibleEndpointSettingsView、ComposerNoticeBar、ContentView、DeliverableCardView。
- FeatureOverviewView、HTMLPreviewSheet、HistoryView、InterfaceStyle、KeyboardChatLayout、Motion、OperationManualView、PhotoStackView、ProfileView、ProjectMemoryEntriesView。
- ProjectSheetsView、ProjectSkillsView、ProjectWorkspaceSheet、ProjectsView、ReasoningView、SavedFileViews、SettingsView、ShareIntakeSheet、SidebarPan、StreamActivityView、StreamInk。
- StudyBackupView、StudyMemoryView、StudyReviewView、SubscriptionSettingsSection、ToolSettingsSections、ToolViews、UsageView、VoiceDictationSheet、WelcomeView。

其余文件为 .github/workflows/build-ios.yml、AppStore.swift、Core/FileTools.swift、Core/WebtoonComic.swift、QingJianApp.swift、Services/ImageStore.swift、Services/VoiceDictationController.swift、QingJian/QingJian.xcodeproj/project.pbxproj、QingJian/UITests/NavigationUITests.swift、QingJian/scripts/generate-project.py 和本审计表。AppStore、QingJianApp、Core 和 Services 均从 QingJian/DeepSeekPocket/ 起算。

</details>

## 最担心的三个真机场景

1. 第一条回复从连接切到思考时立刻往上滑或停止，确认花落位、提早直答和滚动都自然。
2. 连续重试、编辑、换两个旧版本，再添图片和引用。核对原版本、草稿、附件、朗读与出字触感。
3. 中英文键盘和候选词栏交互收放，五行以上输入，确认最后一行和发送键始终可见。另开低电量与减弱动态检查静止状态。
