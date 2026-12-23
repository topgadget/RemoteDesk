# 把这个 fork 发布到 GitHub（AGPL-3.0 要求公开源码）

本目录的两个仓库都要公开：

| 仓库 | 内容 | 现状 |
|---|---|---|
| `RemoteDesk`（主仓库） | RustDesk 客户端 fork + `deploy/` + `api-server/` | 本地分支 `feature/hdmp-phase1-rebrand`，**未推送** |
| `hbb_common`（子模块） | 客户端与 rustdesk-server 共用的协议库 | 本地分支 `feature/hdmp-phase1`，**未推送** |

`libs/hbb_common` 是 git submodule，指向 `https://github.com/rustdesk/hbb_common`。
不改成自己的 fork，别人 clone 主仓库时会在 submodule 这一步卡住。

---

## 1. 建 hbb_common 的 fork

在 GitHub 上 fork `rustdesk/hbb_common` 到你的账号，例如 `<你的账号>/hbb_common`，
然后在本地：

```bash
cd libs/hbb_common

# 先把改动提交在本地分支上（本仓库已提交：feature/hdmp-phase1）
git log --oneline -1

# 把 origin 指向自己的 fork
git remote set-url origin https://github.com/<你的账号>/hbb_common.git

# 推送
git push -u origin feature/hdmp-phase1
```

> 如果本机已经配置了国内代理（`git config --global url."https://gh-proxy.com/https://github.com/".insteadOf "https://github.com/"`），
> 上面的 `set-url` 要写成未加代理的地址，否则 push 会被改写到 gh-proxy。
> 稳妥做法：先 `git config --global --unset url."https://gh-proxy.com/https://github.com/".insteadOf`，push 完再装回去。

推完之后可以顺手把 `main` 也推上去（`git push origin main`），这样 `git submodule update --remote` 能拿到主线。

## 2. 主仓库指向自己的 hbb_common fork

回到主仓库：

```bash
cd ../..

# 改 submodule 的 URL 记录（.gitmodules）
git config -f .gitmodules submodule.libs/hbb_common.url https://github.com/<你的账号>/hbb_common.git

# 确认 submodule 指针指向我们的提交
git submodule status
#   0369773c110e54ab256e90017d310ad208cbb1ff libs/hbb_common (heads/feature/hdmp-phase1)
```

如果 `.gitmodules` 里的 URL 改了但 `git submodule status` 仍显示旧的 sha，
执行 `git submodule sync` 让 git 用 `.gitmodules` 覆盖 `config` 里记录的 URL。

## 3. 推主仓库

```bash
git remote rename origin upstream      # 上游 RustDesk，改名保留以便以后 merge
git remote add origin https://github.com/<你的账号>/RemoteDesk.git
git push -u origin feature/hdmp-phase1-rebrand
```

## 4. 干净 checkout 验证

```bash
git clone --recurse-submodules https://github.com/<你的账号>/RemoteDesk.git rd-verify
cd rd-verify
git submodule status          # 必须是我们的 sha，不是 upstream 的
```

## 5. 备份：把 submodule 改动同时存成 patch

`deploy/patches/hbb_common-phase1.patch` 是 `libs/hbb_common` 上 `feature/hdmp-phase1`
分支两个提交的 `git format-patch` 输出，**单个 UTF-8 文件**，内含 `[PATCH 1/2]` 与 `[PATCH 2/2]`。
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

- **不要**把 upstream 的 `origin` 直接改成自己的 fork 后再 `git pull upstream`。
  上游用的是 `main` 分支，我们自己维护 `feature/hdmp-phase1`，两条线并行更清楚。
- 以后同步上游：在主仓库 `git merge upstream/master`。
  冲突高发点是 `libs/hbb_common`（submodule 冲突要用 `git submodule update --remote` 解决）
  和 `src/lang/`（上游经常改文案）。
- AGPL-3.0 §13：把客户端装到同事机器上让其远程连入，就构成"通过网络与之交互的用户"，
  他们有权从本仓库拿到对应源码。因此仓库必须**公开可见**。
- 仓库描述里写清楚这是上游的 fork、上游地址、以及本部署的端点，方便第三方理解差异。
