# 把这个 fork 发布到 GitHub（AGPL-3.0 要求公开源码）

本目录的两个仓库都要公开：

| 仓库 | 内容 | GitHub 地址 |
|---|---|---|
| 主仓库 | RustDesk 客户端 fork + `deploy/` + `api-server/` | https://github.com/topgadget/RemoteDesk |
| 子模块 | 客户端与 rustdesk-server 共用的协议库 | https://github.com/topgadget/rustdesk_hbb_common |

注意子模块 fork 的名字带 `rustdesk_` 前缀（**rustdesk_hbb_common**），不是 hbb_common——
前缀表明出处，避免和上游仓库名混淆。

`libs/hbb_common` 是 git submodule，`.gitmodules` 里的 url 已改为
`https://github.com/topgadget/rustdesk_hbb_common.git`。不改的话，别人 clone 主仓库后
`git submodule update` 会去拉上游 hbb_common，拿不到我们的端点提交，卡在这一步。

---

## 0. 建仓（API 或网页，都保持空仓库）

两个仓库已于 2026-12-23 经 api.github.com 创建（topgadget 账号，token 带 repo scope），
都是 **public**、**auto_init=false**（不初始化 README / .gitignore / LICENSE），
API 回读 size=0、default_branch=main（还没有提交）。网页建仓时同样不要勾选
"Initialize this repository with a README"，保持空仓库，后面直接推我们的历史。

> 本机 github.com 直连不通（curl 超时），但 api.github.com 直连正常；
> git 操作走 insteadOf 代理改写，两个通道互不影响。

## 1. 本地 remote（已配置好）

```bash
# 主仓库
git remote rename origin gitee     # 原 origin 是 gitee 镜像，改名保留
git remote add upstream https://github.com/rustdesk/rustdesk.git
git remote add origin   https://github.com/topgadget/RemoteDesk.git

# 子模块
cd libs/hbb_common
git remote set-url origin https://github.com/topgadget/rustdesk_hbb_common.git
```

为什么这样分：
- 原 `origin` 指向 `https://gitee.com/mirrors/rustdesk.git`，是**加速镜像**，
  适合 clone/fetch，但长期不该当上游用；保留为 `gitee`，供 `git fetch --unshallow`
  和拉全量历史用；
- `upstream` 指向真正的 GitHub 上游 `rustdesk/rustdesk`，供以后 `git merge upstream/master`；
- `origin` 指向自己的 fork，是 push 目标。

> remote URL 里**不要**手写代理前缀：本机有两条 insteadOf 规则（全局 `gh-proxy.com`、
> 仓库 local `ghproxy.net`），git fetch 时自动把 `https://github.com/` 改写成代理地址。
> `git remote -v` 显示成代理地址是展开后的展示效果；config 里存的是裸 github.com 地址，
> 用 `git config --get remote.origin.url` 核实。

## 2. 作者身份改写（已做）

主仓库上游 base 之上的 9 个 hdmp 提交、子模块的 3 个提交，author + committer
统一改写为：

    Foster <17593087+topgadget@users.noreply.github.com>

`17593087+topgadget@users.noreply.github.com` 是 GitHub 官方 noreply 格式
（17593087 是 topgadget 的 user id），GitHub 会自动关联到账号，提交显示头像、计入贡献图。

做法：`git filter-branch --env-filter` 加范围限定（只改 base 之上的提交），
先子模块、后主仓库；主仓库另用 `--index-filter` 把 `libs/hbb_common` 的 gitlink
同步成子模块改写后的新 sha。上游 base 提交 `e52d5a3`（主仓库）/ `4aa4ed2`（子模块）
及其祖先不动。改写前两个仓库各留了 `backup-pre-rewrite` 分支作回滚点。

旧 → 新 sha 对照：

| 仓库 | 旧 sha | 新 sha | 主题 |
|---|---|---|---|
| 主 | d227544 | 2f2da34 | feat(hdmp): Phase 1 rebrand |
| 主 | 1d90b12 | 64e7542 | docs(hdmp): rename + fork steps + build traps |
| 主 | 5821a22 | ecab79a | fix(hdmp): RS_PUB_KEY raw 32-byte key |
| 主 | 2b49a47 | 89d97d1 | chore(hdmp): record submodule sha |
| 主 | 4583a3a | c29f8fb | docs(hdmp): non-greppable literals |
| 主 | f57eefe | 64b68f7 | fix(hdmp): patch as UTF-8 |
| 主 | 1e55057 | c4aeff1 | fix(hdmp): setup-server.sh raw key |
| 主 | 453401b | 00a8d6e | fix(hdmp): build-windows.ps1 BOM |
| 主 | d82f759 | 5c31bb3 | fix(hdmp): setup-docs.sh proxy |
| 子模块 | 78e6d01 | 219206b | feat(hdmp): self-hosted endpoints |
| 子模块 | 0369773 | da27951 | fix(hdmp): RS_PUB_KEY raw |
| 子模块 | da27951 | c385711 | docs(hdmp): auto-update off explicit |
| 子模块 | c385711 | ce18523 | chore(hdmp): AGPL license |

