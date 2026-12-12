# 用 AWX 管理 A、B 两台机器

**第一次只看这一页，按顺序完成安装、双机测试、交给同事使用。** 你会得到一个网页，点一次按钮就能看到两台机器各自的主机名、登录用户和磁盘用量。

| 位置 | 做什么 |
|---|---|
| 机器 A（空机） | 在这里执行下面的命令。A 同时是第一台测试机 |
| 机器 B（已有 GitLab） | 存放私有仓库，同时是第二台测试机。测试用普通用户读取系统信息 |
| 现有 K8s | 运行 AWX 网页和自带 Ansible 的执行环境 |
| 百度云 PostgreSQL | 保存 AWX 的账号、配置、凭据和作业记录 |

员工账号 `hmkc` 继续供人工运维。AWX 的日常 SSH 凭据只用独立的 `ansible` 账号和专用密钥，不上传员工私钥或 sudo 密码。已部署旧版请先看[切换账号](docs/team.md#已用过旧版试点)。

**已经装好了？** 直接看 [2.7 在网页选机器](#27-在网页选机器)。试点只需要试一次 `hello` 和一次初始化预览。

## 第一步　在 A 上操作，把 AWX 装到 K8s

以下按 A 使用 Ubuntu 24.04、两台 Linux 的 SSH 端口都是 22 编写。**不用预装 Ansible，不用准备云 API 密钥、Docker 或 GitLab Runner。** 开始前请确认三件事。

- **集群**　请管理员在 A 上配好 kubectl 和 kubeconfig，当前账号可创建 namespace、CRD 和 RBAC，集群可拉取 AWX 镜像。已有 AWX 的集群先让管理员核对版本。以下按新装操作。
- **数据库**　请 DBA 在百度云 PostgreSQL 准备专用空库和可建表的账号，开启 TLS。拿到内网读写域名、端口、库名、账号和密码。密码避开引号与反斜杠。
- **网络**　A 能访问 GitLab、GitHub、Python 包源和 Ansible Galaxy。K8s 的实际作业网络能访问 A、B 的 SSH，能解析并访问 GitLab HTTPS，也能连接数据库。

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

**在 A 的终端 1** 用你个人的非 root 管理账号登录，安装软件需要获批的 sudo 权限。这个账号保管 kubeconfig，必须与目标机的 `ansible` 分开。若无安装权限，让平台团队预装软件。软件已备好时从 `cd ~` 开始执行。脚本会显示当前集群，核对无误后输入 `awx`，再按提示填写数据库信息。密码输入时屏幕不回显，连接信息写入集群中的 Secret。脚本只连接外部 PostgreSQL。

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

**保持第一步的两个转发窗口开着。** 你用个人账号登录 AWX 网页，AWX 用普通账号 `ansible` 登录 A 和 B。两份试点作业都不使用 sudo。无需 A 以管理员身份登录 B。

### 2.1 在 A 和 B 上分别检查普通账号

通过云控制台分别打开 A、B 的 Linux 终端。每台执行一次下面的命令。

```bash
hostname
hostname -I
id ansible
python3 --version
if systemctl is-active --quiet ssh || systemctl is-active --quiet sshd; then echo "SSH 正在运行"; else echo "请检查 SSH 服务"; fi
cat /etc/ssh/ssh_host_ed25519_key.pub
```

- 记下每台的内网 IPv4 和最后一行 `ssh-ed25519` 开头的**服务器公钥**，用于让 AWX 认出这台机器。多个 IP 时以云控制台内网地址为准。只复制 `.pub` 文件的内容。
- 确认能看到 Python 3 和「SSH 正在运行」。`id ansible` 应返回非零 UID。如果显示 `no such user`，先继续到 2.4 准备登录公钥。若已有账号是个人账号或有管理权限，先请账号管理员核查。不要把个人的登录密钥交给 AWX。

### 2.2 在 A 上另开一个终端

使用第一步安装 AWX 时的个人管理账号。执行下面两行，确认第一行输出的是你的账号，第二行显示仓库路径。

```bash
whoami
cd ~/awx-tutorial && pwd
```

### 2.3 在浏览器准备 GitLab 项目

已有私有空项目就直接打开它。否则在 GitLab 点 New project → Create blank project，名称填 `awx-ops`，可见性选 Private，取消勾选初始化 README，再点 Create project。

| 要保存的内容 | 在哪里找 | 何时用 |
|---|---|---|
| 项目 HTTPS 地址 | 项目首页 → Code → Clone with HTTPS，点复制 | 下一步在 A 设置仓库地址 |
| 个人访问令牌 | 右上角头像 → Edit profile → Access tokens → Add new token，填写名称和有效期，勾选 `write_repository`，创建后复制 | 你向 GitLab 推送代码时当密码用，个人账号需有项目写权限 |
| 只读令牌的用户名和令牌值 | 项目 Settings → Repository → Deploy tokens，名称填 `awx-read`，只勾选 `read_repository`，创建后保存系统显示的 **Username 和 Token** | AWX 读取代码时用 |

令牌只在创建时显示一次，请存到密码管理器。不要把令牌写进仓库地址或代码。

### 2.4 在 A 上准备两台机器

回到 A 的 2.2 终端。执行下面这段，提示时粘贴项目 HTTPS 地址并回车。

```bash
cd ~/awx-tutorial && (
  read -rp '粘贴 GitLab 项目的 HTTPS 地址：' repo
  git remote set-url origin "$repo" && git remote -v
)
```

确认 `fetch` 和 `push` 两行都指向你们的**私有 GitLab 项目**。如果还显示 `github.com`，先停下检查地址。

```bash
./start prepare
```

按提示输入 A、B 的内网 IPv4，再依次粘贴 2.1 取得的 A、B 服务器公钥。看到 `Enter passphrase` 时为新密钥设置口令并保存。私钥留在 A 管理账号的 `~/.ssh/awx_pilot_ansible`，脚本只在本地生成文件。

**让两台机器接受 AWX 登录。** 把最后输出的 `restrict ssh-ed25519 … awx-pilot-ansible` 整行**登录公钥**交给账号管理员，在 A、B 上为普通账号 `ansible` 登记。没有该账号时先通过公司账号平台创建。无需给它 sudo 权限。2.1 的服务器公钥仅用于核对服务器身份。

<details>
<summary>没有账号平台，允许在新机上手动开户时怎么做？</summary>

仅用于确实缺少 `ansible` 的 Linux 主机。经审批后，由管理员在目标机控制台执行。A 上的脚本在 `~/awx-tutorial/roles/initialize/files/create_account.sh`。B 上请通过公司批准的文件传输渠道把同一份[开户脚本](roles/initialize/files/create_account.sh)放到管理员家目录。先审核脚本，再进入脚本所在目录。提示时粘贴 2.4 输出的整行登录公钥。

```bash
(
  set -eu
  read -rp '粘贴 restrict 开头的登录公钥：' key
  [[ "$key" =~ ^restrict[[:space:]]ssh-ed25519[[:space:]]([A-Za-z0-9+/=]+)[[:space:]]awx-pilot-ansible$ ]] || exit 1
  sudo sh ./create_account.sh "${BASH_REMATCH[1]}"
  id ansible
)
```

这一步会在本机创建普通用户、家目录并写入首把受限公钥。看到 `AWX_ACCOUNT_CREATED` 或 `AWX_ACCOUNT_PRESENT` 即完成。已有账号的密钥不匹配时会停止，不会接管该账号。已预置独立引导账号并希望从 AWX 操作时，按[批量初始化](docs/team.md#选择新机进行初始化)执行。

</details>

两台都登记完成后，再回到 A 的个人管理账号窗口继续。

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
| 生成 awx_pilot_ansible 密钥时设置的口令 | 2.4 自己设置的口令 |

脚本会在 A 上安装 Ansible，配置 AWX 项目、清单和模板，再通过 AWX 检查连通性、逐台执行[只读巡检脚本](roles/node_report/files/node_report.sh)。

**过关标志**　在网页左侧 Jobs 点开最新的巡检作业。输出中 `machine-a` 和 `machine-b` 各有一份结果，主机名与实机相符，登录用户为 `ansible`，两台都是 `failed=0`、`unreachable=0`。再到 Templates 搜索 `node_report`，点对应模板的火箭按钮，就能手工复跑。

### 2.7 在网页选机器

在 **Templates** 搜索下表中的名字，点击对应模板的火箭按钮。Limit 填清单里的主机别名。先填 `machine-a`，需要同时选两台再填 `machine-a,machine-b`。

| 你想做什么 | 模板名末尾 | 第一次怎么试 | 在 Jobs 看什么 |
|---|---|---|---|
| 跑自定义脚本 | `run_script` | Limit 填 `machine-a`，脚本选 `hello` | 只有 A 输出一行主机名和 `user=ansible` |
| 预览初始化 | `initialize` | Limit 填 `machine-a` | `action: preview`、账号状态和 `changed=0` |

**测试到这里就可以停。** 预览不会开户、运行初始化脚本、打补丁或重启。Limit 不接受空值、组名和通配符。若日志显示 `no hosts matched`，请检查别名，不能把空跑当作成功。

日后要[加入自己的脚本](docs/team.md#添加自定义脚本)或[执行正式初始化](docs/team.md#选择新机进行初始化)，再看团队手册。

<details>
<summary>如果卡住，按当前步骤排查</summary>

- **安装**　在 A 执行 `kubectl -n awx get pods` 和 `kubectl -n awx get events --sort-by=.lastTimestamp`。镜像拉取失败查集群出口，迁移失败查数据库白名单和建表权限。安装脚本重跑会复用已存在的数据库 Secret。
- **登录**　确认 A 的端口转发和电脑的 SSH 隧道都还在运行。端口转发中断时只需重开转发。
- **准备机器**　出现 `Permission denied (publickey)` 时，核对两台的 `ansible` 是否收到 2.4 的登录公钥。主机指纹变化时先向管理员确认机器身份。
- **同步或执行**　确认两份文件已进入私有 GitLab 的 main，AWX 能从集群访问 GitLab 的 HTTPS 地址和 A、B 的 SSH 端口。GitLab 用内部证书时按[管理员参考](docs/advanced.md)配置 CA。修复后重跑对应步骤。

</details>

## 第三步　交给同事正式使用

1. 请平台管理员给 AWX 配内网 HTTPS 地址，备份数据库和应用加密密钥并验证恢复。
2. 在 AWX 的 Users → Add 给同事建个人账号，再到 Teams → `ops-baidu-pilot-stg` → Users → Add 将同事加入试点团队，让同事用自己的账号在 Templates 点一次巡检，并在 Jobs 查看两台机器的结果。
3. 正式项目从一个 STG 环境开始，使用独立的 SSH 密钥、主机清单和执行团队。日常只需要看[团队手册](docs/team.md)，里面有加机器、加脚本、定时执行和排错步骤。

**新云主机上线**　先用公司镜像准备账号和补丁，再由 AWX 做[安全基线与补丁验收](docs/team.md#新机上线与补丁验收)。云上发现的机器不会自动获得变更权限。

接入百度云或火山云自动发现、批量开通项目，或单独用命令行运行 Ansible 时，再查[管理员参考](docs/advanced.md)。
