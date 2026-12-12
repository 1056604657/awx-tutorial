# 从空白管理机到两台 STG 主机批量巡检

先用命令行验证两台机器，再用 AWX 的 Launch 和自动验收复跑同一份脚本。全程以 **Ubuntu 24.04、Bash、OpenSSH、两台 Linux STG 主机**为例。已有 K8s、百度云 PostgreSQL 实例和空的私有 GitLab 项目。首次使用手工清单，无需云 API 密钥、容器构建机或 GitLab Runner。只有一台通网时，删除下文第二台的配置，所有 Limit 只写第一台。

## 1 · 各种连接凭据从哪里来

网络通后，首次授权仍需要有人能从云控制台或已有管理员账号进入目标机。下面的表按实际操作人分配。你负责网络和 GitLab 时，把对应行和章节交给有权限的同事执行即可。

| 谁操作 | 如何准备 | 使用位置 |
|---|---|---|
| 你或 GitLab 管理员 | 创建私有空项目。个人 Git 身份用于写入。项目 Settings → Repository → Deploy tokens，创建仅有 read_repository 的 token，保存生成的用户名和一次性显示的值 | HTTPS clone 地址和 token 用户名填 site.yml，token 值填初始化提示。手工建对象时用 Source Control 凭据 |
| 运维管理机管理员 | 按第 3 节生成本环境的 Ed25519 登录密钥对，设置口令 | 私钥文件留在管理机，导入 AWX Machine 凭据。把 .pub 发给目标机管理员 |
| 两台目标机的管理员 | 按第 3 节为 awxops 安装登录公钥，并通过可信渠道返回各台服务器的 SSH host 公钥和指纹 | 服务器公钥按主机别名写入私有 GitLab 的 ssh/known_hosts |
| K8s 管理员 | 用现有集群的管理员 kubeconfig，核对 context 和 CRD、RBAC 权限。安装后由 Operator 生成初始 admin 密码及应用加密密钥 | 管理机用 kubectl，读取密码命令见第 5 节。平台侧备份数据库和 awx-secret-key，恢复时配套使用 |
| 百度云数据库管理员 | 在已有可写 PostgreSQL 实例上建专用库和专用登录角色，开放内网 TLS，按第 5 节交付端口、域名、库名、账号和密码 | awx 命名空间的 awx-baidu-postgres Secret。数据库身份与 SSH 身份独立 |
| 云 IAM 管理员（云发现才用） | 在目标账号建立只读身份。百度云 IAM 为子用户授予 BCC 列举实例权限，火山引擎访问控制为 IAM 用户授予 ECS DescribeInstances 权限，从对应用户的安全凭证页创建访问密钥并安全保存 AK/SK | 选 cloud 时注入 CLOUD_ACCESS_KEY、CLOUD_SECRET_KEY。现有脚本用每账号独立 AK/SK；只允许临时角色的账号可选 git 或 ui |
| 镜像仓库管理员（云发现才用） | 提供可推送镜像的项目和构建机登录身份。私有镜像另发只读拉取身份，在 AWX 创建 Container Registry 凭据 | 构建时 docker login，AWX 在清单 EE 上关联拉取凭据 |

## 2 · 管理机安装 Ansible 并把仓库导入私有 GitLab

管理机的 Python 用 3.12，项目用独立虚拟环境和固定的 ansible-core 版本。使用现有 Linux 账号执行。下文首次导入使用个人 GitLab 用户名和有 push 权限的 HTTPS 凭据，后续 AWX 同步另用只读 Deploy Token。将示例地址换成你的私有 GitLab 空项目地址。

```bash
sudo apt-get update
sudo apt-get install -y git openssh-client python3 python3-venv
git clone https://github.com/1056604657/awx-tutorial.git
cd awx-tutorial
git remote set-url origin https://gitlab.example.com/ops/awx-gitlab.git
git remote -v
git push -u origin main
python3 -m venv .venv
. .venv/bin/activate
python -m pip install ansible-core==2.17.14
ansible --version
sh tools/validate.sh
```

确认 origin 指向你们自己的 GitLab 后再填实际内网信息。若团队已导入模板，直接克隆私有项目，执行上面从创建虚拟环境开始的命令。每次新开终端进入仓库根目录，执行 `. .venv/bin/activate`。确认 ansible --version 显示本仓库的 ansible.cfg。CI 用 Docker/K8s Runner 时需能拉 Python 镜像、pip 包和 Galaxy collection。

## 3 · 准备登录密钥和服务器公钥

在管理机执行一次。按提示设置私钥口令，保存在团队密码库。若文件已存在，先确认归属，原密钥继续使用时跳过生成。

