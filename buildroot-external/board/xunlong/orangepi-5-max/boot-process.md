# Orange Pi 5 Max (HAOS) 镜像启动全过程

> 基于本仓库 `rootfs-overlay` 脚本/systemd 单元、`uboot-boot.ush`、genimage 配置,
> 以及 Supervisor 源码(main 分支,2026.12)整理。
>
> 预载镜像(data 分区,构建时导入):supervisor、dns、audio、observer、landingpage(共 5 个)。
> 首次启动唯一需要联网拉取的是真 Core(`qemuarm-64-homeassistant`)。

---

## 阶段 0:BootROM(芯片内固化)

上电后 RK3588 BootROM 按 **SPI NOR → eMMC → SD** 顺序探测引导介质,在
**扇区 64(32 KB 偏移)** 寻找 Rockchip idbloader 魔数,加载后跳转。

镜像因此把 `u-boot-rockchip.bin` 放在 GPT 分区表之外的 0–16 MB 区域
(genimage `holes` 保留 0–17K 的 GPT 头和 8–16M 的 U-Boot env 区)。

## 阶段 1:SPL/TPL → ATF → U-Boot

`u-boot-rockchip.bin` 是 binman 打包的三级链:

1. **TPL/SPL**(厂商 blob,`rk3588_ddr_lp4_2112MHz_lp5_2400MHz_v1.24.bin`):
   在 SRAM 中运行,完成 **DDR 训练**(LPDDR4/5),把后续阶段搬进内存;
2. **ATF BL31**(`rk3588_bl31_v1.56.elf`,厂商 blob):EL3 安全监控固件(PSCI);
3. **U-Boot proper**(upstream 2026.04):初始化 MMC/PCIe/USB/网络,从
   `hassos-boot` 分区(FAT32)加载 `boot.scr` 执行。
   U-Boot 环境不落 flash(`CONFIG_ENV_IS_NOWHERE`),每次由脚本从分区动态导入/导出。

## 阶段 2:U-Boot `boot.scr`(A/B 槽决策)

1. `part start … hassos-bootstate mmc_env`:按**分区名**定位 bootstate 分区;
2. `loadbootstate`:读前 0x40 扇区,`env import -c` 导入带 CRC 的环境
   (`BOOT_ORDER`、`BOOT_A_LEFT`、`BOOT_B_LEFT`、`MACHINE_ID`);
   首次启动为空 → 默认 `BOOT_ORDER="A B"`、各 3 次尝试、
   `BOOT_CONDITION="systemd.condition-first-boot=true"`;
3. 组装公共 bootargs:`zram.enabled=1 zram.num_devices=3 systemd.machine_id=… fsck.repair=yes`;
4. `fatload` 导入 `haos-config.txt`(板级 U-Boot 变量,可放 `overlays=…`)和
   `cmdline.txt`(`console=ttyFIQ0`,最后追加到 bootargs);
5. 加载 `rk3588-orangepi-5-max.dtb` → `fdt addr` → `fdt resize`,按 `${overlays}`
   逐个 `fatload` + `fdt apply` DTBO,任一失败则整体回退原始 DTB;
6. **A/B 选槽**:遍历 `BOOT_ORDER`,对还有剩余次数的槽:计数减 1 →
   按分区名定位 `hassos-kernel0/1` → `load` 从 SquashFS 读出 `Image`;
   第一个成功的槽决定 `root=PARTUUID=…`(system0: `8d3d53e3-…` / system1: `a3ec664e-…`)
   和 `rauc.slot=A/B`;
7. 两槽计数耗尽 → 重置为 3 次,并把被 RAUC 移出 `BOOT_ORDER` 的槽补回(自愈);
8. `storebootstate` 写回 bootstate 分区 → `booti ${kernel_addr_r} - ${fdt_addr_r}`;
   任何失败 → `reset`(下次尝试计数已减,连续失败自动切槽)。

## 阶段 3:内核 + systemd(unit 依赖链)

内核挂载 EROFS 只读根后,systemd 按依赖拉起(来自 `rootfs-overlay`):

```
mnt-overlay.mount(挂载 hassos-overlay)
  → haos-overlay.service(初始化 overlay 内容) → haos-bind.target
      → haos-config.service(配置管理:hostname、网络导入等)
dev-disk-by-label-hassos-data.device + fsck
  → haos-expand.service(growfs:hassos-data 扩到整盘剩余空间)
      → mnt-data.mount(+ systemd-growfs@)
          → haos-data.service(数据盘迁移,仅特殊场景)
  → var-lib-docker.mount(/mnt/data/docker 绑定)
      → docker-prepare.service(初始化 docker/containerd snapshotter)
          → docker.service
haos-apparmor.service(加载 hassio-supervisor 等 profile)
rauc.service(OTA 守护,DBus 接口)
haos-zram.target / haos-swapfile(zram swap、日志压缩)
  → haos-supervisor.service   ← 应用层入口
```

