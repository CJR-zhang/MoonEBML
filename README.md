# MoonEBML

面向大文件和 Wasm 的 EBML 结构读取、校验、生成与布局保持编辑库。调用方提供按偏移读字节的接口，库用 DocType 模式解析元素边界，可以在读取实际载荷前定位对象。偏移和长度使用 UInt64，读取、校验和工作量、元素数量与深度均可设上限。

容器类型识别、媒体解复用和模式驱动的二进制数据编辑有不同的输入与输出。MoonEBML 接受任意已注册的 DocType，输出元素边界、路径、类型及可验证的原位修改方案。仓库含自定义观测文档和 FFmpeg 互操作，详细比对见[验收与生态对照](docs/ACCEPTANCE.md)。

## 运行示例

```powershell
moon update
moon check --target all --deny-warn
moon test --target wasm --deny-warn
moon run examples/observations --target wasm --deny-warn
```

观测示例构建 6 GiB 逻辑文档，建索引时不读取虚拟采集载荷，尾部查询只取所需的一个字节。输出是可检查的偏移、读取计数和修改区间。

## 分段读取与修改

```powershell
moon build --target js --release --deny-warn
node bin/moonebml.mjs inspect path/to/video.mkv
node bin/moonebml.mjs verify path/to/video.mkv
node bin/moonebml.mjs retitle path/to/video.mkv path/to/edited.mkv "New title"
node tools/interop.mjs
```

Node CLI 需要 Node.js 24 和本地稳定文件。互操作脚本额外需要 `ffmpeg` 与 `ffprobe`。修改命令在输出目录的临时副本上操作，成功后用硬链接公布新文件，要求输出卷支持硬链接且目标文件尚不存在。若字符串变化无法容纳在原记录与连续 Void 预留空间内，命令会给出限额错误。

| 任务 | API | 输出 |
| --- | --- | --- |
| 按需结构读取 | `Source`、`Walker` | UInt64 范围与顺序事件 |
| 定位和核验 | `Index::find_path`、`Index::at_offset`、`Index::verify` | 路径匹配、嵌套范围、CRC 与标量报告 |
| 原位修改 | `Index::plan_checked_edit` | 带旧字节校验的修改区间，含受影响 CRC |
| 生成或重组 | `encode_document`、`plan_document`、`StreamPlan::emit` | 经过模式验证的字节文档或范围写出计划 |
| 导入模式 | `schema_xml/import_schema` | DocType 模式、结构约束与部分导入诊断 |

`Walker` 只保留活跃层级。需要多次查找时使用 `Index`，其内存随索引条目数量增长。构建 `Index` 检查结构与范围，`verify` 另读校验覆盖范围并校验数据值。借用源和编辑前后都要求宿主提供稳定文件或事务快照。

## 标准范围

当前实现面向 RFC 8794 EBML 文档层，处理全部八类元素、串联文档、已知和模式允许的未知长度、默认值、CRC-32 与 Void。Matroska/WebM 随附结构配置聚焦常用容器段，编码块作为二进制载荷处理。XML 导入支持可编译的结构规则和约束，遇到要按 DocType 解释的注释规则时默认报错，可显式启用部分导入并读取具体诊断。最终范围及当前待补的标准项见[一致性矩阵](docs/CONFORMANCE.md)。 [RFC 8794](https://www.rfc-editor.org/rfc/rfc8794.html) · [RFC 9559](https://www.rfc-editor.org/rfc/rfc9559.html)

许可证和依赖说明见 [LICENSE](LICENSE) 和 [THIRD_PARTY.md](THIRD_PARTY.md)。