```bash
install -d -m 700 ~/.ssh
ssh-keygen -t ed25519 -f ~/.ssh/awx_demo_stg -C awx-demo-stg
ssh-keygen -lf ~/.ssh/awx_demo_stg.pub
cat ~/.ssh/awx_demo_stg.pub
```

把仓库的 [prepare-target.sh](../tools/prepare-target.sh) 和 **awx_demo_stg.pub** 发给目标机管理员。可通过已核实的管理员 SSH 连接用 scp 传这两个文件，或由管理员在云控制台上传。例如，管理机可执行以下命令，把已有管理账号及私网 IP 替换成真实值。首次连接时先从控制台核对服务器指纹。

```bash
scp tools/prepare-target.sh ~/.ssh/awx_demo_stg.pub admin@192.0.2.11:~/
scp tools/prepare-target.sh ~/.ssh/awx_demo_stg.pub admin@192.0.2.12:~/
```

两台目标机分别操作。下面以文件都在管理员当前目录为例。Ubuntu 缺少软件时先执行前两行。已启用 sshd 的其他 Linux 发行版需提供 python3、ssh-keygen、runuser、useradd、Bash 及 Ed25519 主机公钥。

```bash
sudo apt-get update
sudo apt-get install -y python3 openssh-server
sudo systemctl enable --now ssh
ssh-keygen -lf awx_demo_stg.pub
sudo bash prepare-target.sh bce-demo-stg-01 < awx_demo_stg.pub
```

第二台把命令中的别名换成 `bce-demo-stg-02`。管理员先核对登录公钥指纹。脚本新建或复用专用普通用户 awxops，设置 .ssh 和 authorized_keys 的权限，追加登录公钥，输出两条指纹及一行服务器信任记录。新建用户无需 sudo。若已有 awxops，请确认这个账号可供团队使用。已有指定运维用户或服务器只支持其他算法时，按[手工授权步骤](01-install.md)处理，修改 ssh_username 和对应的服务器公钥类型。

请管理员通过云控制台执行 `sudo ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub` 核对每台的服务器指纹。管理机把每台输出的 **最后一行**（别名、ssh-ed25519、公钥内容）放进仓库的 ssh/known_hosts，每台一行。用 `ssh-keygen -lf ssh/known_hosts` 比对返回的指纹。登录私钥、数据库密码和云 SK 都只放在受控位置。

## 4 · 先从命令行跑两台

把 [manual.yml](../inventory/baidu/demo/stg/manual.yml) 改成下面的结构，替换为两台真实内网地址和端口。端口可不同。别名必须与 ssh/known_hosts 一致。

```yaml
all:
  children:
    pilot:
      hosts:
        bce-demo-stg-01:
          ansible_host: 192.0.2.11
          ansible_port: 22
        bce-demo-stg-02:
          ansible_host: 192.0.2.12
          ansible_port: 22
```

管理机在仓库根目录执行。ssh-add 会提示输入私钥口令。下文先列出选中的机器，然后检查 SSH 和 Python，再实际运行 [node_report.sh](../roles/node_report/files/node_report.sh)。

```bash
eval "$(ssh-agent -s)"
ssh-add ~/.ssh/awx_demo_stg
inv=inventory/baidu/demo/stg/manual.yml
targets=bce-demo-stg-01,bce-demo-stg-02
ansible-playbook -i "$inv" --limit "$targets" playbooks/connectivity.yml --list-hosts
ansible-playbook -i "$inv" --limit "$targets" -u awxops --private-key ~/.ssh/awx_demo_stg playbooks/connectivity.yml -v
ansible-playbook -i "$inv" --limit "$targets" -u awxops --private-key ~/.ssh/awx_demo_stg playbooks/node_report.yml
```

预期有两条 pong，巡检各返回 host、kernel、user 和磁盘数据。两个 PLAY RECAP 都应包含两个正确别名，逐台 failed=0、unreachable=0。两份 playbook 均按 serial: 1 执行，第一台失败时会停止。零台匹配也可能退出码为 0，务必核对数量。

将实际清单和已核对的服务器公钥合入私有 GitLab。已有保护分支时使用 MR。第一次提交前配置个人 Git 姓名和邮箱。

```bash
git switch -c onboarding/demo-stg
git add inventory/baidu/demo/stg/manual.yml ssh/known_hosts
git diff --cached
git commit -m "Enroll STG pilot hosts"
git push -u origin onboarding/demo-stg
```

在 GitLab 合并到 main，回到管理机执行 `git switch main` 和 `git pull --ff-only`。清单地址与作业执行节点的网络路径也要匹配。

## 5 · 安装 AWX，并检查实际连接的数据库

