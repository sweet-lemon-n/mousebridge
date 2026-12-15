# 键鼠桥 MouseBridge 0.1.0

自研的 macOS 局域网跨屏键鼠共享工具。MacBook 作为控制端，捕获键盘、触控板和鼠标；Mac mini 作为被控端，在本地注入事件。默认把指针推到 MacBook 屏幕的**右边缘**进入 Mac mini。

仓库：<https://github.com/sweet-lemon-n/mousebridge>

## 使用

- 进入 Mac mini：把指针推到 MacBook 屏幕右边缘。
- 返回 MacBook：在 Mac mini 上把指针推回左边缘，或在 MacBook 上按 `⌃⌥⌘M`。
- 菜单栏图标「键鼠桥」：查看连接状态、暂停/恢复共享、检查更新、设置、重新连接、退出。
- 「键鼠桥设置」窗口里也能检查更新、修改对端 IP / 端口 / 进入边缘 / 配对码。

## 权限

- MacBook（控制端）：**辅助功能 + 输入监控**，以及首次连接时允许的**本地网络**权限。
- Mac mini（被控端）：**辅助功能**。
- 权限改动后请退出并重新打开「键鼠桥」；如果仍然显示未授权，再在「系统设置 → 隐私与安全性」中确认一遍。
- 输入监控：`系统设置 → 隐私与安全性 → 输入监控`；辅助功能：`系统设置 → 隐私与安全性 → 辅助功能`。

## 从 GitHub 安装

把下面的命令分别在这两台 Mac 的终端里执行。`<配对码>` 换成同一串自定义字符串（不要留空），两台必须一致。

Mac mini（被控端）：

```bash
curl -fsSL https://raw.githubusercontent.com/sweet-lemon-n/mousebridge/main/install.sh | bash -s -- server 192.168.110.195 <配对码>
```

MacBook（控制端）：

```bash
curl -fsSL https://raw.githubusercontent.com/sweet-lemon-n/mousebridge/main/install.sh | bash -s -- client 192.168.110.185 <配对码>
```

第二个参数写另一台 Mac 的局域网 IP。安装脚本会：

1. 从 GitHub Releases 的 `latest` 下载 `MouseBridge.zip`；
2. 复制应用到 `/Applications/MouseBridge.app`；
3. 写入 `local.mousebridge` 配置域；
4. 安装用户级 LaunchAgent `~/Library/LaunchAgents/local.mousebridge.plist`，登录后自动在后台启动；
5. 打开「键鼠桥设置」窗口。

安装前如需自己构建（需要 Swift 工具链）：

```bash
./scripts/build_app.sh
ditto -c -k --keepParent dist/MouseBridge.app dist/MouseBridge.zip
```

## 更新

菜单栏「键鼠桥」→「检查更新…」，或设置窗口里的「检查更新…」：

1. 软件会读取 GitHub Releases 的 `latest` 发布；
2. 如果比当前版本新，弹出更新说明，由你点「下载并安装」确认；
3. 下载 zip、校验 SHA-256（发布资产带 digest 时）、解包并验证版本和代码签名；
4. 自动退出、替换 `/Applications/MouseBridge.app`，再重新启动。

本地构建用固定的本机签名身份 `MouseBridge Local Signing`，更新时保持同一签名身份，因此 macOS 的权限有机会保留；如果系统仍要求重新授权，按窗口里的「请求权限」提示操作即可。发布新版本只需改 `VERSION` 文件并创建一个 tag 为 `v<VERSION>` 的 GitHub Release。

## 配置

配置存放在 `defaults` 的 `local.mousebridge` 域，也可在「键鼠桥设置」窗口里修改：

- 本机角色：MacBook（控制端）/ Mac mini（被控端）
- 对端地址：Mac mini 的 IP；目前是 `192.168.110.185`
- 端口：`52888`（TCP）
- 进入边缘：右 / 左 / 顶 / 底（默认右）
- 配对码：两端一致；为空时不做认证

手动查看/修改：

```bash
defaults read local.mousebridge
defaults write local.mousebridge host -string 192.168.110.185
```

修改后从菜单栏点「立即重新连接」，或退出后重新打开应用。

## 当前版本范围与限制

- 支持同一局域网下的双向越界：MacBook 右边缘进入，Mac mini 左边缘返回；`⌃⌥⌘M` 强制返回。
- 支持键盘、修饰键、触控板相对移动、鼠标左右键、滚动和拖动。
- 暂不支持：跨屏拖放文件、触控板缩放手势、剪贴板同步、多显示器布局、加密传输。
- 仅针对 Apple Silicon（arm64）。编译时最低系统为 macOS 13。
- 属局域网可信网络工具，配对码是可选的第一道门禁；请勿在公共 Wi‑Fi 上开空配对码。

## 排错

- 状态显示「需要辅助功能 + 输入监控权限」或事件不生效：去权限设置确认两项均已打开，然后退出重开应用。
- 一直「等待 Mac mini」：确认 Mac mini 端已安装并启动，MacBook 设置的地址是 Mac mini 的当前 IP，且两台在同一局域网。
- 如果同时开着苹果「通用控制」，它的屏幕边缘逻辑可能和本工具冲突。建议先在 `系统设置 → 显示器 → 高级…` 里关闭「允许指针和键盘在附近任意 Mac 或 iPad 之间移动」。
- 查看进程日志：

```bash
tail -f /tmp/mousebridge.out.log /tmp/mousebridge.err.log
cat /tmp/mousebridge-update.log
```

调试版可设置 `MOUSEBRIDGE_DEBUG=1`，用 `--headless` 直接运行同一个可执行文件进行测试。
