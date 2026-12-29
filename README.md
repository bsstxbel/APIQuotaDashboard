<div align="center">

# 余刻

**抬眼看余量，点开看去向。**

一款轻量简洁的 macOS 菜单栏应用，集中查看 AI 订阅额度、API 余额和积分。

<img src="Docs/menu.png" alt="浅色与深色菜单栏中的双周期圆弧、周额度和纯数字样式" width="540">

[**下载 Mac 版**](https://github.com/bsstxbel/APIQuotaDashboard/releases/latest)　·　[支持的平台](#支持的提供方)　·　[English](README_EN.md)

macOS 13+　·　Apple 芯片与 Intel　·　源码版本 **3.0.0（Build 49）**

</div>

## 留在菜单栏，少开几个网页

写代码时想知道这轮还能用多久，抬眼看一眼。彩色圆弧表示剩余比例，数字给出具体读数。支持双周期的平台可以同时显示周额度和 5 小时余量，喜欢简洁也可以只留数字。

- **常用的放在眼前。** 把一个平台固定到菜单栏，其他平台留在总览。按余量从低到高排序，最快见底的排在前面。
- **需要时再提醒。** 给不同额度单独设置低余量阈值和重置提醒。按当前趋势可能提前耗尽时，也能收到通知。
- **看清数据是否新鲜。** 总览标出更新时间、缓存和过期状态。平台健康页记录近期查询耗时及成功率。

## 哪天用得多，点一下就知道

<img src="Docs/usage.png" width="430" alt="用量历史示例，跨月热力图下方显示选中日期的逐小时用量和预计可用时间">

*界面使用模拟数据。*

打开「用量与提醒」，在左上角选平台。每列是一周，每格是一天，蓝色越深代表用得越多，灰色表示没有记录。点选一天可查看小时分布，也可以导出所选日期所在月份的 CSV。历史保留 30 天或 90 天。

菜单栏当前平台按刷新设置采样。打开总览、平台健康或用量页时，余刻也会刷新其他已启用的平台。列表只显示本次运行中成功读到可统计数据的本机平台。历史页省去 5 小时窗口，方便比较跨周趋势。

余额和余量按相邻读数的下降量估算。跨重置、容量变化或间隔超过一小时的部分不计入，离线期间可能漏记。百分比按百分点累计，跨周期合计可超过 100。Claude 和 OpenAI API 使用平台返回的 UTC 日报，只有每日合计。Gemini 提供控制台入口，通义千问展示模型限额，两者均无实际消耗数据可供绘图。

## 一次大任务之后，还能用多久？

点右下角的 **「预计可用」或问号**，就能看到本次判断的依据。

余刻将最近 15 分钟与此前的消耗速度对比，区分单次突增、持续加速和用量回落。遇到突增时，会在同一账户和指标下寻找用量、集中程度和时段相近的片段，看看当时接下来的半小时是继续高耗，还是很快恢复平稳。

找到至少 3 段可比记录才纳入历史对照，最多参考 9 段，采用中位数减小极端值的影响。连续观察不足 15 分钟、读数过期或样本太少时，界面会说明原因。预测供安排工作参考，实际额度以平台为准。

## 下载与安装

1. 从 [GitHub Releases](https://github.com/bsstxbel/APIQuotaDashboard/releases/latest) 下载对应版本的 ZIP，并核对该版本的校验值。
2. 解压后，将 `余刻.app` 拖入“应用程序”文件夹。
3. 启动应用，从菜单栏查看额度、切换提供方或打开设置。

安装包使用临时签名，未经 Apple 公证。若首次启动被拦截，请先核对下载来源和 SHA-256，再前往「系统设置 → 隐私与安全性」查看针对余刻的打开选项。升级旧版 API 额度看板前请先退出旧应用，原配置沿用。

## 支持的提供方

| 提供方 | 显示内容 | 凭证或依赖 |
| --- | --- | --- |
| DeepSeek | 可用余额、充值余额、赠送余额 | DeepSeek API Key，保存于 macOS 钥匙串 |
| 火山引擎 | Agent/Coding Plan 订阅余量、免费模型额度 | 已安装并登录 `arkcli` |
| Codex | 周额度与 5 小时额度 | 本机 Codex 登录状态 |
| Claude | 组织最近 7 天 API Token 用量 | 组织 Admin API Key，保存于 macOS 钥匙串 |
| Gemini | Google AI Studio Usage / Billing 官方入口 | Google AI Studio 登录 |
| Kimi | 可用余额、现金余额、代金券余额 | Moonshot API Key，保存于 macOS 钥匙串 |
| 通义千问 | 各模型请求与 Token 限额 | DashScope API Key 与 Workspace ID |
| 豆包个人订阅 | 5 小时与近 7 天剩余百分比 | 本机已登录豆包客户端 |
| 智谱 GLM | Token/次数资源包剩余、适用范围、到期时间与账户余额 | Chrome 已登录智谱 BigModel |
| MiniMax | Token Plan 与套餐剩余 | Token Plan Key，保存于 macOS 钥匙串 |
| OpenAI API | 最近 30 天组织成本 | 组织 Admin API Key，保存于 macOS 钥匙串 |
| OpenRouter | 已购额度、累计用量、剩余额度 | Management Key，保存于 macOS 钥匙串 |
| 硅基流动 | 总余额、充值余额、赠送余额 | 硅基流动 API Key，保存于 macOS 钥匙串 |
| Antigravity | 模型配额、5 小时与周额度、重置时间 | 本机运行中的 Antigravity 客户端或 agy 语言服务 |
| WorkBuddy | 账户积分剩余量、总量、本期已用与积分包明细 | 本机已登录的 WorkBuddy 桌面客户端会话 |
| Qoder | 订阅额度与加量包剩余积分、续期日期、套餐类型 | 本机已登录的 Qoder 桌面客户端会话；首次需钥匙串授权 |

不同平台的“余额”“用量”和“订阅额度”口径并不相同。本应用按各平台当前可用的官方接口或本机登录状态展示信息，不会把个人会员额度与开放平台 API 额度混为一谈。

## 使用方法

1. 启动应用后，点击 macOS 菜单栏中的额度文字或图标，再选择“设置…”。
2. 在“账号管理”页配置需要使用的提供方：
   - DeepSeek：填写账号名称和 API Key，然后点击“保存并切换”。
   - 火山引擎：先安装并登录 `arkcli`，再刷新列表并选择 Profile。
   - Codex：先在本机完成 Codex 登录，应用会直接使用已有登录状态。
   - 豆包：先登录本机豆包客户端；首次刷新时按 macOS 提示允许读取本机登录会话。
   - 智谱 GLM：先在 Chrome 登录 `open.bigmodel.cn`；首次刷新时按 macOS 提示允许读取 Chrome Safe Storage。普通 API Key 不能查询账户资源包。
   - Kimi、通义千问、MiniMax、Claude、OpenAI API、OpenRouter、硅基流动：填写对应凭证并点击“保存凭证”；通义千问还需要 Workspace ID。
   - Antigravity、WorkBuddy：先登录对应桌面客户端，应用会复用本机登录状态只读查询，不需要填写任何密钥。
   - Qoder：先登录本机 Qoder 客户端；首次刷新时 macOS 会请求访问「Qoder CN App Safe Storage」钥匙串条目，请核对请求来源后决定是否授权。软件只解密客户端自存的会话来取回访问令牌，不会保存凭证。
   - Gemini：点击“打开 Google AI Studio”，登录后选择“我已登录，加入显示提供方”。
3. 在“提供方”页勾选需要出现在“切换提供方”菜单中的项目，然后点击“保存显示项目”。
4. 回到菜单栏菜单，通过“切换提供方”查看不同平台，使用“立即刷新”或“自动刷新时间”控制更新频率。

“通用设置”页还可以设置登录启动、系统或手动代理、图标外观和自定义刷新间隔。若要调整菜单栏位置，请按住 Command（⌘）拖动额度文字；位置由 macOS 记忆。

## 从源码构建

### 环境要求

- macOS 13.0+
- Xcode 26（发布包需要编译 Icon Composer 图标）
- Swift 5.9 或更高版本

### 构建与测试

```bash
swift test
swift build -c release
```

SwiftPM 生成的可执行文件位于 `.build/release/APIQuotaDashboard`。GitHub Release 中提供的是已经组装为 macOS App Bundle 的安装包。

在独立克隆的仓库内，分发包输出到 `dist/02_发布版本/当前版本`。运行 `bash Scripts/release.sh` 从 Info.plist 读取版本，测试、构建、签名并校验 ZIP，归档旧包并更新本地说明。使用 `--sync` 同步版本信息，使用 `--check` 只读检查。

## 配置与安全

- `config.example.json` 是不含密钥的配置示例。
- `config.live.*.json`、`.build` 和本地缓存均已被 Git 忽略。
- DeepSeek、Claude、Kimi、通义千问、MiniMax、OpenAI API、OpenRouter 和硅基流动的密钥通过 macOS 钥匙串保存。
- 火山引擎依赖本机 `arkcli` 的登录状态；Codex 读取本机已有的登录凭证。
- 豆包和智谱 GLM 仅在本机读取对应登录会话，并分别只向 `www.doubao.com` 与 `open.bigmodel.cn` 的官方额度接口发送请求；会话不会写入配置或日志。
- 本仓库不包含真实 API Key、登录令牌或个人会话记录。

公开发布前仍建议自行审阅网络请求、凭证权限和第三方平台条款。第三方接口发生变化时，查询结果可能暂时不可用。

## 免责声明

本项目与 DeepSeek、火山引擎、豆包、智谱 AI、OpenAI、Anthropic、Google、Moonshot AI、阿里云、MiniMax、Antigravity、WorkBuddy 或 Qoder 无隶属或背书关系。所有产品名与商标归其各自权利人所有。
