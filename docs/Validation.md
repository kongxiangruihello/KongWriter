# KongWriter 核心技术验证记录

首次验证基线：2026-12-02。实验代码与产品代码使用不同入口。

## DOCX 读写

在 Linux 上用 Python 3 与 python-docx 1.2.0 实际运行以下验证。四项基础测试全部通过。Pandoc 3.1.11.1 独立互操作的两项测试也通过。

| 验证 | 实际覆盖 |
| --- | --- |
| 语义往返 | 中文标题、组合字符、生僻字、空段、空格、粗体、两个脚注。重新读入后编辑正文再导出复核 |
| 外部互操作 | 导入 Pandoc 生成的 DOCX，读取中文标题、粗体和两个脚注。Pandoc 反向读取探针输出并识别标题、粗体和脚注 |
| 包结构 | ZIP CRC、脚注部件的内容类型与关系、正文的两个脚注 ID 与脚注条目一致 |
| 故障 | 正文引用缺失的脚注时报告错误 |
| 原件保护 | 对源路径和符号链接的写入请求被拒绝，原文件 SHA-256 一致。新路径可导出并重开 |

```bash
python3 -m pip install python-docx==1.2.0
python3 -m unittest discover -s Tests -v
```

样本由探针生成。实验验证的是 DOCX 中脚注部件与正文引用的映射，以及独占保存基本流程。Swift 格式适配、Word/Pages 对照、未知内容诊断、尾注及其他高级对象需继续验证。探针只应处理测试数据。

## TextKit 2 与分页

```bash
swift build
swift run KongWriterProbe
```

探针面向 macOS 15+。用独立 TextKit 2 布局栈测量中文、西文、组合字符与生僻字样本，并检查 AppKit 编辑视图持有 TextKit 2 布局管理器。将真实行高交给分页逻辑，用合成脚注高度验证锚点所在行可以随脚注预留空间移到下一页，检查布局行计数和脚注归属。

当前提交的探针涵盖最小规则，脚注绘制、长注跨页、多脚注的同页分配、空段的实际页表现及中文输入法需另有样本与运行证据。GitHub Actions 设定 macOS 15、26 两套环境，以该提交的实际日志为运行依据。

基线提交 `9d75288` 已在 macOS 15 的推送检查成功编译和运行 TextKit 2 探针，DOCX 测试在本地和 CI 均通过。macOS 26 状态以运行界面为准。[GitHub Actions 基线运行](https://github.com/kongxiangruihello/KongWriter/actions/runs/46856809460)

## 原生编辑器开发版

开发版采用 SwiftUI DocumentGroup 和 AppKit TextKit 2，使用 RTF 快照验证原生窗口、文本编辑、格式命令和持久化。作为工程原型，它尚未使用设计中的原生包格式以及正式的 DOCX 和分页适配器。冒烟测试从 AppKit 编辑视图生成真实富文本，序列化后解码对照 Unicode 与粗体标记。日常新建、菜单操作和输入法另有人工清单。

- 从 Finder 打开 ZIP 或挂载 DMG，启动并新建文件。
- 输入包含中文标点、生僻字和组合字符的两段正文，选择一段应用粗体和斜体。
- 查找、撤销、重做，保存为 RTF，关闭后从 Finder 重开并核对文字与格式。
- 用中文输入法键入组词，切换候选、回车提交，再用快捷键撤销，检查组合态。
- 若在干净 Mac 上验证分发，记录 Gatekeeper 与签名、公证状态。

## 核心门槛

M1 收尾至少保存两套 macOS 环境、编译版本、操作系统架构和探针结果。另需在桌面 Word 打开导出样本，用同一份外部生成的短篇中文稿填写文字、标题、注释编号、页边距和保真状态对照表。对超长脚注、输入组合态、保存中断和原件保护进行专项测试，再将对外安装包标为正式发布候选。每次记录提交、样本来源和哈希、运行命令、实际结果及待解决项。

## 技术来源

- [Apple NSTextLayoutManager](https://developer.apple.com/documentation/appkit/nstextlayoutmanager)
- [Apple Meet TextKit 2](https://developer.apple.com/videos/play/wwdc2021/10061/)
- [Microsoft WordprocessingML 文档结构](https://learn.microsoft.com/en-us/office/open-xml/word/structure-of-a-wordprocessingml-document)
- [GitHub 托管运行器标签](https://docs.github.com/en/actions/how-tos/write-workflows/choose-where-workflows-run/choose-the-runner-for-a-job)
