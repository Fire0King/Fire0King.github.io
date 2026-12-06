# 交接文档：千宝观测站（网站）+ 服务器 + QQ 机器人 + 「一起看视频」

> 写于 2026-12-06，基于**服务器实机盘点**与用户已有调研笔记，不是凭记忆。
> 读者：要在「静态博客站点」与「QQ 机器人（AstrBot + NapCat）」之间做**一起看视频**功能的 Agent。
> 标注约定：**【实测】**＝我在这台机器上验证过；**【用户调研】**＝来自用户笔记，未独立复核；**【需确认】**＝未验证。

---

## 0. 铁律（违反任何一条都会把线上搞坏）

1. **网站根目录每次部署都会被整体覆盖。**
   `/var/www/myqian-bao.top/` 由 `rsync -a --delete` 同步，只有 **4 个排除路径**不被删：
   `.user.ini`、`.well-known`、`version.json`、`api/live-status.json` 【实测】
   → 运行期生成的文件**不能**裸放在 web 根，必须加排除项，或放 web 根之外由 nginx 提供。
2. **出口带宽只有 2 Mbps（≈250 KB/s），且所有访问者共享** 【用户调研】。
   → **媒体流尽量不经这台服务器**；能只走"控制面"（时间戳/信令，几十字节/条）就只走控制面。
3. **GitHub → 服务器 的网络目前不稳**：近 24h `site-pull` 有 **243 次 curl 超时** 【实测】。
   部署滞后是常态，不是代码 bug；排查先看 `journalctl -u site-pull.service`。
4. **不要随意重启/重建 `astrbot`、`napcat` 容器** 【实测：容器内 18 个插件、登录态与消息队列】。
   QQ 掉线是用户可见事故；改插件优先热重载，确需重启先确认没有正在处理的消息。

---

## 1. 拓扑

```
QQ 用户
  ↕ OneBot v11 / WebSocket
NapCat（Docker，:6099）──── WS client → ws://astrbot:6199/ws
  ↕
AstrBot（Docker soulter/astrbot:latest，Python 3.12，18 个插件）
  └─ 插件目录（容器内）/AstrBot/data/plugins/
     例：astrbot_plugin_amagi_douyin_push/amagi_bridge/server.mjs（容器内 node v24）

宿主机自建服务（都是 systemd）
  live-timer.service          :8848  每秒写 /api/live-timer.json；控制 API /health /state /ingest
  live-timer-listener.service        B 站直播 WS → POST 127.0.0.1:8848/ingest
  live-status-poller.timer    30s    写 /api/live-status.json（B 站房间状态 + 粉丝数）
  live-data-dispatch.timer    10min  用 GitHub PAT 派发采集工作流
  site-pull.timer             10min  拉构建产物 → rsync 到站点根

GitHub Actions（仓库公开）
  push → publish-site.yml：构建 → 推 site-dist 分支 + 发 Release(site-latest，含安装脚本)
       → 服务器 site-pull 走 codeload 拉 site-dist → 解包校验 → rsync 到 /var/www/myqian-bao.top

nginx 80/443（certbot，证书到 2027-02-14）
  → 静态站；/live-timer-api/ 反代 127.0.0.1:8848；/api/live-timer.json 关缓存

【计划中】一起看视频（ZViewer，Docker，:3333）：见第 7 节
```

---

## 2. 网站（仓库侧）

| 项目 | 值 |
| --- | --- |
| 仓库 | `Fire0King/Fire0King.github.io`（公开），默认分支 `main` |
| 技术栈 | Astro + Svelte 5 + Tailwind v4；pnpm；Biome（tab 缩进、双引号） |
| 站点 | `https://myqian-bao.top/`（ICP 晋ICP备2026014604号，页脚配置 `src/config/FooterConfig.html`） |
| 构建 | `pnpm build`（含图标/LQIP/字体子集/Pagefind）；本地 Windows 需 `NODE_OPTIONS=--use-system-ca` |
| 内容 | 文章 `src/content/posts/*.md`、动态 `src/content/dynamic/*.md`、单页 `src/content/spec/*.md` |
| 配置 | `src/config/{siteConfig,navBarConfig,sidebarConfig,live-report.config.json}` |
| 文档 | `docs/deploy-own-server.md`（部署运维）、`docs/live-timer.md`（**最接近本需求的范例**）、`docs/live-report.md`、`docs/douyin-cookie.md` |

