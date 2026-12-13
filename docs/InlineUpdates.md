# KongWriter 应用内更新

从「KongWriter → 软件更新…」或文稿工具栏的「更多 → 软件更新…」打开同一个窗口。打开时自动检查所选渠道，也可手动检查、切换渠道或调整自动更新设置。发现新版本后选择「查看并安装…」进入安装确认流程。Sparkle 在应用内部取得 ZIP、核验签名、安装替换并重启。应用不再提供手动下载或打开磁盘映像的更新流程。稳定频道读取默认更新，允许预发行版的频道还读取 `prerelease`。

## 签名与上线

1. 由项目维护人在受控的 Mac 上使用 Sparkle 的 `generate_keys` 创建长期更新密钥。私钥放在系统钥匙串或 CI 的密钥存储中，代码只使用公钥。遵循 Sparkle 的密钥保管与轮换指引。
2. 打包时设置 `KONGWRITER_SPARKLE_PUBLIC_KEY` 并运行 `bash Tools/package-macos.sh`。应用会固定使用 KongWriter 仓库的 `kongwriter-updates` 分支上的 `appcast.xml`，要求清单有签名，并在解压前校验下载签名。未配置公钥的开发包会显示更新源未配置。
3. 如果项目已配备 Developer ID 和 Apple 公证凭据，可同时设置 `KONGWRITER_SIGN_IDENTITY` 与 `KONGWRITER_NOTARY_PROFILE` 生成已公证的包。现有的临时签名预发行路径也可以使用长期 Sparkle EdDSA 签名保护更新。两种应用签名路径都需要实际安装验收。
4. 先将已构建的 ZIP 发布为对应 GitHub Release 的 `KongWriter-TAG-macos-arm64.zip` 资产。运行 `bash Tools/make-sparkle-feed.sh TAG KongWriter-TAG-macos-arm64.zip /path/to/new-appcast.xml`。脚本使用 Sparkle 工具校验清单及项目资产地址；CI 中可用 `KONGWRITER_SPARKLE_PRIVATE_KEY_FILE` 传入受控密钥文件。脚本生成当前版本的条目，维护并存的稳定频道和预发行频道时需要保留既有条目并重新签名整个清单。
5. 把已签名清单置于 `kongwriter-updates` 分支根目录。以已安装的旧版运行从发现更新到替换、重启、文稿恢复和检查最新版本的完整验收。验证失败时停止推广新清单。

首次从 alpha.4 迁移需要安装一个包含新更新组件且已配置公钥的版本。之后通过应用菜单原位安装更新。

[官方集成与签名说明](https://sparkle-project.org/documentation/) · [发布清单与签名](https://sparkle-project.org/documentation/publishing/)

## 个人用户部署

仓库维护者可在自己的 Mac 上运行 `bash Tools/configure-personal-update-key.sh`。脚本要求本机 GitHub CLI 已登录并有 KongWriter 仓库 Secrets 权限。它把密钥保存在 macOS 钥匙串，并将临时导出交给 GitHub Actions 密钥存储。请保留钥匙串备份，避免把私钥写到普通文件或聊天中。

密钥就绪后，在 Actions 的「Publish signed personal KongWriter update」先选择 alpha.5。该流程先跑双平台与安装回归，再发布签名安装包和更新清单。安装一次 alpha.5 后，运行同一流程选择 alpha.6。alpha.6 要求 alpha.5 已公开且原更新清单能被同一长期密钥验签。随后用 alpha.5 的「检查更新」完成应用内安装与重启。

未登记长期密钥时，生产发布在打包前停止。GitHub CI 的本机回环测试使用临时密钥和一次性应用副本，实际测试篡改拒绝、旧版保留、自动替换与重启，并由升级后的 App 读取升级前的两份真实检查点。发布服务到个人 Mac 的完整升级、目录不可写及桌面 Microsoft Word 仍需真机验收。
