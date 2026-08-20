---
name: mcu-git-workflow
description: 单片机和嵌入式项目的 Git 分支工作流，包括任务分支自动决策、外设与设备型号命名、固件验证和版本提交。
---

# 单片机 Git 工作流

本技能用于 STM32、ESP32、51 单片机、其他 MCU、嵌入式驱动和固件项目。它补充通用 `git-workflow` 的 Git 操作规则，专门处理单片机项目的分支选择、设备适配和硬件验证。

## 默认分支模型

单片机项目默认采用轻量 GitHub Flow：

```text
main
├── feature/uart-dma
├── feature/motor/stepper-driver
├── feature/motor/zhangdatou-stepper-adapter
├── fix/i2c-timeout
├── release/v1.0.0
└── hotfix/v1.0.1
```

- `main` 始终保持可编译、可烧录或可交付。
- 新增外设驱动、通信协议、应用功能和设备接入使用 `feature/`。
- 普通缺陷修复使用 `fix/`。
- 仅优化运行速度、内存或功耗使用 `perf/`。
- 不改变外部行为的内部结构调整使用 `refactor/`。
- 已发布固件的紧急问题使用 `hotfix/`，完成后合并回 `main`。
- 发布候选版本使用 `release/`，完成编译、烧录和验证后合并或标记到 `main`。
- 默认不建立长期存在的 `develop` 分支，除非项目规模或团队协作明确需要。
- 任务分支应短期存在，完成验证并合并后及时清理。

## 何时启用

当用户请求涉及以下内容时启用本技能：

- 单片机、嵌入式、固件、Bootloader 或 RTOS 项目。
- MCU 外设、传感器、电机、通信模块或具体硬件型号的接入。
- 功能开发、功能优化、驱动修复、版本发布或硬件验证。
- 为某个品牌、型号或硬件变体创建 Git 分支。

通用的提交、合并、变基、冲突、推送和已发布历史修改规则继续遵循 `git-workflow`。当两个技能同时适用时，本技能只覆盖 MCU 专属的分支和验证决策，不改变通用技能的授权边界。

## 自动选择或创建任务分支

用户要求修改项目时，按以下顺序执行：

1. 先执行 `git status --short --branch`，确认当前分支和工作区状态。
2. 用户明确指定分支时，优先使用用户指定的分支。
3. 当前分支已经与任务类型和任务内容匹配时，继续使用当前分支。
4. 当前分支不匹配时，只有在工作区干净的情况下，才从本地 `main` 创建并切换到任务分支。
5. 存在未提交修改时，不得静默丢弃、覆盖或 stash；应先完成、提交、由用户处理，或报告阻塞原因。
6. `main` 不存在、无法安全切换或基础状态不明确时，暂停自动创建并向用户说明，不擅自猜测分支来源。

分支决策优先级为：

```text
用户明确指定的分支 > 当前匹配的任务分支 > 自动创建的任务分支
```

自动创建分支默认从本地 `main` 开始，不自动执行 `fetch`、`pull` 或其他远端同步。由 Codex 创建的分支默认使用 `codex/` 前缀；如果用户或仓库已经明确采用 `feature/` 等前缀，则遵循用户和仓库约定。

## 任务类型与分支名称

默认分支格式为：

```text
codex/<类型>/<领域>/<对象或型号>-<具体改动>
```

类型映射如下：

| 任务内容 | 分支类型 | 示例 |
|---|---|---|
| 新功能或功能增强 | `feature/` | `codex/feature/uart-dma` |
| 普通缺陷修复 | `fix/` | `codex/fix/i2c-timeout` |
| 性能、内存或功耗优化 | `perf/` | `codex/perf/motor-control` |
| 内部结构调整 | `refactor/` | `codex/refactor/motor-interface` |
| 测试或硬件验证 | `test/` | `codex/test/stepper-driver` |
| 发布准备 | `release/` | `codex/release/v1.0.0` |
| 已发布版本紧急修复 | `hotfix/` | `codex/hotfix/v1.0.1` |
| 实验性验证 | `experiment/` 或 `poc/` | `codex/experiment/new-sensor` |

分支名使用小写 ASCII、连字符分隔和简短主题。分支名称应同时表达设备范围和本次改动，不只使用一个宽泛的设备名称。

## 品牌、型号与通用设备的区分

通用能力和品牌或型号适配应使用不同的分支名称：

```text
codex/feature/motor/stepper-driver
codex/feature/motor/zhangdatou-stepper-adapter
codex/feature/motor/zhangdatou-stepper-control
codex/feature/motor/zhangdatou-42hs34-stepper-driver
```

- 通用步进电机驱动、脉冲输出和方向控制使用 `stepper` 或 `stepper-driver`。
- 针对张大头电机的专用适配使用 `zhangdatou`。
- 已知具体型号时优先使用型号，例如 `zhangdatou-42hs34`。
- 品牌或型号差异，例如时序、电气参数、限位方式和初始化配置，放在 `adapter` 分支。
- 上层运动控制、速度规划或应用逻辑使用 `control` 等功能后缀。
- 品牌名称默认转换为简短 ASCII 标识，例如“张大头”使用 `zhangdatou`；用户或仓库已有缩写时遵循既有约定。

如果品牌适配依赖尚未合并的通用驱动分支，可以暂时从通用分支继续开发；通用分支合并后，再整理合并关系。不要把多个品牌或型号的独立适配混在一个长期分支中，除非它们确实共享同一套实现。

## 单片机验证与提交

完成一版代码后：

1. 根据项目工具链执行编译、静态检查和适用的自动化测试。
2. 条件允许时执行烧录、串口验证、仿真或硬件在环测试，并记录关键结果。
3. 验证失败时停止提交，报告失败命令和原因。
4. 只暂存本次相关文件，避免把构建产物、临时文件、密钥或其他无关修改加入提交。
5. 自动提交完成的代码版本，格式必须为 `类型: 中文具体内容`。

提交示例：

```text
feat: 实现张大头步进电机驱动
fix: 修复步进电机丢步问题
perf: 降低步进电机控制中断占用
refactor: 抽象通用步进电机驱动接口
test: 增加步进电机限位测试
```

提交类型使用通用 `git-workflow` 已定义的分类：`feat`、`fix`、`docs`、`style`、`refactor`、`test`、`chore`、`perf`、`ci`、`revert`。提交内容使用中文并具体描述变更，避免使用“更新”“修复了一些东西”等模糊表述。

## 主分支和远端边界

- `main` 通常只接受已经验证的代码。用户明确要求直接在 `main` 修改时，先提示主分支风险，再按用户要求执行。
- 代码完成后自动暂存和提交，但不自动推送。
- 未经用户明确要求，不执行 `git push`、强制推送、远端发布或自动创建 Pull Request。
- 用户明确要求推送时，继续遵循 `git-workflow` 中的远端名称、所有分支、所有标签、upstream 设置和状态核验规则。
- 修改已经推送的提交时，先说明 `git commit --amend` 会重写历史，并优先建议新提交或 `git revert`。