文章 frontmatter（`posts` 集合）：

```yaml
title: "标题"
published: 2026-10-26
description: "摘要"
tags: [随笔, MyGO]
category: 随笔        # 自由字符串
draft: false
lang: zh_CN
```

---

## 3. 部署链（不要改坏）

| 文件 | 作用 |
| --- | --- |
| `.github/workflows/publish-site.yml` | 构建 → 推 `site-dist`（orphan 单提交强推）→ 发 Release `site-latest`（`site.tar.gz` + `version.json` + 各安装脚本） |
| `.github/workflows/deploy.yml` | 同时部署 GitHub Pages（`https://fire0king.github.io/`，备用） |
| `deploy/server/pull-site.sh` | 服务器拉取：`git ls-remote` 比对 → codeload 下载 → 解包校验 → rsync → 保留 3 个版本 |
| `deploy/server/install.sh` | 拉取栈一键安装（发布到 Release，服务器 `curl` 执行） |
| `deploy/server/live-status-poller.*` | 实时直播状态（30s） |
| `deploy/server/live-data-dispatch.*` | 定时派发采集（10min，需 PAT） |
| `deploy/server/live-timer/` | 直播计时器（服务 + 监听器 + 安装脚本），**最接近的现成范例** |

服务器实际状态【实测】：

```
/usr/local/bin/{site-pull.sh, live-status-poller.sh, live-data-dispatch.sh, live-timer.mjs}
/etc/systemd/system/{site-pull,live-status-poller,live-data-dispatch}.{service,timer}
/etc/systemd/system/{live-timer,live-timer-listener}.service
/etc/default/{site-pull, live-status-poller, live-data-dispatch}
/var/lib/site-pull/{current-sha, version.json, releases/<sha>/…}   ← 保留 3 个历史版本
/var/lib/live-timer/{config.json, state.json, gifts.jsonl, admin.json}
/opt/live-timer-listener/listener.mjs
```

ℹ️ `site-pull.timer` 的实际间隔由 **drop-in** 决定：基础 unit 里写的是 `OnUnitActiveSec=10min`，
但 `/etc/systemd/system/site-pull.timer.d/10-interval.conf` 覆盖成 **2 分钟**（2026-12-06 复核：在且生效）。
若哪天 drop-in 丢了（`systemctl cat site-pull.timer` 只剩 10min），用下面命令重建：

```bash
mkdir -p /etc/systemd/system/site-pull.timer.d
printf '[Timer]\nOnBootSec=2min\nOnUnitActiveSec=2min\nRandomizedDelaySec=15\nAccuracySec=20s\n' \
  > /etc/systemd/system/site-pull.timer.d/10-interval.conf
systemctl daemon-reload && systemctl restart site-pull.timer
```

ℹ️ 拉取失败是**偶发且能自愈**的：2026-12-06 16:47 复核时，近 1 小时有 12 次成功同步、13 次 `curl: (28)` 超时，
但站点最终与远端 `site-dist` 完全一致（`current-sha` 相同、首页 `Last-Modified` 就是构建时间）。
同一时刻实测 codeload 下载 8.7 MB 仅 1.5 秒（5.7 MB/s）——说明超时是链路抖动，不是脚本问题。

---

## 4. 服务器

