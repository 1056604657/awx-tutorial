# 用 AWX 管理 A、B 两台机器

**第一次只看这一页，按顺序完成安装、双机测试、交给同事使用。** 你会得到一个网页，点一次按钮就能看到两台机器各自的主机名、登录用户和磁盘用量。

| 位置 | 做什么 |
|---|---|
| 机器 A（空机） | 在这里执行下面的命令。A 同时是第一台测试机 |
| 机器 B（已有 GitLab） | 存放私有仓库，同时是第二台测试机。测试用普通用户读取系统信息 |
| 现有 K8s | 运行 AWX 网页和自带 Ansible 的执行环境 |
| 百度云 PostgreSQL | 保存 AWX 的账号、配置、凭据和作业记录 |

## 第一步　在 A 上操作，把 AWX 装到 K8s

以下按 A 使用 Ubuntu 24.04、两台 Linux 的 SSH 端口都是 22 编写。**不用预装 Ansible，不用准备云 API 密钥、Docker 或 GitLab Runner。** 开始前请确认三件事。

- **集群**　请管理员在 A 上配好 kubectl 和 kubeconfig，当前账号可创建 namespace、CRD 和 RBAC，集群可拉取 AWX 镜像。已有 AWX 的集群先让管理员核对版本。以下按新装操作。
- **数据库**　请 DBA 在百度云 PostgreSQL 准备专用空库和可建表的账号，开启 TLS。拿到内网读写域名、端口、库名、账号和密码。密码避开引号与反斜杠。
- **网络**　A 能访问 B 的 SSH、GitLab、GitHub、Python 包源和 Ansible Galaxy。K8s 的实际作业网络能访问 A、B 的 SSH，能解析并访问 GitLab HTTPS，也能连接数据库。

<details>
<summary>A 是空机，还没有 kubectl 怎么办？</summary>

向集群管理员索取可信的 kubeconfig 和集群版本。在 A 执行 `mkdir -p -m 700 ~/.kube`，将配置通过安全通道放到 A 的 `~/.kube/config`，仅本人可读。下面在 A 的 Bash 里安装同版本的 kubectl，按提示输入版本（包含 v 和补丁号）。如果已有配置，先核对当前集群，避免覆盖。

```bash
(
  set -eu
  sudo apt-get update
  sudo apt-get install -y curl ca-certificates
  chmod 600 ~/.kube/config
  read -rp '集群版本，如 v1.32.3：' version
  cd "$(mktemp -d)"
  base="https://dl.k8s.io/release/$version/bin/linux/$(dpkg --print-architecture)"
  curl -fsSLO "$base/kubectl"
  curl -fsSLO "$base/kubectl.sha256"
  echo "$(cat kubectl.sha256)  kubectl" | sha256sum --check
  sudo install -m 0755 kubectl /usr/local/bin/kubectl
  kubectl config current-context
  kubectl get nodes
)
```

</details>

**在 A 的终端 1** 登录有 sudo 权限的账号，执行以下命令。脚本会显示当前集群，核对无误后输入 `awx`，再按提示填写数据库信息。密码输入时屏幕不回显，连接信息写入集群中的 Secret。脚本只连接外部 PostgreSQL。

```bash
sudo apt-get update
sudo apt-get install -y git python3 python3-venv openssh-client openssh-server
sudo systemctl enable --now ssh
cd ~
git clone https://github.com/1056604657/awx-tutorial.git
cd awx-tutorial
./start install
```

看到 Web 和 Task 就绪后，在同一终端读取初始密码并开启网页转发。记下密码，保持这个终端开着。

```bash
kubectl -n awx get secret awx-admin-password -o jsonpath='{.data.password}' | base64 -d; echo
kubectl -n awx port-forward --address 127.0.0.1 svc/awx-service 8043:80
```

**在你自己的电脑上** 打开终端，把下面的账号和地址换成登录 A 所用的值，建立隧道并保持连接。

```bash
ssh -N -L 8043:127.0.0.1:8043 你的用户名@机器A的IP
```

