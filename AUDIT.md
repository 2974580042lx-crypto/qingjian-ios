# Sermo 1.48.1 · 动效验收

基线 `a63168c`，三批增量提交。秒数是应用弹簧的 response，原生 zoom、菜单和键盘由 iOS 定时。真机验收重点是首发、手势中断与键盘。通用参数在 `Views/Motion.swift`，常用时长／阻尼为 pressDown 0.16／0.94、pressUp 0.19／0.86、snappy 0.34／0.90、lively 0.40／0.84、gentle 0.42／0.94、list 0.38／0.90、fade 0.30／1。

## 第一批　聊天入口、工作反馈、外观

主要文件为 ContentView、Motion、KeyboardChatLayout、WelcomeView、ReasoningView、StreamActivityView、PhotoStackView、HTMLPreviewSheet、AgentTimelineSheet、ToolViews、SavedFileViews、DeliverableCardView、AppTheme、QingJianApp、AppStore、FileTools 和 WebtoonComic。静态样式也覆盖侧栏、项目、设置与学习页面。各提交的 `git show --stat` 可查完整文件名。

- A1 做了。空白对话发送后单花沿 10 pt 弧线由 30 缩至 14 pt，0.55／0.84，欢迎语上移 12 pt。秒回、滚动和停止优先交还内容。
- A2 做了。点消息照片、生成图、思考、时间线、下载文件、项目成果、文稿与 HTML，原生 zoom 回到来源。
- A3 做了。换对话仅对可见记录交叉淡移 8 pt，0.32／0.90，输入区继续响应。
- C1 做了。新步骤上移 6 pt，snappy。成功画勾 0.28／0.90，失败 4 pt 两次轻抖 0.30／1，前台实际失败轻震一次。
- C2 做了。文件及时间线显示 2 pt 真进度，follow。未知总量显示阶段、字节；完成文件可点并在 1.01 倍轻收。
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
- B6 做了。原有版本时间轴与切回按钮共用 8 pt 双向交叉过渡，0.32／0.90。
- B7 做了。搜索命中的行亮起 8% 强调色，0.30 秒提亮、约 0.50 秒停留、0.40 秒退去。
- B8 做了。回答完成后操作图标上移 4 pt、间隔 0.024 秒，按压缩至 0.90 倍。
- B9 做了。冷读缩略图后台解码，从 8 pt 模糊淡清 0.34 秒。命中缓存直接显示。翻图松手 list，可连续拖动。
- B10 做了。复用复制成功触感。宽表按剩余可滚方向显示 12 pt 边缘遮罩。代码、公式随回答出现。
- D1 做了。输入按实测高度衔接 1–5 行，用 snappy。更长由字段内部滚动。
- D2 做了。待发照片、文件按稳定 ID 从 0.70 倍弹入，最多前八项，移除后列表补位。
- D3 做了。六根竖条只取麦克风 RMS，15 Hz、0.16／1，低电量半速。短句识别后缀 0.18 秒淡入，长句或手动输入直接用原生编辑器。
- D4 做了。通知从下方 8 pt 升起、6 pt 落下，snappy。建议换词只淡变 0.30 秒。
- D5 做了。输入框与指示器跟系统键盘导轨，记录末尾以输入区实测遮挡高度留白。送出时滚到实际内容末端，手指拖动立即接管。
