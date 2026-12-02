# KongWriter 技术架构

## 模块与依赖

| Swift 模块 | 职责 | 边界 |
| --- | --- | --- |
| WriterCore | Codable 文档、命令、事务、样式解析、版本迁移 | Foundation，独立于界面和排版 |
| WriterStorage | 文件身份、文档快照、恢复、原子保存 | 依赖 Core。保存策略同时约束界面和程序入口 |
| WriterEditor | AppKit NSTextView、投影、选区、IME、撤销桥接 | SwiftUI 承载外壳。负责应用可逆编辑命令 |
| WriterLayout | TextKit 2 测量适配、页构建、PDF 与预览共用版面 | 输入不可变文档快照，输出页和可诊断错误 |
| WriterFormats | OPC、WordprocessingML、RTF、TXT、Markdown 适配 | 导入和导出返回能力清单及诊断。独立测试 |
| WriterApp | 文档生命周期、窗口、菜单、大纲、检查器 | 组合各模块、显示进度及错误 |
| WriterIntegrations | Kong 应用交换、文献提供方、AI 请求 | 独立接口、用户触发、可撤销应用 |

以上是目标结构。当前代码仅实现技术探针。

## 文档数据模型

| 实体 | 关键字段及约束 |
| --- | --- |
| Document | id、schemaVersion、revision、语言、主题、各节有序引用 |
| Section | id、前导分页、纸张及边距、页码重启策略、正文块、页眉页脚引用 |
| Block | id、类型、styleID、段落属性、行内序列或表格行列。标题级别由语义样式给出 |
| Inline | text、marks、链接、注释引用、字段、行内媒体。脚注标记持稳定 noteID |
| Style | id、kind、baseStyleID、可覆写样式值。继承环视为校验错误 |
| Note | id、脚注或尾注、正文块、编号范围和标记风格。显示编号由布局计算 |
| Anchor | blockID、块内逻辑 UTF-16 偏移、向前或向后亲和。AppKit 交互处校验字素簇，编辑事务更新锚点 |
| Media | id、相对文件名、MIME、SHA-256、尺寸、替代文字。路径须解析在文档包内 |
| Comment、Revision | id、范围锚点、作者、时间、内容或操作，受文档事务更新 |
| Reference、Citation | 稳定条目 ID、作者、年份、出处、定位信息、引用样式，呈现文本可从源条目重建 |

建议原生格式为 .kongwriter 文档包。manifest.json 指向单个已提交快照和媒体索引。大项目采用独立章节对象，清单一次提交当前版本。文件名、ID 与媒体路径由应用生成。用同一打开文档会话的串行写入和预期修订号防止覆盖。跨进程同时编辑需检查原文件身份和 revision，冲突另存。旧版本逐级迁移，未来未知版本只读或拒绝打开，保留原件。设计初期用系统协调写入和安全副本验证，因此崩溃恢复必须实测。

## 编辑、分页与脚注

1. 读取或编辑文档快照，编辑器把块及字符信息投影到 AppKit。日志与撤销以文档操作为单位。中文输入法组合态中的临时字串由编辑器管理，提交后才变成持久事务。
2. TextKit 2 提供文字布局片段与行度量。连续编辑保留系统选择、输入法和辅助功能。AppKit 适配层只使用 TextKit 2 接口并检查运行时是否退回兼容模式。
3. 分页器从可断行边界和版式约束确定页首、页尾。先为待纳入行的脚注预留空间，再接纳该行，剩余注释跨页时使用确定的续排游标，必须单调前进。加上页眉页脚、段前段后、标题与下段同页、孤行约束。超长对象进入明确的拆分或诊断路径。
4. 版面缓存以文档修订、纸张、语言及字体环境为输入。文本改动从第一处影响页向后重排，直到下页状态收敛。PDF 与预览使用同一组页模型。页面位置不写入正文格式。

## DOCX 保存契约

读取 OPC 的内容类型与关系，解析正文、样式、编号、脚注等部件，明确控制支持范围。部件发现经关系进行，保留包路径语义。解析预算应限制部件数、展开字节与 XML 复杂度。禁止关系指向的网络资源自动访问。基础输出创建新的 DOCX，导出前报告会简化的特性。原件为只读来源，应用原生格式持有编辑状态。

每项导入状态区分可编辑、只保留、丢失、损坏和未知。原件覆盖是默认关闭的能力。将来仅在端到端兼容矩阵证明支持、未知特征为空、源身份及修改状态通过、用户明确确认的条件下才可启用。ZIP 级未知部件透传需要维护引用图和原始关系，正文重写后仅凭残存字节不能保证兼容。导出通过临时文件和独占创建或有效的显式替换提交，处理符号链接、硬链接以及不同大小写别名。

## 来源

- [Apple WWDC《Meet TextKit 2》](https://developer.apple.com/videos/play/wwdc2021/10061/)
- [Apple NSTextView](https://developer.apple.com/documentation/appkit/nstextview)
- [Microsoft WordprocessingML 文档结构](https://learn.microsoft.com/en-us/office/open-xml/word/structure-of-a-wordprocessingml-document)
- [ECMA-376 Office Open XML](https://ecma-international.org/publications-and-standards/standards/ecma-376/)