**过关标志**　电脑浏览器打开 [AWX 登录页](http://127.0.0.1:8043)，用 `admin` 和刚才的密码登录。此时页面上的项目和模板交给第二步创建。

## 第二步　让 AWX 在 A、B 上跑同一个脚本

**保持第一步的两个转发窗口开着。** 先确认 A 能登录 B，再把代码放进 GitLab。下面每次只复制一个代码框，成功后再继续。

### 2.1 在 B 上查用户名和主机指纹

打开百度云控制台（或你平时用来管理 B 的控制台），找到**装了 GitLab 的那台服务器 B**，点「远程连接」进入 Linux 终端。用平时管理 B 的系统账号登录。这里不用打开 GitLab 网页。

```bash
whoami
hostname
hostname -I
python3 --version
if systemctl is-active --quiet ssh || systemctl is-active --quiet sshd; then echo "SSH 正在运行"; else echo "请检查 SSH 服务"; fi
ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub
```

- 前三行依次是 **B 的登录用户名、主机名、IP 地址**。有多个 IP 时，用云控制台显示的 B 内网 IPv4。
- 接着应看到 `Python 3.x.x` 和 `SSH 正在运行`。最后一行形如 `256 SHA256:abc… 主机名 (ED25519)`。保留这个窗口，稍后要核对 `SHA256:` 开头的完整字符串。这条命令只显示指纹，不会更换密钥。
- 如果缺少 Python、SSH 服务或公钥文件，先请 B 的管理员检查。若你只有 GitLab 网页账号，请管理员提供一个能从 A 登录 B、能用 `sudo` 执行管理命令的 Linux 账号。

### 2.2 在 A 上试着登录 B

在自己电脑上**再开一个终端**。用第一步连接 A 时的用户名和地址，执行 `ssh 你的用户名@机器A的IP`。例如 `ssh ubuntu@10.0.0.11`。如果一直用云控制台，直接再打开一个 A 的登录窗口。

在 **A 的新终端**中执行下面这段。按提示输入 B 的信息，例如 `10.0.0.12` 和 `ubuntu`。请填你在 2.1 查到的真实值。

```bash
(
  read -rp 'B 的内网 IPv4：' b_ip
  read -rp 'B 的 Linux 登录用户名：' b_user
  ssh -t -o HostKeyAlgorithms=ssh-ed25519 "$b_user@$b_ip" 'hostname && whoami && sudo id -u'
)
```

1. 首次连接可能询问 `Are you sure you want to continue connecting`。把上方的 `SHA256:…` 与 2.1 对照，完整一致才输入 `yes`。不一致就按 Ctrl+C 停下，核对 IP 和服务器身份。
2. 如果出现 `密码` 或 `password` 提示，输入 **B 的 Linux 账号密码**。输入时不会显示字符。使用已授权的 SSH 密钥时可能跳过登录密码。
3. **看到 B 的主机名、用户名和数字 `0` 就通过了。** 命令会自动回到 A。后续所有命令都在这个窗口执行。

<details>
<summary>没有看到 0，怎么办？</summary>

- `Connection timed out` 或 `Connection refused`。检查 A 到 B 内网 IP 的 TCP 22 端口、安全组和 B 的 SSH 服务。
- `Permission denied (publickey)`。B 只接受密钥时，A 需要已有的登录授权。请管理员为 A 上的管理账号配置到 B 的 SSH 登录，完成后重试。后面新建的 `awx_pilot` 密钥供 AWX 作业使用。
- `not in the sudoers file` 或提示无权执行。请 B 的管理员用获准的管理账号完成授权。

</details>

### 2.3 在浏览器准备 GitLab 项目

已有私有空项目就直接打开它。否则在 GitLab 点 New project → Create blank project，名称填 `awx-ops`，可见性选 Private，取消勾选初始化 README，再点 Create project。

| 要保存的内容 | 在哪里找 | 何时用 |
|---|---|---|
| 项目 HTTPS 地址 | 项目首页 → Code → Clone with HTTPS，点复制 | 下一步在 A 设置仓库地址 |
| 个人访问令牌 | 右上角头像 → Edit profile → Access tokens → Add new token，填写名称和有效期，勾选 `write_repository`，创建后复制 | 你向 GitLab 推送代码时当密码用，个人账号需有项目写权限 |
| 只读令牌的用户名和令牌值 | 项目 Settings → Repository → Deploy tokens，名称填 `awx-read`，只勾选 `read_repository`，创建后保存系统显示的 **Username 和 Token** | AWX 读取代码时用 |

令牌只在创建时显示一次，请存到密码管理器。不要把令牌写进仓库地址或代码。

### 2.4 在 A 上准备两台机器

回到刚才看到数字 `0` 的终端。执行下面这段，提示时粘贴项目 HTTPS 地址并回车。

```bash
cd ~/awx-tutorial && (
  read -rp '粘贴 GitLab 项目的 HTTPS 地址：' repo
  git remote set-url origin "$repo" && git remote -v
)
```

确认 `fetch` 和 `push` 两行都指向你们的**私有 GitLab 项目**。如果还显示 `github.com`，先停下检查地址。接下来会创建或复用两台机器上的 `awxops` 账号并添加登录公钥。若已有这个账号，先确认它是专用的低权限账号。

```bash
./start prepare
```

按顺序填 A 的内网 IPv4、B 的内网 IPv4、2.2 登录 B 的用户名。看到 `Enter passphrase` 时，给新生成的 AWX 密钥设置一个口令，再输一次确认并保存。若提示 `[sudo] password for ...`，按当前操作的机器输入对应的 Linux 密码。期间可能多次登录 B。

看到「两台已授权」再继续。私钥留在 A 的 `~/.ssh/awx_pilot`，下面只提交清单和服务器公钥。

### 2.5 在 A 上把代码推到 GitLab

```bash
(
  read -rp '你的 Git 提交姓名：' name
  read -rp '你的公司邮箱：' email
  git config user.name "$name" && git config user.email "$email" &&
    git add inventory/pilot.yml ssh/known_hosts &&
    git --no-pager diff --cached
)
```

确认只有两台的内网 IP 和服务器公钥，没有私钥、密码或令牌。再执行下面的命令。

```bash
git commit -m "Add machines A and B for the AWX trial" && git push -u origin main
```

出现 `Username for …` 时填**你的 GitLab 个人用户名**，出现 `Password for …` 时粘贴 2.3 的**个人访问令牌**。刷新 GitLab 项目，确认 `main` 分支里能打开 `inventory/pilot.yml`。

### 2.6 在 A 上启动双机巡检

```bash
./start test
```

开始时 Git 可能再次询问用户名和密码，仍用 2.5 的个人凭据。等脚本显示中文提示时按下表填。

| 提示 | 填什么 |
|---|---|
| GitLab Deploy Token 的用户名 | 2.3 创建只读令牌时显示的 Username |
| AWX admin 密码 | 第一步登录 AWX 网页的密码 |
| GitLab 只读 Deploy Token | 2.3 的只读令牌值 |
| 生成 awx_pilot 密钥时设置的口令 | 2.4 自己设置的口令 |

脚本会在 A 上安装 Ansible，配置 AWX 项目、清单和模板，再通过 AWX 检查连通性、逐台执行[只读巡检脚本](roles/node_report/files/node_report.sh)。

**过关标志**　在网页左侧 Jobs 点开最新的巡检作业。输出中 `machine-a` 和 `machine-b` 各有一份结果，主机名与实机相符，登录用户为 `awxops`，两台都是 `failed=0`、`unreachable=0`。再到 Templates 搜索 `node_report`，点对应模板的火箭按钮，就能手工复跑。

<details>
<summary>如果卡住，按当前步骤排查</summary>

- **安装**　在 A 执行 `kubectl -n awx get pods` 和 `kubectl -n awx get events --sort-by=.lastTimestamp`。镜像拉取失败查集群出口，迁移失败查数据库白名单和建表权限。安装脚本重跑会复用已存在的数据库 Secret。
- **登录**　确认 A 的端口转发和电脑的 SSH 隧道都还在运行。端口转发中断时只需重开转发。
- **准备机器**　确认能从 A 以已有管理员身份 SSH 登录 B。主机指纹变化时先向管理员确认机器身份。
- **同步或执行**　确认两份文件已进入私有 GitLab 的 main，AWX 能从集群访问 GitLab 的 HTTPS 地址和 A、B 的 SSH 端口。GitLab 用内部证书时按[管理员参考](docs/advanced.md)配置 CA。修复后重跑对应步骤。

</details>

## 第三步　交给同事正式使用

1. 请平台管理员给 AWX 配内网 HTTPS 地址，备份数据库和应用加密密钥并验证恢复。
2. 在 AWX 的 Users → Add 给同事建个人账号，再到 Teams → `ops-baidu-pilot-stg` → Users → Add 将同事加入试点团队，让同事用自己的账号在 Templates 点一次巡检，并在 Jobs 查看两台机器的结果。
3. 正式项目从一个 STG 环境开始，使用独立的 SSH 密钥、主机清单和执行团队。日常只需要看[团队手册](docs/team.md)，里面有加机器、加脚本、定时执行和排错步骤。

接入百度云或火山云自动发现、批量开通项目，或单独用命令行运行 Ansible 时，再查[管理员参考](docs/advanced.md)。
