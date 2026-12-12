# 管理员参考

[首页](../README.md)包含首次安装和 A、B 验收所需的全部步骤。以下各项可以独立查阅。路径均从仓库根目录算起。

<details>
<summary>安装报错、GitLab 自签 CA、外部 PostgreSQL 与数据库验收</summary>

可手工维护数据库 Secret。请先安装 Operator（见下方部署资源一节），再操作 Secret 和 AWX 实例。这里按新装、专用空数据库处理。若上一版已经安装并有用户、凭据、模板或历史作业，先保留原实例、数据库、PVC 和 AWX 加密用的 SECRET_KEY。切换连接不会迁移数据；应先备份并在测试环境验证数据库恢复、SECRET_KEY 和作业，再安排切换。

1. 在现有百度云 PostgreSQL 实例上创建专用数据库（示例 awx）和登录角色（示例 awx），让该角色拥有这个库并能在 public schema 建表、索引和执行迁移。使用数据库内网**读写地址**，核对 VPC 路由、DNS、数据库白名单和 NetworkPolicy。数据库密码按此版 Operator 文档避开单双引号和反斜杠。
2. 在可信管理机、仓库根目录执行下列 Bash 命令。编辑器中填入实际地址、端口、库名、用户名和密码，只将连接信息应用到 awx 命名空间。复制出的文件含明文，已加入 .gitignore；也可通过你们现有的 Secret 管理流程预置同名 Secret。

```bash
pg_file=deploy/awx/instance/postgres-secret.yaml
(umask 077; test -e "$pg_file" || cp "${pg_file}.example" "$pg_file")
vi "$pg_file"
```

示例选用 sslmode=require，要求 TLS 加密。它本身不保证校验服务器主机名。如要求校验服务器身份，本版 Operator 会为 verify-full 指定容器的系统 CA bundle。使用与证书匹配的域名，确认服务端支持该方式后设置 sslmode 为 verify-full。对于百度云或 GitLab 私有 CA，向管理员索取签发链的 PEM 公共证书，合并为 trust-chain.pem。在 Operator 已创建 awx 命名空间后、创建 AWX 实例前执行 `kubectl -n awx create secret generic awx-trust --from-file=bundle-ca.crt=trust-chain.pem`，并在 awx.yaml 的 spec 中加 `bundle_cacert_secret: awx-trust`。

```bash
(
  set -eu
  secret=deploy/awx/instance/postgres-secret.yaml
  if grep -q REPLACE_WITH "$secret"; then echo '请先填写实际的数据库连接信息'; exit 1; fi
  kubectl apply --server-side -f "$secret"
  test "$(kubectl -n awx get secret awx-baidu-postgres -o jsonpath='{.data.type}' | base64 -d)" = unmanaged
  kubectl apply -f deploy/awx/instance/awx.yaml
)
kubectl -n awx get awx,pod,svc
kubectl -n awx get pods
```

控制器清单含 awx 命名空间。第一次下载镜像及初始化数据库可能花数分钟，Ctrl-C 只结束观察。等 awx-web、awx-task Pod 均 Ready，迁移 Job 若存在应 Completed，然后执行：

```sh
kubectl -n awx rollout status deployment/awx-web --timeout=10m
kubectl -n awx rollout status deployment/awx-task --timeout=10m
kubectl -n awx get svc awx-service
kubectl -n awx get secret awx-admin-password -o jsonpath='{.data.password}' | base64 -d; echo
kubectl -n awx port-forward --address 127.0.0.1 svc/awx-service 8043:80
```

在**运行 port-forward 的电脑**打开 http://127.0.0.1:8043，以 admin 和上一步显示的密码登录，妥善保管密码。如果命令跑在远端管理机，从电脑另开 SSH 隧道 `ssh -L 8043:127.0.0.1:8043 运维用户@管理机`。多人试用时，各自用获准的端口转发，或让平台管理员配置内网 HTTPS Ingress 与证书，再分发正式地址。不要给同事共用管理员密码。

若卡住，先定位层次：

```sh
kubectl -n awx get events --sort-by=.lastTimestamp
kubectl -n awx get pods
kubectl -n awx describe awx awx
kubectl -n awx logs deployment/awx-operator-controller-manager -c awx-manager --tail=150
```

首次验收时，核对 CR 引用的 Secret，并让运行中的 AWX 从已配置的数据库读回连接信息。以下 Django 查询只输出库名、账号和服务器地址。与 DBA 提供的连接信息或会话记录比对；检查 `kubectl -n awx get sts,pvc`，本次新装不应产生 AWX PostgreSQL StatefulSet/PVC。

