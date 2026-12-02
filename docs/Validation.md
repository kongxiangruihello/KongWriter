# KongWriter 核心技术验证记录

首次验证基线：2026-12-02。实验代码与产品代码使用不同入口。

## DOCX 读写

在 Linux 上用 Python 3 与 python-docx 1.2.0 实际运行以下验证。四项全部通过。

| 验证 | 实际覆盖 |
| --- | --- |
| 语义往返 | 中文标题、组合字符、生僻字、空段、空格、粗体、两个脚注。重新读入后编辑正文再导出复核 |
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

## 核心门槛

M1 收尾至少保存两套 macOS 环境、编译版本、操作系统架构和探针结果。另需在桌面 Word 打开导出样本，用同一份外部生成的短篇中文稿填写文字、标题、注释编号、页边距和保真状态对照表。对超长脚注、输入组合态、保存中断和原件保护进行专项测试，再开始对外可运行版本迭代。每次记录提交、样本来源和哈希、运行命令、实际结果及待解决项。

## 技术来源

- [Apple NSTextLayoutManager](https://developer.apple.com/documentation/appkit/nstextlayoutmanager)
- [Apple Meet TextKit 2](https://developer.apple.com/videos/play/wwdc2021/10061/)
- [Microsoft WordprocessingML 文档结构](https://learn.microsoft.com/en-us/office/open-xml/word/structure-of-a-wordprocessingml-document)
- [GitHub 托管运行器标签](https://docs.github.com/en/actions/how-tos/write-workflows/choose-where-workflows-run/choose-the-runner-for-a-job)
