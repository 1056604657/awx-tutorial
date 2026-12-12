# AWX 试点部署包

本目录用于在**现有 Kubernetes 集群**安装 AWX 24.6.1（Operator 2.19.1），连接**现有百度云 PostgreSQL**，并为一个项目环境配置 GitLab、主机清单、SSH 凭据和两个只读作业模板。试点通过 ClusterIP 和本机端口转发访问 UI。按下文从仓库根目录执行。

初次安装 Ansible 或准备密钥请先阅读[从零到两台主机的操作步骤](../docs/00-start.md)。

## 部署所需文件

| 仓库路径（相对于 deploy/） | 用途 | 谁准备或填写 |
|---|---|---|
| [install.sh](install.sh) | 安装控制器、验证数据库 Secret、创建 AWX，等待 Web 与 Task 就绪 | 管理员在有 kubectl、Bash、Python 3 的管理机运行 |
| [awx/operator/operator-2.19.1.yaml](awx/operator/operator-2.19.1.yaml) | 已渲染的上游控制器资源，包括 namespace、CRD、RBAC、Service、Deployment | 随仓库提供，安装脚本直接使用本地文件 |
| [awx/operator/kustomization.yaml](awx/operator/kustomization.yaml)、[LICENSE](awx/operator/LICENSE) | 对同一份本地清单执行 kubectl kustomize 的入口、上游开源许可 | 随仓库提供 |
| [awx/instance/postgres-secret.yaml.example](awx/instance/postgres-secret.yaml.example) | 数据库连接模板 | DBA 提供内网可写域名、端口、库名、用户名、密码，管理员填本地副本 |
| [awx/instance/awx.yaml](awx/instance/awx.yaml) | AWX 实例、副本数、访问方式和数据库 Secret 引用 | 随仓库提供，Operator 据此创建和管理 Web、Task 等组件 |
| [bootstrap/site.yml.example](bootstrap/site.yml.example) | 一个项目环境的参数，包括 Git、SSH、清单来源、地域和试点主机 | 管理员填本地副本，可按账号保存多份在仓库外 |
| [bootstrap/configure.yml](bootstrap/configure.yml)、[requirements.yml](bootstrap/requirements.yml) | 用 AWX 官方模块创建项目、凭据、库存、相应来源、模板及执行团队 | 在能访问 AWX API 的管理机上执行 |
| [bootstrap/verify_job.yml](bootstrap/verify_job.yml) | 依次运行连通和巡检作业，读取每台主机的结果 | 通过 run_smoke=true 启用 |
| [inventory-ee/Dockerfile](inventory-ee/Dockerfile) | 在配套的 AWX 执行镜像中安装百度 BCC 和火山 ECS SDK | 云 API 模式下构建一次并推至自己的镜像仓库 |

运行内容也随**同一个 Git 仓库**交付。手工清单在 [inventory/](../inventory/)，实时发现入口是 [tools/cloud_inventory.py](../tools/cloud_inventory.py)，百度分页实现复用 [tools/baidu/snapshot.py](../tools/baidu/snapshot.py)。两个模板执行 [playbooks/](../playbooks/) 和 [roles/](../roles/) 中的内容。SSH 信任配置在 [ssh/known_hosts](../ssh/known_hosts)。本地 CLI 和 AWX 共用这些文件，请克隆整个仓库。