| 项目 | 值 |
| --- | --- |
| 主机 | `118.31.184.73`（阿里云杭州，hostname `iZbp1fxmo177hmsrh74qstZ`） |
| 系统 | Ubuntu 26.04.1 LTS，内核 7.0.0-30 |
| 规格 | 2 vCPU / 1735 MB 内存（可用约 **640–1100 MB，随 AstrBot 波动**）/ 40 G 盘（可用 22 G）/ swap 2 G 【实测】 |
| 带宽 | **出方向 2 Mbps**，另有流量包限制 【用户调研】；开机以来 eth0 已发 **27.1 GB** 【实测】 |
| nginx | 1.28.3，配置在 **`/etc/nginx/sites-enabled/default`**（80 与 443 两个 server 块，互不继承） |
| 证书 | certbot，`myqian-bao.top`，到期 **2027-02-14**，`certbot.timer` 自动续期 【实测】 |
| 备案 | 晋ICP备2026014604号，域名已可正常访问 |
| 运行时 | host：node v22.22.1、python3 3.14.4、jq 1.8.1、**docker 29.7.2 + compose v5.5.0**、git 2.53、curl 8.18 【实测】 |
| 容器 | `astrbot`（soulter/astrbot:latest，`python main.py`，内含 node v24.20）、`napcat`（mlikiowa/napcat-docker）、`teamspeak3` |

端口【实测】：

| 端口 | 归属 | 说明 |
| --- | --- | --- |
| 80 / 443 | nginx | 站点入口 |
| 127.0.0.1:8848 | live-timer.mjs | 控制 API（对外经 nginx `/live-timer-api/`） |
| 6185 | astrbot 容器 | **AstrBot Dashboard** |
| 6099 | napcat 容器 | NapCat WebUI |
| 1451 | astrbot 容器 | Group Chat Plus 登录页 |
| 7833 / 60716 / 5175 | astrbot 容器 | 其他插件自带 Web 服务（403/401/无响应，用途需确认） |
| 10011 / 30033 / 9987(udp) | teamspeak3 | TS3 |

Docker 网络【实测】：`astrbot` 容器在 bridge 网络 `172.18.0.0/16`，**网关 `172.18.0.1`**（容器访问宿主机用这个地址）。

安全现状（**建议加固，但不要擅自动手**）【实测】：

```
PermitRootLogin yes          ← root 密码登录可用
PasswordAuthentication yes   ← 密码登录可用
fail2ban: inactive           ← 未启用
```

---

## 5. 现有数据接口（机器人可直接用，同机优先走 127.0.0.1）

### `GET /api/live-status.json`（30 秒刷新）【实测】

```json
{"updatedAt":"2026-12-06T01:08:26+08:00","source":"server-poller","roomId":"1750753391",
 "roomUrl":"https://live.bilibili.com/1750753391",
 "bilibili":{"ok":true,"status":0,"live":false,"title":"星布谷地启动","online":0,
  "followers":79444,"startedAt":"0000-00-00 00:00:00","area":"星布谷地"}}
```

`status`：0=未开播 1=直播中 2=轮播；`startedAt` 是 B 站原始北京时间字符串（未开播为全 0）。

### `GET /api/live-timer.json`（**每秒**刷新）【实测】

礼物加时计时器的完整状态：

```json
{"v":1,"now":1796490453774,"updatedAt":"2026-12-05T17:07:33.774Z","roomId":1750753391,
 "startedAt":1796468458482,"deadline":1796479114420,"paused":false,
 "remainingMs":-11339354,"initialMs":7200000,"addedMs":4218000,"removedMs":1296000,
 "giftCount":23,"lastGift":{"user":"…","label":"粉丝团灯牌 ×100","giftId":"31164","deltaMs":-600000,"at":…},
 "recent":[ … 最近礼物事件 … ]}
```

`deltaMs` 正数加时、负数减时。

### 其他【实测】

| 接口 | 形状 |
| --- | --- |
| `/api/allPostMeta.json` | 数组：`{id,title,description,published(ms),category,password}` |
| `/api/dynamic.json` | 数组：`{id,published(ms),html,images[],searchText,pinned,location}` |
| `/rss.xml` `/atom.xml` `/sitemap-index.xml` | 标准订阅 / 站点地图 |
| `GET /live-timer-api/{health,state}` | 计时器控制 API（`/ingest` 为 POST 入口；口令机制见 `docs/live-timer.md`） |

### B 站原始接口（自行取实时数据）

```
https://api.live.bilibili.com/room/v1/Room/get_info?room_id=1750753391
```

