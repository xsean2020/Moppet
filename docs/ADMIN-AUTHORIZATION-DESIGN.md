# 管理员一次性授权（Admin Authorization）设计与实现

> 目标读者：后续维护 Moppet 的 AI agent / 开发者。本文说明「设置 → 数据与安全 → 管理员授权」的完整行为、安装产物、安全边界与验证方法；照此文档可以 100% 复刻实现。

## §1 背景

Moppet 的特权维护路径统一走 `OptimizeEngine.shellWithAdmin`。改造前它每次都执行：

```applescript
do shell script "<command>" with administrator privileges
```

因此刷新 DNS、`purge`、重建 Spotlight、网络修复、全局启动项、卸载系统残留等操作会反复弹出管理员密码框。用户要求在「数据与安全」页增加一次性引导授权。

## §2 方案选择

| 方案 | 结论 | 原因 |
|---|---|---|
| 每次 AppleScript 提权 | 保留为兜底 | 行为最简单，但反复弹窗 |
| SMJobBless / `SMAppService.daemon` | 不采用 | 需要稳定的代码签名身份；本项目是 ad-hoc 签名的 SwiftPM 二进制，签名/公证成本高 |
| 保存管理员密码 | 不采用 | 凭据泄露风险不可接受 |
| **受限 root 助手 + sudoers 白名单** | **采用** | 一次授权、跨重启有效、可撤销；不需要稳定签名；root 面被限制在固定操作集合 |

## §3 总体架构

```
SettingsView（数据与安全）
   │  点击「一次性授权」
   ▼
AdminAuthorization.install()
   │  1. 写临时 helper + install.sh
   │  2. 一次 AppleScript 管理员授权
   ▼
/Library/PrivilegedHelperTools/moppet-admin   (root:wheel 0755)
/etc/sudoers.d/moppet-admin                  (root:wheel 0440)
   ▲
   │  后续 sudo -n
OptimizeEngine.shellWithAdmin(command)
   │  Operation.parse(command)
   ▼
AdminAuthorization.run(operation)
   │  /usr/bin/sudo -n <helper> <operation> <args>
   ▼
受限 root 助手（白名单 case 分支）
```

未安装、规则损坏、或命令不在白名单时，`shellWithAdmin` 回退到原 AppleScript 密码框，因此所有既有调用点行为不变。

## §4 文件与路径

| 产物 | 路径 | 权限 | 说明 |
|---|---|---|---|
| root 助手 | `/Library/PrivilegedHelperTools/moppet-admin` | `root:wheel 0755` | POSIX `sh` 包装脚本；只接受白名单操作 |
| sudoers 规则 | `/etc/sudoers.d/moppet-admin` | `root:wheel 0440` | `<当前用户> ALL=(root) NOPASSWD: /Library/PrivilegedHelperTools/moppet-admin` |
| App 侧实现 | `Sources/Moppet/Core/AdminAuthorization.swift` | — | 安装/卸载/状态/执行/命令解析 |
| 设置页入口 | `Sources/Moppet/Views/SettingsView.swift` | — | `adminAuthorizationCard` |
| 唯一调用点 | `Sources/Moppet/Core/Modules/OptimizeEngine.swift` | — | `shellWithAdmin` 先助手后 AppleScript |

## §5 操作白名单

助手只接受以下 `case` 分支；任何其他参数都以 `moppet-admin: unknown operation` 退出。

| 操作 | App 侧来源 | 助手参数 | root 侧校验 |
|---|---|---|---|
| 刷新 DNS | `dscacheutil -flushcache; killall -HUP mDNSResponder` | `flush-dns` | 固定命令 |
| 释放内存 | `purge` | `purge` | 固定命令 |
| 重建 Spotlight | `mdutil -E /` | `spotlight` | 固定命令 |
| 设置 DNS | `networksetup -setdnsservers "<service>" <ip...>` | `dns-set <service> <server...>` | server 仅 `Empty` 或 `[0-9A-Fa-f:.]+` |
| 关闭/开启 PAC | `networksetup -setautoproxystate "<service>" on\|off` | `pac <service> on\|off` | state 仅 on/off |
| 设置 MTU | `networksetup -setMTU <device> <n>` | `mtu-set <device> <n>` | `1…1500`，纯数字 |
| 启停全局启动项 | `plutil -replace Disabled -bool <bool> '<plist>'` | `plist-disabled <path> <true\|false>` | 路径必须在 `/Library/LaunchAgents` 或 `/Library/LaunchDaemons` |
| launchctl enable/disable | `launchctl enable\|disable <domain>/<label>` | `launchctl-enable\|disable <domain> <label>` | domain `system` 或 `gui/<uid>`；label `[A-Za-z0-9._-]+` |
| launchctl bootout | `launchctl bootout <domain> '<plist>' \|\| true` | `launchctl-bootout <domain> <path>` | 同 plist 路径限制；失败被 `\|\| true` 吞掉 |
| 删除系统残留 / App 包 | `rm -rf '<path>'` | `remove <path>` | 仅允许 `/Library/Application Support`、`/Library/Caches`、`/Library/Preferences`、`/Library/LaunchAgents`、`/Library/LaunchDaemons`、`/private/var/db/receipts`、`/Applications` |
| 撤销 | — | `uninstall` | 删除 sudoers 与自身 |
| 状态探测 | `sudo -n … probe` | `probe` | 退出 0 |

