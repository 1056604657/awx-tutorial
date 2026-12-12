# 团队日常操作

第一次部署请从[仓库首页](../README.md)开始。A、B 是试点机器。这里从同事接手后的第一次执行讲起。

## 选择机器执行脚本

打开 AWX → Templates，找对应项目和环境的 `run_script`，点火箭按钮。在 Limit 填 `machine-a` 或 `machine-a,machine-b`，下一页选脚本，核对清单和凭据后再 Launch。默认 `hello` 只打印主机名和账号，`disk` 只运行一次 `df -Pk /`。在 Jobs 对照每个别名的实际输出。**没有匹配主机不算成功。**

两个新入口都只处理 `pilot` 的成员。自动创建的模板还会核对固定变量 `approved_targets`，取自项目参数中明确批准的别名或实例 ID。用英文逗号分隔，不能留空、重复、填组名、用通配符或混入清单外的主机。CLI 默认以当前清单的 pilot 组作为范围。多台时按顺序逐台执行，首台出错后停止，前面成功的机器不会自动回滚。

## 添加自定义脚本

给日常执行团队的脚本目录只收录**只读、无需 sudo** 的脚本。以查看运行时间为例，在 A 的私有仓库中执行以下命令。

```bash
git switch -c feature/uptime
cat > roles/custom_script/files/uptime.sh <<'SCRIPT'
#!/bin/sh
set -eu
uptime
SCRIPT
```

1. 打开 [scripts.yml](../roles/custom_script/scripts.yml)，在 `- disk` 下方同样缩进增加 `- uptime`。编号用小写字母开头，后面只用小写字母、数字和下划线。AWX 选择列表和 Playbook 从这个文件读取编号。不要接收任意命令、路径或密码。
2. 运行 `. .venv/bin/activate` 和 `sh tools/validate.sh`。提交新的脚本和清单，发起 MR，评审权限、失败退出码和日志是否泄露敏感信息。修改已有脚本时也走相同流程。
3. 合并后在 AWX 同步 Project。新增或删除编号时还需更新 Survey。试点可在 A 拉取最新 GitLab main 后重跑 `./start test`，正式环境重跑[项目初始化](advanced.md)的 configure.yml。也可在模板 Survey 编辑 `script_id` 的单选列表，保持每行一个编号。先对一台 STG 机器验证，再扩范围。
4. 写操作要独立审批、独立模板、明确回退方案和正确的 changed 状态，不能放进这个共享只读列表。脚本本身具备 `ansible` 账号的全部文件权限，`changed_when: false` 只影响报告，无法阻止写文件。

## 选择新机进行初始化

同一份 [initialize.yml](../playbooks/initialize.yml) 有三个动作。**默认模板固定为预览。** 当天试用只需点预览，不用做下面的正式操作。

| 动作 | 登录凭据 | 效果 |
|---|---|---|
| `preview` | `ansible`，尚未开户时用单独的 `awxinit` | 查询账号是否存在，展示目标和计划，不提权 |
| `create_account` | 仅限经批准的临时 `awxinit` | 仅在开户任务使用 sudo，创建普通用户、家目录并写入首把受限公钥 |
| `run_script` | 仅限 `ansible` | 运行[初始化脚本](../roles/initialize/files/initialize.sh)。当前只打印一行，安全配置、补丁和重启均未启用 |

### 新机从未接入 AWX 时

