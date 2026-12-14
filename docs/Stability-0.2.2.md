# 0.2.2 长稿与多窗口测试说明

## 性能相关行为

- 原生稿的搜索在独立的 Swift actor 中按章节执行，取消旧请求时检查任务状态。每个窗口最多缓存前 64 章的小结果集，每章最多 2,000 条。此限制仅针对缓存，不截断查询结果。修改正文、切换范围或重排章节后，替换操作要先核对查询和章节快照版本。
- 大纲只在当前章节正文变化或重新打开面板后计算。编辑时等待约 240 毫秒再刷新。在等待期间禁用旧标题的跳转。最近编辑信息与光标位置约每 500 毫秒合并一次，关闭和更新前也会保存。
- 原生稿的分章预览复用最多 64 章、合计至多 16 MiB 的 PDF 数据。缓存只在当前窗口内使用。脚注内容、编号或编号策略变化会使整组缓存失效。标题、段落样式、正文、起始页码、页边距和页眉页脚按章核对。连续排版的文稿仍按全稿分页。导出另行排版。
- Word 正文修改按原文前缀、插入值和后缀核对，避免为了检查输入范围创建一份替换后的完整正文。输入法提交范围与预计不一致时，重新定位实际改变的字符区间。

## 自动回归

在 macOS 15 或 26 上，从仓库根目录执行下列命令。Word 交换测试需要 python-docx 1.2.0 和 Pandoc。

~~~bash
swift build
swift run KongWriter --smoke-test
python3 -m Tools.validate_swift_word "$(swift build --show-bin-path)/KongWriter"
python3 -m Tools.validate_recovery "$(swift build --show-bin-path)/KongWriter"
python3 -m Tools.validate_endurance "$(swift build --show-bin-path)/KongWriter" 30
~~~

- 用 100 万个汉字的单章原生文稿编码、解码并核对全文。向文本存储层插入 120 次生僻字，记录修改、字数更新和章节快照用时的第 95 百分位。该计时不含键盘事件、输入法、窗口绘制、自动保存和屏幕刷新。
- 另用含 10,000 条脚注的 DOCX 检查导入导出。在小型 DOCX 上执行 10,000 次格式变更，其中每十次写入磁盘并重开一次，共 1,000 次。各项压力测试使用独立样本。
- 将局部重排结果和完整重排结果对照，检查页数、正文、章节标题、脚注和页边距变化。另检查跨页长脚注、正文上标与目录跳转。
- 使用同一个程序进程反复创建 50 个不显示在屏幕上的 AppKit 窗口，每个窗口承载独立的 TextKit 2 编辑器。执行输入、原生稿编解码、内容核对和关窗，通过弱引用验证编辑器已释放，并用 ps 采样常驻内存。此测试不包含 50 个同时显示的完整 SwiftUI 窗口、iCloud 同步或整机休眠。

## 8 小时连续运行

在接电并保持唤醒的 Mac 上使用以下命令。常规自动检查只执行以上短循环，不能据此断言 8 小时运行无泄漏。长测还需要结合活动监视器或 Instruments 比较预热后的常驻内存、峰值和关窗后的回落情况。

~~~bash
swift build -c release
caffeinate -i python3 -m Tools.validate_endurance "$(swift build -c release --show-bin-path)/KongWriter" 28800
~~~

如需回退，保存文稿并退出应用，再安装 [0.2.1](https://github.com/kongxiangruihello/KongWriter/releases/tag/v0.2.1)。两个版本共用原生稿和恢复记录格式。
