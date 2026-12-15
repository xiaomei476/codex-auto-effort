# Codex 自动思考档

让 Windows 版 Codex 在同一轮任务中按工具结果调整思考强度。模型保持不变，你手动选择的档位是下限。

例如，你选了 `low`，Codex 运行 `npm test` 失败，自动升到 `high`。只跑一次 `git diff --check` 仍会保持高档。等原目录的测试重跑通过，其他失败项也都解决后，才回到 `low`。

[切档规则](source/local-install/openai-effort.mjs) · [单元测试](source/local-install/tests/openai-effort.test.mjs) · [右侧换肤面板与实拍](source/dreamskin-panel/) · [上游换肤提案 #507](https://github.com/Fei-Away/Codex-Dream-Skin/issues/507)

## 在 Windows 上启用

**使用独立 OpenAI 启动器。** 原生 Codex 入口默认不启用自动切档。当前启动器仍依赖 [Dream Skin Windows 引擎](https://github.com/Fei-Away/Codex-Dream-Skin/blob/main/docs/install-windows.md)，无需单独安装换肤面板或启用原生监视器。

1. 准备官方 Codex 桌面端、兼容引擎、Node.js 24 和系统 .NET Framework C# 编译器。
2. 在仓库根目录打开 PowerShell，将示例路径换成引擎所在的产品目录。先预览安装计划。

~~~powershell
$env:DREAMSKIN_PRODUCT_ROOT = 'C:\Tools\CodexDreamSkin'
./source/local-install/Install-DesktopComponents.ps1 -Mode OpenAI -Plan
~~~

3. 确认路径后，保存工作并退出已有的 Codex 窗口。已有原版窗口时，启动器可能只将它切到前台。在同一 PowerShell 窗口运行以下命令安装并启动。

~~~powershell
./source/local-install/Install-DesktopComponents.ps1 -Mode OpenAI
./source/local-install/Start-ParallelDesktop.ps1 -Mode OpenAI
~~~

启动器使用本机回环端口 9337。可在产品目录的 `work/parallel-desktops/OpenAI/` 查看本次启动的 `effort-*.jsonl` 切档记录。遇到不兼容的后端时保留原档。详见[桌面组件说明](source/local-install/README.md#codex-openai)。

## 只测试切档规则

在仓库根目录运行以下命令，不会启动 Codex。它验证规则逻辑，无法确认当前窗口是否已加载自动切档后端。

~~~powershell
node --test ./source/local-install/tests/openai-effort.test.mjs
~~~

## 实测与致谢

感谢 [miuuyy 的 Astra-Ares](https://github.com/miuuyy/Astra-Ares) 公开自适应推理强度的实验实现。本项目参考了它在任务中调整推理强度的思路，在 Windows 端使用本地规则判档。

| 验证项 | Astra-Ares | 本项目 Windows 独立 OpenAI 启动器 |
| --- | --- | --- |
| 同一任务中动态切档 | ✅ 作者文档说明 | ✅ 同一轮实测 low → high → low |

Windows 测试使用两个固定的只读工具，在同一 turnId 下观察到两次配置更新。该结果仅验证切档链路，未测量日常使用的节省比例。原生 Codex 入口默认不启用此功能，换肤面板也不依赖它。

## 其他组件

- [Dream Skin 右侧换肤面板](source/dreamskin-panel/)提供安装、截图和可选监视器说明。监视器可能关闭并重启窗口，启用前请保存工作。
- [Magpie 备用桌面](source/local-install/README.md#codex-magpie)沿用原有入口，需单独配置。
- 可用 `node ./source/dreamskin-panel/verify.mjs` 和 `py -3 -B ./source/local-install/tests/test-sidebar-project-sync.py` 检查面板及侧栏同步逻辑。

项目基于 [Codex Dream Skin](https://github.com/Fei-Away/Codex-Dream-Skin)，保留[上游 MIT 许可](LICENSE)。
