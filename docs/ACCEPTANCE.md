# 十二月赛验收与生态对照

[赛事官网](https://moonbitlang.github.io/Hackathon2026/)已切换十二月场次。线上申报要求包含八项、一页 Markdown、三个完整场景、公开 GitHub 仓库及至少 10 个有效提交。公开日期以赛事通知为准。 [报名表](https://bxup9uklfcb.feishu.cn/share/base/form/shrcnWUMlgpbwHaXgzV7HmNhNhg) · [赛事章程](https://bxup9uklfcb.feishu.cn/wiki/Dx4Bwd6D1i3GfHkajQCcF7SznEd)

## 同生态项目逐项对照

在 2026-12-02 对 Mooncakes 的 EBML、Matroska 与 WebM 进行检索。以下比较依据对应模块的公开入口和当前版本。

| 项目 | 对应功能 | MoonEBML 的独立交付和证据 |
| --- | --- | --- |
| `Mr-Houjie/mbt-filetype@0.2.2` | 用 `ebml_doctype` 辅助判断文件类型，返回检测证据。 | 一个 DocType 注册一套规则，扫描返回每个元素的路径、偏移、有效范围与类型。观测示例使用媒体规范之外的独立 DocType，支持反向按偏移定位。 |
| `milkbobo/ffmpeg-moonbit@0.5.0` 和 `OrisGo/mbaudio@0.0.1` | Matroska 等媒体容器的解复用或音频解码导出，返回媒体包和样本。 | 读取共享的 EBML 信封和部分媒体结构。编辑返回具体等长字节区间与 CRC 更新证据，交叉检查 ffprobe 读到新标题、流信息不变、实际差异均在声明范围内。 |
| `0717lee/moonav1@0.2.5` | 将 IVF、MP4、WebM 输入解复用并解码为图像像素。 | 输出通用结构事件或重组后的 EBML 字节，示例将未解码的 6 GiB 采集块留在外部来源，按偏移取回尾字节。 |
| `Milky2018/xml@0.6.1` | 通用 XML 事件、解析和命名空间。 | 复用其 XML 解析。项目实现 EBML 路径、类型、默认值与约束的解释，并把约束接到二进制写入、核验和编辑。 |

[mbt-filetype API](https://mooncakes.io/docs/Mr-Houjie/mbt-filetype) · [ffmpeg-moonbit](https://mooncakes.io/docs/milkbobo/ffmpeg-moonbit) · [mbaudio](https://mooncakes.io/docs/OrisGo/mbaudio) · [MoonAV1](https://mooncakes.io/docs/0717lee/moonav1) · [xml-mbt](https://mooncakes.io/docs/Milky2018/xml)

前期复盘提出两项证据要求。申报中把最终规范目标和首版现状并列，每个缺项都有对应验收方式。遇到同生态共有的文件解析，逐一核对同样输入时的输出、功能调用和可复现的独立工作。选择 EBML 的同时，排除了已有同类读写库的标准 MIDI 和设备树方向。 [CAIMEOX/midi](https://mooncakes.io/docs/CAIMEOX/midi) · [dtbscope](https://mooncakes.io/docs/noweizongqing/dtbscope)

## 五轮本地维护

| 轮次 | 实作与检查 |
| --- | --- |
| 1. 模式与格式 | 加入 RFC XML 模式导入，编译作用域、默认值、长度与数值范围。测试写后验证和严格、部分两种导入。 |
| 2. 编辑完整性 | 补 CRC 保护的等长编辑，在内外层重新计算并检查前置旧字节。实际 MKV 修改后由 ffprobe 读取标题并通过 6 处 CRC。 |
| 3. 大文件写出 | 使用借用范围生成逻辑 6 GiB 文档。结构索引读取 0 个采集字节，尾查询读取 1 个字节。小样本逐块输出与内存编码逐字节相同。 |
| 4. 回归与外部互操作 | 加入日期、枚举和全前缀截断测试，以及深度、元素数、CRC 工作量的容量检查。FFmpeg 的流式 WebM、普通 MKV、编辑结果全部通过独立验证。 |
| 5. 分发与验收 | 执行严格格式与检查、多个目标的运行测试，生成可解包的 MoonBit 模块并由独立 Wasm 工程实际消费。CI 已配置。 |

## 本地核验状态

- `moon check --target all --deny-warn` 已通过，包括 Native 的静态检查。
- Wasm、Wasm GC、JS 各通过 24 项测试并实际运行观测示例。Windows 本机无 MSVC C++ 工具链及 SDK，Native 运行测试通过发布后 CI 补证。
- 以 FFmpeg 和 ffprobe 运行 `node tools/interop.mjs`，覆盖 89 元素的生成 MKV、66 元素的管道 WebM、标题变更、CRC 以及修改区间和媒体流的稳定性。
- `moon package` 成功创建归档，`python tools/package_smoke.py` 证明解包后可由另一个 Wasm 模块调用核心库和 XML 模式包。
- 项目使用 `CJR-zhang/moonebml` 命名空间。公开仓库 <https://github.com/CJR-zhang/MoonEBML>，CI 运行见 [Actions](https://github.com/CJR-zhang/MoonEBML/actions)。Mooncakes 已完成本地打包与独立消费核验。
- 规范最终目标与本地实现的差距见[一致性矩阵](CONFORMANCE.md)。
