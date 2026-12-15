# Codex Dream Skin 扩展

给 Windows 版 Codex 换壁纸、调透明度、切社区主题。可在聊天侧栏或本机浏览器操作。

## 原生 Codex 模式

新版面板的实时换肤需要原生窗口和后台监视器。支持托盘唤回、登录自启、重复窗口处理和多屏缩放。原生入口使用官方默认后端，自动思考档仅适用于下方独立的 OpenAI 启动器。

1. 将仓库的 `source` 放在产品目录下，确认有 `Data/engine/scripts/common-windows.ps1`、`Data/engine/scripts/injector.mjs` 和 `Dependencies/Node/node.exe`。原生监视器使用产品目录下的 Data。仅安装面板不能代替引擎。
2. 保存正在编辑的内容，关闭现有 Codex 窗口。监视器会关闭重复的商店窗口，必要时用独立配置重启。它在本机使用调试端口 9336，请勿转发此端口。
3. 在产品目录运行以下命令。先预览，再按需启用。启用会注册登录和定期重启任务 `CodexDreamSkinNativeWatcher`。启动 Codex 后按下方说明打开面板。

~~~powershell
./source/local-install/Set-NativeWatcherAutostart.ps1 -Mode Enable -Plan
./source/local-install/Set-NativeWatcherAutostart.ps1 -Mode Enable
# 取消自启并停止监视器时使用
# ./source/local-install/Set-NativeWatcherAutostart.ps1 -Mode Disable
~~~

[引擎补丁](source/engine.patch) 包含社区主题应用修复和侧栏悬停预览调整，基于开发版本 f8f68d8。仅供维护者在兼容引擎源码根目录用 `git apply --check <补丁路径>` 检查，通过后再用 `git apply <补丁路径>` 并重新部署引擎。遇到冲突请保留现有引擎。

## 组件

| 组件 | 源码 | 用途 |
| --- | --- | --- |
| Codex OpenAI | [桌面启动和自动思考档](source/local-install/README.md#codex-openai) | 以官方 Codex 账号启动并应用主题 |
| Codex Magpie | [备用桌面和本地目录](source/local-install/README.md#codex-magpie) | 通过单独的本机 Magpie 配置启动备用桌面 |
| Dream Skin 网页面板 | [面板源码](source/dreamskin-panel/) | 在 Codex 聊天侧栏或本机浏览器切换主题、背景和透明度 |

## 网页面板

本机面板窄栏实拍，聊天侧栏与浏览器共用同一套界面。

![Dream Skin 已保存主题与透明度设置](source/dreamskin-panel/panel.jpg)

1. 先按 [Dream Skin Windows 安装说明](https://github.com/Fei-Away/Codex-Dream-Skin/blob/main/docs/install-windows.md)安装兼容的引擎。将 DREAMSKIN_PRODUCT_ROOT 设为你的产品目录。目录下默认用 Data/engine/scripts。已有独立状态目录时，再设 DREAMSKIN_STATE_ROOT。
2. 安装 Node.js 24。在仓库根目录添加本地插件市场，然后安装换肤面板。
3. 打开 Codex 聊天右侧标签页，选择 Dream Skin 换肤。

~~~powershell
$env:DREAMSKIN_PRODUCT_ROOT = 'C:\Tools\CodexDreamSkin'
codex plugin marketplace add .
codex plugin add dreamskin-panel@dreamskin-panel-local
~~~

也可以从仓库根目录运行 node ./source/dreamskin-panel/panel-server.mjs，在浏览器打开 [本机面板](http://127.0.0.1:9339/)。关闭终端即可停止面板。进程可用 DREAMSKIN_PANEL_PORT 改用另一个回环端口。

## 自动思考档与致谢

感谢 [miuuyy 的 Astra-Ares](https://github.com/miuuyy/Astra-Ares) 公开自适应推理强度的实验实现。本项目参考了它在任务中调整推理强度的思路，在 Windows 端使用本地规则判档。

| 验证项 | Astra-Ares | 本项目 Windows 独立 OpenAI 启动器 |
| --- | --- | --- |
| 同一任务中动态切档 | ✅ 作者文档说明 | ✅ 同一轮实测 low → high → low |

Windows 测试使用两个固定的只读工具，在同一 turnId 下观察到两次配置更新。该结果仅验证切档链路，未测量日常使用的节省比例。原生 Codex 入口默认不启用此功能，换肤面板也不依赖它。

## 验证

~~~powershell
node ./source/dreamskin-panel/verify.mjs
node --test ./source/local-install/tests/openai-effort.test.mjs
py -3 -B ./source/local-install/tests/test-sidebar-project-sync.py
~~~

这些检查覆盖面板入口、进程配置和侧栏同步逻辑。实际换肤和双桌面显示需要在装有 Codex 与 Dream Skin 的 Windows 会话里另行验证。

项目基于 [Codex Dream Skin](https://github.com/Fei-Away/Codex-Dream-Skin)，保留上游 MIT 许可。源代码之外的主题、凭据、会话、构建文件和机器专用配置由本地安装维护。