**必须**带 `User-Agent` + `Referer: https://live.bilibili.com/`；**不要**带外站 `Origin`（会 403）【实测】。
粉丝数同响应里的 `attention`，或用 `https://api.bilibili.com/x/relation/stat?vmid=525972018`。

---

## 6. 新功能的三种通用接入方案（适用于任何"机器人 ↔ 网页"需求）

### 方案 A（推荐，最灵活）：宿主机小服务 + nginx 反代 + 静态页 fetch

与现有 `live-timer` 完全同构，是本机**已验证**的模式：

```
新服务（systemd，Node/Python/Go）→ 状态 JSON / HTTP API
        ↓ nginx: location /your-api/ { proxy_pass http://127.0.0.1:88XX/; }
网页（Astro 页面 + client:load 的 Svelte 组件）→ fetch('/your-api/...')
```

**照抄清单**：`deploy/server/live-timer/{live-timer.mjs, live-timer.service, install-live-timer.sh}` +
`src/components/pages/live-timer/*` + `docs/live-timer.md`。

### 方案 B：文件写进 web 根（像 `/api/live-status.json`）

- 写 `/var/www/myqian-bao.top/api/xxx.json`，权限 `644`（nginx worker 是 `www-data`）
- **必须**在 `deploy/server/pull-site.sh` 的 rsync 排除列表加 `--exclude='api/xxx.json'`，**并且**
  同步更新服务器上的 `/usr/local/bin/site-pull.sh`（线上跑的是这份）

### 方案 C：机器人提交 GitHub，构建时烘焙

只有当数据必须进构建产物时才需要：要一枚 **`contents: write`** 新令牌（现有 PAT 只有 `actions: write`，
在 `/etc/live-data-dispatch/token`），且每次触发 2–3 分钟构建 + 一次拉取窗口。

---

## 7. ★ 一起看视频（ZViewer）——本次新功能

### 7.1 目标与硬约束

- 目标：**在浏览器网页里**和几个人一起看视频，观看方尽量不用装复杂软件。
- **硬约束：服务器出口 2 Mbps ≈ 250 KB/s，全体观众共享，另有流量包** 【用户调研】。
  跑满 ≈ **0.9 GB/小时 → 21 GB/天 → ~650 GB/月**。

码率换算（决定了"能不能中转"）【用户调研】：

| 清晰度 | 码率 | 服务器中转能带几个人 |
| --- | --- | --- |
| 480P | 0.6–1 Mbps | 1–2 人 |
| 720P | 1.5–2.5 Mbps | 1 人（且吃满） |
| 1080P | 3–6 Mbps | 0 人 |

⇒ **结论：媒体面必须尽量直连；服务器只做控制面（时间戳/信令）+ 必要的少量中转。**

### 7.2 ZViewer 关键事实【用户调研，未独立复核】

- **技术栈**：Go 单进程后端 + React 18 SPA + SQLite（WAL）；**端口 3333** 统一承载页面/API/WebSocket/`/signal`/`/live`；
  另 3334/tcp（OBS RTMP 推流）、3333/udp 与 3337/tcp（语音/共享媒体面，仅旧链路）。
- **数据目录**：`config/` 下 `dev.sqlite`、`piik-rooms.sqlite`、`ssl/`、`uploads/`、`media/`。
- **默认账号 `root/root`**，生产必须改；建议显式设 `JWT_ACCESS_SECRET` / `JWT_REFRESH_SECRET`；
  云主机 NAT 场景建议设 `SHARE_MEDIA_PUBLIC_IP`。
- **浏览器要求 Chromium 130+**（Chrome/Edge）；Safari / Firefox 对 MSE/MKV 支持不完整。
- **同步机制（说明控制面极小）**：房主每 **5 秒**发一次心跳 `{currentTime,isPlaying,playbackRate}`，
  play/pause/seek/rate 时立刻广播；观众本地外推；偏差 ≤3s 忽略、≤6s 用 0.1 倍速软追、>6s 硬 seek；
  房主掉线后服务器每 2s 用同样公式广播。
