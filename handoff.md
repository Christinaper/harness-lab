# Handoff:动手学 Harness(Python + DeepSeek V4)

> 更新于 2026-11-02。新窗口里附上本文件和最新的 `harness.py`,说"按 handoff 继续"。
> 上一版 handoff 停在第 1 步,已作废。

## 1. 目标与方法

通过**亲手写一个最小 agent harness**来理解 harness,而不是先读论文或啃大型产品源码。
用户觉得 harness 概念抽象、无从下手;成熟系统是几十个机制叠加,新手分不清骨架和补丁。
做法:每次只加一个机制,由真实运行中暴露的问题逼出来,再对照业界叫法。

## 2. 用户与偏好

- 用中文交流。Python 和 TypeScript 都在练习,当前用 **Python**;之后可用 TS 重写一遍作为第二轮。
- 用 DeepSeek V4 API(便宜)。
- **明确要求:多解释 harness 的机制概念**,不要只给代码修复。他把前面的工作感受成"补 bug + 测模型",希望看到概念。
- 环境:WSL2 Ubuntu(Python 3.12.3),项目在 `~/projects/harness-lab`(Windows 侧路径 `\\wsl$\Ubuntu\home\saki\projects\harness-lab`),独立 `.venv`,尽量不碰全局。
- 版本管理:项目已 `git init`,打算先本地提交(每步一个 commit + tag `step-N`),之后可能推到 GitHub(账号 github.com/Christinaper,建议私有仓库)。**是否已提交未确认。**
- 用户粘贴的输出里的 `...` 是用户自己省略的。

## 3. 项目文件

```
harness-lab/
├── harness.py          # 当前第 5 步版本
├── requirements.txt
├── .env                # DEEPSEEK_API_KEY(已在 .gitignore)
├── .gitignore          # .venv/ .env sandbox/ logs/ __pycache__/ *:Zone.Identifier
├── logs/               # 每次运行一个 run-*.jsonl(完整记录)
└── sandbox/            # 让 agent 工作的目录;只是名字,不是真沙箱
```

运行:`cd sandbox && python ../harness.py "任务"`(先 `source ../.venv/bin/activate`,并 `set -a; source ../.env; set +a`)。

## 4. harness.py 现状(累计五步)

只有一个 `bash` 工具,基于 OpenAI SDK 调 DeepSeek,`thinking` 已关闭。

| 步骤 | 机制 | 要点 |
|---|---|---|
| 1 | agent 循环 | 模型回复 → 有 tool_calls 就执行 → 结果以 role=tool 放回 messages → 再来一轮;没有工具调用即结束;`MAX_STEPS=20` |
| 2 | 权限层 | 每条命令执行前 y/n/a 确认;被拒绝以 `denied: ...` 作为工具结果回传;子进程环境不含 `DEEPSEEK_API_KEY` |
| 3 | 记录层 | `logs/*.jsonl` 记录完整输出;结束时 harness 自己打印"实际执行了哪些命令",与模型总结对照 |
| 4 | 健壮性 | 工具出错一律变观察而不崩溃(输出 `errors="replace"`、非法工具参数、超时);**先记后做**;超时杀整个进程组并保留部分输出;显式用 `/bin/bash`(默认 sh 在 Ubuntu 是 dash) |
| 5 | 上下文管理 | 每轮打印 token 用量并累计;工具输出超过 `MAX_OUTPUT`(默认 8000 字符,环境变量 `HARNESS_MAX_OUTPUT` 可覆盖)只保留头尾各一半,完整输出仍在日志;超时和输出上限写进工具描述 |

测试方式:交付前用假客户端(假 OpenAI 对象)测过逻辑,**但没有对真实 API 之外的东西做其它验证**;用户在真实 API 上跑过第 1–5 步的主要路径。

## 5. 已在真实 API 上验证的事实

- 模型名 `deepseek-v4-flash` 有效;OpenAI 兼容接口 `https://api.deepseek.com`。
- API 返回的 `usage` 里有 `prompt_tokens` / `completion_tokens`。
- 关闭思考模式(`extra_body={"thinking": {"type": "disabled"}}`)后,工具循环正常。
- 截断机制生效:`seq 1 20000` 输出 108901 字符,回传给模型 8054 字符(8000 + 54 字符说明)。

## 6. 实验记录与发现

**模型行为(把模型当作不可预测的使用者来观察):**
- 能根据报错自我调整(超时后建议分段 sleep;被拒后换更简单的命令);能读懂并遵守 `denied`。
- 同一个任务两次行为不同:一次拒绝创建占位文件,一次创建了;**最终总结曾与实际动作不一致**(说"没有创建文件",实际用 printf 创建了;说"全盘搜索",实际只搜了一个目录)。
- 任务解决不了时,探索范围越来越大(读父目录、`.env`、git 历史、harness 自己的源码和日志、`find /` 扫进 `/mnt/c`)。
- 会重新解释任务(要求"打印 1 到 20 万",它改成写文件再 tail)。
- 每次运行从零开始,不记得上次做过什么(上次建的 `not_exist.py` 它以为是原本就有的)。

