# KongWriter 应用内更新

用户从「KongWriter → 检查更新」查看版本并选择「安装并重新启动」。Sparkle 在应用内部取得 ZIP、核验签名、安装替换并重启。应用不再提供手动下载或打开磁盘映像的更新流程。稳定频道读取默认更新，允许预发行版的频道还读取 `prerelease`。

## 签名与上线

1. 由项目维护人在受控的 Mac 上使用 Sparkle 的 `generate_keys` 创建长期更新密钥。私钥放在系统钥匙串或 CI 的密钥存储中，代码只使用公钥。遵循 Sparkle 的密钥保管与轮换指引。
2. 打包时设置 `KONGWRITER_SPARKLE_PUBLIC_KEY` 并运行 `bash Tools/package-macos.sh`。应用会固定使用 KongWriter 仓库的 `kongwriter-updates` 分支上的 `appcast.xml`，要求清单有签名，并在解压前校验下载签名。未配置公钥的开发包会显示更新源未配置。
3. 如果项目已配备 Developer ID 和 Apple 公证凭据，可同时设置 `KONGWRITER_SIGN_IDENTITY` 与 `KONGWRITER_NOTARY_PROFILE` 生成已公证的包。现有的临时签名预发行路径也可以使用长期 Sparkle EdDSA 签名保护更新。两种应用签名路径都需要实际安装验收。
4. 先将已构建的 ZIP 发布为对应 GitHub Release 的 `KongWriter-TAG-macos-arm64.zip` 资产。运行 `bash Tools/make-sparkle-feed.sh TAG KongWriter-TAG-macos-arm64.zip /path/to/new-appcast.xml`。脚本使用 Sparkle 工具校验清单及项目资产地址；CI 中可用 `KONGWRITER_SPARKLE_PRIVATE_KEY_FILE` 传入受控密钥文件。脚本生成当前版本的条目，维护并存的稳定频道和预发行频道时需要保留既有条目并重新签名整个清单。
5. 把已签名清单置于 `kongwriter-updates` 分支根目录。以已安装的旧版运行从发现更新到替换、重启、文稿恢复和检查最新版本的完整验收。验证失败时停止推广新清单。

首次从 alpha.4 迁移需要安装一个包含新更新组件且已配置公钥的版本。之后通过应用菜单原位安装更新。

[官方集成与签名说明](https://sparkle-project.org/documentation/) · [发布清单与签名](https://sparkle-project.org/documentation/publishing/)
