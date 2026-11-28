# Debian Stunnel 一键交互式安装与管理脚本

`install_stunnel.sh` 是一个用于 **Debian 10 / 11 / 12 / 13** 及 **Ubuntu 衍生版**（基于 `apt-get` 与 `systemd`）的交互式 Bash 脚本，用于快速安装、配置并管理 `stunnel4` TLS 加密转发服务。

## 功能特性

- **环境校验与自动安装**：检查 `root` 权限及 Debian/Ubuntu 环境，自动安装 `stunnel4`、`openssl` 与 `ca-certificates`。
- **Debian 服务自动适配**：
  - 自动修改 `/etc/default/stunnel4`，将 `ENABLED` 设为 `1`。
  - 初始化 `/var/log/stunnel4` 与 `/var/run/stunnel4` 目录权限，并在 `/etc/tmpfiles.d/stunnel4.conf` 写入持久化规则以保证重启后目录可用。
  - 若存在 `stunnel4` 系统用户，则以 `setuid = stunnel4` / `setgid = stunnel4` 降权运行。
- **TLS 安全强化**：全局默认配置最低协议版本为 `TLSv1.2`（stunnel 5.49+ 使用 `sslVersionMin = TLSv1.2`，兼容 TLS 1.2/1.3；旧版本自动回退至 `NO_TLSv1_1` 等选项）。
- **支持服务端与客户端两种模式**：
  - **服务端模式（Server）**：监听外部 TLS 连接（默认 `0.0.0.0:443`）并解密转发到本地明文端口（默认 `127.0.0.1:80`）。支持自动生成自签名 ECDSA (P-256) 证书（旧版 OpenSSL 回退 RSA 2048，含 SAN 扩展），也支持指定已有证书与私钥（如 Let's Encrypt）。检测到 `ufw` 处于激活状态时，可交互式放行监听端口。
  - **客户端模式（Client）**：监听本地明文连接（默认 `127.0.0.1:8080`）并通过 TLS 转发至远程 Stunnel 服务端，可选启用系统 CA 证书链校验（`verifyChain`、`CApath`、`checkHost`）。
- **多服务配置与管理菜单**：
  - 支持在 `/etc/stunnel/stunnel.conf` 中添加、覆盖或删除多个 `[service]` 配置块，初始化写入全局配置前会自动备份原配置文件（`stunnel.conf.bak.<时间戳>`）。
  - 提供运行状态与配置查看、服务启停与实时日志查看、自签名证书信息查看与重签、脚本在线自更新以及保留配置或彻底清理的一键卸载选项。

## 快速使用

脚本地址：`https://raw.githubusercontent.com/GogogogoDAI/Stunnel_ins/refs/heads/main/install_stunnel.sh`

在目标 Debian / Ubuntu 服务器上下载并运行（推荐保留脚本以便后续使用管理菜单）：

**使用 `curl`：**

```bash
curl -fsSL https://raw.githubusercontent.com/GogogogoDAI/Stunnel_ins/refs/heads/main/install_stunnel.sh -o install_stunnel.sh && chmod +x install_stunnel.sh && sudo ./install_stunnel.sh
```

**或使用 `wget`：**

```bash
wget -qO install_stunnel.sh https://raw.githubusercontent.com/GogogogoDAI/Stunnel_ins/refs/heads/main/install_stunnel.sh && chmod +x install_stunnel.sh && sudo ./install_stunnel.sh
```

> 提示：由于脚本需要交互式输入，请勿直接通过 `curl ... | bash` 管道运行；下载后执行 `./install_stunnel.sh` 即可正常交互，后续也可直接再次运行进行服务管理。

## 交互菜单说明

运行脚本后将显示以下主菜单：

| 选项 | 功能 | 说明 |
| --- | --- | --- |
| `1` | 一键安装并配置 Stunnel (初始化) | 安装依赖、启用系统服务、生成全局配置并引导添加一个或多个转发服务，最后启动并验证监听端口 |
| `2` | 添加 / 修改转发服务 | 向现有配置追加新的 `[服务名]` 块，或覆盖同名服务并自动重启 `stunnel4` |
| `3` | 删除转发服务 | 列出已配置的服务并按序号删除，自动重启或停止 `stunnel4` |
| `4` | 查看运行状态与当前配置 | 输出 `systemctl status stunnel4` 与 `/etc/stunnel/stunnel.conf` 内容 |
| `5` | 服务控制 | 启动/重启服务、停止服务、或通过 `tail -f` / `journalctl` 查看实时日志 |
| `6` | 证书管理 | 查看 `/etc/stunnel/stunnel.pem` 证书主题、SAN 与有效期，并支持一键重签 |
| `7` | 更新脚本 | 从 GitHub 拉取最新 `install_stunnel.sh` 校验后自动替换并重启脚本 |
| `8` | 卸载 Stunnel | 停止并禁用 `stunnel4`，可选择是否同步删除 `/etc/stunnel` 配置与证书及 `/var/log/stunnel4` 日志 |
| `0` | 退出 | 退出脚本 |

## 相关路径

- 主配置文件：`/etc/stunnel/stunnel.conf`
- 默认自签名证书（私钥与证书合并）：`/etc/stunnel/stunnel.pem`（权限 `600`）
- Debian 服务开关文件：`/etc/default/stunnel4`
- 日志文件：`/var/log/stunnel4/stunnel.log`
- tmpfiles 配置：`/etc/tmpfiles.d/stunnel4.conf`

## 注意事项

- 脚本需要完整 `systemd` 环境及 `root` 权限运行（容器或未启用 `systemd` 的环境无法正常使用 `systemctl` 管理服务）。
- 如在服务端模式使用已有证书（如 `/etc/letsencrypt/live/.../privkey.pem`）且 `stunnel4` 以低权限用户运行，请确保私钥文件权限允许 `stunnel4` 读取。
