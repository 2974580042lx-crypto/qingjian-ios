# Sermo 1.48.1 · 动效验收

基线 \`a63168c\`，三批增量提交。秒数是应用弹簧的 response，原生 zoom、菜单和键盘由 iOS 定时。真机验收重点是首发、手势中断与键盘。通用参数在 \`Views/Motion.swift\`，常用时长／阻尼为 pressDown 0.16／0.94、pressUp 0.19／0.86、snappy 0.34／0.90、lively 0.40／0.84、gentle 0.42／0.94、list 0.38／0.90、fade 0.30／1。

## 第一批　聊天入口、工作反馈、外观

主要文件为 ContentView、Motion、KeyboardChatLayout、WelcomeView、ReasoningView、StreamActivityView、PhotoStackView、HTMLPreviewSheet、AgentTimelineSheet、ToolViews、SavedFileViews、DeliverableCardView、AppTheme、QingJianApp、AppStore、FileTools 和 WebtoonComic。静态样式也覆盖侧栏、项目、设置与学习页面。各提交的 \`git show --stat\` 可查完整文件名。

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
