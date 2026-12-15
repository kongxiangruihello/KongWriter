# KongWriter

面向 macOS 15 及以上的原生文字处理与学术写作软件。首个开发周期以稳定编辑、文件安全和可验证的 DOCX 交换为优先。

| 项目资料 | 内容 |
| --- | --- |
| [PRD](docs/PRD.md) | 使用场景、功能优先级与验收标准 |
| [架构](docs/Architecture.md) | Swift 模块、数据模型和保存契约 |
| [技术验证](docs/Validation.md) | 探针、测试证据与进入产品开发的条件 |
| [路线图](docs/Roadmap.md) | v0.1.0 里程碑、待办与发布门槛 |
| [技术决策](docs/decisions/0001-editor-and-docx.md) | TextKit 2、分页与 DOCX 兼容策略 |
| [版本历史](CHANGELOG.md) | 开发进度与版本记录 |

## 0.3.3 编辑与分页同步预览

在 DOCX 预览窗口点「同步编辑」，即可一边改稿一边查看页面。双击预览正文、表格文字或脚注返回编辑位置。导出 PDF 会包含未保存的修改。

- [功能和兼容范围](.github/releases/v0.3.3.md)
- [回退版本 0.3.2](https://github.com/kongxiangruihello/KongWriter/releases/tag/v0.3.2)

## 0.3.2 复杂文档分页预览

改善学术稿件的表格续排、行内与浮动图片、脚注编排和中文网格。原格式编辑仍按文档中的稳定标识定位脚注。

- [功能和兼容范围](.github/releases/v0.3.2.md)
- [回退版本 0.3.1](https://github.com/kongxiangruihello/KongWriter/releases/tag/v0.3.1)

## 0.3.1 论文分栏与总页数

打开 DOCX 的分页预览，可以查看通栏标题下的双栏正文、手动分栏和页底脚注。页眉页脚中的当前页、总页数、本节页数会按此次预览重新计算。

- [分栏与页数域的适用范围](.github/releases/v0.3.1.md)
- [上一版 0.3.0 安装包](https://github.com/kongxiangruihello/KongWriter/releases/tag/v0.3.0)

## 0.3.0 Word 分页预览

打开 DOCX 原格式文档，在分页预览中查看中文标点、分节、表格、图文环绕和按页变化的页脚。编辑时仍使用原文的字符位置。简单表格按列显示，超高行等复杂结构可能退回为连续文字。学术稿件交付前，建议用接收方的 Word 环境核对关键分页。

- [改进与兼容范围](.github/releases/v0.3.0.md)
- [上一版 0.2.3 安装包](https://github.com/kongxiangruihello/KongWriter/releases/tag/v0.2.3)

## 0.2.3 保存与恢复中心

打开首页「恢复中心」，按名称查找历史副本和检查点，选择记录后点击「与旧版对照…」或「恢复为副本…」。对照需有同一文稿的同格式旧记录。若遇到同步冲突提示，先另存本地副本，核对云端和本机文件后再决定采用哪一份。

- [保留策略、校验范围与回退注意事项](docs/Stability-0.2.3.md)
- [上一版 0.2.2 安装包](https://github.com/kongxiangruihello/KongWriter/releases/tag/v0.2.2)

## 0.2.2 长文与多窗口编辑

- 查找工作按窗口在后台执行，停止输入后刷新大纲和命中结果。改动章节后需等新结果出现再替换。
- 原生稿带有目录、分节页码、章节版面或按章编号的脚注时，可复用未变章节的分页结果。普通连续排版保留全文重排，Word 预览不共用这项缓存。
- [自动检查和长时间运行方法](docs/Stability-0.2.2.md) · [保留的 0.2.1 安装包](https://github.com/kongxiangruihello/KongWriter/releases/tag/v0.2.1)

## 0.2.1 文稿保护与 Word 编辑

- 检查点列表在后台读取。首次打开旧记录时需要建立索引，之后会检查原记录和差异日志的文件状态。索引缺失或损坏时可以重建，恢复正文不依赖索引。
- 恢复预览最多显示 12,000 个字符，另存使用完整内容。检查点每次暂停输入 600 毫秒后安排完整写入。连续输入时，程序约每 2 秒安排恢复写入，约每 10 秒安排完整写入。磁盘和编码负载会影响实际间隔。
- 若需回退，请保存文稿、退出应用并重新安装 [0.2.0](https://github.com/kongxiangruihello/KongWriter/releases/tag/v0.2.0)。两个版本共用文稿和检查点格式。

- 直接编辑 DOCX 时，Return 拆分段落，Shift + Return 插入段内换行。普通段落可以合并或跨段替换。分节、受保护域、修订和部分复杂对象会限制编辑范围。含复杂对象的版式请在 Word 中复核。
- 首页「恢复历史」支持另存 Word、原生稿和源文件历史。原生文稿另有「恢复检查点」。恢复时请选择新文件名。异常退出提示只说明上一次会话可能没有正常结束。
- 旧版原生稿仍沿用 RTF 章节与 JSON 数据格式。恢复记录保存在本机，建议为重要文稿另做备份。
- [0.2.0 的验证基线与限制](docs/Stability-0.2.0.md)。

## 原生编辑器开发版

在 macOS 15 及以上、装有 Swift 6 工具链的环境运行：

```bash
swift run KongWriter
swift run KongWriter --smoke-test
bash Tools/package-macos.sh
```

打包脚本输出开发用 DMG、ZIP 和 SHA256SUMS。
