# Codex 自动思考档

让 Windows 版 Codex 在同一轮任务中按工具结果调整思考强度。模型保持不变，你手动选择的档位是下限。

例如，你选了 `low`，Codex 运行 `npm test` 失败，自动升到 `high`。只跑一次 `git diff --check` 仍会保持高档。等原目录的测试重跑通过，其他失败项也都解决后，才回到 `low`。

[切档规则](source/local-install/openai-effort.mjs) · [单元测试](source/local-install/tests/openai-effort.test.mjs)

## 在 Windows 上启用

准备官方 Codex 桌面版（OpenAI.Codex）、PowerShell 7、Node.js 24 和系统 .NET Framework C# 编译器。在仓库根目录运行以下命令预览路径并构建本地后端。

~~~powershell
./source/local-install/Install-OpenAIEffort.ps1 -Plan
pwsh -NoProfile -File ./source/local-install/Install-OpenAIEffort.ps1
~~~

保存工作并完全退出 Codex 桌面端，再运行独立启动脚本。检测到原窗口仍在运行时，脚本会提示退出，不会强行关闭窗口。

~~~powershell
./source/local-install/Start-OpenAIEffort.ps1
~~~

只有通过此脚本启动的新进程会加载自动切档。退出后用原来的快捷方式启动即可恢复默认行为。移动仓库、更换 Node.js 路径或更新切档脚本后，请重新构建。

在仓库的 `work/adaptive-effort/effort-*.jsonl` 查看最近一次启动记录。`routing-ready` 表示切档通道就绪，`effort-update` 且状态为 `applied` 表示此次调整已生效，`native-fallback` 表示使用原生后端。日志含会话标识，请勿公开上传。

当前仅对支持动态调整的 GPT-6 系列 astra、sol、terra、luna 型号启用规则。手动选择 high 或 ultra 时保持原档。

## 测试切档规则

~~~powershell
node --test ./source/local-install/tests/openai-effort.test.mjs
~~~

## 实测与致谢

感谢 [miuuyy 的 Astra-Ares](https://github.com/miuuyy/Astra-Ares) 公开自适应推理强度的实验实现。本项目参考了它在任务中调整推理强度的思路，在 Windows 端使用本地规则判档。

| 验证项 | Astra-Ares | 本项目 Windows 独立 OpenAI 启动器 |
| --- | --- | --- |
| 同一任务中动态切档 | ✅ 作者文档说明 | ✅ 同一轮实测 low → high → low |

[本地集成测试](source/local-install/tests/openai-effort.integration.mjs)使用官方 app-server、模拟模型响应和三个只读工具调用。在同一轮任务的四次请求中，有效思考档依次为 low、high、high、low。测试验证了后端切档，未测量日常使用的节省比例。

[MIT 许可与原始版权声明](LICENSE)
