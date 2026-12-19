# Antigravity HTTP/2 心跳保活控制台（Windows 托盘 + 轻量 UI 版）

> 解决 Google Antigravity 在模型长思考或工具参数静默生成期间，因 HTTP/1.1 连接空闲触发代理节点约 30~60 秒超时被掐断（`EOF` 断流）的问题。在保留原版单文件零依赖保活脚本的基础上，新增 **Windows 系统托盘静默常驻、原生 WPF 多配色控制台、桌面一键快捷启动与插件 Sidecar 状态总览**。

---

## 原作者与致谢

- **原作者**：B站UP主 **这可是bbt啊**
- **原视频教程**：https://www.bilibili.com/video/BV1BjCMz1ESk/
- **参考上游仓库**：[ysjhkmj/Antigravity-H2-KeepAlive](https://github.com/ysjhkmj/Antigravity-H2-KeepAlive)

本项目的核心协议排查思路、二进制诊断脚本（[`check_antigravity_http2.py`](check_antigravity_http2.py)）与 Windows 单文件 HTTP/2 保活代理核心（[`Antigravity_H2_KeepAlive.cmd`](Antigravity_H2_KeepAlive.cmd)）源自原作者 **这可是bbt啊**，README 结构与技术说明参考了 [ysjhkmj/Antigravity-H2-KeepAlive](https://github.com/ysjhkmj/Antigravity-H2-KeepAlive)。

在此基础上，本仓库针对 **Windows 桌面日常体验与多插件协同** 补充了以下增强：
1. **无黑框系统托盘后台常驻 + 一键桌面/开始菜单快捷方式**（复用 Antigravity 官方图标，`wscript.exe` 静默拉起）。
2. **原生 WPF 轻量控制面板**（零额外 Edge/Chromium 进程，支持 5 套柔和配色实时切换：`晴空浅白` / `晨光暖杏` / `浅雾青瓷` / `丁香浅紫` / `深夜石板`）。
3. **实时遥测与参数可视化**：`PING` 心跳延迟与实时波形、活跃流/请求/重连统计、上游代理 TCP 连通测试、心跳间隔/端口/开机自启设置及实时日志过滤。
4. **插件与 Sidecar 管理页**：以只读安全模式扫描 `~/.gemini/config/plugins/`，展示插件清单、Skills/MCP/Rules、Sidecar 在线状态、日志与目录直达，支持 `Wallpaper Prism` 官方 CLI 一键修复 Canary（`reset-canary` / `wake`）及 `Agy Powertools` 代理冲突自检。
5. **CDP 插件协同兼容**：拉起 Antigravity 时自动附带 `--remote-debugging-port=0`，并将默认 `HTTP/2 PING` 心跳间隔调整为 **10 秒**，适配 `Wallpaper Prism` 与 `Powertools` 等依赖调试端口的扩展。
6. **可选上游环境代理同步（免 TUN 辅助）**：在「概览与启动」页提供「同步注入上游代理环境变量」开关，仅在检测到已启用的 HTTP 上游代理且 TCP 连通时为宿主进程注入 `HTTP_PROXY`/`HTTPS_PROXY`（不填 `18765`，保留 `localhost,127.0.0.1,::1` 直连），帮助部分不读取 Windows 系统代理的插件或 OAuth 隧道免 TUN 出站；TUN / 直连模式自动跳过。

---

## 问题现象与原因

在使用 Google Antigravity 进行复杂编码或长思考时：

1. **强制降级 HTTP/1.1**：Antigravity 底层 `language_server` 对 CloudCode/CCPA 客户端剥离了 HTTP/2 ALPN（`stripHTTP2NextProto` / `newCloudCodeTransport`），仅使用 HTTP/1.1。
2. **缺少空闲心跳**：模型长思考或流式响应静默超过约 30 秒时，TCP 链路无字节交互，容易被机场/中转节点判定为空闲死连接并发送 FIN/EOF 掐断（界面表现为 `Unknown: There was a network issue connecting to the server` 等断流报错）。

---

## 工作原理

本地在 `127.0.0.1`（默认端口 `18765`）启动轻量级网关代理：

1. **定向升级 HTTP/1.1 → HTTP/2**：仅对 CloudCode / Gemini API 白名单域名（`daily-cloudcode-pa.googleapis.com`、`generativelanguage.googleapis.com`、`cloudcode-pa.googleapis.com`）执行本地自签 CA 协议升级，上游复用 HTTP/2 连接池。
2. **每 10 秒发送标准 HTTP/2 PING 帧**：持续保活上游连接（结合底层 Socket 真实收发字节检测、`20 秒` 超时容错与连续 2 次无响应再重连策略，同时对大上下文上传增加背压与 `1 MiB` 流控窗口，避免高负载上传拥塞期间误杀健康对话流；空闲 10 分钟无流自动释放），跨过代理节点 30~60 秒超时阈值。
3. **非目标流量纯 TCP 透传**：浏览器、终端及系统其余流量直接走纯隧道透传，不解包、不拦截。
4. **不污染系统根证书库**：首次启动在 `%LOCALAPPDATA%\AntigravityH2KeepAlive\certs` 生成本地 CA，仅通过 `AGY_LLM_GATEWAY_PROXY_URL`、`AGY_LLM_GATEWAY_CA_CERT`、`AGY_CA_CERT` 环境变量定向注入由脚本启动的 Antigravity 进程。

---

## 仓库文件说明

| 文件 | 说明 |
| :--- | :--- |
| [`Antigravity_H2_KeepAlive_托盘版.vbs`](Antigravity_H2_KeepAlive_托盘版.vbs) | **日常推荐入口（无黑框）**：后台启动托盘保活代理并自动拉起 Antigravity；若已运行则智能唤起 Antigravity 或控制台面板 |
| [`打开控制面板.vbs`](打开控制面板.vbs) | **直接打开面板入口（无黑框）**：打开控制台窗口查看监控/日志/插件状态，不会重启当前正在运行的 Antigravity |
| [`Antigravity_H2_KeepAlive.cmd`](Antigravity_H2_KeepAlive.cmd) | 核心单文件零依赖代理（可独立双击或命令行 `--test` / `--help` 使用；内置 Node 优先，自动回退 Antigravity Electron） |
| [`tray/keepalive-tray.ps1`](tray/keepalive-tray.ps1) | Windows 托盘与原生 WPF 控制面板主逻辑（支持单实例唤醒、旧代理实时监控接管、开机自启、快捷方式生成） |
| [`tray/panel.xaml`](tray/panel.xaml) | 控制面板 WPF 界面定义（5 套动态配色资源 + 概览/插件/日志三标签页） |
| [`tray/run-keepalive-node.cjs`](tray/run-keepalive-node.cjs) | 后台 Node 运行包装器（日志轮转 + `--state-file` 实时遥测快照导出） |
| [`tray/plugins-inspect.mjs`](tray/plugins-inspect.mjs) | 只读插件与 Sidecar 运行时探测脚本（不修改 `~/.gemini/config/config.json`） |
| [`check_antigravity_http2.py`](check_antigravity_http2.py) | Windows 协议与超时检查脚本（静态分析 `language_server.exe` + 可选 `--network` 75 秒断流探针） |

---

## 快速使用指南

### 1. 托盘控制面板模式（推荐）

1. 双击 [`打开控制面板.vbs`](打开控制面板.vbs)，在「概览与启动」页点击 **「更新桌面/开始菜单快捷方式」**，会在桌面与开始菜单生成 `Antigravity (H2 KeepAlive)` 快捷方式。
2. 日常直接点击桌面快捷方式启动 Antigravity（会自动带 `--remote-debugging-port=0` 与保活网关参数，关闭控制台窗口仅最小化到托盘）。
3. **注意事项**：若使用第三方插件自带的“独立代理 / 免 TUN 自动重启”功能，建议关闭插件侧的重复代理接管，避免与本工具的 `18765` 端口和环境变量注入发生冲突。

### 2. 命令行与自检（`--test`）

```bat
:: 运行内置三项连通性与 40 秒 PING 保活自检
Antigravity_H2_KeepAlive.cmd --test

:: 仅启动代理不拉起客户端，并自定义端口/心跳间隔
Antigravity_H2_KeepAlive.cmd --no-launch --port 18765 --ping 10 --upstream http://127.0.0.1:7897

:: 查看全部参数说明
Antigravity_H2_KeepAlive.cmd --help
```

### 3. 二进制与网络探针诊断（可选）

```bash
pip install pefile capstone
python check_antigravity_http2.py --exe "你的路径\Antigravity\resources\bin\language_server.exe"
python -u check_antigravity_http2.py --exe "你的路径\Antigravity\resources\bin\language_server.exe" --network
```

---

## 安全与边界说明

- 代理仅监听本地 `127.0.0.1`，不向局域网或公网暴露端口。
- 控制台内的插件管理功能严守只读安全边界，**不会擅自改写 `~/.gemini/config/config.json`**；插件总开关请仍在 Antigravity IDE 的 Customizations 页面操作。