上游清单来自 awx-operator 2.19.1 的 config/default，渲染时使用命名空间 awx 和镜像 tag 2.19.1。可审计上游提交 [dd37ebd](https://github.com/ansible/awx-operator/tree/dd37ebd440edf953d822f2c134833a44a8e77532)。安装时集群仍需要能拉取清单和 Operator 引用的镜像，构建机需要能下载 SDK，管理机需有配套 Ansible collection 或内部镜像源。

## 1 · 安装 UI 和外部数据库连接

先由集群管理员核对 context、节点容量和已有控制器。数据库管理员在百度云准备专用空库和可执行迁移的用户，确认允许集群实际出口访问数据库的 TLS 读写端口。已有 AWX 数据时按迁移流程先备份数据库和 SECRET_KEY、验证恢复；以下为新装步骤。

```bash
kubectl config current-context
pg_file=deploy/awx/instance/postgres-secret.yaml
(umask 077; test -e "$pg_file" || cp "${pg_file}.example" "$pg_file")
vi "$pg_file"
bash deploy/install.sh
```

在本地文件的 stringData 下填 host、port、database、username、password。若你们的 Secret 系统已在 awx 命名空间提供 awx-baidu-postgres，脚本直接验证并使用已有值。真实连接文件已被 Git 忽略。Kubernetes Secret 的读取权限交给平台管理员管理。

打开一个终端保持端口转发：

```bash
kubectl -n awx port-forward --address 127.0.0.1 svc/awx-service 8043:80
```

在同一台机器打开 http://127.0.0.1:8043 ，用户名 admin。管理员在另一终端读取初始密码（勿在 CI 日志中执行）：

```bash
kubectl -n awx get secret awx-admin-password -o jsonpath='{.data.password}' | base64 -d; echo
```

## 2 · 准备 Git 与目标机

将完整代码推至你们的私有 GitLab，创建带 read_repository 的只读 Deploy Token。在一台或两台已打通的 Linux 机器上给普通账号安装 SSH 登录公钥，将已核实的服务器 host key **按 Inventory 别名**加入 ssh/known_hosts，再提交并合入 GitLab。SSH 私钥保存在管理机或密码库。逐步操作见[首次安装与 SSH 配置](../docs/01-install.md)。以下步骤在管理机运行，示例使用 ansible-core 2.17.14。

## 3 · 选一个清单来源，填写一份项目配置

```bash
site_file=deploy/bootstrap/site.yml
(umask 077; test -e "$site_file" || cp "${site_file}.example" "$site_file")
vi "$site_file"
ansible-galaxy collection install -r deploy/bootstrap/requirements.yml
```

Git 和 UI 模式都用 manual_host 指定第一台。两台验收时，按 site.yml.example 中的注释填写 additional_hosts。每次重跑会按这些别名重设模板 Limit。

填写真实 git_url、git_branch、git_username、ssh_username、ssh_private_key_file。organization 默认为现有的 Default。project_code、environment_code、provider 和 region 标识这份库存所属的项目、环境、云和地域。

| source_mode | 还要填哪些内容 | 如何添加下一台 |
|---|---|---|
| git | 设置 manual_source_path、manual_host，在 Git 清单中填写实际 IP、端口，组名 pilot | 修改清单提 MR，先同步 Project，再同步 Source |
| ui | 填 manual_host、manual_address、manual_port，初始化会添加首台和 additional_hosts 列出的主机 | 到该 Inventory 的 pilot 组中 Add Host |
| cloud | 设置 provider 为 baidu 或 volcengine，填 region、inventory_image；首次可让 pilot_instance_ids 保持空列表以发现主机，验收时填入一两台真实实例 ID | 在 AWX 点 Sync 或设置 Schedule。所有运行中实例进 cloud_discovered，纳入 pilot 的机器才会被两份试点作业选中 |

**云 API 模式另需准备镜像和账号**。按下面命令把镜像推到集群可拉取的仓库，并将同一镜像地址填进 site.yml。私有仓库需要认证时，先在 AWX Credentials 创建 Container Registry 凭据，把该凭据的名称填在 registry_credential。已有配套镜像时可直接填写地址。百度账号使用能列举 BCC 的只读凭据，火山账号使用能执行 ECS DescribeInstances 的只读凭据。

```bash
IMAGE=registry.example.com/ops/awx-cloud-inventory:1  # 替换
docker build -t "$IMAGE" deploy/inventory-ee
docker run --rm --entrypoint python3 "$IMAGE" -c 'import baidubce, volcenginesdkecs, yaml'
docker push "$IMAGE"
```

## 4 · 初始化 AWX 里的对象

保持第 1 步端口转发，在**同一管理机**新开 Bash 终端，从仓库根目录运行。已有密码管理工具时可由它注入下列环境变量。SSH_KEY_PASSPHRASE 仅用于有口令的 SSH 私钥。

```bash
export CONTROLLER_HOST=http://127.0.0.1:8043 CONTROLLER_USERNAME=admin
read -rsp 'AWX 管理员密码: ' CONTROLLER_PASSWORD; echo
read -rsp 'GitLab 只读 Token: ' GITLAB_READ_TOKEN; echo
read -rsp 'SSH 私钥口令（无则回车）: ' SSH_KEY_PASSPHRASE; echo
export CONTROLLER_PASSWORD GITLAB_READ_TOKEN SSH_KEY_PASSPHRASE
```

仅在 source_mode 为 cloud 时，在同一终端再运行：

```bash
read -rsp '当前云账号只读 AK: ' CLOUD_ACCESS_KEY; echo
read -rsp '当前云账号只读 SK: ' CLOUD_SECRET_KEY; echo
export CLOUD_ACCESS_KEY CLOUD_SECRET_KEY
```

以下命令按配置名称创建或更新 AWX 对象、同步 Git 和相应的 Inventory Source。给已有环境初始化前请核对名称和凭据所属账号。要同时在目标主机执行连通检查和只读巡检，在 ansible-playbook 命令末尾追加 `-e run_smoke=true`。自动验收会比对实际与预期主机名单，云模式应先填好 pilot_instance_ids。

```bash
ansible-playbook -i localhost, deploy/bootstrap/configure.yml -e @deploy/bootstrap/site.yml
unset CONTROLLER_PASSWORD GITLAB_READ_TOKEN SSH_KEY_PASSPHRASE CLOUD_ACCESS_KEY CLOUD_SECRET_KEY
```

之后把同事的个人 AWX 账号加入对应的 ops-云厂商-项目-环境 Team。需要直接点击 UI 创建相同对象时，见[手工设置步骤](../docs/01-install.md)和[两种云的清单步骤](../docs/05-inventory.md)。自动初始化会按配置生成带项目环境前缀的名称，示例 git 模式的库存为 inv-baidu-demo-stg-git。

## 5 · 现场验收

1. 打开 UI，确认 Project 对应本次 Git 提交。在实际 awx-task Pod 上查询当前数据库和服务器地址，与 DBA 核对。查询命令见[安装验收手册](../docs/01-install.md)。
2. 检查 Inventory 的 Hosts、pilot 成员、私网地址、模板的 SSH 凭据与 Limit。云同步时核对 cloud_discovered 数量、抽查实例 ID，对照云控制台上的 IP。
3. 在 Templates 依次启动该库存的 connectivity 和 node_report。前者应在目标机返回 pong，后者应显示实际主机名、登录用户、内核与磁盘信息。PLAY RECAP 应列出预期主机且 unreachable=0、failed=0。
4. 加第二台 STG 机器时同时更新服务器信任记录、pilot 成员和模板 Limit；用普通同事账号复测。加脚本、回滚和错误处理见[团队手册](../docs/02-operations.md)。

同一部署可服务多个账号。每个账号和环境使用自己的库存、SSH 和云只读凭据。如需对同项目同环境内的多个独立账号分别授权，使用可区分账号的 project_code 与别名。今后在既定范围内加项目、机器或脚本，可直接复用这套部署。
