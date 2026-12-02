# 第三方来源

MoonEBML 以 Apache-2.0 许可发布。项目是依据规范编写的 MoonBit 实现，未移植下列工具的源代码。核心二进制包只依赖 MoonBit 标准库。

- RFC 8794 规定 EBML 信封、VINT、标量类型、已知与未知长度元素、模式、CRC-32、Void 及可编辑布局。RFC 9559 更新 ID 0x80 的合法性，并提供媒体结构样例。仓库未收录 RFC 文本或附录的代码组件。 [RFC 8794](https://www.rfc-editor.org/rfc/rfc8794.html) · [RFC 9559 §4.2](https://www.rfc-editor.org/rfc/rfc9559.html#section-4.2)
- 可选的 `schema_xml` 包依赖 `Milky2018/xml@0.6.1`，Apache-2.0，借用其 XML 解析和命名空间事件。EBML 路径编译、类型转换、值约束和范围校验由本项目实现。 [xml-mbt](https://github.com/moonbit-community/xml-mbt) · [Mooncakes 版本页](https://mooncakes.io/docs/Milky2018/xml%400.6.1)
- FFmpeg 与 ffprobe 仅作为外部互操作工具。测试通过 `lavfi` 现场生成合成音频，不分发 FFmpeg 可执行文件或媒体素材，锁定的预期结果只含结构数、偏移和摘要。FFmpeg 许可证取决于构建选项。 [FFmpeg 许可证](https://ffmpeg.org/legal.html) · [FFmpeg 源码](https://github.com/FFmpeg/FFmpeg)
- XML 测试模式、自定义观测文档及 6 GiB 虚拟载荷由仓库中的测试和示例生成。