`haos-supervisor.service` 依赖:`Requires=docker.service rauc.service dbus.socket`,
`Wants=network-online.target haos-apparmor.service time-sync.target`
(时间同步影响 TLS 证书校验,首启尤其重要)。

## 阶段 4:HAOS 应用层

### 4.1 宿主脚本 `/usr/sbin/haos-supervisor`(每次开机执行)

1. 写 **startup-marker**(`/run/supervisor/startup-marker`);上次关机时 marker 仍在
   → 判定 Supervisor 容器/镜像损坏 → 强删容器和所有 supervisor 镜像,强制重拉;
2. 检查 `aarch64-hassio-supervisor:latest` 是否存在:**缺失才联网拉取**
   (版本取自 `/mnt/data/supervisor/updater.json`,没有则现场 curl stable.json,
   带 5 次重试对付首启时间未同步);拉下后 retag 为 `latest`
   —— 预载镜像在这一步被"认领";
3. 镜像 ID 变化(自更新过)或启动脚本哈希变化(label `io.hass.os.startscript`)
   → 删旧容器重建;
4. `docker container create`:privileged + AppArmor profile、`--oom-score-adj=-300`,
   挂入 docker/containerd socket、dbus、journal、`/run/supervisor→/run/os`、
   `/mnt/data/supervisor→/data`,注入 `SUPERVISOR_MACHINE=qemuarm-64`、
   **`SUPERVISOR_HOST_CLI=1`** 等;
5. `docker start` + `docker wait`(容器退出 = 服务退出,由 systemd 重启)。

### 4.2 Supervisor setup():装载序列(源码 `core.py`)

顺序执行("Order can be important"):

API → 硬件 → DBus → 主机 → **OS(RAUC 接口)** → 时区/时间校正 → mounts →
Docker 管理器 → **updater(读本地缓存版本清单)** → **plugins.load()** →
homeassistant.load() → arch → **store(插件商店索引)** → discovery →
**apps(add-on,新版改名 apps)** → backups → services → ingress → resolution。

**plugins.load()**(串行,防慢 IO)对 cli/dns/audio/observer/multicast 逐个处理:

- `enabled == false` → **直接跳过**(并清理残留容器):
  - **cli**:`SUPERVISOR_HOST_CLI=1` → 宿主机自带 `ha` → 永不安装;
  - **multicast**:已废弃(2026-11 起新装系统默认 disabled);
- enabled 且本地无镜像 → `install()`:**联网 pull,失败每 30 秒无限重试**;
- `start()` 启动容器并注册 watchdog;
- 全部 load 完:若 Supervisor 自身待更新则暂停插件更新;否则 auto-update 开启时,
  逐个对比 `latest_version`,落后就地 `update()`(pull 新镜像、重建容器)。

### 4.3 Supervisor start():运行序列

1. `sys_os.mark_healthy()`:**通过 RAUC 把当前槽标记为启动成功** → 写回 bootstate
   (A/B 回滚闭环:U-Boot 扣尝试次数,RAUC 确认成功);
2. `sys_updater.reload()`:联网拉取 `version.home-assistant.io/{channel}.json`
   刷新所有组件的 latest 版本;
3. **Supervisor 自我更新**:`need_update && auto_update` → pull 新镜像 → 容器重启
   (回到 4.1 第 3 步重建),本轮 start() 直接 return;
   **插件更新永远排在 Supervisor 自更新之后**;
4. 预留 Core 的 8123 端口(Core 用 host 网络,防被插件抢占);
5. `apps.boot(INITIALIZE)`:启动 startup=initialize 的 add-on;
6. **"仅 Supervisor 重启"检测**(last_boot 未变):是 → 只补拉缺失的 Core 容器,
   跳过后续;否(整机冷启动)→ 继续;
7. `apps.boot(SYSTEM)` → `apps.boot(SERVICES)`:按 add-on 声明的 startup 阶段
   依次启动(数据库/网络类先于业务应用);
8. 释放端口预留 → **启动 Core**(见 4.4);
9. `apps.boot(APPLICATION)`:普通 add-on 最后启动;
10. `sys_tasks.load()` 注册全部周期任务(见 4.5);
11. **当前 HA 版本为 `LANDINGPAGE` → 后台任务安装真 Core**
    (首启下载安装发生在这里,不阻塞 Supervisor 进入 RUNNING);
12. 状态置 `RUNNING`。

### 4.4 Core / landingpage(源码 `homeassistant/core.py`)