**harness 暴露的缺陷(都已修):** 模型越出 `sandbox/`、API key 可经 `env` 读到、屏幕所见不等于模型所见、半个汉字导致 UnicodeDecodeError 崩溃、崩溃时漏记命令、超时只杀 shell 不杀子进程、`shell=True` 实际是 dash。

**A/B 实验(同一任务 `seq 1 20000`,开/关截断):**

| | 截断(8000) | 不截断 |
|---|---|---|
| 第 1 轮输入 tokens | 393 | 394 |
| 第 2 轮输入 tokens | 4538 | 59452 |
| 累计输入 / 输出 tokens | 4931 / 115 | 59846 / 74 |
| 回答 | 20000(正确,并如实说明中间被截断) | 20000(正确) |

结论:第 2 轮输入相差约 13 倍;两种做法答案都对,因为问题只需要结尾——**这个实验只显示成本差,没有显示信息损失**。模型描述"结尾从 19700 多开始"并不准确(尾部实际从约 19334 开始)。

## 7. 概念地图

循环:`messages → 模型 → (最终回答 | 请求工具) → ①参数检查 ②权限闸门 ③先记日志 ④执行 ⑤截断 ⑥再记日志 → 结果放回 messages`。模型只负责"根据历史决定下一步",其余全是 harness。

- 权限层:模型输出是不可信输入,边界由确定性代码守;"被拒"也是给模型的观察。
- 记录层:模型的总结是叙述,harness 的日志才是证据。
- 健壮性:工具出错是观察不是崩溃;先记后做;进程组;环境与描述一致。
- 上下文管理:上下文是稀缺资源;每轮都重发整个历史,所以大输出会在之后每一轮重复付费;工具描述也是给模型的提示词。
- 对应首轮结论中"不可约简的部分":工具执行、状态持久化、权限与沙箱、可观测性。
- **"sandbox"只是目录名**:没有文件系统边界(能读 `../.env`、写 `/tmp`、扫 `/mnt/c`)、不限制联网;"确认"是请求许可,真沙箱(bwrap/Landlock、容器)是即使放行错了伤害也有上限,两层互补。

## 8. 未做 / 已知缺口

- 历史压缩(对话变长怎么办)
- 交互式会话(现在跑完一次就结束,模型向用户提问时无法回答)
- 思考模式(需要在工具循环里回传 `reasoning_content`,否则 400)
- 真正的沙箱;`.env` 文件目前仍可被读到;日志是普通文件,模型理论上也能碰
- 验证闭环(让它跑测试,而不是自己说"完成了")
- 子 agent / 编排
- 跨运行的状态持久化(进度文件等)

## 9. 建议的下一步

1. (可选,5 分钟)**信息损失实验**:截断不是白拿的。用随机数据,问中间某一行:
   ```bash
   python ../harness.py "运行 python3 -c 'import random; random.seed(7); [print(random.randint(1,10**9)) for _ in range(20000)]',不要用重定向、head、tail,然后告诉我第 10000 行的数字"
   ```
   标准答案用 `python3 -c '(同上)' | sed -n 10000p` 自己算。观察模型是按说明文字改用 `sed -n`,还是直接编一个数。
2. 历史压缩 → 交互式会话 → 思考模式 → 真沙箱 → 验证闭环 → 子 agent。
3. 之后再读论文当"地图":Anthropic《Effective harnesses for long-running agents》;Wavestone 对 11 个编码 harness 的源码研究(arXiv:2609.00006);《The Empire, Long Divided, Must Unite》(arXiv:2608.23953)。读代码顺序:Mini-SWE-Agent → Pi 的循环 → 把 Claude Code / Codex CLI 当用户来用。

## 10. 给新窗口里 Claude 的指引

- 用中文。**每个机制按"现象 → 问题在模型还是 harness → 概念 → 业界叫法"来讲**,多解释概念,不要只给修复。
- 一次只加一个机制;先问用户实际跑出了什么,再决定下一步。
- 代码交付前先用假客户端测试,并明确说明哪些没有对真实 API 实测;给用户的代码用文件交付,小改动才用 diff。
- 区分"模型的叙述"和"harness 的记录";引用模型说的话时要核对。
- 涉及 DeepSeek 模型名、价格、参数时,先核对官方文档(`api-docs.deepseek.com`),不要凭记忆。
- 安全:`run_bash` 仍无文件系统边界,只在一次性目录里跑;提醒别把 `.env`、`logs/` 提交进 git。

## 11. 注意事项

- 对比各 harness 的资料多来自第三方分析和二手转述;Claude Code 闭源,内部细节主要来自社区对泄露源码映射的分析;DSH 在论文里读得较浅,分析基于 v0.1.1-rc.2。
- 独立基准结果互有胜负且口径不同,不要据此给 harness 排名。