1. **先有一种可信的首次登录方式。** 优先用公司镜像、账号平台或 [cloud-init](advanced.md#云主机首次启动) 预置 `ansible`。已有该账号时跳过开户。若公司允许 AWX 开户，先由平台团队预置临时非 root 账号 `awxinit`、独立密钥及获批 sudo 权限。没有任何登录方式时，AWX 无法远程创建第一个用户。不要向 AWX 上传员工 `hmkc` 凭据。
2. **准备登录公钥。** 使用本环境专用密钥对，`cat ~/.ssh/awx_pilot_ansible.pub` 可查看试点公钥。正式环境单独生成。下面 `automation_public_key` 用原始 `.pub` 里的 `ssh-ed25519 …`，不要带 `restrict` 前缀，也不能用服务器主机公钥。对应私钥只存入受控的日常 Machine 凭据。
3. **登记资产。** 将新机放入本项目的 pilot 组，核对 IP、实例 ID、环境和服务器公钥，合并到私有 GitLab 并同步。若第一次还没有日常登录权限，按[管理员参考](advanced.md)运行 configure.yml 时不加 `run_smoke=true`，先创建对象。后续更新 `additional_hosts` 或 `pilot_instance_ids` 后重新配置，使 `approved_targets` 与实际授权一致。
4. **单独建引导模板。** 管理员在 Credentials 建临时 Machine 凭据，Username 填 `awxinit`，用专用密钥，需要时将 Privilege Escalation Method 设为 sudo，密码使用受控凭据或启动时询问。不要填进 Git、Inventory 或 Extra Variables。创建一份独立且仅平台管理员能执行的 Job Template，Playbook 选 `playbooks/initialize.yml`，固定 Credential、Project、Inventory、Limit 和受保护的代码版本。不要勾选模板全局 Privilege Escalation，关闭启动时传参、修改 Limit、标签和凭据。先不填动作运行一次，确认输出为 `account: absent`。
5. **审批后开户。** 以新机别名 `payments-stg-01` 为例，固定 Limit 为 `payments-stg-01`，由模板管理员填下面的 Variables。先用 Check 模式核对目标及参数，获批后改 Run 执行。Check 会跳过开户，不能代替验证真实的 sudo 权限。

```yaml
init_action: create_account
approved_targets: [payments-stg-01]
confirm_hosts: payments-stg-01
automation_public_key: "ssh-ed25519 替换为本环境公钥的Base64字段"
```

多台时，`approved_targets` 列出每个批准的别名，`confirm_hosts` 需与 Limit 的完整字符串完全一致，例如 `payments-stg-01,payments-stg-02`。这是防误操作的核对项，审批由公司系统或 AWX Workflow 落实。开户模板涉及特权，**不要授予日常执行团队权限**。有权修改项目代码、凭据或模板的人能影响特权操作。若公司只允许固定系统命令、禁止 Ansible 脚本提权，请走账号平台或镜像方案。

6. **交接并撤销。** 在普通凭据下先跑 `run_script → hello` 验证 `user=ansible`。成功后撤回临时 SSH 和 sudo 授权，停用临时模板和凭据。若已有账号及本脚本写入的相同公钥，重复运行不会新增授权。若同名账号、公钥或家目录冲突，停止并由管理员核对。失败后检查可能部分创建的账号，不自动删除用户。
7. **运行初始化脚本。** 另建受控模板，仍用 `playbooks/initialize.yml`，这次选普通 `ansible` 凭据。固定 Limit 和 Variables，填 `init_action: run_script`、`approved_targets`、`confirm_hosts`，不需要公钥和 sudo。执行成功只显示 `init-demo`。后续按脚本里的注释逐项开发和评审。需要改系统策略、安装补丁时走下方的变更流程。

### 同一份代码在 A 上用命令行测试

在仓库根目录执行，先按[管理员参考](advanced.md)把试点密钥加入 ssh-agent。以下两条只读，第二条只预览。

```bash
. .venv/bin/activate
ansible-playbook -i inventory/pilot.yml -u ansible playbooks/run_script.yml --limit machine-a -e script_id=hello
ansible-playbook -i inventory/pilot.yml -u ansible playbooks/initialize.yml --limit machine-a,machine-b
```

## 正式使用前

本仓库用于试点。正式接入前，按公司流程审核 AWX、Operator、执行镜像与 Ansible 版本的维护状态和漏洞。当前管理机固定的 ansible-core 2.17 已结束上游维护，应在隔离环境验证受支持的版本、镜像摘要和回退方案后再上线。

1. **给团队一个固定入口。** 试点的端口转发随终端关闭而结束。请平台管理员用现有内网域名和 TLS 证书，将 HTTPS Ingress 指向 awx 命名空间的 awx-service 端口 80，验证登录和 Jobs 实时输出。
2. **验证恢复。** DBA 备份百度云 PostgreSQL，平台管理员在密钥库备份 awx-secret-key 和数据库连接凭据。用隔离环境验证能恢复模板、解密凭据并跑通一次 STG 连通检查。
3. **建立首个正式项目。** 从下方“从一套 STG 扩展到多个账号”开始。给项目 STG 建独立的登录密钥和清单。试点用的 machine-a、machine-b 和 awx_pilot_ansible 私钥只供测试。
4. **用普通账号验收。** 让一名同事从正式入口登录，确认能执行授权的模板、查看输出，再按同样方式接入其他同事。

## 谁用什么权限

平台管理员维护 AWX、实例组、凭据和模板；项目维护者向 GitLab 提 MR，评审者检查主机范围、脚本行为和输出。给执行同事建个人账号，加入项目对应的 Team，在指定 Job Template 的 Access 页添加该 Team 的 Execute 角色；让一名普通成员实际登录，确认能启动 STG 模板并查看自己的作业结果。PRD 模板单独授权，GitLab main 使用保护分支与代码评审。能修改 playbook 的人能影响使用对应 Machine Credential 的目标机，应只让受信任的维护者合并。

使用自动初始化的环境，请同时更新本地 site.yml 的 additional_hosts 或 pilot_instance_ids。下一次初始化会据此生成巡检模板 Limit 和可选主机名单。自动复测命令见[管理员参考](advanced.md)。

## 值班同事运行一次巡检

1. 打开 Templates，核对模板名里的项目和环境。在详情确认 Inventory 和 Limit，对照本次工单的主机。
2. 对新接入机器先运行连通检查，点开每台主机的事件；通过后运行巡检。
3. Jobs → 本次 Job → Output 找到 Show report 和 PLAY RECAP。把 Job ID、Git 提交、操作人、主机范围和失败主机记入工单。若执行到中途失败，先看已经成功的机器，再决定是否只重跑失败主机。写操作需要核对副作用和回滚方法。

## 设置定时巡检

在已验收的巡检模板下选 Schedules → Add，明确时区、开始时间和频率。首次触发后到 Jobs 核对运行主机和结果。Inventory Source 的 Schedule 只负责更新清单。

## 新机上线与补丁验收

**先确定谁能做什么。** 同事用各自的 AWX 账号点模板，目标机看到的 SSH 用户统一为 `ansible`。通过 AWX Job ID、操作人、Git 提交和工单关联个人操作。每个项目、环境、用途单独发密钥，账号同名也不共用全公司的私钥。若公司要求每个人在主机上也必须有独立身份，需先对接公司的身份系统。

| 阶段 | 由谁执行 | 放行条件 |
|---|---|---|
| 创建云主机 | 云平台团队通过批准的镜像或 [cloud-init](advanced.md#云主机首次启动) | 已打基础补丁、完成安全设置、预置 ansible、Python 和 SSH，主机密钥唯一 |
| 发现与授权 | 资产管理员 | 云 API 只更新资产。核对项目、账号环境、实例 ID、内网 IP 和服务器公钥，只把批准的机器放入 pilot 并固定模板 Limit |
| 接入验收 | AWX 普通账号作业 | 连通、只读巡检、下方的主机验收都通过，并核对实际主机名单。未通过的机器保持隔离 |
| 安装补丁或更改系统配置 | 公司的镜像流水线或已批准的补丁平台 | 关联审批单、备份或可恢复快照、维护窗口。先 STG 单机，再逐批部署。重启另行审批 |
| 复验与放行 | 业务负责人和安全团队 | 重新执行验收、确认运行中的内核、服务健康和公司合规扫描。异常就停止扩散并按预案恢复 |

### 在 AWX 增加一个只读验收模板

1. 在 GitLab 编辑 [批准清单](../roles/host_acceptance/vars/main.yml)，用安全团队批准的工单号和精确包版本替换空配置。按系统版本和 CPU 架构分组。Debian 系使用完整包版本，RPM 系使用 `epoch:version-release`。经 MR 审核合并，再同步 AWX Project。
2. 管理员复制原来的 `node_report` 模板，名称改为「新机验收」，Playbook 选 [playbooks/host_acceptance.yml](../playbooks/host_acceptance.yml)，保留本环境的 ansible 凭据，关闭提权和启动时传参，Limit 固定为一台新 STG 机器。只给验收团队 Execute。
3. 点 Launch，看 Jobs 输出的系统标识、运行内核、工单号和版本对比。没有匹配配置时会打印系统标识并失败。多个目标时逐台执行，失败即停。每次核实作业实际覆盖所有预期主机，空跑不算验收通过。

验收还检查实际 UID、常见高权限组和 `/etc/passwd` 的属主及写权限。它只比较清单内的包，精确版本不同（包括更高版本）均需复核。它无法判断所有 sudoers、ACL、漏洞修复状态或所有公司基线。模板不安装软件、不修改 SSH、不重启。系统管理团队仍需从主机侧禁止 root SSH 登录、限制 ansible 的登录来源和权限，审计密钥及 sudo 策略。

### 变更作业的边界

自动创建的日常模板和预览均不授予 sudo。首次开户是单独审批的例外。若公司允许审批后执行指定操作，优先使用补丁平台的受控接口，或安全团队维护的固定操作入口。Linux 的 sudo 即使不直接登录 root，也可能以 UID 0 运行。禁止特权执行时，应完全走镜像替换或公司管理平台。

如后续对接 AWX Workflow，可按「只读预检 → 独立审批 → 固定变更 → 健康检查 → 版本复验」配置。只给值班人员 Workflow 执行权，不能直接执行变更节点或修改模板、凭据、Inventory、Project 和受保护分支。不要给通用脚本模板下发特权凭据。两把密钥如果登录同一个有免密 sudo 权限的 Unix 账号，通常拥有相同的提权能力。不要给 ansible 配置全局免密 sudo。

### 已用过旧版试点

1. 暂停旧作业和调度。若曾向员工账号 `hmkc` 下发 AWX 公钥，优先让管理员按指纹核对并撤销**仅属于旧 AWX 的那把公钥**，停用旧 Machine 凭据。不要删除员工账号或员工自己的密钥。核查历史作业，旧版 `awxops` 的遗留授权也应单独盘点。Git 更新不会替你撤销已发放的密钥。
2. 先备份私有仓库，通过 MR 同步新版代码。保留自有清单和经核验的主机公钥。按首页 2.4 重新生成 `awx_pilot_ansible`，只给独立的 `ansible` 登记新公钥，不能复用员工密钥。已有私有项目不用重建。
3. 试点重跑 `./start test`，正式环境更新 `site.yml` 中的 `ssh_username: ansible` 和密钥路径，再执行对应初始化。核对模板改用 `ssh-ansible-…`，无全局提权，旧 Inventory 变量没有覆盖登录账号。验收后再恢复调度。

## 加一台机器

为每个新环境单独运行 `ssh-keygen -t ed25519 -f ~/.ssh/awx_payments_stg`。由账号团队通过受管平台把登录公钥分发到已批准的 ansible。若允许本地登记，可将原始 .pub 和 tools/prepare-target.sh 放到目标机，在 ansible 的终端执行 `bash prepare-target.sh payments-stg-01 < awx_payments_stg.pub`。在可信通道核实输出的服务器指纹，把以别名开头的最后一行加进私有仓库 ssh/known_hosts。将本环境的私钥、口令和登录用户名 ansible 配到 AWX Machine 凭据。

新项目可以手工维护主机，也可以在 AWX 点 Sync 直接调用百度云或火山云 API。建来源、挂凭据、定时刷新的步骤见[新项目清单接入](advanced.md)。

**Git 管理清单（首选）**：在目标机授权该环境的登录公钥，核对服务器公钥并加入 ssh/known_hosts。编辑对应 manual.yml，例如在 pilot.hosts 下与第一台并列加入：

```yaml
        payments-stg-02:
          ansible_host: 192.0.2.12  # 换成真实地址
          ansible_port: 22
```

提 MR，确认项目、环境、别名、端口和 IP。合并后在 AWX **先 Sync Project，再 Sync Inventory Source**。点 Hosts 和 pilot 核对清单。管理员复制单机连通模板，把 Limit 改为 payments-stg-02 验证；两台均通过后，把两份试点模板的 Limit 改为 `payments-stg-01,payments-stg-02`。作业按 `serial: 1` 逐台运行，遇到失败停止下一批。删除主机时也走 MR 和同步，并从模板 Limit 移除别名；退役时一并撤销登录授权和信任记录。

**直接在 UI 手动加**：新建独立 Inventory，如 inv-baidu-payments-stg-ui。进入 Groups → Add 建 pilot，再在该组的 Hosts 页 Add New Host（或先在 Inventory 的 Hosts 新建，再在组内 Add Existing Host）。Name 用唯一别名，Variables 如下。此库存由 UI 维护，不配置覆盖式 Project Source。

```yaml
ansible_host: 192.0.2.12
ansible_port: 22
```

照常安装登录公钥，将以该别名索引的服务器公钥合入 Git 并 Sync Project。复制模板并让它使用这个 Inventory、同环境 Machine Credential 和该别名的 Limit。UI 加机无需改 Git 清单。团队应明确每份库存的维护人，避免同台机器长期在两个来源更新。

## 从一套 STG 扩展到多个账号

| 层级 | 示例 | 维护方式 |
|---|---|---|
| 项目 | baidu/payments | 在 inventory/baidu 下按 demo 建空目录，修改清单和别名，建相应 Team |
| 账号环境 | payments/stg、payments/prd、payments/plf | 每个目录使用独立 Inventory、限权的 SSH 身份、模板权限与云只读身份 |
| 地域 | bj、gz | 手工清单用唯一别名；API 每个地域生成单独文件，按地域建 Source，来源范围互斥 |
| 生产变更 | PRD 模板 | 独立模板、固定库存和目标范围，先单机验证，再串行小批运行。需要审批时可在 Workflow 中加 Approval 节点 |
| 重叠私网 | 两个 VPC 都有 10.0.0.8 | 使用各自能路由到正确 VPC 的执行实例组或网络入口；模板固定 Instance Group，必要时勾选 Prevent Instance Group Fallback，并用唯一 HostKeyAlias 核验目标 |

云账号本身不能转发 SSH。若只通到运维 VPC，应请网络团队先打通一个 STG 子网，或把执行节点放在已连通的网络区域；用 Job 的实际执行位置验收。新增火山云时复用 Inventory 命名和角色，在清单来源选择 volcengine 和该账号只读凭据即可。

## 现场排错

| Jobs / UI 现象 | 下一步 |
|---|---|
| Project sync 返回 401 或证书错误 | 检查 Source Control 凭据用户名、Deploy Token 有效期/read_repository 权限、CA 和分支。点 Sync 查看实际提交 |
| 同步后少机器 / no hosts matched | 先核对 Project revision，再核对 Source 文件与同步时间、pilot 的组成员、Limit 拼写；检查是否选错了 Inventory |
| UNREACHABLE / timed out | 查 Job 的实例组和执行节点，核对该出口的 DNS、路由、ACL、安全组、SSH 端口和目标机防火墙；办公电脑能通只验证了办公网路径 |
| Host key verification failed | 从可信通道查目标机 host key，核对别名和 Git revision；重装或 IP 复用要重新确认服务器身份 |
| Permission denied (publickey) | 对照 Machine Credential 用户、私钥和口令，检查对应用户的 authorized_keys、home/.ssh 属主权限、sshd 日志 |
| Ping 报 Python 错误 | 在目标机确认 python3 存在及版本与 EE 的 ansible-core 兼容；自定义路径可在该机变量中设置 ansible_python_interpreter |
| 巡检失败但 ping 成功 | 查看 Job 的 rc 和 stderr、脚本解释器、远端临时目录执行权限及依赖命令 |
| 脚本没有更新 | 检查 MR 是否已合并、Project 是否 Successful、Job 的 SCM revision、模板所选 playbook |
