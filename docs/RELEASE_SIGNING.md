# iRing 签名与 Apple 公证指南

iRing 目前需要 **辅助功能权限** 来控制窗口切换与分屏。macOS 会通过应用的代码签名哈希来识别应用身份：

- 如果使用 Ad-hoc 签名（`codesign --sign -`），每次重编都会生成新哈希，系统可能要求重新授权辅助功能，对外分发时用户首次打开也会遇到 Gatekeeper 拦截。
- 本指南提供两种配置方式：本地开发免反复授权（方案 A）与对外正式公证分发（方案 B）。

---

## 方案 A：本地开发固定签名证书（免费，约 1 分钟）

配置后，每次运行 `./Scripts/build_app.sh` 都会自动使用同一张本地证书签名，不再因重编丢失本地辅助功能权限。

1. 打开系统应用 **钥匙串访问（Keychain Access）**。
2. 顶部菜单选择 **钥匙串访问 -> 证书助理 -> 创建证书...**。
3. 填写以下信息：
   - **名称**：`iRing Dev`（必须完全一致）
   - **身份类型**：`自签名根证书`
   - **证书类型**：`代码签名`
4. 点击 **创建**（建议创建在「登录」钥匙串中）。
5. 回到终端验证证书是否就绪：
   ```bash
   security find-identity -v -p codesigning
   ```
   看到 `"iRing Dev"` 后，直接运行 `./Scripts/build_app.sh` 即可自动命中该证书。

---

## 方案 B：Apple Developer ID 签名与公证（对外正式分发）

拥有 Apple Developer Program 账号后，按以下 3 步完成一次配置，之后每次发版即可一键完成 Hardened Runtime 签名、`notarytool` 公证与 `stapler` 装订。

### 1. 安装 Developer ID Application 证书
在 Apple Developer 后台生成并下载 **Developer ID Application** 证书（`.cer`），双击导入「登录」钥匙串后验证：
```bash
security find-identity -v -p codesigning
```
确认输出包含 `"Developer ID Application: 你的名字或团队 (TEAM_ID)"`。

### 2. 保存公证凭据到钥匙串
在 [account.apple.com](https://account.apple.com) 为你的 Apple ID 生成一个 **App 专用密码**，执行一次：
```bash
xcrun notarytool store-credentials "iRing-Notary" \
  --apple-id "your@apple.id" \
  --team-id "YOUR_TEAM_ID" \
  --password "xxxx-xxxx-xxxx-xxxx"
```

### 3. 一键构建、签名、公证并发布
```bash
NOTARY_PROFILE="iRing-Notary" ./Scripts/release.sh --notarize --publish
```

> 也支持直接传入环境变量 `SIGN_IDENTITY`（或 `DEVELOPER_ID_APPLICATION`），以及免 Profile 凭据 `APPLE_ID` / `APPLE_TEAM_ID` / `APPLE_APP_PASSWORD`。
> 通过公证的 `.dmg` 与 `.zip` 安装包会自动在 Release 说明中移除 `xattr -cr` 终端绕过步骤。