```sh
kubectl -n awx get awx awx -o jsonpath='{.spec.postgres_configuration_secret}'
kubectl -n awx exec deploy/awx-task -c awx-task -- awx-manage shell -c 'from django.db import connection; c=connection.cursor(); c.execute("SELECT current_database(), current_user, inet_server_addr()"); print(c.fetchone())'
```

数据库超时优先检查数据库白名单是否放行 Pod 的**实际出口地址**；认证失败检查库名、用户名、密码与 TLS；迁移报 permission denied 检查目标 schema 的所有者和建表权限。Pod Pending 查调度资源，ImagePullBackOff 查具体镜像和镜像仓库访问权限。数据库由 DBA 负责备份，另需备份 AWX 的 SECRET_KEY 等 K8s Secret。

参考 [Operator 2.19.1 外部 PostgreSQL 规范](https://github.com/ansible/awx-operator/blob/2.19.1/docs/user-guide/database-configuration.md)。

</details>

<details>
<summary>手工在 UI 建项目、凭据、清单和作业模板</summary>

以下是独立的单台 demo 示例。首页的 A、B 流程已由脚本完成这些操作。

**AWX 如何证明自己**。在受控管理机用专用密钥对。以下是 OpenSSH 示例，生成时设置口令。将私钥存入团队密码库，稍后粘贴到 AWX。把公钥交给目标机管理员。

```sh
ssh-keygen -t ed25519 -f ~/.ssh/awx_demo_stg -C awx-demo-stg
cat ~/.ssh/awx_demo_stg.pub
```

目标机由管理员预置普通账号 ansible，确认 home、登录 shell 和 sshd 公钥登录可用。采用本地授权时，管理员进入已审核的 [prepare-target.sh](../tools/prepare-target.sh) 所在目录执行下列命令，提示时粘贴上面 `cat` 输出的登录公钥。重复执行不会重复授权。两个巡检作业均无需 sudo。

```sh
command -v python3
sudo install -D -o root -g root -m 0644 ./prepare-target.sh /opt/awx/prepare-target.sh
sudo -H -u ansible bash /opt/awx/prepare-target.sh bce-demo-stg-01
```

**AWX 如何认出目标机**。让管理员通过云控制台等可信通道在目标机读取 sshd 的公钥及其指纹：

```sh
cat /etc/ssh/ssh_host_ed25519_key.pub
ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub
```

在 Git 分支中编辑 ssh/known_hosts，加入一行：`bce-demo-stg-01 ssh-ed25519 实际服务器公钥的Base64部分`。这里放的是服务器的 host key，前缀是 Inventory 主机别名。别名和 HostKeyAlias 必须完全一致；非 22 端口也沿用这个显式别名。同账号里名称也要唯一。机器重装后重新核实指纹，经 MR 替换该行。

编辑 inventory/baidu/demo/stg/manual.yml，把文档示例地址 192.0.2.11 改成真实私网 IP，填对端口，保留 pilot 组。提交并合入 main。此时登记信息包含 IP、端口及服务器公钥，登录私钥只保存在受控位置。

左侧菜单名称可能随语言变化。以下对象全部放在同一个 Organization（PoC 可用 Default）。

1. **Resources → Credentials → Add**。创建 gitlab-ops-read，类型 Source Control，Username 填 Deploy Token 用户名，Password 填 token 值。再建 ssh-demo-stg，类型 Machine，Username 填 ansible，SSH Private Key 粘贴管理机 ~/.ssh/awx_demo_stg 的完整私钥（含首尾行），Private Key Passphrase 填口令。权限提升留空。
2. **Projects → Add**。名称 ops-ansible，Source Control Type 选 Git，URL 填私有项目 HTTPS clone 地址，Branch 填 main，Credential 选 gitlab-ops-read。保存后点 Sync，进入同步任务看状态 Successful 和 commit。若为内部 CA，由管理员按 Operator 的 bundle_cacert_secret 配置 GitLab CA。
3. **Inventories → Add → Inventory**。命名 inv-baidu-demo-stg。在 Sources → Add 中命名 git-manual，Source 选 Sourced from a Project，Project 选 ops-ansible，Inventory file 选或输入 inventory/baidu/demo/stg/manual.yml。该库存仅由此来源管理，勾选 Overwrite 和 Overwrite Variables 以同步移除的主机及旧变量。保存后点该 Source 的 Sync。检查 Hosts 只有 bce-demo-stg-01，Groups → pilot 有该成员，主机变量显示真实地址。
4. **Templates → Add → Job Template**。按下表创建两份，Job Type 选 Run，执行环境用 Operator 配套默认 EE。Inventory、Project、Credentials、Playbook、Limit 全部固定。关闭 Privilege Escalation，首次关闭 Prompt on launch、额外变量输入和并发作业。Forks 用 1 即可。

   | 名称 | Inventory / Project | Playbook | Credentials / Limit |
   |---|---|---|---|
   | STG-连通检查 | inv-baidu-demo-stg / ops-ansible | playbooks/connectivity.yml | ssh-demo-stg / bce-demo-stg-01 |
   | STG-主机巡检 | 同上 | playbooks/node_report.yml | 同上 |

5. 点 **STG-连通检查 → Launch**，在 Jobs 打开本次作业，点 Run Ansible ping 事件查看返回值 pong。ping 模块验证 SSH 和远端 Python。再点 **STG-主机巡检 → Launch**，看 Show report 事件内的 host、kernel、user 和根分区数据。保存 Job ID、Inventory、Limit、Git revision 与实际主机名做验收记录。

**通过条件**：两次 PLAY RECAP 都列出预期的一台主机，failed=0、unreachable=0；巡检 user=ansible，主机名符合目标。绿色但显示 no hosts matched 或主机数为零，按未通过处理。按团队手册加第二台，复跑两份模板并确认每台都有独立结果。

参考：[AWX Operator 安装](https://ansible.readthedocs.io/projects/awx-operator/en/latest/installation/basic-install.html) · [固定版本源码](https://github.com/ansible/awx-operator/tree/2.19.1) · [自定义 CA](https://ansible.readthedocs.io/projects/awx-operator/en/latest/user-guide/advanced-configuration/trusting-a-custom-certificate-authority.html) · [AWX 用户指南](https://ansible.readthedocs.io/projects/awx/en/24.6.1/userguide/index.html)

</details>

<details>
<summary>在机器 A 用命令行运行 Ansible</summary>

在 A 执行过 `./start test` 后可直接复用它准备的 Python 环境。下面的命令从 A 向两台机器发起 SSH，使用同一份 playbook。先核对 --list-hosts 的结果。

```bash
. .venv/bin/activate
eval "$(ssh-agent -s)"
ssh-add ~/.ssh/awx_pilot_ansible
ansible-playbook -i inventory/pilot.yml playbooks/connectivity.yml --list-hosts
ansible-playbook -i inventory/pilot.yml -u ansible --private-key ~/.ssh/awx_pilot_ansible playbooks/connectivity.yml -v
ansible-playbook -i inventory/pilot.yml -u ansible --private-key ~/.ssh/awx_pilot_ansible playbooks/node_report.yml
```

单独使用 Ansible 时，在管理机用 Python 3.12 执行 `python3 -m venv .venv` 和 `.venv/bin/python -m pip install ansible-core==2.17.14`。创建自己的 pilot 组清单，按团队手册登记服务器公钥，再将上述命令的路径换成实际清单和登录密钥。

</details>

<details>
<summary>按项目或账号批量初始化 AWX 对象</summary>

### 填项目参数

在 A 执行 `. .venv/bin/activate`。终端使用与试点相同的 ansible-core 2.17.14 环境。

```bash
site_file=deploy/bootstrap/site.yml
(umask 077; test -e "$site_file" || cp "${site_file}.example" "$site_file")
vi "$site_file"
ansible-galaxy collection install -r deploy/bootstrap/requirements.yml
```

Git 和 UI 模式都用 manual_host 指定第一台。两台验收时，按 site.yml.example 中的注释填写 additional_hosts。每次重跑会按这些别名重设模板 Limit。

填写真实 git_url、git_branch、git_username、ssh_private_key_file。ssh_username 保持 ansible。organization 默认为现有的 Default。project_code、environment_code、provider 和 region 标识这份库存所属的项目、环境、云和地域。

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

### 初始化项目

从双机试点扩容的管理员，请先完成[填项目参数](#填项目参数)，用本节下方「保留原试点项目」里的三台机器示例更新参数文件，再执行下面的命令。

保持首页的端口转发，继续在已激活虚拟环境的终端运行。已有密码管理工具时可由它注入下列环境变量。SSH_KEY_PASSPHRASE 仅用于有口令的 SSH 私钥。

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

自动配置会创建四份模板。`connectivity` 和 `node_report` 固定主机，`run_script` 和 `initialize` 在启动时填写 Limit，按 `approved_targets` 核对选定范围。云模式批准列表为空时无法用这两个入口执行任务。初始化固定为 preview。脚本下拉框来自 `roles/custom_script/scripts.yml`。如需另建有变更权限的模板，见[选择新机进行初始化](team.md#选择新机进行初始化)。

之后把同事的个人 AWX 账号加入对应的 ops-云厂商-项目-环境 Team。需要直接点击 UI 创建相同对象时，见本页手工设置与云同步章节。自动初始化会按配置生成带项目环境前缀的名称，示例 git 模式的库存为 inv-baidu-demo-stg-git。

给每个项目环境单独保留参数副本，存放在仓库外。复用同一 GitLab 仓库时可共享 Project。不同 Git 地址须使用独立 git_project_name 和 git_credential_name。项目内多个独立账号要有不同 project_code。Git 和 UI 模式的第二台示例（Git 模式的地址以清单为准）：

```yaml
additional_hosts:
  - name: bce-demo-stg-02
    address: 192.0.2.12
    port: 22
```

<details>
<summary>保留原试点项目，改用 site.yml 持续管理 A、B、C</summary>

若已按团队手册把 C 加入 `inventory/pilot.yml`，复制示例后按下面的值**替换**同名字段，保留其他默认项。仍要填写自己的 `git_url` 和 `git_username`，传入原项目只读令牌和试点私钥口令。确认要保留的主机都在名单内，再执行本节的 configure.yml 命令。以后维护该文件，不再由 `./start test` 重设目标。

```yaml
git_project_name: pilot-ansible
git_credential_name: pilot-gitlab-read
project_code: pilot
environment_code: stg
provider: baidu
source_mode: git
manual_source_path: inventory/pilot.yml
manual_host: machine-a
additional_hosts:
  - name: machine-b
  - name: machine-c
ssh_username: ansible
ssh_private_key_file: ~/.ssh/awx_pilot_ansible
```

</details>

转入正式环境后，每个项目和账号环境使用自己的 site.yml。

</details>

<details>
<summary>直接从 AWX 同步百度云 BCC 或火山引擎 ECS</summary>

AWX 的 Project 指向 Git 中的 playbook；Inventory 管理主机。多个业务项目可以复用同一个 AWX Project。以 payments 的 STG 为例，先建 Team 与 SSH Machine Credential，再按来源选下面的做法，最后用 Job Template 绑定对应的 Inventory、Project、playbook 和 SSH 凭据。

| 主机从哪里来 | AWX 怎么配 | 新机何时出现 |
|---|---|---|
| 值班人员手工录入 | 建 inv-payments-stg-ui，在 Groups 建 pilot，在组里 Add Host，设 ansible_host 和端口 | 保存后立即出现。具体操作见团队手册 |
| Git 中维护 YAML | Source 选 Sourced from a Project，路径指向该项目的 manual.yml | 更新 Git 后依次 Sync Project、Sync Source |
| 百度 BCC / 火山 ECS 实时 API | 每个云账号、项目、环境和地域建一个 Source，使用下文的可执行 Python 清单脚本 | 点 Sync 或按计划刷新时重新查云 API，自动发现新增的运行中实例 |
| 百度 BCC 快照 | 在管理机运行已有的快照脚本，经 MR 后同步生成的 YAML | 上次快照的内容可由 Git 审计。见下方的百度云快照 |

UI 手工库存与云同步库存分开建，示例分别命名 inv-payments-stg-ui、inv-payments-stg-bcc-bj。这样每台机器的增删都有明确来源，Overwrite 的范围也容易核对。

### 准备有云 SDK 的清单执行环境

由平台组在能拉取基础镜像的构建机操作。以下地址换成集群能拉取的私有镜像地址；构建只要做一次，各账号共用。镜像中没有云密钥。

```bash
IMAGE=registry.example.com/ops/awx-cloud-inventory:1
docker build -t "$IMAGE" deploy/inventory-ee
docker run --rm --entrypoint python3 "$IMAGE" -c 'import baidubce, volcenginesdkecs, yaml'
docker push "$IMAGE"
```

AWX → Execution Environments → Add，命名 cloud-inventory-ee，Image 填上述地址；私有仓库按需关联 Container Registry 凭据。**Inventory Source** 选此 EE。用于 ping 和巡检的 Job Template 可继续用默认 AWX EE。

### 让 AWX 保管云凭据

以管理员身份进入 Administration → Credential Types → Add，创建 Cloud inventory AK/SK。Input configuration 填：

```yaml
fields:
  - id: access_key
    label: Access key
    type: string
  - id: secret_key
    label: Secret key
    type: string
    secret: true
required: [access_key, secret_key]
```

Injector configuration 填：

```yaml
env:
  CLOUD_ACCESS_KEY: "{{ access_key }}"
  CLOUD_SECRET_KEY: "{{ secret_key }}"
```

在 Resources → Credentials 选此类型，为每个目标账号创建独立只读凭据。百度凭据需能列举指定地域的 BCC，火山凭据需能调用 ECS DescribeInstances。该版本入口使用 AK/SK；跨账号先取得目标账号的查询身份。运维账号的私网连接、SSH 私钥和 Git 拉取凭据各有独立用途。

### 点 Sync，从 API 获取 Hosts

1. 确认 GitLab 分支包含有执行位的 tools/cloud_inventory.py，并已在 AWX Sync Project 成功。新建一个空 Inventory，Sources → Add → Sourced from a Project，选择该 Project，Inventory file 输入 **tools/cloud_inventory.py**；Execution Environment 选 cloud-inventory-ee；Credentials 加入该账号的 Cloud inventory 凭据。
2. Source Variables 按下面两组之一填写。项目标签决定主机别名；能看到哪些实例由**实际凭据和地域**决定。两种云分别使用独立 Source。首轮可将 PILOT_INSTANCE_IDS 留空字符串，再根据首次发现结果选择一两台。该字段接受逗号分隔的真实实例 ID。
3. 确认库存只由该来源维护后启用 Overwrite、Overwrite Variables，保存，点 Sync。在同步作业检查 Successful 和导入数量。打开 Groups → cloud_discovered 对照控制台核对实例和私网 IP。需要定时刷新时在此库存来源的 Schedules 添加频率，如每小时。
4. 对网络已通的实例，填入 PILOT_INSTANCE_IDS、保存、再 Sync，在 pilot 组确认成员。为这些别名配置经核实的服务器公钥，在目标机授权 Machine Credential 的登录公钥，复制 STG 模板并把 Limit 指到一个真实别名。先跑 ping，再跑巡检。以后在同账号同地域新增运行中的机器，下次同步会自动进入 cloud_discovered；两个试点 playbook 都只选择 pilot 组。

**百度云北京**

```yaml
CLOUD_PROVIDER: baidu
CLOUD_PROJECT: payments
CLOUD_ENVIRONMENT: stg
CLOUD_REGION: bj
PILOT_INSTANCE_IDS: ""
ANSIBLE_INVENTORY_ANY_UNPARSED_IS_FAILED: "true"
```

**火山引擎北京**

```yaml
CLOUD_PROVIDER: volcengine
CLOUD_PROJECT: payments
CLOUD_ENVIRONMENT: stg
CLOUD_REGION: cn-beijing
PILOT_INSTANCE_IDS: ""
ANSIBLE_INVENTORY_ANY_UNPARSED_IS_FAILED: "true"
```

脚本分别处理 BCC marker、ECS NextToken，只输出运行中实例的内网 IPv4；火山云取主网卡 PrimaryIpAddress。若纳管 ID 已停机或消失，同步会失败以提醒核对，确认退役后从纳管列表中移除再同步。遇到 ModuleNotFoundError 先检查来源选用的 EE，鉴权失败检查账号、地域、只读权限和时钟，超时检查该执行环境到云 API 的出口。AWX 创建主机记录后，还须从实际作业网络验证 SSH。

参考：[AWX 项目型 Inventory Source](https://ansible.readthedocs.io/projects/awx/en/24.6.1/userguide/inventories.html) · [百度 BCC SDK](https://github.com/baidubce/bce-sdk-python) · [火山引擎 Python SDK](https://github.com/volcengine/volcengine-python-sdk)

云主机的服务器公钥要按生成的别名登记，例如 bce-payments-stg-bj-i-xxxx。云同步默认连接 SSH 22 端口。自动初始化时填写 pilot_instance_ids，并按相应账号注入只读 AK/SK。

</details>

<details>
<summary>百度云快照，通过 GitLab 审核主机变化</summary>

在能访问百度云 API 的管理机运行 Python 脚本，用对应账号的只读身份分页查询 BCC 实例，将批准试点的实例写入 YAML。通过 MR 后，AWX 从 GitLab 同步该文件。这样二十几个账号可以逐步接入，AWX 默认执行环境无需安装百度 SDK。每次刷新需要重新运行拉取、评审和同步；UI 中的清单反映上次成功同步的版本。

### 1 · 确定查询身份和目标范围

以 demo 项目的 STG 百度云账号、北京地域为例，先从控制台记下一台已打通 SSH 的 **BCC 实例 ID、地域和私网 IP**。在这个账号配置只允许查询 BCC 实例列表的 IAM 身份，向管理员确认实际授予的动作、账号和地域。已有运维账号可协助分配子账号只读凭据。本脚本使用环境变量传入一对 AK/SK；没有实现组织遍历、扮演角色或带 session token 的临时凭据流程。若你们只允许用临时角色，先走手工清单，接入现有身份代理后再启用自动发现。

先执行 `cp tools/baidu/stg.example.json ~/stg.json`，在个人副本 ~/stg.json 替换 pilot_ids 中的示例 ID，可指定两个。region 使用该地域端点的缩写，如北京 bj。脚本使用 HTTPS 的 bcc.<region>.baidubce.com；运行前从百度云官方端点列表确认地域可用。切换到其他账号前切换身份及配置文件，分别生成清单。project 和 environment 是本地归属标签，最终用控制台核对实例 ID、内网 IP 与账号归属。

### 2 · 生成并检查快照

仓库根目录，用 Bash 执行。管理机需要 Python 3.10+，可访问 Python 包源和百度 BCC API。先建工作分支。不将 AK/SK 写入 Git、命令参数或 CI 日志。

```bash
git switch -c inventory/demo-stg-bj
python3 -m venv .venv-bce
. .venv-bce/bin/activate
pip install -r tools/baidu/requirements.txt
read -rsp '当前 STG 的 AK: ' BCE_ACCESS_KEY_ID; echo
read -rsp '当前 STG 的 SK: ' BCE_SECRET_ACCESS_KEY; echo
export BCE_ACCESS_KEY_ID BCE_SECRET_ACCESS_KEY
python tools/baidu/snapshot.py ~/stg.json inventory/baidu/demo/stg/bcc-bj.yml
# 确认上一条退出码为 0 后继续
unset BCE_ACCESS_KEY_ID BCE_SECRET_ACCESS_KEY
cat inventory/baidu/demo/stg/bcc-bj.yml
```

输出中每个别名形如 bce-demo-stg-bj-i-xxxxx，实例 ID 决定稳定标识，ansible_host 来自 BCC internalIp。脚本只接受批准 ID 的 Running 实例；缺少实例、IP 无效、分页异常或 API 失败会报错，旧文件不会被一次不完整的拉取替换。出现失败先核对账号、region、权限、ID、状态和网络；不要把旧文件当作本次刷新结果。

核对实例列表、私网 IP、账号和数量，为每个**新别名**在 ssh/known_hosts 加入经控制台确认的服务器公钥。目标机按团队手册配置同一环境的登录公钥。安装了 ansible-core 的终端可先执行：

```sh
ansible-inventory -i inventory/baidu/demo/stg/bcc-bj.yml --graph
ansible-playbook -i inventory/baidu/demo/stg/bcc-bj.yml playbooks/connectivity.yml --list-hosts
```

### 3 · 接入 AWX，保留可回退的试点

1. 将账号配置、生成的 bcc-bj.yml 和服务器公钥一起提交 MR。评审关注新增、移除、私网地址变化和是否跨账号。合并后 Sync Project。
2. 新建独立 Inventory：inv-baidu-demo-stg-bcc。Sources → Add → Sourced from a Project，选 ops-ansible 和 inventory/baidu/demo/stg/bcc-bj.yml，开启 Overwrite、Overwrite Variables。点 Sync，检查 pilot 及主机变量，与控制台比对。
3. 复制 STG-连通检查和 STG-主机巡检，Inventory 改为新建的 BCC 库存，保留 ssh-demo-stg，Limit 改为**生成文件里的单个别名**。先 ping，再执行脚本。确认返回的远端主机名和预期相符。之后可将第二个批准 ID 加入配置，重新拉取、评审和同步。
4. 验收后选择一个库存作为该组机器的日常入口，停用旧模板的执行授权，避免重复操作。要下线某个实例，在 pilot_ids 移除其 ID 并重新生成、评审和同步。下线最后一台时，手工提交空的 pilot.hosts 与空纳管列表并停用模板；生成器会拦住意外的空名单。
5. 扩展时按账号和地域分别配置与输出（例如 ~/payments-prd-bj.json → inventory/baidu/payments/prd/bcc-bj.yml），不同账号独立运行。后续如需定时发现，可在受保护的 Runner 上按账号注入只读凭据并生成 MR，沿用这里的审核和同步步骤。

参考：[百度智能云 BCC 文档与 API 手册](https://cloud.baidu.com/doc/BCC/index.html) · [百度官方 Python SDK](https://github.com/baidubce/bce-sdk-python) · [BCC 实例字段模型](https://github.com/baidubce/bce-sdk-go/blob/master/services/bcc/api/model.go)

</details>

<details>
<summary>部署文件、Operator 版本和执行环境</summary>

### 部署所需文件

| 仓库路径（相对于 deploy/） | 用途 | 谁准备或填写 |
|---|---|---|
| [../start](../start) | 首页的交互入口，安装、授权和双机测试 | 在 A 上运行 |
| [install.sh](../deploy/install.sh) | 安装控制器、验证数据库 Secret、创建 AWX，等待 Web 与 Task 就绪 | 管理员在有 kubectl、Bash、Python 3 的管理机运行 |
| [awx/operator/operator-2.19.1.yaml](../deploy/awx/operator/operator-2.19.1.yaml) | 已渲染的上游控制器资源，包括 namespace、CRD、RBAC、Service、Deployment | 随仓库提供，安装脚本直接使用本地文件 |
| [awx/operator/kustomization.yaml](../deploy/awx/operator/kustomization.yaml)、[LICENSE](../deploy/awx/operator/LICENSE) | 对同一份本地清单执行 kubectl kustomize 的入口、上游开源许可 | 随仓库提供 |
| [awx/instance/postgres-secret.yaml.example](../deploy/awx/instance/postgres-secret.yaml.example) | 数据库连接模板 | DBA 提供内网可写域名、端口、库名、用户名、密码，管理员填本地副本 |
| [awx/instance/awx.yaml](../deploy/awx/instance/awx.yaml) | AWX 实例、副本数、访问方式和数据库 Secret 引用 | 随仓库提供，Operator 据此创建和管理 Web、Task 等组件 |
| [bootstrap/site.yml.example](../deploy/bootstrap/site.yml.example) | 一个项目环境的参数，包括 Git、SSH、清单来源、地域和试点主机 | 管理员填本地副本，可按账号保存多份在仓库外 |
| [bootstrap/configure.yml](../deploy/bootstrap/configure.yml)、[requirements.yml](../deploy/bootstrap/requirements.yml) | 用 AWX 官方模块创建项目、凭据、库存、相应来源、模板及执行团队 | 在能访问 AWX API 的管理机上执行 |
| [bootstrap/verify_job.yml](../deploy/bootstrap/verify_job.yml) | 依次运行连通和巡检作业，读取每台主机的结果 | 通过 run_smoke=true 启用 |
| [inventory-ee/Dockerfile](../deploy/inventory-ee/Dockerfile) | 在配套的 AWX 执行镜像中安装百度 BCC 和火山 ECS SDK | 云 API 模式下构建一次并推至自己的镜像仓库 |

运行内容也随**同一个 Git 仓库**交付。手工清单在 [inventory/](../inventory/)，实时发现入口是 [tools/cloud_inventory.py](../tools/cloud_inventory.py)，百度分页实现复用 [tools/baidu/snapshot.py](../tools/baidu/snapshot.py)。连通、巡检、自定义脚本和初始化预览模板执行 [playbooks/](../playbooks/) 和 [roles/](../roles/) 中的内容。SSH 信任配置在 [ssh/known_hosts](../ssh/known_hosts)。本地 CLI 和 AWX 共用这些文件，请克隆整个仓库。

上游清单来自 awx-operator 2.19.1 的 config/default，渲染时使用命名空间 awx 和镜像 tag 2.19.1。可审计上游提交 [dd37ebd](https://github.com/ansible/awx-operator/tree/dd37ebd440edf953d822f2c134833a44a8e77532)。安装时集群仍需要能拉取清单和 Operator 引用的镜像，构建机需要能下载 SDK，管理机需有配套 Ansible collection 或内部镜像源。

在装有 kubectl 的管理机执行：

```sh
kubectl config current-context
kubectl get nodes
kubectl auth can-i create customresourcedefinitions.apiextensions.k8s.io
kubectl auth can-i create clusterroles.rbac.authorization.k8s.io
```

```sh
kubectl apply --server-side -f deploy/awx/operator/operator-2.19.1.yaml
kubectl wait --for=condition=Established crd/awxs.awx.ansible.com --timeout=2m
kubectl -n awx rollout status deployment/awx-operator-controller-manager --timeout=5m
```
| 要改什么 | 配置入口 | 本仓库的取值或操作 |
|---|---|---|
| Operator 版本、安装命名空间 | deploy/awx/operator/operator-2.19.1.yaml | 2.19.1、awx |
| Web、任务服务、访问方式 | deploy/awx/instance/awx.yaml 的 spec | 各 1 个副本、ClusterIP、无 Ingress；通过端口转发试用 |
| 数据库地址、身份、TLS | 同命名空间的 awx-baidu-postgres Secret | CR 显式引用；用 postgres-secret.yaml.example 制作真实 Secret，type 为 unmanaged |
| AWX 应用级设置 | UI 的 Settings，或 CR 的 spec.extra_settings | 初次沿用配套默认值。需声明式管理的 Django/AWX 设置可用 extra_settings；由此加载的设置在 UI 可能只读 |
| Git 仓库、Inventory、凭据、作业模板和授权 | AWX UI / API | 存于外部数据库。创建步骤见本页的手工配置章节，数据库恢复要配套保管 AWX SECRET_KEY |
| Playbook 的 SSH 行为 | ansible.cfg、playbooks/group_vars/all.yml | 启用主机密钥核验，按唯一别名查 ssh/known_hosts |
| Ansible 版本、collections 和 Python SDK | Execution Environment（EE）容器镜像 | 内置作业只用 ansible.builtin，选配套 AWX EE。实时云发现的清单来源另选装有 SDK 的 EE |

**谁需要装 Ansible**。AWX 提供 UI、权限、作业调度和日志。实际跑 playbook 的 EE 已含 ansible-core、ansible-runner 和打包的 collections。装好 AWX 并能拉取配套 EE 后，可以直接点 Launch。目标 Linux 主机准备 SSH、相应登录公钥和兼容的 Python 3；首页的 `./start test` 会在 A 上另外安装用于初始化的 ansible-core。Jobs 详情可以看到使用的 EE；临时把模板 Verbosity 调到 2，检查实际作业日志的版本信息，或在相同镜像中运行 ansible --version。

管理员改 CR 后运行 `kubectl apply -f deploy/awx/instance/awx.yaml`，由 Operator 重新协调。查看可配置字段用 `kubectl explain awx.spec --recursive`，查看本次部署对象用 `kubectl -n awx get awx awx -o yaml`。镜像、资源 requests 等未在 CR 显式指定的字段沿用该版本的 Operator 默认值。直接改容器内生成的 settings.py 或 Operator 管理的 Deployment 会在重建后丢失。

参考：[AWX Operator 2.19.1 配置](https://github.com/ansible/awx-operator/tree/2.19.1/docs/user-guide) · [AWX 24.6.1 执行环境](https://ansible.readthedocs.io/projects/awx/en/24.6.1/userguide/execution_environments.html)

</details>

<details>
<summary>数据库管理员建库示例</summary>

数据库管理员在百度云控制台创建独立登录角色和以其为所有者的空库，例如 awx。若通过 psql 管理，可由有权限的 DBA 在已有实例的维护库内执行一次以下命令，按提示设置密码。受管数据库禁用建角色时使用控制台授权。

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

</details>

## 云主机首次启动

新建机器时就要有可信的登录方式。优先让公司镜像与账号平台负责基础加固、补丁、Python 3、OpenSSH、日志审计、时间同步和 ansible 的授权。禁止复制其他实例的 SSH 主机私钥。云厂商 API 拉取的是资产信息，不能代替首次授权。

<details>
<summary>仅限允许 cloud-init 和本地账号的新测试机，展开查看示例</summary>

下面是新建 Ubuntu 测试机的用户数据示例，供平台管理员先在隔离环境验证。确认镜像支持 cloud-init、数据源已启用、现有默认管理账号符合公司策略并且有控制台恢复途径。使用集中身份管理的机器请改用公司的开户流程。不要在现有 GitLab 服务器上重新执行首次启动流程。

```yaml
#cloud-config
users:
  - default
  - name: ansible
    lock_passwd: true
    shell: /bin/bash
    sudo: false
    ssh_authorized_keys:
      - "restrict ssh-ed25519 REPLACE_WITH_APPROVED_PUBLIC_KEY_BODY awx-stg"
package_update: false
package_upgrade: false
package_reboot_if_required: false
```

把示例公钥整行替换为对应项目和环境的受限登录公钥。只能放公钥，不要放 GitLab 令牌、云密钥、登录私钥或 sudo 密码。示例锁定新账号的密码登录，不授予 sudo，不改动全局 SSH 策略。它不能撤销已有账号或其他策略已经授予的权限。首次启动由镜像内部的系统服务执行，仍需平台团队审批。

如公司批准在新机首次启动时安装指定补丁，可在**隔离测试镜像**中将上面的 `package_update` 改为 `true`，并在同一级增加下方的包清单。使用公司签名的软件源快照，版本填安全团队批准的完整版本，先核对依赖和服务重启影响。不要直接套用占位符。对已投产的主机走维护窗口，不重跑 cloud-init。

```yaml
packages:
  - [openssl, "REPLACE_WITH_APPROVED_UBUNTU_VERSION"]
```


上线前在云控制台运行 `cloud-init status --wait`、`id ansible`、`python3 --version` 和 `cat /etc/ssh/ssh_host_ed25519_key.pub`。核对已批准的账号权限及唯一的服务器公钥，按实际别名登记，再执行[团队验收](team.md#新机上线与补丁验收)。补丁由公司镜像或专用平台安装。

</details>
