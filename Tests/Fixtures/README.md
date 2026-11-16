# 测试数据来源

- `sample_v5_0_1_video.bin`：78 字节人工协议向量。NAL 内容不完整，**不能解码**，只验证分包、标志位及 ConfigMerger。
- `real_h264_v5_0_1.bin`：本项目自行生成的 testsrc2 图案，真实 H.264，320×640、30 fps、60 帧。
- `real_h264_rotation_v5_0_1.bin`：两次独立编码的真实视频会话，320×640 切换到 640×320，共 120 帧。第二会话更换 SPS/PPS，PTS 连续。
- `fake-adb.py`：仅用于测试的模拟客户端/设备。配合测试创建的独立回环 Smart Socket 验证完整连接流程，不调用实际 ADB、不访问手机。

真实视频使用 `scripts/generate-video-fixture.py` 从本机 FFmpeg/libx264 生成，再封装为 scrcpy v5.0.1 的 Codec / Session / Media 流。它们没有 64B 设备名；该部分由模拟设备在连接时发送。

重建：

```sh
python3 scripts/generate-video-fixture.py
```

编码器版本变化可能改变压缩字节和文件大小。测试断言帧数、解码尺寸与会话行为，不把特定编码器的输出哈希当作协议保证。

`fake-wireless-adb.py` 模拟无线发现、配对标准输入、连接/别名及失败，不访问网络或手机；所有地址与配对码均为合成测试数据。