- **媒体面谁必须走服务器**：

  | 片源 | 路径 | 服务器带宽 |
  | --- | --- | --- |
  | B 站普通视频（DASH `.m4s`） | 强制 `/api/stream/proxy` | 全量中转 |
  | B 站番剧/影视（PGC MP4） | 强制代理（要注入 B 站 Referer） | 全量中转 |
  | B 站 MP4 直链（≤720P） | 先直连，失败回退代理 | 多数 0 |
  | 自有 MP4/m3u8（HTTPS + CORS） | 浏览器直连 | ≈0 |
  | WebDAV / AList / OpenList 签名直链 | 直连（服务器只下发 URL） | ≈0 |
  | Emby / Jellyfin | 直连（转码在 Emby 侧） | ≈0 |
  | **ZViewer CLI 本地代理** | 浏览器 → 127.0.0.1 CLI → B 站 | **0** |
  | 语音 / 屏幕共享 | WebRTC 成员直连 | **0** |
  | OBS 推流 | RTMP 进服务器 → `/live` 分发 | 上行 1 份 + 下行 N 份 |

  B 站绕不过去的原因：防盗链要 `Referer: bilibili.com`（浏览器 JS 不能伪造）、媒体域名无 CORS、
  解析用的是房主 Cookie。
- **部署**：官方推荐 Docker + 反代做 HTTPS（内置 ACME 只适合测试）；**最新 tag 5.2.4**；
  许可证有出入（README 写 MIT、文档站写 CC BY-NC-SA，**以仓库 LICENSE 为准，非商用**）。

### 7.3 推荐组合（按用户笔记的 A/B/C/D）

| 方案 | 做法 | 适合 | 代价 |
| --- | --- | --- | --- |
| **A** | ZViewer + 观众用 **CLI 或手机 App** 本地拉流 | B 站党 | 观众要装点东西；服务器带宽≈0 |
| **B** | ZViewer + **自有片库直链**（WebDAV/OpenList/Emby + HTTPS + CORS） | 有自己片库 | 片库不能放这台 2 Mbps 机器上 |
| **C** | 硬要服务器中转 | 临时 | 锁 480P + 房间限 1–2 人 |
| **D** | 把 ZViewer 搬到大上行机器（家宽/NAS）+ IPv6/EasyTier | 长期 | 架构变复杂；**不要 FRP 回源**（又绕回 2 Mbps），**Cloudflare Tunnel 不适合长期代理视频**（免费条款禁止） |

→ 需要用户拍板：**片源以 B 站为主还是自有片库？观众能否接受装 App/CLI？**

### 7.4 建议的部署落点（还没做，供落地时用）

- 目录：**`/opt/zviewer/`**（web 根之外，满足铁律 1），`docker-compose.yml` + 数据挂在 `/opt/zviewer/config/`。
- 端口：**只经 nginx 暴露 3333（HTTPS）**；3334/tcp 仅在需要 OBS 推流时开，并限制来源 IP / 安全组；
  3333/udp 与 3337/tcp **不要对外开**。
- 内存：Go 进程 + SQLite 约几十 MB，当前可用内存 640 MB~1.1 GB，**能跑**；但要和 AstrBot 的峰值错开。
- **推荐用子域名**（如 `watch.myqian-bao.top`）而不是路径反代：ZViewer 是 SPA + 绝对路径 WS（`/ws`、`/signal`），
  路径前缀反代会踩 base path；子域名只需加一条 DNS + `certbot --nginx -d watch.myqian-bao.top`。
  （子域名是否需要单独备案 **【需确认】**，通常随主域名。）
- nginx 反代**必须带 WebSocket 升级头**（现有 `live-timer` 那段是纯 HTTP，没有 Upgrade，不能照抄）：

```nginx
location / {
    proxy_pass http://127.0.0.1:3333;
    proxy_http_version 1.1;
    proxy_set_header Upgrade $http_upgrade;
    proxy_set_header Connection "upgrade";
    proxy_set_header Host $host;
    proxy_set_header X-Real-IP $remote_addr;
    proxy_read_timeout 3600s;   # 一起看会长时间挂 WS
    proxy_send_timeout 3600s;
}
# 静态资源与页面可加缓存，WS 路径（/ws /signal）不要缓存
```

