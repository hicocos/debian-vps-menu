# Debian VPS 运维菜单

交互式 Bash 菜单，支持 Debian 12 和 Debian 13。菜单包含主机配置、SSH、定时重启、系统升级、nftables、WireGuard 及第三方网络检测和软件安装入口。

从上游 v1.4.1 的 `cd15108` 逐字节复刻脚本，保留原有菜单编号和第三方入口。首个新增功能位于「系统类 → 查看系统状态」，显示系统、时区、内存、磁盘和 systemd 服务状态。[上游版本](https://github.com/365uncle/debian12menu/tree/cd151081c83628c3ac390ff67b6a72c67d2e4ca8)

## 运行

在 Debian 12 或 13 上以 root 运行。

```bash
curl -fsSLo debian12menu.sh https://raw.githubusercontent.com/hicocos/debian-vps-menu/main/debian12menu.sh && bash debian12menu.sh
```

首次运行会注册 `debian-vps-menu` 快捷命令。普通用户可直接运行脚本查看系统状态。

克隆仓库后也可预览菜单。

```bash
git clone https://github.com/hicocos/debian-vps-menu.git
cd debian-vps-menu
bash debian12menu.sh --preview
```

## 更新

菜单的「9. 更新本菜单脚本到最新版」从 GitHub 公共地址下载脚本。也可在本地仓库执行 `git pull --ff-only`，再以 root 执行 `install -m 755 debian12menu.sh /usr/local/bin/debian-vps-menu` 更新已安装的快捷命令。

## 验证

Debian 13 的逐项实测结果、现有问题和测试范围见兼容性记录。[Debian 13 验证记录](DEBIAN13.md)
