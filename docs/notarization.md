# 拾步的 macOS 公证流程

此流程供持有发行证书的维护者使用。普通用户构建和试用拾步无需 Apple 开发者会员。

1. 在 [Apple 开发者账号](https://developer.apple.com/account/) 中确认你所在团队的会员资格。按 [Apple 的 Developer ID 指南](https://developer.apple.com/help/account/certificates/create-developer-id-certificates/) 准备 Developer ID Application 证书及其配对私钥。用下方命令确认有可供签名的身份。

        security find-identity -v -p codesigning

2. 在自己的 Mac 终端中运行以下命令，按 Apple 工具的提示完成验证。凭据保存在本机钥匙串里。不要把密码、私钥或 API 密钥放到代码仓库。

        xcrun notarytool store-credentials StepTape

3. 在项目根目录运行测试，然后提交公证。第二条命令会把已签名应用的压缩包发送给 Apple。

        make test test-cli
        make notarize

如果有多个有效的发行证书，可以为本次命令设置 DEVELOPER_ID_SHA1，值为第一步对应证书的 40 位指纹。如果已有其他钥匙串配置，可通过 NOTARY_PROFILE 指定名称。

脚本在 build 目录下单独制作发行副本，为命令行工具和主应用分别启用强化运行时与安全时间戳。只在 Apple 返回 Accepted 后才附加公证票据。以脚本正常结束且打印出校验值的 ZIP 作为发行文件。普通 make 构建的应用仍为临时签名。

公证返回非通过状态时，请查看本次工作目录中的 result.plist。可以用提交编号查询 [Apple 公证日志](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)。

    xcrun notarytool log 提交编号 --keychain-profile StepTape