- 装载时 docker 存储中找不到 Core 镜像:
  - 曾装过某版本 → 按原版本重装(docker 数据被清的自愈路径);
  - 否则 `install_landingpage()`:**优先 attach 预装的 `landingpage` 镜像**
    (预载在此生效,离线也能出引导页),没有才在线装;
- landingpage 容器占住 **8123**,显示"正在准备 Home Assistant";
- 后台 `install()`:等 updater 拿到 Core 版本号(没有就 reload 重试)→
  **确保 Supervisor 先行更新** → `docker pull
  ghcr.io/home-assistant/qemuarm-64-homeassistant:<latest>`(每 15 秒打进度)→
  停 landingpage → 起真 Core → 8123 进入 onboarding;
- Core 后续更新**不在 Supervisor 自动更新任务里**:由用户经 UI/API 手动触发,
  或交给 HA Core 的 update entity/自动更新设置;
- Core 容器 `--network=host`,数据在 `/mnt/data/homeassistant`,
  watchdog 每 **120 秒**探测 Core API,异常自动拉起。

### 4.5 运行期周期任务(源码 `misc/tasks.py`,单位:秒)

| 任务 | 周期 | 内容 |
|---|---|---|
| `_update_apps`(add-on 自动更新) | 57600(16h) | 检查 `auto_update` 的 add-on;**新版发布不满 24h 延迟更新**;跨 breaking 版本跳过;经 Core WS 执行,**先自动备份** |
| `_update_cli/dns/audio/multicast/observer` | 43200 起,每插件错峰 +2min(~12h) | 插件自动更新(disabled 的 cli/multicast 为 no-op) |
| `sys_updater.reload` | 86400(24h) | 重拉版本清单 |
| `_reload_store` | 10800(3h) | 刷新插件商店索引 |
| backups / host / mounts / ingress reload | 72000 / 7600 / 900 / 930 | 状态刷新 |
| watchdog:Core API / apps / observer | 120 / 120 / 180 | 容器健康探测与自动重启 |
| OS 更新 | 事件驱动 | UI/API 触发 → RAUC 写空闲槽 → 重启切槽(`BOOT_ORDER` 已被 RAUC 改写) |

## 各容器"启动方式 × 更新方式"总表

| 容器 | 何时启动 | 镜像来源 | 更新机制 |
|---|---|---|---|
| supervisor | 宿主 systemd(4.1) | 预载,缺失才 pull | 启动时自更新优先;pull 新镜像→重建容器 |
| dns | plugins.load()(setup 阶段) | 预载 | 启动时比对 + ~12h 周期任务 |
| audio | 同上 | 预载 | 同上(错峰 +4min) |
| observer | 同上 | 预载 | 同上(+8min);另有 180s watchdog |
| cli | **不启动**(`SUPERVISOR_HOST_CLI=1` disabled) | 不安装 | — |
| multicast | **不启动**(deprecated,新装默认 disabled) | 不安装 | — |
| landingpage | 仅"Core 未装好"窗口期 | 预载(固定 tag) | 永不更新 |
| homeassistant (Core) | start() 第 8 步;首启由后台 install() 拉起 | **首启在线 pull** | 用户手动/HA 自动更新;120s watchdog |
| add-on(apps) | `apps.boot()` 四阶段按各自 startup 属性 | 安装时在线 pull | 16h 自动更新(≥24h 新版延迟 + 先备份) |

## 分区布局参考(sgdisk 实测,hybrid GPT+MBR)

| # | 名称 | 大小 | 内容 |
|---|---|---|---|
| — | SPL(表外 0–16 MB,loader 在 32K) | 16 MB | `u-boot-rockchip.bin`(TPL+BL31+U-Boot) |
| 1 | `uboot` | 8 MB | U-Boot 环境区 |
| 2 | `hassos-boot` | 16 MB | FAT32:boot.scr、DTB、cmdline.txt、haos-config.txt、overlays/ |
| 3 | `hassos-kernel0` | 24 MB | SquashFS(LZO):槽 A 内核 Image |
| 4 | `hassos-system0` | 256 MB | EROFS(LZ4):槽 A 只读根文件系统 |
| 5 | `hassos-kernel1` | 24 MB | 槽 B 内核(OTA 写入) |
| 6 | `hassos-system1` | 256 MB | 槽 B 根文件系统(OTA 写入) |
| 7 | `hassos-bootstate` | 8 MB | RAUC/U-Boot 启动状态 |
| 8 | `hassos-overlay` | 96 MB | ext4 rootfs 叠加层 |
| 9 | `hassos-data` | 216 MB→整盘 | ext4 用户数据(docker、预载镜像、配置) |