- 改完必须 `nginx -t && systemctl reload nginx`；**先备份** `cp -a /etc/nginx/sites-enabled/default{,.bak.$(date +%s)}`。

### 7.5 与网站联动

- 站点是纯静态的，**不能**承载一起看的媒体；最多做「入口页 / 房间列表」：
  - 页面：新增 `src/pages/watch.astro`（或复用 `live-timer` 那套模式），客户端 fetch 房间列表。
  - 数据：nginx 反向代理一段只读 API，例如 `location /watch-api/ { proxy_pass http://127.0.0.1:3333/api/; }`。
- **不要在 web 根放 ZViewer 的任何数据/上传**（会被 rsync 删）。
- 若要做「房间列表进构建产物」，才需要方案 C（GitHub 提交），一般不必要。

### 7.6 与 QQ 机器人联动

- AstrBot 容器内的插件要调 ZViewer，三种路径：
  1. **走公网 HTTPS**（`https://watch.myqian-bao.top/api/...`）——推荐，最简单、最安全；
  2. **同一 docker 网络**：把 ZViewer 接进 `astrbot` 网络，用容器名访问（最干净，需改 compose）；
  3. **走宿主机网关 `172.18.0.1:3333`**——需要 ZViewer 监听 `0.0.0.0`（否则容器到宿主 127.0.0.1 是容器自己）【实测网关值】。
- 典型玩法：群友 `@bot 一起看 <链接>` → bot 调 API 建房 → 回「房间链接 + 口令」→ 大家点开网页进房。
- 注意 QQ 风控：群发要限速、别 @全体；主动推送复用插件已有的发送封装。
- 插件改动安全流程：改文件 → 热重载（若插件支持）→ 否则 `docker restart astrbot`（先在群里说一声）。

### 7.7 怎么验证"媒体没走服务器"（交付时必须验）

```bash
# 1) 看网卡实时速率：一起看开始后，eth0 出方向应几乎不动
command -v iftop >/dev/null || echo "装 iftop/nload 再看"   # 【需确认是否已装】
# 2) 确认没有命中代理：ZViewer 的 /api/stream/proxy 不该有访问
#    看 nginx 日志（若代理走 nginx）或 ZViewer 自己的日志
# 3) ZViewer 页面里看每个房间当前是"直连 / 代理"模式
# 4) 对比开机流量：服务器 eth0 已发 27.1 GB（2026-12-06），跑一集后差值为 0 才合格
```

---

## 8. AstrBot 集成要点

- **容器**：`docker ps` → `astrbot`；进入 `docker exec -it astrbot sh`
- **插件目录**（容器内）：`/AstrBot/data/plugins/<name>/`；`main.py` + `requirements.txt` + `_conf_schema.json`
- **Python** 3.12.14；**容器内 node v24.20**（有插件用 node 起子进程）
- **现有插件（18 个目录，节选）**：`astrbot_plugin_amagi_douyin_push`（抖音推送 + amagi bridge）、
  `astrbot_plugin_bilibili`、`astrbot_plugin_bili_live_music`、`astrbot_plugin_bili_scroll`、
  `astrbot_plugin_tsserver_relay`、`astrbot_plugin_group_chat_plus`、`astrbot_plugin_qqadmin`、
  `astrbot_plugin_self_learning`、`astrbot_plugin_livingmemory`、`meme_manager`…
- **数据/配置**（容器内）：`/AstrBot/data/{config, data_v4.db, cmd_config.json}`；Dashboard `:6185`
- **NapCat**：容器内 `/app/napcat/config/onebot11_*.json`，以 WS client 连 `ws://astrbot:6199/ws`
  （配置里有 token，**不要在文档/聊天里贴**）
- **日志**：`docker logs -f --tail 200 astrbot` / `docker logs -f napcat`

---

## 9. 已知坑（都真踩过）