K8s 管理员使用兼容集群版本的 kubectl 和 kubeconfig，确认是目标集群。若管理机缺少 kubectl，可使用[官方 Linux 安装步骤](https://kubernetes.io/docs/tasks/tools/install-kubectl-linux/)。数据库管理员在百度云控制台创建独立登录角色和以其为所有者的空库，例如 awx。若通过 psql 管理，可由有权限的 DBA 在已有实例的维护库内执行一次以下命令，按提示设置密码。受管数据库禁用建角色时使用控制台授权。

```sql
CREATE ROLE awx LOGIN;
\password awx
CREATE DATABASE awx OWNER awx;
```

密码避开单双引号和反斜杠。DBA 使用实际账号登录 awx 库，在同一会话测试建表并回滚，确认迁移权限。以下示例要求该实例开放 TLS 和可写端点。

```sql
SELECT current_database(), current_user, pg_is_in_recovery();
BEGIN;
CREATE TABLE awx_install_probe (id integer);
ROLLBACK;
```

在管理机按 [部署包第 1 节](../deploy/README.md)填写数据库 Secret，执行 `bash deploy/install.sh`。已安装且有数据的 AWX 需先核对版本及迁移方案。成功后开一个终端保持转发：

```bash
kubectl -n awx port-forward --address 127.0.0.1 svc/awx-service 8043:80
```

第二个终端在仓库根目录执行以下命令。确认数据库名称、用户和服务端地址与百度云的对应记录相符。打开 http://127.0.0.1:8043 ，按[部署手册](../deploy/README.md)读取初始密码并登录 admin。

```bash
. .venv/bin/activate
kubectl -n awx exec deploy/awx-task -c awx-task -- awx-manage shell -c 'from django.db import connection; c=connection.cursor(); c.execute("SELECT current_database(), current_user, inet_server_addr()"); print(c.fetchone())'
```

## 6 · 选一种办法测试 AWX 批量执行

**手工点页面**。按[安装手册第 5 节](01-install.md)创建 Source Control 和 Machine 凭据、Project、Inventory 与两份模板。Git 清单选第 4 节的文件，或在独立 UI 库存中创建 pilot 组并按相同别名录入两台机器。模板的 Limit 填 `bce-demo-stg-01,bce-demo-stg-02`。先 Launch 连通检查，再 Launch 主机巡检，在 Jobs 中按第 4 节标准逐台核对结果。

**自动创建并执行**。按[部署包第 3、4 节](../deploy/README.md)安装 awx.awx collection，复制 site.yml，按实际值填写参数并在当前终端注入凭据。先选 source_mode 为 git，manual_host 设为 bce-demo-stg-01，将 additional_hosts 的空列表改成以下内容。ui 模式下还需填第一台的 manual_address、manual_port 和第二台的实际 address、port。

```yaml
additional_hosts:
  - name: bce-demo-stg-02
    address: 192.0.2.12
    port: 22
```

在清除凭据环境变量前运行下面的命令。该命令会更新 AWX 对象并在所选机器上真正运行两份只读作业。普通初始化省略 `-e run_smoke=true`。

```bash
ansible-playbook -i localhost, deploy/bootstrap/configure.yml -e @deploy/bootstrap/site.yml -e run_smoke=true
unset CONTROLLER_PASSWORD GITLAB_READ_TOKEN SSH_KEY_PASSPHRASE CLOUD_ACCESS_KEY CLOUD_SECRET_KEY
```

验收会等待每个 Job 完成，读取每台主机的作业摘要，核对别名、成功任务数、失败和不可达状态。少一台、多一台或零台都按失败处理。输出包含两个 Job ID，打开 Jobs 核对两台各自的脚本结果。执行同事加入对应 Team 后可用个人账号复跑。若要定时巡检，在已验收的 node_report 模板下打开 Schedules → Add，选时区、开始时间和频率，保存后检查首次 Job 的主机范围。Inventory Source 的定时同步只会刷新库存。

## 7 · 从云上自动发现主机

按[云清单手册](05-inventory.md)构建一次清单镜像并准备账号只读身份。在同一 site.yml 选择 cloud，填 provider、region 和 inventory_image。首次保留 pilot_instance_ids 为空列表，只做普通初始化。核对 cloud_discovered 中的实例与私网 IP。选两台，按云端实际别名（例如 bce-demo-stg-bj-i-xxxx）重新登记对应的服务器公钥，推到私有 GitLab。然后将两个真实 ID 填入 `pilot_instance_ids: ["i-xxxx", "i-yyyy"]`，重新加载凭据，执行第 6 节自动验收命令。云清单默认使用 SSH 22 端口。其他端口可先用 git 或 ui 模式指定。

团队后续加机、加脚本、排障和回退见[日常操作](02-operations.md)。每个项目环境独立保管 SSH 密钥和云身份，项目配置可另存于仓库外，运行时用 `-e @实际文件路径` 指定。
