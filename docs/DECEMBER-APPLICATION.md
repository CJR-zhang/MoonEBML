# MoonEBML 十二月赛本地申报材料

**1. 项目名称**　MoonEBML，面向大文件与 Wasm 的 EBML 结构解析、校验和原位编辑库。

**2. 项目简介**　根据 RFC 8794 和 RFC 9559 的 ID 更新，用纯 MoonBit 实现 EBML 文档层。宿主提供按偏移读字节的接口，库用 DocType 模式定位元素、校验有界内容、生成新文档或计划保持布局的修改。库当前能扫描并生成大于 4 GiB 的逻辑文档，其结构索引可跳过大块载荷。

**3. 项目方向与通用性**　基础软件与二进制数据处理。调用方可注册独立 DocType，复用同一套范围源、事件、索引、校验和写入 API。项目与 `mbt-filetype` 共享 EBML 起始字段，输出则覆盖整个结构树与原位写入区间。和 `ffmpeg-moonbit`、`moonav1` 共享部分容器结构，重点交付可注册的通用模式、跳过载荷的偏移索引和等长编辑。三者的独立对照在仓库验收页给出。 [mbt-filetype](https://mooncakes.io/docs/Mr-Houjie/mbt-filetype) · [ffmpeg-moonbit](https://mooncakes.io/docs/milkbobo/ffmpeg-moonbit) · [MoonAV1](https://mooncakes.io/docs/0717lee/moonav1)

**4. 预期使用场景**

- **浏览器检查本地容器。** 由宿主以范围接口提供录像或音频容器，扫描员按区间定位 Track 和 Cluster，再读取几项元数据。只需返回元素路径、偏移与类型。已有 FFmpeg 管道 WebM 的重现脚本和 Wasm 示例。
- **批量修改归档标题。** 工具读取有 CRC 保护的 MKV，在现有标题和 Void 预留空间内生成写入计划，检查旧字节，调整关联 CRC 后产生一个新文件。ffprobe 独立验证标题和媒体流，测试确认长度与后续偏移保持一致。
- **生成自定义实验采集归档。** 采集团队注册观测 DocType，将数据源中 6 GiB 的采集块作为可借用范围，用 MoonBit 生成虚拟文档、建立索引并随机取回末尾样本。示例在建索引期间读取 0 个采集载荷字节，尾查询读取 1 字节。

**5. 拟实现的核心功能**　首版已实现 VINT、八类元素、文档版本、未知长度终止、CRC、Void、流式写出、等长编辑与 XML 模式约束。后续完善上下文路径状态、完整 XML 路径语法、重复元素选择、DocType 约束回调与可恢复输入。最终按 RFC 8794 逐条验证，涵盖合法边界和损坏样本，并用独立实现核对转码之外的结构和值。 [RFC 8794](https://www.rfc-editor.org/rfc/rfc8794.html) · [RFC 9559](https://www.rfc-editor.org/rfc/rfc9559.html)

**6. 项目性质**　原创 MoonBit 实现，采用 Apache-2.0。协议实现依据公开 RFC。

**7. 参考项目和许可证**　可选 XML 包使用 Apache-2.0 的 `Milky2018/xml@0.6.1` 解析 XML。媒体互操作使用外部 FFmpeg/ffprobe 生成和读取样本，FFmpeg 许可证视构建选项而定。 [xml-mbt](https://github.com/moonbit-community/xml-mbt) · [FFmpeg 许可](https://ffmpeg.org/legal.html)

**8. 仓库与提交**　本地项目 `D:\CodexProjects\MoonEBML`，默认分支 `main`，已形成至少 10 个有实际改动的本地提交。公开 GitHub 仓库和 Mooncakes 链接留待正式发布后录入报名表。
