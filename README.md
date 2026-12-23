# Best Display

外接屏上，字小了看着累，放大又容易发虚。Best Display 在 Mac 菜单栏里调缩放、刷新率和屏幕排列。

## 调一块屏

先选外接屏，试试系统提供的 HiDPI 档位。没有合适的，再用虚拟屏镜像。它会按两倍分辨率绘制画面，再映到实屏上。

在 2560 × 1440 的屏幕上，镜像 HiDPI 提供 17 档预设，从 1280 × 720 到 2560 × 1440。原生档位较少时，可以在菜单栏或设置里直接切换到镜像模式。实际可用的档位和刷新率由系统决定。

## 构建

需要 macOS 26 和 Xcode 26 或更高版本。在仓库根目录运行 `./build.sh`，打开生成的 `BestDisplay.app`。应用图标在菜单栏里。

[MIT 许可证](LICENSE)

[详细说明（原版）](https://github.com/Smartin524/best-display/blob/79fea121618fd1b16d4103264d0cb24f0de92e8c/README.md)