| 坑 | 现象 | 处理 |
| --- | --- | --- |
| web 根被整体覆盖 | 自己写的文件突然消失 | 铁律 1；`live-timer` 因每秒重写才"幸存" |
| GitHub → 服务器抖动 | 部署滞后数小时，`site-pull` 大量 `curl: (28)` | `SITE_FORCE=1 /usr/local/bin/site-pull.sh` 强拉 |
| 拉取偶发超时 | 日志里 `curl: (28)`，但下一轮会补上 | 多数能自愈；持续失败才手动 `SITE_FORCE=1 site-pull.sh` |
| 拉取间隔被改 | 只剩基础 unit 的 10 分钟 | 见 §3 的 drop-in |
| `sh` 是 dash | `read -s: Illegal option` | 用 `bash -c` |
| B 站接口 403 | 匿名请求被拒 | 带 `User-Agent` + `Referer`，**不带 Origin** |
| B 站 `live_time` 是北京时间裸串 | 不加处理差 8 小时（直播记到第二天、时长 0） | 参考 `scripts/live-data/collect.mjs` 的 `parsePlatformTime` |
| 暗色文字变暗 | 组件用了 `--deep-text` | 已在 `src/styles/variables.styl` 修好，新组件沿用主题变量 |
| 服务器跑重型任务 | 2C2G 会 OOM（AstrBot/TS3 常驻） | **不要**在服务器 `pnpm build`、不要跑无头浏览器 |
| 配置文案不一致 | 网页写 `/etc/live-timer/config.json`，实际 `/var/lib/live-timer/config.json` | 以 systemd unit 的 `LIVE_TIMER_CONFIG` 为准 |
| nginx 两个 server 块不继承 | 改了 80 忘了 443 | 两边都要改，改完 `nginx -t` |
| WS 反代漏 Upgrade 头 | 页面能开、一起看连不上 | 见 §7.4 的配置 |

---

## 10. 需要向用户确认（做之前先问清）

1. 一起看的**片源**以什么为主：B 站？自有片库（NAS/WebDAV/Emby）？两者都要？
2. 观众能否接受**装 ZViewer CLI 或手机 App**（方案 A）？若必须纯浏览器 → 只能方案 B/C，且要接受片源/画质限制。
3. 用**子域名**（`watch.myqian-bao.top`）还是路径反代？（推荐子域名）
4. 是否需要 OBS 推流（要不要开 3334）？
5. 服务器侧的改动边界：能否新增 systemd 服务 / docker 容器 / nginx location？
6. 流量预算：每月可用多少 GB？（决定能不能做任何中转）

---

## 11. 常用命令速查

```bash
# —— 网站/部署 ——
systemctl status site-pull.timer live-status-poller.timer live-data-dispatch.timer
journalctl -u site-pull.service -n 50 --no-pager
SITE_FORCE=1 /usr/local/bin/site-pull.sh          # 强制同步一次
nginx -t && systemctl reload nginx

# —— 现有自建服务 ——
systemctl status live-timer.service live-timer-listener.service
journalctl -u live-timer.service -f
curl -s http://127.0.0.1:8848/health
curl -s http://127.0.0.1/api/live-status.json
curl -s http://127.0.0.1/api/live-timer.json

# —— 容器 ——
docker ps
docker logs --tail 200 astrbot
docker exec -it astrbot sh
docker network inspect astrbot --format '{{range .IPAM.Config}}{{.Subnet}} 网关={{.Gateway}}{{end}}'

# —— 站点自测 ——
curl -sI http://127.0.0.1/live-timer/ | head -3
curl -sI https://myqian-bao.top/ | head -3
```

---

## 12. 交付要求

- 新代码**优先落仓库**：`deploy/server/` 放脚本与 unit、`src/` 放页面组件、`docs/` 放说明，方便复现与回滚。
- 服务器上的手工改动**必须同步回仓库**（`/usr/local/bin` 里 `live-timer.mjs` 已有 10+ 个 `.bak`，是历史遗留，别再这样）。
- 每新增一个「服务器写、网页读」的数据文件，登记到排除逻辑与 `docs/`。
- 涉及 QQ 发送、直播间监听、礼物计时的改动，先在测试群验证再上主群。
- 涉及媒体中转的改动，**上线前先按 §7.7 验证服务器出口流量为 0**，否则会烧光流量包。
