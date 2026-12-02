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

本项目目前处于核心技术验证阶段。探针的运行命令见技术验证文档。

## 原生编辑器开发版

在 macOS 15 及以上、装有 Swift 6 工具链的环境运行：

```bash
swift run KongWriter
swift run KongWriter --smoke-test
bash Tools/package-macos.sh
```

原型使用 RTF，通过文件菜单新建、打开和保存，提供查找、粗体、斜体和系统文本编辑。DOCX、脚注和分页仍通过独立探针验证。打包脚本输出开发用 DMG、ZIP 和 SHA256SUMS。