**改写历史后子模块 sha 会变，以下三处必须同步**：
1. 主仓库 gitlink（`git ls-tree HEAD libs/hbb_common`）——改写时用 index-filter 同步；
2. 本文件记录的子模块 sha 示例（§3）——手工更新；
3. `deploy/patches/hbb_common-phase1.patch` 的 `From <sha>` 行——format-patch 重新生成。

三处漏任何一处，别人 clone 都会拿到 GitHub 上不存在的 submodule commit。

## 3. 推送顺序（2026-12-24 已执行）

先推子模块、再推主仓库——主仓库的 gitlink 指向子模块提交，它必须先存在于 GitHub，
否则别人 `git submodule update` 失败：

```bash
cd libs/hbb_common
git push -u origin feature/hdmp-phase1          # 4aa4ed2 + 219206b + da27951 + c385711 + ce18523
cd ../..
git push -u origin feature/hdmp-phase1-rebrand
```

> 本机执行注记：insteadOf 把 URL 改写成代理 host（实际生效的是全局那条
> gh-proxy.com），GCM 按代理 host 找凭据、找不到会弹交互窗或直接失败；
> 执行时设 `GIT_TERMINAL_PROMPT=0`、`GCM_INTERACTIVE=never`，并用
> `-c "http.https://<代理host>/.extraheader=Authorization: Basic <b64(user:token)>"`
> 显式带认证。

**push 前先确认体积/对象数**：

```bash
git count-objects -vH                         # pack 体积
git rev-list --objects HEAD | wc -l           # HEAD 可达对象数
```

现状（2026-12-24，方案 B 已执行）：两个仓库原先都是浅克隆（主仓库浅边界
`e52d5a3`、18 个提交、7.6 MiB；子模块浅边界 `4aa4ed2`、4 个提交）。浅克隆
直接推会失败：thin pack 引用了边界提交的父对象 `4bc7c921`，而空远端没有它
（`remote: fatal: did not receive expected object 4bc7c921...`）。已分别
`git fetch --unshallow`（主仓库走 gitee——其 master 头恰为 `e52d5a3`，历史
越过浅边界；子模块走 upstream）补全：主仓库 11860 个提交、pack 63.57 MiB，
子模块 498 个提交、pack 1.06 MiB，`git fsck` 无缺失对象。选 B 而非按浅历史
截断推送：GitHub 上是完整历史，将来 `git merge upstream/master` 同步上游
不用重新拉历史。

只推分支，不要用 `--all` / `--tags`，避免把 `backup-pre-rewrite`、`refs/original/*` 推上去。

> 推完确认默认分支：两仓目前 default_branch=main 但没有提交；GitHub 一般会把
> 默认分支设为首个推上去的分支，若不是，用 API
> `PATCH /repos/topgadget/<repo> {"default_branch":"<分支>"}` 调整。

## 4. 干净 checkout 验证

```bash
git clone --recurse-submodules https://github.com/topgadget/RemoteDesk.git rd-verify
cd rd-verify
git submodule status          # 必须是 ce18523d...，不是上游的 sha
```

## 5. 备份：把 submodule 改动同时存成 patch

`deploy/patches/hbb_common-phase1.patch` 是 `libs/hbb_common` 上 `feature/hdmp-phase1`
分支四个提交的 `git format-patch` 输出，**单个 UTF-8 文件**，内含 `[PATCH 1/4]`、`[PATCH 2/4]`、
`[PATCH 3/4]` 与 `[PATCH 4/4]`。其中四行 `From` 是当前子模块 sha（219206b / da27951 / c385711 / ce18523）。
即使 submodule 出了岔子，也可以这样重建：

```bash
cd libs/hbb_common
git checkout main
git am ../../deploy/patches/hbb_common-phase1.patch
```

重新生成时用 `cmd /c` 重定向，**不要**用 PowerShell 5.1 的 `>`：

```bash
cmd /c "git format-patch 4aa4ed2..feature/hdmp-phase1 --stdout > ../../deploy/patches/hbb_common-phase1.patch"
```

PowerShell 5.1 的 `>` 会按 UTF-16LE + BOM 写文件，git 随即把它判成二进制
（`git diff --stat` 显示 `Bin`，`git am` 报 "Patch format detection failed"）。
`cmd` 的重定向是原始字节透传，git 写出来的就是 UTF-8。

---

## 注意事项

- **不要**把 `upstream` 直接改成自己的 fork 后再 `git pull upstream`：
  上游用 `master` 分支，我们自己维护 `feature/hdmp-phase1` / `feature/hdmp-phase1-rebrand`，
  两条线并行更清楚。
- 以后同步上游：在主仓库 `git merge upstream/master`。冲突高发点是 `libs/hbb_common`
  （submodule 冲突要用 `git submodule update --remote` 解决）和 `src/lang/`（上游经常改文案）。
  注意本地目前是浅克隆，merge 上游前先 `git fetch --unshallow`。
- AGPL-3.0 §13：把客户端装到同事机器上让其远程连入，就构成"通过网络与之交互的用户"，
  他们有权从本仓库拿到对应源码。因此仓库必须**公开可见**（两仓现已 public）。
- 仓库描述里已写明这是上游的 fork、上游地址、以及本部署的端点，方便第三方理解差异。