### 路径校验细节

1. 最终路径必须为绝对路径；
2. 去掉尾部 `/`，拒绝 `/`；
3. 解析 **父目录** 的物理路径（`cd "$parent" && pwd -P`），拒绝 `..` 逃逸与符号链接父目录；
4. 最终组件不跟随符号链接：`rm` 删除链接本身，不删除链接目标；
5. 路径前缀必须落在上面列出的 root 目录内。

App 侧 `Operation.parse` 还有一层 **预过滤**：`~/Applications` 或 `/Users/...` 等用户目录的删除不会进入助手，而是直接回退 AppleScript 密码框。root 侧仍然独立校验，不信任 App 侧。

## §6 安装流程

`AdminAuthorization.install()`：

1. 在临时目录（`0700`）写入 helper 与 `install.sh`；
2. 执行一次：

   ```applescript
   do shell script "/bin/sh '<temp>/install.sh'" with administrator privileges
   ```

3. `install.sh` 以 root 执行：

   ```sh
   /bin/mkdir -p /Library/PrivilegedHelperTools
   /usr/bin/install -o root -g wheel -m 0755 '<temp>/moppet-admin' \
     /Library/PrivilegedHelperTools/moppet-admin
   umask 077
   printf '%s ALL=(root) NOPASSWD: %s\n' '<user>' \
     /Library/PrivilegedHelperTools/moppet-admin > /etc/sudoers.d/moppet-admin
   /usr/sbin/chown root:wheel /etc/sudoers.d/moppet-admin
   /bin/chmod 0440 /etc/sudoers.d/moppet-admin
   /usr/sbin/visudo -cf /etc/sudoers.d/moppet-admin
   ```

4. `visudo -cf` 失败则删除 sudoers，避免留下损坏配置；
5. App 用 `sudo -n /Library/PrivilegedHelperTools/moppet-admin probe` 验证免密规则真的生效；
6. 删除临时目录。

## §7 运行时与回退

`OptimizeEngine.shellWithAdmin(command)`：

1. 若 `AdminAuthorization.isHelperInstalled`（文件存在、root 所有、不可组/其他写）且 `Operation.parse` 成功：
   - `AdminAuthorization.run(operation)`；
   - 退出 0 → 返回输出；
   - 失败信息含 `moppet-admin:` → 视为真实命令失败，直接抛错；
   - 失败信息不含 `moppet-admin:` → 视为 sudo 规则失效（密码要求、用户不在 sudoers 等），回退 AppleScript。
2. 否则走原 AppleScript。

`isHelperInstalled` 的所有权检查是安全关键：如果文件被改成用户可写，App 不会执行它，而是回退密码框；设置页会显示「需要修复」。

## §8 安全边界

| 边界 | 措施 |
|---|---|
| 不是通用 root shell | 助手只 `case` 白名单操作，不接受任意 command 字符串 |
| 参数注入 | App 侧用 `Process.arguments` 传参（不拼 shell）；root 侧用 `"$arg"` 引号 |
| 路径逃逸 | root 侧 canonicalize 父目录 + 前缀白名单 |
| 删除范围 | 只允许系统残留目录与 `/Applications`；用户目录回退密码框 |
| 文件篡改 | 检查 root 所有权与 `0755`；非 root 所有 → 不执行 |
| 凭据 | 不保存密码；sudoers `NOPASSWD` 仅针对该用户与固定 helper 路径 |
| 撤销 | 助手已授权时 `sudo -n … uninstall` 无弹窗删除；规则损坏时回退一次 AppleScript 清理 |

## §9 验证清单

| 检查 | 方式 | 结果 |
|---|---|---|
| 编译 | `swift build` | 通过 |
| 全量 smoke | `.build/debug/Moppet --smoke` | `SMOKE PASS` |
| 命令解析 | smoke `admin helper:` 18 项 | 全部通过 |
| 脚本语法 | `sh -n` 内嵌 helper | 通过 |
| sudoers 语法 | `visudo -cf` 临时规则 | `parsed OK` |
| 未安装回退 | 不授权时执行 Optimize 管理员任务 | 仍弹 AppleScript 密码框 |
| 已安装免密 | 设置页授权后执行 Flush DNS | 无密码框 |
| 撤销 | 设置页「撤销授权」 | 两个文件删除，后续操作重新弹窗 |

> 测试注意：安装/撤销会修改 `/etc/sudoers.d` 与 `/Library/PrivilegedHelperTools`，必须由用户在真实 App 中点击授权完成；自动化 smoke **不会**执行安装。

## §10 已知限制

1. sudoers 规则按当前登录用户安装；多用户 Mac 的每个用户需各自授权。
2. 助手是 root-owned shell 脚本，而非代码签名 helper；App 更新不需要重装，因为脚本路径与内容稳定。
3. 若用户手动删除 helper 但保留 sudoers，状态会显示「需要修复」（不读取 sudoers 内容，只 stat 文件是否存在）；重新授权会覆盖规则，撤销会清理残留。
4. 任何拥有该 Mac 管理员账户的本地用户，本来就可以用密码 `sudo`；本机制减少的是重复输入，不是把非管理员用户提升为管理员。
5. 删除 Moppet 前请在设置页点击「撤销授权」；否则 `/etc/sudoers.d/moppet-admin` 与 `/Library/PrivilegedHelperTools/moppet-admin` 会留在系统里。