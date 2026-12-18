# 显示器控制

SwiftUI 原生 macOS 应用，通过 DDC/CI 管理外接显示器。

## 功能

- 亮度控制（VCP `0x10`）
- 音量控制（VCP `0x62`）
- 静音按钮将音量 VCP `0x62` 写为 `0`；取消静音时恢复此前音量
- RGB 增益调节前先选择自定义/User 1 色彩模式（VCP `0x14 = 0x0B`），再写红 `0x16`、绿 `0x18`、蓝 `0x1A`；支持设为 50/50/50
- 读取显示器报告的当前 VCP 值
- 自动验证 DDC/CI：只将能对亮度 VCP 查询返回有效回复的外接显示器加入控制目标

RGB 增益值 50/50/50 不对应固定的 Kelvin 色温。音量和各 RGB 通道是否可读写取决于显示器固件支持。

## 编译和启动

```sh
sh scripts/package-app.sh
open "build/DisplayControl.app"
```

需要 Apple Silicon Mac，并在显示器 OSD 中开启 DDC/CI。
