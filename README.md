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

**先在 B 的 GitLab 网页** 创建一个私有空项目，名称用 `awx-ops`，关闭初始化 README。复制项目的 HTTPS 克隆地址。项目 Settings → Repository → Deploy tokens 中创建一个只勾选 `read_repository` 的令牌，记下生成的用户名和令牌值，供 AWX 拉取代码。

**在 B 的可信控制台** 确认已有 Python 3 和 OpenSSH 服务，运行 `ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub`，记下指纹。首次从 A 连接 B 时核对指纹，匹配后再确认。准备一个能从 A 登录 B 且有 sudo 权限的系统账号，GitLab 网页账号不能代替它。

**回到 A，另开终端 2**，使用同一个 Linux 账号。把下面的示例地址换成刚复制的克隆地址。第一次推送用你个人有写权限的 GitLab 账号和凭据，若 GitLab 要求令牌，可在个人设置中生成带 `write_repository` 权限的访问令牌，推送时当作密码输入。

```bash
cd ~/awx-tutorial
git remote set-url origin https://gitlab.example.com/ops/awx-ops.git
git remote -v
./start prepare
```

脚本会询问 **A、B 的内网 IP** 和 **B 上已有的、能执行 sudo 的 SSH 用户名**。按提示给新密钥设置口令并记好。

脚本在两台机器创建或复用普通账号 `awxops`（如已存在，先确认是专用低权限账号），安装登录公钥，并生成下面两个文件。私钥保存在 A 的 `~/.ssh/awx_pilot`。确认 Git 远端指向自己的私有项目，再提交这两个文件。私钥、密码和令牌都不能提交。将下面的姓名和邮箱换成你自己的 GitLab 信息。

```bash
git config user.name "你的姓名"
git config user.email "你的公司邮箱"
git add inventory/pilot.yml ssh/known_hosts
git --no-pager diff --cached
```

确认只有两台的内网 IP 和服务器公钥后执行下面三行。

```bash
git commit -m "Add machines A and B for the AWX trial"
git push -u origin main
./start test
```

按提示输入 GitLab 令牌用户名、AWX 管理员密码、只读令牌值和刚设置的 SSH 密钥口令。脚本会在 A 的独立 Python 环境安装 Ansible，连接 AWX，创建项目、主机清单和作业模板，先检查连通性，再逐台运行[只读巡检脚本](roles/node_report/files/node_report.sh)。两次作业都核对实际执行的主机名单。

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
